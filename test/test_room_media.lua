-- Tests the room media player: what a room's variables and its Digital Media queue become for the device, and what
-- its media player actions send the room.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_room_media.lua

local T = require("testlib")
require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
local log = require("lib.logging")
local RoomMedia = require("esphome.navigator.room_media")

local ROOM, DIGITAL_MEDIA, APPLE_MUSIC, APPLE_TV, TURNTABLE = 256, 100002, 1980, 944, 2120
local SECRET = "drm+applemusic://eyJhdXRoIjoiQmVhcmVy"

--- The room's media info as Digital Media reports a song, with the license and token it also holds.
local SONG = "<mediainfo><deviceid>100002</deviceid><medSrcDev>1980</medSrcDev>"
  .. "<streamStatus>audioformat=AAC,drmstatus=bGljZW5zZQ==,status=OK_playing</streamStatus>"
  .. "<stationid>"
  .. SECRET
  .. "</stationid><album>Someone&apos;s EP I</album><artist>BAYNK</artist>"
  .. "<title>Want 2 &amp; More</title><img>"
  .. C4:Base64Encode("https://art.example/cover.jpg")
  .. "</img><channel/></mediainfo>"

local variables = {
  [ROOM] = { [1000] = "0", [1010] = "0", [1011] = "17", [1016] = "1", [1018] = "0", [1031] = "", [1036] = "0" },
  [DIGITAL_MEDIA] = { [1006] = "<queues></queues>" },
}
local names = {
  [ROOM] = "Office",
  [APPLE_MUSIC] = "Apple Music",
  [APPLE_TV] = "Apple TV",
  [TURNTABLE] = "Turntable",
  [DIGITAL_MEDIA] = "Digital Media",
  [2917] = "Apple Home & Siri",
}
local listeners, commands = {}, {}
names[17] = "Add Music"

-- Add Music is the proxy of the driver that adds music services.
function C4:GetBoundProviderDevice(device)
  return device == 17 and 16 or nil
end
function C4:GetDevicesByC4iName(file)
  return file == "AddMusic.c4z" and { [16] = "Add Music" } or nil
end

function C4:GetDeviceVariable(device, id)
  return variables[device] and variables[device][id]
end
--- What the Apple TV lists of its transports and buttons, as Director gives them.
local APPLE_TV_DEFINITION = "<transports><supported>PLAY,PAUSE,SCAN_FWD,SCAN_REV,DPAD</supported>"
  .. "<dashboard><buttons><button><id>PLAY</id><name>Play</name><command>PLAY</command><type>PROXY</type></button>"
  .. "</buttons></dashboard><button_bar><buttons>"
  .. "<button><id>HOME</id><name>Home</name><command>GUIDE</command><type>PROXY</type></button>"
  .. "<button><id>MENU</id><name>Menu</name><command>MENU</command><type>PROXY</type></button>"
  .. "<button><id>INFO</id><name>Info</name><command>INFO</command><type>PROXY</type></button>"
  .. "</buttons></button_bar></transports>"
--- Each source's variables.
local deviceVariables = {
  [APPLE_TV] = {
    ["1027"] = { name = "TRANSPORTS_SUPPORTED", value = "PLAY,PAUSE,SCAN_FWD,SCAN_REV,DPAD" },
    ["1028"] = { name = "TRANSPORTS_DEFINITION", value = APPLE_TV_DEFINITION },
    ["1029"] = { name = "TRANSPORTS_BUTTONS", value = "HOME,MENU" },
  },
}
function C4:GetDeviceVariables(device)
  return deviceVariables[device] or {}
end
function C4:GetDeviceDisplayName(device)
  return names[device]
end
function C4:GetControllerNetworkAddress()
  return "192.0.2.10"
end
-- The Turntable is an experience button; the Blu-ray player, the cable box and the TVs list no transports.
local BLU_RAY, CABLE_BOX, TV, OLD_TV, PLAYER = 3001, 3002, 3003, 3004, 3005
local proxies = {
  [APPLE_TV] = "media_player",
  [TURNTABLE] = "uibutton",
  [BLU_RAY] = "dvd",
  [CABLE_BOX] = "cable",
  [TV] = "tv",
  [OLD_TV] = "tv",
  [PLAYER] = "media_player",
}
--- A source's whole document, as lib.utils' GetDeviceData asks for it: as a controller gives it, its proxy element is
--- empty and it names itself as its control.
function C4:GetDeviceData(device, key)
  if key ~= nil then
    return nil
  end
  local capabilities = device == TV
      and "<capabilities><can_switch>True</can_switch><has_channel_up_down>True</has_channel_up_down></capabilities>"
    or ""
  return "<proxy/><control>" .. tostring(proxies[device] or "") .. "</control>" .. capabilities
end
function C4:RegisterVariableListener(device, id)
  listeners[device .. ":" .. id] = true
end
function C4:SendToDevice(device, command, params)
  commands[#commands + 1] = { device = device, command = command, params = params }
end

-- The room's lists, as it gives them to a navigator.
ShimSetUIRequest(function(_, request)
  if request == "GET_LISTEN_DEVICES" then
    return "<sources><source><id>4294966298</id><type>SPECIAL_AUDIO</type></source>"
      .. "<source><id>100002</id><type>DIGITAL_AUDIO_CLIENT</type></source>"
      .. "<source><id>1980</id><type>DIGITAL_AUDIO_SERVER</type></source>"
      .. "<source><id>2120</id><type>STEREO</type></source>"
      .. "<source><id>17</id><type>DIGITAL_AUDIO_SERVER</type></source>"
      .. "<source><id>2917</id><type>UIButton</type></source></sources>"
  elseif request == "GET_WATCH_DEVICES" then
    return "<sources><source><id>944</id><type>HDMI</type></source></sources>"
  end
  return ""
end)

local published = {}
local media = RoomMedia:new(function(attribute, state)
  published[attribute] = state
end)

local function lastCommand()
  return commands[#commands]
end

--- Set room variables and tell the listener, as Director does.
local function room(values)
  for id, value in pairs(values) do
    variables[ROOM][id] = value
  end
  media:push()
end

T.section("A room that is off")
media:watch(ROOM)
T.truthy("its variables are watched", listeners[ROOM .. ":1031"])
T.truthy("and the Digital Media queue", listeners[DIGITAL_MEDIA .. ":1006"])
for device, id in pairs({ [ROOM] = 1031, [DIGITAL_MEDIA] = 1006 }) do
  listeners[device .. ":" .. id] = nil
  OnSystemEvent(
    '<c4soap async="1" name="OnVariableAdded" result="0"><param name="iddevice" type="ulong">'
      .. device
      .. '</param><param name="idvariable" type="ulong">'
      .. id
      .. "</param></c4soap>"
  )
  T.truthy(device .. ":" .. id .. " is watched again once it is added back", listeners[device .. ":" .. id])
end
T.truthy("a change to the media info is kept out of the handler's debug output", OWVC.suppressDebug[ROOM][1031])
media:push()
T.eq("state", published[""], "off")
T.eq("no title", published.media_title, "")
T.eq("volume as a level from 0 to 1", published.volume_level, "0.17")
T.eq("not muted", published.is_volume_muted, "off")
T.eq("no source", published.source, "")

T.section("A song through Digital Media")
variables[DIGITAL_MEDIA][1006] = "<queues><queue><id>10000</id><owner>256</owner><device_id>1980</device_id>"
  .. "<state>Play</state><rooms><id>31</id><id>256</id></rooms></queue></queues>"
local ok, _, output
log:setLogLevel("5 - Trace")
log:setLogMode("Print")
ok, _, output = T.capture(function()
  room({ [1000] = "100002", [1010] = "1", [1031] = SONG, [1036] = "1980" })
end)
log:setLogMode("")
T.truthy("reads without an error", ok)
T.eq("state follows the queue", published[""], "playing")
T.eq("title, unescaped", published.media_title, "Want 2 & More")
T.eq("artist", published.media_artist, "BAYNK")
T.eq("album", published.media_album_name, "Someone's EP I")
T.eq("cover art, decoded", published.entity_picture, "https://art.example/cover.jpg")
T.eq("the source is what plays, not Digital Media", published.source, "Apple Music")
T.excludes("nothing published holds the token", published.media_title .. " " .. published.source, "drm")
T.excludes("and no log line does", tostring(output), "eyJhdXRo")
local airplay = SONG:gsub(
  "<img>.-</img>",
  "<img>" .. C4:Base64Encode("controller://driver/airplay/artwork_z0.jpg?r=123456") .. "</img>"
)
room({ [1031] = airplay })
T.eq(
  "cover art kept in a driver's file, from the controller",
  published.entity_picture,
  "http://192.0.2.10/driver/airplay/artwork_z0.jpg?r=123456"
)
room({ [1031] = SONG:gsub("<img>.-</img>", "<img>" .. C4:Base64Encode("file:///tmp/cover.jpg") .. "</img>") })
T.eq("cover art the device cannot fetch is left out", published.entity_picture, "")
room({ [1031] = SONG })
variables[DIGITAL_MEDIA][1006] = variables[DIGITAL_MEDIA][1006]:gsub("Play", "Pause")
media:push()
T.eq("a pause shows", published[""], "paused")

T.section("A source the room knows nothing about")
variables[DIGITAL_MEDIA][1006] = "<queues></queues>"
room({ [1000] = "944", [1031] = "<mediainfo><deviceid>944</deviceid><mediaid>0</mediaid></mediainfo>", [1036] = "0" })
T.eq("state is on, neither playing nor paused", published[""], "on")
T.eq("no title", published.media_title, "")
T.eq("the source by name", published.source, "Apple TV")
-- TURN_OFF 256 + VOLUME_STEP 1024 + VOLUME_MUTE 8 + SELECT_SOURCE 2048 + VOLUME_SET 4 + PLAY 16384 + PAUSE 1
T.eq("its own transports: play and pause, no skip", published.supported_features, "19725")
room({ [1000] = tostring(TURNTABLE) })
-- TURN_OFF 256 + VOLUME_STEP 1024 + VOLUME_MUTE 8 + SELECT_SOURCE 2048 + VOLUME_SET 4: volume only.
T.eq("an experience button that lists none has no transports", published.supported_features, "3340")
room({ [1000] = tostring(BLU_RAY) })
-- The same, with PLAY 16384, PAUSE 1, NEXT_TRACK 32 and PREVIOUS_TRACK 16.
T.eq("a disc player that lists none plays, pauses and skips", published.supported_features, "19773")
room({ [1000] = tostring(TURNTABLE) })

T.section("The room's sources")
media:imported("source_list")
T.eq(
  "listen then watch, without what is not a source or only adds services",
  published.source_list,
  "Apple Music\nTurntable\nApple TV"
)
names[APPLE_TV] = "Apple\nTV"
media:imported("source_list")
room({ [1000] = tostring(APPLE_TV) })
T.contains("a name on two lines is listed on one", published.source_list, "\nApple TV")
T.eq("and the source playing is named as listed", published.source, "Apple TV")
names[APPLE_TV] = "Apple TV"
media:imported("source_list")
room({ [1000] = tostring(TURNTABLE) })

T.section("Actions")
T.truthy("volume up", media:command("volume_up", {}))
T.eq("pulses the room's volume", lastCommand().command, "PULSE_VOL_UP")
T.eq("in the room", lastCommand().device, ROOM)
media:command("volume_set", { volume_level = "0.426" })
T.eq("a level sets the volume", lastCommand().command, "SET_VOLUME_LEVEL")
T.eq("as a percent", lastCommand().params.LEVEL, 43)
media:command("volume_mute", { is_volume_muted = "true" })
T.eq("mute on", lastCommand().command, "MUTE_ON")
media:command("volume_mute", { is_volume_muted = "off" })
T.eq("mute off", lastCommand().command, "MUTE_OFF")
media:command("volume_mute", {})
T.eq("mute with no value toggles", lastCommand().command, "MUTE_TOGGLE")
media:command("media_next_track", {})
T.eq("next", lastCommand().command, "SKIP_FWD")
media:command("turn_off", {})
T.eq("off", lastCommand().command, "ROOM_OFF")
media:command("select_source", { source = "Apple TV" })
T.eq("a watch source is selected as video", lastCommand().command, "SELECT_VIDEO_DEVICE")
T.eq("by its device", lastCommand().params.deviceid, APPLE_TV)
media:command("select_source", { source = "Apple Music" })
T.eq("a listen source as audio", lastCommand().command, "SELECT_AUDIO_DEVICE")
T.eq("an unknown source is refused", media:command("select_source", { source = "Nope" }), false)
T.eq("an unknown action is refused", media:command("explode", {}), false)

T.section("Play/pause")
media:command("media_play_pause", {})
T.eq("a source with no known state gets the toggle itself", lastCommand().command, "PLAYPAUSE")
T.eq("sent to the source", lastCommand().device, TURNTABLE)
variables[DIGITAL_MEDIA][1006] = "<queues><queue><state>Play</state><rooms><id>256</id></rooms></queue></queues>"
room({ [1000] = "100002" })
media:command("media_play_pause", {})
T.eq("a playing queue is paused", lastCommand().command, "PAUSE")
T.eq("through the room", lastCommand().device, ROOM)
variables[DIGITAL_MEDIA][1006] = variables[DIGITAL_MEDIA][1006]:gsub("Play", "Pause")
media:command("media_play_pause", {})
T.eq("a paused queue is played", lastCommand().command, "PLAY")

T.section("What a source offers a remote")
local remote = RoomMedia.remote(APPLE_TV)
T.truthy("a source's own transports", remote.transports.SCAN_FWD and remote.transports.DPAD)
T.eq("and none it does not list", remote.transports.SKIP_FWD, nil)
T.eq("its own buttons, those it is set to show", #remote.buttons, 2)
T.eq("in their order", remote.buttons[1].id, "HOME")
T.eq("by name", remote.buttons[1].name, "Home")
T.eq("each with what it sends", remote.buttons[1].command, "GUIDE")
T.eq("not its transport's buttons", remote.buttons[2].id, "MENU")
deviceVariables[PLAYER] = {
  { name = "TRANSPORTS_SUPPORTED", value = "PLAY,PAUSE,DPAD" },
  {
    name = "TRANSPORTS_DEFINITION",
    value = "&lt;button_bar&gt;&lt;buttons&gt;"
      .. "&lt;button&gt;&lt;id&gt;EXIT&lt;/id&gt;&lt;name&gt;Exit &amp;amp; Back&lt;/name&gt;"
      .. "&lt;command&gt;EXIT&lt;/command&gt;&lt;type&gt;PROXY&lt;/type&gt;&lt;/button&gt;"
      .. "&lt;button&gt;&lt;id&gt;APPS&lt;/id&gt;&lt;name&gt;Apps&lt;/name&gt;"
      .. "&lt;command&gt;APPS&lt;/command&gt;&lt;type&gt;PROTOCOL&lt;/type&gt;&lt;/button&gt;"
      .. "&lt;button&gt;&lt;id&gt;RED&lt;/id&gt;&lt;name&gt;Red&lt;/name&gt;"
      .. "&lt;command&gt;RED&lt;/command&gt;&lt;type&gt;PROXY&lt;/type&gt;&lt;/button&gt;"
      .. "&lt;/buttons&gt;&lt;default_buttons&gt;RED,APPS,EXIT&lt;/default_buttons&gt;&lt;/button_bar&gt;",
  },
}
remote = RoomMedia.remote(PLAYER)
T.eq("a definition given as text is read", #remote.buttons, 2)
T.eq("with no buttons set, its own choice of them, in its order", remote.buttons[1].id, "RED")
T.eq("a button sent elsewhere than the source is left out", remote.buttons[2].id, "EXIT")
T.eq("names are read as text", remote.buttons[2].name, "Exit & Back")
remote = RoomMedia.remote(CABLE_BOX)
T.truthy(
  "a cable box that lists nothing has a direction pad and channels",
  remote.transports.DPAD and remote.transports.CH_UP_DN
)
T.eq("and a guide and info", remote.buttons[1].id .. "," .. remote.buttons[2].id, "GUIDE,INFO")
T.eq("but no transport", remote.transports.PLAY, nil)
remote = RoomMedia.remote(TV)
T.truthy("a TV has a direction pad", remote.transports.DPAD)
T.truthy("and channels when it says it changes them", remote.transports.CH_UP_DN)
T.eq("and no buttons of its own", #remote.buttons, 0)
T.eq("one that does not say so has none", RoomMedia.remote(OLD_TV).transports.CH_UP_DN, nil)
T.eq("an experience button has nothing", next(RoomMedia.remote(TURNTABLE).transports), nil)

T.finish()
