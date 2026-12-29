--- TODO: Remove this file in a later release, once installs have run a version that has it, together with what only it
--- uses: its two calls in driver.lua, EntityRefs.record, EntityRefs.savedNames being public, and
--- test/test_duplicate_sets.lua.
---
--- Up to v20261226, updating a device to ESPHome 2026.12 gave each of its entities a second set of connections and
--- events, and a second companion driver, and left the first set dead. This merges each second set into the first:
---   - What is connected to the second set is connected to the first, and the second set's connection is removed.
---   - Of an entity's two events, the one programming uses stays, and the other is removed.
---   - A second companion can't be removed by a driver. It works on the first set's connection, renamed for the
---     integrator to delete.
--- What can't be merged is kept, renamed the same way, and removed at the first connect after it is let go. That is an
--- event when programming uses both, and a button link when each is connected to another load.
---
--- An entity's sets are merged whole or not at all. When something can't be read or doesn't move, everything is put back
--- where it was, the entity stays on the set in use, and a later connect tries again.

local log = require("lib.logging")
local bindings = require("lib.bindings")
local events = require("lib.events")
local persist = require("lib.persist")
local EntityRefs = require("esphome.entity_refs")

local DuplicateSets = {}

--- What is added to the name of something the integrator is to delete.
local SUFFIX = " - DELETE"

--- A cover's relays. With one connected the cover is wired as a door, which companion setup adds no blind for.
local RELAY_PREFIXES = { "open_cover_", "close_cover_", "stop_cover_" }

--- Where the state each contact was last told is stored, and what its key there has before the ref.
--- @type table<string, { key: string, prefixes: string[] }>
local TOLD = {
  binary_sensor = { key = "BinarySensorStates", prefixes = { "" } },
  cover = { key = "CoverContactStates", prefixes = { "open_", "closed_" } },
}

--- How long an entity is left alone after something of its did not move, in seconds. A cover refreshes the driver when its
--- connections change, which moving them and putting them back does, so trying again at once would never end.
local RETRY_DELAY = 10 * 60

--- When each entity that something of did not move for can be merged again, by its type and ref.
--- @type table<string, number>
local retryAt = {}

--- What Director answered at the start of a merge, as each question can take it a while.
--- @class DuplicateSetsReadings
--- @field connections table<integer, table> What GetDeviceBindings gives.
--- @field programming table|nil What C4:GetAllCodeItems gives, once asked.

--- @param name string
--- @return boolean
local function isMarked(name)
  return name:sub(-#SUFFIX) == SUFFIX
end

--- Whether a device's version is one that gives entities the second set's keys.
--- @param version string|nil
--- @return boolean|nil renumbers Nil when the version can't be read.
local function isRenumbered(version)
  local year, month = tostring(version or ""):match("^(%d+)%.(%d+)")
  if year == nil then
    return nil
  end
  return tonumber(year) * 100 + tonumber(month) >= 202612
end

--- What is connected to one of this driver's connections.
--- @param binding Binding
--- @param connections? table<integer, table> The driver's connections as read before; read now when nil.
--- @return { device: integer, binding: integer }[]|nil peers Nil when Director doesn't list the connection.
local function peersOf(binding, connections)
  local info = (connections or GetDeviceBindings(tointeger(C4:GetDeviceID())))[tointeger(binding.bindingId)]
  if info == nil then
    -- One saved with no name is never added at a restart, so nothing can be on it.
    return binding.displayName == nil and {} or nil
  end
  local peers = {}
  for _, peer in pairs(binding.provider and info.boundconsumers or info.boundprovider or {}) do
    peers[#peers + 1] = { device = tointeger(peer.deviceid), binding = tointeger(peer.bindingid) }
  end
  -- One Director calls connected, with nothing this can read on it, must not look unused.
  if info.isbound and #peers == 0 then
    return nil
  end
  return peers
end

--- @param peers { device: integer, binding: integer }[]|nil
--- @param wanted { device: integer, binding: integer }
--- @return boolean
local function has(peers, wanted)
  for _, peer in ipairs(peers or {}) do
    if peer.device == wanted.device and peer.binding == wanted.binding then
      return true
    end
  end
  return false
end

--- @param binding Binding
--- @param peers { device: integer, binding: integer }[]
--- @return boolean
local function hasAll(binding, peers)
  local current = peersOf(binding)
  for _, peer in ipairs(peers) do
    if not has(current, peer) then
      return false
    end
  end
  return true
end

--- @param binding Binding
--- @param peer { device: integer, binding: integer }
local function connect(binding, peer)
  -- Bind() takes a device for connected when another of its connections is.
  if has(peersOf(binding), peer) then
    return
  end
  local me = tointeger(C4:GetDeviceID())
  if binding.provider then
    C4:Bind(me, binding.bindingId, peer.device, peer.binding, binding.class)
  else
    C4:Bind(peer.device, peer.binding, me, binding.bindingId, binding.class)
  end
end

--- Whether programming runs on one of this driver's events. An event with none has no items, or a root with no lines.
--- @param event Event
--- @return boolean|nil programmed Nil when Director's answer can't be read.
local function isProgrammed(event)
  local ok, answer = pcall(C4.GetCodeItems, C4, C4:GetDeviceID(), event.eventId)
  local items = ok and Select(answer, "codeitems")
  if type(items) ~= "table" then
    return nil
  end
  for _, item in pairs(items) do
    if item.id ~= 0 or not IsEmpty(item.display) or not IsEmpty(item.subitems) then
      return true
    end
  end
  return false
end

--- Whether any programming in the project names one of some devices.
--- @param ids table<integer, boolean>
--- @param readings DuplicateSetsReadings
--- @return boolean used True too when the programming can't be read.
local function isUsedInProgramming(ids, readings)
  if readings.programming == nil then
    local ok, answer = pcall(C4.GetAllCodeItems, C4)
    readings.programming = ok and type(answer) == "table" and answer or {}
  end
  -- Every project lists some events, programmed or not.
  local all = readings.programming.event_mgr
  if type(all) ~= "table" or next(all) == nil then
    return true
  end
  local function names(item)
    if type(item) ~= "table" then
      return false
    end
    if ids[tointeger(item.device)] then
      return true
    end
    for id in tostring(Select(item, "cmdcond", "xml") or ""):gmatch("%d+") do
      if ids[tointeger(id)] then
        return true
      end
    end
    for _, subitem in pairs(item.subitems or {}) do
      if names(subitem) then
        return true
      end
    end
    return false
  end
  for _, event in pairs(all) do
    local item = event.codeitem
    if names(item) or (ids[tointeger(event.deviceid)] and not IsEmpty(Select(item, "subitems"))) then
      return true
    end
  end
  return false
end

--- @param deviceId integer
--- @return string|nil
local function driverFileOf(deviceId)
  return Select(C4:GetDevices({ DeviceIds = tostring(deviceId) }), deviceId, "driverFileName")
end

--- A device's proxy, which has the name shown in Composer.
--- @param deviceId integer
--- @return integer
local function proxyOf(deviceId)
  return tointeger((C4:GetProxyDevicesById(deviceId))) or deviceId
end

--- @param deviceId integer
--- @return string|nil
local function nameOf(deviceId)
  return C4:GetDeviceDisplayName(proxyOf(deviceId))
end

--- Mark a second companion for the integrator to delete, unless programming uses it.
--- @param deviceId integer
--- @param readings DuplicateSetsReadings
local function markCompanion(deviceId, readings)
  local proxyId, name = proxyOf(deviceId), nameOf(deviceId)
  if IsEmpty(name) or isMarked(name) then
    return
  end
  if isUsedInProgramming({ [deviceId] = true, [proxyId] = true }, readings) then
    log:warn("%s (%s) is a second driver for the same entity, but programming uses it", name, proxyId)
    return
  end
  log:info("%s (%s) is a second driver for the same entity; renaming it for deletion", name, proxyId)
  RenameDevice(proxyId, name .. SUFFIX)
end

--- Whether one of some devices has the same driver as another.
--- @param deviceId integer
--- @param peers { device: integer, binding: integer }[]
--- @return boolean
local function hasSameDriver(deviceId, peers)
  local file = driverFileOf(deviceId)
  for _, peer in ipairs(peers) do
    if file ~= nil and peer.device ~= deviceId and driverFileOf(peer.device) == file then
      return true
    end
  end
  return false
end

--- One connection of a second set, and what is to become of it once everything connected to the set has moved.
--- @class SecondConnection
--- @field key string
--- @field binding Binding
--- @field outcome "delete"|"rename"
--- @field companions integer[] The second companions that moved off it.

--- Which events of an event entity's two sets programming runs on.
--- @param refs string[]
--- @return table<integer, boolean> programmed By event id. Raises when Director's answer can't be read.
local function readProgrammed(refs)
  local programmed = {}
  for _, ref in ipairs(refs) do
    for _, event in pairs(Select(events:getEvents(), "event_" .. ref) or {}) do
      local answer = isProgrammed(event)
      assert(answer ~= nil, "what programming uses can't be read")
      programmed[event.eventId] = answer
    end
  end
  return programmed
end

--- Move what is connected to one connection of the second set to the first set's.
--- @param namespace string
--- @param firstKey string
--- @param secondKey string
--- @param isSecondLive boolean Whether the second set is the one the released driver was using.
--- @param moved { binding: Binding, peers: table[] }[] What each connection had is added before it changes.
--- @param connections table<integer, table> The driver's connections as read before the merge.
--- @return SecondConnection|nil second Nil when it stays as it is. Raises when something can't be read or didn't move.
local function moveConnection(namespace, firstKey, secondKey, isSecondLive, moved, connections)
  local second = bindings:getDynamicBinding(namespace, secondKey)
  if isMarked(second.displayName or "") then
    return nil
  end
  local result = { key = secondKey, binding = second, outcome = "delete", companions = {} }
  if #peersOf(second, connections) == 0 then
    return result
  end

  local first = bindings:getDynamicBinding(namespace, firstKey)
  if first == nil or isSecondLive then
    -- As at any discovery, one of another class loses what is on it, which no longer fits the entity.
    first = bindings:getOrAddDynamicBinding(
      namespace,
      firstKey,
      second.type,
      second.provider,
      second.displayName,
      second.class
    )
  end
  if first == nil or first.class ~= second.class or first.provider ~= second.provider then
    assert(not isSecondLive, "the first connection can't take what is on the second")
    log:warn("Keeping the second connection '%s' (%s): it is of another kind", second.displayName, second.bindingId)
    return nil
  end
  local before = assert(peersOf(first), "the first connection can't be read")
  local peers = assert(peersOf(second), "the second connection can't be read")
  moved[#moved + 1] = { binding = first, peers = before }
  moved[#moved + 1] = { binding = second, peers = peers }

  if not first.provider and #before > 0 and not has(before, peers[1]) then
    -- Each has another load, and takes only one: the first set gets the load in use.
    if isSecondLive then
      -- The first load has to be on the second before the first lets go of it, as nothing else could bring it back.
      connect(second, before[1])
      assert(hasAll(second, before), "the first connection's load did not move")
      connect(first, peers[1])
      assert(hasAll(first, peers), "the second connection's load did not move")
    end
    result.outcome = "rename"
    return result
  end

  for _, peer in ipairs(peers) do
    connect(first, peer)
  end
  assert(hasAll(first, peers), "what is on the second connection did not move")
  if (first.class or ""):find("^ESPHOME_") then
    for _, peer in ipairs(peers) do
      if hasSameDriver(peer.device, before) then
        table.insert(result.companions, peer.device)
      end
    end
  end
  return result
end

--- Keep the contact states told on the set in use as the first set's. The next state is compared with them, and runs the
--- contact's programming when it differs.
--- @param namespace string
--- @param firstRef string
--- @param secondRef string
--- @param isSecondLive boolean
local function mergeTold(namespace, firstRef, secondRef, isSecondLive)
  local stored = TOLD[namespace]
  if stored == nil then
    return
  end
  local told = persist:get(stored.key, {})
  for _, prefix in ipairs(stored.prefixes) do
    if isSecondLive then
      told[prefix .. firstRef] = told[prefix .. secondRef]
    end
    told[prefix .. secondRef] = nil
  end
  persist:set(stored.key, told)
end

--- Merge an event entity's second set of events into the first.
--- @param firstRef string
--- @param secondRef string
--- @param isSecondLive boolean
--- @param programmed table<integer, boolean> What readProgrammed gives.
local function mergeEvents(firstRef, secondRef, isSecondLive, programmed)
  local first, second = "event_" .. firstRef, "event_" .. secondRef
  for _, eventType in ipairs(TableKeys(Select(events:getEvents(), second) or {})) do
    local saved = events:getEvents()
    local mine, other = Select(saved, first, eventType), saved[second][eventType]
    if not isMarked(other.name or "") then
      -- Programming on the event in use was made or kept while the other did nothing, so it is the programming to run.
      if mine == nil or (programmed[other.eventId] and (isSecondLive or not programmed[mine.eventId])) then
        saved[first] = saved[first] or {}
        saved[first][eventType], saved[second][eventType] = other, mine
        --- @diagnostic disable-next-line: invisible
        events:_saveEvents(saved)
        other = mine
      end
      if other ~= nil and not programmed[other.eventId] then
        log:info("Removing the second event '%s' (%s)", other.name, other.eventId)
        events:deleteEvent(second, eventType)
      elseif other ~= nil then
        log:warn("Programming uses both events '%s'; renaming the one not in use for deletion", other.name)
        events:getOrAddEvent(second, eventType, other.name .. SUFFIX, other.description)
      end
    end
  end
end

--- Whether a cover has one of its relays connected, in either set.
--- @param refs string[]
--- @param connections table<integer, table>
--- @return boolean
local function isDoor(refs, connections)
  for _, ref in ipairs(refs) do
    for _, prefix in ipairs(RELAY_PREFIXES) do
      local relay = bindings:getDynamicBinding("cover", prefix .. ref)
      if relay ~= nil and not IsEmpty(peersOf(relay, connections)) then
        return true
      end
    end
  end
  return false
end

--- Merge an entity's second set into the first.
--- @param entity table
--- @param firstRef string
--- @param secondRef string
--- @param readings DuplicateSetsReadings
--- @return boolean merged False when the entity is left as it was.
local function mergeSet(entity, firstRef, secondRef, readings)
  local namespace, isSecondLive = entity.entity_type, secondRef == entity.ref
  local isWiredDoor = namespace == "cover" and isDoor({ firstRef, secondRef }, readings.connections)

  local id = namespace .. ":" .. entity.ref
  if os.time() < (retryAt[id] or 0) then
    return false
  end
  local moved, seconds, programmed = {}, {}, {}
  local ok, err = pcall(function()
    -- Everything is read before anything moves.
    for key, binding in pairs(bindings:getDynamicBindings(namespace)) do
      local ref = tostring(key):match("^.-_([%d@]+)")
      if ref == firstRef or ref == secondRef then
        assert(peersOf(binding, readings.connections), "its connections can't be read")
      end
    end
    if namespace == "event" then
      programmed = readProgrammed({ firstRef, secondRef })
    end
    for _, key in ipairs(TableKeys(bindings:getDynamicBindings(namespace))) do
      local prefix, ref, rest = tostring(key):match("^(.-_)([%d@]+)(.*)$")
      if ref == secondRef then
        local firstKey = prefix .. firstRef .. rest
        local second = moveConnection(namespace, firstKey, key, isSecondLive, moved, readings.connections)
        if second ~= nil and isWiredDoor and prefix:find("^blind_") then
          -- One with another name was set up or taken over by the integrator.
          local given = entity.name .. (prefix == "blind_tilt_" and " Tilt" or "")
          for _, peer in ipairs(peersOf(second.binding, readings.connections)) do
            if (nameOf(peer.device) or ""):sub(-#given) == given then
              table.insert(second.companions, peer.device)
            end
          end
        end
        table.insert(seconds, second)
      end
    end
  end)
  if not ok then
    log:warn("Not merging the connections of %s '%s' yet: %s", namespace, entity.name, err)
    retryAt[id] = #moved > 0 and os.time() + RETRY_DELAY or nil
    for _, connection in ipairs(moved) do
      for _, peer in ipairs(connection.peers) do
        pcall(connect, connection.binding, peer)
      end
    end
    return false
  end

  EntityRefs.record(entity, firstRef)
  mergeTold(namespace, firstRef, secondRef, isSecondLive)
  for _, second in ipairs(seconds) do
    local binding = second.binding
    if second.outcome == "delete" then
      log:info("Removing the second connection '%s' (%s)", binding.displayName, binding.bindingId)
      bindings:deleteBinding(namespace, second.key)
    else
      log:warn("Both connections '%s' are connected; renaming the one not in use for deletion", binding.displayName)
      bindings:getOrAddDynamicBinding(
        namespace,
        second.key,
        binding.type,
        binding.provider,
        binding.displayName .. SUFFIX,
        binding.class
      )
    end
  end
  if namespace == "event" then
    mergeEvents(firstRef, secondRef, isSecondLive, programmed)
  end
  for _, second in ipairs(seconds) do
    for _, deviceId in ipairs(second.companions) do
      local marked, reason = pcall(markCompanion, deviceId, readings)
      if not marked then
        log:warn("Could not rename the second driver %s for deletion: %s", deviceId, reason)
      end
    end
  end
  return true
end

--- Remove what was kept for something that has been let go since.
local function removeLetGo()
  for key, binding in pairs(TableDeepCopy(bindings:getDynamicBindings("event"))) do
    if isMarked(binding.displayName or "") and IsEmpty(peersOf(binding) or { true }) then
      bindings:deleteBinding("event", key)
    end
  end
  for namespace, types in pairs(TableDeepCopy(events:getEvents())) do
    for eventType, event in pairs(tostring(namespace):find("^event_%d") and types or {}) do
      if isMarked(event.name or "") and isProgrammed(event) == false then
        events:deleteEvent(namespace, eventType)
      end
    end
  end
end

--- The refs an entity has a set under besides the one its device reports. They are saved under the same name, for another
--- key, and no other entity has them.
--- @param entity table
--- @param byName table<string, table<string, number>> What EntityRefs.savedNames gives.
--- @param isReported table<string, boolean> The refs of the entities listed.
--- @param isOnlyUnnamed boolean Whether a set saved with no name can be of no other entity listed.
--- @return string[] refs The first made first; none when the reported key has no set.
local function otherSets(entity, byName, isReported, isOnlyUnnamed)
  local saved, others = byName[entity.name] or {}, {}
  if IsEmpty(entity.given_name) and isOnlyUnnamed and TableLength(byName[""]) == 2 then
    -- A version before v20260926 saved an unnamed entity under "". With just two there, both are this one's.
    saved = byName[""][entity.ref] and byName[""] or saved
  end
  if saved[entity.ref] == nil then
    return others
  end
  for ref in pairs(saved) do
    local key, deviceId = ref:match("^(%d+)@?(%d*)")
    local mayHave = deviceId == "" or tonumber(deviceId) == (entity.device_id or 0)
    if mayHave and key ~= entity.ref:match("^%d+") and not isReported[ref] then
      others[#others + 1] = ref
    end
  end
  table.sort(others, function(a, b)
    return saved[a] < saved[b]
  end)
  return others
end

--- Merge every second set into the first, before EntityRefs.keep looks for each entity's set.
--- @param listed table[] The entities listEntities() gave, each with the `ref` its key gives it.
--- @param version string|nil The device's ESPHome version.
function DuplicateSets.merge(listed, version)
  local renumbered = isRenumbered(version)
  if renumbered == nil then
    log:debug("Not looking for second sets of connections: the version can't be read")
    return
  end
  local readings = { connections = GetDeviceBindings(tointeger(C4:GetDeviceID())) }
  local isReported, byName, unnamed = {}, {}, {}
  for _, entity in ipairs(listed) do
    local entityType = entity.entity_type
    isReported[entityType] = isReported[entityType] or {}
    isReported[entityType][entity.ref] = true
    byName[entityType] = byName[entityType] or EntityRefs.savedNames(entityType)
    unnamed[entityType] = (unnamed[entityType] or 0) + (IsEmpty(entity.given_name) and 1 or 0)
  end
  for _, entity in ipairs(listed) do
    local entityType = entity.entity_type
    local isOnlyUnnamed = renumbered and unnamed[entityType] == 1
    local others = otherSets(entity, byName[entityType], isReported[entityType], isOnlyUnnamed)
    -- The set for the key the device reports is the second one, unless its firmware went back.
    local first = entity.ref
    if #others > 0 and renumbered then
      first = table.remove(others, 1)
      table.insert(others, 1, entity.ref)
    end
    for _, second in ipairs(others) do
      if not mergeSet(entity, first, second, readings) and second == entity.ref then
        break
      end
    end
  end
  removeLetGo()
end

return DuplicateSets
