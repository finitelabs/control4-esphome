--- Browses a media service for a panel: its tabs, its lists and what an item offers.
---
--- The controller's media library reads the service's screens (`C4:UICoreInitMSP`). This passes the library's commands to
--- the service and the service's answers back to the library, and turns what the library then reports into plain
--- rows. What a service sends can hold addresses with credentials in them, so none of it is logged.

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
local log = require("lib.logging")
--#ifdef DRIVERCENTRAL
local diagnostics = require("lib.diagnostics")
--#endif

--- The library's object for one service, and the objects it hands out. They are userdata with methods only.
--- @alias MediaLibrary userdata
--- @alias MediaLibraryPart userdata

--- @class MediaBrowserRow
--- @field index integer What to select it by.
--- @field label string What it says.
--- @field sub string|nil A second line, as a track's artist.
--- @field image string|nil The address of its picture, as the service gives it: its artwork.
--- @field header boolean|nil A heading between rows, not to be touched.
--- @field link boolean|nil Opens another list rather than playing.
--- @field menu boolean|nil Has a menu of its own.

--- @class MediaBrowserView
--- @field key string Changes whenever the rows are another list's.
--- @field level "loading"|"tabs"|"items"|"menu"|"details"|"notice"|"empty" What kind of list it is.
--- @field title string|nil A heading over the rows.
--- @field rows MediaBrowserRow[] The rows, in order.
--- @field previous boolean Earlier rows of the same list can be shown.
--- @field more boolean Later rows of the same list can be shown.

--- @class MediaBrowserNotice
--- @field title string Its heading; empty for none.
--- @field message string What it says.

--- What the library says of the screen it moved to.
--- @class MediaScreenEvent
--- @field event_type string As `Goto`, `Push`, `Pop` or `Clear`.
--- @field location string Where it went, as `nowplaying` or `back`.

--- One screen of the open tab, kept so that going back shows it again at once.
--- @class MediaBrowserScreen
--- @field depth integer How deep the library counts it, which is not always how deep it is here.
--- @field list MediaLibraryPart|nil Its list, for a screen that is one.
--- @field loaded boolean Whether the list has said what it holds.
--- @field offset integer The first item shown of the list.
--- @field title string|nil A details screen's title.
--- @field action MediaLibraryPart|nil What a details screen offers to play.
--- @field text string[]|nil A details screen's paragraphs.

--- @class MediaBrowser
--- @field onChange fun() Called when what it shows changed.
--- @field onPlaying fun() Called when the service went to what is playing.
--- @field room integer|nil The room it is browsed for.
--- @field service integer|nil The service being browsed.
--- @field library MediaLibrary|nil The library's object for the service.
--- @field navId string|nil The name the library gave itself, which the service's answers carry.
--- @field tabs MediaLibraryPart[]|nil The service's tabs, once it listed them.
--- @field tab integer|nil The tab that is open.
--- @field screens MediaBrowserScreen[] The open tab's screens, the one shown last.
--- @field menu MediaLibraryPart[]|nil An item's menu, while it is open.
--- @field notice MediaBrowserNotice|nil Something the service said, while it is shown.
local MediaBrowser = {}
MediaBrowser.__index = MediaBrowser

--- A list is shown this many items at a time, which is also how many the library fetches at once.
local WINDOW = 50
--- The library fetches no further than this.
local LIST_LIMIT = 1000
local LOCALE = "en-US"
--- A list that says nothing for this long is taken to be empty.
local LOAD_WAIT_MS = 3 * ONE_SECOND
local LOAD_TIMER = "MediaBrowserLoad"
--- A tab that needs a keyboard, which a panel has none of.
local SETTINGS_TAB = "Settings"
--- An item's picture is asked for at this many pixels a side, a little more than a panel's row draws it.
local PICTURE = 64
--- What the library gives for an item with no picture.
local NO_PICTURE = { [""] = true, none = true, ["Not Implemented"] = true }

--- Run something on the library. It is not ours and not documented, so nothing it raises may stop the driver.
--- @param what string What is being done, for the log.
--- @param action fun(): any What is run.
--- @return any|nil result Nil when it failed.
local function try(what, action)
  local ok, result = pcall(action)
  if not ok then
    log:warn("Media library: %s failed; %s", what, result)
    --#ifdef DRIVERCENTRAL
    diagnostics:captureError(tostring(result), nil, "Navigator.MediaLibrary")
    --#endif
    return nil
  end
  return result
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

--- Creates a new instance of the MediaBrowser class, browsing nothing.
--- @param onChange fun() Called when what it shows changed.
--- @param onPlaying fun() Called when the service went to what is playing.
--- @return MediaBrowser browser A new instance of the MediaBrowser class.
function MediaBrowser:new(onChange, onPlaying)
  local instance = setmetatable({}, self)
  instance.onChange = onChange
  instance.onPlaying = onPlaying
  instance.screens = {}
  return instance
end

--- Whether a device is a media service: one that has screens to browse.
--- @param device integer The device.
--- @return boolean service True for a media service.
function MediaBrowser.isService(device)
  return (C4:GetDevicesByC4iName("media_service.c4i") or {})[device] ~= nil
end

--- Start browsing a service, ending whatever was browsed before.
--- @param room integer The room it is browsed for.
--- @param service integer The service.
--- @param video boolean Whether it is watched rather than listened to.
--- @param wanted? string The tab to open on, by name.
--- @return boolean started False where the library could not start.
function MediaBrowser:open(room, service, video, wanted)
  self:close()
  local library = try("starting", function()
    local capabilities = C4:GetDeviceData(service, "capabilities")
    return C4:UICoreInitMSP(room, LOCALE, capabilities, "XML", video and "Watch" or "Listen")
  end)
  if library == nil then
    return false
  end
  log:info("Browsing service %s in room %s", service, room)
  self.room, self.service, self.library = room, service, library
  library:OnCommand(function(_, command)
    self:send(command)
  end)
  library:OnRoomCommand(function(_, command)
    local name = try("reading a room command", function()
      return command:getName()
    end)
    if name ~= nil then
      log:info("Room %s <- %s", room, name)
      SendToDevice(room, name, {})
    end
  end)
  library:OnScreenEvent(function(_, event)
    self:screenEvent(event)
  end)
  library:OnNotification(function(_, notification)
    self:notification(notification)
  end)
  C4:RegisterSystemEvent(C4SystemEvents.OnDataToUI, service)
  try("asking for tabs", function()
    library:getTabs(function(_, tabs)
      self.tabs = tabs or {}
      local last = self.tabs[#self.tabs]
      if last ~= nil and tostring(last:getName()) == SETTINGS_TAB then
        table.remove(self.tabs)
      end
      -- A service with one tab opens on it, and one opened for a tab opens on that.
      if #self.tabs == 1 then
        self:selectTab(1)
      elseif wanted ~= nil then
        for index, tab in ipairs(self.tabs) do
          if tostring(tab:getName()):lower() == wanted:lower() then
            self:selectTab(index)
            break
          end
        end
      end
      self.onChange()
    end)
  end)
  return true
end

--- Stop browsing.
function MediaBrowser:close()
  if self.library ~= nil then
    local library, service = self.library, self.service
    try("ending", function()
      library:done()
    end)
    C4:UnregisterSystemEvent(C4SystemEvents.OnDataToUI, service)
  end
  self.room, self.service, self.library, self.navId = nil, nil, nil, nil
  self.tabs, self.tab, self.menu, self.notice = nil, nil, nil, nil
  self.screens = {}
  CancelTimer(LOAD_TIMER)
end

--- Pass a command the library wants sent on to the service.
--- @param command MediaLibraryPart The library's command.
function MediaBrowser:send(command)
  try("sending a command", function()
    local name = command:getName()
    self.navId = self.navId or command:getNavId()
    log:debug("Service %s <- %s", self.service, name)
    SendSecretToDevice(self.service, name, {
      SEQ = command:getSeqId(),
      ARGS = command:getArgs(),
      ROOMID = command:getRoomId(),
      LOCALE = command:getLocale(),
      NAVID = command:getNavId(),
      CMD = name,
    })
  end)
end

--- What a service sent to its navigators, from the OnDataToUI system event: give the library what is meant for it.
--- @param event string The event, as XML.
function MediaBrowser:systemEvent(event)
  if self.library == nil then
    return
  end
  local ok, tree = pcall(ParseXml, event)
  local device, kind, payload
  for _, param in ipairs(each(ok and Select(tree, "c4soap", "param") or nil)) do
    local name = Select(param, "_attr", "name")
    if name == "iddevice" then
      device = tonumber(text(param))
    elseif name == "data" and type(param) == "table" then
      for key, value in pairs(param) do
        if key ~= "_attr" then
          kind, payload = key, value
        end
      end
    end
  end
  if device ~= self.service or type(payload) ~= "table" then
    return
  end
  local fields = {}
  for key, value in pairs(payload) do
    fields[key] = text(value) or ""
  end
  if fields.NAVID ~= self.navId then
    return
  end
  local library, room = self.library, self.room
  if kind == "RESPONSE" then
    try("taking an answer", function()
      library:onCommandResponse(fields.NAVID, fields.SEQ or "", fields.DATA or "")
    end)
  elseif kind == "EVENT" then
    try("taking an event", function()
      local args = "<ARGS>" .. C4:DecodeHtmlEntities(fields.ARGS or "") .. "</ARGS>"
      library:onEventReceived(fields.NAVID, fields.NAME or "", fields.ROOMS or tostring(room), args)
    end)
  end
end

--- The library moved to another screen, or wants the navigator to.
---
--- The screens kept here follow the library's own count of how deep each is: a service may put a new screen in
--- place of one at the same depth rather than above it.
--- @param event MediaScreenEvent What the library says of it.
function MediaBrowser:screenEvent(event)
  local library = self.library
  if library == nil then
    return
  end
  local kind, location = tostring(Select(event, "event_type")), tostring(Select(event, "location"))
  log:debug("Media library: screen %s %s", kind, location)
  self.menu, self.notice = nil, nil
  if kind == "Goto" then
    if location == "nowplaying" then
      self.onPlaying()
    elseif location == "back" then
      self:back()
    else
      self.onChange()
    end
    return
  elseif kind == "Clear" then
    self.screens = {}
    self.onChange()
    return
  end
  local depth = try("reading the depth", function()
    return library:getScreenDepth()
  end) or 0
  local top = self.screens[#self.screens]
  if kind == "Pop" then
    -- The library went up: drop what lay deeper, and keep the screen already shown if it is the one there now.
    while top ~= nil and top.depth > depth do
      table.remove(self.screens)
      top = self.screens[#self.screens]
    end
    if top ~= nil and top.depth == depth then
      self.onChange()
      return
    end
  else
    -- A new screen at this depth takes the place of whatever was kept at it or deeper.
    while top ~= nil and top.depth >= depth do
      table.remove(self.screens)
      top = self.screens[#self.screens]
    end
  end
  self:load(depth)
end

--- Read one of the library's screens and show it above the ones kept.
--- @param depth integer How deep the library counts it, from 1.
function MediaBrowser:load(depth)
  local library = self.library
  if library == nil then
    return
  end
  CancelTimer(LOAD_TIMER)
  if depth < 1 then
    self.onChange()
    return
  end
  local shown = { depth = depth, loaded = false, offset = 0 }
  local ok = try("loading a screen", function()
    local screen = library:getScreen(depth - 1)
    local kind = tostring(screen:getType())
    if kind == "DetailScreenType" then
      local details = screen:getDetailsScreen()
      details:setDataCallback(function(_, data)
        shown.title = tostring(data:getTitle() or "")
        local action = data:getDefaultAction()
        -- The service draws a play button only for an action that has a picture.
        shown.action = action ~= nil and action:getImage(64, 64) ~= nil and action or nil
        shown.text = {}
        for _, paragraph in ipairs(data:getParagraphs() or {}) do
          for _, part in ipairs({ paragraph.header, paragraph.context }) do
            if tostring(part) ~= "" then
              table.insert(shown.text, tostring(part))
            end
          end
        end
        shown.loaded = true
        self.onChange()
      end)
      details:load()
      return true
    end
    local list = kind == "ListScreenType" and screen:getListScreen()
      or kind == "GridScreenType" and screen:getGridScreen()
      or kind == "CollectionScreenType" and screen:getCollectionScreen()
      or kind == "ComboScreenType" and screen:getComboScreen():getListScreen()
      or nil
    if list == nil then
      return false
    end
    shown.list = list
    local changed = function()
      if shown.list == list and self.screens[#self.screens] == shown then
        shown.loaded = true
        CancelTimer(LOAD_TIMER)
        self.onChange()
      end
    end
    SetTimer(LOAD_TIMER, LOAD_WAIT_MS, changed)
    list:load(changed, changed, changed, changed)
    return true
  end)
  if ok then
    table.insert(self.screens, shown)
  else
    self.notice = { title = "", message = "This can't be shown here." }
  end
  self.onChange()
end

--- The service says something, or an item's menu opened.
--- @param notification MediaLibraryPart The library's notification.
function MediaBrowser:notification(notification)
  try("reading a notification", function()
    local items = notification:getList()
    if items ~= nil and #items > 0 then
      self.menu = items
    else
      self.notice = {
        title = tostring(notification:getTitle() or ""),
        message = tostring(notification:getMessage() or ""),
      }
    end
  end)
  self.onChange()
end

--- A row for one of a list's items.
--- @param item MediaLibraryPart The library's item.
--- @param index integer Its place in the list.
--- @return MediaBrowserRow row The item's row.
local function rowOf(item, index)
  local values = item:getValues(PICTURE, PICTURE) or {}
  local subtitle = tostring(values.subtitle or "")
  local image = tostring(values.image_name or "")
  return {
    index = index,
    label = tostring(values.title or ""),
    sub = not IsEmpty(subtitle) and subtitle or nil,
    image = not NO_PICTURE[image] and image or nil,
    header = toboolean(values.is_header) or nil,
    link = toboolean(values.is_link) or nil,
    menu = toboolean(values.has_menu) or nil,
  }
end

--- What to show now.
--- @return MediaBrowserView|nil view Nil while nothing is browsed.
function MediaBrowser:view()
  if self.library == nil then
    return nil
  end
  local view = { key = "loading", level = "loading", rows = {}, previous = false, more = false }
  local shown = self.screens[#self.screens]
  local place = "tab" .. tostring(self.tab) .. "screen" .. #self.screens
  if self.notice ~= nil then
    view.key, view.level, view.title = "notice", "notice", self.notice.title ~= "" and self.notice.title or nil
    view.rows = { { index = 0, label = self.notice.message } }
  elseif self.menu ~= nil then
    view.key, view.level = "menu", "menu"
    for index, item in ipairs(self.menu) do
      table.insert(
        view.rows,
        try("reading a menu", function()
          return rowOf(item, index)
        end)
      )
    end
  elseif self.tabs ~= nil and #self.tabs == 0 then
    view.key, view.level = "empty", "empty"
  elseif self.tab == nil and self.tabs ~= nil then
    view.key, view.level = "tabs", "tabs"
    for index, tab in ipairs(self.tabs) do
      local name = try("reading a tab", function()
        return tab:getName()
      end)
      table.insert(view.rows, { index = index, label = tostring(name or ""), link = true })
    end
  elseif shown ~= nil and shown.list == nil and shown.loaded then
    view.key, view.level, view.title = place .. "details", "details", shown.title
    if shown.action ~= nil then
      table.insert(view.rows, { index = 0, label = "Play" })
    end
    for _, text in ipairs(shown.text or {}) do
      table.insert(view.rows, { index = -1, label = text })
    end
  elseif shown ~= nil and shown.list ~= nil then
    local list = shown.list
    local length = try("reading a list's length", function()
      return list:getLength()
    end) or 0
    if shown.offset < length then
      view.key, view.level = place .. "from" .. shown.offset, "items"
      for index = shown.offset, math.min(length, shown.offset + WINDOW) - 1 do
        table.insert(
          view.rows,
          try("reading an item", function()
            return rowOf(list:getItem(index), index)
          end)
        )
      end
      -- A picture every item has is the service's own rather than the items': it is left off.
      local shared = #view.rows > 1 and view.rows[1].image or nil
      for _, row in ipairs(view.rows) do
        if row.image ~= shared then
          shared = nil
        end
      end
      if shared ~= nil then
        for _, row in ipairs(view.rows) do
          row.image = nil
        end
      end
      view.previous = shown.offset > 0
      -- A full last fetch may have more behind it.
      view.more = length > shown.offset + WINDOW or (length % WINDOW == 0 and length < LIST_LIMIT)
    elseif length == 0 and shown.loaded then
      view.key, view.level = place .. "empty", "items"
    end
  end
  return view
end

--- Open one of the service's tabs.
--- @param index integer The tab, from 1.
function MediaBrowser:selectTab(index)
  local tab = self.tabs ~= nil and self.tabs[index] or nil
  if tab == nil then
    return
  end
  self.tab, self.screens, self.menu, self.notice = index, {}, nil, nil
  try("opening a tab", function()
    tab:select()
  end)
end

--- Play an item, or open what is behind it. On a details screen, play what it offers.
--- @param index integer As its row's.
function MediaBrowser:selectItem(index)
  local shown = self.screens[#self.screens]
  if shown == nil then
    return
  end
  try("selecting an item", function()
    if shown.list ~= nil then
      shown.list:getItem(index):select()
    elseif shown.action ~= nil and index == 0 then
      shown.action:select()
    end
  end)
end

--- Open an item's menu.
--- @param index integer As its row's.
function MediaBrowser:openMenu(index)
  local shown = self.screens[#self.screens]
  if shown ~= nil and shown.list ~= nil then
    try("opening a menu", function()
      shown.list:getItem(index):selectMenu()
    end)
  end
end

--- Choose from the open menu.
--- @param index integer As its row's.
function MediaBrowser:selectMenuItem(index)
  local item = self.menu ~= nil and self.menu[index] or nil
  self.menu = nil
  if item ~= nil then
    try("choosing from a menu", function()
      item:select()
    end)
  end
  self.onChange()
end

--- Show the list's later items, fetching them when the library has not yet.
function MediaBrowser:more()
  local shown = self.screens[#self.screens]
  if shown == nil or shown.list == nil then
    return
  end
  local list = shown.list
  local length = try("reading a list's length", function()
    return list:getLength()
  end) or 0
  shown.offset = shown.offset + WINDOW
  if shown.offset >= length then
    -- Asking for the item past the end makes the library fetch the next ones; the list then says it changed.
    try("fetching more", function()
      list:getItem(length)
    end)
  end
  self.onChange()
end

--- Show the list's earlier items.
function MediaBrowser:previous()
  local shown = self.screens[#self.screens]
  if shown ~= nil then
    shown.offset = math.max(0, shown.offset - WINDOW)
  end
  self.onChange()
end

--- Go back one step: out of a notice or a menu, to a list's earlier items, up one screen, or to the tabs.
--- @return boolean went False when there is nowhere to go back to but out of the service.
function MediaBrowser:back()
  local library = self.library
  if library == nil then
    return false
  end
  local shown = self.screens[#self.screens]
  if self.notice ~= nil or self.menu ~= nil then
    self.notice, self.menu = nil, nil
  elseif shown ~= nil and shown.offset > 0 then
    shown.offset = math.max(0, shown.offset - WINDOW)
  elseif #self.screens > 1 then
    -- The screen below is shown again from memory, and the library is told so that it counts the same depth.
    table.remove(self.screens)
    try("going back", function()
      library:back()
    end)
  elseif self.tab ~= nil and self.tabs ~= nil and #self.tabs > 1 then
    self.tab, self.screens = nil, {}
  else
    return false
  end
  self.onChange()
  return true
end

return MediaBrowser
