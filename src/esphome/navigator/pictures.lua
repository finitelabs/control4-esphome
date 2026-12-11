--- The pictures a panel can load for what it shows: an experience button's icon for the state it is in, a source's
--- own icon, the cover of what is playing. Each is an address the panel fetches: a file the controller serves for a
--- driver, or one on the web.

require("lib.utils")

local Pictures = {}

--- A tile draws its picture at about this many pixels, so the nearest size a driver offers is the one named.
local SIZE = 70

--- The player draws the source's picture as its cover, at up to this many pixels.
Pictures.COVER = 150

--- The address a panel can fetch a picture from, for an address a driver gives.
--- @param address string|nil As a driver gives it: on the controller (`controller://`), or on the web.
--- @param secure? boolean Whether an https address is of use to the panel, as for a cover.
--- @return string|nil
function Pictures.address(address, secure)
  if address == nil or address == "" then
    return nil
  end
  local path = address:match("^controller://(.+)$")
  if path ~= nil then
    local host = tostring(C4:GetControllerNetworkAddress() or "")
    return host ~= "" and ("http://" .. host .. "/" .. path) or nil
  end
  if address:match("^http://") or (secure and address:match("^https://")) then
    return address
  end
  return nil
end

--- The icon nearest the size it is drawn at, of those a part of a driver's description lists: the smallest that is
--- large enough, else the largest there is.
--- @param block string
--- @param wanted? integer The size it is drawn at; a tile's if not given.
--- @return string|nil address
local function nearest(block, wanted)
  wanted = wanted or SIZE
  local best, bestWidth
  for width, address in block:gmatch('<Icon[^>]-width="(%d+)"[^>]*>%s*([^<]-)%s*</Icon>') do
    local size = tonumber(width)
    if
      best == nil
      or (size >= wanted and (bestWidth < wanted or size < bestWidth))
      or (size < wanted and bestWidth < wanted and size > bestWidth)
    then
      best, bestWidth = XMLDecode(address), size
    end
  end
  return best
end

--- A device's own icon, or the one it lists for a state. A media service lists its icon with its screens, in its
--- driver's description rather than its own.
--- @param device integer
--- @param state? string The state's name, as an experience button gives it.
--- @param size? integer The size it is drawn at; a tile's if not given.
--- @return string|nil address
function Pictures.icon(device, state, size)
  local capabilities = tostring(C4:GetDeviceData(device, "capabilities") or "")
  local icons = capabilities:match("<display_icons>(.-)</display_icons>")
  if icons ~= nil then
    local block
    if state ~= nil and state ~= "" then
      for id, body in icons:gmatch('<state id="([^"]*)">(.-)</state>') do
        if XMLDecode(id) == state then
          block = body
          break
        end
      end
    end
    return Pictures.address(nearest(block or (icons:gsub("<state.-</state>", "")), size))
  end
  local driver = tointeger(C4:GetBoundProviderDevice(device, 5001))
  if driver == nil or driver == 0 then
    return nil
  end
  local screens = tostring(C4:GetDeviceData(driver, "capabilities") or "")
  local name = screens:match("<DeviceIcon>([^<]*)</DeviceIcon>")
  if name == nil then
    return nil
  end
  for id, body in screens:gmatch('<IconGroup id="([^"]*)">(.-)</IconGroup>') do
    if id == name then
      return Pictures.address(nearest(body, size))
    end
  end
  return nil
end

--- The picture an experience button shows now. Its state names one of the icons it lists, or gives an address
--- outright.
--- @param button integer
--- @param icon string What its state gives as its icon.
--- @return string|nil address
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
--- @return string|nil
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

--- The picture of one of a room's devices in a state, by its name among Control4's, which the driver's own share.
--- @param name string As `light-on`.
--- @return string|nil address
function Pictures.device(name)
  return pick("favorites/" .. name .. ".png", name)
end

--- A light's picture, or a fan's.
--- @param on boolean
--- @param fan? boolean
--- @return string|nil address
function Pictures.light(on, fan)
  return Pictures.device((fan and "fan-" or "light-") .. (on and "on" or "off"))
end

--- A scene's picture.
--- @param on boolean Whether the scene is active.
--- @return string|nil address
function Pictures.scene(on)
  return Pictures.device(on and "scene-on" or "scene-off")
end

--- The name of a shade's picture: open, closed, part way, or unknown when it says nothing of where it is.
--- @param info ShadeInfo
--- @return string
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
--- @param info ShadeInfo
--- @return string|nil address
function Pictures.shade(info)
  return Pictures.device(shadeName(info))
end

--- The Shades group's picture: part way, or lit, while any of the room's shades is open, else closed.
--- @param shades ShadeInfo[]
--- @return string|nil address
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
--- @param source integer
--- @param size? integer The size it is drawn at; a tile's if not given.
--- @return string|nil address
function Pictures.source(source, size)
  local capabilities = tostring(C4:GetDeviceData(source, "capabilities") or "")
  local binding = tointeger(C4:GetBoundProviderBinding(source, 5001))
  if binding ~= nil then
    local icons = capabilities:match(
      '<navigator_display_option[^>]-proxybindingid="' .. binding .. '"[^>]*>.-<display_icons>(.-)</display_icons>'
    )
    local found = icons ~= nil and Pictures.address(nearest((icons:gsub("<state.-</state>", "")), size)) or nil
    if found ~= nil then
      return found
    end
  end
  local given = Pictures.icon(source, nil, size)
  if given ~= nil then
    return given
  end
  local special = capabilities:match("<display_icon>%s*([^<]-)%s*</display_icon>")
  local named = special ~= nil and SPECIAL[special] and pick("special_case/" .. special, nil) or nil
  if named ~= nil then
    return named
  end
  local proxy = tostring(C4:GetDeviceData(source, "proxy") or "")
  return pick(SOURCES[proxy] and ("device/" .. proxy .. ".png"), SOURCES[proxy])
end

--- The picture for the panel's settings.
--- @return string|nil address
function Pictures.settings()
  return pick("main_menu/settings.png", "settings")
end

--- The picture for a room in a list of rooms.
--- @return string|nil address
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
--- @param group string
--- @param on? boolean Whether the group has something on.
--- @return string|nil address
function Pictures.group(group, on)
  local shaded, line = SHADED_GROUPS[group], GROUPS[group]
  if line == nil then
    return nil
  end
  return pick("main_menu/" .. ((on and shaded.on) or shaded.off), (on and line.on) or line.off)
end

--- The driver's own dial for each of Control4's: its mode's color, dim while it waits. Both have room in the middle for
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
--- @param dial ThermostatDial
--- @return string|nil address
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

return Pictures
