--- Makes an ESPHome panel a room's remote. Each screen the panel shows is a page of rows built here, from the room's
--- own lists and its devices' variables, and what the panel sends back when a row is touched is carried out here.
---
--- The panel imports one attribute, `page`: the page on top of the stack, as JSON. It calls `select` and `open` with
--- a row's id, `set` with an id and a value, `back`, `home`, `media` with a media player command, `key`, and `button`
--- with one of the source's own buttons.
---
---   page  { id, kind = "grid"|"list"|"player", title, rows = { row, ... } }
---   row   { id, kind = "nav"|"action"|"toggle"|"slider"|"stepper"|"value"|"header"|"pill", icon, label, sub,
---           text, on, more, value, min, max, level }
---
--- A grid or list page carries `now` while the room has something on, and the home page `menu`, for the button
--- that opens the room's menu. A player page carries `state`, `media`, `volume`, `muted` and `can`, the controls the
--- source offers, with `keys` and `buttons` for the remote of one that is watched.
---
--- The home page is the room's favorites; the menu lists every group the room has. In the X4 theme the home page
--- leads with the room's groups as pills, and a light or shade that can be set to a level carries it, for a slider in
--- its row.
---
--- Every page carries `saver`, for the screen saver the panel shows when it is left alone: how long that takes, the
--- project's clock and time zone, the weather, and what the room is playing.

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("drivers-common-public.global.url")
local JSON = require("JSON")
local log = require("lib.logging")
local Chips = require("esphome.navigator.chips")
local Comfort = require("esphome.navigator.comfort")
local Devices = require("esphome.navigator.devices")
local Extras = require("esphome.navigator.extras")
local Favorites = require("esphome.navigator.favorites")
local MediaBrowser = require("esphome.navigator.media_browser")
local Pictures = require("esphome.navigator.pictures")
local Schedule = require("esphome.navigator.schedule")
local Security = require("esphome.navigator.security")
local Sensors = require("esphome.navigator.sensors")
local Shades = require("esphome.navigator.shades")

--- @class NavigatorRow
--- @field id? string
--- @field kind "nav"|"action"|"toggle"|"slider"|"stepper"|"value"|"header"|"pill"
--- @field icon? string
--- @field image? string The address of a picture to draw in place of the icon.
--- @field badge? string A few characters drawn in the middle of the picture.
--- @field label string
--- @field sub? string
--- @field text? string
--- @field on? boolean
--- @field color? string The color its icon is drawn in while on, as `#RRGGBB`, in place of the accent.
--- @field swatch? string A color its icon is always drawn in, as `#RRGGBB`, to show that color.
--- @field more? boolean
--- @field value? number
--- @field min? number
--- @field max? number
--- @field level? number Where a light or shade is, between `min` and `max`, for one it can be set to.
--- @field step? number The steps a thermostat's setpoint is set in.
--- @field ring? string[] The colors a thermostat dial's ring runs through, as `#RRGGBB`.
--- @field sweep? boolean Whether the ring's colors sweep clockwise from its bottom, rather than run top to bottom.
--- @field action? string What a pill's icon selects: its chip's action, which turns the room or its lights off, or
---   arms its security panel.
--- @field confirm? string The question the panel asks before the action.
--- @field yes? string The word of the button that goes ahead.
--- @field choices? NavigatorChoice[] The answers the question offers in place of that button, each selected by its id.

--- @class NavigatorChoice
--- @field id string
--- @field label string

--- @class NavigatorCode A code the panel asks for over every view, which it gives back with the `code` action.
--- @field id string
--- @field title string What the code is for.
--- @field yes string The word of the button that sends it.

--- @class NavigatorBypass The open zones a security panel would not arm with, which the panel shows over every view
--- and answers with the `bypass` action: `yes` to arm past them, none to give the arm up.
--- @field id string
--- @field title string
--- @field zones { label: string, text: string }[]
--- @field none string What it says once no zone is open.
--- @field yes string The word of the button that arms past them.

--- @class NavigatorNow
--- @field state string
--- @field title string What is playing, or the source's name while the room's media names nothing.
--- @field source string
--- @field artist? string
--- @field album? string
--- @field image? string The picture of the source that is on.
--- @field art? string The cover of what is playing, where the room's media names one.

--- @class NavigatorPage
--- @field id string
--- @field kind "grid"|"list"|"player"|"calibrate" A calibration is drawn by the panel itself.
--- @field title string
--- @field rows? NavigatorRow[]
--- @field now? NavigatorNow
--- @field menu? boolean Whether the page offers the room's menu.
--- @field rooms? boolean Whether the title can be touched to move the panel to another room.
--- @field wallpaper? string The address of the room's wallpaper, which its home page is drawn on in the X4 theme.
--- @field clock? boolean False where the home page leaves out the date and time.
--- @field strip? NavigatorStripItem[] What sits in a strip under the page's title: tabs, a scope, a filter.
--- @field state? string
--- @field media? { title: string, artist: string, album: string, art?: string, icon?: string }
--- @field volume? integer
--- @field muted? boolean
--- @field can? string[]
--- @field keys? string[] The keys of the source's key pad: `pad`, `back`, `menu`, `info`, `guide`, `channels`.
--- @field buttons? NavigatorButton[] The source's own buttons, beside its key pad.
--- @field accent string The color the panel marks what is on with, as `#RRGGBB`.
--- @field theme "os3"|"x4" The look the panel draws in: the OS 3 theme or the X4 theme.
--- @field rotation integer How far the panel turns its screen clockwise, in degrees: 0, 90, 180 or 270.
--- @field return_after? integer Seconds the panel is left untouched before it asks to go back to its own room.
--- @field saver? NavigatorSaver
--- @field code? NavigatorCode
--- @field bypass? NavigatorBypass

--- @class NavigatorButton
--- @field id string
--- @field label string

--- @class NavigatorSaver
--- @field after integer Seconds the panel is left alone before it shows the screen saver: 0 for never.
--- @field clock24? boolean Whether the project's clock counts 24 hours.
--- @field offset? integer The project's time zone, as seconds ahead of UTC.
--- @field weather? WeatherReading
--- @field playing? NavigatorNow

--- @class NavigatorSettings What was chosen on the panel. A setting not chosen yet takes its default.
--- @field theme? string One of `Navigator.THEMES`.
--- @field accent? string The name of the color the panel marks what is on with. None: the theme's own.
--- @field tileStatus? boolean Whether tiles show their status under their names.
--- @field clock? boolean Whether the home page shows the date and time.
--- @field roomWallpapers? boolean Whether the list of rooms shows each room's wallpaper.
--- @field saver? "off"|"clock"|"weather" What the screen saver shows.
--- @field saverAfter? integer Seconds the panel is left alone before it shows the screen saver.
--- @field rotation? integer How far the screen is turned clockwise, in degrees.
--- @field returnAfter? integer Seconds a panel moved to another room is left untouched before it goes back to its own;
--- 0 for never.

--- @class NavigatorDraft A schedule event or slot as it is being set, before it is sent.
--- @field thermostat integer
--- @field weekday integer
--- @field hour integer
--- @field minute integer
--- @field new boolean Whether it is added rather than changed.
--- @field event? ScheduleEvent The event as it was, for a change.
--- @field preset? string
--- @field slot? ScheduleSlot The slot as it was.
--- @field heat? number In the thermostat's scale.
--- @field cool? number In the thermostat's scale.

--- @class NavigatorStripItem
--- @field id string
--- @field label? string
--- @field icon? string
--- @field on? boolean
--- @field side? "left"|"right"

--- @class NavigatorScene
--- @field id integer
--- @field name string

--- @class NavigatorStart
--- @field name string
--- @field deadline integer

--- @class NavigatorBuilding
--- @field id integer
--- @field name string
--- @field floors integer How many of its floors have a room to list.

--- @class NavigatorPlace
--- @field room integer
--- @field floor string The name of the floor it is on.
--- @field building integer The building it is in, or 0 in a project with none.

--- @class NavigatorPlaces
--- @field rooms NavigatorPlace[] The rooms to list, in the project's order.
--- @field buildings NavigatorBuilding[] The buildings with a room to list, in the project's order.
--- @field of table<integer, integer> The building each of the project's rooms is in, hidden ones too.

--- @class NavigatorSecuring An arm or disarm under way.
--- @field panel integer The partition.
--- @field type? string The way it arms.
--- @field disarm boolean Whether it is a disarm.
--- @field coded boolean Whether a code was sent.
--- @field at integer When it was last sent, in seconds.
--- @field code? string The code kept for an arm past open zones.

--- @class Navigator
--- @field publish fun(attribute: string, state: string) Gives the device one attribute's state.
--- @field media RoomMedia The room's media, shared with the media player the driver also offers.
--- @field browser MediaBrowser Browses the media service that is open, if one is.
--- @field room integer|nil
--- @field building integer|nil The building picked from the list of buildings, whose rooms the list of rooms shows.
--- @field returnAfter integer|nil How long, in seconds, the panel may be left untouched before it asks to go back to
--- its own room; nil while it is not to.
--- @field returned fun()|nil What takes the panel back to its own room when it asks.
--- @field stack string[] The pages opened, the one shown last.
--- @field shown boolean Whether the device imports the page.
--- @field sent string|nil The page last given to the device.
--- @field needed table<string, integer[]> The variables the page being built shows.
--- @field watched table<string, integer[]> The variables listened to.
--- @field neededEvents table<string, integer[]> The events of other devices the page being built follows.
--- @field watchedEvents table<string, integer[]> The events listened to.
--- @field neededAgents table<integer, boolean> The agents the page being built follows: the Identity agent for the
---   room's favorites and wallpaper, and the Home Screen agent for its chips.
--- @field watchedAgents table<integer, boolean> The agents listened to.
--- @field poll integer|nil How often to build the page again, in milliseconds, for what no variable tells.
--- @field lists table<string, any> The room's lists, kept until the next page is opened.
--- @field pending table<string, number> Setpoints stepped on the panel and not yet reported by the thermostat.
--- @field days table<integer, integer> The weekday each thermostat's schedule is open on.
--- @field draft NavigatorDraft|nil The schedule event or slot being set on the panel.
--- @field copyTo table<integer, boolean> The weekdays a day's schedule is about to be copied to.
--- @field extraList string|nil The id of the thermostat extra whose list is open.
--- @field starting NavigatorStart|nil A source that was just picked and has not turned the room on yet.
--- @field touched integer When the panel last sent anything, in seconds.
--- @field scope "room"|"all" Whether lights and shades are listed for this room or for every room of its building.
--- @field only boolean Whether lights and shades are listed only while they are on or open.
--- @field offsets table<string, integer> How far into a long page the panel has paged, by page.
--- @field locked boolean Whether the panel stays in its own room, with no list of rooms to move to.
--- @field moved fun(room: integer)|nil Moves the panel to a room picked on it.
--- @field settings NavigatorSettings What was chosen on the panel.
--- @field defaultTheme string The theme the panel draws in until one is chosen on it.
--- @field settingsChanged fun(settings: NavigatorSettings, name: string)|nil Keeps what was chosen on the panel.
--- @field weather Weather|nil Where the screen saver's weather comes from, while it comes from somewhere.
--- @field cues integer How many cues programming has given the panel.
--- @field securing NavigatorSecuring|nil The arm or disarm under way.
--- @field codeAsk NavigatorCode|nil The code the panel asks for.
--- @field bypassAsk { id: string }|nil The open zones shown.
--- @field asks integer Counts the asks, for their ids.
local Navigator = {}
Navigator.__index = Navigator

Navigator.ATTRIBUTE = "page"

--- What programming tells the panel beside the page: a cue's name and a count, so that the same cue given twice still
--- changes it.
Navigator.CUE = "cue"

--- The pages programming's Open Page command opens, by the names it lists.
--- @type table<string, string>
Navigator.PAGES = {
  Watch = "watch",
  Listen = "listen",
  Lighting = "lights",
  Shades = "shades",
  Comfort = "comfort",
  Security = "security",
}

--- A page holds no more rows than this. A longer one is given a part at a time.
local MAX_ROWS = 60
local PAGE_ROWS = MAX_ROWS - 2

--- The looks the panel can take, by the names it lists them under: each one's id on the panel, and the color it
--- marks what is on with.
--- @type table<string, { id: string, accent: string }>
Navigator.THEMES = {
  ["OS 3"] = { id = "os3", accent = "#00B4FF" },
  X4 = { id = "x4", accent = "#FFFFFF" },
}
--- The themes in the order the panel lists them.
local THEME_ORDER = { "OS 3", "X4" }
--- The colors the panel can mark what is on with in place of its theme's, in the order it lists them.
local ACCENTS = {
  { name = "Blue", color = "#00B4FF" },
  { name = "Green", color = "#34C759" },
  { name = "Yellow", color = "#FFCC00" },
  { name = "Orange", color = "#FF9500" },
  { name = "Red", color = "#FF3B30" },
  { name = "Purple", color = "#AF52DE" },
  { name = "White", color = "#FFFFFF" },
}
--- A thermostat's setpoint colors: heat's orange, cool's blue, humidify's cyan and dehumidify's yellow. A single
--- setpoint is white.
local SETPOINT_COLORS = { heat = "#F59123", cool = "#00CEF0", humidify = "#56FDFF", dehumidify = "#FFDA64" }
--- The tabs of a thermostat's page, by the first word of their ids.
local COMFORT_TABS = { thermostat = true, humidity = true, schedule = true, extras = true }
--- The rows of a thermostat's schedule pages a touch acts on, by the first word of their ids.
local SCHEDULE_ROWS = {
  day = true,
  event = true,
  slot = true,
  add = true,
  copy = true,
  eventpreset = true,
  pickpreset = true,
  pickslot = true,
  save = true,
  remove = true,
  copyday = true,
  copyrun = true,
}
--- The rows of a thermostat's extras a touch acts on.
local EXTRA_ROWS = { scale = true, scalepick = true, extra = true, extrapick = true }
--- What the steppers of an event or slot being set step.
local DRAFT_STEPS = { hour = true, minute = true, slotheat = true, slotcool = true }
--- The colors a schedule's setpoints are written in.
local SCHEDULE_COLORS = { heat = "#FF8800", cool = "#00CEFF" }
--- The thermostat variable that holds the slots of a schedule without presets.
local SCHEDULE_VARIABLE = 1113
--- The minutes a schedule's time is set in.
local MINUTE_STEP = 5
-- The colors of a thermostat dial's ring, by what its mode does: heat's and cool's top to bottom, the rest swept
-- clockwise from the bottom. "waiting" is a thermostat that could heat or cool and does neither.
local RINGS = {
  heat = { colors = { "#F59123", "#F59123", "#F84001" } },
  cool = { colors = { "#0097FF", "#00CEF0" } },
  waiting = { colors = { "#1A9BFB", "#23CDEE", "#FF8C00", "#F84302" }, sweep = true },
  humidity = { colors = { "#FFD760", "#00E1F1" }, sweep = true },
  humidify = { colors = { "#E1F983", "#00E1F1" }, sweep = true },
  dehumidify = { colors = { "#FFD760", "#E1F983" }, sweep = true },
}
--- The icon of each round button on a thermostat's page.
local CHOICE_ICONS = { fans = "fan", holds = "pause", presets = "tune", humiditymodes = "water" }
--- The X4 theme's picture of each round button on a thermostat's page, by what it is for.
--- @type table<string, fun(info: ThermostatInfo): string|nil>
local PICTURED = {
  modes = Pictures.thermostatMode,
  fans = Pictures.thermostatFan,
  holds = function(info)
    return Pictures.thermostatHold(info.holdMode)
  end,
  presets = Pictures.thermostatPreset,
  humiditymodes = Pictures.thermostatHumidity,
}
--- What the panel shows between a thermostat's choices and its mode: an icon for the mode it is in.
--- @param mode string The thermostat's mode.
--- @return string icon The icon's name.
local function modeIcon(mode)
  mode = mode:lower()
  if mode:find("off", 1, true) then
    return "power"
  end
  return mode:find("heat", 1, true) and "heat" or mode:find("cool", 1, true) and "cool" or "thermostat"
end
--- What the screen saver can show, in the order the panel lists it.
local SAVERS = {
  { id = "off", name = "Off" },
  { id = "clock", name = "Clock" },
  { id = "weather", name = "Clock and Weather" },
}
--- How long the panel can be left alone before the screen saver shows, in seconds, in the order the panel lists it.
local SAVER_AFTER = { 60, 120, 300, 600 }
local DEFAULT_SAVER_AFTER = 120
--- How far the screen can be turned clockwise, in degrees, in the order the panel lists them.
local ROTATIONS = { 0, 90, 180, 270 }
--- How long a panel moved to another room can be left untouched before it goes back to its own, in seconds, in the
--- order the panel lists them; 0 never.
local RETURN_AFTER = { 0, 60, 300, 900, 3600 }
--- Changes within this many milliseconds reach the device as one page.
local PUSH_DELAY_MS = 40
--- How long a security panel's answer to an arm is waited for, in seconds.
local ARM_WAIT_S = 30
--- A scene's state and an experience button's words are in no variable, so a page that shows them asks again:
--- often just after a touch, while the loads move, then less often, and rarely once the page has been left alone.
--- Seconds since the last touch, then milliseconds between asks.
local POLLS = { { 8, ONE_SECOND }, { 45, 3 * ONE_SECOND } }
--- Milliseconds between asks once the page has been left alone.
local POLL_IDLE_MS = 30 * ONE_SECOND
--- How long a source may take to turn the room on before the player gives up on it, in seconds.
local START_GRACE_S = 15
--- How often the player looks again while a source turns the room on, in milliseconds.
local STARTING_POLL_MS = 2 * ONE_SECOND
--- Setpoint steps this many milliseconds apart or closer are sent as one.
local SETPOINT_DELAY_MS = 1200
--- How long a stepped setpoint is shown before the thermostat's own is shown again, in milliseconds.
local SETPOINT_HOLD_MS = 5 * ONE_SECOND

local PUSH_TIMER, POLL_TIMER = "NavigatorPush", "NavigatorPoll"
local SETPOINT_TIMER, SETPOINT_HOLD_TIMER = "NavigatorSetpoint", "NavigatorSetpointHold"
--- The project's clock may change its time zone's offset, at a change of daylight saving: the page is looked at again
--- this often for it.
local SAVER_TIMER, SAVER_CHECK_MS = "NavigatorSaver", 15 * ONE_MINUTE

local ADVANCED_LIGHTING = "control4_agent_adv_lighting.c4i"

local LIGHT = { STATE = 1000, LEVEL = 1001, HUE = 1203, SATURATION = 1204, DYNAMIC_CAPABILITIES = 6661 }

--- The room's connection to the thermostat whose temperature it shows.
local ROOM_TEMPERATURE = 12

--- The room command each remote key sends. A key that is one of the source's own buttons sends that button's command
--- to the source instead.
local KEYS = {
  up = "UP",
  down = "DOWN",
  left = "LEFT",
  right = "RIGHT",
  ok = "ENTER",
  back = "CANCEL",
  menu = "MENU",
  channel_up = "PULSE_CH_UP",
  channel_down = "PULSE_CH_DOWN",
  rewind = "SCAN_REV",
  forward = "SCAN_FWD",
}

--- The key a source's own button is drawn as, by the button's id.
local BUTTON_KEYS = { MENU = "menu", CANCEL = "back", INFO = "info", GUIDE = "guide" }

--- The most of a source's own buttons a panel is given: as many as the sides of its key pad hold.
local MAX_BUTTONS = 6

--- A room's groups, in the order the menu lists them.
local GROUPS = { "watch", "listen", "lights", "shades", "comfort", "security" }
--- The pages of Lighting, Shades, Comfort and Security, by the start of their ids, which keep the screen for their
--- devices rather than show what is on. A thermostat's choices are among them too.
local DEVICE_PAGES = {
  lights = true,
  light = true,
  scenes = true,
  shades = true,
  shade = true,
  comfort = true,
  thermostat = true,
  humidity = true,
  schedule = true,
  event = true,
  eventpresets = true,
  slots = true,
  copy = true,
  extras = true,
  extralist = true,
  scales = true,
  security = true,
  sensors = true,
}
--- The pages a row on the home page or in the menu opens.
local SECTIONS = {
  menu = true,
  watch = true,
  listen = true,
  lights = true,
  scenes = true,
  comfort = true,
  shades = true,
  security = true,
  sensors = true,
}

--- The menus of a room an experience button can be listed in, and the room's list each is read from.
local BUTTON_MENUS = { watch = "WATCH", listen = "LISTEN", comfort = "COMFORT", security = "SECURITY" }

--- One of a device's variables, as text.
--- @param device integer The device.
--- @param id integer The variable's id.
--- @return string value Its value, or "" where it has none.
local function variable(device, id)
  local value = C4:GetDeviceVariable(device, id)
  return value ~= nil and tostring(value) or ""
end

--- Whether the project's clock counts 24 hours.
--- @return boolean clock24 True for a 24-hour clock.
local function clock24()
  return tostring(C4:GetProjectProperty("Use24HourClock") or ""):lower() == "true"
end

--- A device's name as the panel shows it, each run of spaces made one.
--- @param device integer The device.
--- @return string name Its name, or "" where it has none.
local function nameOf(device)
  return (tostring(C4:GetDeviceDisplayName(device) or ""):gsub("%s+", " "))
end

--- The elements ParseXml gives for a tag that can repeat, as a list: one alone is a list of one.
--- @param node any What ParseXml gives for the tag, or nil for none.
--- @return any[] nodes The elements, in their order.
local function xmlList(node)
  if node == nil then
    return {}
  end
  return IsList(node) and node or { node }
end

--- An element's text: ParseXml gives an empty element as a table, and one with attributes keeps its text at 1.
--- @param node any What ParseXml gives for the element.
--- @return string text Its text, or "" for none.
local function xmlText(node)
  if type(node) == "table" then
    node = node[1]
  end
  return node ~= nil and tostring(node) or ""
end

--- What a reply holds under its one top-level element, whatever that is named.
--- @param reply string|nil The reply, as XML.
--- @return any root What ParseXml gives for the element, or nil for an empty reply.
local function xmlRoot(reply)
  local _, root = next(ParseXml(reply))
  return root
end

--- What an experience button shows: the words beside its icon, and what its state gives as that icon.
--- @param button integer The experience button.
--- @return string description The words beside its icon, or "".
--- @return string icon Its state's icon, or "".
local function buttonState(button)
  local state = xmlRoot(SendUIRequest(button, "GetState", {}))
  return xmlText(Select(state, "icon_description")), xmlText(Select(state, "icon"))
end

--- Whether an experience button's driver declares a web view. Such a button is left out: the panel has nowhere to
--- show it.
--- @param button integer The experience button.
--- @return boolean webView True where its driver declares one.
local function webView(button)
  return GetDeviceData(button, "capabilities", "web_view_url") ~= nil
end

--- Whether a light can be set to a level: what it says of itself now, else what its driver declares (a dimmer,
--- or one that takes a level or a ramp).
--- @param light integer The light.
--- @return boolean dims True where it can be set to a level.
local function dims(light)
  local now = xmlText(Select(xmlRoot(variable(light, LIGHT.DYNAMIC_CAPABILITIES)), "dimmer"))
  if now ~= "" then
    return toboolean(now)
  end
  for _, capability in ipairs({ "dimmer", "set_level", "ramp_level" }) do
    if toboolean(xmlText(GetDeviceData(light, "capabilities", capability))) then
      return true
    end
  end
  return false
end

--- Whether a light is on, and its level.
--- @param light integer The light.
--- @return boolean on True while it is on or at a level above 0.
--- @return integer level Its level, rounded to a whole percent.
local function lightState(light)
  local level = math.floor((tonumber(variable(light, LIGHT.LEVEL)) or 0) + 0.5)
  return toboolean(variable(light, LIGHT.STATE)) or level > 0, level
end

--- The color a light reports, as its bulb is drawn: white for one that reports none.
--- @param light integer The light.
--- @return string color The color, as `#RRGGBB`.
local function lightColor(light)
  local saturation = tonumber(variable(light, LIGHT.SATURATION))
  if saturation == nil or saturation <= 0 then
    return "#FFFFFF"
  end
  local r, g, b = C4:ColorHSVtoRGB(tonumber(variable(light, LIGHT.HUE)) or 0, saturation, 100)
  return string.format("#%02X%02X%02X", r, g, b)
end

--- A temperature as the panel shows it: whole degrees, or halves where the thermostat counts in them.
--- @param value number|nil The temperature, in the thermostat's scale.
--- @return string text The temperature with its degree sign, or `--` for none.
local function degrees(value)
  if value == nil then
    return "--"
  end
  local text = value == math.floor(value) and string.format("%d", value) or string.format("%.1f", value)
  return text .. "\194\176"
end

--- A wait as the panel lists it.
--- @param seconds integer The wait, in seconds.
--- @return string text The wait in whole minutes.
local function minutes(seconds)
  local count = math.floor(seconds / 60)
  return count == 1 and "1 minute" or count .. " minutes"
end

--- A wait before a moved panel goes back to its own room, as the panel lists it.
--- @param seconds integer The wait, in seconds: 0 for never.
--- @return string text The wait as the panel lists it.
local function returnLabel(seconds)
  if seconds == 0 then
    return "Never"
  end
  return "After " .. (seconds == 3600 and "1 hour" or minutes(seconds))
end

--- Creates a new instance of the Navigator class.
--- @param publish fun(attribute: string, state: string) Gives the device one attribute's state.
--- @param media RoomMedia The room's media, shared with the media player the driver also offers.
--- @return Navigator navigator A new instance of the Navigator class.
function Navigator:new(publish, media)
  local instance = setmetatable({}, self)
  instance.publish = publish
  instance.media = media
  instance.room = nil
  instance.building = nil
  instance.returnAfter = nil
  instance.returned = nil
  instance.stack = { "home" }
  instance.shown = false
  instance.sent = nil
  instance.needed = {}
  instance.watched = {}
  instance.neededEvents = {}
  instance.watchedEvents = {}
  instance.neededAgents = {}
  instance.watchedAgents = {}
  instance.poll = nil
  instance.lists = {}
  instance.pending = {}
  instance.days = {}
  instance.draft = nil
  instance.copyTo = {}
  instance.extraList = nil
  instance.starting = nil
  instance.securing = nil
  instance.codeAsk = nil
  instance.bypassAsk = nil
  instance.asks = 0
  instance.touched = 0
  instance.cues = 0
  instance.scope = "room"
  instance.only = false
  instance.offsets = {}
  instance.locked = false
  instance.moved = nil
  instance.settings = {}
  instance.defaultTheme = THEME_ORDER[1]
  instance.settingsChanged = nil
  instance.weather = nil
  instance.browser = MediaBrowser:new(function()
    instance:browsed()
  end, function()
    instance:playing()
  end)
  media.onChange = function()
    instance:later()
  end
  return instance
end

--- Show a room, starting again at its home page.
--- @param room integer|nil The room, or nil for none.
function Navigator:watch(room)
  if room == self.room then
    return
  end
  self:rest()
  self.room, self.building = room, nil
  self.stack, self.lists, self.pending, self.starting = { "home" }, {}, {}, nil
  self.securing, self.codeAsk, self.bypassAsk = nil, nil, nil
  self.scope, self.only, self.offsets = "room", false, {}
end

--- Stop everything that runs for a page: its listeners and timers, and the service being browsed.
function Navigator:rest()
  self.browser:close()
  for key, watch in pairs(self.watched) do
    UnregisterVariableListener(watch[1], watch[2])
    self.watched[key] = nil
  end
  for key, watch in pairs(self.watchedEvents) do
    UnregisterDeviceEvent(watch[1], watch[2])
    self.watchedEvents[key] = nil
  end
  for agent in pairs(self.watchedAgents) do
    C4:UnregisterSystemEvent(C4SystemEvents.OnDataToUI, agent)
    self.watchedAgents[agent] = nil
  end
  CancelTimer(PUSH_TIMER)
  CancelTimer(POLL_TIMER)
  CancelTimer(SETPOINT_TIMER)
  CancelTimer(SETPOINT_HOLD_TIMER)
end

--- The device connected again, or is gone: it shows nothing until it imports the page.
function Navigator:forget()
  self:rest()
  self.stack, self.lists, self.pending, self.starting = { "home" }, {}, {}, nil
  self.securing, self.codeAsk, self.bypassAsk = nil, nil, nil
  self.scope, self.only, self.offsets = "room", false, {}
  self.shown, self.sent = false, nil
end

--- The device imports the page: give it now.
function Navigator:imported()
  self.shown, self.sent = true, nil
  self:push()
end

--- Tell the panel to show its screen saver or to wake from it.
--- @param name "saver"|"wake" The cue.
function Navigator:cue(name)
  self.cues = self.cues + 1
  self.publish(self.CUE, name .. " " .. self.cues)
end

--- The panel takes its cues. One that comes back starts with none rather than carry out the last again.
function Navigator:cueImported()
  self.publish(self.CUE, "")
end

--- Programming's Go Home and Open Page: the room's home page, or one of its pages, on a panel woken to show it. A
--- page the room has nothing for, which its menu leaves out, opens the home page instead.
--- @param id? string One of PAGES' pages.
function Navigator:goTo(id)
  if self.room == nil then
    log:warn("No room to show")
    return
  end
  self:home()
  if id ~= nil and self:groupRow(id) == nil then
    log:info("The room has nothing for %s: showing its home page", id)
  elseif id ~= nil then
    self:select(id)
  end
  self:push()
  self:cue("wake")
end

--- Note a variable the page being built shows, so that its change builds the page again.
--- @param device integer The device the variable is on.
--- @param id integer The variable's id.
function Navigator:need(device, id)
  self.needed[device .. ":" .. id] = { device, id }
end

--- Note an event of another device that changes what the page being built shows.
--- @param device integer The device that fires the event.
--- @param event integer The event's id.
function Navigator:needEvent(device, event)
  self.neededEvents[device .. ":" .. event] = { device, event }
end

--- Listen to what the page shows, and to nothing else.
function Navigator:listen()
  for agent in pairs(self.watchedAgents) do
    if not self.neededAgents[agent] then
      C4:UnregisterSystemEvent(C4SystemEvents.OnDataToUI, agent)
      self.watchedAgents[agent] = nil
    end
  end
  for agent in pairs(self.neededAgents) do
    if not self.watchedAgents[agent] then
      C4:RegisterSystemEvent(C4SystemEvents.OnDataToUI, agent)
      self.watchedAgents[agent] = true
    end
  end
  for key, watch in pairs(self.watchedEvents) do
    if self.neededEvents[key] == nil then
      UnregisterDeviceEvent(watch[1], watch[2])
      self.watchedEvents[key] = nil
    end
  end
  for key, watch in pairs(self.neededEvents) do
    if self.watchedEvents[key] == nil then
      RegisterDeviceEvent(watch[1], watch[2], function()
        self:later()
      end)
      self.watchedEvents[key] = watch
    end
  end
  for key, watch in pairs(self.watched) do
    if self.needed[key] == nil then
      UnregisterVariableListener(watch[1], watch[2])
      self.watched[key] = nil
    end
  end
  for key, watch in pairs(self.needed) do
    if self.watched[key] == nil then
      RegisterVariableListener(watch[1], watch[2], function()
        self:later()
      end)
      self.watched[key] = watch
    end
  end
end

--- Give the device the page again shortly, so that a burst of changes is one page.
function Navigator:later()
  if self.shown then
    SetTimer(PUSH_TIMER, PUSH_DELAY_MS, function()
      self:push()
    end)
  end
end

--- Give the device the page, if it changed.
function Navigator:push()
  if self.room == nil or not self.shown then
    return
  end
  CancelTimer(PUSH_TIMER)
  local json = JSON:encode(self:page())
  if json ~= self.sent then
    self.sent = json
    self.publish(self.ATTRIBUTE, json)
  end
end

--- The page on top of the stack. One that no longer exists gives way to the home page.
--- @return NavigatorPage page The page to give the panel.
function Navigator:page()
  self.needed, self.neededEvents, self.neededAgents, self.poll = {}, {}, {}, nil
  local page = self:build(self.stack[#self.stack])
  if page == nil then
    self.browser:close()
    self.stack, self.needed, self.neededEvents, self.neededAgents, self.poll = { "home" }, {}, {}, {}, nil
    page = self:homePage()
  end
  page.accent = self:accent()
  page.theme = Navigator.THEMES[self:theme()].id
  page.rotation = self:rotation()
  page.return_after = self.returnAfter
  page.saver = self:saver()
  page.code = self:securityCode()
  page.bypass = self:securityBypass()
  if not self:clock() then
    page.clock = false
  end
  if page.kind == "grid" and not self:tileStatus() then
    for _, row in ipairs(page.rows) do
      -- Pills always keep their status.
      if row.kind ~= "pill" then
        row.text = nil
      end
    end
  end
  -- What is on shows along the bottom of a page, but for the player and the pages of the room's devices.
  local section = tostring(page.id):match("^[^:]*")
  if page.kind ~= "player" and not DEVICE_PAGES[section] and Comfort.CHOICES[section] == nil then
    page.now = self:now()
  end
  -- A page longer than a panel can take is given a part at a time, with a way to the rest at either end.
  if page.rows ~= nil and #page.rows > MAX_ROWS then
    local first = InRange(self.offsets[page.id] or 0, 0, #page.rows - 1)
    local shown = {}
    if first > 0 then
      table.insert(shown, { id = "page:previous", kind = "action", icon = "up", label = "Previous" })
    end
    for index = first + 1, math.min(first + PAGE_ROWS, #page.rows) do
      table.insert(shown, page.rows[index])
    end
    if first + PAGE_ROWS < #page.rows then
      table.insert(shown, { id = "page:more", kind = "action", icon = "down", label = "More" })
    end
    page.rows = shown
  end
  self:listen()
  if self.poll ~= nil then
    SetTimer(POLL_TIMER, self.poll, function()
      self:push()
    end)
  else
    CancelTimer(POLL_TIMER)
  end
  return page
end

--- Build one of the pages the panel can open.
--- @param id string The page's id.
--- @return NavigatorPage|nil page The page, or nil when there is no such page any more.
function Navigator:build(id)
  local kind, device = id:match("^(%a+):(%d+)$")
  if id == "home" then
    return self:homePage()
  elseif id == "menu" then
    return self:menuPage()
  elseif id == "settings" then
    return self:settingsPage()
  elseif id == "theme" then
    return self:themePage()
  elseif id == "accent" then
    return self:accentPage()
  elseif id == "screensaver" then
    return self:screenSaverPage()
  elseif id == "saverafter" then
    return self:saverAfterPage()
  elseif id == "returnafter" then
    return self:returnAfterPage()
  elseif id == "rotation" then
    return self:rotationPage()
  elseif id == "calibrate" then
    -- The panel shows its own targets and keeps what it learns from them: a touch screen is off by its own amount.
    return { id = "calibrate", kind = "calibrate", title = "Calibrate Touch" }
  elseif id == "rooms" then
    return self:roomsPage()
  elseif id == "buildings" then
    return self:buildingsPage()
  elseif id == "security" then
    return self:securityPage()
  elseif id == "sensors" then
    return self:sensorsPage()
  elseif kind == "partition" then
    return self:partitionPage(tonumber(device))
  elseif id == "watch" or id == "listen" then
    return self:sourcesPage(id == "watch")
  elseif id == "player" then
    return self:playerPage()
  elseif id == "lights" then
    return self:lightsPage()
  elseif id == "scenes" then
    return self:scenesPage()
  elseif id == "comfort" then
    return self:comfortPage()
  elseif kind == "browse" then
    return self:browsePage(tonumber(device))
  elseif kind == "light" then
    return self:lightPage(tonumber(device))
  elseif kind == "thermostat" then
    return self:thermostatPage(tonumber(device))
  elseif kind == "humidity" then
    return self:humidityPage(tonumber(device))
  elseif kind == "schedule" then
    return self:schedulePage(tonumber(device))
  elseif kind == "event" then
    return self:eventPage(tonumber(device))
  elseif kind == "eventpresets" then
    return self:eventPresetsPage(tonumber(device))
  elseif kind == "slots" then
    return self:slotsPage(tonumber(device))
  elseif kind == "copy" then
    return self:copyPage(tonumber(device))
  elseif kind == "extras" then
    return self:extrasPage(tonumber(device))
  elseif kind == "extralist" then
    return self:extraListPage(tonumber(device))
  elseif kind == "scales" then
    return self:scalesPage(tonumber(device))
  elseif Comfort.CHOICES[kind] ~= nil then
    return self:choicePage(kind, tonumber(device))
  elseif id == "shades" then
    return self:shadesPage()
  elseif kind == "shade" then
    return self:shadePage(tonumber(device))
  end
  return nil
end

---------------------------------------------------------------------------
-- The room's lists
---------------------------------------------------------------------------

--- The media services: the sources that have lists to browse.
--- @return table<integer, boolean> services True for each media service, by its id.
function Navigator:services()
  if self.lists.services == nil then
    self.lists.services = {}
    for device in pairs(C4:GetDevicesByC4iName("media_service.c4i") or {}) do
      self.lists.services[tonumber(device)] = true
    end
  end
  return self.lists.services
end

--- The rooms a navigator lists and the buildings they are in, in the project's order. Hidden rooms are left out, and
--- buildings with no room to list.
--- @return NavigatorPlaces places The rooms and buildings to list.
function Navigator:places()
  if self.lists.places == nil then
    --- @type NavigatorPlaces
    local places = { rooms = {}, buildings = {}, of = {} }
    local building, floor, floorName, counted = nil, nil, "", {}
    --- Take a list of the project's items in order, each before the items under it.
    --- @param items any What ParseXml gives for the items, or nil for none.
    local function visit(items)
      for _, item in ipairs(xmlList(items)) do
        local id, kind = tointeger(xmlText(Select(item, "id"))), xmlText(Select(item, "type"))
        if id == nil then
          kind = nil
        end
        if kind == "3" then
          building = { id = id, name = xmlText(Select(item, "name")), floors = 0 }
        elseif kind == "4" then
          floor, floorName = id, xmlText(Select(item, "name"))
        elseif kind == "8" then
          building = building or { id = 0, name = "", floors = 0 }
          places.of[id] = building.id
          local hidden = tonumber(xmlText(xmlRoot(SendUIRequest(id, "IS_ROOM_HIDDEN_V2", {}))))
          if (hidden or 0) == 0 then
            table.insert(places.rooms, { room = id, floor = floorName, building = building.id })
            if places.buildings[#places.buildings] ~= building then
              table.insert(places.buildings, building)
            end
            local key = building.id .. ":" .. (floor or "")
            if not counted[key] then
              counted[key], building.floors = true, building.floors + 1
            end
          end
        end
        visit(Select(item, "subitems", "item"))
      end
    end
    visit(Select(ParseXml(C4:GetProjectItems("LOCATIONS", "LIMIT_DEVICE_DATA", "NO_ROOT_TAGS")), "item"))
    self.lists.places = places
  end
  return self.lists.places
end

--- The rooms whose lights and shades All lists: those of this room's building, this one first. Every room's, where
--- this room is not in the project.
--- @return integer[] rooms The rooms, this one first.
function Navigator:rooms()
  if self.lists.rooms == nil then
    local places = self:places()
    local building = places.of[self.room]
    local rooms = { self.room }
    for _, place in ipairs(places.rooms) do
      if place.room ~= self.room and (building == nil or place.building == building) then
        table.insert(rooms, place.room)
      end
    end
    self.lists.rooms = rooms
  end
  return self.lists.rooms
end

--- Whether a room is one the panel can be moved to.
--- @param room integer|nil The room.
--- @return boolean placed True where the list of rooms holds it.
function Navigator:placed(room)
  for _, place in ipairs(self:places().rooms) do
    if place.room == room then
      return true
    end
  end
  return false
end

--- The building whose rooms the list of rooms shows: the one picked from the list of buildings, else this room's,
--- else the first.
--- @return NavigatorBuilding|nil building The building, or nil in a project with none to list.
function Navigator:shownBuilding()
  local places = self:places()
  local wanted = self.building or places.of[self.room]
  for _, building in ipairs(places.buildings) do
    if building.id == wanted then
      return building
    end
  end
  return places.buildings[1]
end

--- Whether the panel can be moved to another room from its title: it is not locked to its own, and there is
--- another room to move to, in any building.
--- @return boolean switchable True where it can be moved.
function Navigator:switchable()
  if self.locked or self.moved == nil then
    return false
  end
  for _, place in ipairs(self:places().rooms) do
    if place.room ~= self.room then
      return true
    end
  end
  return false
end

--- Keep the panel in its own room, or let it be moved.
--- @param locked boolean True to keep it in its own room.
function Navigator:lock(locked)
  self.locked = locked
  self:push()
end

--- Take the settings chosen on the panel before, and the theme it draws in until one is chosen on it.
--- @param settings NavigatorSettings|nil The settings kept, or nil for none.
--- @param theme string One of `Navigator.THEMES`; another is the first.
function Navigator:restore(settings, theme)
  self.settings = type(settings) == "table" and settings or {}
  self.defaultTheme = Navigator.THEMES[theme] ~= nil and theme or THEME_ORDER[1]
  Pictures.useTheme(Navigator.THEMES[self:theme()].id)
end

--- Give the device its page, and again each time the clock's time zone may have changed its offset.
function Navigator:begin()
  SetTimer(SAVER_TIMER, SAVER_CHECK_MS, function()
    self:later()
  end, true)
  self:later()
end

--- What keeps the settings chosen on the panel, told which one changed.
--- @param changed fun(settings: NavigatorSettings, name: string) Keeps the settings, given the name of the one changed.
function Navigator:onSettings(changed)
  self.settingsChanged = changed
end

--- Keep a setting chosen on the panel.
--- @param name string The setting's name, a field of NavigatorSettings.
--- @param value any The value chosen.
function Navigator:keep(name, value)
  self.settings[name] = value
  Pictures.useTheme(Navigator.THEMES[self:theme()].id)
  if self.settingsChanged ~= nil then
    self.settingsChanged(self.settings, name)
  end
end

--- The look the panel draws in.
--- @return string theme One of `Navigator.THEMES`.
function Navigator:theme()
  local chosen = self.settings.theme
  return Navigator.THEMES[chosen] ~= nil and chosen or self.defaultTheme
end

--- Whether the panel draws in the X4 theme.
--- @return boolean x4 True in the X4 theme.
function Navigator:x4()
  return Navigator.THEMES[self:theme()].id == "x4"
end

--- The color the panel marks what is on with, and the name it lists it under: Theme for the theme's own.
--- @return string color The color, as `#RRGGBB`.
--- @return string name The name the panel lists it under.
function Navigator:accent()
  for _, accent in ipairs(ACCENTS) do
    if accent.name == self.settings.accent then
      return accent.color, accent.name
    end
  end
  return Navigator.THEMES[self:theme()].accent, "Theme"
end

--- Whether tiles show their status under their names.
--- @return boolean tileStatus True where they do.
function Navigator:tileStatus()
  return self.settings.tileStatus ~= false
end

--- Whether the home page shows the date and time.
--- @return boolean clock True where it does.
function Navigator:clock()
  return self.settings.clock ~= false
end

--- Whether the list of rooms shows each room's wallpaper.
--- @return boolean roomWallpapers True where it does.
function Navigator:roomWallpapers()
  return self.settings.roomWallpapers ~= false
end

--- What the screen saver shows: the weather only while it comes from somewhere.
--- @return "off"|"clock"|"weather" mode What it shows.
function Navigator:saverMode()
  local chosen = self.settings.saver
  if chosen == "off" or chosen == "clock" then
    return chosen
  end
  return self.weather ~= nil and "weather" or "clock"
end

--- Whether the screen saver shows the weather once it comes from somewhere.
--- @return boolean wanted True where it does.
function Navigator:wantsWeather()
  return self.settings.saver ~= "off" and self.settings.saver ~= "clock"
end

--- Seconds the panel is left alone before it shows the screen saver.
--- @return integer seconds The wait chosen, or the default.
function Navigator:saverAfter()
  for _, seconds in ipairs(SAVER_AFTER) do
    if seconds == self.settings.saverAfter then
      return seconds
    end
  end
  return DEFAULT_SAVER_AFTER
end

--- How far the screen is turned clockwise, in degrees.
--- @return integer degrees 0, 90, 180 or 270.
function Navigator:rotation()
  for _, degrees in ipairs(ROTATIONS) do
    if degrees == self.settings.rotation then
      return degrees
    end
  end
  return 0
end

--- Seconds a panel moved to another room is left untouched before it goes back to its own; 0 for never.
--- @return integer seconds The wait chosen.
function Navigator:returnWait()
  for _, seconds in ipairs(RETURN_AFTER) do
    if seconds == self.settings.returnAfter then
      return seconds
    end
  end
  return 0
end

--- What moves the panel to a room picked on it.
--- @param moved fun(room: integer) Moves the panel to the room.
function Navigator:onMove(moved)
  self.moved = moved
end

--- How long, in seconds, the panel may be left untouched before it asks to go back to its own room, or nil.
--- @param seconds integer|nil The wait, or nil while it is not to ask.
function Navigator:setReturnAfter(seconds)
  self.returnAfter = seconds
  self:push()
end

--- What takes the panel back to its own room when it asks.
--- @param returned fun() Takes the panel back.
function Navigator:onReturn(returned)
  self.returned = returned
end

--- The rooms a list of lights or shades covers: this one, or every room of its building when the panel asked for all.
--- @return integer[] rooms The rooms, this one first.
function Navigator:scoped()
  return self.scope == "all" and self:rooms() or { self.room }
end

--- The devices one of a room's lists holds, less its experience buttons.
--- @param room integer The room.
--- @param list string The list, as `LIGHT` or `BLIND`.
--- @return integer[] devices The devices, in the room's order.
function Navigator:devices(room, list)
  local key = list .. ":" .. room
  if self.lists[key] == nil then
    self.lists[key] = {}
    for _, device in ipairs(Devices.inRoom(room, list)) do
      if device.type ~= "UIButton" then
        table.insert(self.lists[key], device.id)
      end
    end
  end
  return self.lists[key]
end

--- The room's lights, in the room's order.
--- @return integer[] lights The lights.
function Navigator:lights()
  return self:devices(self.room, "LIGHT")
end

--- The fans among the room's lights: they are switched like a light, but are not one.
--- @return table<integer, boolean> fans True for each fan, by its id.
function Navigator:fans()
  if self.lists.fans == nil then
    self.lists.fans = {}
    for device in pairs(C4:GetDevicesByC4iName("fan.c4i") or {}) do
      self.lists.fans[tonumber(device)] = true
    end
  end
  return self.lists.fans
end

--- The room's shades, in the room's order.
--- @return integer[] shades The shades.
function Navigator:shades()
  return self:devices(self.room, "BLIND")
end

--- The room's thermostats.
--- @return integer[] thermostats The thermostats, in the room's order.
function Navigator:thermostats()
  if self.lists.thermostats == nil then
    self.lists.thermostats = {}
    for _, device in ipairs(Devices.inRoom(self.room, "COMFORT")) do
      if device.type == "Thermostat" then
        table.insert(self.lists.thermostats, device.id)
      end
    end
  end
  return self.lists.thermostats
end

--- The room's contacts and relays a navigator files under one of its menus, in the room's order.
--- @param menu "security"|"comfort"|"watch"|"shades" The menu.
--- @return integer[] sensors The contacts and relays.
function Navigator:sensors(menu)
  local key = "sensors:" .. menu
  if self.lists[key] == nil then
    local found = {}
    for _, device in ipairs(Devices.inRoom(self.room, "CONTACTRELAY")) do
      local info = Sensors.read(device.id)
      if info ~= nil and info.menu == menu then
        table.insert(found, device.id)
      end
    end
    self.lists[key] = found
  end
  return self.lists[key]
end

--- The security panels' partitions the room lists under Security, in its order.
--- @return integer[] partitions The partitions.
function Navigator:partitions()
  if self.lists.partitions == nil then
    self.lists.partitions = {}
    for _, device in ipairs(Devices.inRoom(self.room, "SECURITY")) do
      if Security.isPartition(device.id) then
        table.insert(self.lists.partitions, device.id)
      end
    end
  end
  return self.lists.partitions
end

--- The room's favorites, in the order its users put them.
--- @return RoomFavorite[] favorites The favorites.
function Navigator:favorites()
  if self.lists.favorites == nil then
    self.lists.favorites = Favorites.read(self.room)
  end
  return self.lists.favorites
end

--- The room's chips as the Home Screen agent keeps them; nil without the agent.
--- @return RoomChips|nil chips The chips, or nil without the agent.
function Navigator:chips()
  if self.lists.chips == nil then
    self.lists.chips = Chips.read(self.room) or false
  end
  return self.lists.chips or nil
end

--- Give a pill the action its chip has, asked about first: Watch and Listen turn the room off while it plays,
--- Lighting turns its lights off while any is on, but for a room set to do nothing, and Security arms the room's
--- security panel while it is disarmed, one of the ways it arms. A partition that lists none is armed by the agent,
--- as the chip arms it.
--- @param row NavigatorRow The pill, given its action.
--- @param group string The group the pill opens, as `watch` or `security`.
--- @param chips RoomChips The room's chips.
function Navigator:chipAction(row, group, chips)
  local active, confirm, yes = false, "Turn off the room?", "Turn Off"
  if group == "watch" then
    active = self.media:isWatching()
  elseif group == "listen" then
    active = self.media:isListening()
  elseif group == "lights" then
    active, confirm = row.on == true and chips.lightsOff, "Turn off the lights?"
  elseif group == "security" then
    local panel = Security.panel(self.room)
    if panel ~= nil and Security.disarmed(panel) then
      -- It answers an arm at once, so it is listened to before one is sent.
      self.neededAgents[panel] = true
      active, confirm, yes = true, "Arm " .. nameOf(panel) .. "?", "Arm"
      for _, armType in ipairs(self:securitySetup(panel).armTypes) do
        row.choices = row.choices or {}
        table.insert(row.choices, { id = "arm:" .. panel .. ":" .. armType, label = armType })
      end
    end
  end
  if not active then
    return
  end
  row.action, row.confirm, row.yes = "chip:" .. group, confirm, yes
end

--- How the room's security panel arms, read once for the page's lists.
--- @param panel integer The partition.
--- @return PartitionSetup setup How it arms.
function Navigator:securitySetup(panel)
  local setups = self.lists.securitySetups or {}
  self.lists.securitySetups = setups
  setups[panel] = setups[panel] or Security.setup(panel)
  return setups[panel]
end

--- Whether a partition is one the panel shows: the room's, or one the room lists under Security.
--- @param panel integer|nil The partition.
--- @return boolean shown True where the panel shows it.
function Navigator:hasPartition(panel)
  if panel == nil or panel == Security.panel(self.room) then
    return panel ~= nil
  end
  for _, listed in ipairs(self:partitions()) do
    if listed == panel then
      return true
    end
  end
  return false
end

--- Arm a security panel's partition one of its ways. Where the partition asks for a code first, the panel asks for
--- it before the arm is sent.
--- @param panel integer|nil The partition.
--- @param armType string The way it arms, one the partition lists.
function Navigator:arm(panel, armType)
  if not self:hasPartition(panel) or not Security.disarmed(panel) then
    log:warn("No disarmed security panel %s to arm", tostring(panel))
    return
  end
  self.securing, self.codeAsk, self.bypassAsk =
    { panel = panel, type = armType, disarm = false, coded = false, at = os.time() }, nil, nil
  if self:securitySetup(panel).codeToArm then
    self:askCode(false)
  else
    log:info("Arming %s: %s", nameOf(panel), armType)
    self:hear(panel)
    Security.arm(panel, armType)
  end
end

--- Disarm a security panel's partition with the code the panel asks for first.
--- @param panel integer|nil The partition.
function Navigator:disarm(panel)
  if not self:hasPartition(panel) or Security.disarmed(panel) then
    log:warn("No armed security panel %s to disarm", tostring(panel))
    return
  end
  self.securing, self.codeAsk, self.bypassAsk =
    { panel = panel, disarm = true, coded = false, at = os.time() }, nil, nil
  self:askCode(false)
end

--- Listen to what a security panel sends its navigators from now on: its answer to an arm comes before the page is
--- built again, which would listen to it only then.
--- @param panel integer The partition.
function Navigator:hear(panel)
  self.neededAgents[panel] = true
  if not self.watchedAgents[panel] then
    C4:RegisterSystemEvent(C4SystemEvents.OnDataToUI, panel)
    self.watchedAgents[panel] = true
  end
end

--- Have the panel ask for the code the security panel being armed or disarmed needs, and again for one that did not
--- arm it.
--- @param again boolean True where a code was sent and did not arm it.
function Navigator:askCode(again)
  self.asks = self.asks + 1
  local verb = self.securing.disarm and "disarm" or "arm"
  local name = nameOf(self.securing.panel)
  self.codeAsk = {
    id = verb .. self.asks,
    title = again and "That code did not " .. verb .. " " .. name .. ". Try again."
      or "Enter the code to " .. verb .. " " .. name,
    yes = self.securing.disarm and "Disarm" or "Arm",
  }
end

--- The code typed on the panel for the security panel being armed or disarmed, which is sent with it; none where the
--- key pad was put away, which gives it up.
--- @param id string The ask it answers.
--- @param code? string The code, or nil where the key pad was put away.
function Navigator:coded(id, code)
  local securing = self.securing
  if securing == nil or self.codeAsk == nil or self.codeAsk.id ~= id then
    return
  end
  self.codeAsk = nil
  if IsEmpty(code) then
    self.securing = nil
    return
  end
  securing.coded, securing.at = true, os.time()
  self:hear(securing.panel)
  if securing.disarm then
    log:info("Disarming %s with a code", nameOf(securing.panel))
    Security.disarm(securing.panel, tostring(code))
  else
    -- Kept until the arm is done, for one past its open zones to be sent with it.
    securing.code = tostring(code)
    log:info("Arming %s with a code: %s", nameOf(securing.panel), securing.type)
    Security.arm(securing.panel, securing.type, securing.code)
  end
end

--- Show the open zones the security panel being armed would not arm with, until they are armed past or the arm is
--- given up.
function Navigator:askBypass()
  self.asks = self.asks + 1
  self.bypassAsk = { id = "bypass" .. self.asks }
end

--- The answer to the open zones shown: arm past them with what the arm was sent with, or give the arm up, which the
--- partition is told of.
--- @param id string The ask it answers.
--- @param yes boolean True to arm past them.
function Navigator:bypassed(id, yes)
  local securing = self.securing
  if securing == nil or self.bypassAsk == nil or self.bypassAsk.id ~= id then
    return
  end
  self.bypassAsk = nil
  if not yes then
    log:info("Not arming %s past its open zones", nameOf(securing.panel))
    Security.cancelArm(securing.panel)
    self.securing = nil
    return
  end
  securing.at = os.time()
  self:hear(securing.panel)
  log:info("Arming %s past its open zones: %s", nameOf(securing.panel), securing.type)
  Security.arm(securing.panel, securing.type, securing.code, true)
end

--- What the security panel being armed answered. Where it asks for a code, the panel asks for one, and again for one
--- that did not arm it; where it asks for its open zones to be bypassed, the panel shows them. Any other answer gives
--- up the arm: the pill says the panel is not ready.
--- @param panel integer The partition that answered.
--- @param asked string What it asks for, as `KEYPAD` or `BYPASS`.
function Navigator:armFailed(panel, asked)
  local securing = self.securing
  if
    securing == nil
    or securing.disarm
    or securing.panel ~= panel
    or self.codeAsk ~= nil
    or self.bypassAsk ~= nil
    or os.time() - securing.at > ARM_WAIT_S
  then
    return
  end
  log:info("%s did not arm: %s", nameOf(panel), asked)
  asked = asked:upper()
  if asked == "KEYPAD" then
    self:askCode(securing.coded)
  elseif asked == "BYPASS" then
    self:askBypass()
  else
    self.securing = nil
  end
  self:push()
end

--- The code the panel asks for while a security panel is being armed or disarmed, if any. The partition is listened
--- to until it is, or the attempt is given up, so that its answer is heard and the key pad goes once it is done.
--- @return NavigatorCode|nil code The ask, or nil for none.
function Navigator:securityCode()
  local securing = self.securing
  if securing == nil then
    return nil
  end
  if
    securing.disarm == Security.disarmed(securing.panel)
    or (self.codeAsk == nil and self.bypassAsk == nil and os.time() - securing.at > ARM_WAIT_S)
  then
    self.securing, self.codeAsk, self.bypassAsk = nil, nil, nil
    return nil
  end
  self.neededAgents[securing.panel] = true
  for _, id in ipairs(Security.WATCHED) do
    self:need(securing.panel, id)
  end
  return self.codeAsk
end

--- The open zones the panel shows while the security panel being armed waits for them to be bypassed, as they are
--- now, in the order of the rooms they are in; called after `securityCode`, which gives the arm up once it is done.
--- @return NavigatorBypass|nil bypass The zones to show, or nil for none.
function Navigator:securityBypass()
  local ask = self.bypassAsk
  if ask == nil or self.securing == nil then
    return nil
  end
  local rooms = {}
  for _, place in ipairs(self:places().rooms) do
    table.insert(rooms, place.room)
  end
  local zones = {}
  for _, zone in ipairs(Security.openZones(self.securing.panel, rooms)) do
    table.insert(zones, { label = zone.name, text = zone.text })
  end
  return { id = ask.id, title = "Unable to Arm", zones = zones, none = "All sensors are secure", yes = "Continue" }
end

--- The address of a room's wallpaper, for the panel to fetch; nil when the room has none.
--- @param room integer The room.
--- @return string|nil address The wallpaper's address, or nil.
function Navigator:roomWallpaper(room)
  self.lists.wallpapers = self.lists.wallpapers or {}
  if self.lists.wallpapers[room] == nil then
    local path = Favorites.wallpaper(room)
    self.lists.wallpapers[room] = path and Pictures.address("controller://" .. path:gsub("^/", "")) or false
  end
  return self.lists.wallpapers[room] or nil
end

--- The address of the room's wallpaper, for the panel to fetch; nil when the room has none.
--- @return string|nil address The wallpaper's address, or nil.
function Navigator:wallpaper()
  return self.room ~= nil and self:roomWallpaper(self.room) or nil
end

--- The experience buttons the room lists in one of its menus, less those with a web view.
--- @param menu string The menu, as `listen` or `comfort`.
--- @return integer[] buttons The buttons, in the room's order.
function Navigator:buttons(menu)
  local key = "buttons:" .. menu
  if self.lists[key] == nil then
    self.lists[key] = {}
    for _, device in ipairs(Devices.inRoom(self.room, BUTTON_MENUS[menu])) do
      if device.type == "UIButton" and not webView(device.id) then
        table.insert(self.lists[key], device.id)
      end
    end
  end
  return self.lists[key]
end

--- Add a menu's experience buttons to a page's rows. A button's words change with no variable to tell, so a page
--- that shows any asks again.
--- @param menu string The menu, as `listen` or `comfort`.
--- @param rows NavigatorRow[] The page's rows, added to.
function Navigator:buttonRows(menu, rows)
  for _, button in ipairs(self:buttons(menu)) do
    table.insert(rows, self:buttonRow(button, menu))
  end
end

--- An experience button as a row of one of the room's menus.
--- @param button integer The experience button.
--- @param menu string The menu it is listed in.
--- @return NavigatorRow row The button's row.
function Navigator:buttonRow(button, menu)
  local description, icon = buttonState(button)
  self.poll = self:pace()
  return {
    id = "button:" .. button .. ":" .. menu,
    kind = "action",
    icon = "buttons",
    image = Pictures.button(button, icon),
    label = nameOf(button),
    text = description ~= "" and description or nil,
  }
end

--- How often a page asks again for what no variable tells: often just after a touch, then less, and rarely once
--- it has been left alone.
--- @return integer milliseconds The wait before it asks again.
function Navigator:pace()
  local idle = os.time() - self.touched
  for _, pace in ipairs(POLLS) do
    if idle < pace[1] then
      return pace[2]
    end
  end
  return POLL_IDLE_MS
end

--- The room's lighting scenes.
--- @return NavigatorScene[] scenes The scenes, in the room's order.
function Navigator:scenes()
  if self.lists.scenes == nil then
    self.lists.scenes = {}
    local reply = SendToDevice(self.room, "GET_LIGHT_SCENES", {})
    for _, item in ipairs(xmlList(Select(xmlRoot(reply), "item"))) do
      local id = tonumber(xmlText(Select(item, "id")))
      if id ~= nil then
        table.insert(self.lists.scenes, { id = id, name = xmlText(Select(item, "name")) })
      end
    end
  end
  return self.lists.scenes
end

--- The Advanced Lighting agent, or nil.
--- @return integer|nil agent The agent's id, or nil where the project has none.
local function lightingAgent()
  return tointeger((next(C4:GetDevicesByC4iName(ADVANCED_LIGHTING) or {})))
end

--- Which scenes are active, asked of the Advanced Lighting agent.
--- @return table<integer, boolean> active Whether each scene is active, by its id.
local function activeScenes()
  local active = {}
  local agent = lightingAgent()
  if agent ~= nil then
    local reply = SendUIRequest(agent, "GET_SCENE_LIST", {})
    for _, scene in ipairs(xmlList(Select(xmlRoot(reply), "scene_info"))) do
      local id = tonumber(xmlText(Select(scene, "scene_id")))
      if id ~= nil then
        active[id] = toboolean(xmlText(Select(scene, "is_active")))
      end
    end
  end
  return active
end

--- Forget the room's lists, so that the next page reads them again.
function Navigator:refresh()
  self.lists = {}
  self.media.sources = nil
end

---------------------------------------------------------------------------
-- Pages
---------------------------------------------------------------------------

--- What the room has on, for the home page: nil when it is off.
--- @return NavigatorNow|nil now What is on, or nil.
function Navigator:now()
  if not self.media:isOn() then
    return nil
  end
  local media = self.media
  local source = media:state("source") or ""
  local title = media:state("media_title") or ""
  local artist = media:state("media_artist") or ""
  local album = media:state("media_album_name") or ""
  local playing = media:playing()
  return {
    state = media:state("") or "on",
    title = title ~= "" and title or source,
    source = source,
    artist = artist ~= "" and artist or nil,
    album = album ~= "" and album or nil,
    image = playing > 0 and Pictures.source(playing) or nil,
    art = Pictures.address(media:state("entity_picture"), true),
  }
end

--- The screen saver as the panel shows it.
--- @return NavigatorSaver saver What the screen saver shows, and when.
function Navigator:saver()
  local mode = self:saverMode()
  if mode == "off" then
    return { after = 0 }
  end
  local now = os.time()
  local here, utc = os.date("*t", now), os.date("!*t", now)
  utc.isdst = here.isdst
  return {
    after = self:saverAfter(),
    clock24 = clock24(),
    offset = math.floor(os.difftime(os.time(here), os.time(utc)) + 0.5),
    weather = mode == "weather" and self.weather:reading() or nil,
    playing = self:now(),
  }
end

--- Where the screen saver's weather comes from: nowhere while it is nil.
--- @param weather Weather|nil The weather, or nil for none.
function Navigator:useWeather(weather)
  if weather ~= self.weather then
    self.weather = weather
    self:later()
  end
end

--- Whether a device is one of the room's favorites. A favorite may be a device of another room.
--- @param device integer The device.
--- @param kind string What the favorite says it is: thermostat, shade.
--- @return boolean favored True where it is one.
function Navigator:favored(device, kind)
  for _, favorite in ipairs(self:favorites()) do
    if
      favorite.category == "items"
      and favorite.type == kind
      and tointeger(favorite.data:match("^(%d+)")) == device
    then
      return true
    end
  end
  return false
end

--- One of the room's groups as a row, with what it has on: nil when the room has nothing for it. These are the
--- menu's entries.
--- @param group string The group, one of GROUPS.
--- @param chips? RoomChips The room's chips, for a pill: Lighting counts only the lights its chip does.
--- @return NavigatorRow|nil row The group's row, or nil.
function Navigator:groupRow(group, chips)
  if group == "watch" or group == "listen" then
    local video = group == "watch"
    local any = #self:buttons(group) > 0
    for _, source in ipairs(self.media:allSources()) do
      any = any or source.video == video
    end
    if not any then
      return nil
    end
    local on = video and self.media:isWatching() or (not video and self.media:isListening())
    return {
      id = group,
      kind = "nav",
      icon = video and "tv" or "music",
      image = Pictures.group(group, on),
      label = video and "Watch" or "Listen",
    }
  elseif group == "lights" then
    local lights = self:lights()
    if #lights == 0 and #self:scenes() == 0 then
      return nil
    end
    local on = 0
    local excluded = chips and chips.excluded or {}
    for _, light in ipairs(lights) do
      self:need(light, LIGHT.STATE)
      on = on
        + ((toboolean(variable(light, LIGHT.STATE)) and not self:fans()[light] and not excluded[light]) and 1 or 0)
    end
    return {
      id = "lights",
      kind = "nav",
      icon = "bulb",
      image = Pictures.group("lights", on > 0),
      label = "Lighting",
      on = on > 0 or nil,
      text = on > 0 and (on .. " on") or nil,
    }
  elseif group == "shades" then
    if #self:shades() == 0 then
      return nil
    end
    local shades = {}
    for _, shade in ipairs(self:shades()) do
      for _, id in ipairs(Shades.WATCHED) do
        self:need(shade, id)
      end
      table.insert(shades, Shades.read(shade))
    end
    return { id = "shades", kind = "nav", icon = "shade", image = Pictures.shades(shades), label = "Shades" }
  elseif group == "comfort" then
    if #self:thermostats() == 0 and #self:buttons("comfort") == 0 then
      return nil
    end
    local row = { id = "comfort", kind = "nav", icon = "thermostat", label = "Comfort", text = self:roomTemperature() }
    local thermostat = self:roomThermostat()
    if thermostat ~= nil then
      return self:dialed(row, thermostat)
    end
    row.image = Pictures.device("comfort")
    return row
  elseif group == "security" then
    if #self:sensors("security") == 0 and #self:buttons("security") == 0 and #self:partitions() == 0 then
      return nil
    end
    local row =
      { id = "security", kind = "nav", icon = "shield", image = Pictures.group("security"), label = "Security" }
    local panel = Security.panel(self.room)
    if panel ~= nil then
      for _, id in ipairs(Security.WATCHED) do
        self:need(panel, id)
      end
      row.text = Security.text(panel)
    end
    return row
  end
  return nil
end

--- A contact or relay as a row: what it says, and switched by a touch when it is a relay. Nil for one a navigator
--- does not show.
--- @param device integer The contact or relay.
--- @return NavigatorRow|nil row Its row, or nil.
function Navigator:sensorRow(device)
  local info = Sensors.read(device)
  if info == nil then
    return nil
  end
  self:need(device, Sensors.STATE)
  return {
    id = "sensor:" .. device,
    kind = info.relay and "toggle" or "value",
    icon = info.relay and "switch" or "door",
    image = Pictures.device(info.picture),
    label = nameOf(device),
    text = info.text,
    on = info.on or nil,
  }
end

--- One of the room's favorites as a row of the home page. Nil for a kind the panel has no page for, and for one
--- that points at something the room no longer has.
--- @param favorite RoomFavorite The favorite.
--- @return NavigatorRow|nil row Its row, or nil.
function Navigator:favoriteRow(favorite)
  local category, data, kind = favorite.category, favorite.data, favorite.type
  local device = tointeger(data:match("^(%d+)"))
  if category == "lights" and data:find("tab=scenes", 1, true) then
    return #self:scenes() > 0
        and { id = "scenes", kind = "nav", icon = "scene", image = Pictures.scene(false), label = "Scenes" }
      or nil
  elseif category == "locks_sensors" then
    if #self:sensors("security") == 0 then
      return nil
    end
    return {
      id = "sensors",
      kind = "nav",
      icon = "lock",
      image = Pictures.group("sensors"),
      label = "Locks & Sensors",
    }
  elseif category == "mediaservicetab" then
    local tab = URLDecode(data:match("%?tab=(.*)$") or "")
    if device == nil or tab == "" or not self:services()[device] then
      return nil
    end
    return {
      id = "servicetab:" .. device .. ":" .. tab,
      kind = "nav",
      icon = "music",
      image = Pictures.source(device),
      label = tab,
      text = nameOf(device),
    }
  elseif category == "scenes" and device ~= nil then
    for _, scene in ipairs(self:scenes()) do
      if scene.id == device then
        local agent = lightingAgent()
        if agent ~= nil then
          self:needEvent(agent, device * 5)
          self:needEvent(agent, device * 5 + 1)
        end
        self.poll = self:pace()
        local active = activeScenes()[device] or false
        return {
          id = "scene:" .. device,
          kind = "toggle",
          icon = "scene",
          image = Pictures.scene(active),
          label = scene.name,
          on = active or nil,
        }
      end
    end
    return nil
  elseif category ~= "items" then
    return self:groupRow(category)
  elseif device == nil or nameOf(device) == "" then
    return nil
  elseif kind == "light" or kind == "fan" then
    local on, level = self:watchLight(device)
    local fan = kind == "fan"
    return {
      id = "light:" .. device,
      kind = "toggle",
      icon = fan and "fan" or "bulb",
      image = Pictures.light(on, fan),
      label = nameOf(device),
      on = on or nil,
      color = not fan and lightColor(device) or nil,
      text = on and not fan and dims(device) and (level .. "%") or nil,
    }
  elseif kind == "shade" then
    for _, id in ipairs(Shades.WATCHED) do
      self:need(device, id)
    end
    local info = Shades.read(device)
    local text = Shades.text(info)
    return {
      id = "shade:" .. device,
      kind = "nav",
      icon = "shade",
      image = Pictures.shade(info),
      label = nameOf(device),
      text = text ~= "" and text or nil,
    }
  elseif kind == "thermostat" then
    return self:dialed({
      id = "thermostat:" .. device,
      kind = "nav",
      icon = "thermostat",
      label = nameOf(device),
      text = degrees(Comfort.temperature(device)),
    }, device)
  elseif kind == "contactrelay" then
    return self:sensorRow(device)
  elseif kind == "uibutton" then
    -- A favorite button need not be one the room lists as a button: a source can be kept as one. One with a web
    -- view is left out, as it is from the room's menus.
    local menu = favorite.menu
    if BUTTON_MENUS[menu] == nil or webView(device) then
      return nil
    end
    local description, icon = buttonState(device)
    self.poll = self:pace()
    return {
      id = "button:" .. device .. ":" .. menu,
      kind = "action",
      icon = menu == "listen" and "music" or menu == "watch" and "tv" or "buttons",
      image = Pictures.button(device, icon),
      label = nameOf(device),
      text = description ~= "" and description or nil,
    }
  elseif favorite.menu == "watch" or favorite.menu == "listen" then
    for _, source in ipairs(self.media:allSources()) do
      if source.id == device then
        return {
          id = "source:" .. device,
          kind = self:services()[device] and "nav" or "action",
          icon = source.video and "tv" or "music",
          image = Pictures.source(device),
          label = source.name,
          on = (device == self.media:selected() or device == self.media:playing()) or nil,
        }
      end
    end
  end
  return nil
end

--- The home page: the room's favorites in the order its users put them. A room that keeps none shows its groups.
--- The menu, with every group, is always a touch away. In the X4 theme the room's groups lead the page as pills.
--- @return NavigatorPage page The home page.
function Navigator:homePage()
  local rows = {}
  for _, agent in ipairs({ Favorites.agent(), Chips.agent() }) do
    self.neededAgents[agent] = true
  end
  for _, favorite in ipairs(self:favorites()) do
    local row = self:favoriteRow(favorite)
    if row ~= nil then
      table.insert(rows, row)
    end
  end
  -- In the X4 theme the pills are the room's groups, so a room without favorites has them alone.
  if #rows == 0 and not self:x4() then
    for _, group in ipairs(GROUPS) do
      local row = self:groupRow(group)
      if row ~= nil then
        table.insert(rows, row)
      end
    end
  end
  if self:x4() then
    -- The pills are the room's chips: in the order the room's users put them, less the ones they hid, and with the
    -- Home Screen agent's actions on their icons once there is something to turn off or arm.
    local chips = self:chips()
    local pills = {}
    for _, group in ipairs(chips and chips.order or GROUPS) do
      local row = self:groupRow(group, chips)
      if row ~= nil then
        row.kind = "pill"
        if chips ~= nil then
          self:chipAction(row, group, chips)
        end
        table.insert(pills, row)
      end
    end
    for index, row in ipairs(pills) do
      table.insert(rows, index, row)
    end
  end
  return {
    id = "home",
    kind = "grid",
    title = nameOf(self.room),
    rows = rows,
    menu = true,
    rooms = self:switchable() or nil,
    wallpaper = self:x4() and self:wallpaper() or nil,
  }
end

--- The rooms the panel can be moved to: those of one building, this room's until another is picked from the list of
--- buildings, in the project's order, under their floors where it has more than one. Each has its wallpaper for a
--- picture, or its name alone with wallpapers turned off, and this one is lit. Where the project has more than one
--- building, the building's name is the title. Nil when the panel stays in its own room.
--- @return NavigatorPage|nil page The list of rooms, or nil.
function Navigator:roomsPage()
  local building = self:shownBuilding()
  if not self:switchable() or building == nil then
    return nil
  end
  local places, rows, floor = self:places(), {}, nil
  for _, place in ipairs(places.rooms) do
    if place.building == building.id then
      if building.floors > 1 and place.floor ~= floor then
        floor = place.floor
        table.insert(rows, { kind = "header", label = floor })
      end
      local wallpaper = self:roomWallpapers() and self:roomWallpaper(place.room) or nil
      table.insert(rows, {
        id = "room:" .. place.room,
        kind = "action",
        -- Stands in while the wallpaper comes, and where it cannot be fetched.
        icon = wallpaper and "home" or nil,
        image = wallpaper,
        photo = wallpaper ~= nil or nil,
        label = nameOf(place.room),
        on = place.room == self.room or nil,
      })
    end
  end
  local agent = Favorites.agent()
  if agent ~= nil and self:roomWallpapers() then
    self.neededAgents[agent] = true
  end
  local title = #places.buildings > 1 and building.name or "Rooms"
  return { id = "rooms", kind = "list", title = title, rows = rows }
end

--- The project's buildings, where it has more than one, in the project's order. This room's is lit. Nil when the
--- project has one, or the panel stays in its own room.
--- @return NavigatorPage|nil page The list of buildings, or nil.
function Navigator:buildingsPage()
  local places = self:places()
  if not self:switchable() or #places.buildings < 2 then
    return nil
  end
  local rows = {}
  for _, building in ipairs(places.buildings) do
    table.insert(rows, {
      id = "building:" .. building.id,
      kind = "action",
      icon = "home",
      image = Pictures.room(),
      label = building.name,
      on = building.id == places.of[self.room] or nil,
    })
  end
  return { id = "buildings", kind = "list", title = "Buildings", rows = rows }
end

--- The menu: every group the room has, in the order a navigator lists them, then the panel's settings.
--- @return NavigatorPage page The menu.
function Navigator:menuPage()
  local rows = {}
  for _, group in ipairs(GROUPS) do
    local row = self:groupRow(group)
    if row ~= nil then
      table.insert(rows, row)
    end
  end
  table.insert(rows, { id = "settings", kind = "nav", icon = "tune", image = Pictures.settings(), label = "Settings" })
  return { id = "menu", kind = "list", title = "Menu", rows = rows }
end

--- The panel's settings, which anyone at it may change.
--- @return NavigatorPage page The settings page.
function Navigator:settingsPage()
  local _, accent = self:accent()
  local mode = self:saverMode()
  local rows = {
    {
      id = "setting:tiles",
      kind = "toggle",
      icon = "switch",
      label = "Tile Status",
      text = self:tileStatus() and "On" or "Off",
      on = self:tileStatus() or nil,
    },
    {
      id = "setting:clock",
      kind = "toggle",
      icon = "clock",
      label = "Date and Time",
      text = self:clock() and "On" or "Off",
      on = self:clock() or nil,
    },
    { id = "theme", kind = "nav", icon = "scene", label = "Theme", text = self:theme() },
    { id = "accent", kind = "nav", icon = "accent", label = "Accent Color", text = accent },
  }
  for _, saver in ipairs(SAVERS) do
    if saver.id == mode then
      table.insert(
        rows,
        { id = "screensaver", kind = "nav", icon = "clock", label = "Screen Saver", text = saver.name }
      )
    end
  end
  if mode ~= "off" then
    table.insert(rows, {
      id = "saverafter",
      kind = "nav",
      icon = "timer",
      label = "Screen Saver After",
      text = minutes(self:saverAfter()),
    })
  end
  -- Only a panel that can be moved has a list of rooms, and a room to go back to.
  if self:switchable() then
    table.insert(rows, {
      id = "setting:roomwallpapers",
      kind = "toggle",
      icon = "home",
      label = "Room Wallpapers",
      text = self:roomWallpapers() and "On" or "Off",
      on = self:roomWallpapers() or nil,
    })
    table.insert(rows, {
      id = "returnafter",
      kind = "nav",
      icon = "home",
      label = "Return to Room",
      text = returnLabel(self:returnWait()),
    })
  end
  table.insert(
    rows,
    { id = "rotation", kind = "nav", icon = "rotate", label = "Rotation", text = self:rotation() .. "°" }
  )
  table.insert(rows, { id = "calibrate", kind = "nav", icon = "touch", label = "Calibrate Touch" })
  return { id = "settings", kind = "list", title = "Settings", rows = rows }
end

--- The colors the panel can mark what is on with, the one it marks with marked.
--- @return NavigatorPage page The list of colors.
function Navigator:accentPage()
  local _, chosen = self:accent()
  local rows = {
    {
      id = "accent:theme",
      kind = "action",
      icon = "swatch",
      swatch = Navigator.THEMES[self:theme()].accent,
      label = "Theme",
      on = chosen == "Theme" or nil,
    },
  }
  for _, accent in ipairs(ACCENTS) do
    table.insert(rows, {
      id = "accent:" .. accent.name:lower(),
      kind = "action",
      icon = "swatch",
      swatch = accent.color,
      label = accent.name,
      on = accent.name == chosen or nil,
    })
  end
  return { id = "accent", kind = "list", title = "Accent Color", rows = rows }
end

--- What the screen saver can show, the one it shows marked: the weather only while it comes from somewhere.
--- @return NavigatorPage page The list of screen savers.
function Navigator:screenSaverPage()
  local mode = self:saverMode()
  local rows = {}
  for _, saver in ipairs(SAVERS) do
    if saver.id ~= "weather" or self.weather ~= nil then
      table.insert(rows, {
        id = "screensaver:" .. saver.id,
        kind = "action",
        label = saver.name,
        on = saver.id == mode or nil,
      })
    end
  end
  return { id = "screensaver", kind = "list", title = "Screen Saver", rows = rows }
end

--- How long the panel can be left alone before the screen saver shows, the time chosen marked.
--- @return NavigatorPage page The list of waits.
function Navigator:saverAfterPage()
  local rows = {}
  for _, seconds in ipairs(SAVER_AFTER) do
    table.insert(rows, {
      id = "saverafter:" .. seconds,
      kind = "action",
      label = minutes(seconds),
      on = seconds == self:saverAfter() or nil,
    })
  end
  return { id = "saverafter", kind = "list", title = "Screen Saver After", rows = rows }
end

--- How long a panel moved to another room is left untouched before it goes back to its own, the wait chosen marked.
--- @return NavigatorPage page The list of waits.
function Navigator:returnAfterPage()
  local rows = {}
  for _, seconds in ipairs(RETURN_AFTER) do
    table.insert(rows, {
      id = "returnafter:" .. seconds,
      kind = "action",
      label = returnLabel(seconds),
      on = seconds == self:returnWait() or nil,
    })
  end
  return { id = "returnafter", kind = "list", title = "Return to Room", rows = rows }
end

--- How far the screen can be turned, the turn it has marked.
--- @return NavigatorPage page The list of turns.
function Navigator:rotationPage()
  local rows = {}
  for _, degrees in ipairs(ROTATIONS) do
    table.insert(rows, {
      id = "rotation:" .. degrees,
      kind = "action",
      label = degrees .. "°",
      on = degrees == self:rotation() or nil,
    })
  end
  return { id = "rotation", kind = "list", title = "Rotation", rows = rows }
end

--- The looks the panel can take, the one it has marked.
--- @return NavigatorPage page The list of themes.
function Navigator:themePage()
  local rows = {}
  for _, name in ipairs(THEME_ORDER) do
    table.insert(rows, {
      id = "theme:" .. Navigator.THEMES[name].id,
      kind = "action",
      label = name,
      on = name == self:theme() or nil,
    })
  end
  return { id = "theme", kind = "list", title = "Theme", rows = rows }
end

--- Security: what the room lists under it, in the order its navigators show it: its locks and sensors, its security
--- panels' partitions and its experience buttons. Its cameras are left out, as the panel cannot show them.
--- @return NavigatorPage page The Security page.
function Navigator:securityPage()
  local rows = {}
  for _, device in ipairs(Devices.inRoom(self.room, "SECURITY", true)) do
    if device.type == "SPECIAL_SECURITY_CONTACTS" then
      if #self:sensors("security") > 0 then
        table.insert(rows, {
          id = "sensors",
          kind = "nav",
          icon = "lock",
          image = Pictures.group("sensors"),
          label = "Locks & Sensors",
        })
      end
    elseif device.type == "UIButton" then
      if not webView(device.id) then
        table.insert(rows, self:buttonRow(device.id, "security"))
      end
    elseif Security.isPartition(device.id) then
      for _, id in ipairs(Security.PAGE_WATCHED) do
        self:need(device.id, id)
      end
      table.insert(rows, {
        id = "partition:" .. device.id,
        kind = "nav",
        icon = "shield",
        image = Pictures.partition(Security.state(device.id)),
        label = nameOf(device.id),
        text = Security.status(device.id),
      })
    end
  end
  return { id = "security", kind = "grid", title = "Security", rows = rows }
end

--- A security panel's partition: what it is doing, a row for each way it arms while it is disarmed, and Disarm
--- otherwise, which asks for the code on a key pad.
--- @param panel integer|nil The partition.
--- @return NavigatorPage|nil page The partition's page, or nil for one the panel does not show.
function Navigator:partitionPage(panel)
  if not self:hasPartition(panel) then
    return nil
  end
  for _, id in ipairs(Security.PAGE_WATCHED) do
    self:need(panel, id)
  end
  -- It answers an arm at once, so it is listened to before one is sent.
  self.neededAgents[panel] = true
  local rows = {
    {
      kind = "value",
      icon = "shield",
      image = Pictures.partition(Security.state(panel)),
      label = "Status",
      text = Security.status(panel),
    },
  }
  if Security.disarmed(panel) then
    for _, armType in ipairs(self:securitySetup(panel).armTypes) do
      table.insert(rows, { id = "arm:" .. panel .. ":" .. armType, kind = "action", icon = "shield", label = armType })
    end
  else
    table.insert(rows, { id = "disarm:" .. panel, kind = "action", icon = "shield", label = "Disarm" })
  end
  return { id = "partition:" .. panel, kind = "list", title = nameOf(panel), rows = rows }
end

--- The room's contacts and relays, in the room's order.
--- @return NavigatorPage page The Locks & Sensors page.
function Navigator:sensorsPage()
  local rows = {}
  for _, device in ipairs(self:sensors("security")) do
    table.insert(rows, self:sensorRow(device))
  end
  return { id = "sensors", kind = "list", title = "Locks & Sensors", rows = rows }
end

--- The temperature the Comfort tile shows: that of the thermostat the room takes its temperature from, else of the
--- first of its thermostats that reports one. None when the room is set to hide its temperature.
--- @return string|nil text The temperature as the panel shows it, or nil.
function Navigator:roomTemperature()
  local thermostat = self:roomThermostat()
  return thermostat ~= nil and degrees(Comfort.temperature(thermostat)) or nil
end

--- What the room's temperature is read from: the thermostat bound to the room. None when the room has none bound, or
--- is set to hide its temperature.
--- @return integer|nil thermostat The thermostat, or nil.
function Navigator:roomThermostat()
  if xmlText(xmlRoot(SendUIRequest(self.room, "IS_TEMP_HIDDEN", {}))) == "1" then
    return nil
  end
  local thermostat = tointeger(C4:GetBoundProviderDevice(self.room, ROOM_TEMPERATURE))
  if thermostat == nil or thermostat <= 0 then
    return nil
  end
  for _, id in ipairs({ 1100, 1112, 1130, 1131 }) do
    self:need(thermostat, id)
  end
  return Comfort.temperature(thermostat) ~= nil and thermostat or nil
end

--- Give a row a thermostat's dial, with its temperature, rounded, in the middle.
--- @param row NavigatorRow The row, given the dial.
--- @param thermostat integer The thermostat.
--- @return NavigatorRow row The same row.
function Navigator:dialed(row, thermostat)
  for _, id in ipairs(Comfort.WATCHED) do
    self:need(thermostat, id)
  end
  local dial = Comfort.dial(thermostat)
  row.image = Pictures.thermostat(dial)
  if row.image ~= nil and dial.connected and dial.temperature ~= nil then
    row.badge = string.format("%d", math.floor(dial.temperature + 0.5))
  end
  return row
end

--- The room's sources to watch, or to listen to.
--- @param video boolean True for the sources to watch.
--- @return NavigatorPage page Watch or Listen.
function Navigator:sourcesPage(video)
  local rows = {}
  local selected, playing = self.media:selected(), self.media:playing()
  for _, source in ipairs(self.media:allSources()) do
    if source.video == video then
      -- A media service opens on its lists; any other source is started.
      table.insert(rows, {
        id = "source:" .. source.id,
        kind = self:services()[source.id] and "nav" or "action",
        icon = video and "tv" or "music",
        image = Pictures.source(source.id),
        label = source.name,
        on = (source.id == selected or source.id == playing) or nil,
      })
    end
  end
  self:buttonRows(video and "watch" or "listen", rows)
  -- A group of sources and buttons is a grid of tiles, each with its own picture.
  return { id = video and "watch" or "listen", kind = "grid", title = video and "Watch" or "Listen", rows = rows }
end

--- The picture of the source that is on, shown as the cover when what is playing has none.
--- @return string|nil address The picture's address, or nil while no source is on.
function Navigator:sourcePicture()
  local source = self.media:playing()
  return source > 0 and Pictures.source(source, Pictures.COVER) or nil
end

--- The remote of the source that is watched: the keys of its key pad, its own buttons, and what each of those
--- sends, by the key or the button's id. Nothing for a source that is listened to.
--- @return string[] keys `pad` for the direction pad, `back`, `menu`, `info`, `guide` and `channels`.
--- @return NavigatorButton[] buttons The source's own buttons, as many as the key pad's sides hold.
--- @return table<string, string> sends The command each key or button sends, by the key or the button's id.
function Navigator:remote()
  local media = self.media
  local keys, buttons, sends = {}, {}, {}
  local source = media:selected()
  if not media:isVideo() or source <= 0 then
    return keys, buttons, sends
  end
  local remote = media.remote(source)
  --- Offer a key, once.
  --- @param key string The key.
  local function add(key)
    for _, offered in ipairs(keys) do
      if offered == key then
        return
      end
    end
    table.insert(keys, key)
  end
  if remote.transports.DPAD then
    add("pad")
    add("back")
    add("menu")
  end
  if remote.transports.CH_UP_DN then
    add("channels")
  end
  for _, button in ipairs(remote.buttons) do
    local key = BUTTON_KEYS[button.id]
    if key ~= nil then
      add(key)
      sends[key] = button.command
    elseif #buttons < MAX_BUTTONS then
      table.insert(buttons, { id = button.id, label = button.name })
      sends[button.id] = button.command
    end
  end
  return keys, buttons, sends
end

--- What is on, with the controls its source offers. Nil once the room is off.
--- @return NavigatorPage|nil page The player, or nil.
function Navigator:playerPage()
  local media = self.media
  local volume = math.floor((tonumber(media:state("volume_level")) or 0) * 100 + 0.5)
  local muted = media:state("is_volume_muted") == "on"
  if not media:isOn() then
    -- A source just picked gets a while to turn the room on.
    if self.starting == nil or os.time() >= self.starting.deadline then
      self.starting = nil
      return nil
    end
    self.poll = STARTING_POLL_MS
    return {
      id = "player",
      kind = "player",
      title = self.starting.name,
      state = "starting",
      media = { title = "", artist = "", album = "" },
      volume = volume,
      muted = muted,
      can = {},
    }
  end
  self.starting = nil

  local state = media:state("") or "on"
  local features = tonumber(media:state("supported_features")) or 0
  --- Whether the room's media offers a feature.
  --- @param feature integer The feature's bit, one of the media's FEATURE.
  --- @return boolean offered True where it does.
  local function offers(feature)
    return math.floor(features / feature) % 2 == 1
  end
  local can = {}
  if state == "playing" or state == "paused" then
    table.insert(can, "toggle")
  else
    if offers(media.FEATURE.PLAY) then
      table.insert(can, "play")
    end
    if offers(media.FEATURE.PAUSE) then
      table.insert(can, "pause")
    end
  end
  if offers(media.FEATURE.PREVIOUS_TRACK) then
    table.insert(can, "previous")
  end
  if offers(media.FEATURE.NEXT_TRACK) then
    table.insert(can, "next")
  end
  if offers(media.FEATURE.VOLUME_SET) then
    table.insert(can, "volume")
  end
  local source = media:selected()
  local transports = source > 0 and source ~= media.DIGITAL_MEDIA and media.remote(source).transports or {}
  if transports.SCAN_REV then
    table.insert(can, "rewind")
  end
  if transports.SCAN_FWD then
    table.insert(can, "forward")
  end
  local keys, buttons = self:remote()
  if #keys > 0 or #buttons > 0 then
    table.insert(can, "keys")
  end
  return {
    id = "player",
    kind = "player",
    title = media:state("source") or "",
    state = state,
    media = {
      title = media:state("media_title") or "",
      artist = media:state("media_artist") or "",
      album = media:state("media_album_name") or "",
      art = Pictures.address(media:state("entity_picture"), true) or self:sourcePicture(),
      icon = self:sourcePicture(),
    },
    volume = volume,
    muted = muted,
    can = can,
    keys = keys,
    buttons = buttons,
  }
end

--- A media service's tabs, the list that is open in it, an item's menu, or what the service says.
--- @param service integer|nil The media service.
--- @return NavigatorPage|nil page The page, or nil when the service is not being browsed any more.
function Navigator:browsePage(service)
  local view = self.browser:view()
  if view == nil or service == nil or self.browser.service ~= service then
    return nil
  end
  local rows = {}
  if view.previous then
    table.insert(rows, { id = "browse:previous", kind = "action", icon = "up", label = "Earlier" })
  end
  -- In a list with artwork, an item without any shows a note in its place, so that the names line up.
  local pictured = false
  for _, entry in ipairs(view.rows) do
    pictured = pictured or Pictures.address(entry.image, true) ~= nil
  end
  for _, entry in ipairs(view.rows) do
    if view.level == "tabs" then
      table.insert(rows, { id = "tab:" .. entry.index, kind = "nav", label = entry.label })
    elseif view.level == "menu" then
      table.insert(rows, { id = "choice:" .. entry.index, kind = "action", label = entry.label })
    elseif view.level == "notice" or entry.index < 0 then
      table.insert(rows, { kind = "value", label = entry.label })
    elseif entry.header then
      table.insert(rows, { kind = "header", label = entry.label })
    else
      local image = Pictures.address(entry.image, true)
      table.insert(rows, {
        id = "item:" .. entry.index,
        kind = entry.link and "nav" or "action",
        icon = pictured and image == nil and "music" or nil,
        image = image,
        label = entry.label,
        sub = entry.sub,
        more = entry.menu,
      })
    end
  end
  if view.level == "loading" then
    table.insert(rows, { kind = "value", label = "Loading..." })
  elseif view.level == "items" and #rows == 0 then
    table.insert(rows, { kind = "value", label = "Nothing here." })
  end
  if view.more then
    table.insert(rows, { id = "browse:more", kind = "action", icon = "down", label = "More" })
  end
  return {
    id = "browse:" .. service .. ":" .. view.key,
    kind = "list",
    title = view.title or nameOf(service),
    rows = rows,
  }
end

--- What the browsed service shows changed. One with nothing to browse is started like any other source.
function Navigator:browsed()
  local view = self.browser:view()
  if view ~= nil and view.level == "empty" and self:browsing() then
    local service = self.browser.service
    self.browser:close()
    table.remove(self.stack)
    self:start(service)
  end
  self:later()
end

--- The browsed service started something: show the player above its lists.
function Navigator:playing()
  if self:browsing() then
    self.starting = { name = nameOf(self.browser.service), deadline = os.time() + START_GRACE_S }
    table.insert(self.stack, "player")
  end
  self:later()
end

--- Whether a media service's page is the one shown, or lies under the player.
--- @return boolean browsing True where one is.
function Navigator:browsing()
  for _, id in ipairs(self.stack) do
    if id:match("^browse:") then
      return true
    end
  end
  return false
end

--- What a media service, an agent or a security panel sent its navigators, from the driver's OnDataToUI system event.
--- @param event string The event, as XML.
function Navigator:systemEvent(event)
  self.browser:systemEvent(event)
  local panel, asked = Security.armFailed(event)
  if panel ~= nil then
    self:armFailed(panel, asked)
  end
  -- The open zones shown come and go as they open and close.
  if self.bypassAsk ~= nil and self.securing ~= nil and Security.zoneChanged(event) == self.securing.panel then
    self:later()
  end
  if next(self.watchedAgents) == nil then
    return
  end
  -- The Identity agent tells its navigators when a room's favorites or wallpaper change, and the Home Screen agent
  -- when its chips' order or lights do.
  local device, name, room
  for _, param in ipairs(xmlList(Select(xmlRoot(event), "param"))) do
    local which = Select(param, "_attr", "name")
    if which == "iddevice" then
      device = tonumber(xmlText(param))
    elseif which == "data" and type(param) == "table" then
      for key, payload in pairs(param) do
        if key ~= "_attr" and type(key) == "string" then
          name, room = key, tonumber(xmlText(Select(payload, "location_id")))
          break
        end
      end
    end
  end
  if device == nil or not self.watchedAgents[device] then
    return
  end
  -- The list of rooms shows every room's wallpaper.
  local mine = self.stack[#self.stack] ~= "rooms" and self.room or nil
  if device == Favorites.agent() and Favorites.changed(name or "", room, mine) then
    self:refresh()
    self:later()
  elseif device == Chips.agent() and Chips.changed(name or "") then
    self.lists.chips = nil
    self:later()
  elseif self:hasThermostat(device) then
    -- A thermostat's proxy tells its navigators when its presets, schedule or extras change.
    self:later()
  end
end

--- The strip under the title of a page of lights, scenes or shades: the tabs the page is one of, then whether it
--- lists this room or every room, and whether only what is on.
--- @param tab? "lights"|"scenes" The tab shown, for a page that is one of the lighting tabs.
--- @return NavigatorStripItem[]|nil items The strip, or nil for an empty one.
function Navigator:strip(tab)
  local items = {}
  if tab ~= nil and #self:lights() > 0 and #self:scenes() > 0 then
    table.insert(items, { id = "lights", label = "Lights", on = tab == "lights" or nil })
    table.insert(items, { id = "scenes", label = "Scenes", on = tab == "scenes" or nil })
  end
  if tab ~= "scenes" then
    table.insert(items, { id = "scope:room", label = "Room", on = self.scope == "room" or nil, side = "right" })
    table.insert(items, { id = "scope:all", label = "All", on = self.scope == "all" or nil, side = "right" })
    table.insert(items, { id = "filter:on", icon = "filter", on = self.only or nil, side = "right" })
  end
  return #items > 0 and items or nil
end

--- Watch a light's state, level and color, and read its state.
--- @param light integer The light.
--- @return boolean on True while it is on.
--- @return integer level Its level, as a whole percent.
function Navigator:watchLight(light)
  for _, id in ipairs({ LIGHT.STATE, LIGHT.LEVEL, LIGHT.HUE, LIGHT.SATURATION }) do
    self:need(light, id)
  end
  return lightState(light)
end

--- The lights: this room's, or every room's under a heading for each, and only those that are on when the panel
--- asked for that.
--- @return NavigatorPage page The Lighting page.
function Navigator:lightsPage()
  local all = self.scope == "all"
  local listed, on = {}, 0
  for _, room in ipairs(self:scoped()) do
    local found = {}
    for _, light in ipairs(self:devices(room, "LIGHT")) do
      local lit, level = self:watchLight(light)
      local fan = self:fans()[light]
      local dimmer = not fan and dims(light)
      on = on + ((lit and room == self.room) and 1 or 0)
      if lit or not self.only then
        table.insert(found, {
          id = "light:" .. light,
          kind = "toggle",
          icon = fan and "fan" or "bulb",
          image = Pictures.light(lit, fan),
          label = nameOf(light),
          on = lit or nil,
          color = not fan and lightColor(light) or nil,
          text = lit and dimmer and (level .. "%") or nil,
          more = dimmer or nil,
          level = dimmer and (lit and level or 0) or nil,
        })
      end
    end
    if all and #found > 0 then
      table.insert(listed, { kind = "header", label = nameOf(room) })
    end
    for _, row in ipairs(found) do
      table.insert(listed, row)
    end
  end
  local rows = {}
  -- All Off leads this room's list and stays there, so no row moves when the last light goes off. It is this room's
  -- alone, and not for one light, whose own row does the same.
  if not all and #self:lights() > 1 then
    table.insert(rows, {
      id = "lights:off",
      kind = "action",
      icon = "power",
      label = "All Off",
      text = on > 0 and (on .. " on") or nil,
    })
  end
  for _, row in ipairs(listed) do
    table.insert(rows, row)
  end
  if #listed == 0 and self.only then
    table.insert(rows, { kind = "value", icon = "bulb", label = "No lights on" })
  end
  return { id = "lights", kind = "list", title = "Lighting", strip = self:strip("lights"), rows = rows }
end

--- One light, with its level. Nil when no list the panel is shown holds it.
--- @param light integer|nil The light.
--- @return NavigatorPage|nil page The light's page, or nil.
function Navigator:lightPage(light)
  if light == nil or not self:hasLight(light) then
    return nil
  end
  local on, level = self:watchLight(light)
  local rows = {
    {
      id = "light:" .. light,
      kind = "toggle",
      icon = "bulb",
      image = Pictures.light(on),
      label = "Light",
      on = on or nil,
      color = lightColor(light),
      text = on and "On" or "Off",
    },
  }
  if dims(light) then
    table.insert(rows, {
      id = "level:" .. light,
      kind = "slider",
      label = "Brightness",
      text = level .. "%",
      value = level,
      min = 0,
      max = 100,
    })
  end
  return { id = "light:" .. light, kind = "list", title = nameOf(light), rows = rows }
end

--- The room's lighting scenes, each lit while it is active.
--- @return NavigatorPage page The Scenes tab of Lighting.
function Navigator:scenesPage()
  local rows = {}
  local active = activeScenes()
  local agent = lightingAgent()
  for _, scene in ipairs(self:scenes()) do
    -- The agent fires an event as a scene turns active and another as it turns inactive: five apart per scene.
    if agent ~= nil then
      self:needEvent(agent, scene.id * 5)
      self:needEvent(agent, scene.id * 5 + 1)
    end
    table.insert(rows, {
      id = "scene:" .. scene.id,
      kind = "toggle",
      icon = "scene",
      image = Pictures.scene(active[scene.id] or false),
      label = scene.name,
      on = active[scene.id] or nil,
    })
  end
  self.poll = self:pace()
  return { id = "scenes", kind = "list", title = "Lighting", strip = self:strip("scenes"), rows = rows }
end

--- Comfort: the room's thermostats, each with its dial, then its experience buttons.
--- @return NavigatorPage page The Comfort page.
function Navigator:comfortPage()
  local rows = {}
  for _, thermostat in ipairs(self:thermostats()) do
    table.insert(
      rows,
      self:dialed({
        id = "thermostat:" .. thermostat,
        kind = "nav",
        icon = "thermostat",
        label = nameOf(thermostat),
        text = degrees(Comfort.temperature(thermostat)),
      }, thermostat)
    )
  end
  self:buttonRows("comfort", rows)
  return { id = "comfort", kind = "grid", title = "Comfort", rows = rows }
end

--- Whether a thermostat is one the panel shows: one the room lists, or one of its favorites.
--- @param thermostat integer|nil The thermostat.
--- @return boolean shown True where the panel shows it.
function Navigator:hasThermostat(thermostat)
  for _, id in ipairs(self:thermostats()) do
    if id == thermostat then
      return true
    end
  end
  return thermostat ~= nil and self:favored(thermostat, "thermostat")
end

--- One thermostat: its temperature and, of its mode, fan, hold, presets and setpoints, what it says it has. Nil
--- when the room no longer lists it.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The thermostat's page, or nil.
function Navigator:thermostatPage(thermostat)
  if thermostat == nil or not self:hasThermostat(thermostat) then
    return nil
  end
  for _, id in ipairs(Comfort.WATCHED) do
    self:need(thermostat, id)
  end
  local info = Comfort.read(thermostat)
  local state = info.state:lower()
  local heating, cooling = state:find("heat", 1, true) ~= nil, state:find("cool", 1, true) ~= nil
  local kinds = Comfort.setpoints(info)
  local ring, running
  if #kinds == 2 or kinds[1] == "single" then
    ring = heating and "heat" or cooling and "cool" or "waiting"
    running = heating or cooling
  elseif #kinds == 1 then
    ring = kinds[1]
    running = (ring == "heat" and heating) or (ring == "cool" and cooling)
  end
  -- The panel draws each setpoint as a balloon on the dial's ring, between the lowest and highest its setpoints
  -- allow, with the choices as round buttons either side.
  local shown = degrees(info.connected and info.temperature or nil)
  local page = {
    id = "thermostat:" .. thermostat,
    kind = "thermostat",
    title = nameOf(thermostat),
    strip = self:comfortTabs(thermostat, info, "thermostat"),
    rows = { self:dial(info, kinds, "Temperature", shown, ring, running) },
  }
  -- An offline thermostat shows nothing it cannot answer for.
  if not info.connected then
    return page
  end
  local rows = page.rows
  if info.state ~= "" then
    -- A thermostat that is on but not running reports its state as off, which over its dial reads as turned off.
    local resting = state == "off" and not info.mode:lower():find("off", 1, true)
    table.insert(rows, { id = "status", kind = "value", label = resting and "Idle" or info.state })
  end
  if info.humidity ~= nil then
    table.insert(
      rows,
      { id = "humidity", kind = "value", label = "Humidity", text = string.format("%d%%", info.humidity) }
    )
  end
  if info.message ~= "" then
    table.insert(rows, { id = "message", kind = "value", label = info.message })
  end
  for _, what in ipairs({ "modes", "fans", "holds", "presets" }) do
    self:addChoice(rows, what, thermostat, info)
  end
  for _, kind in ipairs(kinds) do
    table.insert(rows, self:setpointRow(kind, thermostat, info, SETPOINT_COLORS[kind]))
  end
  return page
end

--- A thermostat's humidity: in a dial whose ring is colored by whether it humidifies or dehumidifies, with a
--- balloon for each humidity setpoint its humidity mode uses. Nil when the room no longer lists the thermostat, or
--- it reports no humidity.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The Humidity tab, or nil.
function Navigator:humidityPage(thermostat)
  if thermostat == nil or not self:hasThermostat(thermostat) then
    return nil
  end
  for _, id in ipairs(Comfort.WATCHED) do
    self:need(thermostat, id)
  end
  local info = Comfort.read(thermostat)
  if not info.hasHumidity then
    return nil
  end
  local strip = self:comfortTabs(thermostat, info, "humidity")
  local state = info.humidityState:upper()
  local dehumidifying = state:find("DEHUMIDIFY", 1, true) ~= nil
  local humidifying = not dehumidifying and state:find("HUMIDIFY", 1, true) ~= nil
  local kinds = Comfort.humiditySetpoints(info)
  local ring = #kinds == 2 and "humidity" or kinds[1]
  local shown = info.connected and info.humidity ~= nil and string.format("%d%%", info.humidity) or "--"
  local page = {
    id = "humidity:" .. thermostat,
    kind = "thermostat",
    title = nameOf(thermostat),
    strip = strip,
    rows = { self:dial(info, kinds, "Humidity", shown, ring, humidifying or dehumidifying) },
  }
  if not info.connected then
    return page
  end
  local rows = page.rows
  if info.humidityState ~= "" then
    local resting = state == "OFF" and not info.humidityMode:upper():find("OFF", 1, true)
    table.insert(rows, { id = "status", kind = "value", label = resting and "Idle" or info.humidityState })
  end
  if info.temperature ~= nil then
    table.insert(rows, { id = "temperature", kind = "value", label = "Temperature", text = degrees(info.temperature) })
  end
  self:addChoice(rows, "humiditymodes", thermostat, info)
  for _, kind in ipairs(kinds) do
    table.insert(rows, self:setpointRow(kind, thermostat, info, SETPOINT_COLORS[kind]))
  end
  return page
end

--- Follow a thermostat for a page of its schedule or extras: its variables, the schedule slots it keeps in one, and
--- what its proxy tells its navigators when its presets, events or extras change.
--- @param thermostat integer The thermostat.
function Navigator:followThermostat(thermostat)
  for _, id in ipairs(Comfort.WATCHED) do
    self:need(thermostat, id)
  end
  self:need(thermostat, SCHEDULE_VARIABLE)
  self.neededAgents[thermostat] = true
end

--- The weekday a thermostat's schedule is open on: today, until another day is picked.
--- @param thermostat integer The thermostat.
--- @return integer weekday The weekday, 0 for Sunday.
function Navigator:scheduleDay(thermostat)
  return self.days[thermostat] or tonumber(os.date("%w")) or 0
end

--- The setpoints of a schedule's line: heat where the thermostat heats, cool where it cools, and a single setpoint
--- on its own.
--- @param info ThermostatInfo The thermostat.
--- @param heat number|nil The heat setpoint, in the thermostat's scale.
--- @param cool number|nil The cool setpoint, in the thermostat's scale.
--- @param single number|nil The single setpoint, in the thermostat's scale.
--- @return { text: string, color?: string }[] values Each setpoint as the panel shows it, in its color.
local function scheduleValues(info, heat, cool, single)
  if info.single then
    return { { text = degrees(single) } }
  end
  local values = {}
  if info.canHeat then
    table.insert(values, { text = degrees(heat), color = SCHEDULE_COLORS.heat })
  end
  if info.canCool then
    table.insert(values, { text = degrees(cool), color = SCHEDULE_COLORS.cool })
  end
  return values
end

--- A temperature a slot holds, in the thermostat's scale and steps.
--- @param info ThermostatInfo The thermostat.
--- @param tenths integer|nil The temperature, in tenths of a kelvin.
--- @param kind "heat"|"cool" The setpoint whose steps it is shown in.
--- @return number|nil degrees The temperature, or nil for none.
local function slotDegrees(info, tenths, kind)
  if tenths == nil then
    return nil
  end
  local step = info.limits[kind].step
  return math.floor(Schedule.fromKelvin(tenths, info.fahrenheit) / step + 0.5) * step
end

--- The slots of a day that are not in use, which one more time of day can be added as.
--- @param thermostat integer The thermostat.
--- @param weekday integer The weekday, 0 for Sunday.
--- @return ScheduleSlot[] slots The slots not in use.
local function freeSlots(thermostat, weekday)
  local free = {}
  for _, slot in ipairs(Schedule.of(Schedule.slots(thermostat), weekday)) do
    if not slot.enabled then
      table.insert(free, slot)
    end
  end
  return free
end

--- A thermostat's schedule: a bar of days, and the day's events at their times, each with its preset and the
--- setpoints the preset sets; for a thermostat without presets, its slots in use. Add and Copy sit with the tabs.
--- Nil when the room no longer lists the thermostat, or it keeps no schedule.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The Schedule tab, or nil.
function Navigator:schedulePage(thermostat)
  if thermostat == nil or not self:hasThermostat(thermostat) then
    return nil
  end
  self:followThermostat(thermostat)
  local info = Comfort.read(thermostat)
  if not info.scheduled then
    return nil
  end
  local strip = self:comfortTabs(thermostat, info, "schedule") or {}
  local day = self:scheduleDay(thermostat)
  local bar = { id = "days:" .. thermostat, kind = "bar", choices = {} }
  for _, entry in ipairs(Schedule.DAYS) do
    table.insert(bar.choices, {
      id = "day:" .. thermostat .. ":" .. entry.weekday,
      label = entry.short,
      on = entry.weekday == day or nil,
    })
  end
  local rows, clock24 = { bar }, clock24()
  local addable, copyable
  if info.canPreset then
    local presets, byName = Schedule.presets(thermostat), {}
    for _, preset in ipairs(presets) do
      byName[preset.name:lower()] = preset.fields
    end
    local scale = info.fahrenheit and "f" or "c"
    for _, event in ipairs(Schedule.of(Schedule.events(thermostat), day)) do
      local fields = byName[event.preset:lower()] or {}
      table.insert(rows, {
        id = string.format("event:%d:%d:%d:%d:%s", thermostat, day, event.hour, event.minute, event.preset),
        kind = "entry",
        text = Schedule.time(event.hour * 60 + event.minute, clock24),
        label = event.preset,
        values = scheduleValues(
          info,
          tonumber(fields["heat_setpoint_" .. scale]),
          tonumber(fields["cool_setpoint_" .. scale]),
          tonumber(fields["single_setpoint_" .. scale])
        ),
      })
    end
    addable, copyable = #presets > 0, #presets > 0
    if #rows == 1 then
      table.insert(rows, {
        id = "none",
        kind = "value",
        label = #presets > 0 and "No presets scheduled" or "No presets to schedule",
        sub = #presets > 0 and "Touch + to schedule a preset." or "Presets are made in the Control4 app.",
      })
    end
  else
    local slots = Schedule.slots(thermostat)
    for _, slot in ipairs(Schedule.of(slots, day)) do
      if slot.enabled then
        table.insert(rows, {
          id = string.format("slot:%d:%d:%d", thermostat, day, slot.index),
          kind = "entry",
          text = Schedule.time(slot.time, clock24),
          label = slot.name,
          values = scheduleValues(
            info,
            slotDegrees(info, slot.heat, "heat"),
            slotDegrees(info, slot.cool, "cool"),
            slotDegrees(info, slot.cool or slot.heat, slot.cool and "cool" or "heat")
          ),
        })
      end
    end
    addable, copyable = #freeSlots(thermostat, day) > 0, #slots > 0
    if #rows == 1 then
      table.insert(
        rows,
        { id = "none", kind = "value", label = "Nothing scheduled", sub = "Touch + to schedule a time." }
      )
    end
  end
  if copyable then
    table.insert(strip, { id = "copy:" .. thermostat, icon = "copy", side = "right" })
  end
  if addable then
    table.insert(strip, { id = "add:" .. thermostat, icon = "plus", side = "right" })
  end
  return { id = "schedule:" .. thermostat, kind = "list", title = nameOf(thermostat), strip = strip, rows = rows }
end

--- The event or slot being set: its hour and minute, its preset or its setpoints, and the button that sends it. One
--- already scheduled can also be removed, after the panel asks. Nil when nothing is being set on this thermostat.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The event's page, or nil.
function Navigator:eventPage(thermostat)
  local draft = self.draft
  if thermostat == nil or draft == nil or draft.thermostat ~= thermostat or not self:hasThermostat(thermostat) then
    return nil
  end
  local info = Comfort.read(thermostat)
  local clock24 = clock24()
  local rows = {}
  if draft.slot ~= nil then
    table.insert(rows, { id = "what", kind = "value", label = draft.slot.name })
  elseif draft.new then
    table.insert(rows, { id = "eventpreset:" .. thermostat, kind = "nav", label = "Preset", text = draft.preset })
  else
    table.insert(rows, { id = "what", kind = "value", label = "Preset", text = draft.preset })
  end
  table.insert(rows, {
    id = "hour:" .. thermostat,
    kind = "stepper",
    label = "Hour",
    text = Schedule.hour(draft.hour, clock24),
    value = draft.hour,
  })
  table.insert(rows, {
    id = "minute:" .. thermostat,
    kind = "stepper",
    label = "Minute",
    text = string.format("%02d", draft.minute),
    value = draft.minute,
    step = MINUTE_STEP,
  })
  if draft.slot ~= nil and draft.heat ~= nil then
    table.insert(rows, {
      id = "slotheat:" .. thermostat,
      kind = "stepper",
      label = "Heat Below",
      text = degrees(draft.heat),
      color = SCHEDULE_COLORS.heat,
    })
  end
  if draft.slot ~= nil and draft.cool ~= nil then
    table.insert(rows, {
      id = "slotcool:" .. thermostat,
      kind = "stepper",
      label = "Cool Above",
      text = degrees(draft.cool),
      color = SCHEDULE_COLORS.cool,
    })
  end
  table.insert(rows, { id = "save:" .. thermostat, kind = "action", label = draft.new and "Add" or "Save" })
  if not draft.new then
    table.insert(rows, {
      id = "remove:" .. thermostat,
      kind = "action",
      label = "Remove",
      confirm = "Remove this from the schedule?",
      yes = "Remove",
    })
  end
  return { id = "event:" .. thermostat, kind = "list", title = Schedule.dayName(draft.weekday), rows = rows }
end

--- The presets a new event can set. Nil when no event is being added.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The list of presets, or nil.
function Navigator:eventPresetsPage(thermostat)
  local draft = self.draft
  if thermostat == nil or draft == nil or draft.thermostat ~= thermostat or not draft.new or draft.slot ~= nil then
    return nil
  end
  local rows = {}
  for _, preset in ipairs(Schedule.presets(thermostat)) do
    table.insert(rows, {
      id = "pickpreset:" .. thermostat .. ":" .. preset.name,
      kind = "action",
      label = preset.name,
      on = preset.name == draft.preset or nil,
    })
  end
  return { id = "eventpresets:" .. thermostat, kind = "list", title = "Preset", rows = rows }
end

--- The slots of the open day not in use, for one to be added as. Nil when the thermostat keeps none.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The list of slots, or nil.
function Navigator:slotsPage(thermostat)
  if thermostat == nil or not self:hasThermostat(thermostat) then
    return nil
  end
  local rows = {}
  for _, slot in ipairs(freeSlots(thermostat, self:scheduleDay(thermostat))) do
    table.insert(rows, { id = "pickslot:" .. thermostat .. ":" .. slot.index, kind = "action", label = slot.name })
  end
  if #rows == 0 then
    return nil
  end
  return { id = "slots:" .. thermostat, kind = "list", title = "Add", rows = rows }
end

--- The days the open day's schedule can be copied to, and the button that copies it. What those days had is
--- replaced.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The list of days, or nil.
function Navigator:copyPage(thermostat)
  if thermostat == nil or not self:hasThermostat(thermostat) then
    return nil
  end
  local day = self:scheduleDay(thermostat)
  local rows = {}
  for _, entry in ipairs(Schedule.DAYS) do
    if entry.weekday ~= day then
      table.insert(rows, {
        id = "copyday:" .. thermostat .. ":" .. entry.weekday,
        kind = "toggle",
        label = entry.name,
        on = self.copyTo[entry.weekday] or nil,
      })
    end
  end
  table.insert(rows, { id = "copyrun:" .. thermostat, kind = "action", label = "Copy" })
  return { id = "copy:" .. thermostat, kind = "list", title = "Copy " .. Schedule.dayName(day) .. " to", rows = rows }
end

--- The row of one of a thermostat's extras, drawn as the kind of row its type is.
--- @param thermostat integer The thermostat.
--- @param item Extra The extra.
--- @return NavigatorRow row The extra's row.
local function extraRow(thermostat, item)
  local row = { id = "extra:" .. thermostat .. ":" .. item.id, label = item.label }
  if item.type == "button" then
    row.kind, row.text = "action", item.buttontext ~= "" and item.buttontext or nil
  elseif item.type == "checkbox" or item.type == "switch" then
    row.kind, row.on = "toggle", (item.value:lower() == "true" or item.value == "1") or nil
  elseif item.type == "list" then
    row.kind = "nav"
    for _, entry in ipairs(item.items) do
      if entry.value == item.value or entry.text == item.value then
        row.text = entry.text
      end
    end
  elseif item.type == "slider" then
    local value = tonumber(item.value) or item.min
    row.kind, row.min, row.max, row.value = "slider", math.floor(item.min), math.ceil(item.max), math.floor(value + 0.5)
    row.text = Extras.number(item, value)
  elseif item.type == "number" or item.type == "ranged_integer" or item.type == "ranged_float" then
    row.kind, row.text = "stepper", item.value ~= "" and item.value or "--"
  else
    row.kind = "value"
    row.text = (item.password and item.value ~= "") and "\226\128\162\226\128\162\226\128\162\226\128\162" or item.value
  end
  return row
end

--- A thermostat's extras: its scale first, where it can be changed, then the settings its driver adds, each section
--- under its label. Nil when the room no longer lists the thermostat, or it has neither.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The Extras tab, or nil.
function Navigator:extrasPage(thermostat)
  if thermostat == nil or not self:hasThermostat(thermostat) then
    return nil
  end
  self:followThermostat(thermostat)
  local info = Comfort.read(thermostat)
  if not (info.canChangeScale or info.hasExtras) then
    return nil
  end
  local rows = {}
  if info.canChangeScale then
    table.insert(rows, {
      id = "scale:" .. thermostat,
      kind = "nav",
      label = "Temperature Scale",
      text = info.fahrenheit and "Fahrenheit" or "Celsius",
    })
  end
  if info.hasExtras then
    for _, entry in ipairs(Extras.read(thermostat)) do
      table.insert(
        rows,
        entry.header ~= nil and { kind = "header", label = entry.header } or extraRow(thermostat, entry.object)
      )
    end
  end
  if #rows == 0 then
    table.insert(rows, { id = "none", kind = "value", label = "No settings" })
  end
  return {
    id = "extras:" .. thermostat,
    kind = "list",
    title = nameOf(thermostat),
    strip = self:comfortTabs(thermostat, info, "extras"),
    rows = rows,
  }
end

--- The choices of the thermostat extra whose list is open, the one chosen marked.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The list of choices, or nil.
function Navigator:extraListPage(thermostat)
  if thermostat == nil or self.extraList == nil or not self:hasThermostat(thermostat) then
    return nil
  end
  self:followThermostat(thermostat)
  local item = Extras.find(thermostat, self.extraList)
  if item == nil or item.type ~= "list" then
    return nil
  end
  local rows = {}
  for index, entry in ipairs(item.items) do
    table.insert(rows, {
      id = "extrapick:" .. thermostat .. ":" .. index,
      kind = "action",
      label = entry.text,
      on = (entry.value == item.value or entry.text == item.value) or nil,
    })
  end
  return { id = "extralist:" .. thermostat, kind = "list", title = item.label, rows = rows }
end

--- The scales a thermostat can be switched to, the one it is in marked.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The list of scales, or nil.
function Navigator:scalesPage(thermostat)
  if thermostat == nil or not self:hasThermostat(thermostat) then
    return nil
  end
  self:followThermostat(thermostat)
  local info = Comfort.read(thermostat)
  if not info.canChangeScale then
    return nil
  end
  local rows = {}
  for _, scale in ipairs({ "Fahrenheit", "Celsius" }) do
    table.insert(rows, {
      id = "scalepick:" .. thermostat .. ":" .. scale:upper(),
      kind = "action",
      label = scale,
      on = (scale == "Fahrenheit") == info.fahrenheit or nil,
    })
  end
  return { id = "scales:" .. thermostat, kind = "list", title = "Temperature Scale", rows = rows }
end

--- A thermostat's tabs: its temperature, then its humidity where it reports one, its schedule where it keeps one,
--- and its extras where it can change its scale or its driver adds settings. Nil for a thermostat with only its
--- temperature.
--- @param thermostat integer The thermostat.
--- @param info ThermostatInfo What it reports.
--- @param tab "thermostat"|"humidity"|"schedule"|"extras" The tab shown.
--- @return NavigatorStripItem[]|nil tabs The tabs, or nil.
function Navigator:comfortTabs(thermostat, info, tab)
  local tabs = { { id = "thermostat:" .. thermostat, label = "Temperature" } }
  if info.hasHumidity then
    table.insert(tabs, { id = "humidity:" .. thermostat, label = "Humidity" })
  end
  if info.scheduled then
    table.insert(tabs, { id = "schedule:" .. thermostat, label = "Schedule" })
  end
  if info.canChangeScale or info.hasExtras then
    table.insert(tabs, { id = "extras:" .. thermostat, label = "Extras" })
  end
  if #tabs == 1 then
    return nil
  end
  for _, item in ipairs(tabs) do
    item.on = item.id == tab .. ":" .. thermostat or nil
  end
  return tabs
end

--- The dial of a thermostat's page: what it reads, its ring in the colors of its mode, and its limits, the lowest and
--- highest of the setpoints it shows. A ring with no colors is a faint white.
--- @param info ThermostatInfo What the thermostat reports.
--- @param kinds string[] The setpoints shown on it.
--- @param label string What it reads.
--- @param text string The reading, as the panel shows it.
--- @param ring string|nil Of the `RINGS`.
--- @param running boolean|nil Whether the thermostat is doing what its ring shows, which draws it full.
--- @return NavigatorRow row The dial.
function Navigator:dial(info, kinds, label, text, ring, running)
  local low, high
  for _, kind in ipairs(kinds) do
    low = math.min(low or info.limits[kind].min, info.limits[kind].min)
    high = math.max(high or info.limits[kind].max, info.limits[kind].max)
  end
  local shape = info.connected and RINGS[ring] or nil
  return {
    id = "dial",
    kind = "value",
    label = label,
    text = text,
    on = (shape ~= nil and running) or nil,
    ring = shape and shape.colors,
    sweep = shape and shape.sweep,
    min = low and math.floor(low),
    max = high and math.ceil(high),
  }
end

--- Add a round button for one of a thermostat's choices, its modes, fan modes, holds, presets or humidity modes, where
--- it offers a choice of them; a mode it is in but cannot change is shown without one.
--- @param rows NavigatorRow[] The page's rows, added to.
--- @param what string The choice, as `modes`.
--- @param thermostat integer The thermostat.
--- @param info ThermostatInfo What it reports.
function Navigator:addChoice(rows, what, thermostat, info)
  local choice = Comfort.CHOICES[what]
  local offered, current = info[choice.offered], info[choice.current]
  local mode = what == "modes" or what == "humiditymodes"
  if mode and current == "" then
    return
  end
  local icon = what == "modes" and modeIcon(current) or CHOICE_ICONS[what]
  -- What is chosen is written under the button, and what it is for while nothing is.
  local chosen = current ~= "" and current:lower() ~= "off" and current or nil
  local image = PICTURED[what](info)
  if #offered > 1 then
    table.insert(rows, {
      id = what .. ":" .. thermostat,
      kind = "nav",
      icon = icon,
      image = image,
      label = mode and "Mode" or choice.title,
      text = chosen,
    })
  elseif mode then
    table.insert(rows, { id = "mode", kind = "value", icon = icon, image = image, label = "Mode", text = chosen })
  end
end

--- A setpoint's row: what it is set to, or what was asked of it while the thermostat has yet to take it, and the limits
--- and steps a balloon dragged on the dial keeps to.
--- @param kind string The setpoint, one of Comfort.SETPOINTS.
--- @param thermostat integer The thermostat.
--- @param info ThermostatInfo What it reports.
--- @param color string|nil The color its balloon is drawn in, as `#RRGGBB`.
--- @return NavigatorRow row The setpoint's row.
function Navigator:setpointRow(kind, thermostat, info, color)
  local key = kind .. ":" .. thermostat
  if self.pending[key] == info.setpoints[kind] then
    self.pending[key] = nil
  end
  local value = self.pending[key] or info.setpoints[kind]
  return {
    id = key,
    kind = "stepper",
    icon = Comfort.SETPOINTS[kind].icon,
    label = Comfort.SETPOINTS[kind].label,
    text = Comfort.SETPOINTS[kind].humidity and string.format("%d%%", math.floor(value + 0.5)) or degrees(value),
    min = math.ceil(info.limits[kind].min),
    max = math.floor(info.limits[kind].max),
    step = info.limits[kind].step,
    color = color,
  }
end

--- What a thermostat offers of one thing (its modes, fan modes, holds or presets), the one in use marked. Nil when
--- the room no longer lists the thermostat.
--- @param what string The choice, as `modes` or `fans`.
--- @param thermostat integer|nil The thermostat.
--- @return NavigatorPage|nil page The list of choices, or nil.
function Navigator:choicePage(what, thermostat)
  if thermostat == nil or not self:hasThermostat(thermostat) then
    return nil
  end
  for _, id in ipairs(Comfort.WATCHED) do
    self:need(thermostat, id)
  end
  local choice = Comfort.CHOICES[what]
  local info = Comfort.read(thermostat)
  local rows = {}
  for _, offered in ipairs(info[choice.offered]) do
    table.insert(rows, {
      id = choice.row .. ":" .. thermostat .. ":" .. offered,
      kind = "action",
      label = offered,
      on = offered == info[choice.current] or nil,
    })
  end
  return { id = what .. ":" .. thermostat, kind = "list", title = choice.title, rows = rows }
end

--- The shades: this room's, or every room's under a heading for each, and only those that are open when the panel
--- asked for that.
--- @return NavigatorPage page The Shades page.
function Navigator:shadesPage()
  local all = self.scope == "all"
  local rows = {}
  -- All Open and All Closed lead this room's list and stay there, as All Off does for its lights.
  if not all and #self:shades() > 1 then
    table.insert(rows, { id = "shades:open", kind = "action", icon = "up", label = "All Open" })
    table.insert(rows, { id = "shades:close", kind = "action", icon = "down", label = "All Closed" })
  end
  local listed = 0
  for _, room in ipairs(self:scoped()) do
    local found = {}
    for _, shade in ipairs(self:devices(room, "BLIND")) do
      for _, id in ipairs(Shades.WATCHED) do
        self:need(shade, id)
      end
      local info = Shades.read(shade)
      local text = Shades.text(info)
      -- With only what is on asked for, a shade counts while it is not closed.
      if not self.only or not info.closed then
        local row = {
          id = "shade:" .. shade,
          kind = "nav",
          icon = "shade",
          image = Pictures.shade(info),
          label = nameOf(shade),
          text = text ~= "" and text or nil,
        }
        if info.hasLevel and info.discrete then
          row.min, row.max = math.min(info.closedLevel, info.openLevel), math.max(info.closedLevel, info.openLevel)
          row.level = InRange(Shades.target(info) or info.level or row.min, row.min, row.max)
        end
        table.insert(found, row)
      end
    end
    if all and #found > 0 then
      table.insert(rows, { kind = "header", label = nameOf(room) })
    end
    for _, row in ipairs(found) do
      table.insert(rows, row)
    end
    listed = listed + #found
  end
  if listed == 0 and self.only then
    table.insert(rows, { kind = "value", icon = "shade", label = "No shades open" })
  end
  return { id = "shades", kind = "list", title = "Shades", strip = self:strip(), rows = rows }
end

--- Whether a light is one the panel is shown: in a room its lights are listed for, or a favorite.
--- @param light integer|nil The light.
--- @return boolean shown True where the panel shows it.
function Navigator:hasLight(light)
  for _, room in ipairs(self:scoped()) do
    for _, id in ipairs(self:devices(room, "LIGHT")) do
      if id == light then
        return true
      end
    end
  end
  return light ~= nil and (self:favored(light, "light") or self:favored(light, "fan"))
end

--- Whether a shade is one the panel is shown: in a room its shades are listed for, or a favorite.
--- @param shade integer|nil The shade.
--- @return boolean shown True where the panel shows it.
function Navigator:hasShade(shade)
  for _, room in ipairs(self:scoped()) do
    for _, id in ipairs(self:devices(room, "BLIND")) do
      if id == shade then
        return true
      end
    end
  end
  return shade ~= nil and self:favored(shade, "shade")
end

--- One shade: where it is, and open, stop, close and a level as it offers them. Nil when the room no longer
--- lists it.
--- @param shade integer|nil The shade.
--- @return NavigatorPage|nil page The shade's page, or nil.
function Navigator:shadePage(shade)
  if shade == nil or not self:hasShade(shade) then
    return nil
  end
  for _, id in ipairs(Shades.WATCHED) do
    self:need(shade, id)
  end
  local info = Shades.read(shade)
  local moving = info.opening or info.closing
  local text = Shades.text(info)
  -- The rows stay where they are whatever the shade is doing, as a remote's buttons do, so nothing shifts under
  -- a finger. The end a still shade rests at is lit.
  local rows = {
    { kind = "value", icon = "shade", label = "Position", text = text ~= "" and text or nil },
    { id = "open:" .. shade, kind = "action", icon = "up", label = "Open", on = (info.open and not moving) or nil },
  }
  if info.canStop then
    table.insert(rows, { id = "stop:" .. shade, kind = "action", icon = "stop", label = "Stop" })
  end
  table.insert(rows, {
    id = "close:" .. shade,
    kind = "action",
    icon = "down",
    label = "Close",
    on = (info.closed and not moving) or nil,
  })
  if info.hasLevel and info.discrete then
    local low, high = math.min(info.closedLevel, info.openLevel), math.max(info.closedLevel, info.openLevel)
    -- The slider shows where the shade is going while it moves, and where it is once it has stopped.
    local level = InRange(Shades.target(info) or info.level or low, low, high)
    table.insert(rows, {
      id = "position:" .. shade,
      kind = "slider",
      label = "Level",
      text = string.format("%d%%", level),
      value = level,
      min = low,
      max = high,
    })
  end
  return { id = "shade:" .. shade, kind = "list", title = nameOf(shade), rows = rows }
end

---------------------------------------------------------------------------
-- What the panel sends back
---------------------------------------------------------------------------

--- Open a page above the one shown.
--- @param id string The page's id.
function Navigator:show(id)
  if self.stack[#self.stack] ~= id then
    table.insert(self.stack, id)
  end
  self.offsets = {}
  self:refresh()
end

--- Go back one page. Inside a media service that is one step back in it, until there is none, and from a building's
--- rooms it is the list of buildings, where the project has more than one.
function Navigator:back()
  local top = self.stack[#self.stack]
  if top:match("^browse:") and self.browser:back() then
    return
  end
  if top == "rooms" and self:buildingsPage() ~= nil then
    self.stack[#self.stack], self.offsets = "buildings", {}
    self:refresh()
    return
  end
  if #self.stack > 1 then
    table.remove(self.stack)
  end
  if not self:browsing() then
    self.browser:close()
  end
  self:refresh()
end

--- Go to the home page.
function Navigator:home()
  self.browser:close()
  self.stack = { "home" }
  self.scope, self.only, self.offsets = "room", false, {}
  self:refresh()
end

--- Send a device a command.
--- @param device integer The device.
--- @param command string The command.
--- @param params? table<string, any> Its parameters.
local function send(device, command, params)
  log:info("Device %s <- %s %s", device, command, params or "")
  SendToDevice(device, command, params or {})
end

--- A row was touched.
--- @param id string The row's id.
function Navigator:select(id)
  local kind, device, rest = id:match("^(%a+):(%d+):?(.*)$")
  local target = tonumber(device)
  local top = self.stack[#self.stack]
  if id == "scope:room" or id == "scope:all" then
    self.scope, self.offsets = id == "scope:all" and "all" or "room", {}
  elseif id == "filter:on" then
    self.only, self.offsets = not self.only, {}
  elseif id == "page:more" or id == "page:previous" then
    local step = id == "page:more" and PAGE_ROWS or -PAGE_ROWS
    self.offsets[top] = math.max(0, (self.offsets[top] or 0) + step)
  elseif (id == "lights" or id == "scenes") and (top == "lights" or top == "scenes") then
    -- The two are tabs of one page: the other takes its place.
    self.stack[#self.stack] = id
    self:refresh()
  elseif id == "rooms" and self:switchable() then
    self.building = nil
    self:show("rooms")
  elseif kind == "building" and top == "buildings" and self:switchable() then
    self.building, self.stack[#self.stack], self.offsets = target, "rooms", {}
    self:refresh()
  elseif
    id == "settings"
    or id == "theme"
    or id == "accent"
    or id == "screensaver"
    or id == "saverafter"
    or id == "returnafter"
    or id == "rotation"
    or id == "calibrate"
  then
    self:show(id)
  elseif id:match("^theme:") then
    for _, name in ipairs(THEME_ORDER) do
      if id == "theme:" .. Navigator.THEMES[name].id then
        self:keep("theme", name)
      end
    end
  elseif id == "accent:theme" then
    self:keep("accent", nil)
  elseif id:match("^accent:") then
    for _, accent in ipairs(ACCENTS) do
      if id == "accent:" .. accent.name:lower() then
        self:keep("accent", accent.name)
      end
    end
  elseif id:match("^screensaver:") then
    for _, saver in ipairs(SAVERS) do
      if id == "screensaver:" .. saver.id then
        self:keep("saver", saver.id)
      end
    end
  elseif id:match("^saverafter:") then
    for _, seconds in ipairs(SAVER_AFTER) do
      if id == "saverafter:" .. seconds then
        self:keep("saverAfter", seconds)
      end
    end
  elseif id:match("^returnafter:") then
    for _, seconds in ipairs(RETURN_AFTER) do
      if id == "returnafter:" .. seconds then
        self:keep("returnAfter", seconds)
      end
    end
  elseif id:match("^rotation:") then
    for _, degrees in ipairs(ROTATIONS) do
      if id == "rotation:" .. degrees then
        self:keep("rotation", degrees)
      end
    end
  elseif id == "setting:tiles" then
    self:keep("tileStatus", not self:tileStatus())
  elseif id == "setting:clock" then
    self:keep("clock", not self:clock())
  elseif id == "setting:roomwallpapers" then
    self:keep("roomWallpapers", not self:roomWallpapers())
  elseif id:match("^chip:") then
    Chips.run(id:sub(6), self.room)
  elseif kind == "arm" then
    self:arm(target, rest)
  elseif kind == "disarm" then
    self:disarm(target)
  elseif kind == "room" and target == self.room then
    self:home()
  elseif kind == "room" and self:switchable() and self:placed(target) then
    -- The driver moves the room media with the panel, and the panel to the new room's home page.
    self.moved(target)
  elseif id == "browse:more" then
    self.browser:more()
  elseif id == "browse:previous" then
    self.browser:previous()
  elseif kind == "tab" then
    self.browser:selectTab(target)
  elseif kind == "item" then
    self.browser:selectItem(target)
  elseif kind == "choice" then
    self.browser:selectMenuItem(target)
  elseif SECTIONS[id] then
    -- A group with one thing in it opens that thing. Shades always list, as the list is where every room's are
    -- reached.
    if id == "comfort" and #self:thermostats() == 1 and #self:buttons("comfort") == 0 then
      self:show("thermostat:" .. self:thermostats()[1])
    elseif id == "lights" and #self:lights() == 0 then
      self:show("scenes")
    elseif id == "security" and #self:buttons("security") == 0 and #self:partitions() == 0 then
      self:show("sensors")
    elseif
      id == "security"
      and #self:buttons("security") == 0
      and #self:sensors("security") == 0
      and #self:partitions() == 1
    then
      self:show("partition:" .. self:partitions()[1])
    else
      self:show(id)
    end
  elseif id == "player" then
    if self.media:isOn() then
      self:show("player")
    end
  elseif id == "off" then
    self.starting = nil
    self.media:command("turn_off", {})
    self:home()
  elseif id == "lights:off" then
    for _, light in ipairs(self:lights()) do
      if lightState(light) then
        send(light, "OFF")
      end
    end
  elseif id == "shades:open" or id == "shades:close" then
    -- Every shade is sent, whatever it says of where it is, as its own Open and Close are.
    local action = id == "shades:open" and "open" or "close"
    for _, shade in ipairs(self:shades()) do
      send(shade, Shades.command(Shades.read(shade), action))
    end
  elseif kind == "source" then
    if not (self:services()[target] and self:browse(target)) then
      self:start(target)
    end
  elseif kind == "light" and self:hasLight(target) then
    send(target, "TOGGLE")
  elseif kind == "sensor" then
    -- A relay is switched; a contact only says what it is.
    local info = Sensors.read(target)
    if info ~= nil and info.relay then
      send(target, "TOGGLE")
    end
  elseif kind == "servicetab" then
    if not self:browse(target, rest) then
      log:warn("The room has no media service %s", target)
      return
    end
  elseif kind == "scene" then
    local agent = lightingAgent()
    if agent ~= nil then
      -- The agent reports nothing, so the page asks again while the loads move.
      send(agent, activeScenes()[target] and "DEACTIVATE_SCENE" or "ACTIVATE_SCENE", { SCENE_ID = target })
    end
  elseif kind == "button" and BUTTON_MENUS[rest] ~= nil then
    local listed = self:favored(target, "uibutton")
    for _, button in ipairs(self:buttons(rest)) do
      listed = listed or button == target
    end
    if not listed then
      log:warn("The room has no experience button %s under %s", target, rest)
      return
    end
    send(target, "Select", { Room = self.room, Menu = rest })
  elseif COMFORT_TABS[kind] and rest == "" and COMFORT_TABS[tostring(top):match("^(%a+):" .. device .. "$") or ""] then
    -- A thermostat's temperature, humidity, schedule and extras are tabs of one page: the one picked takes the
    -- place of the one shown.
    self.stack[#self.stack] = id
    self:refresh()
  elseif SCHEDULE_ROWS[kind] and self:hasThermostat(target) then
    self:scheduleSelect(kind, target, rest)
  elseif EXTRA_ROWS[kind] and self:hasThermostat(target) then
    self:extraSelect(kind, target, rest)
  elseif
    kind == "thermostat"
    or kind == "humidity"
    or Comfort.CHOICES[kind] ~= nil
    or kind == "shade"
    or kind == "partition"
  then
    self:show(kind .. ":" .. target)
  elseif (kind == "open" or kind == "close" or kind == "stop") and self:hasShade(target) then
    send(target, Shades.command(Shades.read(target), kind))
  elseif not self:choose(kind, target, rest) then
    log:warn("Nothing to select for '%s'", id)
    return
  end
  self:push()
end

--- Set a thermostat to one of the modes, fan modes, holds or presets it offers.
--- @param row string The first word of the touched row's id, as `mode`.
--- @param thermostat integer|nil The thermostat.
--- @param wanted string The mode, fan mode, hold or preset picked.
--- @return boolean chosen False when it is not something the thermostat offers.
function Navigator:choose(row, thermostat, wanted)
  if thermostat == nil or not self:hasThermostat(thermostat) then
    return false
  end
  for _, choice in pairs(Comfort.CHOICES) do
    if choice.row == row then
      for _, offered in ipairs(Comfort.read(thermostat)[choice.offered]) do
        if offered == wanted then
          send(thermostat, choice.command, { [choice.param] = wanted })
          self:back()
          return true
        end
      end
    end
  end
  return false
end

--- A touch on a thermostat's schedule: a day, an event or slot, Add, Copy, or a row of the pages they open.
--- @param kind string The first word of the row's id.
--- @param thermostat integer The thermostat.
--- @param rest string What follows the thermostat in the row's id.
function Navigator:scheduleSelect(kind, thermostat, rest)
  local info = Comfort.read(thermostat)
  local day = self:scheduleDay(thermostat)
  if kind == "day" and tonumber(rest) ~= nil then
    self.days[thermostat] = tonumber(rest) % 7
  elseif kind == "event" and rest ~= "" then
    local weekday, hour, minute, preset = rest:match("^(%d+):(%d+):(%d+):(.*)$")
    if weekday == nil then
      return
    end
    --- @type ScheduleEvent
    local event = { weekday = tonumber(weekday), hour = tonumber(hour), minute = tonumber(minute), preset = preset }
    self.draft = {
      thermostat = thermostat,
      weekday = event.weekday,
      hour = event.hour,
      minute = event.minute,
      new = false,
      event = event,
      preset = preset,
    }
    self:show("event:" .. thermostat)
  elseif kind == "slot" then
    local weekday, index = rest:match("^(%d+):(%d+)$")
    for _, slot in ipairs(Schedule.slots(thermostat)) do
      if slot.weekday == tonumber(weekday) and slot.index == tonumber(index) then
        self:draftSlot(thermostat, info, slot, false)
        self:show("event:" .. thermostat)
      end
    end
  elseif kind == "add" and info.canPreset then
    local presets = Schedule.presets(thermostat)
    if #presets == 0 then
      return
    end
    -- A new event starts five minutes from now, in the steps its time is set in.
    local now = os.date("*t", os.time() + 5 * 60)
    local minutes = math.ceil((now.hour * 60 + now.min) / MINUTE_STEP) * MINUTE_STEP % (24 * 60)
    self.draft = {
      thermostat = thermostat,
      weekday = day,
      hour = math.floor(minutes / 60),
      minute = minutes % 60,
      new = true,
      preset = presets[1].name,
    }
    self:show("event:" .. thermostat)
  elseif kind == "add" then
    local free = freeSlots(thermostat, day)
    if #free == 1 then
      self:draftSlot(thermostat, info, free[1], true)
      self:show("event:" .. thermostat)
    elseif #free > 1 then
      self:show("slots:" .. thermostat)
    end
  elseif kind == "pickslot" then
    for _, slot in ipairs(freeSlots(thermostat, day)) do
      if slot.index == tonumber(rest) then
        self:draftSlot(thermostat, info, slot, true)
        -- The slot set takes the place of the list it was picked from.
        self.stack[#self.stack] = "event:" .. thermostat
      end
    end
  elseif kind == "eventpreset" and self.draft ~= nil then
    self:show("eventpresets:" .. thermostat)
  elseif kind == "pickpreset" and self.draft ~= nil and self.draft.thermostat == thermostat then
    self.draft.preset = rest
    self:back()
  elseif kind == "save" and self.draft ~= nil and self.draft.thermostat == thermostat then
    self:saveDraft(info)
    self.draft = nil
    self:back()
  elseif kind == "remove" and self.draft ~= nil and self.draft.thermostat == thermostat then
    self:removeDraft()
    self.draft = nil
    self:back()
  elseif kind == "copy" and rest == "" then
    self.copyTo = {}
    self:show("copy:" .. thermostat)
  elseif kind == "copyday" and tonumber(rest) ~= nil then
    local weekday = tonumber(rest) % 7
    self.copyTo[weekday] = not self.copyTo[weekday] or nil
  elseif kind == "copyrun" then
    self:copyDay(thermostat, info, day)
    self.copyTo = {}
    self:back()
  end
end

--- Start setting one of a thermostat's slots.
--- @param thermostat integer The thermostat.
--- @param info ThermostatInfo What it reports.
--- @param slot ScheduleSlot The slot.
--- @param new boolean Whether it is a slot not in use, added to the day.
function Navigator:draftSlot(thermostat, info, slot, new)
  self.draft = {
    thermostat = thermostat,
    weekday = slot.weekday,
    hour = math.floor(slot.time / 60) % 24,
    minute = slot.time % 60,
    new = new,
    slot = slot,
    heat = info.canHeat and slotDegrees(info, slot.heat, "heat") or nil,
    cool = info.canCool and slotDegrees(info, slot.cool, "cool") or nil,
  }
end

--- Step the hour, minute or a setpoint of the event or slot being set. The time goes round; the setpoints keep to the
--- thermostat's limits and stay as far apart as it keeps them, the other one pushed along.
--- @param kind string Of `hour`, `minute`, `slotheat` and `slotcool`.
--- @param direction integer 1 or -1.
function Navigator:stepDraft(kind, direction)
  local draft = self.draft
  if draft == nil then
    return
  end
  if kind == "hour" then
    draft.hour = (draft.hour + direction) % 24
  elseif kind == "minute" then
    draft.minute = (draft.minute + direction * MINUTE_STEP) % 60
  elseif (kind == "slotheat" and draft.heat ~= nil) or (kind == "slotcool" and draft.cool ~= nil) then
    local info = Comfort.read(draft.thermostat)
    if kind == "slotheat" then
      draft.heat = Comfort.step(info, "heat", draft.heat, direction)
      if draft.cool ~= nil and draft.cool - draft.heat < info.deadband then
        draft.cool = math.min(info.limits.cool.max, draft.heat + info.deadband)
        draft.heat = math.min(draft.heat, draft.cool - info.deadband)
      end
    else
      draft.cool = Comfort.step(info, "cool", draft.cool, direction)
      if draft.heat ~= nil and draft.cool - draft.heat < info.deadband then
        draft.heat = math.max(info.limits.heat.min, draft.cool - info.deadband)
        draft.cool = math.max(draft.cool, draft.heat + info.deadband)
      end
    end
  end
end

--- What to send of a slot's setpoint: what it holds, unless the setpoint set moved from what was shown of it by
--- half a step or more, so that a slot saved untouched keeps what it holds.
--- @param info ThermostatInfo What the thermostat reports.
--- @param value number|nil The setpoint set, in the thermostat's scale.
--- @param tenths integer|nil What the slot holds, in tenths of a kelvin.
--- @param kind "heat"|"cool" The setpoint.
--- @return integer|nil tenths The setpoint to send, in tenths of a kelvin.
local function kept(info, value, tenths, kind)
  local shown = slotDegrees(info, tenths, kind)
  if value == nil or (shown ~= nil and math.abs(value - shown) < info.limits[kind].step / 2) then
    return tenths
  end
  return Schedule.toKelvin(value, info.fahrenheit)
end

--- Send the event or slot being set: an event added or moved to its new time, or a slot with its time and setpoints,
--- in use.
--- @param info ThermostatInfo What the thermostat reports.
function Navigator:saveDraft(info)
  local draft = self.draft
  if draft == nil then
    return
  end
  if draft.slot ~= nil then
    local slot = draft.slot
    send(draft.thermostat, "UPDATE_SCHEDULE_ENTRIES", {
      ENTRIES = Schedule.update({
        {
          weekday = slot.weekday,
          index = slot.index,
          time = draft.hour * 60 + draft.minute,
          enabled = true,
          heat = kept(info, draft.heat, slot.heat, "heat"),
          cool = kept(info, draft.cool, slot.cool, "cool"),
        },
      }),
    })
  elseif draft.new then
    send(draft.thermostat, "PRESET_EVENT_ADD", {
      PRESET = draft.preset,
      WEEKDAY = draft.weekday,
      HOUR = draft.hour,
      MINUTE = draft.minute,
    })
  elseif draft.event ~= nil and (draft.hour ~= draft.event.hour or draft.minute ~= draft.event.minute) then
    send(draft.thermostat, "PRESET_EVENT_MODIFY", {
      PRESET = draft.event.preset,
      WEEKDAY = draft.event.weekday,
      HOUR = draft.event.hour,
      MINUTE = draft.event.minute,
      NEW_WEEKDAY = draft.event.weekday,
      NEW_HOUR = draft.hour,
      NEW_MINUTE = draft.minute,
    })
  end
end

--- Take the event or slot being set off the schedule: the event deleted, or the slot put out of use as it was.
function Navigator:removeDraft()
  local draft = self.draft
  if draft == nil or draft.new then
    return
  end
  if draft.slot ~= nil then
    local slot = draft.slot
    send(draft.thermostat, "UPDATE_SCHEDULE_ENTRIES", {
      ENTRIES = Schedule.update({
        {
          weekday = slot.weekday,
          index = slot.index,
          time = slot.time,
          enabled = false,
          heat = slot.heat,
          cool = slot.cool,
        },
      }),
    })
  elseif draft.event ~= nil then
    send(draft.thermostat, "PRESET_EVENT_DELETE", {
      PRESET = draft.event.preset,
      WEEKDAY = draft.event.weekday,
      HOUR = draft.event.hour,
      MINUTE = draft.event.minute,
    })
  end
end

--- Copy a day's schedule to the days picked, in place of what they had: each of their events deleted and the day's
--- added, or every slot of the day, in use or not, set on theirs.
--- @param thermostat integer The thermostat.
--- @param info ThermostatInfo What it reports.
--- @param day integer The weekday copied, 0 for Sunday.
function Navigator:copyDay(thermostat, info, day)
  local targets = {}
  for _, entry in ipairs(Schedule.DAYS) do
    if self.copyTo[entry.weekday] and entry.weekday ~= day then
      table.insert(targets, entry.weekday)
    end
  end
  if #targets == 0 then
    return
  end
  if info.canPreset then
    local events = Schedule.events(thermostat)
    local source = Schedule.of(events, day)
    for _, weekday in ipairs(targets) do
      for _, event in ipairs(Schedule.of(events, weekday)) do
        send(thermostat, "PRESET_EVENT_DELETE", {
          PRESET = event.preset,
          WEEKDAY = weekday,
          HOUR = event.hour,
          MINUTE = event.minute,
        })
      end
      for _, event in ipairs(source) do
        send(thermostat, "PRESET_EVENT_ADD", {
          PRESET = event.preset,
          WEEKDAY = weekday,
          HOUR = event.hour,
          MINUTE = event.minute,
        })
      end
    end
    return
  end
  local copies = {}
  for _, weekday in ipairs(targets) do
    for _, slot in ipairs(Schedule.of(Schedule.slots(thermostat), day)) do
      table.insert(copies, {
        weekday = weekday,
        index = slot.index,
        time = slot.time,
        enabled = slot.enabled,
        heat = slot.heat,
        cool = slot.cool,
      })
    end
  end
  send(thermostat, "UPDATE_SCHEDULE_ENTRIES", { ENTRIES = Schedule.update(copies) })
end

--- A touch on a thermostat's extras: its scale, a button, a switch, a list or one of the list's choices.
--- @param kind string The first word of the row's id.
--- @param thermostat integer The thermostat.
--- @param rest string What follows the thermostat in the row's id.
function Navigator:extraSelect(kind, thermostat, rest)
  if kind == "scale" then
    self:show("scales:" .. thermostat)
  elseif kind == "scalepick" and (rest == "FAHRENHEIT" or rest == "CELSIUS") then
    send(thermostat, "SET_SCALE", { SCALE = rest })
    self:back()
  elseif kind == "extra" then
    local item, entries = Extras.find(thermostat, rest)
    if item == nil then
      log:warn("Thermostat %s shows no extra %s", thermostat, rest)
    elseif item.type == "button" then
      self:sendExtra(thermostat, item, nil, entries)
    elseif item.type == "checkbox" or item.type == "switch" then
      local on = item.value:lower() == "true" or item.value == "1"
      self:sendExtra(thermostat, item, on and "false" or "true", entries)
    elseif item.type == "list" then
      self.extraList = item.id
      self:show("extralist:" .. thermostat)
    end
  elseif kind == "extrapick" and self.extraList ~= nil then
    local item, entries = Extras.find(thermostat, self.extraList)
    local entry = item ~= nil and item.items[tonumber(rest) or 0] or nil
    if entry ~= nil then
      self:sendExtra(thermostat, item, entry.value, entries)
      self:back()
    end
  end
end

--- A thermostat extra's number or slider set: a step up or down, or a value, kept to its limits and steps.
--- @param thermostat integer The thermostat.
--- @param id string The extra's id.
--- @param value string `+`, `-` or a number.
function Navigator:setExtra(thermostat, id, value)
  local item, entries = Extras.find(thermostat, id)
  if item == nil or not (item.type == "slider" or item.type:find("number") or item.type:find("ranged")) then
    log:warn("Thermostat %s has no extra %s to set", thermostat, id)
    return
  end
  local number = tonumber(value)
  if value == "+" or value == "-" then
    number = (tonumber(item.value) or item.min) + (value == "+" and 1 or -1) * item.step
  end
  if number == nil then
    return
  end
  number = math.floor((number - item.min) / item.step + 0.5) * item.step + item.min
  number = InRange(number, item.min, item.max)
  self:sendExtra(thermostat, item, Extras.number(item, number), entries)
end

--- Send a thermostat extra its new value, or a button its press. A command that carries a password's value is sent
--- and logged without its parameters.
--- @param thermostat integer The thermostat.
--- @param item Extra The extra.
--- @param value string|nil The new value, or nil for a button.
--- @param entries ExtraEntry[] The extras it is among, for the objects its parameters link to.
function Navigator:sendExtra(thermostat, item, value, entries)
  local command, params, secret = Extras.change(item, value, entries)
  if command == nil then
    log:warn("Thermostat %s extra %s has no command", thermostat, item.id)
    return
  end
  if secret then
    log:info("Device %s <- %s", thermostat, command)
    SendSecretToDevice(thermostat, command, params)
    return
  end
  send(thermostat, command, params)
end

--- Open a media service on its lists.
--- @param service integer|nil The media service.
--- @param tab? string The tab to open it on, by name.
--- @return boolean opened False when it is not one of the room's sources, or cannot be browsed.
function Navigator:browse(service, tab)
  for _, source in ipairs(self.media:allSources()) do
    if source.id == service and self.browser:open(self.room, service, source.video, tab) then
      -- Some services expect the navigator to select them in the room as it opens them.
      if toboolean(xmlText(GetDeviceData(service, "capabilities", "ui_selects_device"))) then
        self.media:select(source)
      end
      self:show("browse:" .. service)
      return true
    end
  end
  return false
end

--- Start a source and show the player. One that is already on is only shown.
--- @param device integer|nil The source.
function Navigator:start(device)
  for _, source in ipairs(self.media:allSources()) do
    if source.id == device then
      if device ~= self.media:selected() and device ~= self.media:playing() then
        self.media:select(source)
        self.starting = { name = source.name, deadline = os.time() + START_GRACE_S }
      end
      self.stack = { "home", "player" }
      self:refresh()
      return
    end
  end
  log:warn("The room has no source %s", device)
end

--- A row's second button was touched: open what is behind the row.
--- @param id string The row's id.
function Navigator:open(id)
  local kind, device = id:match("^(%a+):(%d+)$")
  if kind == "light" then
    self:show("light:" .. device)
    self:push()
  elseif kind == "item" then
    self.browser:openMenu(tonumber(device))
  else
    self:select(id)
  end
end

--- A value was set on a row.
--- @param id string The row's id.
--- @param value string|nil The value: a number, or `+` or `-` for a step.
function Navigator:set(id, value)
  local kind, device = id:match("^(%a+):(%d+)$")
  local target, number = tonumber(device), tonumber(value)
  local extraOf, extraId = id:match("^extra:(%d+):(.+)$")
  if extraOf ~= nil and self:hasThermostat(tonumber(extraOf)) then
    self:setExtra(tonumber(extraOf), extraId, value)
  elseif
    DRAFT_STEPS[kind]
    and (value == "+" or value == "-")
    and self.draft ~= nil
    and self.draft.thermostat == target
  then
    self:stepDraft(kind, value == "+" and 1 or -1)
    self:push()
  elseif id == "volume" and number ~= nil then
    self.media:command("volume_set", { volume_level = tostring(number / 100) })
  elseif (kind == "level" or kind == "light") and number ~= nil and self:hasLight(target) then
    send(target, "SET_LEVEL", { LEVEL = InRange(math.floor(number + 0.5), 0, 100) })
  elseif (kind == "position" or kind == "shade") and number ~= nil and self:hasShade(target) then
    send(target, Shades.command(Shades.read(target), "level", math.floor(number + 0.5)))
  elseif Comfort.SETPOINTS[kind] ~= nil and (value == "+" or value == "-") and self:hasThermostat(target) then
    self:step(kind, target, value == "+" and 1 or -1)
  elseif Comfort.SETPOINTS[kind] ~= nil and number ~= nil and self:hasThermostat(target) then
    self:setpointTo(kind, target, number)
  else
    log:warn("Nothing to set for '%s' (%s)", id, value)
  end
end

--- Step a setpoint by the thermostat's own step, within its limits. The steps of one touch after another are sent
--- to the thermostat as one.
--- @param kind string Of `heat`, `cool` and `single`.
--- @param thermostat integer The thermostat.
--- @param direction integer 1 or -1.
function Navigator:step(kind, thermostat, direction)
  local key = kind .. ":" .. thermostat
  local info = self:offering(kind, thermostat)
  if info ~= nil then
    self:propose(key, Comfort.step(info, kind, self.pending[key] or info.setpoints[kind], direction))
  end
end

--- Set a setpoint to a value, as a balloon dragged on the dial asks, held to the thermostat's step and limits.
--- @param kind string Of `heat`, `cool` and `single`.
--- @param thermostat integer The thermostat.
--- @param value number The value asked for, in the thermostat's scale.
function Navigator:setpointTo(kind, thermostat, value)
  local info = self:offering(kind, thermostat)
  if info ~= nil then
    self:propose(kind .. ":" .. thermostat, Comfort.snap(info, kind, value))
  end
end

--- A thermostat's state, when its mode uses the setpoint; nil, and a warning, when it does not.
--- @param kind string The setpoint, one of Comfort.SETPOINTS.
--- @param thermostat integer The thermostat.
--- @return ThermostatInfo|nil info What it reports, or nil.
function Navigator:offering(kind, thermostat)
  local info = Comfort.read(thermostat)
  local offered = Comfort.SETPOINTS[kind].humidity and Comfort.humiditySetpoints(info) or Comfort.setpoints(info)
  for _, setpoint in ipairs(offered) do
    if setpoint == kind then
      return info
    end
  end
  log:warn("Thermostat %s has no %s setpoint to set now", thermostat, kind)
  return nil
end

--- Show a setpoint at once and send it a moment later, with any others asked for meanwhile, so that one touch after
--- another reaches the thermostat as one change.
--- @param key string The setpoint and thermostat, as `heat:31`.
--- @param value number The value, in the thermostat's scale.
function Navigator:propose(key, value)
  self.pending[key] = value
  CancelTimer(SETPOINT_HOLD_TIMER)
  SetTimer(SETPOINT_TIMER, SETPOINT_DELAY_MS, function()
    for pending, setpoint in pairs(self.pending) do
      local which, id = pending:match("^(%a+):(%d+)$")
      local params = { SETPOINT = math.floor(setpoint + 0.5) }
      if not Comfort.SETPOINTS[which].humidity then
        params = { [Comfort.read(tonumber(id)).fahrenheit and "FAHRENHEIT" or "CELSIUS"] = setpoint }
      end
      send(tonumber(id), Comfort.SETPOINTS[which].command, params)
    end
    -- A thermostat that refuses the setpoint shows its own again.
    SetTimer(SETPOINT_HOLD_TIMER, SETPOINT_HOLD_MS, function()
      self.pending = {}
      self:push()
    end)
  end)
  self:push()
end

--- Carry out one action from the device.
--- @param name string The action without its `navigator.` prefix, as `select`.
--- @param data table<string, string> The action's data.
--- @return boolean handled False for an action it could not carry out.
function Navigator:action(name, data)
  if self.room == nil then
    log:warn("No room for %s", name)
    return false
  end
  local id = tostring(data.id or "")
  self.touched = os.time()
  if name == "select" then
    self:select(id)
  elseif name == "open" then
    self:open(id)
  elseif name == "set" then
    self:set(id, data.value)
  elseif name == "back" then
    self:back()
    self:push()
  elseif name == "home" then
    self:home()
    self:push()
  elseif name == "return" and self.returned ~= nil then
    self.returned()
  elseif name == "code" then
    self:coded(id, data.user_code)
    self:push()
  elseif name == "bypass" then
    self:bypassed(id, data.yes == "1")
    self:push()
  elseif name == "media" then
    return self.media:command(tostring(data.command or ""), data)
  elseif name == "key" or name == "button" then
    -- A key or button the source has its own command for goes to the source; any other key to the room.
    local key = tostring((name == "key" and data.key or data.id) or "")
    local _, _, sends = self:remote()
    local source = self.media:selected()
    if sends[key] ~= nil then
      log:info("Device %s <- %s", source, sends[key])
      SendToDevice(source, sends[key], {})
    elseif name == "key" and KEYS[key] ~= nil then
      self.media:roomCommand(KEYS[key])
    else
      log:warn("No %s '%s'", name, key)
      return false
    end
  else
    log:warn("Unknown action navigator.%s", name)
    return false
  end
  return true
end

return Navigator
