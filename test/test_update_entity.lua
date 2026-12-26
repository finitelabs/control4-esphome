--- Tests the ESPHome driver's Firmware Update property and Update Firmware action.
---
--- Run from the driver root:
---   make test
--- or:
---   ./test/run_test.sh test_update_entity.lua

local T = require("testlib")
local H = require("ble_driver_harness")
local deferred = require("deferred")
local ESPHomeProtoSchema = require("esphome.proto_schema")
local UpdateEntity = require("esphome.entities.update")

local COMMAND = ESPHomeProtoSchema.Enum.UpdateCommand

local sent, connected, sendError
local client = {
  isConnected = function()
    return connected
  end,
  callServiceMethod = function(_, method, body)
    table.insert(sent, { method = method.method, key = body.key, device_id = body.device_id, command = body.command })
    local d = deferred.new()
    return sendError and d:reject(sendError) or d:resolve(nil)
  end,
}
local updates = UpdateEntity:new(client)

local PANEL = { entity_type = "update", ref = "1", key = 1, name = "Firmware" }
local RADIO = { entity_type = "update", ref = "2", key = 2, device_id = 7, name = "Radio Firmware" }

local function state(current, latest, installing)
  return { current_version = current, latest_version = latest, in_progress = installing or false }
end

H.use("esphome")

--- Start the driver with no device address, then list these updates.
local function start(...)
  UpdateEntity.reset()
  H.boot({ ["IP Address"] = "" })
  sent, connected, sendError = {}, true, nil
  for _, entity in ipairs({ ... }) do
    updates:discovered(entity)
  end
end

local function shown()
  return Properties["Firmware Update"]
end

H.test("the property follows the device", function()
  start(PANEL)
  T.eq("before the device has checked", shown(), "Not checked yet")
  updates:updated(PANEL, state("20261226", "20261226"))
  T.eq("up to date", shown(), "Up to date (20261226)")
  updates:updated(PANEL, state("20261226", "20270105"))
  T.eq("an update is out", shown(), "Version 20270105 is available")
  T.eq("programming sees it", H.variable("Firmware Update"), "Version 20270105 is available")
  updates:updated(PANEL, state("20261226", "20270105", true))
  T.eq("installing", shown(), "Installing 20270105")
  updates:discovered(PANEL)
  T.eq("listing it again changes nothing", shown(), "Installing 20270105")
  updates:updated(PANEL, state("20270105", "20270105"))
  T.eq("installed", shown(), "Up to date (20270105)")
end)

H.test("the action installs an update that is out, once", function()
  start(PANEL)
  updates:updated(PANEL, state("20261226", "20270105"))
  ExecuteCommand("Update_Firmware", {})
  T.eq("one command", #sent, 1)
  T.eq("to install", sent[1].command, COMMAND.UPDATE_COMMAND_UPDATE)
  T.eq("on its update", sent[1].key, 1)
  T.eq("and the property says so at once", shown(), "Installing 20270105")
  updates:updated(PANEL, state("20261226", "20270105", true))
  ExecuteCommand("Update_Firmware", {})
  T.eq("a second run sends nothing", #sent, 1)
end)

H.test("an install that could not be sent shows the update again", function()
  start(PANEL)
  updates:updated(PANEL, state("20261226", "20270105"))
  sendError = "Disconnected"
  ExecuteCommand("Update_Firmware", {})
  T.eq("still available", shown(), "Version 20270105 is available")
end)

H.test("with nothing new, the action has the device check", function()
  start(PANEL)
  updates:updated(PANEL, state("20261226", "20261226"))
  ExecuteCommand("Update_Firmware", {})
  T.eq("it asks for a check", sent[1].command, COMMAND.UPDATE_COMMAND_CHECK)
  T.eq("and says so", shown(), "Checking for an update")
  updates:updated(PANEL, state("20261226", "20270105"))
  T.eq("the answer shows", shown(), "Version 20270105 is available")
  T.eq("and ends the wait", H.armed("FirmwareCheck"), false)

  updates:updated(PANEL, state("20261226", "20261226"))
  ExecuteCommand("Update_Firmware", {})
  H.fire("FirmwareCheck")
  T.eq("no answer shows too", shown(), "Could not check for an update")
end)

H.test("a device with two updates gets them one at a time", function()
  start(PANEL, RADIO)
  updates:updated(PANEL, state("1", "1"))
  updates:updated(RADIO, state("5", "6"))
  T.eq("the one that is out shows", shown(), "Version 6 is available")
  ExecuteCommand("Update_Firmware", {})
  T.eq("and is installed", sent[1].key, 2)
  T.eq("on its sub-device", sent[1].device_id, 7)
end)

H.test("without a device or an update, the action sends nothing", function()
  start()
  ExecuteCommand("Update_Firmware", {})
  T.eq("no update", #sent, 0)
  start(PANEL)
  updates:updated(PANEL, state("1", "2"))
  connected = false
  ExecuteCommand("Update_Firmware", {})
  T.eq("not connected", #sent, 0)
end)

T.finish()
