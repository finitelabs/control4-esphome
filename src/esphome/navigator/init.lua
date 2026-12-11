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
local Comfort = require("esphome.navigator.comfort")
local Favorites = require("esphome.navigator.favorites")
local MediaBrowser = require("esphome.navigator.media_browser")
local Pictures = require("esphome.navigator.pictures")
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
--- @field strip? NavigatorStripItem[] What sits in a strip under the page's title: tabs, a scope, a filter.
--- @field state? string
--- @field media? { title: string, artist: string, album: string, art?: string, icon?: string }
--- @field volume? integer
--- @field muted? boolean
--- @field can? string[]
--- @field keys? string[] The keys of the source's key pad: `pad`, `back`, `menu`, `info`, `guide`, `channels`.
--- @field buttons? NavigatorButton[] The source's own buttons, beside its key pad.
--- @field accent string The color the panel marks what is on with, as `#RRGGBB`.
--- @field theme "os3"|"x4" The look the panel draws in: Control4's OS 3 remotes', or the X4 app's.
--- @field rotation integer How far the panel turns its screen clockwise, in degrees: 0, 90, 180 or 270.
--- @field return_after? integer Seconds the panel is left untouched before it asks to go back to its own room.
--- @field saver? NavigatorSaver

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
--- @field saver? "off"|"clock"|"weather" What the screen saver shows.
--- @field saverAfter? integer Seconds the panel is left alone before it shows the screen saver.
--- @field rotation? integer How far the screen is turned clockwise, in degrees.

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
--- @field neededAgent integer|nil The Identity agent, while the page being built shows the room's favorites.
--- @field watchedAgent integer|nil The Identity agent listened to for a change of the room's favorites.
--- @field poll integer|nil How often to build the page again, for what no variable tells.
--- @field lists table<string, any> The room's lists, kept until the next page is opened.
--- @field pending table<string, number> Setpoints stepped on the panel and not yet reported by the thermostat.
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
--- Changes within this many milliseconds reach the device as one page.
local PUSH_DELAY = 40
--- A scene's state and an experience button's words are in no variable, so a page that shows them asks again:
--- often just after a touch, while the loads move, then less often, and rarely once the page has been left alone.
--- Seconds since the last touch, then milliseconds between asks.
local POLLS = { { 8, 1000 }, { 45, 3000 } }
local POLL_IDLE = 30000
--- How long a source may take to turn the room on before the player gives up on it.
local START_GRACE = 15
--- Setpoint steps this close together are sent as one.
local SETPOINT_DELAY = 1200
--- How long a stepped setpoint is shown before the thermostat's own is shown again.
local SETPOINT_HOLD = 5000

local PUSH_TIMER, POLL_TIMER = "NavigatorPush", "NavigatorPoll"
local SETPOINT_TIMER, SETPOINT_HOLD_TIMER = "NavigatorSetpoint", "NavigatorSetpointHold"
--- The project's clock may change its time zone's offset, at a change of daylight saving: the page is looked at again
--- this often for it.
local SAVER_TIMER, SAVER_CHECK = "NavigatorSaver", 15 * 60 * 1000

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

--- @param device integer
--- @param id integer
--- @return string
local function variable(device, id)
  local value = C4:GetDeviceVariable(device, id)
  return value ~= nil and tostring(value) or ""
end

--- @param device integer
--- @return string
local function nameOf(device)
  return (tostring(C4:GetDeviceDisplayName(device) or ""):gsub("%s+", " "))
end

--- @param value string
--- @return boolean
local function truthy(value)
  local text = value:lower()
  return text == "1" or text == "true"
end

--- The devices in one of the room's lists, in its order, without the list's special entries. The room leaves out
--- what Composer hides from its navigators.
--- @param room integer
--- @param list string As `LIGHT` or `COMFORT`.
--- @return { id: integer, type: string }[]
local function roomList(room, list)
  local devices = {}
  local reply = tostring(C4:SendUIRequest(room, "GET_" .. list .. "_DEVICES", {}) or "")
  for id, kind in reply:gmatch("<source><id>(%d+)</id><type>([%w_]+)</type>") do
    if not kind:match("^SPECIAL") then
      table.insert(devices, { id = tonumber(id), type = kind })
    end
  end
  return devices
end

--- What an experience button shows: the words beside its icon, and what its state gives as that icon.
--- @param button integer
--- @return string description, string icon
local function buttonState(button)
  local state = tostring(C4:SendUIRequest(button, "GetState", {}) or "")
  return XMLDecode(state:match("<icon_description>(.-)</icon_description>") or ""),
    XMLDecode(state:match("<icon>(.-)</icon>") or "")
end

--- Whether an experience button's driver declares a web view. Such a button is left out: the panel has nowhere to
--- show it. A driver often names its proxy on the declaration.
--- @param button integer
--- @return boolean
local function webView(button)
  return tostring(C4:GetDeviceData(button, "capabilities") or ""):find("<web_view_url[%s/>]") ~= nil
end

--- Whether a light can be set to a level: what it says of itself now, else what its driver declares (a dimmer,
--- or one that takes a level or a ramp).
--- @param light integer
--- @return boolean
local function dims(light)
  local now = variable(light, LIGHT.DYNAMIC_CAPABILITIES):match("<dimmer>(%a+)</dimmer>")
  if now ~= nil then
    return now:lower() == "true"
  end
  local capabilities = tostring(C4:GetDeviceData(light, "capabilities") or ""):lower()
  for _, capability in ipairs({ "dimmer", "set_level", "ramp_level" }) do
    if capabilities:find("<" .. capability .. ">true</" .. capability .. ">", 1, true) then
      return true
    end
  end
  return false
end

--- @param light integer
--- @return boolean on, integer level
local function lightState(light)
  local level = math.floor((tonumber(variable(light, LIGHT.LEVEL)) or 0) + 0.5)
  return truthy(variable(light, LIGHT.STATE)) or level > 0, level
end

--- The color a light reports, as its bulb is drawn: white for one that reports none.
--- @param light integer
--- @return string color As `#RRGGBB`.
local function lightColor(light)
  local saturation = tonumber(variable(light, LIGHT.SATURATION))
  if saturation == nil or saturation <= 0 then
    return "#FFFFFF"
  end
  local r, g, b = C4:ColorHSVtoRGB(tonumber(variable(light, LIGHT.HUE)) or 0, saturation, 100)
  return string.format("#%02X%02X%02X", r, g, b)
end

--- A temperature as the panel shows it: whole degrees, or halves where the thermostat counts in them.
--- @param value number|nil
--- @return string
local function degrees(value)
  if value == nil then
    return "--"
  end
  local text = value == math.floor(value) and string.format("%d", value) or string.format("%.1f", value)
  return text .. "\194\176"
end

--- A wait as the panel lists it.
--- @param seconds integer
--- @return string
local function minutes(seconds)
  local count = math.floor(seconds / 60)
  return count == 1 and "1 minute" or count .. " minutes"
end

--- @param publish fun(attribute: string, state: string)
--- @param media RoomMedia
--- @return Navigator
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
  instance.neededAgent = nil
  instance.watchedAgent = nil
  instance.poll = nil
  instance.lists = {}
  instance.pending = {}
  instance.starting = nil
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
--- @param room integer|nil
function Navigator:watch(room)
  if room == self.room then
    return
  end
  self:rest()
  self.room, self.building = room, nil
  self.stack, self.lists, self.pending, self.starting = { "home" }, {}, {}, nil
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
  if self.watchedAgent ~= nil then
    C4:UnregisterSystemEvent(C4SystemEvents.OnDataToUI, self.watchedAgent)
    self.watchedAgent = nil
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
  self.scope, self.only, self.offsets = "room", false, {}
  self.shown, self.sent = false, nil
end

--- The device imports the page: give it now.
function Navigator:imported()
  self.shown, self.sent = true, nil
  self:push()
end

--- Tell the panel to show its screen saver or to wake from it.
--- @param name "saver"|"wake"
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
--- @param device integer
--- @param id integer
function Navigator:need(device, id)
  self.needed[device .. ":" .. id] = { device, id }
end

--- Note an event of another device that changes what the page being built shows.
--- @param device integer
--- @param event integer
function Navigator:needEvent(device, event)
  self.neededEvents[device .. ":" .. event] = { device, event }
end

--- Listen to what the page shows, and to nothing else.
function Navigator:listen()
  if self.neededAgent ~= self.watchedAgent then
    if self.watchedAgent ~= nil then
      C4:UnregisterSystemEvent(C4SystemEvents.OnDataToUI, self.watchedAgent)
    end
    if self.neededAgent ~= nil then
      C4:RegisterSystemEvent(C4SystemEvents.OnDataToUI, self.neededAgent)
    end
    self.watchedAgent = self.neededAgent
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
    SetTimer(PUSH_TIMER, PUSH_DELAY, function()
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
--- @return NavigatorPage
function Navigator:page()
  self.needed, self.neededEvents, self.neededAgent, self.poll = {}, {}, nil, nil
  local page = self:build(self.stack[#self.stack])
  if page == nil then
    self.browser:close()
    self.stack, self.needed, self.neededEvents, self.neededAgent, self.poll = { "home" }, {}, {}, nil, nil
    page = self:homePage()
  end
  page.accent = self:accent()
  page.theme = Navigator.THEMES[self:theme()].id
  page.rotation = self:rotation()
  page.return_after = self.returnAfter
  page.saver = self:saver()
  if page.kind == "grid" and not self:tileStatus() then
    for _, row in ipairs(page.rows) do
      row.text = nil
    end
  end
  -- What is on shows along the bottom of a page, but for the player and the pages of the room's devices.
  local section = tostring(page.id):match("^[^:]*")
  if page.kind ~= "player" and not DEVICE_PAGES[section] and Comfort.CHOICES[section] == nil then
    page.now = self:now()
  end
  -- A page longer than a panel can take is given a part at a time, with a way to the rest at either end.
  if page.rows ~= nil and #page.rows > MAX_ROWS then
    local first = math.max(0, math.min(self.offsets[page.id] or 0, #page.rows - 1))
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

--- @param id string
--- @return NavigatorPage|nil page Nil when there is no such page any more.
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
--- @return table<integer, boolean>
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
--- @return NavigatorPlaces
function Navigator:places()
  if self.lists.places == nil then
    --- @type NavigatorPlaces
    local places = { rooms = {}, buildings = {}, of = {} }
    local building, floor, floorName, counted = nil, nil, "", {}
    local project = tostring(C4:GetProjectItems("LOCATIONS", "LIMIT_DEVICE_DATA", "NO_ROOT_TAGS") or "")
    for id, name, kind in project:gmatch("<item><id>(%d+)</id><name>([^<]*)</name><type>(%d+)</type>") do
      if kind == "3" then
        building = { id = tointeger(id), name = XMLDecode(name), floors = 0 }
      elseif kind == "4" then
        floor, floorName = id, XMLDecode(name)
      elseif kind == "8" then
        local room = tointeger(id)
        building = building or { id = 0, name = "", floors = 0 }
        places.of[room] = building.id
        local hidden = tonumber(tostring(C4:SendUIRequest(room, "IS_ROOM_HIDDEN_V2", {}) or ""):match(">(%d+)<"))
        if (hidden or 0) == 0 then
          table.insert(places.rooms, { room = room, floor = floorName, building = building.id })
          if places.buildings[#places.buildings] ~= building then
            table.insert(places.buildings, building)
          end
          local key = building.id .. ":" .. (floor or "")
          if not counted[key] then
            counted[key], building.floors = true, building.floors + 1
          end
        end
      end
    end
    self.lists.places = places
  end
  return self.lists.places
end

--- The rooms whose lights and shades All lists: those of this room's building, this one first. Every room's, where
--- this room is not in the project.
--- @return integer[]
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
--- @param room integer|nil
--- @return boolean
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
--- @return NavigatorBuilding|nil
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
--- @return boolean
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
--- @param locked boolean
function Navigator:lock(locked)
  self.locked = locked
  self:push()
end

--- Take the settings chosen on the panel before, and the theme it draws in until one is chosen on it.
--- @param settings NavigatorSettings|nil
--- @param theme string One of `Navigator.THEMES`; another is the first.
function Navigator:restore(settings, theme)
  self.settings = type(settings) == "table" and settings or {}
  self.defaultTheme = Navigator.THEMES[theme] ~= nil and theme or THEME_ORDER[1]
  Pictures.useTheme(Navigator.THEMES[self:theme()].id)
  SetTimer(SAVER_TIMER, SAVER_CHECK, function()
    self:later()
  end, true)
  self:later()
end

--- What keeps the settings chosen on the panel, told which one changed.
--- @param changed fun(settings: NavigatorSettings, name: string)
function Navigator:onSettings(changed)
  self.settingsChanged = changed
end

--- Keep a setting chosen on the panel.
--- @param name string
--- @param value any
function Navigator:keep(name, value)
  self.settings[name] = value
  Pictures.useTheme(Navigator.THEMES[self:theme()].id)
  if self.settingsChanged ~= nil then
    self.settingsChanged(self.settings, name)
  end
end

--- The look the panel draws in.
--- @return string
function Navigator:theme()
  local chosen = self.settings.theme
  return Navigator.THEMES[chosen] ~= nil and chosen or self.defaultTheme
end

--- Whether the panel draws as the X4 app does.
--- @return boolean
function Navigator:x4()
  return Navigator.THEMES[self:theme()].id == "x4"
end

--- The color the panel marks what is on with, and the name it lists it under: Theme for the theme's own.
--- @return string color As `#RRGGBB`.
--- @return string name
function Navigator:accent()
  for _, accent in ipairs(ACCENTS) do
    if accent.name == self.settings.accent then
      return accent.color, accent.name
    end
  end
  return Navigator.THEMES[self:theme()].accent, "Theme"
end

--- Whether tiles show their status under their names.
--- @return boolean
function Navigator:tileStatus()
  return self.settings.tileStatus ~= false
end

--- What the screen saver shows: the weather only while it comes from somewhere.
--- @return "off"|"clock"|"weather"
function Navigator:saverMode()
  local chosen = self.settings.saver
  if chosen == "off" or chosen == "clock" then
    return chosen
  end
  return self.weather ~= nil and "weather" or "clock"
end

--- Whether the screen saver shows the weather once it comes from somewhere.
--- @return boolean
function Navigator:wantsWeather()
  return self.settings.saver ~= "off" and self.settings.saver ~= "clock"
end

--- Seconds the panel is left alone before it shows the screen saver.
--- @return integer
function Navigator:saverAfter()
  for _, seconds in ipairs(SAVER_AFTER) do
    if seconds == self.settings.saverAfter then
      return seconds
    end
  end
  return DEFAULT_SAVER_AFTER
end

--- How far the screen is turned clockwise, in degrees.
--- @return integer
function Navigator:rotation()
  for _, degrees in ipairs(ROTATIONS) do
    if degrees == self.settings.rotation then
      return degrees
    end
  end
  return 0
end

--- What moves the panel to a room picked on it.
--- @param moved fun(room: integer)
function Navigator:onMove(moved)
  self.moved = moved
end

--- How long, in seconds, the panel may be left untouched before it asks to go back to its own room, or nil.
--- @param seconds integer|nil
function Navigator:setReturnAfter(seconds)
  self.returnAfter = seconds
  self:push()
end

--- What takes the panel back to its own room when it asks.
--- @param returned fun()
function Navigator:onReturn(returned)
  self.returned = returned
end

--- The rooms a list of lights or shades covers: this one, or every room of its building when the panel asked for all.
--- @return integer[]
function Navigator:scoped()
  return self.scope == "all" and self:rooms() or { self.room }
end

--- The devices one of a room's lists holds, less its experience buttons.
--- @param room integer
--- @param list string As `LIGHT` or `BLIND`.
--- @return integer[]
function Navigator:devices(room, list)
  local key = list .. ":" .. room
  if self.lists[key] == nil then
    self.lists[key] = {}
    for _, device in ipairs(roomList(room, list)) do
      if device.type ~= "UIButton" then
        table.insert(self.lists[key], device.id)
      end
    end
  end
  return self.lists[key]
end

--- The room's lights, in the room's order.
--- @return integer[]
function Navigator:lights()
  return self:devices(self.room, "LIGHT")
end

--- The fans among the room's lights: they are switched like a light, but are not one.
--- @return table<integer, boolean>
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
--- @return integer[]
function Navigator:shades()
  return self:devices(self.room, "BLIND")
end

--- The room's thermostats.
--- @return integer[]
function Navigator:thermostats()
  if self.lists.thermostats == nil then
    self.lists.thermostats = {}
    for _, device in ipairs(roomList(self.room, "COMFORT")) do
      if device.type == "Thermostat" then
        table.insert(self.lists.thermostats, device.id)
      end
    end
  end
  return self.lists.thermostats
end

--- The room's contacts and relays a navigator files under one of its menus, by name.
--- @param menu "security"|"comfort"|"watch"|"shades"
--- @return integer[]
function Navigator:sensors(menu)
  local key = "sensors:" .. menu
  if self.lists[key] == nil then
    local found = {}
    for _, device in ipairs(roomList(self.room, "CONTACTRELAY")) do
      local info = Sensors.read(device.id)
      if info ~= nil and info.menu == menu then
        table.insert(found, device.id)
      end
    end
    table.sort(found, function(a, b)
      return nameOf(a):lower() < nameOf(b):lower()
    end)
    self.lists[key] = found
  end
  return self.lists[key]
end

--- The room's favorites, in the order its users put them.
--- @return RoomFavorite[]
function Navigator:favorites()
  if self.lists.favorites == nil then
    self.lists.favorites = Favorites.read(self.room)
  end
  return self.lists.favorites
end

--- The experience buttons the room lists in one of its menus, less those with a web view.
--- @param menu string As `listen` or `comfort`.
--- @return integer[]
function Navigator:buttons(menu)
  local key = "buttons:" .. menu
  if self.lists[key] == nil then
    self.lists[key] = {}
    for _, device in ipairs(roomList(self.room, BUTTON_MENUS[menu])) do
      if device.type == "UIButton" and not webView(device.id) then
        table.insert(self.lists[key], device.id)
      end
    end
  end
  return self.lists[key]
end

--- Add a menu's experience buttons to a page's rows. A button's words change with no variable to tell, so a page
--- that shows any asks again.
--- @param menu string
--- @param rows NavigatorRow[]
function Navigator:buttonRows(menu, rows)
  for _, button in ipairs(self:buttons(menu)) do
    local description, icon = buttonState(button)
    table.insert(rows, {
      id = "button:" .. button .. ":" .. menu,
      kind = "action",
      icon = "buttons",
      image = Pictures.button(button, icon),
      label = nameOf(button),
      text = description ~= "" and description or nil,
    })
    self.poll = self:pace()
  end
end

--- How often a page asks again for what no variable tells: often just after a touch, then less, and rarely once
--- it has been left alone.
--- @return integer milliseconds
function Navigator:pace()
  local idle = os.time() - self.touched
  for _, pace in ipairs(POLLS) do
    if idle < pace[1] then
      return pace[2]
    end
  end
  return POLL_IDLE
end

--- The room's lighting scenes.
--- @return NavigatorScene[]
function Navigator:scenes()
  if self.lists.scenes == nil then
    self.lists.scenes = {}
    local reply = tostring(C4:SendToDevice(self.room, "GET_LIGHT_SCENES", {}) or "")
    for id, name in reply:gmatch("<item><id>(%d+)</id><name>(.-)</name>") do
      table.insert(self.lists.scenes, { id = tonumber(id), name = XMLDecode(name) })
    end
  end
  return self.lists.scenes
end

--- The Advanced Lighting agent, or nil.
--- @return integer|nil
local function lightingAgent()
  return tointeger((next(C4:GetDevicesByC4iName(ADVANCED_LIGHTING) or {})))
end

--- Which scenes are active, asked of the Advanced Lighting agent.
--- @return table<integer, boolean>
local function activeScenes()
  local active = {}
  local agent = lightingAgent()
  if agent ~= nil then
    local reply = tostring(C4:SendUIRequest(agent, "GET_SCENE_LIST", {}) or "")
    for scene in reply:gmatch("<scene_info>(.-)</scene_info>") do
      local id = tonumber(scene:match("<scene_id>(%d+)</scene_id>"))
      if id ~= nil then
        active[id] = truthy(scene:match("<is_active>(%a+)</is_active>") or "")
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
--- @return NavigatorNow|nil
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
--- @return NavigatorSaver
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
    clock24 = tostring(C4:GetProjectProperty("Use24HourClock") or ""):lower() == "true",
    offset = math.floor(os.difftime(os.time(here), os.time(utc)) + 0.5),
    weather = mode == "weather" and self.weather:reading() or nil,
    playing = self:now(),
  }
end

--- Where the screen saver's weather comes from: nowhere while it is nil.
--- @param weather Weather|nil
function Navigator:useWeather(weather)
  if weather ~= self.weather then
    self.weather = weather
    self:later()
  end
end

--- Whether a device is one of the room's favorites. A favorite may be a device of another room.
--- @param device integer
--- @param kind string What the favorite says it is: thermostat, shade.
--- @return boolean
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
--- @param group string
--- @return NavigatorRow|nil
function Navigator:groupRow(group)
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
    for _, light in ipairs(lights) do
      self:need(light, LIGHT.STATE)
      on = on + ((truthy(variable(light, LIGHT.STATE)) and not self:fans()[light]) and 1 or 0)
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
    if #self:sensors("security") == 0 and #self:buttons("security") == 0 then
      return nil
    end
    return { id = "security", kind = "nav", icon = "shield", image = Pictures.group("security"), label = "Security" }
  end
  return nil
end

--- A contact or relay as a row: what it says, and switched by a touch when it is a relay. Nil for one a navigator
--- does not show.
--- @param device integer
--- @return NavigatorRow|nil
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
--- @param favorite RoomFavorite
--- @return NavigatorRow|nil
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
--- @return NavigatorPage
function Navigator:homePage()
  local rows = {}
  self.neededAgent = Favorites.agent()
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
    local pills = {}
    for _, group in ipairs(GROUPS) do
      local row = self:groupRow(group)
      if row ~= nil then
        row.kind = "pill"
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
  }
end

--- The rooms the panel can be moved to: those of one building, this room's until another is picked from the list of
--- buildings, in the project's order, under their floors where it has more than one. This one is lit. Where the
--- project has more than one building, the building's name is the title. Nil when the panel stays in its own room.
--- @return NavigatorPage|nil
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
      table.insert(rows, {
        id = "room:" .. place.room,
        kind = "action",
        icon = "home",
        image = Pictures.room(),
        label = nameOf(place.room),
        on = place.room == self.room or nil,
      })
    end
  end
  local title = #places.buildings > 1 and building.name or "Rooms"
  return { id = "rooms", kind = "list", title = title, rows = rows }
end

--- The project's buildings, where it has more than one, in the project's order. This room's is lit. Nil when the
--- project has one, or the panel stays in its own room.
--- @return NavigatorPage|nil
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
--- @return NavigatorPage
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
--- @return NavigatorPage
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
  table.insert(
    rows,
    { id = "rotation", kind = "nav", icon = "rotate", label = "Rotation", text = self:rotation() .. "°" }
  )
  table.insert(rows, { id = "calibrate", kind = "nav", icon = "touch", label = "Calibrate Touch" })
  return { id = "settings", kind = "list", title = "Settings", rows = rows }
end

--- The colors the panel can mark what is on with, the one it marks with marked.
--- @return NavigatorPage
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
--- @return NavigatorPage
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
--- @return NavigatorPage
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

--- How far the screen can be turned, the turn it has marked.
--- @return NavigatorPage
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
--- @return NavigatorPage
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

--- Security: the room's locks and sensors, and the experience buttons filed under it.
--- @return NavigatorPage
function Navigator:securityPage()
  local rows = {}
  if #self:sensors("security") > 0 then
    table.insert(rows, {
      id = "sensors",
      kind = "nav",
      icon = "lock",
      image = Pictures.group("sensors"),
      label = "Locks & Sensors",
    })
  end
  self:buttonRows("security", rows)
  return { id = "security", kind = "grid", title = "Security", rows = rows }
end

--- The room's contacts and relays, by name.
--- @return NavigatorPage
function Navigator:sensorsPage()
  local rows = {}
  for _, device in ipairs(self:sensors("security")) do
    table.insert(rows, self:sensorRow(device))
  end
  return { id = "sensors", kind = "list", title = "Locks & Sensors", rows = rows }
end

--- The temperature the Comfort tile shows: that of the thermostat the room takes its temperature from, else of the
--- first of its thermostats that reports one. None when the room is set to hide its temperature.
--- @return string|nil
function Navigator:roomTemperature()
  local thermostat = self:roomThermostat()
  return thermostat ~= nil and degrees(Comfort.temperature(thermostat)) or nil
end

--- What the room's temperature is read from: the thermostat bound to the room. None when the room has none bound, or
--- is set to hide its temperature.
--- @return integer|nil
function Navigator:roomThermostat()
  if tostring(C4:SendUIRequest(self.room, "IS_TEMP_HIDDEN", {}) or ""):find(">1<", 1, true) then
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
--- @param row NavigatorRow
--- @param thermostat integer
--- @return NavigatorRow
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
--- @param video boolean
--- @return NavigatorPage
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
--- @return string|nil address
function Navigator:sourcePicture()
  local source = self.media:playing()
  return source > 0 and Pictures.source(source, Pictures.COVER) or nil
end

--- The remote of the source that is watched: the keys of its key pad, its own buttons, and what each of those
--- sends, by the key or the button's id. Nothing for a source that is listened to.
--- @return string[] keys `pad` for the direction pad, `back`, `menu`, `info`, `guide` and `channels`.
--- @return NavigatorButton[] buttons
--- @return table<string, string> sends
function Navigator:remote()
  local media = self.media
  local keys, buttons, sends = {}, {}, {}
  local source = media:selected()
  if not media:isVideo() or source <= 0 then
    return keys, buttons, sends
  end
  local remote = media.remote(source)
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
--- @return NavigatorPage|nil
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
    self.poll = 2000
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
--- @param service integer|nil
--- @return NavigatorPage|nil page Nil when the service is not being browsed any more.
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
    self.starting = { name = nameOf(self.browser.service), deadline = os.time() + START_GRACE }
    table.insert(self.stack, "player")
  end
  self:later()
end

--- Whether a media service's page is the one shown, or lies under the player.
--- @return boolean
function Navigator:browsing()
  for _, id in ipairs(self.stack) do
    if id:match("^browse:") then
      return true
    end
  end
  return false
end

--- What a media service sent its navigators, from the driver's OnDataToUI system event.
--- @param event string
function Navigator:systemEvent(event)
  self.browser:systemEvent(event)
  if self.watchedAgent == nil then
    return
  end
  -- The Identity agent tells its navigators when a room's favorites change.
  local device, name, room
  for _, param in ipairs(Select(C4:ParseXml(event), "ChildNodes") or {}) do
    local which = Select(param, "Attributes", "name")
    if which == "iddevice" then
      device = tonumber(param.Value)
    elseif which == "data" then
      local payload = Select(param, "ChildNodes", 1) or {}
      name = payload.Name
      for _, child in ipairs(payload.ChildNodes or {}) do
        if child.Name == "location_id" then
          room = tonumber(child.Value)
        end
      end
    end
  end
  if device == self.watchedAgent and Favorites.changed(name or "", room, self.room) then
    self:refresh()
    self:later()
  end
end

--- The strip under the title of a page of lights, scenes or shades: the tabs the page is one of, then whether it
--- lists this room or every room, and whether only what is on.
--- @param tab? "lights"|"scenes" The tab shown, for a page that is one of the lighting tabs.
--- @return NavigatorStripItem[]|nil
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
--- @param light integer
--- @return boolean on, integer level
function Navigator:watchLight(light)
  for _, id in ipairs({ LIGHT.STATE, LIGHT.LEVEL, LIGHT.HUE, LIGHT.SATURATION }) do
    self:need(light, id)
  end
  return lightState(light)
end

--- The lights: this room's, or every room's under a heading for each, and only those that are on when the panel
--- asked for that.
--- @return NavigatorPage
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
  -- All Off leads this room's list and stays there: in reach however long the list is, and no row moves when the
  -- last light goes off. It is this room's, so it is not offered over every room's lights, nor for one light, whose
  -- own row does the same.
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
--- @param light integer|nil
--- @return NavigatorPage|nil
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

--- @return NavigatorPage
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

--- @return NavigatorPage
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

--- @param thermostat integer|nil
--- @return boolean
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
--- @param thermostat integer|nil
--- @return NavigatorPage|nil
function Navigator:thermostatPage(thermostat)
  if thermostat == nil or not self:hasThermostat(thermostat) then
    return nil
  end
  for _, id in ipairs(Comfort.WATCHED) do
    self:need(thermostat, id)
  end
  local info = Comfort.read(thermostat)
  local page = { id = "thermostat:" .. thermostat, kind = "list", title = nameOf(thermostat) }
  page.rows = {
    {
      kind = "value",
      icon = "thermostat",
      label = "Temperature",
      text = degrees(info.connected and info.temperature or nil),
    },
  }
  -- An offline thermostat shows nothing it cannot answer for.
  if not info.connected then
    return page
  end
  local rows = page.rows
  if info.humidity ~= nil then
    table.insert(rows, { kind = "value", label = "Humidity", text = string.format("%d%%", info.humidity) })
  end
  if info.state ~= "" then
    table.insert(rows, { kind = "value", label = "Status", text = info.state })
  end
  if info.message ~= "" then
    table.insert(rows, { kind = "value", label = info.message })
  end
  for _, what in ipairs({ "modes", "fans", "holds", "presets" }) do
    local choice = Comfort.CHOICES[what]
    local offered, current = info[choice.offered], info[choice.current]
    -- The mode shows whenever the thermostat reports one, with the others to choose from if it has any. A fan,
    -- hold or preset row shows only when there is a choice to make.
    if what == "modes" and current == "" then
      offered = {}
    end
    if #offered > 1 then
      table.insert(rows, {
        id = what .. ":" .. thermostat,
        kind = "nav",
        label = choice.title,
        text = current ~= "" and current or nil,
      })
    elseif what == "modes" and current ~= "" then
      table.insert(rows, { kind = "value", label = choice.title, text = current })
    end
  end
  for _, kind in ipairs(Comfort.setpoints(info)) do
    local key = kind .. ":" .. thermostat
    if self.pending[key] == info.setpoints[kind] then
      self.pending[key] = nil
    end
    table.insert(rows, {
      id = key,
      kind = "stepper",
      icon = Comfort.SETPOINTS[kind].icon,
      label = Comfort.SETPOINTS[kind].label,
      text = degrees(self.pending[key] or info.setpoints[kind]),
    })
  end
  return page
end

--- What a thermostat offers of one thing (its modes, fan modes, holds or presets), the one in use marked. Nil when
--- the room no longer lists the thermostat.
--- @param what string As `modes` or `fans`.
--- @param thermostat integer|nil
--- @return NavigatorPage|nil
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

--- @return NavigatorPage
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
          row.level = math.max(row.min, math.min(row.max, Shades.target(info) or info.level or row.min))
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
--- @param light integer|nil
--- @return boolean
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

--- @param shade integer|nil
--- @return boolean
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
--- @param shade integer|nil
--- @return NavigatorPage|nil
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
    local level = math.max(low, math.min(high, Shades.target(info) or info.level or low))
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
--- @param id string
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
    -- As on Control4's touchscreens, back from a building's rooms is the list of buildings.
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

--- @param device integer
--- @param command string
--- @param params? table<string, any>
local function send(device, command, params)
  log:info("Device %s <- %s %s", device, command, params or "")
  C4:SendToDevice(device, command, params or {})
end

--- A row was touched.
--- @param id string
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
  elseif id:match("^rotation:") then
    for _, degrees in ipairs(ROTATIONS) do
      if id == "rotation:" .. degrees then
        self:keep("rotation", degrees)
      end
    end
  elseif id == "setting:tiles" then
    self:keep("tileStatus", not self:tileStatus())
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
    -- A group with one thing in it goes straight to that: one thermostat, scenes with no lights, locks and
    -- sensors with no buttons beside them. Shades always list, as the list is where every room's are reached.
    if id == "comfort" and #self:thermostats() == 1 and #self:buttons("comfort") == 0 then
      self:show("thermostat:" .. self:thermostats()[1])
    elseif id == "lights" and #self:lights() == 0 then
      self:show("scenes")
    elseif id == "security" and #self:buttons("security") == 0 then
      self:show("sensors")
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
  elseif kind == "thermostat" or Comfort.CHOICES[kind] ~= nil or kind == "shade" then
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
--- @param thermostat integer|nil
--- @param wanted string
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

--- Open a media service on its lists.
--- @param service integer|nil
--- @param tab? string The tab to open it on, by name.
--- @return boolean opened False when it is not one of the room's sources, or cannot be browsed.
function Navigator:browse(service, tab)
  for _, source in ipairs(self.media:allSources()) do
    if source.id == service and self.browser:open(self.room, service, source.video, tab) then
      -- Some services expect the navigator to select them in the room as it opens them.
      local capabilities = tostring(C4:GetDeviceData(service, "capabilities") or ""):lower()
      if capabilities:find("<ui_selects_device>true</ui_selects_device>", 1, true) then
        self.media:select(source)
      end
      self:show("browse:" .. service)
      return true
    end
  end
  return false
end

--- Start a source and show the player. One that is already on is only shown.
--- @param device integer|nil
function Navigator:start(device)
  for _, source in ipairs(self.media:allSources()) do
    if source.id == device then
      if device ~= self.media:selected() and device ~= self.media:playing() then
        self.media:select(source)
        self.starting = { name = source.name, deadline = os.time() + START_GRACE }
      end
      self.stack = { "home", "player" }
      self:refresh()
      return
    end
  end
  log:warn("The room has no source %s", device)
end

--- A row's second button was touched: open what is behind the row.
--- @param id string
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
--- @param id string
--- @param value string|nil
function Navigator:set(id, value)
  local kind, device = id:match("^(%a+):(%d+)$")
  local target, number = tonumber(device), tonumber(value)
  if id == "volume" and number ~= nil then
    self.media:command("volume_set", { volume_level = tostring(number / 100) })
  elseif (kind == "level" or kind == "light") and number ~= nil and self:hasLight(target) then
    send(target, "SET_LEVEL", { LEVEL = math.max(0, math.min(100, math.floor(number + 0.5))) })
  elseif (kind == "position" or kind == "shade") and number ~= nil and self:hasShade(target) then
    send(target, Shades.command(Shades.read(target), "level", math.floor(number + 0.5)))
  elseif Comfort.SETPOINTS[kind] ~= nil and (value == "+" or value == "-") and self:hasThermostat(target) then
    self:step(kind, target, value == "+" and 1 or -1)
  else
    log:warn("Nothing to set for '%s' (%s)", id, value)
  end
end

--- Step a setpoint by the thermostat's own step, within its limits. The steps of one touch after another are sent
--- to the thermostat as one.
--- @param kind string Of `heat`, `cool` and `single`.
--- @param thermostat integer
--- @param direction integer 1 or -1.
function Navigator:step(kind, thermostat, direction)
  local key = kind .. ":" .. thermostat
  local info = Comfort.read(thermostat)
  local offered = false
  for _, setpoint in ipairs(Comfort.setpoints(info)) do
    offered = offered or setpoint == kind
  end
  if not offered then
    log:warn("Thermostat %s has no %s setpoint to set now", thermostat, kind)
    return
  end
  self.pending[key] = Comfort.step(info, kind, self.pending[key] or info.setpoints[kind], direction)
  CancelTimer(SETPOINT_HOLD_TIMER)
  SetTimer(SETPOINT_TIMER, SETPOINT_DELAY, function()
    for pending, setpoint in pairs(self.pending) do
      local which, id = pending:match("^(%a+):(%d+)$")
      local scale = Comfort.read(tonumber(id)).fahrenheit and "FAHRENHEIT" or "CELSIUS"
      send(tonumber(id), Comfort.SETPOINTS[which].command, { [scale] = setpoint })
    end
    -- A thermostat that refuses the setpoint shows its own again.
    SetTimer(SETPOINT_HOLD_TIMER, SETPOINT_HOLD, function()
      self.pending = {}
      self:push()
    end)
  end)
  self:push()
end

--- Carry out one action from the device.
--- @param name string The action without its `navigator.` prefix, as `select`.
--- @param data table<string, string>
--- @return boolean handled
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
  elseif name == "media" then
    return self.media:command(tostring(data.command or ""), data)
  elseif name == "key" or name == "button" then
    -- A key or button the source has its own command for goes to the source; any other key to the room.
    local key = tostring((name == "key" and data.key or data.id) or "")
    local _, _, sends = self:remote()
    local source = self.media:selected()
    if sends[key] ~= nil then
      log:info("Device %s <- %s", source, sends[key])
      C4:SendToDevice(source, sends[key], {})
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
