-- Tests the navigator: the pages it builds for a panel from a room's lists and its devices' variables, and what a
-- touch on the panel sends the room and its devices.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_navigator.lua

require("drivers-common-public.global.lib")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.timer")
require("c4_shim")

local T = require("testlib")
local JSON = require("JSON")
local RoomMedia = require("esphome.navigator.room_media")
local Navigator = require("esphome.navigator")

local ROOM, DIGITAL_MEDIA, AGENT = 19, 100002, 3
local MY_MUSIC, APPLE_TV = 24, 944
--- The driver behind the room's media service, which lists the service's icon with its screens.
local MY_MUSIC_DRIVER = 23
local BULB, PENDANT, SWITCH = 831, 612, 700
local MOCK, HALLWAY = 788, 591
local CLOCK, WEB_PAGE, WEB_VIEW = 2052, 2917, 2918
local FAN, SHADE, SHUTTER = 760, 2543, 2544
local IDENTITY, WINDOW, RELAY, MOTION, DOOR_LOCK, PUMP = 5, 1907, 2056, 1966, 1971, 1972
local TURNTABLE = 2120
local KITCHEN, CELLAR, COUNTER, CELLAR_LIGHT = 20, 21, 900, 901
--- A room in another building of the project.
local GUEST_HOUSE = 22

local variables = {
  [ROOM] = {
    [1000] = "0",
    [1001] = "0",
    [1002] = "0",
    [1010] = "0",
    [1011] = "25",
    [1016] = "1",
    [1018] = "0",
    [1031] = "",
  },
  [DIGITAL_MEDIA] = { [1006] = "<queues></queues>" },
  [BULB] = { [1000] = "0", [1001] = "0", [6661] = "<DynamicCapabilities><dimmer>True</dimmer></DynamicCapabilities>" },
  [PENDANT] = { [1000] = "0", [1001] = "0" },
  [SWITCH] = {
    [1000] = "0",
    [1001] = "0",
    [6661] = "<DynamicCapabilities><dimmer>False</dimmer></DynamicCapabilities>",
  },
  [MOCK] = {
    [1100] = "CELSIUS",
    [1104] = "Cool",
    [1107] = "Off",
    [1112] = "1",
    [1120] = "Off,Heat,Cool,Auto",
    [1130] = "73",
    [1131] = "23",
    [1132] = "68",
    [1133] = "20",
    [1134] = "75",
    [1135] = "24",
  },
  [HALLWAY] = { [1100] = "FAHRENHEIT", [1112] = "0", [1120] = "-", [1130] = "0", [1131] = "0" },
}
local names = {
  [ROOM] = "Living Room",
  [MY_MUSIC] = "My Music",
  [APPLE_TV] = "Apple TV",
  [BULB] = "Zigbee 3 Light",
  [PENDANT] = "Kitchen  Pendant",
  [SWITCH] = "Porch Switch",
  [MOCK] = "Mock Thermostat",
  [HALLWAY] = "Hallway Thermostat",
  [CLOCK] = "Clock Sync",
  [WEB_PAGE] = "Web Page",
  [WEB_VIEW] = "Web View",
  [FAN] = "Ceiling Fan",
  [SHADE] = "Window Shade",
  [SHUTTER] = "Shutter",
  [WINDOW] = "Left Window",
  [RELAY] = "Clock Relay",
  [MOTION] = "Hall Motion",
  [DOOR_LOCK] = "Side Door Lock",
  [PUMP] = "Fountain Pump",
  [TURNTABLE] = "Turntable",
  [KITCHEN] = "Kitchen",
  [CELLAR] = "Cellar",
  [COUNTER] = "Counter Light",
  [CELLAR_LIGHT] = "Cellar Light",
  [GUEST_HOUSE] = "Guest House",
}
--- The lights of the rooms beside the one the panel is in. The cellar is hidden from navigators.
local otherLights = { [KITCHEN] = { COUNTER }, [CELLAR] = { CELLAR_LIGHT } }
--- The proxy each contact and relay uses.
local proxies = {
  [WINDOW] = "contactsingle_windowcontactsensor_c4",
  [RELAY] = "relaysingle_relay_c4",
  [MOTION] = "contactsingle_motionsensor_c4",
  [DOOR_LOCK] = "relaysingle_doorlock_c4",
  [PUMP] = "relaysingle_pump_c4",
  [MY_MUSIC] = "media_service",
  [APPLE_TV] = "media_player",
}
local lights = { BULB, PENDANT, SWITCH }
local thermostats = { MOCK, HALLWAY }
--- The experience buttons each of the room's menus lists, and what each button says beside its icon.
local buttons = { LISTEN = {}, WATCH = {}, COMFORT = {}, SECURITY = {} }
--- Whether the project has an Identity agent, the favorites it keeps for the room, and the room's contacts and relays.
local identity, favorites, contacts = false, {}, {}
local registered = {}
local buttonWords = { [CLOCK] = "" }
--- What each button's state gives as its icon: the name of one of the states it lists, or an address.
local buttonIcons = {}
local shades = {}
local temperatureHidden, temperatureFrom = false, MOCK

--- What each thermostat says it can do, as its setup gives it. Its modes are variable 1120's.
local setups = {
  [MOCK] = {
    fan_modes = "Auto",
    can_heat = "True",
    can_cool = "True",
    has_single_setpoint = "False",
    setpoint_heat_min_c = "4",
    setpoint_heat_max_c = "32",
    setpoint_heat_resolution_c = "0.5",
    setpoint_heat_min_f = "40",
    setpoint_heat_max_f = "90",
    setpoint_heat_resolution_f = "1",
    setpoint_cool_min_c = "10",
    setpoint_cool_max_c = "26",
    setpoint_cool_resolution_c = "0.5",
    setpoint_cool_min_f = "50",
    setpoint_cool_max_f = "99",
    setpoint_cool_resolution_f = "1",
  },
  [HALLWAY] = { can_heat = "True", can_cool = "True" },
}
--- A thermostat's state fields and the variable each follows, in each scale where there are two.
local STATE = {
  hvac_mode = 1104,
  fan_mode = 1105,
  hold_mode = 1106,
  hvac_state = 1107,
  humidity = 1138,
  preset = 1144,
  current_temperature_f = 1130,
  current_temperature_c = 1131,
  setpoint_heat_f = 1132,
  setpoint_heat_c = 1133,
  setpoint_cool_f = 1134,
  setpoint_cool_c = 1135,
  setpoint_single_f = 1149,
  setpoint_single_c = 1150,
}
local shadeSetups = {
  [SHADE] = "<blind_setup><has_level>True</has_level><level_discrete_control>True</level_discrete_control>"
    .. '<can_stop>True</can_stop><levels minimum="0" maximum="100"><level name="Closed" id="2" level="0"/>'
    .. '<level name="Open" id="1" level="90"/></levels></blind_setup>',
  [SHUTTER] = "<blind_setup><has_level>False</has_level></blind_setup>",
}
variables[FAN] = { [1000] = "1", [1001] = "0" }
variables[SHADE] = { [1001] = "1", [1003] = "0", [1004] = "0", [1005] = "0", [1008] = "0", [1009] = "0" }
variables[SHUTTER] = { [1001] = "0", [1003] = "0", [1008] = "0", [1009] = "0" }
variables[WINDOW], variables[RELAY], variables[MOTION] = { [1000] = "1" }, { [1000] = "0" }, { [1000] = "1" }
variables[DOOR_LOCK], variables[PUMP] = { [1000] = "0" }, { [1000] = "0" }
variables[COUNTER], variables[CELLAR_LIGHT] = { [1000] = "1", [1001] = "100" }, { [1000] = "1", [1001] = "100" }
local activeScenes = { [2] = false, [5] = true }
local listening, commands = {}, {}

function C4:GetDeviceVariable(device, id)
  return variables[device] and variables[device][id]
end
--- What the Apple TV lists of its transports and buttons, as Director gives them.
local APPLE_TV_TRANSPORTS = {
  { name = "TRANSPORTS_SUPPORTED", value = "PLAY,PAUSE,SCAN_FWD,SCAN_REV,DPAD" },
  {
    name = "TRANSPORTS_DEFINITION",
    value = "<transports><button_bar><buttons>"
      .. "<button><id>HOME</id><name>Home</name><command>GUIDE</command><type>PROXY</type></button>"
      .. "<button><id>MENU</id><name>Menu</name><command>MENU</command><type>PROXY</type></button>"
      .. "<button><id>INFO</id><name>Info</name><command>INFO</command><type>PROXY</type></button>"
      .. "</buttons></button_bar></transports>",
  },
  { name = "TRANSPORTS_BUTTONS", value = "HOME,MENU" },
}
function C4:GetDeviceVariables(device)
  return device == APPLE_TV and APPLE_TV_TRANSPORTS or {}
end
function C4:GetDeviceDisplayName(device)
  return names[device]
end
function C4:GetControllerNetworkAddress()
  return "192.0.2.10"
end
--- The project's floors, each with its rooms and, where the project has buildings, the building it is in; one
--- unnamed floor when nil.
local floors = nil
function C4:GetProjectItems()
  local out, building = {}, nil
  for index, floor in ipairs(floors or { { rooms = { ROOM, KITCHEN, CELLAR } } }) do
    if floor.building ~= nil and floor.building ~= building then
      building = floor.building
      out[#out + 1] = "<item><id>" .. (40 + index) .. "</id><name>" .. building .. "</name><type>3</type></item>"
    end
    if floor.name ~= nil then
      out[#out + 1] = "<item><id>" .. (50 + index) .. "</id><name>" .. floor.name .. "</name><type>4</type></item>"
    end
    for _, room in ipairs(floor.rooms) do
      out[#out + 1] = "<item><id>" .. room .. "</id><name>" .. names[room] .. "</name><type>8</type></item>"
    end
  end
  return table.concat(out)
end
--- What an experience button or a source says of its icons.
local ICONS = "<display_icons>"
  .. '<Icon width="20" height="20">controller://driver/example/icons/small.png</Icon>'
  .. '<Icon width="90" height="90">controller://driver/example/icons/default_90.png</Icon>'
  .. '<Icon width="70" height="70">controller://driver/example/icons/default_70.png</Icon>'
  .. '<state id="Selected"><Icon width="300" height="300">controller://driver/example/icons/on_300.png</Icon>'
  .. '<Icon width="70" height="70">controller://driver/example/icons/on_70.png</Icon></state>'
  .. "</display_icons>"
function C4:GetDeviceData(device, key)
  if key == "proxy" then
    return proxies[device]
  elseif key == "capabilities" and (device == CLOCK or device == APPLE_TV) then
    return "<navigator_display_option>" .. ICONS .. "</navigator_display_option>"
  elseif key == "capabilities" and device == MY_MUSIC_DRIVER then
    return "<UI><DeviceIcon>device</DeviceIcon><Icons>"
      .. '<IconGroup id="other"><Icon width="70" height="70">controller://driver/my-music/icons/other_70.png</Icon></IconGroup>'
      .. '<IconGroup id="device"><Icon width="300" height="300">controller://driver/my-music/icons/device_300.png</Icon>'
      .. '<Icon width="90" height="90">controller://driver/my-music/icons/device_90.png</Icon></IconGroup>'
      .. "</Icons></UI>"
  elseif key == "capabilities" and device == PENDANT then
    return "<advanced_scene_support>True</advanced_scene_support><dimmer>True</dimmer>"
  elseif key == "capabilities" and device == WEB_VIEW then
    return '<web_view_url proxybindingid="5001">controller://driver/example/index.html</web_view_url>'
      .. "<mobile_web_view_enabled>True</mobile_web_view_enabled>"
  end
  return nil
end
function C4:RegisterVariableListener(device, id)
  listening[device .. ":" .. id] = true
end
function C4:UnregisterVariableListener(device, id)
  listening[device .. ":" .. id] = nil
end
C4SystemEvents = C4SystemEvents or { OnDataToUI = 32 }
function C4:RegisterSystemEvent(event, device)
  registered[device] = event
end
function C4:UnregisterSystemEvent(_, device)
  registered[device] = nil
end
function C4:GetDevicesByC4iName(file)
  if file == "fan.c4i" then
    return { [FAN] = "Ceiling Fan" }
  elseif file == "control4_agent_identity.c4i" then
    return identity and { [IDENTITY] = "Identity" } or nil
  end
  return file == "control4_agent_adv_lighting.c4i" and { [AGENT] = "Advanced Lighting" } or nil
end
function C4:GetBoundProviderDevice(device, binding)
  if device == MY_MUSIC and binding == 5001 then
    return MY_MUSIC_DRIVER
  end
  return device == ROOM and binding == 12 and temperatureFrom or nil
end

function C4:GetBoundProviderBinding()
  return nil
end

local function sources(ids, kind)
  local out = {}
  for _, id in ipairs(ids) do
    out[#out + 1] = "<source><id>" .. id .. "</id><type>" .. kind .. "</type></source>"
  end
  return table.concat(out)
end

function C4:SendToDevice(device, command, params)
  if command == "GET_LIGHT_SCENES" then
    return "<items><item><id>2</id><name>Zigbee 3 Test</name><version>2</version></item>"
      .. "<item><id>5</id><name>Dinner &amp; Wine</name><version>2</version></item></items>"
  end
  commands[#commands + 1] = { device = device, command = command, params = params or {} }
end

--- The room's lists as it gives them to a navigator, and an experience button's state.
local function uiRequest(id, request)
  if request == "GET_LISTEN_DEVICES" then
    return "<sources><source><id>4294966298</id><type>SPECIAL_AUDIO</type></source>"
      .. sources({ MY_MUSIC }, "DIGITAL_AUDIO_SERVER")
      .. sources({ DIGITAL_MEDIA }, "DIGITAL_AUDIO_CLIENT")
      .. sources(buttons.LISTEN, "UIButton")
      .. "</sources>"
  elseif request == "GET_WATCH_DEVICES" then
    return "<sources>" .. sources({ APPLE_TV }, "HDMI") .. sources(buttons.WATCH, "UIButton") .. "</sources>"
  elseif request == "GET_LIGHT_DEVICES" and id ~= ROOM then
    return "<sources>" .. sources(otherLights[id] or {}, "light") .. "</sources>"
  elseif request == "IS_ROOM_HIDDEN_V2" then
    return "<room_hidden>" .. (id == CELLAR and 1 or 0) .. "</room_hidden>"
  elseif request == "GET_BLIND_DEVICES" and id ~= ROOM then
    return "<sources/>"
  elseif request == "GET_LIGHT_DEVICES" then
    return "<sources>" .. sources(lights, "light") .. sources({ 1240 }, "UIButton") .. "</sources>"
  elseif request == "GET_COMFORT_DEVICES" then
    return "<sources><source><id>4294966303</id><type>SPECIAL_COMFORT_POOLS</type></source>"
      .. sources(thermostats, "Thermostat")
      .. sources(buttons.COMFORT, "UIButton")
      .. "</sources>"
  elseif request == "GET_BLIND_DEVICES" then
    return "<sources>" .. sources(shades, "Blind") .. "</sources>"
  elseif request == "GET_CONTACTRELAY_DEVICES" then
    return "<sources>" .. sources(contacts, "ContactRelay") .. "</sources>"
  elseif request == "GET_SECURITY_DEVICES" then
    return "<sources><source><id>4294966301</id><type>SPECIAL_SECURITY_CAMERAS</type></source>"
      .. sources(buttons.SECURITY, "UIButton")
      .. "</sources>"
  elseif request == "GET_LOCATION" and id == IDENTITY then
    return "<location><favorites>" .. table.concat(favorites) .. "</favorites><preferences/></location>"
  elseif request == "IS_TEMP_HIDDEN" then
    return "<temp_hidden>" .. (temperatureHidden and 1 or 0) .. "</temp_hidden>"
  elseif request == "GET_SETUP" and shadeSetups[id] ~= nil then
    return shadeSetups[id]
  elseif request == "GET_SETUP" and setups[id] ~= nil then
    local out = { "<thermostat_setup><hvac_modes>" .. tostring(variables[id][1120] or "") .. "</hvac_modes>" }
    for name, value in pairs(setups[id]) do
      out[#out + 1] = "<" .. name .. ">" .. value .. "</" .. name .. ">"
    end
    return table.concat(out) .. "</thermostat_setup>"
  elseif request == "GET_STATE" and setups[id] ~= nil then
    local values = variables[id]
    local out = {
      "<thermostat_state><is_connected>" .. (values[1112] == "1" and "True" or "False") .. "</is_connected>",
      "<scale>" .. tostring(values[1100]) .. "</scale><message>" .. tostring(values.message or "") .. "</message>",
    }
    for name, variable in pairs(STATE) do
      if values[variable] ~= nil then
        out[#out + 1] = "<" .. name .. ">" .. values[variable] .. "</" .. name .. ">"
      end
    end
    return table.concat(out) .. "</thermostat_state>"
  elseif request == "GetState" then
    return "<state><icon>"
      .. (buttonIcons[id] or "p1")
      .. "</icon><icon_description>"
      .. (buttonWords[id] or "")
      .. "</icon_description><url>"
      .. (id == WEB_PAGE and "controller://driver/example/index.html" or "")
      .. "</url></state>"
  end
  return nil
end

ShimSetUIRequest(function(id, request)
  local answer = uiRequest(id, request)
  if answer ~= nil then
    return answer
  end
  if id ~= AGENT or request ~= "GET_SCENE_LIST" then
    return ""
  end
  local out = { "<scene_list>" }
  for _, scene in ipairs({ 0, 2, 5 }) do
    out[#out + 1] = "<scene_info><scene_id>"
      .. scene
      .. "</scene_id><name>x</name><ramp_capable>True</ramp_capable><is_active>"
      .. (activeScenes[scene] and "True" or "False")
      .. "</is_active><full_on>False</full_on></scene_info>"
  end
  out[#out + 1] = "</scene_list>"
  return table.concat(out)
end)

local pages, mediaStates, cues = {}, {}, {}
local media = RoomMedia:new(function(attribute, state)
  mediaStates[attribute] = state
end)
local navigator = Navigator:new(function(attribute, state)
  if attribute == Navigator.CUE then
    cues[#cues + 1] = state
    return
  end
  T.eq("only the page and cues are published", attribute, "page")
  pages[#pages + 1] = state
end, media)
local movedTo = nil
navigator:onMove(function(room)
  movedTo = room
  media:watch(room)
  navigator:watch(room)
end)
local kept, keptName = nil, nil
navigator:onSettings(function(settings, name)
  kept, keptName = settings, name
end)

--- The page last given to the device, decoded.
local function page()
  return JSON:decode(pages[#pages])
end

--- The row of the page with an id, or with a label.
local function row(which)
  for _, candidate in ipairs(page().rows or {}) do
    if candidate.id == which or candidate.label == which then
      return candidate
    end
  end
  return nil
end

--- Every row's id in order, and every row's label, each as one string.
local function ids()
  local out = {}
  for _, candidate in ipairs(page().rows or {}) do
    out[#out + 1] = candidate.id or "-"
  end
  return table.concat(out, ",")
end
local function labels()
  local out = {}
  for _, candidate in ipairs(page().rows or {}) do
    out[#out + 1] = candidate.label
  end
  return table.concat(out, ",")
end

--- The strip's items in order, each followed by a star when it is on.
local function strip()
  local out = {}
  for _, item in ipairs(page().strip or {}) do
    out[#out + 1] = item.id .. (item.on and "*" or "")
  end
  return table.concat(out, ",")
end

--- What each row that can be touched is for, in order, as one string.
local function rowIds()
  local ids = {}
  for _, candidate in ipairs(page().rows or {}) do
    if candidate.id ~= nil then
      table.insert(ids, (candidate.id:match("^[^:]+")))
    end
  end
  return table.concat(ids, ",")
end

local function lastCommand()
  return commands[#commands] or {}
end

--- Change a device's variable as Director does, and let the page settle.
local function change(device, id, value)
  variables[device][id] = value
  OnWatchedVariableChanged(device, id, value)
  ShimFireTimers()
end

local function act(name, data)
  local handled = navigator:action(name, data or {})
  return handled
end

T.section("Before the panel asks")
media:watch(ROOM)
navigator:watch(ROOM)
navigator:push()
T.eq("nothing is given", #pages, 0)
T.eq("and no device is listened to", listening[BULB .. ":1000"], nil)

T.section("The home page")
navigator:imported()
T.eq("is given when the panel imports the page", #pages, 1)
T.eq("a grid", page().kind, "grid")
T.eq("titled with the room", page().title, "Living Room")
T.eq("with the room's groups, as it keeps no favorites", labels(), "Watch,Listen,Lighting,Comfort")
T.eq("and the way to the room's menu", page().menu, true)
T.eq("marked in the OS 3 theme's color until another is chosen", page().accent, "#00B4FF")
T.eq("drawn in the OS 3 theme until one is chosen", page().theme, "os3")
T.eq("nothing is on", page().now, nil)
T.eq("no light is on", row("lights").on, nil)
local MAIN_MENU = "http://192.0.2.10/driver/control4_neeo_remote/icons/main_menu/"
local FAVORITES = "http://192.0.2.10/driver/control4_neeo_remote/icons/favorites/"
local DIALS = FAVORITES .. "overlay-thermostat-"
T.eq("each group shows the controller's picture for it", row("lights").image, MAIN_MENU .. "lighting_off.png")
T.eq(
  "Comfort shows the dial of the thermostat its temperature is from",
  row("comfort").image,
  DIALS .. "cool-inactive.png"
)
T.eq("with that temperature in it", row("comfort").badge, "23")
change(MOCK, 1107, "Cool")
T.eq("its ring brightens while it cools", row("comfort").image, DIALS .. "cool-active.png")
change(MOCK, 1107, "Off")
T.eq("and dims when it stops", row("comfort").image, DIALS .. "cool-inactive.png")
T.eq("Watch is dark while nothing is watched", row("watch").image, MAIN_MENU .. "watch_off.png")
T.eq("the bound thermostat's temperature, in its own scale", row("comfort").text, "23\194\176")
temperatureFrom = nil
navigator:refresh()
navigator:push()
T.eq(
  "a room with no thermostat bound shows the controller's Comfort picture",
  row("comfort").image,
  FAVORITES .. "comfort.png"
)
T.eq("and no temperature", row("comfort").text, nil)
temperatureFrom = MOCK
navigator:refresh()
navigator:push()
T.truthy("each light's state is listened to", listening[BULB .. ":1000"] and listening[SWITCH .. ":1000"])
T.eq("but not its level", listening[BULB .. ":1001"], nil)
change(BULB, 1000, "1")
T.eq("a light that turns on shows on the tile", row("lights").text, "1 on")
T.eq("lit", row("lights").on, true)
T.eq("with the lit picture", row("lights").image, MAIN_MENU .. "lighting.png")
local count = #pages
navigator:push()
T.eq("an unchanged page is not given again", #pages, count)

T.section("Lights")
act("select", { id = "lights" })
T.eq("the tile opens the list", page().id, "lights")
T.eq("a list", page().kind, "list")
T.eq("All Off and one row per light, without the room's experience button", #page().rows, 4)
T.eq("All Off leads the list, in reach however long it is", page().rows[1].id, "lights:off")
T.eq("names with their spaces tidied", page().rows[3].label, "Kitchen Pendant")
T.eq(
  "under its title sit the lighting tabs, then this room or all, and the filter, as a navigator has them",
  strip(),
  "lights*,scenes,scope:room*,scope:all,filter:on"
)
T.eq("the tabs to the left", page().strip[1].side, nil)
T.eq("the rest to the right", page().strip[3].side, "right")
T.eq("the filter is an icon", page().strip[5].icon, "filter")
T.truthy("levels are listened to now", listening[BULB .. ":1001"])
variables[BULB][1001] = "30"
change(BULB, 1001, "30")
T.eq("a light that is on shows its level", row("light:" .. BULB).text, "30%")
T.eq("and offers its level page", row("light:" .. BULB).more, true)
T.eq("one that dims by its driver's word does too", row("light:" .. PENDANT).more, true)
T.eq("one that does not dim offers none", row("light:" .. SWITCH).more, nil)
T.eq("a light that is off shows no level", row("light:" .. PENDANT).text, nil)
T.eq("a dimmer carries its level, for a slider in its row", row("light:" .. BULB).level, 30)
T.eq("one that is off at none", row("light:" .. PENDANT).level, 0)
T.eq("one that does not dim carries none", row("light:" .. SWITCH).level, nil)
act("set", { id = "light:" .. BULB, value = "41.7" })
T.eq("sliding a light's row sets its level", lastCommand().command, "SET_LEVEL")
T.eq("as a whole percent too", lastCommand().params.LEVEL, 42)
T.eq("a light that is on shows Control4's lit bulb", row("light:" .. BULB).image, FAVORITES .. "light-on.png")
T.eq("one that is off its dark one", row("light:" .. PENDANT).image, FAVORITES .. "light-off.png")
T.eq("a light that reports no color is drawn white", row("light:" .. BULB).color, "#FFFFFF")
T.truthy("its color is listened to", listening[BULB .. ":1203"] and listening[BULB .. ":1204"])
variables[BULB][1203] = "120"
variables[BULB][1204] = "100"
change(BULB, 1204, "100")
T.eq("one that reports a color is drawn in it, not the accent", row("light:" .. BULB).color, "#00FF00")
variables[BULB][1204] = "0"
change(BULB, 1204, "0")
T.eq("and white again once it reports none", row("light:" .. BULB).color, "#FFFFFF")
act("select", { id = "light:" .. PENDANT })
T.eq("a touch toggles the light", lastCommand().command, "TOGGLE")
T.eq("itself", lastCommand().device, PENDANT)
T.eq("All Off says how many are on", row("lights:off").text, "1 on")
variables[SWITCH][1000] = "1"
commands = {}
act("select", { id = "lights:off" })
T.eq("All Off turns off each light that is on", #commands, 2)
T.eq("with OFF", commands[1].command, "OFF")
variables[SWITCH][1000] = "0"
variables[BULB][1001] = "0"
change(BULB, 1000, "0")
T.truthy("All Off stays once every light is off, so no row moves", row("lights:off"))
T.eq("and counts none", row("lights:off").text, nil)

T.section("Every room's lights, and only those that are on")
act("select", { id = "scope:all" })
T.eq("all is on in the strip", strip(), "lights*,scenes,scope:room,scope:all*,filter:on")
T.eq(
  "each room is headed by its name, this one first, a hidden room left out, and All Off not offered over all of them",
  labels(),
  "Living Room,Zigbee 3 Light,Kitchen Pendant,Porch Switch,Kitchen,Counter Light"
)
T.eq("a heading is not a row to touch", page().rows[1].kind, "header")
T.eq("another room's light shows as on", row("light:" .. COUNTER).on, true)
commands = {}
act("select", { id = "light:" .. COUNTER })
T.eq("and is switched from here", lastCommand().device, COUNTER)
act("open", { id = "light:" .. COUNTER })
T.eq("and opened from here, with its level", page().id, "light:" .. COUNTER)
act("back")
act("select", { id = "filter:on" })
T.eq(
  "with only what is on asked for, the rest go, and a room with nothing on with them",
  labels(),
  "Kitchen,Counter Light"
)
T.eq("the filter is on in the strip", strip(), "lights*,scenes,scope:room,scope:all*,filter:on*")
act("select", { id = "scope:room" })
T.eq("a room with nothing on says so", labels(), "All Off,No lights on")
commands = {}
act("select", { id = "light:" .. COUNTER })
act("set", { id = "level:" .. COUNTER, value = "40" })
T.eq("back in this room alone, the panel can neither switch nor set another room's light", #commands, 0)
act("select", { id = "filter:on" })
T.eq("without the filter the room's lights are back", #page().rows, 4)
act("select", { id = "scenes" })
T.eq("the scenes tab takes the lights' place", page().id, "scenes")
T.eq("under the same title", page().title, "Lighting")
T.eq("with the tabs alone in its strip", strip(), "lights,scenes*")
act("back")
T.eq("so back leaves lighting, not to the other tab", page().id, "home")
act("select", { id = "lights" })
act("select", { id = "scope:all" })
act("home")
act("select", { id = "lights" })
T.eq("going home puts the list back to this room", strip(), "lights*,scenes,scope:room*,scope:all,filter:on")

T.section("One light")
act("open", { id = "light:" .. BULB })
T.eq("the second button opens the light", page().id, "light:" .. BULB)
T.eq("titled with its name", page().title, "Zigbee 3 Light")
T.eq("a slider for its level", row("level:" .. BULB).kind, "slider")
T.eq("at its level", row("level:" .. BULB).value, 0)
act("set", { id = "level:" .. BULB, value = "54.6" })
T.eq("the slider sets the level", lastCommand().command, "SET_LEVEL")
T.eq("as a whole percent", lastCommand().params.LEVEL, 55)
act("back")
T.eq("back returns to the list", page().id, "lights")
act("open", { id = "light:" .. SWITCH })
T.eq("a light that does not dim has no slider", row("level:" .. SWITCH), nil)
lights = { BULB, PENDANT }
navigator:refresh()
navigator:push()
T.eq("a light the room no longer lists gives way to the home page", page().id, "home")
lights = { BULB, PENDANT, SWITCH }
T.eq("levels are no longer listened to there", listening[BULB .. ":1001"], nil)
lights = { BULB }
act("home")
act("select", { id = "lights" })
T.eq("a room with one light has no All Off: its own row does the same", ids(), "light:" .. BULB)
lights = { BULB, PENDANT, SWITCH }
act("home")

T.section("Scenes")
act("select", { id = "scenes" })
T.eq("the room's scenes", #page().rows, 2)
T.eq("by name, unescaped", page().rows[2].label, "Dinner & Wine")
T.eq("an active one lit", row("scene:5").on, true)
T.eq("an inactive one not", row("scene:2").on, nil)
commands = {}
act("select", { id = "scene:2" })
T.eq("a touch activates an inactive scene", lastCommand().command, "ACTIVATE_SCENE")
T.eq("by its id", lastCommand().params.SCENE_ID, 2)
T.eq("on the lighting agent", lastCommand().device, AGENT)
activeScenes[2] = true
ShimFireTimers()
T.eq("the page asks again and shows it active", row("scene:2").on, true)
act("select", { id = "scene:2" })
T.eq("a touch deactivates an active scene", lastCommand().command, "DEACTIVATE_SCENE")
activeScenes[2] = false
ShimFireTimers()
T.eq("and shows it inactive", row("scene:2").on, nil)
activeScenes[2] = true
OnDeviceEvent(AGENT, 10)
ShimFireTimers()
T.eq("the lighting agent's own word that a scene turned active shows at once", row("scene:2").on, true)
activeScenes[2] = false
OnDeviceEvent(AGENT, 11)
ShimFireTimers()
T.eq("and that it turned inactive", row("scene:2").on, nil)
T.eq("it asks often just after a touch", navigator.poll, 1000)
navigator.touched = os.time() - 20
navigator:push()
T.eq("less often a while after", navigator.poll, 3000)
navigator.touched = os.time() - 120
navigator:push()
T.eq("and rarely once the page is left alone", navigator.poll, 30000)
act("home")
T.eq("home returns to the home page", page().id, "home")
T.eq("where the agent's events are no longer followed", next(navigator.watchedEvents), nil)

T.section("Comfort")
act("select", { id = "comfort" })
T.eq("a room with several thermostats lists them", page().id, "comfort")
T.eq("with their temperatures", row("thermostat:" .. MOCK).text, "23\194\176")
T.eq("and none for one that is offline", row("thermostat:" .. HALLWAY).text, "--")
T.eq("each with its dial", row("thermostat:" .. MOCK).image, DIALS .. "cool-inactive.png")
T.eq("and its temperature in it", row("thermostat:" .. MOCK).badge, "23")
T.eq("an offline one's dial is dark", row("thermostat:" .. HALLWAY).image, DIALS .. "off-inactive.png")
T.eq("and empty", row("thermostat:" .. HALLWAY).badge, nil)
act("select", { id = "thermostat:" .. MOCK })
T.eq("one opens", page().title, "Mock Thermostat")
T.eq("its temperature", row("Temperature").text, "23\194\176")
T.eq("its status", row("Status").text, "Off")
T.eq("its mode, with the others a touch away", row("modes:" .. MOCK).text, "Cool")
T.eq("no fan row for a thermostat with one fan mode", row("fans:" .. MOCK), nil)
T.eq("and no hold row for one with none", row("holds:" .. MOCK), nil)
T.eq("cooling shows the cool setpoint", row("cool:" .. MOCK).text, "24\194\176")
T.eq("and not the heat setpoint", row("heat:" .. MOCK), nil)
commands = {}
act("set", { id = "cool:" .. MOCK, value = "+" })
act("set", { id = "cool:" .. MOCK, value = "+" })
T.eq("steps show at once, in half degrees Celsius", row("cool:" .. MOCK).text, "25\194\176")
T.eq("and are not sent yet", #commands, 0)
ShimFireTimers()
T.eq("they are sent as one", #commands, 1)
T.eq("as a cool setpoint", lastCommand().command, "SET_SETPOINT_COOL")
T.eq("in the thermostat's scale", lastCommand().params.CELSIUS, 25)
change(MOCK, 1135, "25")
T.eq("the thermostat's own report shows", row("cool:" .. MOCK).text, "25\194\176")
act("set", { id = "cool:" .. MOCK, value = "-" })
ShimFireTimers()
ShimFireTimers()
T.eq("a setpoint the thermostat never takes gives way to its own", row("cool:" .. MOCK).text, "25\194\176")
act("select", { id = "modes:" .. MOCK })
T.eq("the mode row lists the modes", #page().rows, 4)
T.eq("the current one marked", row("mode:" .. MOCK .. ":Cool").on, true)
act("select", { id = "mode:" .. MOCK .. ":Auto" })
T.eq("picking one sets it", lastCommand().command, "SET_MODE_HVAC")
T.eq("by name", lastCommand().params.MODE, "Auto")
T.eq("and returns to the thermostat", page().id, "thermostat:" .. MOCK)
change(MOCK, 1104, "Auto")
T.truthy("auto shows both setpoints", row("heat:" .. MOCK) and row("cool:" .. MOCK))
variables[MOCK][1100] = "FAHRENHEIT"
change(MOCK, 1100, "FAHRENHEIT")
T.eq("a thermostat in Fahrenheit shows Fahrenheit", row("heat:" .. MOCK).text, "68\194\176")
commands = {}
act("set", { id = "heat:" .. MOCK, value = "-" })
ShimFireTimers()
T.eq("and steps by whole degrees", lastCommand().params.FAHRENHEIT, 67)
thermostats = { MOCK }
act("home")
act("select", { id = "comfort" })
T.eq("a room with one thermostat goes straight to it", page().id, "thermostat:" .. MOCK)
act("back")
T.eq("and back from it is home", page().id, "home")

T.section("What a thermostat says it can do")
thermostats = { MOCK, HALLWAY }
act("home")
act("select", { id = "comfort" })
act("select", { id = "thermostat:" .. MOCK })
variables[MOCK][1100] = "CELSIUS"
setups[MOCK].can_cool = "False"
change(MOCK, 1104, "Auto")
T.truthy("a setpoint shows only for what it can do: heat", row("heat:" .. MOCK))
T.eq("and not cool, though the mode would use it", row("cool:" .. MOCK), nil)
commands = {}
act("set", { id = "cool:" .. MOCK, value = "+" })
ShimFireTimers()
T.eq("a setpoint it does not have is not set", #commands, 0)
setups[MOCK].can_cool = "True"
variables[MOCK][1135] = "25.5"
change(MOCK, 1104, "Cool")
commands = {}
act("set", { id = "cool:" .. MOCK, value = "+" })
act("set", { id = "cool:" .. MOCK, value = "+" })
T.eq("a setpoint stops at the thermostat's own limit", row("cool:" .. MOCK).text, "26\194\176")
ShimFireTimers()
T.eq("and that is what is sent", lastCommand().params.CELSIUS, 26)
ShimFireTimers()
variables[MOCK][1135] = "24"
variables[MOCK][1120] = "Heat"
change(MOCK, 1104, "Heat")
T.eq("a thermostat with one mode shows it", row("Mode").text, "Heat")
T.eq("with nothing to choose from", row("modes:" .. MOCK), nil)
variables[MOCK][1120] = "Off,Heat,Cool,Auto"
setups[MOCK].fan_modes = "Auto,On"
setups[MOCK].hold_modes = "Off,Permanent,Hold Until"
variables[MOCK][1106] = "Off"
change(MOCK, 1105, "Auto")
T.eq("more than one fan mode gives a fan row", row("fans:" .. MOCK).text, "Auto")
variables[MOCK][1104] = ""
navigator:push()
T.eq("a thermostat that reports no mode shows none", row("modes:" .. MOCK), nil)
variables[MOCK][1104] = "Heat"
navigator:push()
T.eq("and more than one hold a hold row", row("holds:" .. MOCK).text, "Off")
act("select", { id = "holds:" .. MOCK })
T.eq("a hold that needs a date is left out", #page().rows, 2)
act("select", { id = "hold:" .. MOCK .. ":Permanent" })
T.eq("a hold is set by name", lastCommand().command, "SET_MODE_HOLD")
T.eq("as chosen", lastCommand().params.MODE, "Permanent")
act("select", { id = "fans:" .. MOCK })
act("select", { id = "fan:" .. MOCK .. ":On" })
T.eq("and so is a fan mode", lastCommand().command, "SET_MODE_FAN")
commands = {}
act("select", { id = "mode:" .. MOCK .. ":Aux Heat" })
T.eq("a mode the thermostat does not offer is not set", #commands, 0)
setups[MOCK].can_preset, setups[MOCK].preset_names = "True", "Home,Away"
change(MOCK, 1144, "Home")
T.eq("presets show when it has any", row("presets:" .. MOCK).text, "Home")
act("select", { id = "presets:" .. MOCK })
act("select", { id = "preset:" .. MOCK .. ":Away" })
T.eq("and one is set by name", lastCommand().params.NAME, "Away")
setups[MOCK].has_humidity = "True"
change(MOCK, 1138, "39")
T.eq("humidity shows for a thermostat that measures it", row("Humidity").text, "39%")
setups[MOCK].has_single_setpoint = "True"
variables[MOCK][1150] = "21"
change(MOCK, 1104, "Heat")
T.eq("a thermostat with one setpoint shows that one", row("single:" .. MOCK).text, "21\194\176")
T.eq("and neither of the two", row("heat:" .. MOCK), nil)
commands = {}
act("set", { id = "single:" .. MOCK, value = "-" })
ShimFireTimers()
T.eq("set as a single setpoint", lastCommand().command, "SET_SETPOINT_SINGLE")
ShimFireTimers()
change(MOCK, 1104, "Off")
T.eq("which goes while it is off", row("single:" .. MOCK), nil)
setups[MOCK].has_single_setpoint = "False"
variables[MOCK].message = "Filter due"
change(MOCK, 1104, "Cool")
T.truthy("what the thermostat says shows", row("Filter due"))
variables[MOCK].message = nil
change(MOCK, 1112, "0")
T.eq("offline, it shows no temperature", row("Temperature").text, "--")
T.eq("and nothing else", #page().rows, 1)
change(MOCK, 1112, "1")
setups[MOCK].fan_modes, setups[MOCK].hold_modes, setups[MOCK].can_preset = "Auto", nil, nil
setups[MOCK].has_humidity = nil
act("home")

T.section("The room's temperature")
T.eq("is the bound thermostat's", row("comfort").text, "23\194\176")
variables[HALLWAY][1112], variables[HALLWAY][1130] = "1", "68"
temperatureFrom = HALLWAY
navigator:refresh()
navigator:push()
T.eq("or that of the thermostat the room takes its temperature from", row("comfort").text, "68\194\176")
T.eq("whose dial the tile shows", row("comfort").badge, "68")
temperatureHidden = true
navigator:refresh()
navigator:push()
T.eq("and is left off when the room hides it", row("comfort").text, nil)
T.eq("along with the dial", row("comfort").image, FAVORITES .. "comfort.png")
T.eq("and its number", row("comfort").badge, nil)
temperatureHidden, temperatureFrom = false, MOCK
variables[HALLWAY][1112] = "0"
thermostats = { MOCK }

T.section("A thermostat's dial")
local Pictures = require("esphome.navigator.pictures")
for _, case in ipairs({
  { false, "Heat", "Heat", "off-inactive", "is dark while the thermostat is offline" },
  { true, "Off", "", "off-inactive", "and while it is off" },
  { true, "Heat", "Stage 1 Heat", "heat-active", "is bright in heat while it heats" },
  { true, "Heat", "Off", "heat-inactive", "and dim while it waits" },
  { true, "Cool", "Cool", "cool-active", "is bright in cool while it cools" },
  { true, "Cool", "Idle", "cool-inactive", "and dim while idle" },
  { true, "Auto", "Heat", "auto-heating", "in auto shows heating" },
  { true, "Auto", "Cool", "auto-cooling", "and cooling" },
  { true, "Auto", "Idle", "auto-inactive", "and is dim while idle" },
  { true, "Auto", "", "auto-inactive", "or with no state" },
  { true, "Auto", "Fan", "auto-active", "and lit while it runs only its fan" },
}) do
  T.eq(
    case[5],
    Pictures.thermostat({ connected = case[1], mode = case[2], state = case[3] }),
    DIALS .. case[4] .. ".png"
  )
end

T.section("A fan among the lights")
lights = { BULB, FAN }
navigator:refresh()
navigator:push()
T.eq("is not counted as a light that is on", row("lights").text, nil)
act("select", { id = "lights" })
T.eq("shows as a fan", row("light:" .. FAN).icon, "fan")
T.eq("with no level page", row("light:" .. FAN).more, nil)
act("select", { id = "light:" .. FAN })
T.eq("and is switched like a light", lastCommand().command, "TOGGLE")
lights = { BULB, PENDANT, SWITCH }
act("home")

T.section("Shades")
T.eq("a room without shades has no tile for them", row("shades"), nil)
shades = { SHADE, SHUTTER }
navigator:refresh()
navigator:push()
T.truthy("a room with shades has one", row("shades"))
act("select", { id = "shades" })
T.eq(
  "which lists them under All Open and All Closed",
  ids(),
  "shades:open,shades:close,shade:" .. SHADE .. ",shade:" .. SHUTTER
)
commands = {}
act("select", { id = "shades:close" })
T.eq("All Closed sends every shade, closed or not, as its own Close does", #commands, 2)
T.eq("each to where it closes", commands[1].params.LEVEL_TARGET, 0)
commands = {}
act("select", { id = "shades:open" })
T.eq("All Open sends each to where it opens", commands[1].params.LEVEL_TARGET, 90)
T.eq("or up, for one with no level", commands[2].command, "UP")
T.eq("with where each is", row("shade:" .. SHADE).text, "Closed")
act("select", { id = "shade:" .. SHADE })
T.eq("a shade opens on its page", page().title, "Window Shade")
T.eq("a closed shade can be opened", row("open:" .. SHADE).label, "Open")
T.eq("its close row is there too, lit as the end it rests at", row("close:" .. SHADE).on, true)
T.eq("with the other end unlit", row("open:" .. SHADE).on, nil)
T.truthy("and stop is there while it is still, so no row moves when it starts", row("stop:" .. SHADE))
T.eq("in the order a remote has them", rowIds(), "open,stop,close,position")
T.eq("one that takes any level has a slider", row("position:" .. SHADE).kind, "slider")
T.eq("from its closed level to the one it calls open", row("position:" .. SHADE).max, 90)
commands = {}
act("select", { id = "open:" .. SHADE })
T.eq("open sends it to its open level", lastCommand().command, "SET_LEVEL_TARGET")
T.eq("as its setup names it", lastCommand().params.LEVEL_TARGET, 90)
variables[SHADE][1001] = "0"
variables[SHADE][1005] = "90"
change(SHADE, 1008, "1")
T.eq("while it says it moves the page says so", row("Position").text, "Opening")
T.eq("with its rows where they were", rowIds(), "open,stop,close,position")
T.eq("neither end lit", (row("open:" .. SHADE).on or row("close:" .. SHADE).on), nil)
T.eq("and its slider where it says it is going", row("position:" .. SHADE).value, 90)
act("select", { id = "stop:" .. SHADE })
T.eq("stop is passed on", lastCommand().command, "STOP")
variables[SHADE][1005] = "45"
variables[SHADE][1004] = "45"
change(SHADE, 1008, "0")
T.eq("stopped part way, it shows its level", row("Position").text, "45%")
T.eq("on its slider too", row("position:" .. SHADE).value, 45)
T.truthy("and can go either way", row("open:" .. SHADE) and row("close:" .. SHADE))
act("set", { id = "position:" .. SHADE, value = "30.4" })
T.eq("the slider sends it to a level", lastCommand().params.LEVEL_TARGET, 30)
T.eq("and the page shows only what the shade says", row("Position").text, "45%")
variables[SHADE][1005] = "30"
change(SHADE, 1009, "1")
T.eq("which is that it moves", row("Position").text, "Closing")
T.eq("to the level it was sent to", row("position:" .. SHADE).value, 30)
variables[SHADE][1004] = "30"
change(SHADE, 1009, "0")
T.eq("and then where it came to rest", row("Position").text, "30%")
variables[SHADE][1005] = "-9999"
change(SHADE, 1008, "1")
T.eq("one that moves without saying where to keeps its slider where it is", row("position:" .. SHADE).value, 30)
change(SHADE, 1008, "0")
act("select", { id = "close:" .. SHADE })
T.eq("close sends it to its closed level", lastCommand().params.LEVEL_TARGET, 0)
variables[SHADE][1004] = "0"
change(SHADE, 1001, "1")
T.eq("closed again, its close row is lit", row("close:" .. SHADE).on, true)
act("back")
T.eq("in the list a shade that takes any level carries it", row("shade:" .. SHADE).level, 0)
T.eq("within its own range", row("shade:" .. SHADE).max, 90)
T.eq("one with no level carries none", row("shade:" .. SHUTTER).level, nil)
act("set", { id = "shade:" .. SHADE, value = "60" })
T.eq("sliding a shade's row sends it to a level", lastCommand().params.LEVEL_TARGET, 60)
act("select", { id = "shade:" .. SHUTTER })
T.eq("a shade with no level has no slider", row("position:" .. SHUTTER), nil)
T.truthy("one that does not say whether it can stop is given the row", row("stop:" .. SHUTTER))
T.eq("so its rows are the three buttons", rowIds(), "open,stop,close")
shadeSetups[SHUTTER] = "<blind_setup><has_level>False</has_level><can_stop>False</can_stop></blind_setup>"
navigator:refresh()
navigator:push()
T.eq("one that says it cannot stop has no stop row", rowIds(), "open,close")
shadeSetups[SHUTTER] = "<blind_setup><has_level>False</has_level></blind_setup>"
navigator:refresh()
navigator:push()
act("select", { id = "open:" .. SHUTTER })
T.eq("and is opened with up", lastCommand().command, "UP")
act("select", { id = "close:" .. SHUTTER })
T.eq("and closed with down", lastCommand().command, "DOWN")
act("select", { id = "scope:all" })
T.eq("over every room All Open and All Closed are not offered", row("shades:open"), nil)
act("select", { id = "scope:room" })
shades = { SHADE }
act("home")
act("select", { id = "shades" })
T.eq("a room with one shade still lists it, as the list is where every room's shades are reached", page().id, "shades")
T.eq("with this room or all, and the filter, under its title", strip(), "scope:room*,scope:all,filter:on")
T.eq("with no All Open or All Closed: its own row does the same", ids(), "shade:" .. SHADE)
act("select", { id = "filter:on" })
T.eq("only what is open asked for, a closed shade goes and the page says so", labels(), "No shades open")
act("select", { id = "filter:on" })
shades = {}
act("home")

T.section("Starting a source")
act("select", { id = "listen" })
T.eq("the listen list holds what the room listens to", #page().rows, 1)
T.eq("by name", page().rows[1].label, "My Music")
T.eq(
  "a media service's icon is the one its driver lists with its screens",
  page().rows[1].image,
  "http://192.0.2.10/driver/my-music/icons/device_90.png"
)
commands = {}
act("select", { id = "source:" .. MY_MUSIC })
T.eq("a touch selects the source", lastCommand().command, "SELECT_AUDIO_DEVICE")
T.eq("in the room", lastCommand().device, ROOM)
T.eq("by its device", lastCommand().params.deviceid, MY_MUSIC)
T.eq("and shows the player", page().kind, "player")
T.eq("named for the source while the room turns on", page().title, "My Music")
T.eq("as starting", page().state, "starting")
variables[ROOM][1010] = "1"
change(ROOM, 1000, tostring(MY_MUSIC))
T.eq("once the room is on, the player shows it", page().state, "on")
T.eq(
  "with play and pause apart, as nothing says which it is",
  table.concat(page().can, ","),
  "play,pause,previous,next,volume"
)
T.eq("the volume", page().volume, 25)
T.eq("not muted", page().muted, false)
change(ROOM, 1018, "1")
T.eq("a mute shows", page().muted, true)
act("back")
T.eq("back from the player is home", page().id, "home")
T.eq("which shows what is on", page().now.title, "My Music")
T.eq("with the source's picture", page().now.image, "http://192.0.2.10/driver/my-music/icons/device_90.png")
act("select", { id = "listen" })
T.eq("as Listen does, along its bottom", page().now.title, "My Music")
act("back")
-- A room with one thermostat opens it from Comfort, and one with no locks opens its sensors from Security.
for _, group in ipairs({
  { "lights", "lights" },
  { "shades", "shades" },
  { "comfort", "thermostat:" .. MOCK },
  { "security", "sensors" },
}) do
  act("select", { id = group[1] })
  T.eq("but " .. group[1] .. " opens " .. group[2], page().id, group[2])
  T.eq("which keeps the screen for its devices", page().now, nil)
  act("back")
end
act("select", { id = "comfort" })
act("select", { id = "modes:" .. MOCK })
T.eq("a thermostat's choices", page().id, "modes:" .. MOCK)
T.eq("keep it too", page().now, nil)
act("home")
act("select", { id = "player" })
T.eq("and opens the player again", page().kind, "player")

T.section("The player's controls")
commands = {}
T.truthy("a media command is carried out", act("media", { command = "media_play_pause" }))
T.eq("as the media player would", lastCommand().command, "PLAYPAUSE")
act("set", { id = "volume", value = "40" })
T.eq("the volume slider sets the room's volume", lastCommand().command, "SET_VOLUME_LEVEL")
T.eq("as a percent", lastCommand().params.LEVEL, 40)
T.eq("an audio source has no remote keys", (table.concat(page().can, ","):find("keys")), nil)
T.eq(
  "with the source's own picture for a cover while the room's media names none, in the size the cover is drawn at",
  page().media.art,
  "http://192.0.2.10/driver/my-music/icons/device_300.png"
)
variables[ROOM][1031] = "<mediainfo><title>Song</title><artist>Singer</artist><album>Record</album><img>"
  .. C4:Base64Encode("https://art.example/cover.jpg")
  .. "</img></mediainfo>"
navigator:push()
T.eq(
  "the cover the room's media names is given to the panel to fetch",
  page().media.art,
  "https://art.example/cover.jpg"
)
T.eq(
  "with the source's picture beside it, to stand in while a new song's cover comes",
  page().media.icon,
  "http://192.0.2.10/driver/my-music/icons/device_300.png"
)
act("home")
T.eq("home shows the song along its bottom", page().now.title, "Song")
T.eq("with its artist", page().now.artist, "Singer")
T.eq("its album", page().now.album, "Record")
T.eq("and its cover", page().now.art, "https://art.example/cover.jpg")
T.eq("beside the source's picture", page().now.image, "http://192.0.2.10/driver/my-music/icons/device_90.png")
variables[ROOM][1031] = ""
navigator:push()
act("home")
act("select", { id = "watch" })
T.eq("the watch list holds what the room watches", page().rows[1].label, "Apple TV")
T.eq("as a grid of tiles, as a navigator draws a group of sources", page().kind, "grid")
T.eq(
  "a source carries its own icon, at the size nearest a tile's, as an address on the controller",
  page().rows[1].image,
  "http://192.0.2.10/driver/example/icons/default_70.png"
)
T.eq("with no tile to turn the room off, which the player's power button does", row("off"), nil)
act("select", { id = "source:" .. APPLE_TV })
T.eq("a watch source is selected as video", lastCommand().command, "SELECT_VIDEO_DEVICE")
variables[ROOM][1002] = tostring(APPLE_TV)
change(ROOM, 1000, tostring(APPLE_TV))
T.eq("the player names it", page().title, "Apple TV")
act("home")
T.eq("Watch is lit while the room watches something", row("watch").image, MAIN_MENU .. "watch.png")
T.eq(
  "and Listen is not, as the room has no audio device of its own",
  row("listen").image,
  MAIN_MENU .. "listen_off.png"
)
change(ROOM, 1001, tostring(APPLE_TV))
T.eq("Listen is lit once the room has one", row("listen").image, MAIN_MENU .. "listen.png")
change(ROOM, 1001, "0")
act("select", { id = "player" })
T.truthy("a video source has remote keys", table.concat(page().can, ","):find("keys"))
T.eq("the keys it lists: a direction pad, with back and menu", table.concat(page().keys, ","), "pad,back,menu")
T.eq("and its own buttons that are no key", #page().buttons, 1)
T.eq("by id", page().buttons[1].id, "HOME")
T.eq("and name", page().buttons[1].label, "Home")
T.eq("with no channels it does not list", (table.concat(page().keys, ","):find("channels")), nil)
T.truthy("it scans", table.concat(page().can, ","):find("rewind,forward", 1, true))
T.eq("and does not skip, as it lists no skip", (table.concat(page().can, ","):find("next")), nil)
T.truthy("a key is carried out", act("key", { key = "up" }))
T.eq("as the room's command", lastCommand().command, "UP")
T.eq("in the room", lastCommand().device, ROOM)
act("key", { key = "back" })
T.eq("back is cancel", lastCommand().command, "CANCEL")
act("key", { key = "menu" })
T.eq("a key that is one of the source's buttons sends that button's command", lastCommand().command, "MENU")
T.eq("to the source", lastCommand().device, APPLE_TV)
T.truthy("a button of its own is carried out", act("button", { id = "HOME" }))
T.eq("as the command it gives", lastCommand().command, "GUIDE")
T.eq("to the source too", lastCommand().device, APPLE_TV)
T.eq("a button it is not set to show is refused", act("button", { id = "INFO" }), false)
act("key", { key = "forward" })
T.eq("a scan goes to the room", lastCommand().command, "SCAN_FWD")
T.eq("an unknown key is refused", act("key", { key = "explode" }), false)
commands = {}
act("select", { id = "source:" .. APPLE_TV })
T.eq("a source that is already on is not selected again", #commands, 0)

T.section("Turning off")
act("home")
act("select", { id = "watch" })
T.eq("the source that is on is marked", row("source:" .. APPLE_TV).on, true)
act("select", { id = "off" })
T.eq("the player's power button turns the room off", lastCommand().command, "ROOM_OFF")
T.eq("and returns home", page().id, "home")
act("select", { id = "player" })
variables[ROOM][1010], variables[ROOM][1002] = "0", "0"
change(ROOM, 1000, "0")
T.eq("the player gives way to home once the room is off", page().id, "home")
T.eq("with nothing on", page().now, nil)
act("select", { id = "player" })
T.eq("and cannot be opened while it is off", page().id, "home")

T.section("A source that never starts")
act("select", { id = "source:" .. MY_MUSIC })
T.eq("the player waits for it", page().state, "starting")
navigator.starting.deadline = os.time() - 1
ShimFireTimers()
T.eq("then gives way to home", page().id, "home")

T.section("A long list")
lights = {}
for id = 3000, 3069 do
  lights[#lights + 1] = id
  variables[id] = { [1000] = "0", [1001] = "0" }
  names[id] = "Light " .. id
end
act("select", { id = "lights" })
T.eq("is given a part at a time, as much as a page holds", #page().rows, 59)
T.eq("ending with the way to the rest", page().rows[59].id, "page:more")
T.eq("and starting where the list does", page().rows[1].id, "lights:off")
act("select", { id = "page:more" })
T.eq("the rest follows a way back", page().rows[1].id, "page:previous")
T.eq("to the list's last row", page().rows[#page().rows].label, "Light 3069")
T.eq("with no more beyond it", row("page:more"), nil)
act("select", { id = "page:previous" })
T.eq("and back shows the first part again", page().rows[1].id, "lights:off")
lights = { BULB, PENDANT, SWITCH }

T.section("Experience buttons")
buttons.LISTEN, buttons.WATCH, buttons.COMFORT = { WEB_PAGE }, { WEB_VIEW }, { CLOCK, WEB_PAGE }
buttonWords[CLOCK] = "Synced &amp; set"
act("home")
act("select", { id = "comfort" })
T.eq("a menu with a button is a list even with one thermostat", page().id, "comfort")
T.eq("the button the room lists there follows the thermostat", page().rows[2].label, "Clock Sync")
T.eq("with the words it shows beside its icon, unescaped", row("button:" .. CLOCK .. ":comfort").text, "Synced & set")
T.eq("the group is a grid of tiles", page().kind, "grid")
local function picture()
  navigator:refresh()
  navigator:push()
  return row("button:" .. CLOCK .. ":comfort").image
end
T.eq(
  "a button in no state it lists shows its own icon",
  picture(),
  "http://192.0.2.10/driver/example/icons/default_70.png"
)
buttonIcons[CLOCK] = "Selected"
T.eq("in a state it lists, that state's icon", picture(), "http://192.0.2.10/driver/example/icons/on_70.png")
buttonIcons[CLOCK] = "controller://driver/example/b/37.png?v=2"
T.eq(
  "a state that gives an address outright is that address",
  picture(),
  "http://192.0.2.10/driver/example/b/37.png?v=2"
)
buttonIcons[CLOCK] = "http://192.0.2.50/art/badge.png"
T.eq("wherever it points", picture(), "http://192.0.2.50/art/badge.png")
buttonIcons[CLOCK] = "data:image/png;base64,AAAA"
T.eq("one the panel cannot fetch leaves the tile its plain icon", picture(), nil)
T.eq("which every tile still has", row("button:" .. CLOCK .. ":comfort").icon, "buttons")
buttonIcons[CLOCK] = nil
T.eq("one whose state names a web page is listed too, as a navigator lists it", #page().rows, 3)
T.eq("the page asks again, as no variable tells a button's words", navigator.poll, 1000)
commands = {}
act("select", { id = "button:" .. CLOCK .. ":comfort" })
T.eq("a touch selects the button", lastCommand().command, "Select")
T.eq("itself", lastCommand().device, CLOCK)
T.eq("for this room", lastCommand().params.Room, ROOM)
T.eq("and the menu it is in", lastCommand().params.Menu, "comfort")
buttonWords[CLOCK] = ""
ShimFireTimers()
T.eq("its new words show", row("button:" .. CLOCK .. ":comfort").text, nil)
commands = {}
act("select", { id = "button:" .. WEB_VIEW .. ":comfort" })
T.eq("a button the room does not list there is not selected", #commands, 0)
act("home")
act("select", { id = "watch" })
T.eq("a button whose driver declares a web view is left out too", #page().rows, 1)
buttons.LISTEN, buttons.WATCH, buttons.COMFORT = {}, {}, {}
act("home")

T.section("The room's favorites")
--- A favorite as the Identity agent gives it.
local function fav(path, fields)
  local out = { "<favorite><id>x</id><path>/v1/rooms/" .. ROOM .. "/" .. path .. "</path>" }
  for name, value in pairs(fields or {}) do
    out[#out + 1] = "<" .. name .. ">" .. value .. "</" .. name .. ">"
  end
  return table.concat(out) .. "<tileSize>short</tileSize></favorite>"
end
--- What the agent sends its navigators when a room's favorites change.
local function changed(room)
  return '<c4soap name="OnDataToUI"><param name="iddevice" type="number">'
    .. IDENTITY
    .. '</param><param name="data" type="string"><favorites_changed><location_id>'
    .. room
    .. "</location_id></favorites_changed></param></c4soap>"
end
identity = true
shades, contacts = { SHADE }, { WINDOW, RELAY, MOTION, DOOR_LOCK, PUMP }
buttons.COMFORT = { CLOCK }
favorites = {
  fav("listen", { menu = "listen" }),
  fav("lights"),
  fav("items/" .. RELAY, { menu = "security", type = "contactrelay" }),
  fav("cameras", { menu = "security" }),
  fav("comfort", { menu = "comfort" }),
  fav("items/" .. APPLE_TV, { menu = "watch" }),
  fav("items/" .. MOCK, { menu = "comfort", type = "thermostat" }),
  fav("items/" .. BULB, { type = "light" }),
  fav("items/9999", { type = "light" }),
  fav("scenes/5", { type = "light-scene" }),
  fav("lights?tab=scenes"),
  fav("items/" .. CLOCK, { menu = "comfort", type = "uibutton" }),
  fav("items/" .. TURNTABLE, { menu = "listen", type = "uibutton" }),
  fav("items/" .. WEB_PAGE, { menu = "listen", type = "uibutton" }),
  fav("items/" .. WEB_VIEW, { menu = "comfort", type = "uibutton" }),
  fav("items/" .. SHADE, { type = "shade" }),
  fav("locks_sensors", { menu = "security" }),
}
act("home")
T.eq(
  "the home page is the room's favorites in their order, less what the panel has no page for, what is gone and "
    .. "a button whose driver declares a web view",
  ids(),
  table.concat({
    "listen",
    "lights",
    "sensor:" .. RELAY,
    "comfort",
    "source:" .. APPLE_TV,
    "thermostat:" .. MOCK,
    "light:" .. BULB,
    "scene:5",
    "scenes",
    "button:" .. CLOCK .. ":comfort",
    "button:" .. TURNTABLE .. ":listen",
    "button:" .. WEB_PAGE .. ":listen",
    "shade:" .. SHADE,
    "sensors",
  }, ",")
)
T.eq("it is still a grid", page().kind, "grid")
T.eq("with the way to the room's menu", page().menu, true)
T.eq("a group shows what it has on", row("comfort").text, "23\194\176")
T.eq("a relay says what it is", row("sensor:" .. RELAY).text, "Off")
T.eq("a thermostat its temperature", row("thermostat:" .. MOCK).text, "23\194\176")
T.eq("a scene whether it is active", row("scene:5").on, true)
T.eq("a shade where it is", row("shade:" .. SHADE).text, "Closed")
T.eq("a source is named", row("source:" .. APPLE_TV).label, "Apple TV")
T.eq(
  "a button kept under Listen looks like something to listen to",
  row("button:" .. TURNTABLE .. ":listen").icon,
  "music"
)
commands = {}
act("select", { id = "button:" .. TURNTABLE .. ":listen" })
T.eq("a favorite button is selected though the room does not list it as a button", lastCommand().command, "Select")
T.eq("for this room", lastCommand().params.Room, ROOM)
T.eq("under the menu the favorite names", lastCommand().params.Menu, "listen")
shades = {}
act("select", { id = "shade:" .. SHADE })
T.eq("a favorite the room itself does not list still opens its page", page().id, "shade:" .. SHADE)
shades = { SHADE }
act("home")
commands = {}
act("select", { id = "sensor:" .. RELAY })
T.eq("a touch switches a relay", lastCommand().command, "TOGGLE")
T.eq("the relay itself", lastCommand().device, RELAY)
change(RELAY, 1000, "1")
T.eq("and its tile follows", row("sensor:" .. RELAY).text, "On")
T.eq("lit", row("sensor:" .. RELAY).on, true)
T.eq("the agent that keeps the favorites is listened to", registered[IDENTITY], C4SystemEvents.OnDataToUI)
table.remove(favorites, 1)
navigator:systemEvent(changed(ROOM + 1))
ShimFireTimers()
T.eq("another room's change changes nothing", page().rows[1].id, "listen")
navigator:systemEvent(changed(ROOM))
ShimFireTimers()
T.eq("a change of this room's favorites is shown", page().rows[1].id, "lights")
favorites = {}
navigator:systemEvent(
  '<c4soap name="OnDataToUI"><param name="iddevice" type="number">'
    .. IDENTITY
    .. '</param><param name="data" type="string"><favorites_cleared/></param></c4soap>'
)
ShimFireTimers()
T.eq(
  "a room that keeps none shows its groups, in a navigator's order",
  labels(),
  "Watch,Listen,Lighting,Shades,Comfort,Security"
)
local comfortStatus = row("comfort").text
act("select", { id = "menu" })
T.eq(
  "the menu lists every group the room has, then the panel's settings",
  labels(),
  "Watch,Listen,Lighting,Shades,Comfort,Security,Settings"
)
T.eq("as a list", page().kind, "list")
T.eq("the agent is listened to only while the favorites show", registered[IDENTITY], nil)
T.eq("the settings show Control4's picture for them", row("settings").image, MAIN_MENU .. "settings.png")

T.section("The panel's settings")
act("select", { id = "settings" })
T.eq("are a list", page().id .. " " .. page().kind, "settings list")
T.eq(
  "of tile status, theme, accent, the screen saver and when it shows, the screen's rotation and touch calibration",
  labels(),
  "Tile Status,Theme,Accent Color,Screen Saver,Screen Saver After,Rotation,Calibrate Touch"
)
T.eq("tile status starts on", row("setting:tiles").text, "On")
T.eq("and lit", row("setting:tiles").on, true)
act("select", { id = "setting:tiles" })
T.eq("touching it turns it off, the list keeping its own status", row("setting:tiles").text, "Off")
T.eq("the driver is given the settings to keep", kept, { tileStatus = false })
T.eq("and told which changed", keptName, "tileStatus")
act("home")
T.eq("the comfort tile had a status", comfortStatus ~= nil, true)
T.eq("tiles then show their names only", row("comfort").text, nil)
T.eq("with their pictures and badges as before", row("comfort").badge ~= nil, true)
act("select", { id = "menu" })
act("select", { id = "settings" })
act("select", { id = "setting:tiles" })
act("home")
T.eq("touching it again turns it back on", row("comfort").text, comfortStatus)

T.section("Accent colors")
act("select", { id = "menu" })
act("select", { id = "settings" })
T.eq("the settings name the accent: the theme's own", row("accent").text, "Theme")
act("select", { id = "accent" })
T.eq("which lists the colors, the theme's own first", labels(), "Theme,Blue,Green,Yellow,Orange,Red,Purple,White")
T.eq("the theme's own marked", row("accent:theme").on, true)
T.eq("each shows a dot of its color", row("accent:green").swatch, "#34C759")
T.eq("as a dot", row("accent:green").icon, "swatch")
T.eq("the theme's own in the theme's color", row("accent:theme").swatch, "#00B4FF")
act("select", { id = "accent:orange" })
T.eq("picking one marks with it", page().accent, "#FF9500")
T.eq("marks it", row("accent:orange").on, true)
T.eq("and is kept", kept.accent, "Orange")
act("select", { id = "accent:theme" })
T.eq("the theme's own is the theme's again", page().accent, "#00B4FF")
T.eq("and kept as no choice", kept.accent, nil)

T.section("Themes")
act("select", { id = "menu" })
act("select", { id = "settings" })
T.eq("the settings name the theme", row("theme").text, "OS 3")
act("select", { id = "theme" })
T.eq("which lists the themes, the one drawn marked", labels(), "OS 3,X4")
T.eq("OS 3 marked", row("theme:os3").on, true)
act("select", { id = "theme:x4" })
T.eq("picking another draws the panel in it", page().theme, "x4")
T.eq("marks it", row("theme:x4").on, true)
T.eq("and is kept", kept.theme, "X4")
T.eq("with the X4 app's white for what is on while no accent is chosen", page().accent, "#FFFFFF")
act("home")
local X4_PICTURES = "http://192.0.2.10/driver/example/x4/"
T.eq("X4 leads the home page with the room's groups as pills", row("lights").kind, "pill")
T.eq(
  "drawn with the driver's own pictures, served under its file name",
  row("lights").image,
  X4_PICTURES .. "lighting.png"
)
T.truthy("Comfort's is a ring in its mode's color", row("comfort").image:match("^" .. X4_PICTURES .. "dial%-"))
T.eq("with the temperature in it", row("comfort").badge ~= nil, true)
T.eq("and in words", row("comfort").text, comfortStatus)
act("select", { id = "menu" })
T.eq("the settings have the driver's picture too", row("settings").image, X4_PICTURES .. "settings.png")
act("select", { id = "settings" })
act("select", { id = "theme" })
act("select", { id = "theme:os3" })
act("home")
T.eq("picking OS 3 again draws in it", page().theme, "os3")
T.eq("with Control4's pictures again", row("lights").image, MAIN_MENU .. "lighting_off.png")

T.section("Rotation")
act("select", { id = "menu" })
act("select", { id = "settings" })
T.eq("the screen starts unturned", page().rotation, 0)
T.eq("as the settings say", row("rotation").text, "0°")
act("select", { id = "rotation" })
T.eq("which lists the four turns", labels(), "0°,90°,180°,270°")
T.eq("the one drawn marked", row("rotation:0").on, true)
act("select", { id = "rotation:180" })
T.eq("picking another turns the screen", page().rotation, 180)
T.eq("marks it", row("rotation:180").on, true)
T.eq("and is kept", kept.rotation, 180)
act("home")
T.eq("every page carries it", page().rotation, 180)
act("select", { id = "menu" })
act("select", { id = "settings" })
T.eq("the settings name it", row("rotation").text, "180°")
act("select", { id = "rotation" })
act("select", { id = "rotation:0" })
T.eq("picking 0° turns it back", page().rotation, 0)

T.section("Calibrate Touch")
act("back")
T.eq("the settings offer a touch calibration", row("calibrate").label, "Calibrate Touch")
act("select", { id = "calibrate" })
T.eq("which the panel draws itself", page().id .. " " .. page().kind, "calibrate calibrate")
T.eq("under its title", page().title, "Calibrate Touch")
T.eq("and the driver keeps nothing of it", kept.calibrate, nil)
act("back")
T.eq("the panel closes it by going back to the settings", page().id, "settings")

T.section("Security")
act("select", { id = "security" })
T.eq("with no buttons under it, security goes straight to its locks and sensors", page().id, "sensors")
T.eq(
  "by name, without one filed under another menu",
  ids(),
  "sensor:" .. RELAY .. ",sensor:" .. MOTION .. ",sensor:" .. WINDOW .. ",sensor:" .. DOOR_LOCK
)
T.eq("a contact says whether it is open", row("sensor:" .. WINDOW).text, "Closed")
T.eq(
  "with Control4's picture for its kind and state",
  row("sensor:" .. WINDOW).image,
  FAVORITES .. "window-contact-sensor-closed.png"
)
T.eq("a relay that is on its lit relay", row("sensor:" .. RELAY).image, FAVORITES .. "relay-active.png")
T.eq("a detector says nothing while it detects nothing", row("sensor:" .. MOTION).text, nil)
T.eq("and shows its quiet picture", row("sensor:" .. MOTION).image, FAVORITES .. "motion-sensor-inactive.png")
T.eq("and is only read", row("sensor:" .. WINDOW).kind, "value")
change(WINDOW, 1000, "0")
T.eq("open, it says so", row("sensor:" .. WINDOW).text, "Open")
T.eq("and is lit", row("sensor:" .. WINDOW).on, true)
commands = {}
act("select", { id = "sensor:" .. WINDOW })
T.eq("a touch sends a contact nothing", #commands, 0)
T.eq("a lock on a relay says locked or unlocked", row("sensor:" .. DOOR_LOCK).text, "Locked")
T.eq("and can be switched", row("sensor:" .. DOOR_LOCK).kind, "toggle")
act("select", { id = "sensor:" .. DOOR_LOCK })
T.eq("by a touch", lastCommand().command, "TOGGLE")
buttons.SECURITY = { CLOCK }
act("home")
act("select", { id = "security" })
T.eq("with an experience button under it, security lists both", ids(), "sensors,button:" .. CLOCK .. ":security")
lights = {}
act("home")
act("select", { id = "lights" })
T.eq("a room with scenes and no lights goes straight to its scenes", page().id, "scenes")
lights = { BULB, PENDANT, SWITCH }
identity, favorites, contacts, shades = false, {}, {}, {}
buttons.COMFORT, buttons.SECURITY = {}, {}
variables[WINDOW][1000], variables[RELAY][1000] = "1", "0"
act("home")

T.section("Moving the panel to another room")
act("home")
T.eq("the room's name can be touched to move the panel", page().rooms, true)
act("select", { id = "rooms" })
T.eq("it lists the rooms", page().id, "rooms")
T.eq(
  "in the project's order, a hidden room left out, with no floors where there is one",
  labels(),
  "Living Room,Kitchen"
)
T.eq("this room is lit", row("room:" .. ROOM).on, true)
act("select", { id = "room:" .. ROOM })
T.eq("this room goes back to its home page", page().id, "home")
T.eq("and moves nothing", movedTo, nil)
act("select", { id = "rooms" })
act("select", { id = "room:" .. CELLAR })
T.eq("a hidden room is not moved to", movedTo, nil)
act("select", { id = "room:" .. KITCHEN })
T.eq("another room moves the panel", movedTo, KITCHEN)
T.eq("to its home page, under its name", page().title, "Kitchen")
floors = { { name = "Main", rooms = { ROOM } }, { name = "Upstairs", rooms = { KITCHEN, CELLAR } } }
navigator:refresh()
act("select", { id = "rooms" })
T.eq("with floors, each heads its rooms", labels(), "Main,Living Room,Upstairs,Kitchen")
T.eq("the room the panel is in now is the one lit", row("room:" .. KITCHEN).on, true)
act("select", { id = "room:" .. ROOM })
T.eq("and it moves back", movedTo, ROOM)
navigator:lock(true)
T.eq("locked, the name is not to be touched", page().rooms, nil)
count = #pages
act("select", { id = "rooms" })
T.eq("and there is no list of rooms", page().id, "home")
act("select", { id = "room:" .. KITCHEN })
T.eq("nor a move", movedTo, ROOM)
navigator:lock(false)
floors = { { name = "Main", rooms = { ROOM } } }
navigator:refresh()
act("home")
T.eq("a project with no other room offers no move", page().rooms, nil)
-- The mock gives a building the id 40 and the index of its first floor: House 41, Cottage 43.
floors = {
  { building = "House", name = "Main", rooms = { ROOM } },
  { building = "House", name = "Upstairs", rooms = { KITCHEN } },
  { building = "Cottage", name = "Main", rooms = { GUEST_HOUSE } },
}
navigator:refresh()
act("home")
act("select", { id = "rooms" })
T.eq("with buildings, the rooms of this room's building are listed", labels(), "Main,Living Room,Upstairs,Kitchen")
T.eq("under the building's name", page().title, "House")
act("back")
T.eq("back from them lists the buildings", page().id, "buildings")
T.eq("in the project's order", labels(), "House,Cottage")
T.eq("this room's building lit", row("building:41").on, true)
T.eq("and no other", row("building:43").on, nil)
act("select", { id = "building:43" })
T.eq("picking one lists its rooms, with no floor heading for its one floor", labels(), "Guest House")
T.eq("under its name", page().title, "Cottage")
act("back")
T.eq("back lists the buildings again", page().id, "buildings")
act("back")
T.eq("and back from the buildings goes to the page below", page().id, "home")
act("select", { id = "rooms" })
T.eq("touching the title lists this room's building again", page().title, "House")
act("back")
act("select", { id = "building:43" })
act("select", { id = "room:" .. GUEST_HOUSE })
T.eq("another building's room moves the panel", movedTo, GUEST_HOUSE)
T.eq("and All lists only the rooms of its building", table.concat(navigator:rooms(), ","), tostring(GUEST_HOUSE))
act("select", { id = "rooms" })
T.eq("touching its title lists its own building's rooms", labels(), "Guest House")
act("back")
act("select", { id = "building:41" })
act("select", { id = "room:" .. ROOM })
T.eq("and a room of the first moves it back", movedTo, ROOM)
T.eq("where All lists that building's rooms", table.concat(navigator:rooms(), ","), ROOM .. "," .. KITCHEN)
navigator:watch(99)
T.eq(
  "a room that is not in the project lists every building's rooms for All",
  table.concat(navigator:rooms(), ","),
  "99," .. ROOM .. "," .. KITCHEN .. "," .. GUEST_HOUSE
)
navigator:watch(ROOM)
floors = {
  { building = "House", name = "Main", rooms = { ROOM, KITCHEN } },
  { building = "Cottage", name = "Cottage", rooms = { GUEST_HOUSE } },
}
navigator:refresh()
act("select", { id = "rooms" })
T.eq("a building on one floor lists its rooms with no floor heading", labels(), "Living Room,Kitchen")
act("home")
floors = {
  { building = "House", name = "Main", rooms = { ROOM } },
  { building = "Cottage", name = "Main", rooms = { KITCHEN, GUEST_HOUSE } },
}
navigator:refresh()
act("home")
T.eq("a room alone in its building can still be moved from", page().rooms, true)
act("select", { id = "rooms" })
T.eq("its building's list holds only it", labels(), "Living Room")
act("home")
floors =
  { { building = "House", name = "Main", rooms = { ROOM } }, { building = "House", name = "Up", rooms = { KITCHEN } } }
navigator:refresh()
act("select", { id = "rooms" })
T.eq("a project with one building titles the list Rooms", page().title, "Rooms")
act("back")
T.eq("and back from it goes to the page below", page().id, "home")
act("select", { id = "building:41" })
T.eq("with no list of buildings to pick from", page().id, "home")
floors = nil
navigator:refresh()
act("home")

T.section("What it refuses")
T.eq("an unknown action", act("explode"), false)
T.eq("a return with nothing to take the panel back", act("return"), false)
count = #pages
act("select", { id = "nothing:1" })
T.eq("an unknown row changes nothing", #pages, count)

T.section("The panel reconnects")
act("home")
navigator:forget()
T.eq("nothing is listened to", next(navigator.watched), nil)
count = #pages
change(BULB, 1000, "1")
T.eq("nothing is given until it imports the page again", #pages, count)
navigator:imported()
T.eq("then it gets the home page", page().id, "home")
T.eq("as it is now", row("lights").text, "1 on")

T.section("The screen saver")
T.eq("every page says when it shows: two minutes by default", page().saver.after, 120)
T.falsy("in the project's clock, 12 hours here", page().saver.clock24)
local here, utc = os.date("*t"), os.date("!*t")
utc.isdst = here.isdst
T.eq("and its time zone", page().saver.offset, math.floor(os.difftime(os.time(here), os.time(utc)) + 0.5))
T.eq("with no weather while it comes from nowhere", page().saver.weather, nil)
act("select", { id = "menu" })
act("select", { id = "settings" })
T.eq("the settings say the clock", row("screensaver").text, "Clock")
act("select", { id = "screensaver" })
T.eq("which offers no weather", labels(), "Off,Clock")
local weatherSource = {
  reading = function()
    return { temperature = 43, high = 59, low = 42, text = "Cloudy", icon = "cloudy" }
  end,
}
navigator:useWeather(weatherSource)
navigator:push()
T.eq("the weather is offered once it comes from somewhere", labels(), "Off,Clock,Clock and Weather")
T.eq("and shown, as none was chosen", row("screensaver:weather").on, true)
T.eq("on the screen saver", page().saver.weather.text, "Cloudy")
T.eq("the driver asks for the weather while it shows", navigator:wantsWeather(), true)
act("select", { id = "screensaver:clock" })
T.eq("Clock leaves the weather out", page().saver.weather, nil)
T.eq("is kept", kept.saver, "clock")
T.eq("the driver told, to stop asking for it", keptName, "saver")
T.falsy("as it is not wanted", navigator:wantsWeather())
act("back")
act("select", { id = "saverafter" })
T.eq("the times listed", labels(), "1 minute,2 minutes,5 minutes,10 minutes")
T.eq("two minutes marked", row("saverafter:120").on, true)
act("select", { id = "saverafter:300" })
T.eq("the time chosen", page().saver.after, 300)
T.eq("is kept", kept.saverAfter, 300)
act("back")
T.eq("and named in the settings", row("saverafter").text, "5 minutes")
act("select", { id = "screensaver" })
act("select", { id = "screensaver:off" })
T.eq("Off never shows it", page().saver.after, 0)
act("back")
T.eq("nor asks when", row("saverafter"), nil)
navigator:restore({ saver = "weather", saverAfter = 600, rotation = 270 }, "X4")
navigator:push()
T.eq("settings kept are taken again", page().saver.after, 600)
T.eq("the screen's turn among them", page().rotation, 270)
T.eq("the weather among them", page().saver.weather.text, "Cloudy")
T.eq("the theme the driver gives is drawn while none is kept", page().theme, "x4")
navigator:useWeather(nil)
navigator:push()
T.eq("with the weather from nowhere again, the clock shows alone", page().saver.weather, nil)
T.eq("and the settings say the clock", row("screensaver").text, "Clock")
navigator:restore({ theme = "nonsense", rotation = 45 }, "nonsense")
navigator:push()
T.eq("a theme it does not know is OS 3", page().theme, "os3")
T.eq("and a turn it does not offer is none", page().rotation, 0)

T.section("What programming asks of the panel")
T.eq("no cue before programming gives one", #cues, 0)
navigator:cueImported()
T.eq("a panel taking its cues starts with none", cues[#cues], "")
act("select", { id = "lights" })
navigator:goTo()
T.eq("Go Home shows the home page", page().id, "home")
T.eq("on a panel woken", cues[#cues], "wake 1")
navigator:goTo("lights")
T.eq("Open Page opens Lighting", page().id, "lights")
T.eq("woken again, with a cue of its own", cues[#cues], "wake 2")
shades, contacts = { SHADE }, { WINDOW }
navigator:refresh()
for name, id in pairs(Navigator.PAGES) do
  navigator:goTo(id)
  T.neq("Open Page " .. name .. " opens a page of a room with everything", page().id, "home")
end
shades = {}
navigator:refresh()
navigator:goTo("shades")
T.eq("a page the room has nothing for opens the home page instead", page().id, "home")
T.eq("still on a panel woken", cues[#cues], "wake " .. navigator.cues)
navigator:cue("saver")
T.eq("Show Screen Saver", cues[#cues], "saver " .. navigator.cues)
navigator:cueImported()
T.eq("a panel coming back is not given the last cue again", cues[#cues], "")

-- Return to Room takes a panel moved to another room back to its own once it is left untouched. The panel times
-- it as it times its screen saver: the driver gives it the wait with each page while the panel shows another
-- room, and the panel asks to go back once it has been left untouched that long. These run the whole driver,
-- with rooms whose variables are empty.
do
  local F = require("c4_fixtures")
  local ESPHOME_BINDING = 5001

  local driverPath = F.repoRoot() .. "/drivers/esphome_navigator/driver.lua"
  local file = assert(io.open(F.repoRoot() .. "/drivers/esphome_navigator/driver.xml", "r"))
  local xml = file:read("*a")
  file:close()
  F.seedProperties(xml)
  F.answerConfig(xml)

  function C4:JsonEncode(value)
    return JSON:encode(value)
  end
  function C4:JsonDecode(text)
    return JSON:decode(text)
  end
  function C4:RoomGetId()
    return ROOM
  end
  function C4:GetProjectItems()
    return "<item><id>"
      .. ROOM
      .. "</id><name>Office</name><type>8</type></item>"
      .. "<item><id>"
      .. KITCHEN
      .. "</id><name>Kitchen</name><type>8</type></item>"
  end
  -- The rooms have nothing on and nothing in them, so a page builds from empty answers.
  function C4:GetDeviceVariable()
    return nil
  end
  function C4:GetDeviceVariables()
    return {}
  end
  function C4:GetControllerNetworkAddress()
    return "192.0.2.10"
  end
  local roomNames = { [ROOM] = "Office", [KITCHEN] = "Kitchen" }
  function C4:GetDeviceDisplayName(device)
    return roomNames[device]
  end

  --- How many times the driver has asked the device for its imports again, as it does each time it shows a room, and
  --- the page it last gave the device.
  local imports, published = 0, nil
  local send = C4.SendToProxy
  function C4:SendToProxy(binding, command, params, ...)
    if binding == ESPHOME_BINDING and command == "REQUEST_IMPORTS" then
      imports = imports + 1
    elseif binding == ESPHOME_BINDING and command == "STATE" and params.attribute == "page" then
      published = JSON:decode(params.state)
    end
    return send(self, binding, command, params, ...)
  end

  --- The room shown: the room media watches the variables of the room it shows.
  local shown = nil
  function C4:RegisterVariableListener(device)
    if device == ROOM or device == KITCHEN then
      shown = device
    end
  end

  dofile(driverPath)
  OnDriverInit()
  ShimLateInit()

  --- Set one of the driver's properties, as Composer does.
  --- @param name string
  --- @param value string
  local function set(name, value)
    Properties[name] = value
    OnPropertyChanged(name)
  end

  --- Call a `navigator` action on the driver, as the panel does.
  --- @param name string
  --- @param data? table<string, any>
  local function action(name, data)
    data = data or {}
    data.entity_id = "navigator.room"
    RFP.ACTION(ESPHOME_BINDING, "ACTION", { action = "navigator." .. name, data = SerializeSafe(data) })
  end

  --- The wait the device is given with its page, after it imports the page again as it does once the driver asks.
  --- @return integer|nil seconds
  local function wait()
    published = nil
    RFP.IMPORT(ESPHOME_BINDING, "IMPORT", { entity_id = "navigator.room", attribute = "page" })
    return published and published.return_after
  end

  --- Move the panel to the kitchen from its list of rooms, and count the imports asked for from there on.
  local function moveToKitchen()
    action("select", { id = "rooms" })
    imports = 0
    action("select", { id = "room:" .. KITCHEN })
    T.eq("the panel moves", imports, 1)
    T.eq("to the kitchen", shown, KITCHEN)
    imports = 0
  end

  --- Move the panel back to its own room from its list of rooms.
  local function moveHome()
    action("select", { id = "rooms" })
    action("select", { id = "room:" .. ROOM })
  end

  T.section("Return to Room: Never")
  T.eq("is the default", Properties["Return to Room"], "Never")
  moveToKitchen()
  T.eq("a moved panel is given no wait", wait(), nil)
  moveHome()

  T.section("Return to Room: Every wait it offers")
  local items, checked = 0, 0
  for item in xml:match("<name>Return to Room</name>.-<items>(.-)</items>"):gmatch("<item>(.-)</item>") do
    items = items + 1
    local minutes = tonumber(item:match("(%d+) minute")) or (item:match("1 hour") and 60)
    if minutes ~= nil then
      checked = checked + 1
      set("Return to Room", item)
      moveToKitchen()
      T.eq(item .. ": a moved panel is given it, in seconds", wait(), minutes * 60)
      moveHome()
    end
  end
  T.eq("each but Never is checked", checked, items - 1)

  T.section("Return to Room: The panel asking to go back")
  set("Return to Room", "After 1 minute")
  moveToKitchen()
  action("return")
  T.eq("takes it back", imports, 1)
  T.eq("to its own room", shown, ROOM)
  T.eq("which is given no wait", wait(), nil)
  imports = 0
  action("return")
  T.eq("asked again in its own room, it stays", imports, 0)

  T.section("Return to Room: Moved back to its own room")
  moveToKitchen()
  moveHome()
  T.eq("the panel is given no wait", wait(), nil)
  imports = 0
  action("return")
  T.eq("asked to go back after, it stays", imports, 0)

  T.section("Return to Room: Room, set while the panel is moved")
  moveToKitchen()
  set("Room", tostring(ROOM))
  T.eq("takes the panel to that room", imports, 1)
  T.eq("which is given no wait", wait(), nil)
  set("Room", "")

  T.section("Return to Room: Lock to Room, set while the panel is moved")
  moveToKitchen()
  set("Lock to Room", "Yes")
  T.eq("takes the panel back to its own room", shown, ROOM)
  T.eq("which is given no wait", wait(), nil)
  set("Lock to Room", "No")

  T.section("Return to Room: Changed while the panel is moved")
  moveToKitchen()
  T.eq("the panel shows the kitchen with the wait", wait(), 60)
  set("Return to Room", "Never")
  T.eq("to Never, the page it shows loses the wait", published.return_after, nil)
  set("Return to Room", "After 5 minutes")
  T.eq("turned on, the page it shows gains it", published.return_after, 300)
end

T.finish()
