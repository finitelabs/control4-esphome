-- TODO: Remove this file with src/esphome/duplicate_sets.lua.
--
-- A device updated to ESPHome 2026.12 under v20261226 or older has two sets of connections and events, and two
-- companion drivers for one entity. The driver merges them into the first set at its next connect, and loses nothing
-- that is connected or programmed. The keys here are the ones real firmware gives these names.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_duplicate_sets.lua

local T = require("testlib")

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local F = require("c4_fixtures")
local pb = require("protobuf")
local deferred = require("deferred")
local bindings = require("lib.bindings")
local events = require("lib.events")
local EntityRefs = require("esphome.entity_refs")
local ESPHomeClient = require("esphome.client")
local ESPHomeProtoSchema = require("esphome.proto_schema")

local file = assert(io.open(F.repoRoot() .. "/drivers/esphome/driver.xml", "r"))
F.seedProperties(file:read("*a"))
file:close()

local ME = tointeger(C4:GetDeviceID())
local OLD, NEW = "2026.11.3", "2026.12.3"
local LIGHT, DOOR, BUTTON = { 1935470627, 4085857283 }, { 1877847629, 3531097517 }, { 2286074168, 31254615 }

--- The project's other drivers, by id: a companion's proxy has the next id.
local devices = {}
local function driver(id, name, fileName)
  devices[id] = { name = name, driverFileName = fileName }
  devices[id + 1] = { name = name }
end
function C4:GetDriverConfigInfo()
  return ""
end
function C4:GetDevicesByC4iName()
  return {}
end
function C4:UpdatePropertyList() end
function C4:GetDevices(filter)
  local id = tonumber(filter and filter.DeviceIds)
  return id and devices[id] and { [id] = devices[id] } or {}
end
function C4:GetProxyDevicesById(id)
  return devices[id] and devices[id].driverFileName and devices[id + 1] and id + 1 or nil
end
function C4:GetDeviceDisplayName(id)
  return devices[tonumber(id)] and devices[tonumber(id)].name or nil
end
function C4:RenameDevice(id, name)
  devices[id].name = name
end

--- What programming runs on each of this driver's events, and in the project.
local programmed, project = {}, {}
local function codeItem(id, device, subitems, xml)
  return { id = id, device = device, display = "", cmdcond = { xml = xml or "" }, subitems = subitems or {} }
end
local codeItems = function(_, _, eventId)
  if programmed[eventId] == nil then
    return { codeitems = {} }
  end
  return { codeitems = { codeItem(0, 0, programmed[eventId] and { codeItem(1, 77) } or {}) } }
end
local allCodeItems = function()
  -- A project always lists some event, programmed or not.
  local all = { ["0"] = { deviceid = 100001, eventid = 1, codeitem = codeItem(0, 0) } }
  for index, event in pairs(project) do
    all[index] = event
  end
  return { event_mgr = all }
end

local listing, version, onState = {}, nil, nil
local calls, sent = {}, {}
function ESPHomeClient:isConnected()
  return true
end
function ESPHomeClient:getDeviceInfo()
  self._deviceInfo = { name = "dummy-keys", friendly_name = "Dummy Keys", esphome_version = version }
  return deferred.new():resolve(self._deviceInfo)
end
function ESPHomeClient:subscribeStates(callback)
  onState = callback
  return deferred.new():resolve(nil)
end
function ESPHomeClient:callServiceMethod(method, body)
  if method == ESPHomeProtoSchema.RPC.APIConnection.list_entities then
    local function receive(name, message)
      local schema = ESPHomeProtoSchema.Message[name]
      self:_processPayload(schema.options.id, pb.encode(ESPHomeProtoSchema, schema, message))
    end
    for _, response in ipairs(listing) do
      receive("ListEntities" .. response[1] .. "Response", response[2])
    end
    receive("ListEntitiesDoneResponse", {})
  else
    calls[#calls + 1] = body
  end
  return deferred.new():resolve(nil)
end

--- What keeps the states told, to start a load of the driver with.
local tellers = {}
do
  local StateTell = require("esphome.state_tell")
  local new = StateTell.new
  function StateTell:new(...)
    local teller = new(self, ...)
    tellers[#tellers + 1] = teller
    return teller
  end
end

dofile(F.repoRoot() .. "/drivers/esphome/driver.lua")
local setTimer = SetTimer
function SetTimer(id, delay, fn, ...)
  if id == "RefreshStatus" then
    return fn()
  end
  return setTimer(id, delay, fn, ...)
end
local sendToProxy = SendToProxy
function SendToProxy(id, command, ...)
  sent[#sent + 1] = id .. " " .. command
  return sendToProxy(id, command, ...)
end
local fired = {}
function C4:FireEventByID(id)
  fired[#fired + 1] = id
end

--- A device connects some time after it last did.
local now, time = os.time(), os.time
function os.time(...)
  return select("#", ...) > 0 and time(...) or now
end
local function connect(firmware, ...)
  now = now + 3600
  listing, version = { ... }, firmware
  RefreshStatus()
end

local function light(firmware)
  return { "Light", { name = "Light", key = LIGHT[firmware == OLD and 1 or 2] } }
end
local function button(firmware, ...)
  return {
    "Event",
    { name = "Wall Button", key = BUTTON[firmware == OLD and 1 or 2], event_types = { "single", ... } },
  }
end
local function door(firmware)
  return { "Cover", { name = "Door", key = DOOR[firmware == OLD and 1 or 2], supports_stop = true } }
end

--- Makes two sets as the released driver did: it went by the key alone.
local record, keep = EntityRefs.record, EntityRefs.keep
local merge = require("esphome.duplicate_sets").merge
local function twoSets(entity)
  ShimResetDynamicBindings()
  bindings:reset()
  events:reset()
  EntityRefs.reset()
  devices, programmed, project, fired, sent = {}, {}, {}, {}, {}
  C4.GetCodeItems, C4.GetAllCodeItems = codeItems, allCodeItems
  require("esphome.duplicate_sets").merge = function() end
  EntityRefs.keep = function() end
  connect(OLD, entity(OLD))
  connect(NEW, entity(NEW))
  require("esphome.duplicate_sets").merge, EntityRefs.keep = merge, keep
end

local function idOf(namespace, key)
  return Select(bindings:getDynamicBinding(namespace, key), "bindingId")
end
local function eventOf(ref, eventType)
  return Select(events:getEvents(), "event_" .. ref, eventType, "eventId")
end
local function connections(id)
  local info, out = GetDeviceBindings(ME)[id] or {}, {}
  for _, peer in pairs(info.boundconsumers or info.boundprovider or {}) do
    out[#out + 1] = peer.deviceid .. "/" .. peer.bindingid
  end
  table.sort(out)
  return table.concat(out, " ")
end
local function persistedRef(entityType, id)
  return Select(require("lib.persist"):get("EntityRefs"), entityType, id)
end
local function count(namespace)
  return TableLength(bindings:getDynamicBindings(namespace))
end

--- The driver restarts, and reads what it stored.
local function restart()
  for _, teller in ipairs(tellers) do
    teller:clear()
  end
end
--- What an entity's state sends to some connections.
local function tell(messageName, state, ids)
  sent = {}
  onState(state, ESPHomeProtoSchema.Message[messageName .. "StateResponse"])
  local out = {}
  for _, line in ipairs(sent) do
    local id, command = line:match("^(%d+) (.+)$")
    if ids[tonumber(id)] then
      out[#out + 1] = ids[tonumber(id)] .. " " .. command
    end
  end
  table.sort(out)
  return out
end

for _, firmware in ipairs({ NEW, OLD }) do
  T.section("Two sets with nothing on the second, on firmware " .. firmware)
  do
    twoSets(door)
    local open = idOf("cover", "open_cover_" .. DOOR[1])
    T.eq("it had two", count("cover"), 12)
    C4:Bind(ME, open, 659, 1, "RELAY")
    connect(firmware, door(firmware))
    T.eq("one is left", count("cover"), 6)
    T.eq("the first, with what was on it", { idOf("cover", "open_cover_" .. DOOR[1]), connections(open) }, {
      open,
      "659/1",
    })
    calls = {}
    RFP[open](open, "CLOSE", {}, {})
    T.eq("which works again", calls[1] and calls[1].key, DOOR[firmware == OLD and 1 or 2])
    connect(firmware, door(firmware))
    T.eq("and stays", { count("cover"), connections(open) }, { 6, "659/1" })
  end

  T.section("Something on the second set moves to the first, on firmware " .. firmware)
  do
    twoSets(door)
    local open, close = idOf("cover", "open_cover_" .. DOOR[1]), idOf("cover", "close_cover_" .. DOOR[1])
    C4:Bind(ME, open, 659, 1, "RELAY")
    C4:Bind(ME, idOf("cover", "open_cover_" .. DOOR[2]), 700, 1, "RELAY")
    C4:Bind(ME, idOf("cover", "open_cover_" .. DOOR[2]), 702, 1, "RELAY")
    C4:Bind(ME, idOf("cover", "close_cover_" .. DOOR[2]), 700, 2, "RELAY")
    connect(firmware, door(firmware))
    T.eq("beside what the first had", { connections(open), connections(close) }, { "659/1 700/1 702/1", "700/2" })
    T.eq("and one set is left", count("cover"), 6)
  end
end

T.section("A contact is told of a change only when there is one")
do
  local MOTION = { 2012559111, 1282127463 }
  local function motion(firmware)
    return { "BinarySensor", { name = "Motion", key = MOTION[firmware == OLD and 1 or 2] } }
  end
  --- Both sets are told a state, then the driver restarts and merges them.
  local function merged(firmware, first, second)
    twoSets(motion)
    connect(OLD, motion(OLD))
    if first ~= nil then
      tell("BinarySensor", { key = MOTION[1], state = first }, {})
    end
    require("esphome.duplicate_sets").merge = function() end
    EntityRefs.keep = function() end
    EntityRefs.reset()
    connect(NEW, motion(NEW))
    if second ~= nil then
      tell("BinarySensor", { key = MOTION[2], state = second }, {})
    end
    require("esphome.duplicate_sets").merge, EntityRefs.keep = merge, keep
    C4:Bind(ME, idOf("binary_sensor", "binary_sensor_" .. MOTION[2]), 700, 1, "CONTACT_SENSOR")
    restart()
    connect(firmware, motion(firmware))
    return function(state)
      local id = idOf("binary_sensor", "binary_sensor_" .. MOTION[1])
      return tell(
        "BinarySensor",
        { key = MOTION[firmware == OLD and 1 or 2], state = state },
        { [id] = connections(id) }
      )
    end
  end
  local state = merged(NEW, false, true)
  T.eq("the state the second set was told", state(true), { "700/1 STATE_CLOSED" })
  T.eq("and a change after it", state(false), { "700/1 OPENED" })
  T.eq("a change while the driver restarted", merged(NEW, false, true)(false), { "700/1 OPENED" })
  T.eq("a second set told nothing", merged(NEW, false, nil)(true), { "700/1 STATE_CLOSED" })
  T.eq("a first set told nothing", merged(NEW, nil, true)(true), { "700/1 STATE_CLOSED" })
  T.eq("on older firmware, the state the first was told", merged(OLD, false, true)(false), { "700/1 STATE_OPENED" })
  T.eq("and a change after it", merged(OLD, false, true)(true), { "700/1 CLOSED" })
  T.eq("what the second set was told is gone", require("lib.persist"):get("BinarySensorStates"), {
    [tostring(MOTION[1])] = "CLOSED",
  })
end
do
  twoSets(door)
  local function position(key, value, ids)
    return tell("Cover", { key = key, position = value, current_operation = 0 }, ids or {})
  end
  require("esphome.duplicate_sets").merge, EntityRefs.keep = function() end, function() end
  connect(OLD, door(OLD))
  position(DOOR[1], 0)
  connect(NEW, door(NEW))
  position(DOOR[2], 1)
  require("esphome.duplicate_sets").merge, EntityRefs.keep = merge, keep
  C4:Bind(ME, idOf("cover", "cover_open_" .. DOOR[2]), 700, 1, "CONTACT_SENSOR")
  C4:Bind(ME, idOf("cover", "cover_closed_" .. DOOR[2]), 700, 2, "CONTACT_SENSOR")
  restart()
  connect(NEW, door(NEW))
  local ids = {
    [idOf("cover", "cover_open_" .. DOOR[1])] = "open",
    [idOf("cover", "cover_closed_" .. DOOR[1])] = "closed",
  }
  T.eq("a door that stayed open", position(DOOR[2], 1, ids), { "closed STATE_OPENED", "open STATE_CLOSED" })
  T.eq("and one that closes", position(DOOR[2], 0, ids), { "closed CLOSED", "open OPENED" })
end

T.section("A driver with a connection on each set")
do
  twoSets(door)
  local open = idOf("cover", "open_cover_" .. DOOR[1])
  C4:Bind(ME, open, 659, 1, "RELAY")
  C4:Bind(ME, idOf("cover", "open_cover_" .. DOOR[2]), 659, 2, "RELAY")
  connect(NEW, door(NEW))
  T.eq("has both on the first", { connections(open), count("cover") }, { "659/1 659/2", 6 })
end

T.section("An unnamed entity's sets from before v20260926, which saved no name")
for _, name in ipairs({ "", false }) do
  twoSets(light)
  local persist = require("lib.persist")
  for i, ref in ipairs({ "3108880474", "2892269185" }) do
    local key = "switch_" .. ref
    bindings:getOrAddDynamicBinding("switch", key, "PROXY", true, "", "RELAY")
    if i == 1 or name then
      C4:Bind(ME, idOf("switch", key), 700 + i, 1, "RELAY")
    else
      local saved = persist:get("ConnectionBindings")
      saved.switch[key].displayName = nil
      persist:set("ConnectionBindings", saved)
      C4:RemoveDynamicBinding(idOf("switch", key))
    end
  end
  local first = idOf("switch", "switch_3108880474")
  connect(NEW, { "Switch", { key = 2892269185 } })
  T.eq("are merged", idOf("switch", "switch_2892269185"), nil)
  T.eq("into the first", { idOf("switch", "switch_3108880474"), connections(first) }, {
    first,
    name and "701/1 702/1" or "701/1",
  })
end

T.section("A second companion")
do
  local function companions(use)
    twoSets(light)
    driver(653, "Porch", "esphome_light.c4z")
    driver(661, "Dummy Keys Light", "esphome_light.c4z")
    C4:Bind(ME, idOf("light", "light_" .. LIGHT[1]), 653, 5002, "ESPHOME_LIGHT")
    C4:Bind(ME, idOf("light", "light_" .. LIGHT[2]), 661, 5002, "ESPHOME_LIGHT")
    use()
    connect(NEW, light(NEW))
    T.eq("both are on the first connection", connections(idOf("light", "light_" .. LIGHT[1])), "653/5002 661/5002")
    T.eq("the only one", count("light"), 1)
    return { devices[654].name, devices[662].name }
  end
  local marked, unmarked = { "Porch", "Dummy Keys Light - DELETE" }, { "Porch", "Dummy Keys Light" }
  T.eq("is renamed", companions(function() end), marked)
  devices[662].name = "Mine"
  connect(NEW, light(NEW))
  T.eq("once", devices[662].name, "Mine")
  local function uses(item, deviceId)
    return function()
      project = { ["1"] = { deviceid = deviceId or 100100, eventid = 1, codeitem = item } }
    end
  end
  T.eq(
    "not when programming uses it",
    companions(uses(codeItem(0, 0, { codeItem(1, 5, { codeItem(2, 662) }) }))),
    unmarked
  )
  T.eq("or its driver", companions(uses(codeItem(0, 0, { codeItem(1, 661) }))), unmarked)
  T.eq("or names it in a command", companions(uses(codeItem(0, 0, { codeItem(1, 5, nil, "<id>662</id>") }))), unmarked)
  T.eq("or runs on its event", companions(uses(codeItem(0, 0, { codeItem(1, 5) }), 662)), unmarked)
  T.eq("but when that has no lines left", companions(uses(codeItem(0, 0), 662)), marked)
  T.eq("and when programming is on others", companions(uses(codeItem(0, 0, { codeItem(1, 5) }), 6620)), marked)
  T.eq(
    "not when programming can't be read",
    companions(function()
      C4.GetAllCodeItems = nil
    end),
    unmarked
  )
  for name, answer in pairs({ ["with no events"] = { event_mgr = {} }, ["with nothing"] = {} }) do
    T.eq(
      "or is answered " .. name,
      companions(function()
        function C4:GetAllCodeItems()
          return answer
        end
      end),
      unmarked
    )
  end
  T.eq(
    "a driver of another kind isn't one",
    companions(function()
      devices[653].driverFileName = "other_light.c4z"
    end),
    unmarked
  )

  twoSets(light)
  driver(661, "Dummy Keys Light", "esphome_light.c4z")
  C4:Bind(ME, idOf("light", "light_" .. LIGHT[2]), 661, 5002, "ESPHOME_LIGHT")
  connect(NEW, light(NEW))
  T.eq("the only companion moves", connections(idOf("light", "light_" .. LIGHT[1])), "661/5002")
  T.eq("and keeps its name", devices[662].name, "Dummy Keys Light")
end

T.section("A blind companion setup added to a cover wired as a door")
for _, wired in ipairs({ 1, 2 }) do
  twoSets(door)
  driver(661, "Dummy Keys Door", "esphome_blind.c4z")
  driver(700, "Garage Door", "relays.c4z")
  local blind = idOf("cover", "blind_" .. DOOR[1])
  C4:Bind(ME, idOf("cover", "blind_" .. DOOR[2]), 661, 5002, "ESPHOME_BLIND")
  C4:Bind(ME, idOf("cover", "open_cover_" .. DOOR[wired]), 700, 1, "RELAY")
  connect(NEW, door(NEW))
  T.eq("moves to the first set, renamed", { connections(blind), devices[662].name }, {
    "661/5002",
    "Dummy Keys Door - DELETE",
  })
  T.eq("and what the relay is wired to keeps its name", devices[701].name, "Garage Door")
end
do
  twoSets(door)
  driver(661, "Dummy Keys Door", "esphome_blind.c4z")
  C4:Bind(ME, idOf("cover", "blind_" .. DOOR[2]), 661, 5002, "ESPHOME_BLIND")
  C4:Bind(ME, idOf("cover", "cover_closed_" .. DOOR[1]), 700, 2, "CONTACT_SENSOR")
  connect(NEW, door(NEW))
  T.eq("one on a cover with no relay connected keeps its name", devices[662].name, "Dummy Keys Door")

  twoSets(door)
  driver(661, "Den Shade", "esphome_blind.c4z")
  C4:Bind(ME, idOf("cover", "blind_" .. DOOR[2]), 661, 5002, "ESPHOME_BLIND")
  C4:Bind(ME, idOf("cover", "stop_cover_" .. DOOR[1]), 700, 3, "RELAY")
  connect(NEW, door(NEW))
  T.eq("and so does one the integrator named", devices[662].name, "Den Shade")
end

--- @param first any What programming the first event has: true for some, false for lines since removed.
--- @param second any
local function programmedButton(first, second)
  twoSets(button)
  local ids = { eventOf(BUTTON[1], "single"), eventOf(BUTTON[2], "single") }
  programmed[ids[1]], programmed[ids[2]] = first, second
  return ids[1], ids[2]
end
local function press(firmware)
  fired, sent = {}, {}
  onState({ key = BUTTON[firmware == OLD and 1 or 2], event_type = "single" }, ESPHomeProtoSchema.Message.EventResponse)
  return fired
end
local function eventNames()
  local names = {}
  for _, types in pairs(events:getEvents()) do
    for _, event in pairs(types) do
      names[event.eventId] = event.name
    end
  end
  return names
end

T.section("Two events")
for _, case in ipairs({
  { "neither used", nil, nil, 1 },
  { "neither used any more", false, false, 1 },
  { "the first used", true, nil, 1 },
  { "the second used", nil, true, 2 },
  { "the second used, and the first no more", false, true, 2 },
}) do
  for _, firmware in ipairs({ NEW, OLD }) do
    local ids = { programmedButton(case[2], case[3]) }
    connect(firmware, button(firmware))
    T.eq(case[1] .. ": one is left", eventNames(), { [ids[case[4]]] = "Wall Button: single" })
    T.eq("and a press fires it", press(firmware), { ids[case[4]] })
    connect(firmware, button(firmware))
    T.eq("at the next connect too", eventNames(), { [ids[case[4]]] = "Wall Button: single" })
  end
end
for _, firmware in ipairs({ NEW, OLD }) do
  local ids = { programmedButton(true, true) }
  local used, other = ids[firmware == NEW and 2 or 1], ids[firmware == NEW and 1 or 2]
  local both = { [used] = "Wall Button: single", [other] = "Wall Button: single - DELETE" }
  for _ = 1, 2 do
    connect(firmware, button(firmware))
    T.eq("both used: both are left", eventNames(), both)
    T.eq("a press fires the one it did", press(firmware), { used })
  end
  programmed[other] = false
  connect(firmware, button(firmware))
  T.eq("the other goes once programming lets go of it", eventNames(), { [used] = "Wall Button: single" })
end
do
  local first, second = programmedButton(true, nil)
  C4.GetCodeItems = nil
  connect(NEW, button(NEW))
  T.eq("programming that can't be read: both are left", TableLength(eventNames()), 2)
  T.eq("and a press fires the one it did", press(NEW), { second })
  C4.GetCodeItems = codeItems
  connect(NEW, button(NEW))
  T.eq("until it can be read", eventNames(), { [first] = "Wall Button: single" })
end
do
  local first, second = programmedButton(nil, true)
  for _, unread in ipairs({ first, second }) do
    C4.GetCodeItems = function(self, id, eventId)
      return eventId ~= unread and codeItems(self, id, eventId) or nil
    end
    connect(NEW, button(NEW))
    T.eq("one event that can't be read: a press fires the programmed one", press(NEW), { second })
    T.eq("and neither is renamed", { eventNames()[first], eventNames()[second] }, {
      "Wall Button: single",
      "Wall Button: single",
    })
  end
  C4.GetCodeItems = codeItems
  connect(NEW, button(NEW))
  T.eq("until both can", eventNames(), { [second] = "Wall Button: single" })
  T.eq("and it still fires", press(NEW), { second })
end

T.section("Two button links")
do
  local function links(first, second, firmware)
    twoSets(button)
    local ids = { idOf("event", "event_" .. BUTTON[1] .. ":single"), idOf("event", "event_" .. BUTTON[2] .. ":single") }
    if first then
      C4:Bind(first, 300, ME, ids[1], "BUTTON_LINK")
    end
    if second then
      C4:Bind(second, 300, ME, ids[2], "BUTTON_LINK")
    end
    connect(firmware, button(firmware))
    press(firmware)
    T.eq("a press goes to the first connection alone", sent, { ids[1] .. " DO_PUSH", ids[1] .. " DO_CLICK" })
    return ids[1], ids[2]
  end
  for _, case in ipairs({ { 800, nil, "800/300" }, { nil, 800, "800/300" }, { 800, 800, "800/300" }, { nil, nil, "" } }) do
    local first = links(case[1], case[2], NEW)
    T.eq("the load is on the first", connections(first), case[3])
    T.eq("the only one", count("event"), 1)
  end
  for _, firmware in ipairs({ NEW, OLD }) do
    local first, second = links(800, 801, firmware)
    local used, other = firmware == NEW and "801/300" or "800/300", firmware == NEW and "800/300" or "801/300"
    T.eq("with two loads the one in use is on the first", { connections(first), connections(second) }, { used, other })
    local kept = GetDeviceBindings(ME)[second]
    T.eq("and the other is renamed", kept and kept.name, "Wall Button single - DELETE")
    connect(firmware, button(firmware))
    T.eq("and stays", { connections(first), connections(second) }, { used, other })
    C4:Unbind(ME, second)
    connect(firmware, button(firmware))
    T.eq("until it is let go", count("event"), 1)
  end
end

T.section("Two button links that don't change places")
do
  local bind = C4.Bind
  for _, refused in ipairs({ 800, 801, "all of 800's" }) do
    twoSets(button)
    local first, second =
      idOf("event", "event_" .. BUTTON[1] .. ":single"), idOf("event", "event_" .. BUTTON[2] .. ":single")
    C4:Bind(800, 300, ME, first, "BUTTON_LINK")
    C4:Bind(801, 300, ME, second, "BUTTON_LINK")
    local target = refused == 801 and first or second
    function C4:Bind(provider, providerBinding, consumer, consumerBinding, class)
      local isRefused = refused == "all of 800's" and provider == 800
        or provider == refused and consumerBinding == target
      if not isRefused then
        return bind(self, provider, providerBinding, consumer, consumerBinding, class)
      end
    end
    connect(NEW, button(NEW))
    C4.Bind = bind
    T.eq("stay as they were", { connections(first), connections(second) }, { "800/300", "801/300" })
    press(NEW)
    T.eq("and the one in use works", sent, { second .. " DO_PUSH", second .. " DO_CLICK" })
    connect(NEW, button(NEW))
    T.eq("until they do", { connections(first), connections(second) }, { "801/300", "800/300" })
  end
end
do
  twoSets(function(firmware)
    return button(firmware, "double")
  end)
  local function id(set, eventType)
    return idOf("event", "event_" .. BUTTON[set] .. ":" .. eventType)
  end
  local first, second = id(1, "single"), id(2, "single")
  programmed[eventOf(BUTTON[1], "single")], programmed[eventOf(BUTTON[2], "single")] = true, true
  C4:Bind(800, 300, ME, first, "BUTTON_LINK")
  C4:Bind(801, 300, ME, second, "BUTTON_LINK")
  -- A later connection of another kind is kept, so the set is looked at again at every connect.
  connect(OLD, button(OLD, "double"))
  bindings:getOrAddDynamicBinding(
    "event",
    "event_" .. BUTTON[2] .. ":double",
    "CONTROL",
    true,
    "Wall Button double",
    "X"
  )
  C4:Bind(ME, id(2, "double"), 900, 1, "X")
  local renamed = { "Wall Button: single", "Wall Button: single - DELETE" }
  for _ = 1, 3 do
    connect(OLD, button(OLD, "double"))
    T.eq("a renamed one is not moved again", { connections(first), connections(second) }, { "800/300", "801/300" })
    T.eq("nor renamed again", GetDeviceBindings(ME)[second].name, "Wall Button single - DELETE")
    T.eq(
      "nor is an event",
      { eventNames()[eventOf(BUTTON[1], "single")], eventNames()[eventOf(BUTTON[2], "single")] },
      renamed
    )
  end
end

T.section("A device from before event entities had connections")
do
  twoSets(button)
  bindings:deleteBinding("event", "event_" .. BUTTON[1] .. ":single")
  C4:Bind(800, 300, ME, idOf("event", "event_" .. BUTTON[2] .. ":single"), "BUTTON_LINK")
  connect(NEW, button(NEW, "double"))
  T.eq("the load moves to a new one", connections(idOf("event", "event_" .. BUTTON[1] .. ":single")), "800/300")
  T.eq("and there is one for each press", count("event"), 2)
end

T.section("Nothing is removed that may be connected")
do
  local function both(what, change)
    twoSets(light)
    local second = idOf("light", "light_" .. LIGHT[2])
    C4:Bind(ME, second, 661, 5002, "ESPHOME_LIGHT")
    local restore = change()
    connect(NEW, light(NEW))
    T.eq(what, connections(second) .. " " .. count("light"), "661/5002 2")
    restore()
    connect(NEW, light(NEW))
    T.eq("until it can be", { count("light"), connections(idOf("light", "light_" .. LIGHT[1])) }, { 1, "661/5002" })
  end
  local get, bind = C4.GetBindingsByDevice, C4.Bind
  local function listsAs(fn)
    return function()
      C4.GetBindingsByDevice = fn
      return function()
        C4.GetBindingsByDevice = get
      end
    end
  end
  local function edited(edit)
    return listsAs(function(self, id)
      local answer = get(self, id)
      for i = #answer.bindings, 1, -1 do
        edit(answer.bindings, i)
      end
      return answer
    end)
  end
  local function whenRead(change)
    return function()
      local restore = change()
      local connectionsNow = connections
      connections = function(id)
        restore()
        local out = connectionsNow(id)
        change()
        return out
      end
      return function()
        connections = connectionsNow
        restore()
      end
    end
  end
  both(
    "connections can't be listed",
    whenRead(listsAs(function()
      return {}
    end))
  )
  both(
    "the connection isn't listed",
    whenRead(edited(function(all, i)
      table.remove(all, i)
    end))
  )
  both(
    "it is connected to something unlisted",
    whenRead(edited(function(all, i)
      all[i].boundconsumers = nil
    end))
  )
  both("the controller doesn't move it", function()
    C4.Bind = function() end
    return function()
      C4.Bind = bind
    end
  end)
  both("the device doesn't tell its version", function()
    local info = ESPHomeClient.getDeviceInfo
    function ESPHomeClient:getDeviceInfo()
      return info(self):next(function(deviceInfo)
        deviceInfo.esphome_version = nil
        return deviceInfo
      end)
    end
    return function()
      ESPHomeClient.getDeviceInfo = info
    end
  end)
end

T.section("The set in use stays in use while connections can't be listed")
do
  twoSets(light)
  local second = idOf("light", "light_" .. LIGHT[2])
  local get = C4.GetBindingsByDevice
  C4.GetBindingsByDevice = function()
    return {}
  end
  connect(NEW, light(NEW))
  C4.GetBindingsByDevice = get
  calls = {}
  local handler = RFP[second]
  handler(second, "ENTITY_COMMAND", { body = SerializeSafe({ state = true }) }, {})
  T.eq("commands on it reach the light", calls[1] and calls[1].key, LIGHT[2])
  T.eq("and it is the one recorded", persistedRef("light", "0:Light"), tostring(LIGHT[2]))
end

T.section("An entity that can't be merged whole stays on the set in use")
do
  local bind = C4.Bind
  twoSets(door)
  local ids = {}
  for set = 1, 2 do
    ids[set] = {
      open = idOf("cover", "open_cover_" .. DOOR[set]),
      close = idOf("cover", "close_cover_" .. DOOR[set]),
      stop = idOf("cover", "stop_cover_" .. DOOR[set]),
    }
  end
  local names = { open = 1, close = 2, stop = 3 }
  for name, index in pairs(names) do
    C4:Bind(ME, ids[2][name], 700, index, "RELAY")
  end
  local function wiring(set)
    return { connections(ids[set].open), connections(ids[set].close), connections(ids[set].stop) }
  end
  local function works(set, what)
    for name in pairs(names) do
      calls = {}
      local handler = RFP[ids[set][name]]
      T.truthy(what .. ": " .. name .. " has a handler", handler)
      if handler ~= nil then
        handler(ids[set][name], "CLOSE", {}, {})
      end
      T.eq("and reaches the door", calls[1] and calls[1].key, DOOR[2])
    end
  end
  for _, fails in ipairs({ "refuses", "raises" }) do
    for name in pairs(names) do
      function C4:Bind(provider, id, ...)
        if id ~= ids[1][name] then
          return bind(self, provider, id, ...)
        elseif fails == "raises" then
          error("no")
        end
      end
      for id in pairs(TableDeepCopy(RFP)) do
        RFP[id] = nil
      end
      connect(NEW, door(NEW))
      C4.Bind = bind
      T.eq("one relay " .. fails .. ": all are where they were", { wiring(1), wiring(2) }, {
        { "", "", "" },
        { "700/1", "700/2", "700/3" },
      })
      works(2, "the door still works")
    end
  end
  connect(NEW, door(NEW))
  T.eq("and all move once they can", wiring(1), { "700/1", "700/2", "700/3" })
  T.eq("off the second set, which is gone", count("cover"), 6)
  works(1, "and work there")
end
do
  twoSets(light)
  driver(653, "Porch", "esphome_light.c4z")
  driver(661, "Dummy Keys Light", "esphome_light.c4z")
  C4:Bind(ME, idOf("light", "light_" .. LIGHT[1]), 653, 5002, "ESPHOME_LIGHT")
  C4:Bind(ME, idOf("light", "light_" .. LIGHT[2]), 661, 5002, "ESPHOME_LIGHT")
  local rename = C4.RenameDevice
  function C4:RenameDevice()
    error("no")
  end
  for _, key in ipairs({ "1001", "5001" }) do
    bindings:getOrAddDynamicBinding("light", "light_" .. key, "PROXY", true, "Lamp", "ESPHOME_LIGHT")
  end
  connect(NEW, light(NEW), { "Light", { name = "Lamp", key = 5001 } })
  C4.RenameDevice = rename
  T.eq("a companion that can't be renamed doesn't keep the next entity from merging", count("light"), 2)
  T.eq(
    "a companion that can't be renamed has moved",
    connections(idOf("light", "light_" .. LIGHT[1])),
    "653/5002 661/5002"
  )
  T.eq("and its light is on the first set", persistedRef("light", "0:Light"), tostring(LIGHT[1]))
end

for _, fails in ipairs({ "moved", "read" }) do
  twoSets(light)
  local first, live = idOf("light", "light_" .. LIGHT[1]), idOf("light", "light_" .. LIGHT[2])
  bindings:getOrAddDynamicBinding("light", "light_77", "PROXY", true, "Light", "ESPHOME_LIGHT")
  C4:Bind(ME, live, 661, 5002, "ESPHOME_LIGHT")
  local bind, get = C4.Bind, C4.GetBindingsByDevice
  if fails == "moved" then
    C4.Bind = function() end
  else
    function C4:GetBindingsByDevice(id)
      local answer = get(self, id)
      for _, binding in ipairs(answer.bindings) do
        if binding.bindingid == live then
          binding.boundconsumers = nil
        end
      end
      return answer
    end
  end
  connect(NEW, light(NEW))
  C4.Bind, C4.GetBindingsByDevice = bind, get
  T.eq("no third set is merged when the one in use can't be " .. fails, { connections(live), count("light") }, {
    "661/5002",
    3,
  })
  T.eq("and the entity stays on that", persistedRef("light", "0:Light"), tostring(LIGHT[2]))
  connect(NEW, light(NEW))
  T.eq("until all can be", { connections(first), count("light") }, { "661/5002", 1 })
end

do
  -- A cover refreshes the driver when its connections change, as Director says when a merge moves them.
  local bind = C4.Bind
  twoSets(door)
  local open, close = idOf("cover", "open_cover_" .. DOOR[2]), idOf("cover", "close_cover_" .. DOOR[2])
  C4:Bind(ME, open, 700, 1, "RELAY")
  C4:Bind(ME, close, 700, 2, "RELAY")
  local tried = 0
  function C4:Bind(provider, id, ...)
    tried = tried + 1
    if id ~= idOf("cover", "close_cover_" .. DOOR[1]) then
      return bind(self, provider, id, ...)
    end
  end
  connect(NEW, door(NEW))
  local first = tried
  T.truthy("a relay that doesn't move is tried", first > 0)
  RefreshStatus()
  T.eq("and not again at once", tried, first)
  T.eq("it stays where it was", { connections(open), connections(close) }, { "700/1", "700/2" })
  C4.Bind = bind
  connect(NEW, door(NEW))
  T.eq("until later", { count("cover"), connections(idOf("cover", "close_cover_" .. DOOR[1])) }, { 6, "700/2" })
end
do
  local get, bind, tried = C4.GetBindingsByDevice, C4.Bind, 0
  twoSets(door)
  C4:Bind(ME, idOf("cover", "open_cover_" .. DOOR[2]), 700, 1, "RELAY")
  C4:Bind(ME, idOf("cover", "close_cover_" .. DOOR[2]), 700, 2, "RELAY")
  C4:Bind(ME, idOf("cover", "stop_cover_" .. DOOR[2]), 700, 3, "RELAY")
  for _, name in ipairs({ "open", "close", "stop" }) do
    for set = 1, 2 do
      local unread = idOf("cover", name .. "_cover_" .. DOOR[set])
      function C4:GetBindingsByDevice(id)
        local answer = get(self, id)
        for _, binding in ipairs(answer.bindings) do
          if binding.bindingid == unread then
            binding.isbound, binding.boundconsumers = true, nil
          end
        end
        return answer
      end
      function C4:Bind()
        tried = tried + 1
      end
      connect(NEW, door(NEW))
      C4.GetBindingsByDevice, C4.Bind = get, bind
    end
  end
  T.eq("nothing moves while one of an entity's connections can't be read", tried, 0)
end

T.section("Large devices")
do
  local entities = {}
  twoSets(light)
  for i = 1, 200 do
    entities[i] = { "Light", { name = "Lamp " .. i, key = 1000 + i } }
    for _, key in ipairs({ 1000 + i, 5000 + i }) do
      bindings:getOrAddDynamicBinding("light", "light_" .. key, "PROXY", true, "Lamp " .. i, "ESPHOME_LIGHT")
    end
  end
  local get, asked = C4.GetBindingsByDevice, 0
  function C4:GetBindingsByDevice(...)
    asked = asked + 1
    return get(self, ...)
  end
  listing, version = entities, NEW
  RefreshStatus()
  C4.GetBindingsByDevice = get
  T.eq("every second set is merged", count("light"), 202)
  T.truthy("asking for the connections a few times, not for each light: " .. asked, asked < 20)
end

T.section("What isn't a second set is left alone")
do
  -- An unnamed switch since removed, saved with no name as the one listed is, on firmware that never renumbered.
  twoSets(light)
  for _, key in ipairs({ "11", "12" }) do
    bindings:getOrAddDynamicBinding("switch", "switch_" .. key, "PROXY", true, "", "RELAY")
  end
  C4:Bind(ME, idOf("switch", "switch_11"), 701, 1, "RELAY")
  C4:Bind(ME, idOf("switch", "switch_12"), 702, 1, "RELAY")
  connect(OLD, light(OLD), { "Switch", { name = "", key = 12 } })
  T.eq(
    "a removed unnamed entity's",
    { connections(idOf("switch", "switch_11")), connections(idOf("switch", "switch_12")) },
    {
      "701/1",
      "702/1",
    }
  )
  -- Of two unnamed switches listed, either can have made the set that neither reports.
  bindings:reset()
  EntityRefs.reset()
  ShimResetDynamicBindings()
  for _, key in ipairs({ "11", "12" }) do
    bindings:getOrAddDynamicBinding("switch", "switch_" .. key, "PROXY", true, "", "RELAY")
  end
  C4:Bind(ME, idOf("switch", "switch_11"), 701, 1, "RELAY")
  C4:Bind(ME, idOf("switch", "switch_12"), 702, 1, "RELAY")
  connect(NEW, { "Switch", { name = "", key = 12 } }, { "Switch", { name = "", key = 13, device_id = 7 } })
  T.eq("one of two unnamed entities'", connections(idOf("switch", "switch_12")), "702/1")
end
do
  twoSets(light)
  bindings:getOrAddDynamicBinding("light", "light_" .. LIGHT[2] .. "@7", "PROXY", true, "Light", "ESPHOME_LIGHT")
  bindings:deleteBinding("light", "light_" .. LIGHT[1])
  merge({
    { entity_type = "light", device_id = 7, ref = tostring(LIGHT[2]), name = "Light", given_name = "Light" },
  }, NEW)
  T.eq("one for the same key", count("light"), 2)
end
do
  local function save(ref, name)
    bindings:getOrAddDynamicBinding("light", "light_" .. ref, "PROXY", true, name, "ESPHOME_LIGHT")
  end
  twoSets(light)
  save("5", "Lamp")
  save("6", "Light 2")
  save("4085857283@7", "Light")
  save("9@7", "Light")
  connect(NEW, light(NEW))
  T.eq("another name, another sub-device's", {
    idOf("light", "light_5") ~= nil,
    idOf("light", "light_6") ~= nil,
    idOf("light", "light_9@7") ~= nil,
    count("light"),
  }, { true, true, true, 5 })
  twoSets(light)
  connect(NEW, light(NEW), { "Light", { name = "Other", key = LIGHT[1] } })
  T.truthy("another entity's", idOf("light", "light_" .. LIGHT[1]) and idOf("light", "light_" .. LIGHT[2]))
end

T.section("A device still connects when its sets can't be merged")
do
  twoSets(light)
  require("esphome.duplicate_sets").merge = function()
    error("no")
  end
  onState = nil
  connect(NEW, light(NEW))
  require("esphome.duplicate_sets").merge = merge
  T.truthy("its states are subscribed to", onState)
end

T.eq("the rig's own functions are back", { EntityRefs.record == record, EntityRefs.keep == keep }, { true, true })
T.finish()
