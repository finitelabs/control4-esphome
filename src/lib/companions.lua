--- Companion drivers: the drivers a hub driver adds to the project and binds to its own provider bindings, one per
--- light, lock or thermostat. Gives each binding a companion: the one it had, a spare, or a new one, one at a time.
--- What a driver needs, what each companion is called, and when to run, are the driver's own.

require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("lib.utils")
local bindings = require("lib.bindings")
local deferred = require("deferred")
local log = require("lib.logging")
local persist = require("lib.persist")
local updateSettings = require("lib.update-settings")

--- One binding and the companion it is to have. A driver's own class can extend this one with fields for its `wanted`.
--- @class CompanionNeed
--- @field binding integer This driver's provider binding the companion belongs on.
--- @field file string The companion's driver file, as `example_light.c4z`.
--- @field consumer integer The companion's consumer binding.
--- @field class string The binding's class.
--- @field name string The name a new companion gets.
--- @field room? integer The room a new companion goes in, and a "room" spare is taken from: this driver's when nil.
--- @field key? string The device or part the need is for, the same at every start and different for each need:
---   `setupNew` sets up a need once by it, and a companion is bound again only to the need it had.

--- @alias SpareRule
--- | "room" # A companion bound to nothing in the need's room.
--- | "any" # A companion bound to nothing anywhere in the project.
--- | "named" # A companion bound to nothing anywhere in the project, with the need's name.

--- @class CompanionOptions
--- @field spares? SpareRule Which companions bound to nothing a need can take; none when nil.
--- @field renameSpares? boolean Whether a spare taken is renamed to the need's name; it keeps its own when not.
--- @field progress? fun(done: integer, total: integer) Called before each need is worked on.
--- @field wanted? fun(need: CompanionNeed): boolean Asked just before a new companion is added for a need, with the
---   need as it was given; false adds none. Not asked for a need that is kept, bound again or given a spare.

--- @class CompanionResult
--- @field kept integer Needs whose binding was already bound, left alone.
--- @field rebound integer Needs bound again to the companion they had.
--- @field spares integer Needs given a spare.
--- @field added integer Needs given a new companion.
--- @field unwanted integer Needs `wanted` answered false for, given no companion; not counted as failed.
--- @field failed integer Needs given no companion: an add that never answered, or a bind that did not hold.
--- @field missing string[] The driver files the controller could not add, so not on it; their needs got none.
--- @field stopped boolean Whether a `reset` ended the setup before every need was worked on; the needs left are counted
---   nowhere.

--- @class Companions
--- @field running boolean Whether a setup is under way.
--- @field dropped table<string, boolean>|true Keys forgotten while a setup runs, or true when all were: it records
---   none.
local Companions = {}
Companions.__index = Companions

--- A driver that loads this module calls `begin` from OnDriverLateInit.
--- @type LibraryRestore
Companions.RESTORE = { method = "begin", phase = "OnDriverLateInit" }

-- The companion each binding was last bound to and what for, as { [binding] = { id = deviceId, key = key } }. An entry
-- kept as a bare deviceId, before keys were, is for whatever need comes; it takes the key when next kept or bound.
local PERSIST_KEY = "Companions"
-- The keys of the needs set up, as { [key] = true }. Stored empty, never nil, once begin has run.
local RECORD_KEY = "CompanionsSetUp"
-- Counts resets: a setup or an add started before the last one binds and remembers nothing more.
local epoch = 0
-- Counts adds, so each has its own timer: a setup after a reset can add for a binding an ended one still adds for.
local adds = 0
-- Between one add and the next, so Director keeps up.
local ADD_SPACING_MS = 5000
local ADD_TIMEOUT_MS = 30000

--- @return Companions
function Companions:new()
  return setmetatable({ running = false, dropped = {} }, self)
end

--- @return table<string, integer|{ id: integer, key?: string }>
local function remembered()
  return persist:get(PERSIST_KEY, {}) or {}
end

--- @param entry integer|{ id: integer, key?: string }|nil
--- @return integer|nil id, string|nil key
local function entryOf(entry)
  if type(entry) == "table" then
    return tointeger(entry.id), entry.key
  end
  return tointeger(entry), nil
end

--- What a need is for: its key, or the namespace and key of the dynamic binding it is on. A deleted binding's number
--- can be another device's next, so a companion is bound again only to what it was for.
--- @param need CompanionNeed
--- @return string|nil
local function identity(need)
  if need.key ~= nil then
    return need.key
  end
  for namespace, keys in pairs(bindings:getBindings()) do
    for key, binding in pairs(type(keys) == "table" and keys or {}) do
      if type(binding) == "table" and tointeger(binding.bindingId) == need.binding then
        return tostring(namespace) .. ":" .. tostring(key)
      end
    end
  end
end

--- Records keys as set up, once begin has started the record.
--- @param keys string[]
local function markKeys(keys)
  local saved = persist:get(RECORD_KEY)
  if saved == nil then
    return
  end
  local changed = false
  for _, key in ipairs(keys) do
    if not saved[key] then
      saved[key], changed = true, true
    end
  end
  if changed then
    persist:set(RECORD_KEY, saved)
  end
end

--- @param need CompanionNeed
--- @param deviceId integer
local function remember(need, deviceId)
  local saved, key = remembered(), identity(need)
  local id, was = entryOf(saved[tostring(need.binding)])
  if id ~= deviceId or was ~= key or type(saved[tostring(need.binding)]) ~= "table" then
    saved[tostring(need.binding)] = { id = deviceId, key = key }
    persist:set(PERSIST_KEY, saved)
  end
end

--- The companion bound to one of our bindings, the lowest id when several are.
--- @param binding integer
--- @return integer|nil
local function boundTo(binding)
  local lowest
  for id in pairs(C4:GetBoundConsumerDevices(C4:GetDeviceID(), binding) or {}) do
    id = tointeger(id)
    if id and (lowest == nil or id < lowest) then
      lowest = id
    end
  end
  return lowest
end

--- @param deviceId integer
--- @param consumer integer
--- @return boolean
local function unbound(deviceId, consumer)
  return tointeger(C4:GetBoundProviderDevice(deviceId, consumer)) == 0
end

--- @param deviceId integer
--- @return integer|nil
local function proxyOf(deviceId)
  return tointeger((C4:GetProxyDevicesById(deviceId)))
end

--- @param need CompanionNeed
--- @return integer
local function roomOf(need)
  return need.room or tointeger(C4:RoomGetId())
end

--- Binds a companion to a need's binding, and reads it back from the companion, since C4:Bind answers nothing. The
--- companion is the binding's from here, bound or not, so a later setup binds it again rather than adding another.
--- One already on the binding is not bound twice: Director binds a consumer with autobind as it adds it.
--- @param need CompanionNeed
--- @param deviceId integer
--- @return boolean bound
local function connect(need, deviceId)
  local me = tointeger(C4:GetDeviceID())
  remember(need, deviceId)
  if boundTo(need.binding) ~= deviceId then
    Bind(me, need.binding, deviceId, need.consumer, need.class)
  end
  if tointeger(C4:GetBoundProviderDevice(deviceId, need.consumer)) ~= me then
    log:error("Companions: %s did not bind to binding %s", deviceId, need.binding)
    return false
  end
  return true
end

--- The companion a need had, when it is still in the project and bound to nothing, and was for what the need is for.
--- @param need CompanionNeed
--- @return integer|nil
local function previous(need)
  local id, key = entryOf(remembered()[tostring(need.binding)])
  local wanted = identity(need)
  if key ~= nil and wanted ~= nil and key ~= wanted then
    return nil
  end
  local device = id and C4:GetDevices({ DeviceIds = tostring(id) })[id]
  if device and device.driverFileName == need.file and unbound(id, need.consumer) then
    return id
  end
end

--- @param rule SpareRule
--- @param need CompanionNeed
--- @param id integer
--- @param device table The companion as C4:GetDevices gives it.
--- @return boolean
local function allows(rule, need, id, device)
  if rule == "any" then
    return true
  elseif rule == "named" then
    return C4:GetDeviceDisplayName(proxyOf(id) or id) == need.name
  end
  return rule == "room" and tointeger(device.roomId) == roomOf(need)
end

--- The lowest-id companion of a need's driver, bound to nothing, that the rule allows and no binding has.
--- @param need CompanionNeed
--- @param rule SpareRule|nil
--- @param taken table<integer, boolean>
--- @return integer|nil
local function spare(need, rule, taken)
  if rule == nil then
    return nil
  end
  local lowest
  for id, device in pairs(C4:GetDevices({ C4iNames = need.file }) or {}) do
    id = tointeger(id)
    if
      id
      and not taken[id]
      and device.driverFileName == need.file
      and allows(rule, need, id, device)
      and unbound(id, need.consumer)
      and (lowest == nil or id < lowest)
    then
      lowest = id
    end
  end
  return lowest
end

--- Adds a companion in the need's room with its name and this driver's update settings.
--- @param need CompanionNeed
--- @return Deferred<{ id: integer, proxy: integer|nil }|nil, string> added Nil when the controller could not add the
--- file; rejected when it never answered.
local function add(need)
  local d, settled, started = deferred.new(), false, epoch
  adds = adds + 1
  local timer = "Companions.Add." .. tostring(need.binding) .. "." .. tostring(adds)
  SetTimer(timer, ADD_TIMEOUT_MS, function()
    settled = true
    d:reject(string.format("no answer to adding %s in %d s", need.file, ADD_TIMEOUT_MS / 1000))
  end)
  log:info("Companions: adding %s as %s in room %s", need.file, need.name, roomOf(need))
  C4:AddDevice(need.file, roomOf(need), need.name, function(deviceId, info)
    deviceId = tointeger(deviceId)
    local added
    if deviceId and deviceId ~= 0 then
      local proxy
      for _, node in pairs(type(info) == "table" and info.ChildNodes or {}) do
        if node.Name == "proxy" and proxy == nil then
          -- The first is the driver's main proxy, as Director lists them in driver.xml's order.
          proxy = tointeger(node.Value)
        end
      end
      added = { id = deviceId, proxy = proxy or proxyOf(deviceId) }
      updateSettings:give(deviceId)
    end
    if settled then
      -- Counted as failed, it is still this binding's: it is given the binding now when that is still free.
      if added and started ~= epoch then
        log:info("Companions: %s was added as %s after a reset; it is left bound to nothing", need.file, deviceId)
      elseif added then
        log:warn("Companions: %s was added as %s after its timeout", need.file, deviceId)
        ShowInRoom(added.proxy or added.id, roomOf(need))
        local holder = boundTo(need.binding)
        local free = holder == nil and unbound(added.id, need.consumer)
        if (free or holder == added.id) and connect(need, added.id) then
          RefreshNavs()
        end
      end
      return
    end
    settled = true
    CancelTimer(timer)
    if not added then
      log:warn("Companions: the controller could not add %s: %s", need.file, type(info) == "table" and info.Value or "")
    end
    d:resolve(added)
  end)
  return d
end

--- Gives each need's binding a companion, one need at a time. Each companion's driver file is installed first with
--- InstallDrivers. A binding that is already bound is left alone. Otherwise it gets the companion it had before, if
--- that companion is still in the project and not bound to anything. If not, it gets a spare that the rule allows. If
--- there is no spare, a new companion is added in the need's room with the need's name, and the next add waits
--- ADD_SPACING_MS. One that room doesn't show is shown there, and none is hidden in any room. A need `wanted` answers
--- false for gets no new companion. An add with no answer within ADD_TIMEOUT_MS counts as failed, and setup moves on to
--- the next need. If that add answers later, its companion takes the binding if the binding is still free. Only spares
--- are renamed, and only with `renameSpares`. No companion is unbound or removed. Navigators are refreshed at the end
--- if anything was bound. Each need with a `key` whose binding this run keeps or binds is recorded as set up, for
--- `setupNew`; one a late add binds is recorded by the next run, which keeps it. A `reset` ends the run, which resolves
--- with `stopped`: no need after it is set up, and an add under way is left bound to nothing in the project, for a
--- later setup's spares or the integrator to delete. A driver file with no companion in the project before is installed
--- again at the end if one was added from it: the store's copy had no version to compare until then.
--- @param needs CompanionNeed[]
--- @param options? CompanionOptions
--- @return Deferred<CompanionResult, string> result Rejected only when a setup is already running.
function Companions:setup(needs, options)
  options = options or {}
  if self.running then
    return reject("a companion setup is already running")
  end
  self.running = true
  self.dropped = {}
  local started = epoch
  --- @type CompanionResult
  local result =
    { kept = 0, rebound = 0, spares = 0, added = 0, unwanted = 0, failed = 0, missing = {}, stopped = false }
  local done = deferred.new()
  local pending, total, missing = {}, #needs, {}
  for i, need in ipairs(needs) do
    pending[i] = need
  end
  local install, seen, setUp, addedFrom, unknown = {}, {}, {}, {}, {}
  for _, need in ipairs(needs) do
    if not seen[need.file] then
      seen[need.file] = true
      table.insert(install, { name = need.file })
      unknown[need.file] = IsEmpty(C4:GetDevicesByC4iName(need.file) or {})
    end
  end
  InstallDrivers(install)
  -- A companion some binding had is never another's spare.
  local taken = {}
  for _, entry in pairs(remembered()) do
    local id = entryOf(entry)
    if id then
      taken[id] = true
    end
  end

  local function finish()
    -- A reset freed `running` and `dropped` for the next setup already, which this run must not touch.
    result.stopped = epoch ~= started
    if not result.stopped then
      self.running = false
      if self.dropped ~= true then
        local kept = {}
        for _, key in ipairs(setUp) do
          if not self.dropped[key] then
            kept[#kept + 1] = key
          end
        end
        markKeys(kept)
      end
      self.dropped = {}
    end
    if result.rebound + result.spares + result.added > 0 then
      RefreshNavs()
    end
    if not IsEmpty(addedFrom) then
      local again = {}
      for file in pairs(addedFrom) do
        again[#again + 1] = { name = file }
      end
      InstallDrivers(again)
    end
    log:info(
      "Companions: %d kept, %d bound again, %d spares, %d added, %d not wanted, %d failed, missing %s%s",
      result.kept,
      result.rebound,
      result.spares,
      result.added,
      result.unwanted,
      result.failed,
      IsEmpty(result.missing) and "none" or table.concat(result.missing, ", "),
      result.stopped and "; ended by a reset" or ""
    )
    done:resolve(result)
  end

  --- @param key "rebound"|"spares"|"added"|"unwanted"|"failed"
  local function count(key)
    result[key] = result[key] + 1
  end

  local nextNeed
  nextNeed = function()
    local need = table.remove(pending, 1)
    if not need or epoch ~= started then
      return finish()
    end
    if options.progress then
      options.progress(total - #pending, total)
      if epoch ~= started then
        return finish()
      end
    end
    local current = boundTo(need.binding)
    if current then
      remember(need, current)
      result.kept = result.kept + 1
      setUp[#setUp + 1] = need.key
      return nextNeed()
    end
    local id = previous(need)
    if id then
      taken[id] = true
      if connect(need, id) then
        count("rebound")
        setUp[#setUp + 1] = need.key
      else
        count("failed")
      end
      return nextNeed()
    end
    id = spare(need, options.spares, taken)
    if id then
      taken[id] = true
      if connect(need, id) then
        count("spares")
        setUp[#setUp + 1] = need.key
        if options.renameSpares then
          RenameDevice(proxyOf(id) or id, need.name)
        end
      else
        count("failed")
      end
      return nextNeed()
    end
    if missing[need.file] then
      return nextNeed()
    end
    if options.wanted and not options.wanted(need) then
      count("unwanted")
      return nextNeed()
    end
    if epoch ~= started then
      return finish()
    end
    return add(need):next(function(added)
      if added then
        addedFrom[need.file] = unknown[need.file] or nil
      end
      if added and epoch ~= started then
        log:info("Companions: reset while %s was added; it is left bound to nothing", added.id)
        return finish()
      end
      if not added then
        missing[need.file] = true
        result.missing[#result.missing + 1] = need.file
        return nextNeed()
      end
      taken[added.id] = true
      ShowInRoom(added.proxy or added.id, roomOf(need))
      local holder = boundTo(need.binding)
      if holder ~= nil and holder ~= added.id then
        -- An earlier add for this binding answered late and took it while this one was asked for.
        log:warn("Companions: binding %s was taken already; %s is left bound to nothing", need.binding, added.id)
        count("failed")
      elseif connect(need, added.id) then
        count("added")
        setUp[#setUp + 1] = need.key
      else
        count("failed")
      end
      return delay(ADD_SPACING_MS):next(nextNeed)
    end, function(err)
      log:error("Companions: %s", err)
      count("failed")
      return nextNeed()
    end)
  end

  nextNeed()
  return done
end

--- The room a device's name names: the room whose name is in it as whole words, the longest when several are, case
--- and punctuation ignored, as "Master Bathroom" for "Master Bathroom Floor", the lowest id among rooms of one name.
--- Nil when none is. For a need's `room`.
--- @param name string
--- @return integer|nil roomId
function Companions.roomNamed(name)
  local function words(text)
    return (tostring(text or ""):lower():gsub("[^%w]+", " "):gsub("^ +", ""):gsub(" +$", ""))
  end
  local wanted = " " .. words(name) .. " "
  local best, length
  for id, room in pairs(C4:GetDevicesByC4iName("roomdevice.c4i") or {}) do
    local named = words(room)
    id = tointeger(id)
    local longer = length == nil or #named > length or (#named == length and id < best)
    if named ~= "" and wanted:find(" " .. named .. " ", 1, true) and longer then
      best, length = id, #named
    end
  end
  return best
end

--- Renames the companion on each binding whose device is gone, with `suffix` added, so the integrator can find it and
--- delete it, and takes the suffix off one whose device is back. Nothing else is changed.
--- @param gone table<integer, boolean> By binding, whether its device is gone.
--- @param suffix string What is added to the name, as " - REMOVED FROM KOHLER".
function Companions:markGone(gone, suffix)
  for binding, isGone in pairs(gone) do
    for id in pairs(C4:GetBoundConsumerDevices(C4:GetDeviceID(), binding) or {}) do
      local proxy = proxyOf(tointeger(id)) or tointeger(id)
      local name = proxy and C4:GetDeviceDisplayName(proxy)
      local marked = name ~= nil and #name > #suffix and name:sub(-#suffix) == suffix
      if name and isGone and not marked then
        log:info("Companions: the device of %s is gone; renaming it", name)
        RenameDevice(proxy, name .. suffix)
      elseif name and not isGone and marked then
        log:info("Companions: the device of %s is back; renaming it", name)
        RenameDevice(proxy, name:sub(1, -#suffix - 1))
      end
    end
  end
end

--- Starts the record of the needs set up, the first time it is called: call it at every start, before any other call,
--- from OnDriverLateInit. Nothing is recorded until then. An item that has no record yet records `known` as set up: an
--- item updated from a version that kept none, whose devices are set up already, by hand or by an older setup. A new
--- item has no devices yet, so it records none. It holds after a reboot, a restore or a replaced file too.
--- @param known? string[] The keys of the devices this item already has, from what persists, never the network.
function Companions:begin(known)
  if persist:get(RECORD_KEY) == nil then
    persist:set(RECORD_KEY, {})
    markKeys(known or {})
  end
end

--- Sets up the needs whose key is not recorded as set up, as `setup` does: a device found for the first time. A need
--- set up once is left alone after that, so a companion the integrator deletes is not added again by itself. A need
--- with no key is passed over. Run `setup` to set up every need, as an action. Rejected until `begin` has run, as
--- every need would be new.
--- @param needs CompanionNeed[]
--- @param options? CompanionOptions
--- @return Deferred<CompanionResult, string> result
function Companions:setupNew(needs, options)
  local saved, fresh = persist:get(RECORD_KEY), {}
  if saved == nil then
    return reject("begin has not run")
  end
  for _, need in ipairs(needs) do
    if need.key ~= nil and not saved[need.key] then
      fresh[#fresh + 1] = need
    end
  end
  return self:setup(fresh, options)
end

--- Records devices as set up without a need, such as one whose companion another driver has.
--- @param keys string[]
function Companions:markDone(keys)
  markKeys(keys)
end

--- Forgets that devices were set up, so `setupNew` sets them up again: a device whose connection went and came back.
--- @param keys string[]
function Companions:forget(keys)
  local saved, changed = persist:get(RECORD_KEY), false
  for _, key in ipairs(keys) do
    if self.running and self.dropped ~= true then
      self.dropped[key] = true
    end
    if saved and saved[key] then
      saved[key], changed = nil, true
    end
  end
  if changed then
    persist:set(RECORD_KEY, saved)
  end
end

--- Forgets every device set up, but not the companion each binding had, so companions left bound to nothing are bound
--- again rather than added beside: another device in the same item.
function Companions:forgetAll()
  if self.running then
    self.dropped = true
  end
  if persist:get(RECORD_KEY) ~= nil then
    persist:set(RECORD_KEY, {})
  end
end

--- Forgets the companion each binding had and every device set up, and ends a setup under way, as at Reset Driver,
--- which deletes the bindings: their ids can be another device's next. A setup can start straight after.
function Companions:reset()
  epoch = epoch + 1
  persist:set(PERSIST_KEY, nil)
  if persist:get(RECORD_KEY) ~= nil then
    persist:set(RECORD_KEY, {})
  end
  -- The setup it ended finishes on its own; a setup can start now.
  self.running, self.dropped = false, {}
end

return Companions:new()
