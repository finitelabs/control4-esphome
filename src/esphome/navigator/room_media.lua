--- Presents one Control4 room to an ESPHome device as a Home Assistant media player: the device imports its state
--- and attributes, and calls `media_player` actions on it.
---
--- State comes from the room's own variables and, for what plays through Digital Media, from its queue. The room's
--- media info also carries a streaming license and an access token, so only the fields shown are read from it and
--- it is never logged.

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
local log = require("lib.logging")
local Devices = require("esphome.navigator.devices")
local Pictures = require("esphome.navigator.pictures")

--- @class RoomMediaSource
--- @field id integer The source.
--- @field name string Its name, on one line.
--- @field type string What the room's list calls it, as `DIGITAL_AUDIO_SERVER`.
--- @field video boolean Selected with SELECT_VIDEO_DEVICE rather than SELECT_AUDIO_DEVICE.

--- One of a source's own buttons, sent to its proxy.
--- @class RoomMediaButton
--- @field id string Its id in the source's definition.
--- @field name string What it says.
--- @field command string What it sends the source.

--- What a source offers a remote.
--- @class RoomMediaRemote
--- @field transports table<string, boolean> Its transports and key pads, by Control4's names, as `SCAN_FWD` or `DPAD`.
--- @field buttons RoomMediaButton[] Its own buttons, in its order.

--- @class RoomMedia
--- @field publish fun(attribute: string, state: string) Gives the device one attribute's state.
--- @field onChange fun()|nil Called after any of the room's media variables changed.
--- @field room integer|nil The room being watched.
--- @field sources RoomMediaSource[]|nil The room's sources, once read.
--- @field sent table<string, string> What each attribute was last published as.
local RoomMedia = {}
RoomMedia.__index = RoomMedia

--- Room variables.
RoomMedia.VAR = {
  SELECTED_DEVICE = 1000,
  AUDIO_DEVICE = 1001,
  VIDEO_DEVICE = 1002,
  POWER_STATE = 1010,
  VOLUME = 1011,
  HAS_DISCRETE_VOLUME = 1016,
  IS_MUTED = 1018,
  MEDIA_INFO = 1031,
  PLAYING_AUDIO_DEVICE = 1036,
}

--- The Digital Media agent, and its variable holding each queue's state and rooms.
RoomMedia.DIGITAL_MEDIA = 100002
RoomMedia.QUEUE_STATUS = 1006

--- The media player's state ("") and attributes, by Home Assistant's names.
RoomMedia.ATTRIBUTES = {
  "",
  "media_title",
  "media_artist",
  "media_album_name",
  "media_content_type",
  "entity_picture",
  "volume_level",
  "is_volume_muted",
  "source",
  "source_list",
  "supported_features",
}

--- Home Assistant's media player feature bits.
local FEATURE = {
  PAUSE = 1,
  VOLUME_SET = 4,
  VOLUME_MUTE = 8,
  PREVIOUS_TRACK = 16,
  NEXT_TRACK = 32,
  TURN_OFF = 256,
  VOLUME_STEP = 1024,
  SELECT_SOURCE = 2048,
  STOP = 4096,
  PLAY = 16384,
}

RoomMedia.FEATURE = FEATURE

--- The feature each transport a source lists stands for.
local TRANSPORT_FEATURES = {
  PLAY = FEATURE.PLAY,
  PAUSE = FEATURE.PAUSE,
  STOP = FEATURE.STOP,
  SKIP_FWD = FEATURE.NEXT_TRACK,
  SKIP_REV = FEATURE.PREVIOUS_TRACK,
}

--- What Digital Media does: it plays, pauses and skips.
local PLAYER_FEATURES = FEATURE.PLAY + FEATURE.PAUSE + FEATURE.NEXT_TRACK + FEATURE.PREVIOUS_TRACK

--- The transports a source has when it lists none, by its kind of device: a player, a disc player or a music service
--- plays, pauses and skips, one that is watched has a direction pad, and a cable or satellite box has channels too.
--- Any other kind, from an experience button to a tuner, has none.
local PROXY_TRANSPORTS = {
  media_player = "PLAY PAUSE SKIP_FWD SKIP_REV DPAD",
  dvd = "PLAY PAUSE SKIP_FWD SKIP_REV DPAD",
  vcr = "PLAY PAUSE SKIP_FWD SKIP_REV DPAD",
  media_service = "PLAY PAUSE SKIP_FWD SKIP_REV",
  cd = "PLAY PAUSE SKIP_FWD SKIP_REV",
  discchanger = "PLAY PAUSE SKIP_FWD SKIP_REV",
  tv = "DPAD",
  plasma = "DPAD",
  projector = "DPAD",
  cable = "DPAD CH_UP_DN",
  satellite = "DPAD CH_UP_DN",
}

--- The buttons of a cable or satellite box that lists none.
local BOX_BUTTONS = {
  { id = "GUIDE", name = "Guide", command = "GUIDE" },
  { id = "INFO", name = "Info", command = "INFO" },
}
local BOXES = { cable = true, satellite = true }

--- Actions that are one room command with no value.
local ROOM_COMMANDS = {
  volume_up = "PULSE_VOL_UP",
  volume_down = "PULSE_VOL_DOWN",
  media_play = "PLAY",
  media_pause = "PAUSE",
  media_stop = "STOP",
  media_next_track = "SKIP_FWD",
  media_previous_track = "SKIP_REV",
  turn_off = "ROOM_OFF",
}

--- Source list entries that are not sources a panel can pick.
local NOT_A_SOURCE = { SPECIAL_AUDIO = true, UIButton = true, DIGITAL_AUDIO_CLIENT = true }

--- The driver whose only job is adding music services. That takes a keyboard, so it is no source for a panel.
local ADDS_SERVICES = "AddMusic.c4z"

--- Creates a new instance of the RoomMedia class, watching no room.
--- @param publish fun(attribute: string, state: string) Gives the device one attribute's state.
--- @return RoomMedia media A new instance of the RoomMedia class.
function RoomMedia:new(publish)
  local instance = setmetatable({}, self)
  instance.publish = publish
  instance.onChange = nil
  instance.room = nil
  instance.sources = nil
  instance.sent = {}
  return instance
end

--- One of the watched room's variables.
--- @param id integer The variable.
--- @return string value Empty where there is no room or no value.
function RoomMedia:variable(id)
  local value = self.room ~= nil and C4:GetDeviceVariable(self.room, id) or nil
  return value ~= nil and tostring(value) or ""
end

--- Watch a room, moving the listeners from the one watched before.
--- @param room integer|nil The room; nil to watch none.
function RoomMedia:watch(room)
  if room == self.room then
    return
  end
  OWVC.suppressDebug = OWVC.suppressDebug or {}
  if self.room ~= nil then
    for _, id in pairs(self.VAR) do
      UnregisterVariableListener(self.room, id)
    end
    OWVC.suppressDebug[self.room] = nil
  end
  self.room, self.sources, self.sent = room, nil, {}
  if room == nil then
    return
  end
  -- The handler's own debug output would print the media info whole.
  OWVC.suppressDebug[room] = { [self.VAR.MEDIA_INFO] = true }
  log:info("Watching room %s (%s)", room, C4:GetDeviceDisplayName(room))
  local changed = function()
    self:push()
    if self.onChange ~= nil then
      self.onChange()
    end
  end
  for _, id in pairs(self.VAR) do
    RegisterVariableListener(room, id, changed)
  end
  RegisterVariableListener(self.DIGITAL_MEDIA, self.QUEUE_STATUS, changed)
end

--- A document's tree.
--- @param xml string The document.
--- @return table<string, any> tree Each element by its name, as ParseXml gives it; empty where it is not one.
local function parse(xml)
  local ok, tree = pcall(ParseXml, xml)
  return ok and type(tree) == "table" and tree or {}
end

--- The text of an element, the first one's where it repeats.
--- @param value any The element, as ParseXml gives it.
--- @return string|nil text Empty for an empty element; nil where there is none.
local function text(value)
  if type(value) == "table" then
    value = value[1] or (next(value) == nil and "" or nil)
  end
  return type(value) == "string" and value or nil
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

--- One field of the room's media info. The rest of it is never read out: it holds secrets.
--- @param field string The field, as `title`.
--- @return string value Empty where it has none.
function RoomMedia:mediaField(field)
  local _, info = next(parse(self:variable(self.VAR.MEDIA_INFO)))
  return type(info) == "table" and text(info[field]) or ""
end

--- The state of the Digital Media queue the room is in: "Play", "Pause", or nil when it is in none.
--- @return string|nil state As the queue gives it.
function RoomMedia:queueState()
  local raw = tostring(C4:GetDeviceVariable(self.DIGITAL_MEDIA, self.QUEUE_STATUS) or "")
  for _, queue in ipairs(each(Select(parse(raw), "queues", "queue"))) do
    for _, id in ipairs(each(Select(queue, "rooms", "id"))) do
      if tonumber(text(id)) == self.room then
        return text(queue.state)
      end
    end
  end
  return nil
end

--- A source's variables that say what it offers a remote, by name.
--- @param device integer The source.
--- @return table<string, string> variables Their values, by name.
local function transportVariables(device)
  local found = {}
  for _, variable in pairs(C4:GetDeviceVariables(device) or {}) do
    local name = tostring(Select(variable, "name") or "")
    if name:match("^TRANSPORTS_") then
      found[name] = tostring(Select(variable, "value") or "")
    end
  end
  return found
end

--- The buttons a source's definition of its transports gives it: those its list of buttons names, else the
--- definition's own choice, else every one. Only buttons sent to the source itself are kept.
--- @param definition string The source's TRANSPORTS_DEFINITION, as XML or as XML escaped into text.
--- @param chosen string|nil The source's TRANSPORTS_BUTTONS, as `HOME,MENU`.
--- @return RoomMediaButton[] buttons In the order they are shown.
local function definedButtons(definition, chosen)
  if not definition:find("<button_bar", 1, true) then
    definition = XMLDecode(definition)
  end
  local tree = parse(definition)
  local _, root = next(tree)
  local bar = tree.button_bar or Select(root, "button_bar") or {}
  local defined, order = {}, {}
  for _, button in ipairs(each(Select(bar, "buttons", "button"))) do
    local id = text(Select(button, "id")) or ""
    local command = text(Select(button, "command")) or ""
    local kind = (text(Select(button, "type")) or "PROXY"):upper()
    if not IsEmpty(id) and not IsEmpty(command) and kind == "PROXY" and defined[id] == nil then
      local name = text(Select(button, "name")) or ""
      defined[id] = { id = id, name = not IsEmpty(name) and name or id, command = command }
      table.insert(order, id)
    end
  end
  local listed = chosen or text(Select(bar, "default_buttons"))
  if listed ~= nil then
    order = {}
    for id in listed:gmatch("[^,%s]+") do
      table.insert(order, id)
    end
  end
  local buttons = {}
  for _, id in ipairs(order) do
    if defined[id] ~= nil then
      table.insert(buttons, defined[id])
      defined[id] = nil
    end
  end
  return buttons
end

--- What a source offers a remote: what it lists, else what its kind of device has.
--- @param device integer The source.
--- @return RoomMediaRemote remote What it offers.
function RoomMedia.remote(device)
  local variables = transportVariables(device)
  local transports, buttons = {}, {}
  local listed = variables.TRANSPORTS_SUPPORTED
  if listed ~= nil then
    for name in listed:gmatch("[%w_]+") do
      transports[name] = true
    end
    buttons = definedButtons(variables.TRANSPORTS_DEFINITION or "", variables.TRANSPORTS_BUTTONS)
  else
    local proxy = Devices.proxy(device)
    for name in (PROXY_TRANSPORTS[proxy] or ""):gmatch("[%w_]+") do
      transports[name] = true
    end
    -- A TV that says it changes channels has them.
    if transports.DPAD and not transports.CH_UP_DN then
      transports.CH_UP_DN = toboolean(GetDeviceData(device, "capabilities", "has_channel_up_down")) or nil
    end
    if BOXES[proxy] then
      buttons = BOX_BUTTONS
    end
  end
  return { transports = transports, buttons = buttons }
end

--- The transports of a remote, as feature bits.
--- @param remote RoomMediaRemote The source's remote.
--- @return integer features Home Assistant's feature bits.
local function transportFeatures(remote)
  local features = 0
  for name, feature in pairs(TRANSPORT_FEATURES) do
    if remote.transports[name] then
      features = features + feature
    end
  end
  return features
end

--- The room's sources: its listen list, then its watch list.
--- @return RoomMediaSource[] sources Empty where it has none.
function RoomMedia:readSources()
  local sources, seen = {}, {}
  local addsServices = C4:GetDevicesByC4iName(ADDS_SERVICES) or {}
  for _, list in ipairs({ { "LISTEN", false }, { "WATCH", true } }) do
    for _, entry in ipairs(Devices.inRoom(self.room, list[1], true)) do
      local device, kind = entry.id, entry.type
      local driver = C4:GetBoundProviderDevice(device, 5001)
      if not NOT_A_SOURCE[kind] and not seen[device] and not addsServices[driver] then
        seen[device] = true
        local name = C4:GetDeviceDisplayName(device)
        if not IsEmpty(name) then
          table.insert(sources, { id = device, name = (tostring(name):gsub("\n", " ")), type = kind, video = list[2] })
        end
      end
    end
  end
  log:debug("Room %s has %d sources", self.room, #sources)
  return sources
end

--- The room's sources, read once and kept until the device asks for the list again.
--- @return RoomMediaSource[] sources Empty where no room is watched.
function RoomMedia:allSources()
  if self.room == nil then
    return {}
  end
  self.sources = self.sources or self:readSources()
  return self.sources
end

--- The device the room has selected, or 0.
--- @return integer device 0 where none is.
function RoomMedia:selected()
  return tonumber(self:variable(self.VAR.SELECTED_DEVICE)) or 0
end

--- Whether the room has something on.
--- @return boolean on True while something is on.
function RoomMedia:isOn()
  return self.room ~= nil and (self:variable(self.VAR.POWER_STATE) == "1" or self:selected() > 0)
end

--- Whether what is on is watched rather than listened to.
--- @return boolean video True while what is on is watched.
function RoomMedia:isVideo()
  return self:isOn() and (tonumber(self:variable(self.VAR.VIDEO_DEVICE)) or 0) > 0
end

--- Whether the room's on-screen navigator is what is on, which leaves both the room's audio and video devices unset.
--- @return boolean onScreen True while the on-screen navigator is on.
function RoomMedia:isOnScreen()
  local selected = self:selected()
  local audio = tonumber(self:variable(self.VAR.AUDIO_DEVICE)) or 0
  return selected ~= 0 and audio == 0 and selected == (tonumber(C4:GetBoundProviderDevice(self.room, 6)) or 0)
end

--- Whether the room has something to watch on, which lights the Watch entry.
--- @return boolean watching True while something is on to watch on.
function RoomMedia:isWatching()
  return self.room ~= nil and ((tonumber(self:variable(self.VAR.VIDEO_DEVICE)) or 0) ~= 0 or self:isOnScreen())
end

--- Whether the room has something to listen to on, which lights the Listen entry.
--- @return boolean listening True while something is on to listen to on.
function RoomMedia:isListening()
  return self.room ~= nil and (tonumber(self:variable(self.VAR.AUDIO_DEVICE)) or 0) ~= 0
end

--- The source that is on: what plays through Digital Media is named by the room's playing audio device.
--- @return integer device 0 when nothing is on.
function RoomMedia:playing()
  local selected = self:selected()
  local playing = tonumber(self:variable(self.VAR.PLAYING_AUDIO_DEVICE)) or 0
  return self:isOn() and (selected == self.DIGITAL_MEDIA and playing > 0 and playing or selected) or 0
end

--- The state of the media player or of one of its attributes, as the device imports it.
--- @param attribute string "" for the player's own state.
--- @return string|nil state Nil for an attribute this does not have.
function RoomMedia:state(attribute)
  if self.room == nil then
    return nil
  end
  local selected = self:selected()
  local on = self:isOn()
  local digital = selected == self.DIGITAL_MEDIA

  if attribute == "" then
    if not on then
      return "off"
    end
    local queue = digital and self:queueState() or nil
    return queue == "Play" and "playing" or queue == "Pause" and "paused" or "on"
  elseif attribute == "media_title" then
    return on and self:mediaField("title") or ""
  elseif attribute == "media_artist" then
    return on and self:mediaField("artist") or ""
  elseif attribute == "media_album_name" then
    return on and self:mediaField("album") or ""
  elseif attribute == "media_content_type" then
    return not on and "" or self:isVideo() and "video" or "music"
  elseif attribute == "entity_picture" then
    -- The image address is Base64 in the media info; only one a device can fetch is passed on. A driver that keeps
    -- the art in a file of its own names it on the controller, which serves it.
    local ok, url = pcall(C4.Base64Decode, C4, on and self:mediaField("img") or "")
    return ok and type(url) == "string" and Pictures.address(url, true) or ""
  elseif attribute == "volume_level" then
    return string.format("%.2f", InRange(tonumber(self:variable(self.VAR.VOLUME)) or 0, 0, 100) / 100)
  elseif attribute == "is_volume_muted" then
    return self:variable(self.VAR.IS_MUTED) == "1" and "on" or "off"
  elseif attribute == "source" then
    local source = self:playing()
    -- As the source list names it, or it would match no entry there.
    return source > 0 and (tostring(C4:GetDeviceDisplayName(source) or ""):gsub("\n", " ")) or ""
  elseif attribute == "source_list" then
    local names = {}
    for _, source in ipairs(self:allSources()) do
      table.insert(names, source.name)
    end
    return table.concat(names, "\n")
  elseif attribute == "supported_features" then
    local features = FEATURE.TURN_OFF + FEATURE.VOLUME_STEP + FEATURE.VOLUME_MUTE + FEATURE.SELECT_SOURCE
    if self:variable(self.VAR.HAS_DISCRETE_VOLUME) == "1" then
      features = features + FEATURE.VOLUME_SET
    end
    -- A source lists its transports, or has those of its kind of device. Digital Media plays, pauses and skips.
    local transports = PLAYER_FEATURES
    if on and not digital and selected > 0 then
      transports = transportFeatures(RoomMedia.remote(selected))
    end
    return tostring(features + transports)
  end
  return nil
end

--- Give the device every attribute that changed since it was last given.
function RoomMedia:push()
  for _, attribute in ipairs(self.ATTRIBUTES) do
    local state = self:state(attribute)
    if state ~= nil and self.sent[attribute] ~= state then
      self.sent[attribute] = state
      self.publish(attribute, state)
    end
  end
end

--- The device imports an attribute: give it its state now.
--- @param attribute string The attribute, "" for the player's own state.
function RoomMedia:imported(attribute)
  if attribute == "source_list" then
    self.sources = nil
  end
  local state = self:state(attribute)
  if state ~= nil then
    self.sent[attribute] = state
    self.publish(attribute, state)
  end
end

--- The device connected again: it knows nothing it was given before.
function RoomMedia:forget()
  self.sent = {}
end

--- Send a command to the room.
--- @param command string The command.
--- @param params? table<string, any> Its parameters.
function RoomMedia:roomCommand(command, params)
  log:info("Room %s <- %s %s", self.room, command, params or "")
  SendToDevice(self.room, command, params or {})
end

--- Start one of the room's sources.
--- @param source RoomMediaSource The source.
function RoomMedia:select(source)
  self:roomCommand(source.video and "SELECT_VIDEO_DEVICE" or "SELECT_AUDIO_DEVICE", { deviceid = source.id })
end

--- Carry out one `media_player` action from the device.
--- @param name string The action without its `media_player.` prefix, as `volume_up`.
--- @param data table<string, string> The action's data, by Home Assistant's names.
--- @return boolean handled False for an action it could not carry out.
function RoomMedia:command(name, data)
  if self.room == nil then
    log:warn("No room for %s", name)
    return false
  end
  if ROOM_COMMANDS[name] ~= nil then
    self:roomCommand(ROOM_COMMANDS[name])
  elseif name == "volume_set" then
    local level = tonumber(data.volume_level)
    if level == nil then
      log:warn("volume_set needs a volume_level")
      return false
    end
    self:roomCommand("SET_VOLUME_LEVEL", { LEVEL = InRange(math.floor(level * 100 + 0.5), 0, 100) })
  elseif name == "volume_mute" then
    local muted = data.is_volume_muted
    if muted ~= nil then
      muted = toboolean(muted)
    end
    self:roomCommand(muted == nil and "MUTE_TOGGLE" or muted and "MUTE_ON" or "MUTE_OFF")
  elseif name == "media_play_pause" then
    -- A Digital Media queue says whether it is playing; any other source gets the toggle itself.
    local queue = self:queueState()
    local selected = self:selected()
    if selected == self.DIGITAL_MEDIA and queue ~= nil then
      self:roomCommand(queue == "Play" and "PAUSE" or "PLAY")
    elseif selected > 0 then
      log:info("Device %s <- PLAYPAUSE", selected)
      SendToDevice(selected, "PLAYPAUSE", {})
    end
  elseif name == "select_source" then
    local sources = self:allSources()
    local wanted = data.source
    local source = wanted == nil and sources[(tointeger(data.index) or -1) + 1] or nil
    for _, candidate in ipairs(sources) do
      if source == nil and candidate.name == wanted then
        source = candidate
      end
    end
    if source == nil then
      log:warn("No source '%s'", wanted or data.index)
      return false
    end
    self:select(source)
  else
    log:warn("Unknown action media_player.%s", name)
    return false
  end
  return true
end

return RoomMedia
