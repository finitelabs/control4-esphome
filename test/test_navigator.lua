-- Tests the navigator: the pages it builds for a panel from a room's lists and its devices' variables, and what a
-- touch on the panel sends the room and its devices; browsing a media service through Control4's media library; a
-- picture in each theme for everything a panel can draw; and the screen saver's weather.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_navigator.lua

local T = require("testlib")

require("c4_shim")

-- Tests the navigator: the pages it builds for a panel from a room's lists and its devices' variables, and what a
-- touch on the panel sends the room and its devices.
do
  require("drivers-common-public.global.lib")
  require("drivers-common-public.global.handlers")
  require("drivers-common-public.global.timer")

  local JSON = require("JSON")
  local RoomMedia = require("esphome.navigator.room_media")
  local Navigator = require("esphome.navigator")
  local Pictures = require("esphome.navigator.pictures")

  local ROOM, DIGITAL_MEDIA, AGENT = 19, 100002, 3
  local MY_MUSIC, APPLE_TV = 24, 944
  --- The driver behind the room's media service, which lists the service's icon with its screens.
  local MY_MUSIC_DRIVER = 23
  local BULB, PENDANT, SWITCH = 831, 612, 700
  local MOCK, HALLWAY = 788, 591
  local CLOCK, WEB_PAGE, WEB_VIEW = 2052, 2917, 2918
  local FAN, SHADE, SHUTTER = 760, 2543, 2544
  local IDENTITY, WINDOW, RELAY, MOTION, DOOR_LOCK, PUMP = 5, 1907, 2056, 1966, 1971, 1972
  local HOME_SCREEN = 6
  --- A security panel's partition, bound to the room while `securityPanel` is set.
  local PERIMETER = 2200
  local INTERIOR = 2201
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
    [PERIMETER] = { [1002] = "1", [1007] = "DISARMED_READY", [1012] = "" },
    [INTERIOR] = { [1002] = "0", [1007] = "ARMED", [1012] = "Arm All Areas" },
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
    [PERIMETER] = "Perimeter",
    [INTERIOR] = "Interior",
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
  --- The partitions the room lists under Security, in its order.
  local partitions = {}
  --- Whether the project has an Identity agent, the favorites it keeps for the room, and the room's contacts and relays.
  local identity, favorites, contacts = false, {}, {}
  --- Whether the project has a Home Screen agent, the room's chips as it keeps them, the lights its lighting chip leaves
  --- out, the room's lighting mode, and the chip actions it was told to run.
  local homeScreen, chipOrder, chipHidden, chipExcluded, lightingMode, chipRuns = false, {}, {}, {}, "lights", {}
  --- The security panel's setup, as its partition gives it to a navigator; none for one that says nothing of itself.
  local partitionSetup = nil
  --- How the room's security panel lists its zones; nil while it lists none.
  local zoneList = nil
  --- The room's wallpaper preferences as the agent keeps them.
  local wallpaperPrefs = {
    wallpaper = "/media/wallpaper/onscreen/default/4.0-d-deepsea.jpg",
    use_user_wallpaper = "False",
    user_wallpaper = "/media/wallpaper/user/primaryuser_1_photo.jpg",
  }
  --- Other rooms' wallpapers, where theirs is not the room's.
  local roomWallpapers = {}
  local registered = {}
  local buttonWords = { [CLOCK] = "" }
  --- What each button's state gives as its icon: the name of one of the states it lists, or an address.
  local buttonIcons = {}
  local shades = {}
  local temperatureHidden, temperatureFrom = false, MOCK
  --- The partition bound to the room's security binding, when one is.
  local securityPanel = nil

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
    fan_state = 1108,
    humidity = 1138,
    humidity_mode = 1139,
    humidity_state = 1141,
    setpoint_humidify = 1142,
    setpoint_dehumidify = 1143,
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
  --- What the controller holds of a device under one key.
  local function deviceData(device, key)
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
  function C4:GetDeviceData(device, key)
    if key ~= nil then
      return deviceData(device, key)
    end
    -- The whole document, as lib.utils' GetDeviceData asks for it. A source's proxy leaves its proxy element empty and
    -- names itself as its control, as a controller gives it; a contact's or relay's names its proxy.
    local document = {}
    local proxy = deviceData(device, "proxy")
    if proxy ~= nil and not proxy:match("^contactsingle") and not proxy:match("^relaysingle") then
      table.insert(document, "<proxy/><control>" .. proxy .. "</control>")
    elseif proxy ~= nil then
      table.insert(document, "<proxy>" .. proxy .. "</proxy>")
    end
    local capabilities = deviceData(device, "capabilities")
    if capabilities ~= nil then
      table.insert(document, "<capabilities>" .. capabilities .. "</capabilities>")
    end
    return table.concat(document)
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
    if file == "security.c4i" then
      return { [PERIMETER] = "Perimeter", [INTERIOR] = "Interior" }
    elseif file == "fan.c4i" then
      return { [FAN] = "Ceiling Fan" }
    elseif file == "control4_agent_identity.c4i" then
      return identity and { [IDENTITY] = "Identity" } or nil
    elseif file == "homescreen_agent.c4z" then
      return homeScreen and { [HOME_SCREEN] = "Home Screen" } or nil
    end
    return file == "control4_agent_adv_lighting.c4i" and { [AGENT] = "Advanced Lighting" } or nil
  end
  function C4:GetBoundProviderDevice(device, binding)
    if device == MY_MUSIC and binding == 5001 then
      return MY_MUSIC_DRIVER
    end
    if device == ROOM and binding == 14 then
      return securityPanel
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
    -- Whether the device's answers to navigators were listened to when it was sent the command.
    commands[#commands + 1] = { device = device, command = command, params = params or {}, heard = registered[device] }
  end

  --- What a thermostat's proxy answers of its presets, schedule and extras, by the request.
  local proxyAnswers = {}

  --- The room's lists as it gives them to a navigator, and an experience button's state.
  local function uiRequest(id, request, params)
    if proxyAnswers[id] ~= nil and proxyAnswers[id][request] ~= nil then
      return proxyAnswers[id][request]
    elseif request == "GET_LISTEN_DEVICES" then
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
        .. "<source><id>4294966302</id><type>SPECIAL_SECURITY_CONTACTS</type></source>"
        .. sources(partitions, "Security")
        .. sources(buttons.SECURITY, "UIButton")
        .. "</sources>"
    elseif request == "GET_LOCATION" and id == IDENTITY then
      return "<location><favorites>" .. table.concat(favorites) .. "</favorites><preferences/></location>"
    elseif request == "GET_CHIP_ORDER" and id == HOME_SCREEN then
      local visibility = {}
      for _, chip in ipairs(chipOrder) do
        visibility[#visibility + 1] = '"' .. chip .. '":' .. tostring(not chipHidden[chip])
      end
      return '<json_data>{"chip_order":["'
        .. table.concat(chipOrder, '","')
        .. '"],"chip_visibility":{'
        .. table.concat(visibility, ",")
        .. "}}</json_data>"
    elseif request == "GET_LIGHTING" and id == HOME_SCREEN then
      local out = {}
      for _, light in ipairs(lights) do
        out[#out + 1] = '{"id":' .. light .. ',"name":"x","excluded":' .. tostring(chipExcluded[light] == true) .. "}"
      end
      return '<json_data>{"ready":true,"room_id":'
        .. ROOM
        .. ',"room_lights":[{"id":'
        .. ROOM
        .. ',"name":"Room","lights":['
        .. table.concat(out, ",")
        .. ']}],"site_mode":"'
        .. lightingMode
        .. '"}</json_data>'
    elseif id == HOME_SCREEN and request:match("^__") then
      chipRuns[#chipRuns + 1] = request
      return ""
    elseif request == "GET_LOCATION_PREFERENCES" and id == IDENTITY then
      local out = { "<location_preferences>" }
      local other = roomWallpapers[tonumber((params or {}).LOCATION_ID)]
      for name, value in pairs(other and { wallpaper = other } or wallpaperPrefs) do
        out[#out + 1] = "<" .. name .. ">" .. value .. "</" .. name .. ">"
      end
      return table.concat(out) .. "</location_preferences>"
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
    elseif request == "GET_SETUP" and id == PERIMETER then
      return partitionSetup
    elseif request == "GET_ZONE_LIST" and id == PERIMETER then
      return zoneList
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

  ShimSetUIRequest(function(id, request, params)
    local answer = uiRequest(id, request, params)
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
  T.eq("drawn around a dial", page().kind, "thermostat")
  T.eq("what it is doing: waiting, where it reports off in a mode that runs", row("status").label, "Idle")
  T.eq("its ring in cool's colors, top to bottom", row("dial").ring, { "#0097FF", "#00CEF0" })
  T.eq("not swept", row("dial").sweep, nil)
  T.eq("and faint while it waits", row("dial").on, nil)
  T.eq("its mode, with the others a touch away", row("modes:" .. MOCK).text, "Cool")
  T.eq("drawn as the mode it is in", row("modes:" .. MOCK).icon, "cool")
  T.eq("no fan row for a thermostat with one fan mode", row("fans:" .. MOCK), nil)
  T.eq("and no hold row for one with none", row("holds:" .. MOCK), nil)
  T.eq("cooling shows the cool setpoint", row("cool:" .. MOCK).text, "24\194\176")
  T.eq("in blue", row("cool:" .. MOCK).color, "#00CEF0")
  T.eq("and not the heat setpoint", row("heat:" .. MOCK), nil)
  T.eq("the dial runs from the lowest the setpoint allows", row("dial").min, 10)
  T.eq("to the highest", row("dial").max, 26)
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
  listening[MOCK .. ":1135"] = nil
  OnSystemEvent(
    '<c4soap async="1" name="OnVariableAdded" result="0"><param name="iddevice" type="ulong">'
      .. MOCK
      .. '</param><param name="idvariable" type="ulong">1135</param></c4soap>'
  )
  T.truthy("and still does after its driver updates, which adds its variables back", listening[MOCK .. ":1135"])
  act("set", { id = "cool:" .. MOCK, value = "-" })
  ShimFireTimers()
  ShimFireTimers()
  T.eq("a setpoint the thermostat never takes gives way to its own", row("cool:" .. MOCK).text, "25\194\176")
  T.eq("a setpoint carries its own lowest", row("cool:" .. MOCK).min, 10)
  T.eq("and highest", row("cool:" .. MOCK).max, 26)
  T.eq("and its steps", row("cool:" .. MOCK).step, 0.5)
  commands = {}
  act("set", { id = "cool:" .. MOCK, value = "22.3" })
  T.eq(
    "a balloon let go on the dial shows at once, in the thermostat's steps",
    row("cool:" .. MOCK).text,
    "22.5\194\176"
  )
  ShimFireTimers()
  T.eq("and is sent as a cool setpoint", lastCommand().params.CELSIUS, 22.5)
  act("set", { id = "cool:" .. MOCK, value = "40" })
  T.eq("one past its limits is held to them", row("cool:" .. MOCK).text, "26\194\176")
  ShimFireTimers()
  ShimFireTimers()
  change(MOCK, 1107, "Cool")
  T.eq("full while it cools", row("dial").on, true)
  change(MOCK, 1107, "Stage 1 Heat")
  T.eq("saying what it does", row("status").label, "Stage 1 Heat")
  T.eq("a cool mode's ring is not lit by heat", row("dial").on, nil)
  T.eq("nor colored by it", row("dial").ring[1], "#0097FF")
  change(MOCK, 1107, "Off")
  act("select", { id = "modes:" .. MOCK })
  T.eq("the mode row lists the modes", #page().rows, 4)
  T.eq("the current one marked", row("mode:" .. MOCK .. ":Cool").on, true)
  act("select", { id = "mode:" .. MOCK .. ":Auto" })
  T.eq("picking one sets it", lastCommand().command, "SET_MODE_HVAC")
  T.eq("by name", lastCommand().params.MODE, "Auto")
  T.eq("and returns to the thermostat", page().id, "thermostat:" .. MOCK)
  change(MOCK, 1104, "Auto")
  T.truthy("auto shows both setpoints", row("heat:" .. MOCK) and row("cool:" .. MOCK))
  T.eq("heat's in orange", row("heat:" .. MOCK).color, "#F59123")
  change(MOCK, 1107, "Heat")
  T.eq("while it heats its ring is heat's colors", row("dial").ring, { "#F59123", "#F59123", "#F84001" })
  T.eq("full", row("dial").on, true)
  change(MOCK, 1107, "Cool")
  T.eq("cool's while it cools", row("dial").ring[1], "#0097FF")
  change(MOCK, 1107, "Off")
  T.eq("and while it waits all of them", row("dial").ring, { "#1A9BFB", "#23CDEE", "#FF8C00", "#F84302" })
  T.eq("swept around from the bottom", row("dial").sweep, true)
  T.eq("faint", row("dial").on, nil)
  T.eq("the dial spanning both: from heat's lowest", row("dial").min, 4)
  T.eq("to heat's highest", row("dial").max, 32)
  variables[MOCK][1100] = "FAHRENHEIT"
  change(MOCK, 1100, "FAHRENHEIT")
  T.eq("a thermostat in Fahrenheit shows Fahrenheit", row("heat:" .. MOCK).text, "68\194\176")
  commands = {}
  act("set", { id = "heat:" .. MOCK, value = "-" })
  ShimFireTimers()
  T.eq("and steps by whole degrees", lastCommand().params.FAHRENHEIT, 67)
  ShimFireTimers()
  T.eq("a thermostat with nothing to humidify or dehumidify has no tabs", page().strip, nil)
  setups[MOCK].has_humidity, setups[MOCK].can_humidify, setups[MOCK].can_dehumidify = "True", "True", "True"
  setups[MOCK].humidity_modes = "Off,Humidify,Dehumidify,Auto"
  setups[MOCK].setpoint_humidify_min, setups[MOCK].setpoint_humidify_max = "10", "60"
  setups[MOCK].setpoint_dehumidify_min, setups[MOCK].setpoint_dehumidify_max = "30", "90"
  variables[MOCK][1138], variables[MOCK][1141] = "41", "Off"
  variables[MOCK][1142], variables[MOCK][1143] = "35", "55"
  change(MOCK, 1139, "Humidify")
  T.eq("one that humidifies has a Temperature tab", page().strip[1].label, "Temperature")
  T.eq("shown", page().strip[1].on, true)
  local depth = #navigator.stack
  act("select", { id = "humidity:" .. MOCK })
  T.eq("and a Humidity tab, which takes its place", page().id, "humidity:" .. MOCK)
  T.eq("rather than opening over it", #navigator.stack, depth)
  T.eq("drawn around a dial", page().kind, "thermostat")
  T.eq("with the humidity in it", row("dial").text, "41%")
  T.eq("its ring in humidify's colors", row("dial").ring, { "#E1F983", "#00E1F1" })
  T.eq("faint while it waits", row("dial").on, nil)
  T.eq("saying it waits", row("status").label, "Idle")
  T.eq("humidify shows the humidify setpoint", row("humidify:" .. MOCK).text, "35%")
  T.eq("in light blue", row("humidify:" .. MOCK).color, "#56FDFF")
  T.eq("and not the dehumidify one", row("dehumidify:" .. MOCK), nil)
  T.eq("the dial runs over the setpoint's limits", row("dial").min, 10)
  T.eq("to its highest", row("dial").max, 60)
  T.eq("the humidity mode is a button", row("humiditymodes:" .. MOCK).label, "Mode")
  T.eq("naming the mode", row("humiditymodes:" .. MOCK).text, "Humidify")
  commands = {}
  act("set", { id = "humidify:" .. MOCK, value = "42.4" })
  T.eq("a humidity setpoint shows at once", row("humidify:" .. MOCK).text, "42%")
  ShimFireTimers()
  T.eq("and is sent", lastCommand().command, "SET_SETPOINT_HUMIDIFY")
  T.eq("as a whole percentage", lastCommand().params.SETPOINT, 42)
  ShimFireTimers()
  change(MOCK, 1141, "Humidify")
  T.eq("its ring full while it humidifies", row("dial").on, true)
  change(MOCK, 1139, "Auto")
  T.truthy("auto shows both humidity setpoints", row("humidify:" .. MOCK) and row("dehumidify:" .. MOCK))
  T.eq("dehumidify's in yellow", row("dehumidify:" .. MOCK).color, "#FFDA64")
  T.eq("the ring in both's colors", row("dial").ring, { "#FFD760", "#00E1F1" })
  T.eq("the dial spanning both", row("dial").max, 90)
  act("select", { id = "humiditymodes:" .. MOCK })
  T.eq("the mode button lists the humidity modes", #page().rows, 4)
  act("select", { id = "humiditymode:" .. MOCK .. ":Dehumidify" })
  T.eq("picking one sets it", lastCommand().command, "SET_MODE_HUMIDITY")
  T.eq("by name", lastCommand().params.MODE, "Dehumidify")
  T.eq("and returns to the humidity", page().id, "humidity:" .. MOCK)
  act("select", { id = "thermostat:" .. MOCK })
  T.eq("the Temperature tab takes its place again", page().id, "thermostat:" .. MOCK)
  T.eq("leaving the way back as it was", #navigator.stack, depth)
  setups[MOCK].has_humidity, setups[MOCK].can_humidify, setups[MOCK].can_dehumidify = nil, nil, nil
  navigator:push()
  T.eq("a thermostat that no longer reports its humidity loses its tabs", page().strip, nil)
  setups[MOCK].has_humidity = "True"
  navigator:push()
  T.eq(
    "one that only reports its humidity has a Humidity tab too",
    strip(),
    "thermostat:" .. MOCK .. "*,humidity:" .. MOCK
  )
  act("select", { id = "humidity:" .. MOCK })
  T.eq("with its humidity in the dial", row("dial").text, "41%")
  T.eq("and nothing to set", row("humidify:" .. MOCK), nil)
  act("select", { id = "thermostat:" .. MOCK })
  setups[MOCK].has_humidity = nil

  T.section("A thermostat's schedule")
  --- A preset as GET_PRESETS gives it, its fields a document of their own in an attribute.
  local function preset(name, fields)
    local inner = { "<preset_fields>" }
    for _, field in ipairs(fields) do
      inner[#inner + 1] = '<field id="' .. field[1] .. '" value="' .. field[2] .. '"/>'
    end
    inner[#inner + 1] = "</preset_fields>"
    local escaped = table.concat(inner):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;")
    return '<preset name="' .. name .. '" preset_fields="' .. escaped .. '" preset_edit="all"/>'
  end
  local function scheduleIds()
    local out = {}
    for _, candidate in ipairs(page().rows or {}) do
      out[#out + 1] = candidate.id or "-"
    end
    return table.concat(out, ",")
  end
  local M = tostring(MOCK)
  proxyAnswers[MOCK] = {
    GET_PRESETS = "<presets>"
      .. preset("Home", { { "heat_setpoint_f", "68" }, { "cool_setpoint_f", "76" } })
      .. preset("Away", { { "heat_setpoint_f", "62" }, { "cool_setpoint_f", "82" } })
      .. "</presets>",
    GET_PRESET_EVENTS = '<events><event preset="Away" weekday="1" hour="8" minute="30"/>'
      .. '<event preset="Home" weekday="1" hour="7" minute="0"/><event preset="Home" weekday="2" hour="6" minute="0"/>'
      .. "</events>",
  }
  setups[MOCK].can_preset, setups[MOCK].can_preset_schedule = "True", "True"
  navigator:push()
  T.eq("a thermostat that keeps a schedule has a Schedule tab", strip(), "thermostat:" .. M .. "*,schedule:" .. M)
  depth = #navigator.stack
  act("select", { id = "schedule:" .. M })
  T.eq("which takes the Temperature tab's place", page().id, "schedule:" .. M)
  T.eq("rather than opening over it", #navigator.stack, depth)
  T.eq("a list", page().kind, "list")
  T.eq("the thermostat's answers to navigators are listened to", registered[MOCK], C4SystemEvents.OnDataToUI)
  act("select", { id = "day:" .. M .. ":1" })
  T.eq("a bar of days leads it, Monday first", row("days:" .. M).choices[1].label, "Mon")
  T.eq("Sunday last", row("days:" .. M).choices[7].id, "day:" .. M .. ":0")
  T.eq("the day picked marked", row("days:" .. M).choices[1].on, true)
  T.eq("the others not", row("days:" .. M).choices[2].on, nil)
  T.eq(
    "the day's events follow in time order",
    scheduleIds(),
    "days:" .. M .. ",event:" .. M .. ":1:7:0:Home,event:" .. M .. ":1:8:30:Away"
  )
  local home = row("event:" .. M .. ":1:7:0:Home")
  T.eq("each at its time", home.text, "7:00 AM")
  T.eq("with its preset", home.label, "Home")
  T.eq("and the preset's setpoints, heat first", home.values[1].text, "68\194\176")
  T.eq("in orange", home.values[1].color, "#FF8800")
  T.eq("then cool", home.values[2].text, "76\194\176")
  T.eq("in blue", home.values[2].color, "#00CEFF")
  T.eq(
    "Copy and Add sit with the tabs",
    strip(),
    "thermostat:" .. M .. ",schedule:" .. M .. "*,copy:" .. M .. ",add:" .. M
  )
  act("select", { id = "day:" .. M .. ":3" })
  T.eq("a day with nothing on it says so", row("none").label, "No presets scheduled")
  T.eq("and how to add one", row("none").sub, "Touch + to schedule a preset.")
  act("select", { id = "day:" .. M .. ":1" })

  act("select", { id = "event:" .. M .. ":1:7:0:Home" })
  T.eq("an event opens to set its time", page().id, "event:" .. M)
  T.eq("titled with its day", page().title, "Monday")
  T.eq("naming its preset", row("what").text, "Home")
  T.eq("its hour", row("hour:" .. M).text, "7 AM")
  T.eq("its minute", row("minute:" .. M).text, "00")
  T.eq("in steps of five", row("minute:" .. M).step, 5)
  act("set", { id = "hour:" .. M, value = "+" })
  act("set", { id = "minute:" .. M, value = "-" })
  T.eq("the hour steps", row("hour:" .. M).text, "8 AM")
  T.eq("and the minute goes round", row("minute:" .. M).text, "55")
  T.eq("Remove asks first", row("remove:" .. M).confirm, "Remove this from the schedule?")
  commands = {}
  act("select", { id = "save:" .. M })
  T.eq("Save moves the event", lastCommand().command, "PRESET_EVENT_MODIFY")
  T.eq("named as it was", lastCommand().params.HOUR, 7)
  T.eq("to its new time", lastCommand().params.NEW_HOUR, 8)
  T.eq("and minute", lastCommand().params.NEW_MINUTE, 55)
  T.eq("on the same day", lastCommand().params.NEW_WEEKDAY, 1)
  T.eq("and goes back to the schedule", page().id, "schedule:" .. M)
  act("select", { id = "event:" .. M .. ":1:8:30:Away" })
  commands = {}
  act("select", { id = "save:" .. M })
  T.eq("Save with nothing changed sends nothing", #commands, 0)
  act("select", { id = "event:" .. M .. ":1:8:30:Away" })
  act("select", { id = "remove:" .. M })
  T.eq("Remove deletes the event", lastCommand().command, "PRESET_EVENT_DELETE")
  T.eq("by its preset", lastCommand().params.PRESET, "Away")
  T.eq("day", lastCommand().params.WEEKDAY, 1)
  T.eq("and time", lastCommand().params.MINUTE, 30)
  T.eq("and goes back", page().id, "schedule:" .. M)

  act("select", { id = "add:" .. M })
  T.eq("Add opens a new event", page().id, "event:" .. M)
  T.eq("with the first preset", row("eventpreset:" .. M).text, "Home")
  T.eq("a minute in steps of five", tonumber(row("minute:" .. M).text) % 5, 0)
  T.eq("and an Add button", row("save:" .. M).label, "Add")
  T.eq("and nothing to remove", row("remove:" .. M), nil)
  act("select", { id = "eventpreset:" .. M })
  T.eq("its preset can be picked", labels(), "Home,Away")
  act("select", { id = "pickpreset:" .. M .. ":Away" })
  T.eq("which shows on the event", row("eventpreset:" .. M).text, "Away")
  local hour = navigator.draft.hour
  act("select", { id = "save:" .. M })
  T.eq("Add adds it", lastCommand().command, "PRESET_EVENT_ADD")
  T.eq("with its preset", lastCommand().params.PRESET, "Away")
  T.eq("on the day shown", lastCommand().params.WEEKDAY, 1)
  T.eq("at its hour", lastCommand().params.HOUR, hour)

  act("select", { id = "copy:" .. M })
  T.eq("Copy lists the other days", page().title, "Copy Monday to")
  T.eq("six of them and the button", #page().rows, 7)
  act("select", { id = "copyday:" .. M .. ":2" })
  act("select", { id = "copyday:" .. M .. ":3" })
  T.eq("each picked is on", row("copyday:" .. M .. ":2").on, true)
  commands = {}
  act("select", { id = "copyrun:" .. M })
  T.eq("copying clears what a day had", commands[1].command, "PRESET_EVENT_DELETE")
  T.eq("Tuesday's event", commands[1].params.WEEKDAY, 2)
  T.eq("then adds Monday's", commands[2].command, "PRESET_EVENT_ADD")
  T.eq("on Tuesday", commands[2].params.WEEKDAY, 2)
  T.eq("and on Wednesday, which had nothing", #commands, 5)
  T.eq("and goes back", page().id, "schedule:" .. M)

  proxyAnswers[MOCK].GET_PRESET_EVENTS = '<events><event preset="Home" weekday="1" hour="9" minute="15"/></events>'
  local before = #pages
  navigator:systemEvent(
    '<c4soap name="OnDataToUI"><param name="iddevice" type="number">'
      .. M
      .. '</param><param name="data" type="string"><events/></param></c4soap>'
  )
  ShimFireTimers()
  T.truthy("the thermostat saying its events changed builds the page again", #pages > before)
  T.eq("with them", scheduleIds(), "days:" .. M .. ",event:" .. M .. ":1:9:15:Home")
  proxyAnswers[MOCK].GET_PRESETS = "<presets/>"
  navigator:push()
  T.eq("with no presets there is nothing to add", strip(), "thermostat:" .. M .. ",schedule:" .. M .. "*")

  setups[MOCK].can_preset, setups[MOCK].schedule_entries_per_day = "False", "3"
  setups[MOCK].setpoint_heatcool_deadband_f = "3"
  proxyAnswers[MOCK].GET_SCHEDULE = "<scheduleV2>"
    .. '<schedule_entry DayOfWeek="1" EntryIndex="0" EntryName="Wake" EntryTime="390" IsEnabled="true"'
    .. ' HeatSetpoint="2932" CoolSetpoint="2982"/>'
    .. '<schedule_entry DayOfWeek="1" EntryIndex="1" EntryName="Leave" EntryTime="480" IsEnabled="false"'
    .. ' HeatSetpoint="2900" CoolSetpoint="3000"/>'
    .. '<schedule_entry DayOfWeek="1" EntryIndex="2" EntryName="Sleep" EntryTime="1320" IsEnabled="true"'
    .. ' HeatSetpoint="2900" CoolSetpoint="2982"/>'
    .. "</scheduleV2>"
  navigator:push()
  T.eq(
    "a thermostat without presets lists its slots in use",
    scheduleIds(),
    "days:" .. M .. ",slot:" .. M .. ":1:0,slot:" .. M .. ":1:2"
  )
  T.eq("named", row("slot:" .. M .. ":1:0").label, "Wake")
  T.eq("at their times", row("slot:" .. M .. ":1:2").text, "10:00 PM")
  T.eq("with their setpoints in the thermostat's scale", row("slot:" .. M .. ":1:0").values[1].text, "68\194\176")
  T.eq("cool too", row("slot:" .. M .. ":1:0").values[2].text, "77\194\176")
  T.eq(
    "and both Copy and Add while a slot is free",
    strip(),
    "thermostat:" .. M .. ",schedule:" .. M .. "*,copy:" .. M .. ",add:" .. M
  )
  act("select", { id = "slot:" .. M .. ":1:0" })
  T.eq("a slot opens with its name", row("what").label, "Wake")
  T.eq("its heat setpoint", row("slotheat:" .. M).text, "68\194\176")
  T.eq("named for what it sets", row("slotheat:" .. M).label, "Heat Below")
  for _ = 1, 6 do
    act("set", { id = "slotcool:" .. M, value = "-" })
  end
  T.eq("cool steps down", row("slotcool:" .. M).text, "71\194\176")
  T.eq("heat stays while they are as far apart as the thermostat keeps them", row("slotheat:" .. M).text, "68\194\176")
  act("set", { id = "slotcool:" .. M, value = "-" })
  T.eq("closer, heat is pushed down", row("slotheat:" .. M).text, "67\194\176")
  commands = {}
  act("select", { id = "save:" .. M })
  T.eq("Save sends the slot", lastCommand().command, "UPDATE_SCHEDULE_ENTRIES")
  T.truthy(
    "at its time, in use",
    lastCommand().params.ENTRIES:find('EntryIndex="0" IsEnabled="true" EntryTime="390"', 1, true)
  )
  T.truthy(
    "with its setpoints in tenths of a kelvin",
    lastCommand().params.ENTRIES:find('HeatSetpoint="2926" CoolSetpoint="2943"', 1, true)
  )
  act("select", { id = "add:" .. M })
  T.eq("Add with one slot free opens it", row("what").label, "Leave")
  T.eq("to be added", row("save:" .. M).label, "Add")
  act("select", { id = "save:" .. M })
  T.truthy("putting it in use", lastCommand().params.ENTRIES:find('EntryIndex="1" IsEnabled="true"', 1, true))
  act("select", { id = "slot:" .. M .. ":1:2" })
  act("select", { id = "remove:" .. M })
  T.truthy(
    "Remove puts a slot out of use",
    lastCommand().params.ENTRIES:find('EntryIndex="2" IsEnabled="false" EntryTime="1320"', 1, true)
  )
  act("select", { id = "copy:" .. M })
  act("select", { id = "copyday:" .. M .. ":0" })
  act("select", { id = "copyrun:" .. M })
  local copied = lastCommand().params.ENTRIES
  T.truthy(
    "Copy sets every slot of the day on the days picked",
    copied:find('DayOfWeek="0" EntryIndex="1" IsEnabled="false"', 1, true)
  )
  local _, lines = copied:gsub("<ScheduleEntryUpdate ", "")
  T.eq("all three", lines, 3)
  proxyAnswers[MOCK].GET_SCHEDULE = "<scheduleV2>"
    .. '<schedule_entry DayOfWeek="1" EntryIndex="0" EntryName="Wake" EntryTime="390" IsEnabled="true"'
    .. ' HeatSetpoint="2951" CoolSetpoint="2985"/>'
    .. "</scheduleV2>"
  act("select", { id = "slot:" .. M .. ":1:0" })
  act("set", { id = "hour:" .. M, value = "+" })
  act("select", { id = "save:" .. M })
  T.truthy("a slot moved to a new time", lastCommand().params.ENTRIES:find('EntryTime="450"', 1, true))
  T.truthy(
    "keeps setpoints that fall between its steps",
    lastCommand().params.ENTRIES:find('HeatSetpoint="2951" CoolSetpoint="2985"', 1, true)
  )
  setups[MOCK].can_preset, setups[MOCK].can_preset_schedule, setups[MOCK].schedule_entries_per_day = nil, nil, nil
  setups[MOCK].setpoint_heatcool_deadband_f = nil
  act("select", { id = "thermostat:" .. M })

  T.section("A thermostat's extras")
  setups[MOCK].can_change_scale, setups[MOCK].has_extras = "True", "True"
  proxyAnswers[MOCK].GET_EXTRAS_SETUP = "<extras_setup><extra>"
    .. '<object id="eco" type="switch" label="Eco" command="SET_ECO"><extraparameters>'
    .. '<param name="ZONE" value="1"/><param name="UNITS" object_link_id="units"/></extraparameters></object>'
    .. '<section label="Display">'
    .. '<object id="bright" type="slider" label="Brightness" command="SET_BRIGHT" min="0" max="100" res="10"/>'
    .. '<object id="units" type="list" label="Units" command="SET_UNITS" param_name="UNITS">'
    .. '<list maxselections="1" minselections="1"><item text="Metric" value="m"/><item text="Imperial" value="i"/>'
    .. "</list></object>"
    .. '<object id="offset" type="number" label="Offset" command="SET_OFFSET" min="-5" max="5" resolution="0.5"/>'
    .. '<object id="when" type="date" label="When" command="SET_WHEN"/>'
    .. '<object id="secret" type="text" label="Secret" hidden="true"/></section>'
    .. '<section label="Account"><object id="link" type="button" label="Link" buttontext="Get Link"'
    .. ' command="LINK" hidden="true"/></section>'
    .. '<section label="About"><object id="version" type="text" label="Version"/>'
    .. '<object id="pin" type="textfield" label="PIN" password="true" command="SET_PIN"/>'
    .. '<object id="reset" type="button" label="Filter" buttontext="Reset" command="RESET"/></section>'
    .. "</extra></extras_setup>"
  proxyAnswers[MOCK].GET_EXTRAS_STATE = '<extras_state><extra><object id="eco" value="true"/>'
    .. '<object id="bright" value="40"/><object id="units" value="i"/><object id="offset" value="1.5"/>'
    .. '<object id="version" value="2.1"/><object id="pin" value="1234"/></extra></extras_state>'
  navigator:push()
  T.eq(
    "one that can change its scale or adds settings has an Extras tab",
    strip(),
    "thermostat:" .. M .. "*,extras:" .. M
  )
  act("select", { id = "extras:" .. M })
  T.eq(
    "its scale first, then its settings under their sections",
    labels(),
    "Temperature Scale,Eco,Display,Brightness,Units,Offset,About,Version,PIN,Filter"
  )
  T.eq("the scale it is in", row("scale:" .. M).text, "Fahrenheit")
  T.eq("a switch is a toggle", row("extra:" .. M .. ":eco").kind, "toggle")
  T.eq("on as it is", row("extra:" .. M .. ":eco").on, true)
  T.eq("a slider", row("extra:" .. M .. ":bright").kind, "slider")
  T.eq("at its value", row("extra:" .. M .. ":bright").value, 40)
  T.eq("a list shows its choice", row("extra:" .. M .. ":units").text, "Imperial")
  T.eq("a number is a stepper", row("extra:" .. M .. ":offset").text, "1.5")
  T.eq("a section's label is a heading", row("Display").kind, "header")
  T.eq("a password is hidden", row("extra:" .. M .. ":pin").text, "\226\128\162\226\128\162\226\128\162\226\128\162")
  T.eq("a button shows its words", row("extra:" .. M .. ":reset").text, "Reset")
  commands = {}
  act("select", { id = "extra:" .. M .. ":eco" })
  T.eq("a switch touched sends its command", lastCommand().command, "SET_ECO")
  T.eq("with its id", lastCommand().params.id, "eco")
  T.eq("turned the other way", lastCommand().params.value, "false")
  T.eq("and its extra parameters", lastCommand().params.ZONE, "1")
  T.eq("a linked one as the value of the object it names", lastCommand().params.UNITS, "i")
  act("set", { id = "extra:" .. M .. ":offset", value = "+" })
  T.eq("a number steps by its resolution", lastCommand().params.value, "2")
  act("set", { id = "extra:" .. M .. ":bright", value = "57" })
  T.eq("a slider keeps to its steps", lastCommand().params.value, "60")
  act("select", { id = "extra:" .. M .. ":reset" })
  T.eq("a button sends its command", lastCommand().command, "RESET")
  T.eq("with no value", lastCommand().params.value, nil)
  act("select", { id = "extra:" .. M .. ":units" })
  T.eq("a list opens its choices", labels(), "Metric,Imperial")
  T.eq("titled with its label", page().title, "Units")
  T.eq("the one chosen marked", row("Imperial").on, true)
  act("select", { id = "extrapick:" .. M .. ":1" })
  T.eq("one picked is sent under the list's parameter", lastCommand().params.UNITS, "m")
  T.eq("and the list closes", page().id, "extras:" .. M)
  act("select", { id = "scale:" .. M })
  T.eq("the scale offers both", labels(), "Fahrenheit,Celsius")
  act("select", { id = "scalepick:" .. M .. ":CELSIUS" })
  T.eq("picking one sets it", lastCommand().command, "SET_SCALE")
  T.eq("by name", lastCommand().params.SCALE, "CELSIUS")
  proxyAnswers[MOCK].GET_EXTRAS_SETUP = "<extras_setup><extra>"
    .. '<object id="pin" type="textfield" label="PIN" password="true" command="SET_PIN"/>'
    .. '<object id="apply" type="button" label="Lock" buttontext="Apply" command="LOCK"><extraparameters>'
    .. '<param name="PIN" object_link_id="pin"/></extraparameters></object>'
    .. "</extra></extras_setup>"
  navigator:push()
  local logging = require("lib.logging")
  local level = logging:getLogLevel()
  logging:setLogLevel("5 - Trace")
  logging:setLogMode("Print")
  local _, _, output = T.capture(function()
    act("select", { id = "extra:" .. M .. ":apply" })
  end)
  logging:setLogMode("")
  logging:setLogLevel(level)
  T.eq("a command that carries a password's value is sent", lastCommand().command, "LOCK")
  T.eq("with the value", lastCommand().params.PIN, "1234")
  T.contains("and logged", output, "LOCK")
  T.excludes("without the value", output, "1234")
  setups[MOCK].can_change_scale = nil
  proxyAnswers[MOCK].GET_EXTRAS_SETUP = "<extras_setup/>"
  navigator:push()
  T.eq("with no settings it says so", row("none").label, "No settings")
  setups[MOCK].has_extras = nil
  proxyAnswers[MOCK] = nil
  navigator:push()
  T.eq("with neither, the tab goes", page().id, "home")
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
  T.eq("drawn as a fan", row("fans:" .. MOCK).icon, "fan")
  variables[MOCK][1104] = ""
  navigator:push()
  T.eq("a thermostat that reports no mode shows none", row("modes:" .. MOCK), nil)
  variables[MOCK][1104] = "Heat"
  navigator:push()
  T.eq("and more than one hold a hold row", row("holds:" .. MOCK).label, "Hold")
  T.eq("with nothing written under it while there is no hold", row("holds:" .. MOCK).text, nil)
  T.eq("drawn as a pause", row("holds:" .. MOCK).icon, "pause")
  Pictures.useTheme("x4")
  navigator:push()
  T.eq(
    "in the X4 theme it carries the theme's hold picture, a plain ring for no hold",
    row("holds:" .. MOCK).image,
    "http://192.0.2.10/driver/example/x4/thermostat-off.png"
  )
  T.eq("and the mode button its mode's", row("modes:" .. MOCK).image:match("x4/(.*)$"), "thermostat-heat-idle.png")
  Pictures.useTheme("os3")
  navigator:push()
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
  T.eq("in white", row("single:" .. MOCK).color, nil)
  T.eq("the ring all the colors while it waits", row("dial").ring[3], "#FF8C00")
  commands = {}
  act("set", { id = "single:" .. MOCK, value = "-" })
  ShimFireTimers()
  T.eq("set as a single setpoint", lastCommand().command, "SET_SETPOINT_SINGLE")
  ShimFireTimers()
  change(MOCK, 1104, "Off")
  T.eq("which goes while it is off", row("single:" .. MOCK), nil)
  T.eq("an off thermostat's ring has no colors", row("dial").ring, nil)
  T.eq("and a thermostat turned off says so", row("status").label, "Off")
  setups[MOCK].has_single_setpoint = "False"
  change(MOCK, 1104, "Heat")
  T.eq("a heat mode's ring is heat's colors", row("dial").ring[3], "#F84001")
  T.eq("around heat's setpoint alone", row("cool:" .. MOCK), nil)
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
  variables[HALLWAY][1130] = "68.3"
  navigator:refresh()
  navigator:push()
  T.eq("a reading between steps is shown as it is where the thermostat names none", row("comfort").text, "68.3\194\176")
  setups[HALLWAY].current_temperature_resolution_f = "1"
  navigator:refresh()
  navigator:push()
  T.eq("and in the thermostat's own steps where it does: whole degrees", row("comfort").text, "68\194\176")
  setups[HALLWAY].current_temperature_resolution_f = "0.5"
  navigator:refresh()
  navigator:push()
  T.eq("or halves", row("comfort").text, "68.5\194\176")
  setups[HALLWAY].current_temperature_resolution_f = nil
  variables[HALLWAY][1130] = "68"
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
  T.eq(
    "a room with one shade still lists it, as the list is where every room's shades are reached",
    page().id,
    "shades"
  )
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
    "of tile status, theme, accent, the screen saver and when it shows, the list of rooms' wallpapers, when a moved "
      .. "panel goes back, the screen's rotation and touch calibration",
    labels(),
    "Tile Status,Date and Time,Theme,Accent Color,Screen Saver,Screen Saver After,Room Wallpapers,Return to Room,"
      .. "Rotation,Calibrate Touch"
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
  act("select", { id = "menu" })
  act("select", { id = "settings" })
  T.eq("the date and time start on", row("setting:clock").text, "On")
  T.eq("the home page shows them", page().clock, nil)
  act("select", { id = "setting:clock" })
  T.eq("touching it hides them", row("setting:clock").text, "Off")
  T.eq("and the driver keeps it", kept.clock, false)
  T.eq("told which changed", keptName, "clock")
  act("home")
  T.eq("the home page then shows no date or time", page().clock, false)
  act("select", { id = "menu" })
  act("select", { id = "settings" })
  act("select", { id = "setting:clock" })
  act("home")
  T.eq("touching it again shows them again", page().clock, nil)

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
  T.eq("with the X4 theme's white for what is on while no accent is chosen", page().accent, "#FFFFFF")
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
  local function pills()
    local out = {}
    for _, each in ipairs(page().rows) do
      if each.kind == "pill" then
        out[#out + 1] = each.id
      end
    end
    return table.concat(out, ",")
  end
  --- What the Home Screen agent sends its navigators when a room's chips change.
  local function chipsChanged()
    navigator:systemEvent(
      '<c4soap name="OnDataToUI"><param name="iddevice" type="number">'
        .. HOME_SCREEN
        .. '</param><param name="data" type="string"><CHIP_ORDER_DATA><json_data>{}</json_data></CHIP_ORDER_DATA>'
        .. "</param></c4soap>"
    )
    ShimFireTimers()
  end
  T.eq(
    "without a Home Screen agent the pills keep the navigator's own order",
    pills(),
    "watch,listen,lights,shades,comfort,security"
  )
  T.eq("and have no action", row("lights").action, nil)
  local bulbWas = variables[BULB][1000]
  change(BULB, 1000, "1")
  homeScreen = true
  chipOrder = { "lighting", "comfort", "listen", "watch", "security", "shades", "intercom", "history" }
  chipHidden = { shades = true }
  act("home")
  T.eq("the agent is listened to on the home page", registered[HOME_SCREEN], C4SystemEvents.OnDataToUI)
  T.eq("the pills follow the chips' order, less those hidden", pills(), "lights,comfort,listen,watch,security")
  T.eq("Lighting with a light on turns the lights off from its icon", row("lights").action, "chip:lights")
  T.eq("asking first", row("lights").confirm, "Turn off the lights?")
  T.eq("with a button that says so", row("lights").yes, "Turn Off")
  T.eq("Listen has none while nothing plays", row("listen").action, nil)
  T.eq("Security has none without a security panel bound to the room", row("security").action, nil)
  T.eq("nor says what one is doing", row("security").text, nil)
  act("select", { id = "chip:lights" })
  T.eq("which the agent runs", chipRuns[#chipRuns], "__LIGHTS_OFF_" .. ROOM)
  T.eq("the page stays", page().id, "home")
  chipOrder = { "listen", "lighting", "comfort", "shades" }
  chipHidden = {}
  chipsChanged()
  T.eq("a change of the chips is shown", pills(), "listen,lights,comfort,shades")
  chipExcluded = { [BULB] = true }
  chipsChanged()
  T.eq("a light the lighting chip leaves out is not counted", row("lights").text, nil)
  T.eq("nor turned off", row("lights").action, nil)
  chipExcluded = {}
  lightingMode = "no_action"
  chipsChanged()
  T.eq("a room whose lighting chip does nothing has no action", row("lights").action, nil)
  T.eq("but still counts its lights", row("lights").text, "1 on")
  lightingMode = "lights"
  securityPanel = PERIMETER
  chipOrder = { "security", "listen", "lighting" }
  chipsChanged()
  T.eq("Security says what the room's security panel is doing", row("security").text, "Disarmed")
  T.eq("and arms it from its icon while it is disarmed", row("security").action, "chip:security")
  T.eq("asking first, by its name", row("security").confirm, "Arm Perimeter?")
  T.eq("with one button for a panel that lists no ways to arm", row("security").yes, "Arm")
  T.eq("and no choices", row("security").choices, nil)
  act("select", { id = "chip:security" })
  T.eq("which the agent runs, as the chip does", chipRuns[#chipRuns], "__ARM_PARTITION_" .. PERIMETER)
  change(PERIMETER, 1002, "0")
  change(PERIMETER, 1007, "EXIT_DELAY")
  T.eq("the pill follows the panel's state", row("security").text, "Exit Delay")
  T.eq("and has no action once it is no longer disarmed", row("security").action, nil)
  change(PERIMETER, 1007, "ARMED")
  change(PERIMETER, 1012, "Arm This Area")
  T.eq("then says it is armed, not which way", row("security").text, "Armed")
  change(PERIMETER, 1007, "ALARM")
  T.eq("and says nothing of a state the chip leaves unsaid", row("security").text, nil)
  change(PERIMETER, 1002, "1")
  change(PERIMETER, 1007, "DISARMED_NOT_READY")
  change(PERIMETER, 1012, "")
  T.eq("as a disarmed panel with a door open", row("security").text, nil)
  T.eq("which is armed from its icon", row("security").action, "chip:security")
  change(PERIMETER, 1007, "DISARMED_READY")
  act("select", { id = "menu" })
  act("select", { id = "settings" })
  act("select", { id = "setting:tiles" })
  act("home")
  T.eq("pills keep their status with tile status off", row("security").text, "Disarmed")
  act("select", { id = "menu" })
  act("select", { id = "settings" })
  act("select", { id = "setting:tiles" })
  act("home")
  --- What the partition sends its navigators when it cannot arm: what it asks for, and for which touch screen, where it
  --- says.
  local function armFailed(action, interface)
    navigator:systemEvent(
      '<c4soap name="OnDataToUI"><param name="iddevice" type="ulong">'
        .. PERIMETER
        .. '</param><param name="data" type="xml"><arm_failed><action>'
        .. action
        .. "</action>"
        .. (interface ~= nil and "<interface_id>" .. interface .. "</interface_id>" or "<interface_id/>")
        .. "</arm_failed></param></c4soap>"
    )
    ShimFireTimers()
  end
  local function choices(each)
    local out = {}
    for _, choice in ipairs(each.choices or {}) do
      out[#out + 1] = choice.label
    end
    return table.concat(out, ",")
  end
  local runsBefore = #chipRuns
  partitionSetup = "<setup><enabled>True</enabled><code_required_to_arm>False</code_required_to_arm>"
    .. "<arm_types>Arm This Area,Arm All Areas, Night &amp; Day</arm_types></setup>"
  change(PERIMETER, 1007, "DISARMED_READY")
  act("home")
  T.eq(
    "a panel that lists its ways to arm offers them",
    choices(row("security")),
    "Arm This Area,Arm All Areas,Night & Day"
  )
  T.eq("each arming it that way", row("security").choices[2].id, "arm:" .. PERIMETER .. ":Arm All Areas")
  T.eq("under the same question", row("security").confirm, "Arm Perimeter?")
  act("select", { id = "arm:" .. PERIMETER .. ":Arm All Areas" })
  T.eq("a choice arms the partition itself", lastCommand().command, "PARTITION_ARM")
  T.eq(
    "whose answers were listened to before the arm went, since it answers at once",
    lastCommand().heard,
    C4SystemEvents.OnDataToUI
  )
  T.eq("not through the agent", #chipRuns, runsBefore)
  T.eq("on the panel", lastCommand().device, PERIMETER)
  T.eq("that way", lastCommand().params.ArmType, "Arm All Areas")
  T.eq("with no code where it asks for none first", lastCommand().params.UserCode, "")
  T.eq("nor bypassing a zone", lastCommand().params.Bypass, "False")
  T.eq("answering to this driver", lastCommand().params.InterfaceID, tostring(C4:GetDeviceID()))
  T.eq("whose answer is listened to", registered[PERIMETER], C4SystemEvents.OnDataToUI)
  T.eq("no code is asked for yet", page().code, nil)
  armFailed("KEYPAD")
  T.eq(
    "a panel that answers that it needs a code has one asked for",
    page().code.title,
    "Enter the code to arm Perimeter"
  )
  T.eq("with a button that arms", page().code.yes, "Arm")
  local ask, sent = page().code.id, #commands
  act("code", { id = ask, user_code = "1234" })
  T.eq("the code typed arms it", lastCommand().params.UserCode, "1234")
  T.eq("the same way", lastCommand().params.ArmType, "Arm All Areas")
  T.eq("and the key pad goes", page().code, nil)
  armFailed("KEYPAD")
  T.eq(
    "a code that did not arm it is asked for again",
    page().code.title,
    "That code did not arm Perimeter. Try again."
  )
  T.truthy("as a new ask", page().code.id ~= ask)
  act("code", { id = ask, user_code = "9999" })
  T.eq("an answer to an earlier ask is not taken", #commands, sent + 1)
  act("code", { id = page().code.id })
  T.eq("putting the key pad away gives up the arm", page().code, nil)
  T.eq("sending nothing", #commands, sent + 1)
  armFailed("KEYPAD")
  T.eq("after which the panel's answers ask nothing", page().code, nil)
  act("home")
  act("select", { id = "arm:" .. PERIMETER .. ":Arm This Area" })
  armFailed("KEYPAD", C4:GetDeviceID() + 1)
  T.eq("nor do its answers to another touch screen", page().code, nil)
  armFailed("BUSY", C4:GetDeviceID())
  armFailed("KEYPAD", C4:GetDeviceID())
  T.eq("an answer that asks for anything else gives up the arm", page().code, nil)
  --- The panel's zones as it lists them, each as its name, its type, its room and whether it is open.
  local function zones(list)
    local out = { "<zones>" }
    for index, zone in ipairs(list) do
      out[#out + 1] = "<zone><id>"
        .. (500 + index)
        .. "</id><name>"
        .. zone[1]
        .. "</name><type_id>"
        .. zone[2]
        .. "</type_id><can_control>False</can_control><can_bypass>True</can_bypass><is_open>"
        .. (zone[4] and "True" or "False")
        .. "</is_open><is_bypassed>False</is_bypassed><room_id>"
        .. zone[3]
        .. "</room_id></zone>"
    end
    return table.concat(out) .. "</zones>"
  end
  --- The open zones the page shows, each with what it reports.
  local function shownZones()
    local out = {}
    for _, zone in ipairs(page().bypass.zones) do
      out[#out + 1] = zone.label .. ": " .. zone.text
    end
    return table.concat(out, ",")
  end
  --- What the partition sends its navigators when one of its zones opens or closes.
  local function zoneChanged(device)
    navigator:systemEvent(
      '<c4soap name="OnDataToUI"><param name="iddevice" type="ulong">'
        .. device
        .. '</param><param name="data" type="xml"><zone_state><id>503</id><is_open>False</is_open>'
        .. "<is_bypassed>False</is_bypassed></zone_state></param></c4soap>"
    )
    ShimFireTimers()
  end
  zoneList = zones({
    { "Wine Rack Door", 2, CELLAR, true },
    { "Hall Motion", 5, ROOM, true },
    { "Kitchen Window", 3, KITCHEN, false },
    { "Patio &amp; Pool Door", 2, KITCHEN, true },
    { "Laundry Leak", 10, 999, true },
  })
  act("home")
  act("select", { id = "arm:" .. PERIMETER .. ":Arm This Area" })
  T.eq("no zones are shown before the panel answers", page().bypass, nil)
  sent = #commands
  armFailed("bypass", C4:GetDeviceID())
  T.eq("a panel that answers that zones are open has them shown", page().bypass.title, "Unable to Arm")
  T.eq(
    "each open one with what it reports, in the order of the rooms they are in, those of rooms not listed last",
    shownZones(),
    "Hall Motion: Motion detected,Patio & Pool Door: Open,Wine Rack Door: Open,Laundry Leak: Water detected"
  )
  T.eq("with a button that arms past them", page().bypass.yes, "Continue")
  T.eq("and no code asked for", page().code, nil)
  T.eq("sending nothing yet", #commands, sent)
  navigator.securing.at = os.time() - 60
  navigator:push()
  T.truthy("they stay until they are answered", page().bypass ~= nil)
  zoneList = zones({ { "Hall Motion", 5, ROOM, true } })
  zoneChanged(INTERIOR)
  T.eq(
    "another panel's zones change nothing",
    shownZones(),
    "Hall Motion: Motion detected,Patio & Pool Door: Open,Wine Rack Door: Open,Laundry Leak: Water detected"
  )
  zoneChanged(PERIMETER)
  T.eq("a zone that closes leaves them", shownZones(), "Hall Motion: Motion detected")
  zoneList = zones({ { "Hall Motion", 5, ROOM, false } })
  zoneChanged(PERIMETER)
  T.eq("once none is open there are none", #page().bypass.zones, 0)
  T.eq("and it says so", page().bypass.none, "All sensors are secure")
  armFailed("KEYPAD", C4:GetDeviceID())
  T.eq("while they are shown the panel's answers ask nothing", page().code, nil)
  act("bypass", { id = "bypass0", yes = "1" })
  T.eq("an answer to an earlier ask is not taken", #commands, sent)
  act("bypass", { id = page().bypass.id, yes = "1" })
  T.eq("continuing arms past them", lastCommand().params.Bypass, "True")
  T.eq("on the panel", lastCommand().device, PERIMETER)
  T.eq("the same way", lastCommand().params.ArmType, "Arm This Area")
  T.eq("with no code where none was typed", lastCommand().params.UserCode, "")
  T.eq("answering to this driver", lastCommand().params.InterfaceID, tostring(C4:GetDeviceID()))
  T.eq("and they go", page().bypass, nil)
  armFailed("KEYPAD", C4:GetDeviceID())
  T.eq("a panel that then asks for a code has one asked for", page().code.title, "Enter the code to arm Perimeter")
  act("code", { id = page().code.id })
  act("home")
  act("select", { id = "arm:" .. PERIMETER .. ":Arm This Area" })
  armFailed("BYPASS", C4:GetDeviceID())
  sent = #commands
  act("bypass", { id = page().bypass.id })
  T.eq("giving up the arm tells the panel", lastCommand().command, "ARM_CANCEL")
  T.eq("that this driver gave it up", lastCommand().params.InterfaceID, tostring(C4:GetDeviceID()))
  T.eq("sending no arm", #commands, sent + 1)
  T.eq("and they go", page().bypass, nil)
  armFailed("BYPASS", C4:GetDeviceID())
  T.eq("after which its answers show nothing", page().bypass, nil)
  zoneList = nil
  partitionSetup = "<setup><code_required_to_arm>True</code_required_to_arm><arm_types>Away</arm_types></setup>"
  act("home")
  sent = #commands
  act("select", { id = "arm:" .. PERIMETER .. ":Away" })
  T.eq(
    "a panel that asks for a code first has it asked for before it arms",
    page().code.title,
    "Enter the code to arm Perimeter"
  )
  T.eq("sending nothing until then", #commands, sent)
  act("code", { id = page().code.id, user_code = "2468" })
  T.eq("then arms with it", lastCommand().params.UserCode, "2468")
  T.eq("the way chosen", lastCommand().params.ArmType, "Away")
  armFailed("BYPASS")
  act("bypass", { id = page().bypass.id, yes = "1" })
  T.eq("arming past open zones sends the code again", lastCommand().params.UserCode, "2468")
  T.eq("with them bypassed", lastCommand().params.Bypass, "True")
  act("select", { id = "arm:" .. PERIMETER .. ":Away" })
  T.truthy("another arm asks again", page().code ~= nil)
  change(PERIMETER, 1002, "0")
  change(PERIMETER, 1007, "EXIT_DELAY")
  T.eq("and goes once the panel arms from elsewhere", page().code, nil)
  armFailed("KEYPAD")
  T.eq("after which its answers ask nothing", page().code, nil)
  change(PERIMETER, 1002, "1")
  change(PERIMETER, 1007, "DISARMED_NOT_READY")
  partitionSetup = nil
  act("home")
  homeScreen = false
  chipsChanged()
  act("home")
  T.eq("without the agent the pill still says what the panel is doing", row("security").text, nil)
  change(PERIMETER, 1007, "DISARMED_READY")
  T.eq("as it says once the door is shut", row("security").text, "Disarmed")
  T.eq("but has no action", row("security").action, nil)
  change(PERIMETER, 1007, "DISARMED_READY")
  securityPanel = nil
  homeScreen, chipOrder, chipRuns = false, {}, {}
  change(BULB, 1000, bulbWas or "0")
  act("select", { id = "menu" })
  T.eq("the settings have the driver's picture too", row("settings").image, X4_PICTURES .. "settings.png")
  act("home")
  T.eq(
    "the home page is drawn on the wallpaper the room's users chose",
    page().wallpaper,
    "http://192.0.2.10/media/wallpaper/onscreen/default/4.0-d-deepsea.jpg"
  )
  act("select", { id = "lights" })
  T.eq("the pages under it on the theme's own", page().wallpaper, nil)
  act("home")
  wallpaperPrefs.use_user_wallpaper = "True"
  navigator:systemEvent(
    '<c4soap name="OnDataToUI"><param name="iddevice" type="number">'
      .. IDENTITY
      .. '</param><param name="data" type="string"><location_preference><location_id>'
      .. ROOM
      .. "</location_id><name>use_user_wallpaper</name><value>True</value></location_preference></param></c4soap>"
  )
  ShimFireTimers()
  T.eq(
    "a photo they put up instead is drawn once the agent says so",
    page().wallpaper,
    "http://192.0.2.10/media/wallpaper/user/primaryuser_1_photo.jpg"
  )
  wallpaperPrefs.use_user_wallpaper = "False"
  act("select", { id = "menu" })
  act("select", { id = "settings" })
  act("select", { id = "settings" })
  act("select", { id = "theme" })
  act("select", { id = "theme:os3" })
  act("home")
  T.eq("picking OS 3 again draws in it", page().theme, "os3")
  T.eq("which has no wallpaper", page().wallpaper, nil)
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
    "in the room's order, without one filed under another menu",
    ids(),
    "sensor:" .. WINDOW .. ",sensor:" .. RELAY .. ",sensor:" .. MOTION .. ",sensor:" .. DOOR_LOCK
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
  partitions = { INTERIOR, PERIMETER }
  act("home")
  act("select", { id = "security" })
  T.eq(
    "it lists what the room lists under Security, in the room's order, but its cameras",
    ids(),
    "sensors,partition:" .. INTERIOR .. ",partition:" .. PERIMETER .. ",button:" .. CLOCK .. ":security"
  )
  T.eq("a partition by its name", row("partition:" .. PERIMETER).label, "Perimeter")
  T.eq("saying what it is doing", row("partition:" .. INTERIOR).text, "Armed Arm All Areas")
  T.eq("as a disarmed one", row("partition:" .. PERIMETER).text, "Disarmed Ready")
  change(PERIMETER, 1007, "disarmed_ready")
  T.eq("whatever case its driver writes the state in", row("partition:" .. PERIMETER).text, "Disarmed Ready")
  change(PERIMETER, 1007, "DISARMED_READY")
  partitionSetup = "<setup><arm_types>Arm This Area,Arm All Areas</arm_types></setup>"
  act("select", { id = "partition:" .. PERIMETER })
  T.eq("a partition opens on its page", page().title, "Perimeter")
  T.eq("which says what it is doing and offers each way it arms", labels(), "Status,Arm This Area,Arm All Areas")
  T.eq("in its words", page().rows[1].text, "Disarmed Ready")
  act("select", { id = "arm:" .. PERIMETER .. ":Arm This Area" })
  T.eq("one arms it", lastCommand().command, "PARTITION_ARM")
  T.eq("that way", lastCommand().params.ArmType, "Arm This Area")
  T.eq("listening first for its answer", lastCommand().heard, C4SystemEvents.OnDataToUI)
  change(PERIMETER, 1002, "0")
  change(PERIMETER, 1007, "ARMED")
  change(PERIMETER, 1012, "Arm This Area")
  T.eq("armed, it offers to disarm it", labels(), "Status,Disarm")
  T.eq("and says how it is armed", page().rows[1].text, "Armed Arm This Area")
  local before = #commands
  act("select", { id = "disarm:" .. PERIMETER })
  T.eq("which asks for the code first", page().code.title, "Enter the code to disarm Perimeter")
  T.eq("with a button that disarms", page().code.yes, "Disarm")
  T.eq("sending nothing until then", #commands, before)
  act("code", { id = page().code.id, user_code = "1357" })
  T.eq("then disarms it", lastCommand().command, "PARTITION_DISARM")
  T.eq("the partition", lastCommand().device, PERIMETER)
  T.eq("with the code typed", lastCommand().params.UserCode, "1357")
  T.eq("answering to this driver", lastCommand().params.InterfaceID, tostring(C4:GetDeviceID()))
  T.eq("and the key pad goes", page().code, nil)
  change(PERIMETER, 1002, "1")
  change(PERIMETER, 1007, "DISARMED_READY")
  T.eq("disarmed, it offers its ways to arm again", labels(), "Status,Arm This Area,Arm All Areas")
  change(PERIMETER, 1007, "ALARM")
  T.eq("in alarm it says so", page().rows[1].text, "Alarm")
  change(PERIMETER, 1002, "0")
  act("select", { id = "disarm:" .. PERIMETER })
  before = #commands
  act("code", { id = page().code.id })
  T.eq("putting the key pad away disarms nothing", #commands, before)
  T.eq("and puts it away", page().code, nil)
  change(PERIMETER, 1002, "1")
  change(PERIMETER, 1007, "DISARMED_READY")
  act("select", { id = "disarm:" .. PERIMETER })
  T.eq("a disarmed partition is not disarmed again", page().code, nil)
  act("select", { id = "arm:" .. HALLWAY .. ":Away" })
  T.eq("nor is anything but a partition the room shows armed", #commands, before)
  contacts, buttons.SECURITY, partitions = {}, {}, { PERIMETER }
  act("home")
  T.truthy("a room with only a partition under Security still has the group", row("security") ~= nil)
  act("select", { id = "security" })
  T.eq("which goes straight to it", page().id, "partition:" .. PERIMETER)
  partitionSetup, partitions = nil, {}
  contacts = { WINDOW, RELAY, MOTION, DOOR_LOCK, PUMP }
  buttons.SECURITY = { CLOCK }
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
  floors = {
    { building = "House", name = "Main", rooms = { ROOM } },
    { building = "House", name = "Up", rooms = { KITCHEN } },
  }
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

  T.section("The pictures in the list of rooms")
  act("select", { id = "rooms" })
  T.eq("with no agent to ask, a room has no picture", row("room:" .. KITCHEN).image, nil)
  T.eq("nor an icon, only its name", row("room:" .. KITCHEN).icon, nil)
  identity = true
  roomWallpapers[KITCHEN] = "/media/wallpaper/onscreen/default/4.0-b-californiasunset.jpg"
  navigator:refresh()
  act("select", { id = "rooms" })
  T.eq(
    "each room has the wallpaper its users chose for a picture",
    row("room:" .. KITCHEN).image,
    "http://192.0.2.10/media/wallpaper/onscreen/default/4.0-b-californiasunset.jpg"
  )
  T.eq(
    "this one too",
    row("room:" .. ROOM).image,
    "http://192.0.2.10/media/wallpaper/onscreen/default/4.0-d-deepsea.jpg"
  )
  T.eq("cut to fill its square", row("room:" .. KITCHEN).photo, true)
  T.eq("with the room's icon until it comes", row("room:" .. KITCHEN).icon, "home")
  T.eq("the agent is listened to while the list shows", registered[IDENTITY], C4SystemEvents.OnDataToUI)
  roomWallpapers[KITCHEN] = "/media/wallpaper/onscreen/default/4.0-c-dreamweaver.jpg"
  navigator:systemEvent(
    '<c4soap name="OnDataToUI"><param name="iddevice" type="number">'
      .. IDENTITY
      .. '</param><param name="data" type="string"><location_preference><location_id>'
      .. KITCHEN
      .. "</location_id><name>wallpaper</name><value>x</value></location_preference></param></c4soap>"
  )
  ShimFireTimers()
  T.eq(
    "another room's new wallpaper shows once the agent says so",
    row("room:" .. KITCHEN).image,
    "http://192.0.2.10/media/wallpaper/onscreen/default/4.0-c-dreamweaver.jpg"
  )
  act("home")
  act("select", { id = "menu" })
  act("select", { id = "settings" })
  T.eq("the settings show room wallpapers on", row("setting:roomwallpapers").text, "On")
  act("select", { id = "setting:roomwallpapers" })
  T.eq("touching it turns them off", row("setting:roomwallpapers").text, "Off")
  T.eq("which the driver keeps", kept.roomWallpapers, false)
  T.eq("told what changed", keptName, "roomWallpapers")
  act("home")
  act("select", { id = "rooms" })
  T.eq("the rooms then have no picture", row("room:" .. KITCHEN).image, nil)
  T.eq("nor an icon, only their names", row("room:" .. KITCHEN).icon, nil)
  T.eq("nor is the agent listened to for them", registered[IDENTITY], nil)
  act("home")
  act("select", { id = "menu" })
  act("select", { id = "settings" })
  act("select", { id = "setting:roomwallpapers" })
  T.eq("touching it again turns them back on", kept.roomWallpapers, true)
  navigator:lock(true)
  act("home")
  act("select", { id = "menu" })
  act("select", { id = "settings" })
  T.eq("a panel locked to its room has no list of rooms to set", row("setting:roomwallpapers"), nil)
  navigator:lock(false)
  identity, roomWallpapers = false, {}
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
  local names = TableKeys(Navigator.PAGES)
  table.sort(names)
  for _, name in ipairs(names) do
    navigator:goTo(Navigator.PAGES[name])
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

    --- The page the device is given, after it imports the page again as it does once the driver asks.
    --- @return table|nil
    local function pageNow()
      published = nil
      RFP.IMPORT(ESPHOME_BINDING, "IMPORT", { entity_id = "navigator.room", attribute = "page" })
      return published
    end

    --- The wait the device is given with its page.
    --- @return integer|nil seconds
    local function wait()
      local page = pageNow()
      return page and page.return_after
    end

    --- A row of the page the device is given.
    --- @param id string
    --- @return table|nil
    local function shownRow(id)
      for _, row in ipairs((pageNow() or {}).rows or {}) do
        if row.id == id then
          return row
        end
      end
      return nil
    end

    --- Open the panel's settings, as someone at the panel does.
    local function openSettings()
      action("select", { id = "menu" })
      action("select", { id = "settings" })
    end

    --- Pick how long a moved panel is left untouched before it goes back, in the panel's settings.
    --- @param seconds integer 0 for Never.
    local function pickReturn(seconds)
      openSettings()
      action("select", { id = "returnafter" })
      action("select", { id = "returnafter:" .. seconds })
      action("home")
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
    T.eq("is not a Composer property", xml:find("<name>Return to Room</name>", 1, true), nil)
    openSettings()
    T.eq("it is in the panel's settings", shownRow("returnafter").label, "Return to Room")
    T.eq("set to Never until it is changed", shownRow("returnafter").text, "Never")
    action("home")
    moveToKitchen()
    T.eq("a moved panel is given no wait", wait(), nil)
    moveHome()

    T.section("Return to Room: Every wait it offers")
    openSettings()
    action("select", { id = "returnafter" })
    local offered, labels = {}, {}
    for _, row in ipairs(pageNow().rows) do
      table.insert(offered, row)
      table.insert(labels, row.label)
    end
    T.eq(
      "are listed in order",
      table.concat(labels, ","),
      "Never,After 1 minute,After 5 minutes,After 15 minutes,After 1 hour"
    )
    T.eq("the one chosen marked", offered[1].on, true)
    action("home")
    for _, row in ipairs(offered) do
      local seconds = tonumber(row.id:match("^returnafter:(%d+)$"))
      local minutes = tonumber(row.label:match("(%d+) minute")) or (row.label:match("1 hour") and 60)
      if minutes ~= nil then
        T.eq(row.label .. ": as long as it says", seconds, minutes * 60)
        pickReturn(seconds)
        moveToKitchen()
        T.eq(row.label .. ": a moved panel is given it", wait(), seconds)
        moveHome()
      end
    end
    openSettings()
    T.eq("the settings name the wait chosen", shownRow("returnafter").text, "After 1 hour")
    action("home")

    T.section("Return to Room: The panel asking to go back")
    pickReturn(60)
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
    openSettings()
    T.eq("a panel that cannot be moved has no wait to pick", shownRow("returnafter"), nil)
    action("home")
    set("Lock to Room", "No")

    T.section("Return to Room: Changed while the panel is moved")
    moveToKitchen()
    T.eq("the panel shows the kitchen with the wait", wait(), 60)
    pickReturn(0)
    T.eq("to Never, the page it shows loses the wait", wait(), nil)
    pickReturn(300)
    T.eq("turned on, the page it shows gains it", wait(), 300)

    local log = require("lib.logging")
    local level = log:getLogLevel()
    log:setLogLevel("5 - Trace")
    log:setLogMode("Print")

    T.section("The driver: what it traces")
    local _, _, output = T.capture(function()
      T.truthy("the device is given its page", pageNow())
    end)
    T.contains("the page's send is traced", output, "STATE")
    T.excludes("without the page, which can hold artwork addresses with logins in them", output, '"rows"')
    _, _, output = T.capture(function()
      RFP.ACTION(ESPHOME_BINDING, "ACTION", {
        action = "alarm_control_panel.alarm_disarm",
        data = SerializeSafe({ entity_id = "alarm_control_panel.house", code = "4817" }),
      })
    end)
    T.excludes("an action that is not the panel's is not traced, with any code it carries", output, "4817")
    _, _, output = T.capture(function()
      action("noop")
    end)
    T.contains("the panel's own action is", output, "navigator.noop")

    log:setLogMode("")
    log:setLogLevel(level)

    T.section("The driver: no active license")
    local drivercentral = require("lib.drivercentral")
    local updated = {}
    local update = C4.UpdateProperty
    function C4:UpdateProperty(name, value, ...)
      updated[name] = value
      return update(self, name, value, ...)
    end
    drivercentral:_set(false)
    T.eq("Driver Status says so", updated["Driver Status"], drivercentral.UNLICENSED_STATUS)
    T.eq("and the weather stops", updated["Weather Status"], drivercentral.UNLICENSED_STATUS)
    RFP.DEVICE_DISCONNECTED(ESPHOME_BINDING, "DEVICE_DISCONNECTED", {})
    T.eq("a disconnect meanwhile keeps saying so", updated["Driver Status"], drivercentral.UNLICENSED_STATUS)
    set("Weather Location", "")
    T.eq(
      "a weather setting changed meanwhile does not start it",
      updated["Weather Status"],
      drivercentral.UNLICENSED_STATUS
    )
    drivercentral:_set(true)
    T.eq("a license back shows the connection", updated["Driver Status"], "Disconnected")
    T.neq("and asks for the weather again", updated["Weather Status"], drivercentral.UNLICENSED_STATUS)
    RFP.DEVICE_CONNECTED(ESPHOME_BINDING, "DEVICE_CONNECTED", {})
    T.eq("a connect then shows", updated["Driver Status"], "Connected")
    C4.UpdateProperty = update
  end
end

-- Tests browsing a media service from a panel: what the navigator passes between Control4's media library and the
-- service, and the pages it builds from what the library reports. The library here is a stand-in with the calls
-- measured on a controller.
do
  -- The navigator above leaves its named timers running; each part starts with none.
  KillAllTimers()
  require("drivers-common-public.global.lib")
  require("drivers-common-public.global.handlers")
  require("drivers-common-public.global.timer")

  local JSON = require("JSON")
  local RoomMedia = require("esphome.navigator.room_media")
  local Navigator = require("esphome.navigator")

  local ROOM, APPLE_MUSIC, TUNES, AIRPLAY, TURNTABLE = 256, 1980, 1500, 2903, 2120
  local NAV = "abc-123-ListNav"

  local variables = {
    [ROOM] = { [1000] = "0", [1002] = "0", [1010] = "0", [1011] = "13", [1016] = "1", [1018] = "0", [1031] = "" },
    [100002] = { [1006] = "<queues></queues>" },
  }
  local names = {
    [ROOM] = "Office",
    [APPLE_MUSIC] = "Apple Music",
    [TUNES] = "Tunes",
    [AIRPLAY] = "AirPlay 2",
    [TURNTABLE] = "Turntable",
  }
  local commands, registered, capabilities = {}, {}, {}
  --- The Identity agent, and the favorites it keeps for the room once the test gives it some.
  local IDENTITY = 5
  local favorites = nil

  C4SystemEvents = C4SystemEvents or { OnDataToUI = 32 }
  function C4:GetDeviceVariable(device, id)
    return variables[device] and variables[device][id]
  end
  function C4:GetDeviceVariables()
    return {}
  end
  function C4:GetControllerNetworkAddress()
    return "192.0.2.10"
  end
  function C4:GetDeviceDisplayName(device)
    return names[device]
  end
  function C4:GetDeviceData(device, key)
    local held = capabilities[device] or "<UI>screens of " .. device .. "</UI>"
    if key == nil then
      return "<capabilities>" .. held .. "</capabilities>"
    end
    return key == "capabilities" and held or nil
  end
  function C4:RegisterVariableListener() end
  function C4:UnregisterVariableListener() end
  function C4:RegisterSystemEvent(event, device)
    registered[device] = event
  end
  function C4:UnregisterSystemEvent(_, device)
    registered[device] = nil
  end
  function C4:DecodeHtmlEntities(text)
    return XMLDecode(text)
  end
  function C4:GetBoundProviderDevice(device)
    return device - 1
  end

  function C4:GetBoundProviderBinding()
    return nil
  end
  function C4:GetDevicesByC4iName(file)
    if file == "media_service.c4i" then
      return { [APPLE_MUSIC] = "Apple Music", [TUNES] = "Tunes", [AIRPLAY] = "AirPlay 2" }
    elseif file == "control4_agent_identity.c4i" then
      return favorites ~= nil and { [IDENTITY] = "Identity" } or nil
    end
    return nil
  end
  function C4:SendToDevice(device, command, params)
    commands[#commands + 1] = { device = device, command = command, params = params or {} }
  end
  ShimSetUIRequest(function(_, request)
    if request == "GET_LOCATION" then
      return "<location><favorites>" .. (favorites or "") .. "</favorites></location>"
    elseif request == "GET_LISTEN_DEVICES" then
      return "<sources><source><id>1980</id><type>DIGITAL_AUDIO_SERVER</type></source>"
        .. "<source><id>1500</id><type>DIGITAL_AUDIO_SERVER</type></source>"
        .. "<source><id>2903</id><type>DIGITAL_AUDIO_SERVER</type></source>"
        .. "<source><id>2120</id><type>STEREO</type></source></sources>"
    end
    return "<sources/>"
  end)

  ---------------------------------------------------------------------------
  -- A stand-in for the library's object
  ---------------------------------------------------------------------------

  local library
  local Library = {}
  Library.__index = Library

  local function part(methods)
    return setmetatable({}, { __index = methods })
  end

  --- An item of a list, from { title, subtitle, image, header, opens = screen, replaces = screen, plays,
  --- menu = { title, ... } }.
  local function itemOf(lib, spec)
    return part({
      getValues = function()
        return {
          title = spec.title,
          subtitle = spec.subtitle or "",
          image_name = spec.image or "",
          is_header = spec.header and "true" or "false",
          is_link = spec.opens ~= nil,
          has_menu = spec.menu ~= nil,
        }
      end,
      select = function()
        lib.selected[#lib.selected + 1] = spec.title
        if spec.replaces ~= nil then
          -- A service may put a new screen where the one shown was, rather than above it.
          lib:show("Replace", spec.replaces)
        elseif spec.opens ~= nil then
          lib:show("Push", spec.opens)
        elseif spec.plays then
          lib.handlers.screen(nil, { event_type = "Goto", location = "nowplaying" })
        end
      end,
      selectMenu = function()
        local choices = {}
        for _, title in ipairs(spec.menu) do
          choices[#choices + 1] = itemOf(lib, { title = title })
        end
        lib.handlers.notification(
          nil,
          part({
            getList = function()
              return choices
            end,
          })
        )
      end,
    })
  end

  function Library.new(room, locale, caps, format, menu)
    local lib = setmetatable({}, Library)
    lib.made = { room = room, locale = locale, capabilities = caps, format = format, menu = menu }
    lib.handlers, lib.stack, lib.selected, lib.answers, lib.seq, lib.backs = {}, {}, {}, {}, 1, 0
    return lib
  end
  for _, name in ipairs({ "Command", "RoomCommand", "ScreenEvent", "Notification" }) do
    local key = name == "Command" and "command" or name == "ScreenEvent" and "screen" or name:lower()
    Library["On" .. name] = function(lib, handler)
      lib.handlers[key] = handler
      return lib
    end
  end
  --- The library wants a command sent: what the driver's handler gets.
  function Library:command(name)
    self.seq = self.seq + 1
    local seq = tostring(self.seq)
    self.handlers.command(
      nil,
      part({
        getName = function()
          return name
        end,
        getSeqId = function()
          return seq
        end,
        getNavId = function()
          return NAV
        end,
        getRoomId = function()
          return tostring(self.made.room)
        end,
        getLocale = function()
          return self.made.locale
        end,
        getArgs = function()
          return "<args></args>"
        end,
      })
    )
    return seq
  end
  function Library:getTabs(callback)
    self.tabsSeq = self:command("GetTabList")
    self.tabsCallback = callback
  end
  function Library:onCommandResponse(navId, seq, data)
    self.answers[#self.answers + 1] = { navId = navId, seq = seq, data = data }
    if seq == self.tabsSeq then
      local tabs = {}
      for name in data:gmatch("<Name>(.-)</Name>") do
        tabs[#tabs + 1] = part({
          getName = function()
            return name
          end,
          select = function()
            self.stack = {}
            self.handlers.screen(nil, { event_type = "Clear" })
            self:show("Changed", self.screens[name])
          end,
        })
      end
      self.tabsCallback(nil, tabs)
    elseif self.loading ~= nil and seq == self.loading.seq then
      -- The items asked for arrived: the list says its length changed.
      local list = self.loading.list
      self.loading = nil
      list.count = math.min(#list.spec.items, list.count + 50)
      list.changed()
    end
  end
  function Library:onEventReceived(navId, name, rooms, args)
    self.events = self.events or {}
    self.events[#self.events + 1] = { navId = navId, name = name, rooms = rooms, args = args }
  end
  --- Put a screen on top and tell the driver, as the library does when the service answers a selection.
  function Library:show(kind, spec)
    if kind ~= "Push" then
      table.remove(self.stack)
    end
    table.insert(self.stack, spec)
    self.handlers.screen(nil, { event_type = kind })
  end
  function Library:getScreenDepth()
    return #self.stack
  end
  function Library:getScreen(index)
    local spec = self.stack[index + 1]
    local lib = self
    local list = { spec = spec, count = 0 }
    local listPart = part({
      load = function(_, _, _, lengthChanged)
        list.changed = lengthChanged
        lib.loading = { seq = lib:command(spec.command or "GetItems"), list = list }
      end,
      getLength = function()
        return list.count
      end,
      getItem = function(_, index0)
        if index0 >= list.count then
          -- Asking past the end fetches the next ones.
          lib.loading = { seq = lib:command(spec.command or "GetItems"), list = list }
          return nil
        end
        return itemOf(lib, spec.items[index0 + 1])
      end,
    })
    return part({
      getType = function()
        return spec.type or "ListScreenType"
      end,
      getListScreen = function()
        return listPart
      end,
      getGridScreen = function()
        return listPart
      end,
      getCollectionScreen = function()
        return listPart
      end,
      getComboScreen = function()
        return part({
          getListScreen = function()
            return listPart
          end,
        })
      end,
      getDetailsScreen = function()
        local callback
        return part({
          setDataCallback = function(_, fn)
            callback = fn
          end,
          load = function()
            callback(
              nil,
              part({
                getTitle = function()
                  return spec.title
                end,
                getDefaultAction = function()
                  return part({
                    getImage = function()
                      return spec.playable and "PLAY" or nil
                    end,
                    select = function()
                      lib.selected[#lib.selected + 1] = "default action"
                    end,
                  })
                end,
                getParagraphs = function()
                  return { { header = "About", context = spec.about } }
                end,
              })
            )
          end,
        })
      end,
    })
  end
  function Library:back()
    self.backs = self.backs + 1
    table.remove(self.stack)
    self.handlers.screen(nil, { event_type = "Pop" })
  end
  function Library:done()
    self.ended = true
  end

  function C4:UICoreInitMSP(room, locale, caps, format, menu)
    library = Library.new(room, locale, caps, format, menu)
    return library
  end

  ---------------------------------------------------------------------------
  -- The service's screens
  ---------------------------------------------------------------------------

  local songs = {}
  for n = 1, 120 do
    songs[n] =
      { title = "Song " .. n, subtitle = "Artist " .. n, image = "https://art.example/tunes-logo.png", plays = true }
  end
  local album = {
    items = {
      { title = "Tracks", header = true },
      {
        title = "Track One",
        subtitle = "Sample Artist",
        image = "controller://driver/sample_tunes/art/one.jpg",
        plays = true,
        menu = { "Play Next", "Add to Queue" },
      },
      { title = "Track Two", subtitle = "Sample Artist", image = "none", plays = true },
    },
  }
  local function screensOf()
    return {
      Library = {
        items = {
          {
            title = "Albums",
            opens = {
              type = "GridScreenType",
              items = { { title = "Sample Album", image = "https://art.example/sample-album.jpg", opens = album } },
            },
          },
          { title = "Songs", opens = { items = songs } },
          {
            title = "About",
            opens = { type = "DetailScreenType", title = "Sample Film", playable = true, about = "A film." },
          },
          { title = "Mixed", opens = { type = "ComboScreenType", items = { { title = "In a combo", plays = true } } } },
          { title = "Odd", opens = { type = "SomethingElse", items = {} } },
          { title = "Empty", opens = { items = {} } },
          {
            title = "Sorted",
            opens = {
              items = {
                { title = "By Name", plays = true },
                { title = "By Date", replaces = { items = { { title = "Newest", plays = true } } } },
              },
            },
          },
        },
      },
      Radio = { items = { { title = "Station One", plays = true } } },
    }
  end

  ---------------------------------------------------------------------------
  -- The navigator
  ---------------------------------------------------------------------------

  local pages = {}
  local media = RoomMedia:new(function() end)
  local navigator = Navigator:new(function(_, state)
    pages[#pages + 1] = state
  end, media)

  local function page()
    ShimFireTimers()
    return JSON:decode(pages[#pages])
  end
  local function row(which)
    for _, candidate in ipairs(page().rows or {}) do
      if candidate.id == which or candidate.label == which then
        return candidate
      end
    end
    return nil
  end
  local function labels()
    local out = {}
    for _, candidate in ipairs(page().rows or {}) do
      out[#out + 1] = candidate.label
    end
    return table.concat(out, ",")
  end
  local function lastCommand()
    return commands[#commands] or { params = {} }
  end
  local function act(name, data)
    return navigator:action(name, data or {})
  end
  --- What the service sends its navigators, as the driver's OnDataToUI system event carries it.
  local function fromService(device, kind, fields)
    local body = {}
    for key, value in pairs(fields) do
      body[#body + 1] = "<" .. key .. ">" .. XMLEncode(value) .. "</" .. key .. ">"
    end
    navigator:systemEvent(
      '<c4soap async="1" name="OnDataToUI" result="0"><param name="iddevice" type="ulong">'
        .. device
        .. '</param><param name="data" type="xml"><'
        .. kind
        .. ">"
        .. table.concat(body)
        .. "</"
        .. kind
        .. '></param><param name="time" type="ulong">1</param></c4soap>'
    )
  end
  --- Answer the command the library last had sent.
  local function answer(data)
    fromService(
      lastCommand().device,
      "RESPONSE",
      { NAVID = lastCommand().params.NAVID, SEQ = lastCommand().params.SEQ, DATA = data }
    )
  end
  local TABS = "<Tabs><Tab><Id>L</Id><Name>Library</Name></Tab><Tab><Id>R</Id><Name>Radio</Name></Tab>"
    .. "<Tab><Id>S</Id><Name>Settings</Name></Tab></Tabs>"

  media:watch(ROOM)
  navigator:watch(ROOM)
  navigator:imported()

  T.section("A media service among the sources")
  act("select", { id = "listen" })
  T.eq("opens rather than starts", row("source:" .. APPLE_MUSIC).kind, "nav")
  T.eq("while any other source is started", row("source:" .. TURNTABLE).kind, "action")

  T.section("Opening a service")
  commands = {}
  act("select", { id = "source:" .. APPLE_MUSIC })
  library.screens = screensOf()
  T.eq("asks Control4's media library for the service, in this room", library.made.room, ROOM)
  T.eq("with the service's own description of its screens", library.made.capabilities, "<UI>screens of 1980</UI>")
  T.eq("for the menu it was opened from", library.made.menu, "Listen")
  T.eq("and listens for what the service sends its navigators", registered[APPLE_MUSIC], C4SystemEvents.OnDataToUI)
  T.eq("the library's first command goes to the service", lastCommand().device, APPLE_MUSIC)
  T.eq("by its name", lastCommand().command, "GetTabList")
  T.eq("with the name the library gave itself", lastCommand().params.NAVID, NAV)
  T.eq("its sequence number", lastCommand().params.SEQ, "2")
  T.eq("and the room", lastCommand().params.ROOMID, tostring(ROOM))
  T.eq("the room is not started by opening it", #commands, 1)
  T.eq("the page says it is loading", labels(), "Loading...")
  T.eq("under the service's name", page().title, "Apple Music")

  T.section("The service's answers")
  fromService(APPLE_MUSIC, "RESPONSE", { NAVID = "someone-else", SEQ = "2", DATA = TABS })
  T.eq("one for another navigator is left alone", #library.answers, 0)
  fromService(TUNES, "RESPONSE", { NAVID = NAV, SEQ = "2", DATA = TABS })
  T.eq("so is one from another service", #library.answers, 0)
  answer(TABS)
  T.eq("its own reaches the library", #library.answers, 1)
  T.eq("unescaped", library.answers[1].data, TABS)
  T.eq("the tabs show, without a last one for settings", labels(), "Library,Radio")
  T.eq("each opening", row("tab:1").kind, "nav")
  fromService(APPLE_MUSIC, "EVENT", { NAVID = NAV, NAME = "QueueChanged", ARGS = "&lt;id&gt;7&lt;/id&gt;" })
  T.eq("an event reaches the library too", library.events[1].name, "QueueChanged")
  T.eq("for this room", library.events[1].rooms, tostring(ROOM))
  T.eq("with its arguments unescaped and wrapped", library.events[1].args, "<ARGS><id>7</id></ARGS>")

  T.section("A list")
  act("select", { id = "tab:1" })
  T.eq("opening a tab asks the service for its list", lastCommand().command, "GetItems")
  T.eq("which loads", labels(), "Loading...")
  answer("<List/>")
  T.eq("then shows", labels(), "Albums,Songs,About,Mixed,Odd,Empty,Sorted")
  T.eq("an item that opens another list has an arrow", row("Albums").kind, "nav")
  T.eq("and no picture, as the service gives none", row("Albums").image, nil)
  T.eq("nor a note in its place, as no item has one", row("Albums").icon, nil)
  act("select", { id = row("Albums").id })
  answer("<List/>")
  T.eq("a grid is read as a list", labels(), "Sample Album")
  T.eq("an item shows its artwork", row("Sample Album").image, "https://art.example/sample-album.jpg")
  act("select", { id = row("Sample Album").id })
  answer("<List/>")
  T.eq("a list with a heading", page().rows[1].kind, "header")
  T.eq("which cannot be touched", page().rows[1].id, nil)
  T.eq("a track is played by a touch", row("Track One").kind, "action")
  T.eq("with its second line", row("Track One").sub, "Sample Artist")
  T.eq(
    "and its artwork, from the controller when the service keeps it there",
    row("Track One").image,
    "http://192.0.2.10/driver/sample_tunes/art/one.jpg"
  )
  T.eq("a track the service has no picture for shows none", row("Track Two").image, nil)
  T.eq("but a note, to line up with those that have one", row("Track Two").icon, "music")
  T.eq("a heading has neither", page().rows[1].icon, nil)
  T.eq("and offers its menu", row("Track One").more, true)
  T.eq("a track without one does not", row("Track Two").more, nil)

  T.section("A menu")
  act("open", { id = row("Track One").id })
  T.eq("the second button opens the item's menu", labels(), "Play Next,Add to Queue")
  act("select", { id = row("Add to Queue").id })
  T.eq("a choice is selected", library.selected[#library.selected], "Add to Queue")
  T.eq("and the list shows again", row("Track Two").kind, "action")
  act("open", { id = row("Track One").id })
  act("back")
  T.eq("back closes a menu", row("Track Two").kind, "action")

  T.section("Back")
  commands = {}
  act("back")
  T.eq("back shows the list before, from memory", labels(), "Sample Album")
  T.eq("without asking the service for it again", #commands, 0)
  T.eq("and tells the library, so that it counts the same depth", library.backs, 1)
  act("back")
  T.eq("and so for the one before that", labels(), "Albums,Songs,About,Mixed,Odd,Empty,Sorted")
  act("select", { id = row("Sorted").id })
  answer("<List/>")
  T.eq("a list the service puts in place of the one shown", labels(), "By Name,By Date")
  act("select", { id = row("By Date").id })
  answer("<List/>")
  T.eq("takes its place each time", labels(), "Newest")
  act("back")
  T.eq("so back from it is the list under both", labels(), "Albums,Songs,About,Mixed,Odd,Empty,Sorted")
  act("back")
  T.eq("back from a tab's first list shows the tabs", labels(), "Library,Radio")
  act("back")
  T.eq("back from the tabs leaves the service", page().id, "listen")
  T.truthy("which ends the library's object", library.ended)
  T.eq("and stops listening to the service", registered[APPLE_MUSIC], nil)

  T.section("Playing")
  act("select", { id = "source:" .. APPLE_MUSIC })
  library.screens = screensOf()
  answer(TABS)
  act("select", { id = "tab:2" })
  answer("<List/>")
  commands = {}
  act("select", { id = row("Station One").id })
  T.eq("a touch selects the item in the library", library.selected[#library.selected], "Station One")
  T.eq("and sends the room nothing: the service starts it", #commands, 0)
  T.eq("the player shows once the service goes to what is playing", page().kind, "player")
  T.eq("named for the service while the room turns on", page().title, "Apple Music")
  variables[ROOM][1010], variables[ROOM][1000] = "1", "100002"
  OnWatchedVariableChanged(ROOM, 1000, "100002")
  act("back")
  T.eq("back from the player is the list it was picked from", labels(), "Station One")
  T.falsy("still open", library.ended)
  act("home")
  T.truthy("going home ends it", library.ended)
  variables[ROOM][1010], variables[ROOM][1000] = "0", "0"
  OnWatchedVariableChanged(ROOM, 1000, "0")

  T.section("A long list")
  act("select", { id = "listen" })
  act("select", { id = "source:" .. TUNES })
  library.screens = screensOf()
  answer("<Tabs><Tab><Name>Library</Name></Tab></Tabs>")
  T.eq("a service with one tab opens on it", lastCommand().command, "GetItems")
  answer("<List/>")
  act("select", { id = row("Songs").id })
  answer("<List/>")
  T.eq("shows fifty at a time and a row for more", #page().rows, 51)
  T.eq("a picture every song has is the service's own, and left off", page().rows[1].image, nil)
  T.eq("the last", page().rows[51].id, "browse:more")
  commands = {}
  act("select", { id = "browse:more" })
  T.eq("more asks the service for the next ones", lastCommand().command, "GetItems")
  T.eq("and loads", labels(), "Loading...")
  answer("<List/>")
  T.eq("then shows them, after a row for the earlier ones", page().rows[1].id, "browse:previous")
  T.eq("starting where the first fifty ended", page().rows[2].label, "Song 51")
  act("select", { id = "browse:more" })
  answer("<List/>")
  T.eq("the last twenty end the list", page().rows[#page().rows].label, "Song 120")
  act("select", { id = "browse:previous" })
  T.eq("earlier goes back within the list", page().rows[2].label, "Song 51")
  act("back")
  T.eq("as back does", page().rows[1].label, "Song 1")
  act("back")
  T.eq("the library is told of the screen left", library.backs, 1)

  T.section("Other screens")
  act("select", { id = row("About").id })
  T.eq("details show what they offer to play", labels(), "Play,About,A film.")
  T.eq("under their title", page().title, "Sample Film")
  act("select", { id = row("Play").id })
  T.eq("which a touch plays", library.selected[#library.selected], "default action")
  act("back")
  act("select", { id = row("Mixed").id })
  answer("<List/>")
  T.eq("a combo is read as its list", labels(), "In a combo")
  act("back")
  act("select", { id = row("Empty").id })
  answer("<List/>")
  T.eq("an empty list says so", labels(), "Nothing here.")
  act("back")
  act("select", { id = row("Odd").id })
  T.eq("a screen of no known kind says it cannot be shown", labels(), "This can't be shown here.")
  act("back")
  T.eq("and back leaves it", row("Songs").kind, "nav")
  library.handlers.notification(
    nil,
    part({
      getList = function()
        return {}
      end,
      getTitle = function()
        return "Sign In"
      end,
      getMessage = function()
        return "Sign in from another screen."
      end,
    })
  )
  T.eq("what the service says shows as a message", labels(), "Sign in from another screen.")
  T.eq("under its title", page().title, "Sign In")
  act("back")
  T.eq("which back dismisses", row("Songs").kind, "nav")

  T.section("A library that fails")
  library.getScreenDepth = function()
    error("gone")
  end
  T.truthy("does not stop the driver", act("select", { id = row("Songs").id }))
  act("home")

  T.section("A service with nothing to browse")
  act("select", { id = "listen" })
  commands = {}
  act("select", { id = "source:" .. AIRPLAY })
  answer("<Tabs/>")
  ShimFireTimers()
  T.eq("is started like any source", commands[#commands].command, "SELECT_AUDIO_DEVICE")
  T.eq("itself", commands[#commands].params.deviceid, AIRPLAY)
  T.eq("and the player shows", page().kind, "player")
  T.truthy("the library's object ended", library.ended)

  T.section("A service that expects to be selected")
  navigator.starting = nil
  act("home")
  capabilities[TUNES] = "<UI/><ui_selects_device>True</ui_selects_device>"
  DeviceUpdated(TUNES)
  act("select", { id = "listen" })
  commands = {}
  act("select", { id = "source:" .. TUNES })
  T.eq("is selected in the room as it opens", commands[2].command, "SELECT_AUDIO_DEVICE")
  T.eq("itself", commands[2].params.deviceid, TUNES)
  T.eq("and still opens on its lists", page().title, "Tunes")

  T.section("A favorite tab of a service")
  navigator.starting = nil
  favorites = "<favorite><id>x</id><path>/v1/rooms/"
    .. ROOM
    .. "/mediaservicetab/"
    .. APPLE_MUSIC
    .. "?tab=Radio</path><menu>listen</menu></favorite>"
    .. "<favorite><id>y</id><path>/v1/rooms/"
    .. ROOM
    .. "/mediaservicetab/"
    .. TURNTABLE
    .. "?tab=Radio</path><menu>listen</menu></favorite>"
  act("home")
  T.eq("is a tile on the home page, and only for a media service", #page().rows, 1)
  T.eq("named for the tab", page().rows[1].label, "Radio")
  T.eq("with the service beside it", page().rows[1].text, "Apple Music")
  act("select", { id = page().rows[1].id })
  library.screens = screensOf()
  answer(TABS)
  T.eq("a touch opens the service", page().title, "Apple Music")
  T.eq("and asks for that tab's list as soon as its tabs are known", lastCommand().command, "GetItems")
  answer("<List/>")
  T.eq("which shows, not the tabs", labels(), "Station One")
  favorites = nil
  act("home")

  T.section("The panel goes away")
  navigator:forget()
  T.truthy("the library's object ends", library.ended)
  T.eq("and nothing listens to the service", registered[TUNES], nil)
end

-- Tests that each theme has a picture for every one a panel can be asked to draw: each of a room's groups, each light,
-- fan, scene and shade state, each kind of contact or relay in each state, each kind of source, and each dial. X4's are
-- among the driver's own files; OS 3's are Control4's, which the controller serves.
do
  -- The navigator above leaves its named timers running; each part starts with none.
  KillAllTimers()
  require("drivers-common-public.global.lib")

  local Pictures = require("esphome.navigator.pictures")
  local Sensors = require("esphome.navigator.sensors")

  --- The driver's X4 pictures, found from this file, as the suite and a single test run from different folders.
  local WWW = debug.getinfo(1, "S").source:match("^@(.-)[^/]*$") .. "../drivers/esphome_navigator/www/x4/"
  local OWN = "^http://192%.0%.2%.10/driver/example/x4/([%w_.-]+)$"
  local CONTROL4 = "^http://192%.0%.2%.10/driver/control4_neeo_remote/icons/[%w_/-]+%.png$"

  --- The device the pictures are asked of: its proxy, and the state it reports. A source's proxy leaves its proxy
  --- element empty and names itself as its control, as a controller gives it; a contact's or relay's names its proxy.
  local proxy, state, source
  function C4:GetControllerNetworkAddress()
    return "192.0.2.10"
  end
  function C4:GetDeviceData(_, key)
    if key ~= nil then
      return nil
    end
    return source and "<proxy/><control>" .. proxy .. "</control>" or "<proxy>" .. tostring(proxy) .. "</proxy>"
  end
  function C4:GetDeviceVariable()
    return state
  end
  function C4:GetBoundProviderBinding() end
  function C4:GetBoundProviderDevice() end

  --- A word from the name of each kind of contact or relay proxy a navigator shows.
  local SENSORS = {
    "doorlock",
    "motorizedlift",
    "motorized",
    "drapes",
    "doorbell",
    "heater",
    "fan",
    "fireplace",
    "fountain",
    "pump",
    "radiantfloor",
    "sprinkler",
    "garage",
    "door",
    "gate",
    "window",
    "drivewaysensor",
    "contactswitch",
    "carbonmonoxide",
    "glassbreak",
    "heatdetector",
    "humidity",
    "irbeam",
    "motionsensor",
    "pressure",
    "smoke",
    "water",
    "relaysingle",
    "contactsingle",
  }

  --- Each kind of source with a picture of its own.
  local SOURCES = {
    "avswitch",
    "cable",
    "cd",
    "controller",
    "custom",
    "discchanger",
    "dvd",
    "media_player",
    "media_service",
    "plasma",
    "projector",
    "receiver",
    "satellite",
    "tuner",
    "tunerXM",
    "tv",
    "vcr",
    "xmtuner",
  }

  --- Every picture a panel can be asked to draw in the theme drawn now, with what it is of.
  --- @return { [1]: string, [2]: string|nil }[]
  local function asked()
    local pictures = {}
    local function add(what, address)
      pictures[#pictures + 1] = { what, address }
    end
    for _, group in ipairs({ "watch", "listen", "lights", "comfort", "security", "sensors" }) do
      add(group, Pictures.group(group))
      add(group .. ", lit", Pictures.group(group, true))
    end
    add("settings", Pictures.settings())
    add("room", Pictures.room())
    add("comfort", Pictures.device("comfort"))
    for _, on in ipairs({ false, true }) do
      local word = on and "on" or "off"
      add("a light " .. word, Pictures.light(on))
      add("a fan " .. word, Pictures.light(on, true))
      add("a scene " .. word, Pictures.scene(on))
    end
    add("an open shade", Pictures.shade({ open = true, closed = false }))
    add("a closed shade", Pictures.shade({ open = false, closed = true }))
    add("a shade part way", Pictures.shade({ open = false, closed = false, level = 40 }))
    add("a shade that says nothing", Pictures.shade({ open = false, closed = false }))
    add("the shades, closed", Pictures.shades({ { open = false, closed = true } }))
    add("the shades, open", Pictures.shades({ { open = true, closed = false } }))
    for _, area in ipairs({
      { "DISARMED_READY" },
      { "DISARMED_NOT_READY" },
      { "EXIT_DELAY" },
      { "ENTRY_DELAY" },
      { "CONFIRMATION_REQUIRED" },
      { "ARMED", "Home" },
      { "ARMED", "Away" },
      { "ARMED", "Night" },
      { "ALARM", "", "Panic" },
      { "ALARM", "", "Fire" },
      { "OFFLINE" },
      { "" },
    }) do
      add("a security area " .. table.concat(area, " "), Pictures.partition(area[1], area[2] or "", area[3] or ""))
    end
    for _, mode in ipairs({ "Off", "Heat", "Cool", "Auto" }) do
      for _, doing in ipairs({ "", "Heat", "Cool", "Off" }) do
        local dial = { mode = mode, state = doing, connected = true }
        add("a thermostat in " .. mode .. ", doing " .. doing, Pictures.thermostat(dial))
      end
    end
    for _, name in ipairs(SOURCES) do
      proxy, source = name, true
      DeviceUpdated(1)
      add("a source of kind " .. name, Pictures.source(1))
    end
    for _, word in ipairs(SENSORS) do
      proxy, source = word, false
      DeviceUpdated(1)
      for _, reported in ipairs({ "0", "1" }) do
        state = reported
        local info = Sensors.read(1)
        add("a " .. word .. " at " .. reported, info and Pictures.device(info.picture) or nil)
      end
    end
    return pictures
  end

  T.section("The OS 3 theme")
  Pictures.useTheme("os3")
  for _, picture in ipairs(asked()) do
    local what, address = picture[1], picture[2]
    T.truthy("draws " .. what .. " with Control4's picture", address and address:match(CONTROL4), tostring(address))
  end

  T.section("The X4 theme")
  Pictures.useTheme("x4")
  for _, picture in ipairs(asked()) do
    local what, address = picture[1], picture[2]
    local file = address and address:match(OWN)
    T.truthy("draws " .. what .. " with its own picture", file, tostring(address))
    local handle = file and io.open(WWW .. file, "rb")
    T.truthy("which the driver carries for " .. what, handle, tostring(file))
    if handle then
      handle:close()
    end
  end

  T.section("A security area's picture in the X4 theme")
  for _, case in ipairs({
    { "DISARMED_READY", "", "", "security-ready.png" },
    { "EXIT_DELAY", "", "", "security-ready.png" },
    { "ENTRY_DELAY", "", "", "security-armed.png" },
    { "ARMED", "Home", "", "security-home.png" },
    { "ARMED", "Away", "", "security-away.png" },
    { "ARMED", "Arm All Areas", "", "security-armed.png" },
    { "ALARM", "", "Panic", "security-panic.png" },
    { "ALARM", "", "Burglary", "security-alarm.png" },
    { "OFFLINE", "", "", "security-offline.png" },
  }) do
    local address = Pictures.partition(case[1], case[2], case[3])
    T.eq(case[1] .. " " .. case[2] .. case[3] .. " draws " .. case[4], address and address:match(OWN), case[4])
  end

  T.section("A thermostat's buttons in the X4 theme")
  --- A thermostat as the pictures read it.
  local function thermostat(fields)
    local info = {
      connected = true,
      mode = "",
      state = "",
      fanMode = "",
      fanState = "",
      humidityMode = "",
      humidityState = "",
      presets = {},
      preset = "",
    }
    for key, value in pairs(fields) do
      info[key] = value
    end
    return info
  end
  --- The X4 picture an address names, once it is known to ship.
  local function shipped(address)
    local file = address and address:match(OWN)
    local handle = file and io.open(WWW .. file, "rb")
    if handle == nil then
      return "not shipped: " .. tostring(address)
    end
    handle:close()
    return file
  end
  for _, case in ipairs({
    { { mode = "Off" }, "thermostat-off.png" },
    { { mode = "Heat", state = "Stage 1 Heat" }, "thermostat-heat.png" },
    { { mode = "Heat", state = "Off" }, "thermostat-heat-idle.png" },
    { { mode = "Emergency Heat", state = "Heat" }, "thermostat-heat.png" },
    { { mode = "Cool", state = "Cool" }, "thermostat-cool.png" },
    { { mode = "Cool" }, "thermostat-cool-idle.png" },
    { { mode = "Auto", state = "Heat" }, "thermostat-auto-heat.png" },
    { { mode = "Auto", state = "Cool" }, "thermostat-auto-cool.png" },
    { { mode = "Auto", state = "Off" }, "thermostat-auto-idle.png" },
    { { mode = "Dry" }, "thermostat-off.png" },
    { { mode = "Heat", state = "Heat", connected = false }, "thermostat-off.png" },
  }) do
    local info = thermostat(case[1])
    T.eq("mode " .. info.mode .. ", doing " .. info.state, shipped(Pictures.thermostatMode(info)), case[2])
  end
  for _, case in ipairs({
    { "Auto", "", "thermostat-fan-idle.png" },
    { "Auto", "On", "thermostat-fan.png" },
    { "Circulate", "Off", "thermostat-fan-circulate-idle.png" },
    { "Circulate", "On", "thermostat-fan-circulate.png" },
    { "High", "", "thermostat-fan.png" },
    { "Off", "", "thermostat-fan-idle.png" },
  }) do
    local info = thermostat({ fanMode = case[1], fanState = case[2] })
    T.eq("fan " .. case[1] .. ", running " .. case[2], shipped(Pictures.thermostatFan(info)), case[3])
  end
  for _, case in ipairs({
    { "Off", "thermostat-off.png" },
    { "2 Hours", "thermostat-hold.png" },
    { "Until Next", "thermostat-hold-next.png" },
    { "Hold Until", "thermostat-hold-next.png" },
    { "Vacation", "thermostat-hold-next.png" },
    { "Permanent", "thermostat-hold-permanent.png" },
  }) do
    T.eq("hold " .. case[1], shipped(Pictures.thermostatHold(case[1])), case[2])
  end
  for _, case in ipairs({
    { "Off", "", "thermostat-off.png" },
    { "Humidify", "Humidify", "thermostat-humidify.png" },
    { "Humidify", "Off", "thermostat-humidify-idle.png" },
    { "Dehumidify", "Dehumidify", "thermostat-dehumidify.png" },
    { "Dehumidify", "", "thermostat-dehumidify.png" },
    { "Auto", "Humidify", "thermostat-humidify-auto.png" },
    { "Auto", "Dehumidify", "thermostat-dehumidify-auto.png" },
    { "Auto", "Off", "thermostat-humidity-auto.png" },
  }) do
    local info = thermostat({ humidityMode = case[1], humidityState = case[2] })
    T.eq("humidity " .. case[1] .. ", doing " .. case[2], shipped(Pictures.thermostatHumidity(info)), case[3])
  end
  local presets = { presets = { "Home", "Away" } }
  presets.preset = "Away"
  T.eq("a preset in use", shipped(Pictures.thermostatPreset(thermostat(presets))), "thermostat-preset.png")
  presets.preset = ""
  T.eq("no preset in use", shipped(Pictures.thermostatPreset(thermostat(presets))), "thermostat-off.png")
  Pictures.useTheme("os3")
  T.eq("OS 3 draws the panel's own icon", Pictures.thermostatHold("Permanent"), nil)
end

-- Tests the screen saver's weather: the place a provider is asked for, what each provider's saved answer becomes
-- in the project's scale, its icon, and a Control4 Weather Station read from its variables.
do
  -- The navigator above leaves its named timers running, and its modules hold the lib.http these tests replace.
  KillAllTimers()
  T.unload("^esphome%.navigator")
  require("drivers-common-public.global.lib")
  require("drivers-common-public.global.handlers")
  require("drivers-common-public.global.timer")

  local deferred = require("deferred")

  --- The time the tests run at: 2026-11-30 15:00 UTC, mid-morning in Tennessee.
  local NOW = 1796050800
  local realTime = os.time
  os.time = function(t)
    if t ~= nil then
      return realTime(t)
    end
    return NOW
  end

  --- What each address answers, and the asks made. An answer `held` waits until release() gives it.
  local answers, asked, held = {}, {}, {}
  --- Give an answer as the service gives it.
  local function settle(d, answer)
    if answer.code >= 200 and answer.code < 300 then
      return d:resolve(answer)
    end
    return d:reject(answer)
  end
  package.loaded["lib.http"] = {
    get = function(_, url, headers, options)
      table.insert(asked, { url = url, headers = headers or {}, options = options or {} })
      local d = deferred.new()
      for prefix, answer in pairs(answers) do
        if url:sub(1, #prefix) == prefix then
          if answer.held ~= nil then
            table.insert(held, { d = d, answer = answer.held })
            return d
          end
          return settle(d, answer)
        end
      end
      return d:reject({ code = 0, error = "no answer", headers = {} })
    end,
  }
  --- Give the answers held back, as a slow service gives them after newer asks.
  local function release()
    local late = held
    held = {}
    for _, each in ipairs(late) do
      settle(each.d, each.answer)
    end
  end

  local Weather = require("esphome.navigator.weather")

  local project = { Latitude = "35.927506", Longitude = "-86.9040407", TemperatureScale = "FAHRENHEIT", ZipCode = "" }
  function C4:GetProjectProperty(name)
    return project[name] or ""
  end
  function C4:GetDriverConfigInfo(section)
    return section == "version" and "20261130" or ""
  end

  local deviceVariables, proxies = {}, {}
  function C4:GetDeviceVariables(device)
    return deviceVariables[device]
  end
  function C4:GetBoundConsumerDevices(device)
    return proxies[device]
  end

  local changes, statuses = 0, {}
  local function weather(settings)
    changes, statuses, asked = 0, {}, {}
    local w = Weather:new(function()
      changes = changes + 1
    end, function(text)
      table.insert(statuses, text)
    end)
    w:configure(settings)
    return w
  end

  local function lastStatus()
    return statuses[#statuses]
  end

  local function json(value)
    return require("JSON"):encode(value)
  end

  ---------------------------------------------------------------------------
  T.section("The sky's words as an icon")
  ---------------------------------------------------------------------------

  local icons = {
    { "Cloudy", true, "cloudy" },
    { "Mostly Sunny", true, "partly-cloudy" },
    { "Partly Cloudy", false, "night-partly-cloudy" },
    { "Mostly Cloudy", true, "cloudy" },
    { "Clear", false, "night" },
    { "Sunny", true, "sunny" },
    { "Fair", true, "partly-cloudy" },
    { "Light Rain", true, "rainy" },
    { "Chance Rain Showers then Mostly Sunny", true, "rainy" },
    { "Heavy Rain", true, "pouring" },
    { "Thunderstorms and Rain", true, "lightning" },
    { "Scattered T-Storms", true, "lightning" },
    { "Snow Showers", true, "snowy" },
    { "Rain and Snow", true, "snowy-rainy" },
    { "Freezing Drizzle", true, "snowy-rainy" },
    { "Wintry Mix", true, "snowy-rainy" },
    { "Fog/Mist", true, "fog" },
    { "Haze", true, "fog" },
    { "Breezy", true, "cloudy" },
    { "", true, "cloudy" },
  }
  for _, case in ipairs(icons) do
    T.eq(string.format("%q by %s", case[1], case[2] and "day" or "night"), Weather.icon(case[1], case[2]), case[3])
  end

  T.section("MET Norway's symbols as words")
  T.eq("clear sky", Weather.metText("clearsky_day"), "Clear")
  T.eq("partly cloudy", Weather.metText("partlycloudy_night"), "Partly Cloudy")
  T.eq("light rain", Weather.metText("lightrain"), "Light Rain")
  T.eq("heavy rain showers", Weather.metText("heavyrainshowers_day"), "Heavy Rain Showers")
  T.eq("sleet and thunder", Weather.metText("sleetandthunder"), "Sleet and Thunder")
  T.eq(
    "MET's misspelt light snow",
    Weather.metText("lightssnowshowersandthunder_day"),
    "Light Snow Showers and Thunder"
  )
  T.eq("heavy rain is pouring", Weather.icon(Weather.metText("heavyrain"), true), "pouring")

  T.section("Day and night")
  local home = { latitude = 35.93, longitude = -86.9 }
  T.truthy("the sun is up mid-morning", Weather.sunUp(home, NOW))
  T.falsy("and down at 3 in the morning", Weather.sunUp(home, NOW - 12 * 3600))
  -- 2026-06-21 05:00 UTC: midnight in Tennessee, 7 in the morning in Svalbard.
  T.falsy("and in June at midnight", Weather.sunUp(home, 1782018000))
  T.truthy(
    "but never down in Svalbard in June",
    Weather.sunUp({ latitude = 78.2, longitude = 15.6 }, 1782018000 - 7 * 3600)
  )

  ---------------------------------------------------------------------------
  T.section("The National Weather Service")
  ---------------------------------------------------------------------------

  local NWS = "https://api.weather.gov"
  local function nws(observations)
    answers = {
      [NWS .. "/points/35.93,-86.9"] = {
        code = 200,
        headers = { ["Content-Type"] = "application/geo+json" },
        body = json({
          properties = {
            forecast = NWS .. "/gridpoints/OHX/45,49/forecast",
            observationStations = NWS .. "/gridpoints/OHX/45,49/stations",
          },
        }),
      },
      [NWS .. "/gridpoints/OHX/45,49/stations"] = {
        code = 200,
        headers = {},
        body = json({
          features = {
            { properties = { stationIdentifier = "KAAA" } },
            { properties = { stationIdentifier = "KBBB" } },
            { properties = { stationIdentifier = "KCCC" } },
            { properties = { stationIdentifier = "KDDD" } },
          },
        }),
      },
      [NWS .. "/gridpoints/OHX/45,49/forecast"] = {
        code = 200,
        headers = {},
        body = json({
          properties = {
            periods = {
              { isDaytime = true, temperature = 59, temperatureUnit = "F", shortForecast = "Mostly Sunny" },
              { isDaytime = false, temperature = 42, temperatureUnit = "F", shortForecast = "Partly Cloudy" },
              { isDaytime = true, temperature = 61, temperatureUnit = "F", shortForecast = "Sunny" },
            },
          },
        }),
      },
    }
    for station, observation in pairs(observations) do
      answers[NWS .. "/stations/" .. station .. "/observations/latest"] = observation
    end
  end
  local function observation(celsius, minutesAgo, text)
    return {
      code = 200,
      headers = {},
      body = json({
        properties = {
          temperature = { value = celsius, unitCode = "wmoUnit:degC" },
          textDescription = text,
          timestamp = os.date("!%Y-%m-%dT%H:%M:%S+00:00", NOW - minutesAgo * 60),
        },
      }),
    }
  end

  nws({ KAAA = observation(6.1, 20, "Cloudy") })
  local w = weather({ provider = Weather.NWS, key = "", location = "" })
  T.eq("the place is the project's, rounded to about a kilometer", asked[1].url, NWS .. "/points/35.93,-86.9")
  T.contains("its requests name the driver and a way to reach us", asked[1].headers["User-Agent"], "finitelabs.com")
  T.eq(
    "the nearest station's reading, today's high and tonight's low",
    json(w:reading()),
    json({ temperature = 43, high = 59, low = 42, text = "Cloudy", icon = "cloudy" })
  )
  T.eq("the panel is told", changes, 1)
  T.contains("the installer sees it came", lastStatus(), "Updated")

  project.TemperatureScale = "CELSIUS"
  T.eq(
    "in a Celsius project, in Celsius",
    json(w:reading()),
    json({ temperature = 6, high = 15, low = 6, text = "Cloudy", icon = "cloudy" })
  )
  project.TemperatureScale = "FAHRENHEIT"

  asked = {}
  w:ask()
  local again = {}
  for _, ask in ipairs(asked) do
    table.insert(again, ask.url)
  end
  T.excludes("the forecast office is asked for once", table.concat(again, " "), "/points/")

  nws({
    KAAA = observation(nil, 20, "Cloudy"),
    KBBB = observation(5, 300, "Cloudy"),
    KCCC = observation(4.4, 40, "Light Rain"),
  })
  w = weather({ provider = Weather.NWS, key = "", location = "" })
  T.eq(
    "a station with no reading, or an old one, gives way to the next",
    json(w:reading()),
    json({ temperature = 40, high = 59, low = 42, text = "Light Rain", icon = "rainy" })
  )
  local stations = {}
  for _, ask in ipairs(asked) do
    table.insert(stations, ask.url)
  end
  T.excludes("no more than the three nearest are asked", table.concat(stations, " "), "KDDD")

  nws({})
  w = weather({ provider = Weather.NWS, key = "", location = "" })
  T.eq(
    "with no station reading, the forecast's own figure stands in",
    json(w:reading()),
    json({ temperature = 59, high = 59, low = 42, text = "Mostly Sunny", icon = "partly-cloudy" })
  )

  nws({ KAAA = observation(6.1, 20, "Cloudy") })
  answers[NWS .. "/gridpoints/OHX/45,49/stations"] = { code = 503, headers = {}, body = "" }
  w = weather({ provider = Weather.NWS, key = "", location = "" })
  T.eq("with no stations, there is no weather yet", w:reading(), nil)
  nws({ KAAA = observation(6.1, 20, "Cloudy") })
  asked = {}
  w:ask()
  T.eq("the next ask starts again from the forecast office", asked[1] and asked[1].url, NWS .. "/points/35.93,-86.9")
  T.eq("and gives the weather", w:reading() and w:reading().temperature, 43)
  T.contains("the installer sees it came", lastStatus(), "Updated")

  answers = { [NWS .. "/points/"] = { code = 404, headers = {}, body = "" } }
  w = weather({ provider = Weather.NWS, key = "", location = "51.5, -0.12" })
  T.eq("a latitude and longitude given are asked for", asked[1].url, NWS .. "/points/51.5,-0.12")
  T.eq("outside the US there is no weather", w:reading(), nil)
  T.eq("and the installer is told why", lastStatus(), "The National Weather Service has no forecast for this location")

  ---------------------------------------------------------------------------
  T.section("MET Norway")
  ---------------------------------------------------------------------------

  local MET = "https://api.met.no/weatherapi/locationforecast/2.0/compact"
  local function hour(offset, temperature, symbol)
    return {
      time = os.date("!%Y-%m-%dT%H:%M:%SZ", NOW - NOW % 3600 + offset * 3600),
      data = {
        instant = { details = { air_temperature = temperature } },
        next_1_hours = { summary = { symbol_code = symbol } },
      },
    }
  end
  local series = { hour(0, 6.4, "cloudy") }
  for offset = 1, 30 do
    table.insert(series, hour(offset, offset == 6 and 15 or offset == 20 and 3 or 8, "lightrain"))
  end
  answers = {
    [MET] = {
      code = 200,
      headers = {
        ["Content-Type"] = "application/json",
        Expires = os.date("!%a, %d %b %Y %H:%M:%S GMT", NOW + 2 * 3600),
        ["Last-Modified"] = "Mon, 30 Nov 2026 14:41:03 GMT",
      },
      body = { properties = { timeseries = series } },
    },
  }
  w = weather({ provider = Weather.MET, key = "", location = "" })
  T.eq("MET is asked for the project's place", asked[1].url, MET .. "?lat=35.93&lon=-86.9")
  T.eq(
    "the hour now, with the high and low of the next day's hours",
    json(w:reading()),
    json({ temperature = 44, high = 59, low = 37, text = "Cloudy", icon = "cloudy" })
  )
  T.truthy("and asked again only after its forecast's time", Timer.NavigatorWeather ~= nil)

  answers[MET] = { code = 304, headers = {}, body = "" }
  asked = {}
  w:ask()
  T.eq(
    "again, with the time of the forecast it gave",
    asked[1].headers["If-Modified-Since"],
    "Mon, 30 Nov 2026 14:41:03 GMT"
  )
  T.eq(
    "an unchanged forecast keeps the reading",
    json(w:reading()),
    json({ temperature = 44, high = 59, low = 37, text = "Cloudy", icon = "cloudy" })
  )

  ---------------------------------------------------------------------------
  T.section("Pirate Weather")
  ---------------------------------------------------------------------------

  w = weather({ provider = Weather.PIRATE, key = "", location = "" })
  T.eq("with no key, nothing is asked", #asked, 0)
  T.eq("and the installer is told to enter one", lastStatus(), "Enter a Weather API Key")

  answers = {
    ["https://api.pirateweather.net/forecast/"] = {
      code = 200,
      headers = {},
      body = {
        currently = { temperature = 43.4, icon = "partly-cloudy-day", summary = "Partly Cloudy" },
        daily = { data = { { temperatureMax = 58.6, temperatureMin = 41.2 } } },
      },
    },
  }
  w = weather({ provider = Weather.PIRATE, key = "abc123", location = "" })
  T.contains("the key is in the address", asked[1].url, "/forecast/abc123/35.93,-86.9")
  T.truthy("which is kept out of the logs", asked[1].options.privateUrl)
  T.eq(
    "its reading",
    json(w:reading()),
    json({ temperature = 43, high = 59, low = 41, text = "Partly Cloudy", icon = "partly-cloudy" })
  )

  answers = { ["https://api.pirateweather.net/forecast/"] = { code = 401, headers = {}, body = "" } }
  w = weather({ provider = Weather.PIRATE, key = "wrong", location = "" })
  T.eq("a refused key is said", lastStatus(), "Pirate Weather refused the key")
  T.eq("and is not tried again on its own", Timer.NavigatorWeather, nil)
  asked = {}
  w:configure({ provider = Weather.PIRATE, key = "wrong", location = "" })
  T.eq("nor sent again while it is the same", #asked, 0)
  T.eq("which the installer still sees", lastStatus(), "Pirate Weather refused the key")
  answers = {
    ["https://api.pirateweather.net/forecast/"] = {
      code = 200,
      headers = {},
      body = { currently = { temperature = 43.4, icon = "cloudy", summary = "Cloudy" } },
    },
  }
  w:configure({ provider = Weather.PIRATE, key = "right", location = "" })
  T.contains("a new key is sent", asked[1] and asked[1].url, "/forecast/right/")
  T.eq("and gives the weather", w:reading() and w:reading().temperature, 43)

  ---------------------------------------------------------------------------
  T.section("A Control4 Weather Station")
  ---------------------------------------------------------------------------

  local STATION, STATION_PROXY = 2297, 2298
  deviceVariables = {
    [STATION] = {
      ["1001"] = { name = "CONDITIONS", value = "Mostly Sunny" },
      ["1002"] = { name = "CURRENT_TEMPERATURE", value = "43" },
      ["1019"] = { name = "FORECAST_NOW", value = "Mon: Mostly Sunny; low 42, high 59" },
    },
    [STATION_PROXY] = { ["1"] = { name = "SCALE", value = "FAHRENHEIT" } },
  }
  proxies = { [STATION] = { [STATION_PROXY] = "Weather Driver" } }

  w = weather({ provider = Weather.STATION, key = "", location = "", station = nil })
  T.eq("with no station chosen, there is no weather", w:reading(), nil)
  T.eq("and the installer is told to choose one", lastStatus(), "Choose a Weather Station")

  w = weather({ provider = Weather.STATION, key = "", location = "", station = STATION })
  T.eq("nothing is asked of a service", #asked, 0)
  T.eq(
    "its temperature and conditions, and today's low and high from its forecast",
    json(w:reading()),
    json({ temperature = 43, high = 59, low = 42, text = "Mostly Sunny", icon = "partly-cloudy" })
  )
  project.TemperatureScale = "CELSIUS"
  T.eq(
    "in a Celsius project, in Celsius",
    json(w:reading()),
    json({ temperature = 6, high = 15, low = 6, text = "Mostly Sunny", icon = "partly-cloudy" })
  )
  project.TemperatureScale = "FAHRENHEIT"

  ---------------------------------------------------------------------------
  T.section("The place")
  ---------------------------------------------------------------------------

  project.Latitude, project.Longitude, project.ZipCode = "", "", ""
  w = weather({ provider = Weather.NWS, key = "", location = "" })
  T.eq("with no location anywhere, nothing is asked", #asked, 0)
  T.eq("and the installer is told", lastStatus(), "No location: set the project's location or Weather Location")

  local ZIP = "https://api.zippopotam.us/us/"
  answers = {
    [ZIP .. "37064"] = {
      code = 200,
      headers = {},
      body = { places = { { latitude = "35.9089", longitude = "-86.8808" } } },
    },
  }
  w = weather({ provider = Weather.MET, key = "", location = "37064" })
  T.eq("a ZIP code is looked up", asked[1].url, ZIP .. "37064")
  T.eq("and its place asked for", asked[2] and asked[2].url, MET .. "?lat=35.91&lon=-86.88")
  ShimPersistLand()
  w = weather({ provider = Weather.MET, key = "", location = "37064" })
  T.eq("once: it is kept", asked[1] and asked[1].url, MET .. "?lat=35.91&lon=-86.88")

  project.ZipCode = "37064"
  w = weather({ provider = Weather.MET, key = "", location = "" })
  T.eq(
    "the project's own ZIP code stands in for a missing location",
    asked[1] and asked[1].url,
    MET .. "?lat=35.91&lon=-86.88"
  )

  w = weather({ provider = Weather.MET, key = "", location = "Franklin" })
  T.eq(
    "a Weather Location that is neither is said",
    lastStatus(),
    "Weather Location is not a ZIP code or a latitude and longitude"
  )
  project.Latitude, project.Longitude = "35.927506", "-86.9040407"

  ---------------------------------------------------------------------------
  T.section("An old reading")
  ---------------------------------------------------------------------------

  nws({ KAAA = observation(6.1, 20, "Cloudy") })
  w = weather({ provider = Weather.NWS, key = "", location = "" })
  NOW = NOW + 3 * 3600 + 60
  T.eq("is not shown after three hours", w:reading(), nil)
  NOW = NOW - 3 * 3600 - 60

  w:stop()
  T.eq("Off forgets the reading", w:reading(), nil)
  T.eq("and says so", lastStatus(), "Off")

  ---------------------------------------------------------------------------
  T.section("An answer to an older ask")
  ---------------------------------------------------------------------------

  nws({ KAAA = observation(6.1, 20, "Cloudy") })
  answers[NWS .. "/points/35.93,-86.9"] = { held = answers[NWS .. "/points/35.93,-86.9"] }
  answers[NWS .. "/points/51.5,-0.12"] = { code = 404, headers = {}, body = "" }
  w = weather({ provider = Weather.NWS, key = "", location = "" })
  w:configure({ provider = Weather.NWS, key = "", location = "51.5, -0.12" })
  release()
  asked = {}
  w:ask()
  T.eq(
    "the old place's forecast office, answering late, is not kept for the new place",
    asked[1] and asked[1].url,
    NWS .. "/points/51.5,-0.12"
  )

  answers = {
    [ZIP .. "37027"] = {
      held = { code = 200, headers = {}, body = { places = { { latitude = "36.0", longitude = "-86.8" } } } },
    },
    [MET] = { code = 404, headers = {}, body = "" },
  }
  w = weather({ provider = Weather.MET, key = "", location = "37027" })
  w:configure({ provider = Weather.MET, key = "", location = "51.5, -0.12" })
  release()
  asked = {}
  w:ask()
  T.eq("a ZIP code answering late does not move the house", asked[1] and asked[1].url, MET .. "?lat=51.5&lon=-0.12")

  os.time = realTime
end

-- Tests reading the XML that Director, its agents and the devices answer with.
do
  local Xml = require("esphome.navigator.xml")

  T.section("Reading XML")
  local root =
    Xml.root('<reply><name>Den</name><empty/><zone id="7">Door</zone><mark id="8"/><id>1</id><id>2</id></reply>')
  T.eq("an element's text", Xml.text(root.name), "Den")
  T.eq("an empty element's is empty", Xml.text(root.empty), "")
  T.eq("one with attributes keeps its text", Xml.text(root.zone), "Door")
  T.eq("one with attributes and no text has an empty one", Xml.text(root.mark), "")
  T.eq("a repeated one gives the first's", Xml.text(root.id), "1")
  T.eq("there is none for an element not there", Xml.text(root.missing), nil)
  T.eq("a repeated element is a list", #Xml.list(root.id), 2)
  T.eq("a lone one is a list of one", #Xml.list(root.name), 1)
  T.eq("and one not there an empty list", #Xml.list(root.missing), 0)
  T.eq("a reply that holds only text is that text", Xml.root("<hidden>1</hidden>"), "1")
  T.eq("a reply that is not XML holds nothing", Xml.root("<reply><unclosed>"), nil)
  T.eq("nor does no reply", Xml.root(nil), nil)
end

T.finish()
