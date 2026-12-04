-- Tests browsing a media service from a panel: what the navigator passes between Control4's media library and the
-- service, and the pages it builds from what the library reports. The library here is a stand-in with the calls
-- measured on a controller.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_navigator_browse.lua

require("drivers-common-public.global.lib")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.timer")
require("c4_shim")

local T = require("testlib")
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
  return key == "capabilities" and (capabilities[device] or "<UI>screens of " .. device .. "</UI>") or nil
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

T.finish()
