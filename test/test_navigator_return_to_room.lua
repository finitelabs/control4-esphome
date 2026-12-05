--- Return to Room takes an ESPHome Navigator panel moved to another room back to its own once it is left untouched.
--- The panel times it as it times its screen saver: the driver gives it the wait with each page while the panel shows
--- another room, and the panel asks to go back once it has been left untouched that long.
---
--- Run from the driver root:
---   make test
--- or:
---   ./test/run_test.sh test_navigator_return_to_room.lua

local T = require("testlib")

require("c4_shim")

local F = require("c4_fixtures")
local JSON = require("JSON")

local ROOM, KITCHEN = 19, 20
local ESPHOME_BINDING = 5001

local driverPath = F.repoRoot() .. "/drivers/esphome_navigator/driver.lua"
local file = assert(io.open(F.repoRoot() .. "/drivers/esphome_navigator/driver.xml", "r"))
local xml = file:read("*a")
file:close()
F.seedProperties(xml)
F.answerConfig(xml)

function C4:JsonEncode(value)
  return JSON:encode(value)
end
function C4:JsonDecode(text)
  return JSON:decode(text)
end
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

--- The wait the device is given with its page, after it imports the page again as it does once the driver asks.
--- @return integer|nil seconds
local function wait()
  published = nil
  RFP.IMPORT(ESPHOME_BINDING, "IMPORT", { entity_id = "navigator.room", attribute = "page" })
  return published and published.return_after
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

T.section("Never")
T.eq("is the default", Properties["Return to Room"], "Never")
moveToKitchen()
T.eq("a moved panel is given no wait", wait(), nil)
moveHome()

T.section("Every wait it offers")
local items, checked = 0, 0
for item in xml:match("<name>Return to Room</name>.-<items>(.-)</items>"):gmatch("<item>(.-)</item>") do
  items = items + 1
  local minutes = tonumber(item:match("(%d+) minute")) or (item:match("1 hour") and 60)
  if minutes ~= nil then
    checked = checked + 1
    set("Return to Room", item)
    moveToKitchen()
    T.eq(item .. ": a moved panel is given it, in seconds", wait(), minutes * 60)
    moveHome()
  end
end
T.eq("each but Never is checked", checked, items - 1)

T.section("The panel asking to go back")
set("Return to Room", "After 1 minute")
moveToKitchen()
action("return")
T.eq("takes it back", imports, 1)
T.eq("to its own room", shown, ROOM)
T.eq("which is given no wait", wait(), nil)
imports = 0
action("return")
T.eq("asked again in its own room, it stays", imports, 0)

T.section("Moved back to its own room")
moveToKitchen()
moveHome()
T.eq("the panel is given no wait", wait(), nil)

T.section("Room, set while the panel is moved")
moveToKitchen()
set("Room", tostring(ROOM))
T.eq("takes the panel to that room", imports, 1)
T.eq("which is given no wait", wait(), nil)
set("Room", "")

T.section("Lock to Room, set while the panel is moved")
moveToKitchen()
set("Lock to Room", "Yes")
T.eq("takes the panel back to its own room", shown, ROOM)
T.eq("which is given no wait", wait(), nil)
set("Lock to Room", "No")

T.section("Changed while the panel is moved")
moveToKitchen()
T.eq("the panel shows the kitchen with the wait", wait(), 60)
set("Return to Room", "Never")
T.eq("to Never, the page it shows loses the wait", published.return_after, nil)
set("Return to Room", "After 5 minutes")
T.eq("turned on, the page it shows gains it", published.return_after, 300)

T.finish()
