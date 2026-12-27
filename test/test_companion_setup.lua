--- The ESPHome driver gives the device's entities their companion drivers: by itself once for each entity found for
--- the first time, and for every entity from Auto Setup.

local T = require("testlib")
local F = require("c4_fixtures")

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
function RefreshNavs() end

local HERE = debug.getinfo(1, "S").source:match("^@(.*)/") or "."
local DRIVER = HERE .. "/../drivers/esphome/driver.lua"

local bindings = require("lib.bindings")
local companions = require("lib.companions")
local deferred = require("deferred")
local ESPHomeClient = require("esphome.client")
local CompanionSetup = require("esphome.companion_setup")

local ME = C4:GetDeviceID()
local PORCH, LIVING = 100, 110
local LIGHT, CLIMATE, BLIND, YALE = "esphome_light.c4z", "esphome_climate.c4z", "esphome_blind.c4z", "esphome_yale.c4z"
local FAN3R = "esphome_fan_3_speed_reverse.c4z"

Properties["Driver Status"] = ""
function C4:GetDriverConfigInfo()
  return ""
end
function C4:UpdatePropertyList() end
local status
local updateProperty = C4.UpdateProperty
function C4:UpdateProperty(name, value)
  if name == "Driver Status" then
    status = value
  end
  return updateProperty(self, name, value)
end

--- The device's name, by sub-device id; the main device is nil.
local deviceNames = { [7] = "Garage Node" }
local client = setmetatable({}, { __index = ESPHomeClient })
function client:getDeviceName(deviceId)
  return deviceNames[deviceId] or "Porch Node"
end

--- A project with two rooms and the companions given, each with its proxy one id above it; this driver is on the
--- porch.
--- @param devices? table<integer, table>
local function project(devices)
  local all = {
    [PORCH] = { deviceName = "Porch", driverFileName = "roomdevice.c4i" },
    [LIVING] = { deviceName = "Living Room", driverFileName = "roomdevice.c4i" },
  }
  for id, device in pairs(devices or {}) do
    device.proxies = { [id + 1] = true }
    all[id] = device
    all[id + 1] = { deviceName = device.deviceName, driverFileName = "proxy.c4i", roomId = device.roomId }
  end
  ShimSetDevices(all)
  ShimSetRoom(PORCH)
  ShimSetDriverFiles({
    LIGHT,
    CLIMATE,
    BLIND,
    YALE,
    FAN3R,
    "esphome_bthome.c4z",
    "esphome_govee.c4z",
    "esphome_serenescent.c4z",
    "esphome_switchbot.c4z",
    "esphome_navigator.c4z",
  })
end

--- @param needs CompanionNeed[]
--- @return table<string, CompanionNeed>
local function byKey(needs)
  local all = {}
  for _, need in ipairs(needs) do
    all[need.key] = need
  end
  return all
end

local ENTITIES = {
  { entity_type = "light", key = 1, ref = "porch_light", name = "Porch Node Light" },
  { entity_type = "light", key = 2, ref = "status_led", name = "Status LED", entity_category = 2 },
  { entity_type = "light", key = 3, ref = "hidden", name = "Hidden", disabled_by_default = true },
  { entity_type = "climate", key = 4, ref = "living_room_heat", name = "Living Room Heat" },
  {
    entity_type = "fan",
    key = 5,
    ref = "ceiling",
    name = "Ceiling",
    supported_speed_count = 3,
    supports_direction = true,
  },
  { entity_type = "fan", key = 6, ref = "big", name = "Big Fan", supported_speed_count = 9 },
  { entity_type = "cover", key = 7, ref = "shade", name = "Shade", supports_tilt = true },
  { entity_type = "switch", key = 8, ref = "pump", name = "Pump" },
  { entity_type = "light", key = 9, ref = "garage_light", name = "Light", device_id = 7 },
}

--- Gives each entity the connections the driver makes for it when the device lists it.
local function connect()
  ShimResetDynamicBindings()
  bindings:reset()
  bindings:getOrAddDynamicBinding("light", "light_porch_light", "PROXY", true, "Porch Light", "ESPHOME_LIGHT")
  bindings:getOrAddDynamicBinding("light", "light_status_led", "PROXY", true, "Status LED", "ESPHOME_LIGHT")
  bindings:getOrAddDynamicBinding("light", "light_hidden", "PROXY", true, "Hidden", "ESPHOME_LIGHT")
  bindings:getOrAddDynamicBinding("light", "light_garage_light", "PROXY", true, "Light", "ESPHOME_LIGHT")
  bindings:getOrAddDynamicBinding(
    "climate",
    "climate_living_room_heat",
    "PROXY",
    true,
    "Living Room Heat",
    "ESPHOME_CLIMATE"
  )
  bindings:getOrAddDynamicBinding("fan", "fan_ceiling", "PROXY", true, "Ceiling", "ESPHOME_FAN_3_SPEED_REVERSE")
  bindings:getOrAddDynamicBinding("fan", "fan_big", "PROXY", true, "Big Fan", "ESPHOME_FAN_9_SPEED")
  bindings:getOrAddDynamicBinding("switch", "switch_pump", "PROXY", true, "Pump", "RELAY")
  bindings:getOrAddDynamicBinding("switch", "light_pump", "PROXY", true, "Pump Light", "ESPHOME_LIGHT")
  bindings:getOrAddDynamicBinding("cover", "open_cover_shade", "PROXY", true, "Open Shade", "RELAY")
  bindings:getOrAddDynamicBinding("cover", "blind_shade", "PROXY", true, "Shade Blind", "ESPHOME_BLIND")
  bindings:getOrAddDynamicBinding("cover", "blind_tilt_shade", "PROXY", true, "Shade Tilt", "ESPHOME_BLIND")
  bindings:getOrAddDynamicBinding(
    "bluetooth_proxy",
    "bt_AABBCCDDEEFF",
    "PROXY",
    true,
    "Front Door [AA:BB:CC:DD:EE:FF]",
    "ESPHOME_YALE"
  )
end

T.section("Each entity that takes a companion needs one, and no other")
project()
connect()
local needs = byKey(CompanionSetup.needs(client, ENTITIES))
T.eq(
  "the light, the climate, the fan, the blind's lift and tilt, the garage light and the Yale lock, not the switch",
  (function()
    local keys = {}
    for key in pairs(needs) do
      keys[#keys + 1] = key
    end
    table.sort(keys)
    return keys
  end)(),
  {
    "bluetooth_proxy:bt_AABBCCDDEEFF",
    "climate:climate_living_room_heat",
    "cover:blind_shade",
    "cover:blind_tilt_shade",
    "fan:fan_ceiling",
    "light:light_garage_light",
    "light:light_porch_light",
  }
)
local light = needs["light:light_porch_light"]
T.eq("a light takes esphome_light on its connection", light and { light.file, light.class, light.consumer }, {
  LIGHT,
  "ESPHOME_LIGHT",
  5002,
})
T.eq("its own connection", light and light.binding, bindings:getDynamicBinding("light", "light_porch_light").bindingId)
T.eq("a name that starts with the device's is kept", light and light.name, "Porch Node Light")
T.eq("a sub-device's entity is named after its sub-device", needs["light:light_garage_light"].name, "Garage Node Light")
T.eq("a light goes in this driver's room", light and light.room, nil)
T.eq("a climate goes in the room its name names", needs["climate:climate_living_room_heat"].room, LIVING)
T.eq("a fan takes the file for its speeds and direction", needs["fan:fan_ceiling"].file, FAN3R)
T.eq("with its class", needs["fan:fan_ceiling"].class, "ESPHOME_FAN_3_SPEED_REVERSE")
T.eq("a tilt is named so", needs["cover:blind_tilt_shade"].name, "Porch Node Shade Tilt")
T.eq("a Yale lock is named without its address", needs["bluetooth_proxy:bt_AABBCCDDEEFF"].name, "Front Door")

T.section("Every entity and Bluetooth device whose connection a companion takes gets that companion")
do
  local function read(path)
    local file = io.open(F.repoRoot() .. "/" .. path, "r")
    local text = file and file:read("*a")
    if file then
      file:close()
    end
    return text
  end
  ShimResetDynamicBindings()
  bindings:reset()
  local entities, want = {}, {}
  --- @param driver string The companion's folder in drivers/.
  --- @param namespace string
  --- @param key string
  --- @param class string
  --- @param entity? table
  local function connection(driver, namespace, key, class, entity)
    bindings:getOrAddDynamicBinding(namespace, key, "PROXY", true, "Thing", class)
    entities[#entities + 1] = entity
    want[namespace .. ":" .. key] = { driver = driver, class = class }
  end
  for _, kind in ipairs({ "light", "lock", "climate" }) do
    local entity = { entity_type = kind, ref = "a", name = kind }
    connection("esphome_" .. kind, kind, kind .. "_a", "ESPHOME_" .. kind:upper(), entity)
  end
  local heater = { entity_type = "water_heater", ref = "a", name = "Tank" }
  connection("esphome_climate", "water_heater", "water_heater_a", "ESPHOME_CLIMATE", heater)
  for speeds = 1, 6 do
    for _, reverse in ipairs({ "", "_REVERSE" }) do
      local ref = speeds .. reverse
      local entity = { entity_type = "fan", ref = ref, name = "Fan " .. ref }
      connection("esphome_fan", "fan", "fan_" .. ref, "ESPHOME_FAN_" .. speeds .. "_SPEED" .. reverse, entity)
    end
  end
  connection("esphome_blind", "cover", "blind_a", "ESPHOME_BLIND", { entity_type = "cover", ref = "a", name = "Shade" })
  for _, kind in ipairs({ "bthome", "govee", "serenescent", "switchbot", "yale" }) do
    connection("esphome_" .. kind, "bluetooth_proxy", "bt_" .. kind, "ESPHOME_" .. kind:upper())
  end
  local got = byKey(CompanionSetup.needs(client, entities))
  for key, w in pairs(want) do
    local need = got[key] or {}
    T.eq(key .. " takes the file named after its class", need.file, w.class:lower() .. ".c4z")
    local xml = read("drivers/" .. w.driver .. "/driver.xml") or ""
    xml = xml:gsub("__FAN_SPEED_COUNT__", w.class:match("%d+") or "")
    local consumer
    for block in xml:gmatch("<connection>.-</connection>") do
      if
        block:find("<classname>" .. w.class .. "</classname>", 1, true) and block:find("<consumer>True</consumer>")
      then
        consumer = tonumber(block:match("<id>(%d+)</id>"))
      end
    end
    T.eq("on the connection its driver.xml gives that class", need.consumer, consumer)
  end
  T.eq("and nothing else does", TableLength(got), TableLength(want))

  for _, class in ipairs({ "ESPHOME_FAN_7_SPEED", "ESPHOME_FAN_7_SPEED_REVERSE" }) do
    bindings:getOrAddDynamicBinding("fan", "fan_" .. class, "PROXY", true, "Fast", class)
    local fast = { { entity_type = "fan", ref = class, name = "Fast" } }
    T.eq("none for " .. class, byKey(CompanionSetup.needs(client, fast))["fan:fan_" .. class], nil)
    bindings:deleteBinding("fan", "fan_" .. class)
  end

  bindings:getOrAddDynamicBinding("bluetooth_proxy", "coordinator", "PROXY", false, "Coordinator", "ESPHOME_BLUETOOTH")
  T.eq("not the coordinator's connection", byKey(CompanionSetup.needs(client, {}))["bluetooth_proxy:coordinator"], nil)
  local known = {}
  for _, key in ipairs(CompanionSetup.known()) do
    known[key] = true
  end
  for key in pairs(want) do
    T.truthy("an updated item knows " .. key, known[key])
  end
  T.eq("and no other", TableLength(known), TableLength(want))
end
project()
connect()

T.section("A cover whose relay is bound gets no blind")
C4:Bind(ME, bindings:getDynamicBinding("cover", "open_cover_shade").bindingId, 500, 1, "RELAY")
needs = byKey(CompanionSetup.needs(client, ENTITIES))
T.eq("neither lift nor tilt", { needs["cover:blind_shade"], needs["cover:blind_tilt_shade"] }, {})

T.section("The connections an updated item already has are known")
local known = {}
for _, key in ipairs(CompanionSetup.known()) do
  known[key] = true
end
T.truthy("a light's", known["light:light_porch_light"])
T.truthy("a blind's", known["cover:blind_shade"])
T.falsy("not a relay's", known["cover:open_cover_shade"])
T.truthy("a Yale lock's", known["bluetooth_proxy:bt_AABBCCDDEEFF"])

-- ─── The driver ─────────────────────────────────────────────────────────────

local LISTED = {
  { entity_type = "light", key = 1, ref = "porch_light", name = "Porch Light" },
  { entity_type = "light", key = 2, ref = "path", name = "Path" },
}
--- What the device lists next.
local listed = LISTED

ESPHomeClient.connect = function()
  return deferred.new():resolve()
end
ESPHomeClient.isConnected = function()
  return true
end
ESPHomeClient.isConfigured = function()
  return true
end
ESPHomeClient.getFatalError = function() end
ESPHomeClient.getDeviceName = function()
  return "Porch Node"
end
ESPHomeClient.getDeviceInfo = function()
  return deferred.new():resolve({})
end
ESPHomeClient.listEntities = function(self)
  local copy = {}
  for i, entity in ipairs(listed) do
    copy[i] = {}
    for k, v in pairs(entity) do
      copy[i][k] = v
    end
  end
  self.listed = copy
  return deferred.new():resolve(copy)
end

--- Runs every add and timer under way to its end, and a few rounds more for what a timer starts.
local function settle()
  for round = 1, 30 do
    ShimAnswerAdds()
    ShimFireTimers()
    if round > 3 and ShimPendingAdds() == 0 and not companions.running then
      break
    end
  end
end

--- Starts the driver as Director does, then lets the device list its entities.
local function start()
  dofile(DRIVER)
  OnDriverInit()
  ShimLateInit()
  RefreshStatus()
  settle()
end

--- @param key string The light's binding key.
--- @return integer|nil
local function companionOf(key)
  local binding = bindings:getDynamicBinding("light", key)
  return binding and next(C4:GetBoundConsumerDevices(ME, binding.bindingId) or {})
end

--- @return integer
local function lights()
  local n = 0
  for _ in pairs(C4:GetDevicesByC4iName(LIGHT) or {}) do
    n = n + 1
  end
  return n
end

T.section("A new item gives each entity a companion by itself, once")
project()
ShimResetDynamicBindings()
bindings:reset()
companions:reset()
start()
T.truthy("the porch light has one", companionOf("light_porch_light"))
T.truthy("the path light has one", companionOf("light_path"))
T.eq("named after it", C4:GetDeviceDisplayName(companionOf("light_path") + 1), "Porch Node Path")
T.eq("two were added", lights(), 2)
T.eq("Driver Status says it is connected again", status, "Connected")

T.section("A companion the integrator deletes isn't added back by itself")
local path = companionOf("light_path")
C4:Unbind(path, 5002)
ShimSetDeviceHidden(path, true)
RefreshStatus()
settle()
T.eq("not at the next listing", companionOf("light_path"), nil)
start()
T.eq("nor after a restart", companionOf("light_path"), nil)
T.eq("nothing was added", lights(), 1)

T.section("An entity new to the device gets one, and the deleted one stays deleted")
listed = { LISTED[1], LISTED[2], { entity_type = "light", key = 3, ref = "deck", name = "Deck" } }
RefreshStatus()
settle()
T.truthy("the deck light has one", companionOf("light_deck"))
T.eq("the path light still has none", companionOf("light_path"), nil)

T.section("Auto Setup gives every entity one")
EC.Auto_Setup({})
settle()
T.truthy("the path light has one again", companionOf("light_path"))
T.eq("three in all", lights(), 3)

T.section("An item updated from a version with no record adds nothing for the connections it has")
require("lib.persist"):delete("CompanionsSetUp")
local deck = companionOf("light_deck")
C4:Unbind(deck, 5002)
ShimSetDeviceHidden(deck, true)
start()
T.eq("the deck light, its companion deleted, gets none", companionOf("light_deck"), nil)
T.eq("nothing was added", lights(), 2)

T.section("After Reset Driver each entity gets back the companion with its name")
EC.Reset_Driver({ ["Are You Sure?"] = "Yes" })
settle()
T.truthy("the porch light has one", companionOf("light_porch_light"))
T.eq(
  "its own, found by its name",
  C4:GetDeviceDisplayName(companionOf("light_porch_light") + 1),
  "Porch Node Porch Light"
)
T.eq("the deck light gets a new one", C4:GetDeviceDisplayName(companionOf("light_deck") + 1), "Porch Node Deck")
T.eq("only it was added", lights(), 3)

--- Selects or deselects a Yale lock in Select Bluetooth Devices.
local scannerProperties = require("esphome.ble.scanner_properties")
function client:isBluetoothDeviceAllocated()
  return false
end
function client:getBluetoothConnectionState()
  return { initialized = false, limit = 0, free = 0, allocated = {} }
end
local proxy = require("esphome.capabilities.bluetooth_proxy"):new(client)
local selected = {}
local function toggleLock(mac, name)
  selected[mac] = not selected[mac] and { mac = mac, name = name, deviceType = "Yale", bindingClass = "ESPHOME_YALE" }
    or nil
  scannerProperties.handleSelection = function()
    proxy:setDevices(selected)
  end
  OPC.Select_Bluetooth_Devices("")
end
local FRONT, BACK, SIDE = "AA:AA:AA:AA:AA:01", "AA:AA:AA:AA:AA:02", "AA:AA:AA:AA:AA:03"
local function lockOf(mac)
  local binding = bindings:getDynamicBinding("bluetooth_proxy", "bt_" .. mac:gsub(":", ""))
  return binding and next(C4:GetBoundConsumerDevices(ME, binding.bindingId) or {})
end
local function locks()
  local n = 0
  for _ in pairs(C4:GetDevicesByC4iName(YALE) or {}) do
    n = n + 1
  end
  return n
end

T.section("A Yale lock gets its companion when it is selected, with no new listing")
toggleLock(FRONT, "Front Door")
settle()
local frontDoor = lockOf(FRONT)
T.truthy("it has one", frontDoor)
T.eq("one was added", locks(), 1)

T.section("Another lock selected in its place gets its own companion")
toggleLock(FRONT)
T.eq("the front door has no connection", lockOf(FRONT), nil)
toggleLock(BACK, "Back Door")
settle()
T.truthy("the back door has one", lockOf(BACK))
T.neq("not the front door's", lockOf(BACK), frontDoor)
T.eq("named after it", C4:GetDeviceDisplayName(lockOf(BACK) + 1), "Back Door")

T.section("One deselected and selected again gets its companion back")
toggleLock(FRONT, "Front Door")
settle()
T.eq("it is the one it had", lockOf(FRONT), frontDoor)
T.eq("none was added", locks(), 2)

T.section("One deselected, its companion deleted, gets a new one when it is selected again")
toggleLock(FRONT)
C4:Unbind(frontDoor, 5002)
ShimSetDeviceHidden(frontDoor, true)
toggleLock(FRONT, "Front Door")
settle()
T.truthy("it has one", lockOf(FRONT))
T.neq("a new one", lockOf(FRONT), frontDoor)

T.section("A lock selected while a setup runs is set up when that one ends")
EC.Auto_Setup({})
listed[#listed + 1] = { entity_type = "light", key = 4, ref = "step", name = "Step" }
RefreshStatus()
for _ = 1, 10 do
  if companions.running then
    break
  end
  ShimFireTimers()
end
T.truthy("a setup is running", companions.running)
toggleLock(SIDE, "Side Door")
T.eq("it has none yet", lockOf(SIDE), nil)
settle()
ShimFireTimers()
settle()
T.truthy("it has one after", lockOf(SIDE))

T.section("An item updated from a version with no blind connections adds no blind for the covers it has")
do
  project()
  ShimResetDynamicBindings()
  bindings:reset()
  bindings:getOrAddDynamicBinding("cover", "cover_closed_gate", "PROXY", true, "Gate Closed", "CONTACT_SENSOR")
  local known = {}
  for _, key in ipairs(CompanionSetup.known()) do
    known[key] = true
  end
  T.truthy("its lift is known", known["cover:blind_gate"])
  T.truthy("and its tilt", known["cover:blind_tilt_gate"])
end

T.section("Any other Bluetooth device gets its own kind's companion when it is selected, and gets it back")
for i, kind in ipairs({ "bthome", "govee", "serenescent", "switchbot" }) do
  local mac = "BB:BB:BB:BB:BB:0" .. i
  local function toggle()
    selected[mac] = not selected[mac]
        and { mac = mac, name = "My " .. kind, deviceType = kind, bindingClass = "ESPHOME_" .. kind:upper() }
      or nil
    OPC.Select_Bluetooth_Devices("")
    settle()
  end
  toggle()
  local companion = lockOf(mac)
  T.truthy(kind .. " has one", companion)
  local device = companion and C4:GetDevices({ DeviceIds = tostring(companion) })[companion]
  T.eq("its driver", device and device.driverFileName, "esphome_" .. kind .. ".c4z")
  T.eq("named after it", companion and C4:GetDeviceDisplayName(companion + 1), "My " .. kind)
  toggle()
  T.eq("deselected, it has no connection", lockOf(mac), nil)
  toggle()
  T.eq("selected again, it has the same one", lockOf(mac), companion)
end

T.section("A Navigator panel gets the ESPHome Navigator, on Companion Drivers")
local persist = require("lib.persist")
local values = require("lib.values")
local NAVIGATOR = "esphome_navigator.c4z"
local COMPANION_DRIVERS = 5001
--- What the device imports next, which it tells after its entities.
local imports = {}
ESPHomeClient.subscribeImports = function(_, callback)
  SetTimer("DeviceImports", 100, function()
    for _, import in ipairs(imports) do
      callback(import[1], import[2], false)
    end
  end)
end
local function navigators()
  local n = 0
  for _ in pairs(C4:GetDevicesByC4iName(NAVIGATOR) or {}) do
    n = n + 1
  end
  return n
end
local function navigator()
  return next(C4:GetBoundConsumerDevices(ME, COMPANION_DRIVERS) or {})
end
--- A driver just added to the project, whose device lists nothing that takes a companion.
local function newItem()
  project()
  ShimResetDynamicBindings()
  bindings:reset()
  companions:reset()
  values:reset()
  persist:delete("CompanionsSetUp")
  persist:delete("NavigatorSetup")
  listed = {}
end
newItem()
imports = { { "media_player.room", "volume_level" } }
start()
T.eq("another device that imports states gets none", navigators(), 0)

newItem()
imports = { { "navigator.hallway", "page" }, { "navigator.hallway", "cue" } }
start()
T.truthy("a panel has one, whatever its panel name", navigator())
T.eq("one was added", navigators(), 1)
T.eq("in this driver's room", tonumber(C4:GetDevices({ DeviceIds = tostring(navigator()) })[navigator()].roomId), PORCH)
start()
T.eq("a restart adds no other", navigators(), 1)
C4:Unbind(navigator(), COMPANION_DRIVERS)
start()
T.eq("one the integrator disconnects stays so", navigator(), nil)
EC.Auto_Setup({})
settle()
T.truthy("Auto Setup connects it again", navigator())
T.eq("the same one", navigators(), 1)

newItem()
persist:set("CompanionsSetUp", {})
values:update("MAC Address", "AA:BB:CC:DD:EE:FF", "STRING")
start()
T.eq("a panel an updated item already had gets none by itself", navigators(), 0)
start()
T.eq("nor at the next start", navigators(), 0)
EC.Auto_Setup({})
settle()
T.eq("but Auto Setup adds it", navigators(), 1)
imports = {}

T.section("Auto Setup before the device has listed its entities says so")
dofile(DRIVER)
OnDriverInit()
ESPHomeClient.isConnected = function()
  return false
end
EC.Auto_Setup({})
T.eq("Driver Status", status, "Connect to the device before adding companion drivers")

T.finish()
