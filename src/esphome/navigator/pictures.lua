--- The pictures a panel can load for what it shows: an experience button's icon for the state it is in, a source's
--- own icon, the cover of what is playing. Each is an address the panel fetches: a file the controller serves for a
--- driver, or one on the web.

require("lib.utils")

local Devices = require("esphome.navigator.devices")

local Pictures = {}

--- A tile draws its picture at about this many pixels, so the nearest size a driver offers is the one named.
local SIZE = 70

--- The player draws the source's picture as its cover, at up to this many pixels.
Pictures.COVER = 150

--- The address a panel can fetch a picture from, for an address a driver gives.
--- @param address string|nil As a driver gives it: on the controller (`controller://`), or on the web.
--- @param secure? boolean Whether an https address is of use to the panel, as for a cover.
--- @return string|nil address Nil for one the panel cannot fetch.
function Pictures.address(address, secure)
  if IsEmpty(address) then
    return nil
  end
  local path = address:match("^controller://(.+)$")
  if path ~= nil then
    local host = tostring(C4:GetControllerNetworkAddress() or "")
    return not IsEmpty(host) and ("http://" .. host .. "/" .. path) or nil
  end
  if address:match("^http://") or (secure and address:match("^https://")) then
    return address
  end
  return nil
end

--- The elements of a list, a lone one as a list of one.
--- @param value any The element or elements, as ParseXml gives them.
--- @return any[] elements Empty where there are none.
local function each(value)
  if value == nil then
    return {}
  end
  return IsList(value) and value or { value }
end

--- What a device's driver says of itself, among its capabilities.
--- @param device integer The device.
--- @return table<string, any> capabilities Each element by its name; empty where it says nothing.
local function capabilitiesOf(device)
  local found = GetDeviceData(device, "capabilities")
  return type(found) == "table" and found or {}
end

--- The first element of a name among a driver's capabilities, or in one of its navigator display options.
--- @param capabilities table<string, any> The capabilities, as capabilitiesOf gives them.
--- @param name string The element's name.
--- @return any element Nil where there is none.
local function option(capabilities, name)
  if capabilities[name] ~= nil then
    return capabilities[name]
  end
  for _, entry in ipairs(each(capabilities.navigator_display_option)) do
    if type(entry) == "table" and entry[name] ~= nil then
      return entry[name]
    end
  end
  return nil
end

--- The icon nearest the size it is drawn at, of those a part of a driver's description lists: the smallest that is
--- large enough, else the largest there is.
--- @param block any The part that lists them, as ParseXml gives it.
--- @param wanted? integer The size it is drawn at; a tile's if not given.
--- @return string|nil address Where the panel fetches it; nil where there is none.
local function nearest(block, wanted)
  wanted = wanted or SIZE
  local best, bestWidth
  for _, icon in ipairs(each(type(block) == "table" and block.Icon or nil)) do
    local size = tonumber(type(icon) == "table" and Select(icon, "_attr", "width") or nil)
    local address = type(icon) == "table" and icon[1] or nil
    if
      size ~= nil
      and type(address) == "string"
      and (
        best == nil
        or (size >= wanted and (bestWidth < wanted or size < bestWidth))
        or (size < wanted and bestWidth < wanted and size > bestWidth)
      )
    then
      best, bestWidth = address, size
    end
  end
  return best
end

--- A device's own icon, or the one it lists for a state. A media service lists its icon with its screens, in its
--- driver's description rather than its own.
--- @param device integer The device.
--- @param state? string The state's name, as an experience button gives it.
--- @param size? integer The size it is drawn at; a tile's if not given.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.icon(device, state, size)
  local icons = option(capabilitiesOf(device), "display_icons")
  if icons ~= nil then
    local block = icons
    if not IsEmpty(state) then
      for _, entry in ipairs(each(type(icons) == "table" and icons.state or nil)) do
        if Select(entry, "_attr", "id") == state then
          block = entry
          break
        end
      end
    end
    return Pictures.address(nearest(block, size))
  end
  local driver = tointeger(C4:GetBoundProviderDevice(device, 5001))
  if driver == nil or driver == 0 then
    return nil
  end
  local screens, name = each(capabilitiesOf(driver).UI), nil
  for _, ui in ipairs(screens) do
    name = name or (type(ui) == "table" and type(ui.DeviceIcon) == "string" and ui.DeviceIcon or nil)
  end
  if name == nil then
    return nil
  end
  for _, ui in ipairs(screens) do
    for _, group in ipairs(each(Select(ui, "Icons", "IconGroup"))) do
      if Select(group, "_attr", "id") == name then
        return Pictures.address(nearest(group, size))
      end
    end
  end
  return nil
end

--- The picture an experience button shows now. Its state names one of the icons it lists, or gives an address
--- outright.
--- @param button integer The experience button.
--- @param icon string What its state gives as its icon.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.button(button, icon)
  if icon:match("^%a[%w+.-]*:") then
    return Pictures.address(icon)
  end
  return Pictures.icon(button, icon)
end

--- The theme the panel draws in, which picks the pictures for what devices give none of their own: the shaded ones
--- the controller serves on OS 3; the driver's own line pictures on X4.
local theme = "os3"

--- Draw the pictures of a theme.
--- @param id string A theme's id, as `os3`.
function Pictures.useTheme(id)
  theme = id
end

--- Where a controller serves its shaded pictures.
local CONTROL4 = "controller://driver/control4_neeo_remote/icons/"

--- The picture the theme draws: on OS 3 one the controller serves, by its path among them; on X4 one of the driver's own, by
--- its name. A copy of the driver installed under another file name serves its own under that name.
--- @param shaded string|nil As `main_menu/watch.png`.
--- @param line string|nil As `watch`.
--- @return string|nil address Nil where the theme has none.
local function pick(shaded, line)
  if theme == "os3" then
    return shaded ~= nil and Pictures.address(CONTROL4 .. shaded) or nil
  end
  if line == nil then
    return nil
  end
  local file = C4.GetDriverFileName and C4:GetDriverFileName() or nil
  local driver = type(file) == "string" and file:match("^(.-)%.c4z$") or "esphome_navigator"
  return Pictures.address("controller://driver/" .. driver .. "/x4/" .. line .. ".png")
end

--- The pictures Control4 keeps for a kind of source a driver names, in place of its own. The OS 3 theme shows them.
local SPECIAL = {
  ["listen_btnico_amfmtuner.png"] = true,
  ["listen_btnico_audiocd.png"] = true,
  ["listen_btnico_browse.png"] = true,
  ["listen_btnico_digitalaudio.png"] = true,
  ["listen_btnico_itunes.png"] = true,
  ["listen_btnico_nowplaying.png"] = true,
  ["listen_btnico_stations.png"] = true,
  ["listen_btnico_zones.png"] = true,
  ["watch_btnico_camera.png"] = true,
  ["watch_btnico_channels.png"] = true,
  ["watch_btnico_discchanger.png"] = true,
  ["watch_btnico_doccamera.png"] = true,
  ["watch_btnico_laptop.png"] = true,
  ["watch_btnico_mac.png"] = true,
  ["watch_btnico_microphone.png"] = true,
  ["watch_btnico_movies.png"] = true,
  ["watch_btnico_pc.png"] = true,
  ["watch_btnico_ps3.png"] = true,
  ["watch_btnico_ps_3.png"] = true,
  ["watch_btnico_teleconference.png"] = true,
  ["watch_btnico_umi.png"] = true,
  ["watch_btnico_vidswitcher.png"] = true,
  ["watch_btnico_wii.png"] = true,
  ["watch_btnico_xbox360.png"] = true,
  ["watch_btnico_xbox_360.png"] = true,
}

--- The driver's own picture for each kind of source Control4 keeps one for, by the proxy's name.
local SOURCES = {
  avswitch = "player",
  cable = "cable",
  cd = "cd",
  controller = "player",
  custom = "player",
  discchanger = "disc-changer",
  dvd = "disc",
  media_player = "media-player",
  media_service = "music",
  plasma = "tv",
  projector = "projector",
  receiver = "receiver",
  satellite = "satellite",
  tuner = "tuner",
  tunerXM = "xm-tuner",
  tv = "tv",
  vcr = "vcr",
  xmtuner = "xm-tuner",
}

--- The picture of one of a room's devices in a state, by its name, the same in both themes.
--- @param name string As `light-on`.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.device(name)
  return pick("favorites/" .. name .. ".png", name)
end

--- A light's picture, or a fan's.
--- @param on boolean Whether it is on.
--- @param fan? boolean Whether it is a fan.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.light(on, fan)
  return Pictures.device((fan and "fan-" or "light-") .. (on and "on" or "off"))
end

--- A scene's picture.
--- @param on boolean Whether the scene is active.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.scene(on)
  return Pictures.device(on and "scene-on" or "scene-off")
end

--- The name of a shade's picture: open, closed, part way, or unknown when it says nothing of where it is.
--- @param info ShadeInfo The shade, as Shades.read gives it.
--- @return string name The picture's name.
local function shadeName(info)
  if info.open and not info.closed then
    return "shades_open"
  elseif info.closed and not info.open then
    return "shades_closed"
  elseif info.level == nil or (info.open and info.closed) then
    return "shades_unknown"
  end
  return "shades_partial"
end

--- A shade's picture.
--- @param info ShadeInfo The shade, as Shades.read gives it.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.shade(info)
  return Pictures.device(shadeName(info))
end

--- The Shades group's picture: part way, or lit, while any of the room's shades is open, else closed.
--- @param shades ShadeInfo[] The room's shades, as Shades.read gives them.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.shades(shades)
  for _, info in ipairs(shades) do
    if shadeName(info) ~= "shades_closed" then
      return pick("favorites/shades_partial.png", "shades-on")
    end
  end
  return pick("favorites/shades_closed.png", "shades")
end

--- A source's picture: a media service's own, else the one its driver gives for the connection it is on, else any
--- its driver gives, else on OS 3 Control4's for the kind of source its driver names, else the theme's for the kind of
--- device.
--- @param source integer The source.
--- @param size? integer The size it is drawn at; a tile's if not given.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.source(source, size)
  local capabilities = capabilitiesOf(source)
  local binding = tointeger(C4:GetBoundProviderBinding(source, 5001))
  if binding ~= nil then
    for _, entry in ipairs(each(capabilities.navigator_display_option)) do
      if tointeger(Select(entry, "_attr", "proxybindingid")) == binding and Select(entry, "display_icons") ~= nil then
        local found = Pictures.address(nearest(entry.display_icons, size))
        if found ~= nil then
          return found
        end
        break
      end
    end
  end
  local given = Pictures.icon(source, nil, size)
  if given ~= nil then
    return given
  end
  local special = option(capabilities, "display_icon")
  special = type(special) == "string" and special or nil
  local named = special ~= nil and SPECIAL[special] and pick("special_case/" .. special, nil) or nil
  if named ~= nil then
    return named
  end
  local proxy = Devices.proxy(source)
  return pick(SOURCES[proxy] and ("device/" .. proxy .. ".png"), SOURCES[proxy])
end

--- The picture for the panel's settings.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.settings()
  return pick("main_menu/settings.png", "settings")
end

--- The picture for a room in a list of rooms.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.room()
  return pick("main_menu/room.png", "room")
end

--- Control4's picture for each of a room's groups: lit while the group has something on, where it has one.
local SHADED_GROUPS = {
  watch = { on = "watch.png", off = "watch_off.png" },
  listen = { on = "listen.png", off = "listen_off.png" },
  lights = { on = "lighting.png", off = "lighting_off.png" },
  comfort = { off = "comfort_off.png" },
  security = { off = "security_off.png" },
  sensors = { off = "LocksAndSensors.png" },
}

--- The driver's own picture for each, lit the same way.
local GROUPS = {
  watch = { on = "watch-on", off = "watch" },
  listen = { on = "listen-on", off = "listen" },
  lights = { on = "lighting-on", off = "lighting" },
  comfort = { off = "comfort" },
  security = { off = "security" },
  sensors = { off = "sensors" },
}

--- The picture for one of a room's groups.
--- @param group string As `watch`.
--- @param on? boolean Whether the group has something on.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.group(group, on)
  local shaded, line = SHADED_GROUPS[group], GROUPS[group]
  if line == nil then
    return nil
  end
  return pick("main_menu/" .. ((on and shaded.on) or shaded.off), (on and line.on) or line.off)
end

--- The driver's own picture for each state of a security area; armed and in alarm go by how.
local PARTITIONS = {
  DISARMED_READY = "security-ready",
  DISARMED_NOT_READY = "security-ready",
  EXIT_DELAY = "security-ready",
  ENTRY_DELAY = "security-armed",
  CONFIRMATION_REQUIRED = "security-armed",
}

--- A security area's picture for what it is doing. OS 3 shows the Security group's.
--- @param state string As the partition gives it, as `DISARMED_READY`.
--- @param armedType string How it is armed, as `Away`.
--- @param alarmType string What it is in alarm for, as `Panic`.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.partition(state, armedType, alarmType)
  local name = PARTITIONS[state] or "security-offline"
  if state == "ARMED" then
    name = (armedType == "Home" and "security-home") or (armedType == "Away" and "security-away") or "security-armed"
  elseif state == "ALARM" then
    name = alarmType == "Panic" and "security-panic" or "security-alarm"
  end
  return pick("main_menu/" .. SHADED_GROUPS.security.off, name)
end

--- The X4 theme's dial for each of the OS 3 theme's: its mode's color, dim while it waits. Both have room in the middle for
--- the temperature.
local DIALS = {
  ["off-inactive"] = "dial-off",
  ["heat-active"] = "dial-heat",
  ["heat-inactive"] = "dial-heat-idle",
  ["cool-active"] = "dial-cool",
  ["cool-inactive"] = "dial-cool-idle",
  ["auto-heating"] = "dial-heat",
  ["auto-cooling"] = "dial-cool",
  ["auto-inactive"] = "dial-auto-idle",
  ["auto-active"] = "dial-auto",
}

--- A thermostat's dial: its ring in its mode's colors, bright while it heats or cools and dim while it waits.
--- @param dial ThermostatDial The thermostat's dial, as Comfort.dial gives it.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.thermostat(dial)
  local mode, state = dial.mode:lower(), dial.state:lower()
  local idle = state == "" or state:find("off") ~= nil or state:find("idle") ~= nil
  local name = "off-inactive"
  if not dial.connected or mode:find("off") then
    name = "off-inactive"
  elseif mode:find("heat") then
    name = state:find("heat") and "heat-active" or "heat-inactive"
  elseif mode:find("cool") then
    name = state:find("cool") and "cool-active" or "cool-inactive"
  elseif mode:find("auto") then
    name = state:find("heat") and "auto-heating"
      or state:find("cool") and "auto-cooling"
      or idle and "auto-inactive"
      or "auto-active"
  end
  return pick("favorites/overlay-thermostat-" .. name .. ".png", DIALS[name])
end

--- The X4 theme's picture for a thermostat's mode button: its mode, lit while it heats or cools in it, and a plain
--- ring for any mode but heat, cool and auto. OS 3 draws the panel's own icon.
--- @param info ThermostatInfo The thermostat, as Comfort.read gives it.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.thermostatMode(info)
  local mode, state = info.mode:upper(), info.state:upper()
  local heating, cooling = state:find("HEAT", 1, true) ~= nil, state:find("COOL", 1, true) ~= nil
  local name = "off"
  if not info.connected then
    name = "off"
  elseif mode == "AUTO" then
    name = heating and "auto-heat" or cooling and "auto-cool" or "auto-idle"
  elseif mode == "COOL" then
    name = cooling and "cool" or "cool-idle"
  elseif mode == "HEAT" or mode:match("^E.*%sHEAT$") then
    name = heating and "heat" or "heat-idle"
  end
  return pick(nil, "thermostat-" .. name)
end

--- The X4 theme's picture for a thermostat's fan button. Auto and circulate are dimmed while the fan stands; the fan's
--- speeds are drawn as one.
--- @param info ThermostatInfo The thermostat, as Comfort.read gives it.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.thermostatFan(info)
  local mode, fan = info.fanMode:lower(), info.fanState:lower()
  local idle = fan == "" or fan == "off"
  local name = "fan-idle"
  if mode == "circulate" then
    name = idle and "fan-circulate-idle" or "fan-circulate"
  elseif mode == "auto" then
    name = idle and "fan-idle" or "fan"
  elseif mode == "on" or mode == "low" or mode == "medium" or mode == "high" then
    name = "fan"
  end
  return pick(nil, "thermostat-" .. name)
end

--- The pictures of the holds a thermostat names; any other is drawn as no hold.
local HOLDS = {
  ["2 hours"] = "hold",
  ["until next"] = "hold-next",
  ["next event"] = "hold-next",
  ["hold until"] = "hold-next",
  vacation = "hold-next",
  permanent = "hold-permanent",
}

--- The X4 theme's picture for a thermostat's hold button.
--- @param hold string The hold, as the thermostat names it.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.thermostatHold(hold)
  return pick(nil, "thermostat-" .. (HOLDS[hold:lower()] or "off"))
end

--- The X4 theme's picture for a thermostat's humidity mode button: a drop for humidifying, dehumidifying or both, lit
--- while it runs.
--- @param info ThermostatInfo The thermostat, as Comfort.read gives it.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.thermostatHumidity(info)
  local mode, state = info.humidityMode:upper(), info.humidityState:upper()
  local dehumidifying = state:find("DEHUMIDIFY", 1, true) ~= nil
  local humidifying = not dehumidifying and state:find("HUMIDIFY", 1, true) ~= nil
  local name = "off"
  if not info.connected then
    name = "off"
  elseif mode:find("AUTO", 1, true) then
    name = humidifying and "humidify-auto" or dehumidifying and "dehumidify-auto" or "humidity-auto"
  elseif mode:find("DEHUMIDIFY", 1, true) then
    name = "dehumidify"
  elseif mode:find("HUMIDIFY", 1, true) then
    name = humidifying and "humidify" or "humidify-idle"
  end
  return pick(nil, "thermostat-" .. name)
end

--- The X4 theme's picture for a thermostat's preset button: lit while one of its presets is in use.
--- @param info ThermostatInfo The thermostat, as Comfort.read gives it.
--- @return string|nil address Where the panel fetches it; nil where there is none.
function Pictures.thermostatPreset(info)
  for _, preset in ipairs(info.presets) do
    if preset == info.preset then
      return pick(nil, "thermostat-preset")
    end
  end
  return pick(nil, "thermostat-off")
end

return Pictures
