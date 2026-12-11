-- Tests that each theme has a picture for every one a panel can be asked to draw: each of a room's groups, each light,
-- fan, scene and shade state, each kind of contact or relay in each state, each kind of source, and each dial. X4's are
-- among the driver's own files; OS 3's are Control4's, which the controller serves.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_navigator_pictures.lua

require("drivers-common-public.global.lib")
require("c4_shim")

local T = require("testlib")
local Pictures = require("esphome.navigator.pictures")
local Sensors = require("esphome.navigator.sensors")

--- The driver's X4 pictures, found from this file, as the suite and a single test run from different folders.
local WWW = debug.getinfo(1, "S").source:match("^@(.-)[^/]*$") .. "../drivers/esphome_navigator/www/x4/"
local OWN = "^http://192%.0%.2%.10/driver/example/x4/([%w_.-]+)$"
local CONTROL4 = "^http://192%.0%.2%.10/driver/control4_neeo_remote/icons/[%w_/-]+%.png$"

--- The device the pictures are asked of: its proxy, and the state it reports.
local proxy, state
function C4:GetControllerNetworkAddress()
  return "192.0.2.10"
end
function C4:GetDeviceData(_, key)
  return key == "proxy" and proxy or nil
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
  for _, mode in ipairs({ "Off", "Heat", "Cool", "Auto" }) do
    for _, doing in ipairs({ "", "Heat", "Cool", "Off" }) do
      local dial = { mode = mode, state = doing, connected = true }
      add("a thermostat in " .. mode .. ", doing " .. doing, Pictures.thermostat(dial))
    end
  end
  for _, name in ipairs(SOURCES) do
    proxy = name
    add("a source of kind " .. name, Pictures.source(1))
  end
  for _, word in ipairs(SENSORS) do
    proxy = word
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

T.finish()
