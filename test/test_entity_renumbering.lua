-- ESPHome 2026.12 numbers a device's entities anew, so after that update every entity comes with another key. Each
-- keeps the connections, events and companion driver it had, on either firmware, while commands and states use the key
-- the device reports. The keys here are the ones real firmware gives these names.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_entity_renumbering.lua

local T = require("testlib")

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local F = require("c4_fixtures")
local pb = require("protobuf")
local deferred = require("deferred")
local bindings = require("lib.bindings")
local events = require("lib.events")
local CompanionSetup = require("esphome.companion_setup")
local EntityRefs = require("esphome.entity_refs")
local ESPHomeClient = require("esphome.client")
local ESPHomeProtoSchema = require("esphome.proto_schema")

local file = assert(io.open(F.repoRoot() .. "/drivers/esphome/driver.xml", "r"))
F.seedProperties(file:read("*a"))
file:close()

function C4:GetDriverConfigInfo()
  return ""
end
function C4:GetDevicesByC4iName()
  return {}
end
function C4:UpdatePropertyList() end

local KITCHEN, BEDROOM = 662577719, 385580919

--- Each name's key: before ESPHome 2026.12, and since.
local KEYS = {
  ["Light"] = { 1935470627, 4085857283 },
  ["Door"] = { 1877847629, 3531097517 },
  ["door"] = { 1877847629, 1877847629 },
  ["Shade"] = { 3221775204, 1077297732 },
  ["Motion"] = { 2012559111, 1282127463 },
  ["Learn"] = { 2830927257, 686450041 },
  ["Garage Temperature"] = { 860520201, 2046730556 },
  ["Wall Button"] = { 2286074168, 31254615 },
  ["Status"] = { 939730931, 3720358995 },
  ["Ring"] = { 2598345275, 4251595163 },
  ["Lock remotes"] = { 3384849312, 162874157 },
  ["porch"] = { 2157048949, 2157048949 },
  ["Küche Öl"] = { 3368411519, 3976934880 },
  ["Thermostat"] = { 816166854, 2680152614 },
  ["Ceiling Fan"] = { 1678634752, 2612273589 },
  ["Water Heater"] = { 428570838, 1278684273 },
  ["Gate"] = { 1121922920, 2816749512 },
  -- The unnamed switch, by the device's own name.
  ["Dummy Keys"] = { 3108880474, 2892269185 },
}
local OLD, NEW = 1, 2

local DEVICE = {
  { "Cover", { name = "Door", supports_stop = true } },
  { "Cover", { name = "Shade", device_class = "shade", supports_position = true, supports_tilt = true } },
  { "Light", { name = "Light" } },
  { "Light", { name = "porch" } },
  { "Light", { name = "Küche Öl" } },
  { "BinarySensor", { name = "Motion" } },
  { "Button", { name = "Ring" } },
  { "Switch", { name = "Learn" } },
  { "Switch", {} },
  { "Lock", { name = "Lock remotes" } },
  { "Sensor", { name = "Garage Temperature", device_class = "temperature", unit_of_measurement = "°C" } },
  { "Event", { name = "Wall Button", event_types = { "single", "double" } } },
  { "Climate", { name = "Thermostat" } },
  { "Fan", { name = "Ceiling Fan", supported_speed_count = 3 } },
  { "WaterHeater", { name = "Water Heater" } },
  { "BinarySensor", { name = "Status", device_id = KITCHEN } },
  { "BinarySensor", { name = "Status", device_id = BEDROOM } },
}

local subDevices = { { device_id = KITCHEN, name = "Kitchen" }, { device_id = BEDROOM, name = "Bedroom" } }
local client, listing, version, onState
local calls, sent = {}, {}

function ESPHomeClient:isConnected()
  return true
end
function ESPHomeClient:getDeviceInfo()
  self._deviceInfo = {
    name = "dummy-keys",
    friendly_name = "Dummy Keys",
    devices = subDevices,
    esphome_version = version,
  }
  return deferred.new():resolve(self._deviceInfo)
end
function ESPHomeClient:subscribeStates(callback)
  onState = callback
  return deferred.new():resolve(nil)
end
function ESPHomeClient:callServiceMethod(method, body)
  client = self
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

--- The device connects on the firmware given and lists its entities.
local function connect(firmware, device)
  listing, version = {}, firmware == OLD and "2026.11.3" or "2026.12.3"
  for i, entity in ipairs(device or DEVICE) do
    local message = { key = entity[2].key or KEYS[entity[2].name or "Dummy Keys"][firmware] }
    for k, v in pairs(entity[2]) do
      message[k] = v
    end
    listing[i] = { entity[1], message }
  end
  RefreshStatus()
end

--- Every connection by name with its id, and every event by name with its own.
local function made()
  local out, twice = {}, {}
  local function add(name, id)
    twice[#twice + 1] = out[name] and name or nil
    out[name] = id
  end
  for namespace, keys in pairs(bindings:getBindings()) do
    for _, binding in pairs(keys) do
      add(namespace .. ": " .. binding.displayName, binding.bindingId)
    end
  end
  for _, keys in pairs(events:getEvents()) do
    for _, event in pairs(keys) do
      add("event " .. event.name, event.eventId)
    end
  end
  T.eq("no two have one name", twice, {})
  return out
end

--- The id of the one connection with a name.
local function idOf(namespace, displayName)
  return made()[namespace .. ": " .. displayName]
end

local function reset()
  ShimResetDynamicBindings()
  bindings:reset()
  events:reset()
  EntityRefs.reset()
end

for _, direction in ipairs({ { OLD, NEW, "updated to 2026.12" }, { NEW, OLD, "put back on older firmware" } }) do
  T.section("A device " .. direction[3] .. " keeps every connection and event, and gets no new one")
  reset()
  connect(direction[1])
  local before = made()
  T.eq("it had them all", TableLength(before), 32)
  connect(direction[2])
  T.eq("the same ones", made(), before)
  connect(direction[2])
  T.eq("and at the next connect", made(), before)
  connect(direction[1])
  T.eq("and back on the first firmware", made(), before)
end

T.section("A renumbered entity counts as set up, so it gets no second companion driver")
do
  local function needs()
    local out = {}
    for _, need in ipairs(CompanionSetup.needs(client, client.listed)) do
      out[need.key] = need.binding
    end
    return out
  end
  reset()
  connect(OLD)
  local before = needs()
  T.truthy("a light takes one", before["light:light_1935470627"])
  connect(NEW)
  T.eq("the same ones on the same connections", needs(), before)
end

T.section("Commands and states use the key the device reports")
do
  reset()
  connect(OLD)
  local open, motion = idOf("cover", "Open Door"), idOf("binary_sensor", "Motion")
  local kitchen, bedroom = idOf("binary_sensor", "Kitchen Status"), idOf("binary_sensor", "Status")
  connect(NEW)
  calls = {}
  RFP[open](open, "CLOSE", {}, {})
  T.eq("a door command", calls[1] and calls[1].key, KEYS["Door"][NEW])

  local schema = ESPHomeProtoSchema.Message.BinarySensorStateResponse
  local function state(name, deviceId)
    sent = {}
    onState({ key = KEYS[name][NEW], device_id = deviceId, state = true }, schema)
    return sent
  end
  T.eq("a sensor's state reaches its old connection", state("Motion"), { motion .. " STATE_CLOSED" })
  T.eq("and a sub-device's, its own", state("Status", KITCHEN), { kitchen .. " STATE_CLOSED" })
  T.eq("not its twin's", state("Status", BEDROOM), { bedroom .. " STATE_CLOSED" })
end

T.section("Names that 2026.12 tells apart by case alone")
do
  reset()
  connect(OLD, { { "Light", { name = "Door" } } })
  local door = idOf("light", "Door")
  -- "door" comes with the key "Door" had.
  for _, order in ipairs({ { "door", "Door" }, { "Door", "door" } }) do
    connect(NEW, { { "Light", { name = order[1] } }, { "Light", { name = order[2] } } })
    T.eq("the first keeps its connection", idOf("light", "Door"), door)
    T.truthy("the other gets its own", idOf("light", "door") and idOf("light", "door") ~= door)
  end
end

T.section("A renamed entity")
do
  reset()
  connect(OLD, { { "Light", { name = "Door" } } })
  local door = idOf("light", "Door")
  connect(OLD, { { "Light", { name = "door" } } })
  T.eq("keeps its connection when its key stays the same", made(), { ["light: door"] = door })
  connect(NEW, { { "Light", { name = "Gate" } } })
  T.truthy("gets a new one when its name and key both change", idOf("light", "Gate") ~= door)
end

T.section("Saved connections that are no entity's, or have no name, are passed over")
do
  reset()
  bindings:getOrAddDynamicBinding("light", "light_7", "PROXY", true, "Light", "ESPHOME_LIGHT")
  local persist = require("lib.persist")
  local saved = persist:get("ConnectionBindings", {})
  saved.light[1] = { bindingId = 6001, displayName = "Light" }
  saved.light["light_8"] = "x"
  saved.light["light_10"] = { bindingId = "x", displayName = 5 }
  saved.light["light_9"] = { key = "light_9" }
  saved.light["Light"] = { bindingId = 6000, displayName = "Light", type = "PROXY", class = "X", provider = true }
  saved.fan = "x"
  persist:set("ConnectionBindings", saved)
  local entity = { entity_type = "light", key = 5, ref = "5", name = "Light", names = { "Light" } }
  local nameless = { entity_type = "light", key = 6, ref = "6" }
  local fan = { entity_type = "fan", key = 4, ref = "4", name = "Fan", names = { "Fan" } }
  EntityRefs.keep({ entity, nameless, fan })
  T.eq("the light finds its connection", entity.ref, "7")
  T.eq("an entity with no name keeps its own ref", nameless.ref, "6")
  T.eq("and so does one whose type's connections can't be read", fan.ref, "4")
  for _, records in ipairs({ "x", { light = "x" }, { light = { ["0:"] = 5, [3] = {} } } }) do
    persist:set("EntityRefs", records)
    local again =
      { entity_type = "light", key = 5, ref = "5", name = "Light", names = { "Light" }, given_name = "Light" }
    EntityRefs.keep({ again })
    T.eq("records that can't be read are passed over", again.ref, "7")
  end
end

T.section("Two entities never share a ref")
do
  reset()
  -- What is left of a cover that lost its stop, and was then renamed in case alone.
  local function save(key, name)
    bindings:getOrAddDynamicBinding("cover", key, "PROXY", true, name, "RELAY")
  end
  save("stop_cover_1877847629", "Stop Door")
  save("open_cover_1877847629", "Open door")
  local renamed = { entity_type = "cover", key = 1877847629, ref = "1877847629", name = "door", names = { "door" } }
  local new = { entity_type = "cover", key = 3531097517, ref = "3531097517", name = "Door", names = { "Door" } }
  EntityRefs.keep({ new, renamed })
  T.eq("the renamed one keeps the connections it uses", renamed.ref, "1877847629")
  T.eq("the new one gets its own", new.ref, "3531097517")
end

T.section("An event's type is told from its name, whatever is in either")
do
  reset()
  local function event(ref, name, eventType)
    bindings:getOrAddDynamicBinding("event", "event_" .. ref .. ":" .. eventType, "CONTROL", false, name, "BUTTON_LINK")
  end
  event("11", "Bell long press", "long press")
  event("12", "Bell long press 2", "press 2")
  local bell = { entity_type = "event", key = 1, ref = "1", name = "Bell" }
  local long = { entity_type = "event", key = 2, ref = "2", name = "Bell long" }
  EntityRefs.keep({ bell, long })
  T.eq("each finds its own", { bell.ref, long.ref }, { "11", "12" })
end

T.section("Every connection an entity has tells its name")
do
  for _, entity in ipairs({ DEVICE[1], DEVICE[2], DEVICE[3], DEVICE[8], DEVICE[12] }) do
    reset()
    connect(OLD, { entity })
    local kind, name = client.listed[1].entity_type, entity[2].name
    local ref = client.listed[1].ref
    local saved = TableDeepCopy(bindings:getDynamicBindings(kind))
    for key, binding in pairs(saved) do
      reset()
      bindings:getOrAddDynamicBinding(kind, key, "CONTROL", true, binding.displayName, "RELAY")
      local renumbered = { entity_type = kind, key = 1, ref = "1", name = name, names = { name } }
      EntityRefs.keep({ renumbered })
      T.eq(binding.displayName, renumbered.ref, ref)
    end
  end
end

T.section("The driver and the device are updated between two connects")
do
  reset()
  -- What the driver saved for "Door" before it kept records.
  bindings:getOrAddDynamicBinding("light", "light_1877847629", "PROXY", true, "Door", "ESPHOME_LIGHT")
  local door = idOf("light", "Door")
  connect(NEW, { { "Light", { name = "door" } }, { "Light", { name = "Door" } } })
  T.eq("an added entity doesn't get the connection its key had", idOf("light", "Door"), door)

  reset()
  events:getOrAddEvent("event_2286074168", "single", "Wall Button: single", "")
  connect(NEW, { { "Event", { name = "Wall Button", event_types = { "single" } } } })
  T.eq("an event saved with no connection is found", TableLength(events:getEvents()), 1)

  reset()
  bindings:getOrAddDynamicBinding("switch", "switch_3108880474", "CONTROL", true, "", "RELAY")
  connect(NEW, { { "Switch", {} } })
  T.eq("the unnamed entity is found", client.listed[1].ref, "3108880474")

  reset()
  bindings:getOrAddDynamicBinding(
    "cover",
    "cover_open_1877847629",
    "CONTROL",
    true,
    "Door (Cover) Open",
    "CONTACT_SENSOR"
  )
  connect(NEW, { { "Cover", { name = "Door" } } })
  T.eq("a name made up for an entity finds it", client.listed[1].ref, "1877847629")
end

T.section("An entity stays on its connections whatever happens to the others")
do
  local kitchen = { "BinarySensor", { name = "Status", device_id = KITCHEN } }
  local bedroom = { "BinarySensor", { name = "Status", device_id = BEDROOM } }
  local named = { "BinarySensor", { name = "Kitchen Status", key = 4242 } }
  for firmware = OLD, NEW do
    reset()
    connect(OLD, { kitchen, bedroom })
    local before = { client.listed[1].ref, client.listed[2].ref }
    T.truthy("the twins have refs of their own", before[1] ~= before[2])
    connect(firmware, { kitchen, bedroom, named })
    T.eq("one named like a twin is added", { client.listed[1].ref, client.listed[2].ref }, before)
    T.eq("and gets its own", client.listed[3].ref, "4242")
    connect(firmware, { bedroom, kitchen })
    T.eq("it is removed, and the twins trade places", { client.listed[2].ref, client.listed[1].ref }, before)
    subDevices[1].name = "Pantry"
    connect(firmware, { kitchen, bedroom })
    subDevices[1].name = "Kitchen"
    T.eq("a sub-device is renamed", { client.listed[1].ref, client.listed[2].ref }, before)
    connect(firmware, { bedroom })
    subDevices[1].name = "Attic"
    connect(firmware, { kitchen, bedroom })
    subDevices[1].name = "Kitchen"
    T.eq("a twin is gone for a while", { client.listed[1].ref, client.listed[2].ref }, before)
    connect(firmware, { kitchen })
    T.eq("a twin is removed", client.listed[1].ref, before[1])
    connect(firmware, { kitchen })
    T.eq("and stays removed", client.listed[1].ref, before[1])
  end
end

T.section("Sub-devices' connections when the driver and the device are updated between two connects")
do
  reset()
  local function save(ref, name)
    bindings:getOrAddDynamicBinding("binary_sensor", "binary_sensor_" .. ref, "CONTROL", true, name, "CONTACT_SENSOR")
  end
  save("939730931@" .. KITCHEN, "Kitchen Status")
  save("939730931", "Status")
  local added = { "BinarySensor", { name = "Kitchen Status", key = 4242 } }
  local bedroom = { "BinarySensor", { name = "Status", device_id = BEDROOM } }
  local kitchen = { "BinarySensor", { name = "Status", device_id = KITCHEN } }
  connect(NEW, { added, kitchen, bedroom })
  local refs = {}
  for i, entity in ipairs(client.listed) do
    refs[i] = entity.ref
  end
  T.eq("an added entity doesn't get a sub-device's", refs, { "4242", "939730931@" .. KITCHEN, "939730931" })

  -- With that sub-device's gone, its connection still isn't another's.
  reset()
  save("939730931@" .. KITCHEN, "Kitchen Status")
  connect(NEW, { added })
  T.eq("nor one that is gone", client.listed[1].ref, "4242")

  reset()
  save("939730931@" .. KITCHEN, "Kitchen Status")
  save("939730931", "Status")
  for _ = 1, 2 do
    connect(OLD, { kitchen })
    T.eq("one whose twin is gone stays on what its key has", client.listed[1].ref, "939730931")
  end
  connect(OLD, { { "BinarySensor", { name = "Status" } }, kitchen })
  T.eq("and still does when it has a twin again", client.listed[2].ref, "939730931")
end

T.section("A second set of connections")
do
  reset()
  local function save(ref)
    bindings:getOrAddDynamicBinding("light", "light_" .. ref, "PROXY", true, "Light", "ESPHOME_LIGHT")
  end
  save("8")
  save("9")
  connect(NEW, { { "Light", { name = "Light" } } })
  T.eq("of two for other keys, the later one is used", client.listed[1].ref, "9")

  -- The main device's "Status" is removed and leaves its connection, which is no second one of the twin's.
  reset()
  connect(OLD, { { "BinarySensor", { name = "Status" } } })
  connect(
    NEW,
    { { "BinarySensor", { name = "Status" } }, { "BinarySensor", { name = "Status", device_id = KITCHEN } } }
  )
  local twin = client.listed[2].ref
  connect(OLD, { { "BinarySensor", { name = "Status", device_id = KITCHEN } } })
  T.eq("another entity's isn't one", client.listed[1].ref, twin)
end

T.section("An entity added with the name and key of another gets its own connections")
do
  reset()
  local kitchen = { "BinarySensor", { name = "Status", device_id = KITCHEN } }
  connect(OLD, { kitchen })
  connect(OLD, { { "BinarySensor", { name = "Status" } }, kitchen })
  T.eq("the first keeps those it has", client.listed[2].ref, "939730931")
  T.eq("the other gets its own", client.listed[1].ref, "939730931@0")
end

T.section("Which of two unnamed entities had a connection saved with no name isn't guessed")
do
  reset()
  bindings:getOrAddDynamicBinding("switch", "switch_7", "CONTROL", true, "", "RELAY")
  connect(NEW, { { "Switch", {} }, { "Switch", { device_id = KITCHEN, key = 4343 } } })
  T.eq("both get their own", { client.listed[1].ref, client.listed[2].ref }, { "2892269185", "4343" })
end

T.section("Reset Driver forgets the refs")
do
  reset()
  connect(OLD, { { "Light", { name = "Light" } } })
  connect(NEW, { { "Light", { name = "Light" } } })
  T.eq("kept until then", client.listed[1].ref, "1935470627")
  EC.Reset_Driver({ ["Are You Sure?"] = "Yes" })
  T.eq("the light starts over", client.listed[1].ref, "4085857283")
end

T.section("A device still connects when its saved connections can't be looked up")
do
  reset()
  local keep = EntityRefs.keep
  function EntityRefs.keep()
    error("no")
  end
  onState = nil
  connect(OLD, { { "Light", { name = "Light" } } })
  EntityRefs.keep = keep
  T.truthy("its states are subscribed to", onState)
  T.truthy("and its connections made", idOf("light", "Light"))
end

T.finish()
