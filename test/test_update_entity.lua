--- Tests the ESPHome driver's Firmware Update property and Update Firmware action.
---
--- Run from the driver root:
---   make test
--- or:
---   ./test/run_test.sh test_update_entity.lua

local T = require("testlib")
local H = require("ble_driver_harness")
local deferred = require("deferred")
local constants = require("constants")
local values = require("lib.values")
local ESPHomeClient = require("esphome.client")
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
  updates:listed({ ... })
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
  updates:listed({ PANEL })
  T.eq("a device back from the install hasn't checked yet", shown(), "Not checked yet")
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

H.test("a finished install doesn't lock the action", function()
  start(PANEL)
  updates:updated(PANEL, state("1", "2", true))
  updates:listed({ PANEL })
  ExecuteCommand("Update_Firmware", {})
  T.eq("it asks for a check", Select(sent, 1, "command"), COMMAND.UPDATE_COMMAND_CHECK)

  updates:updated(PANEL, state("1", "2", true))
  updates:listed({ RADIO })
  updates:updated(RADIO, state("2", "2"))
  T.eq("nor does an update the new firmware names differently", shown(), "Up to date (2)")
end)

H.test("a new listing drops what the old one left", function()
  start(PANEL)
  updates:updated(PANEL, state("1", "2"))
  updates:listed({ RADIO })
  T.eq("an update that is out stays shown until the device answers", shown(), "Version 2 is available")
  ExecuteCommand("Update_Firmware", {})
  T.eq("but isn't installed on another device", Select(sent, 1, "command"), COMMAND.UPDATE_COMMAND_CHECK)
  updates:listed({ RADIO })
  T.eq("a check ends with its connection", shown(), "Not checked yet")
  T.eq("and so does its wait", H.armed("FirmwareCheck"), false)

  updates:updated(RADIO, state("5", "6"))
  updates:listed({ { entity_type = "sensor", ref = "3", key = 3 } })
  T.eq("a device with no updates has no text", shown(), "")
  T.eq("and no variable", H.variable("Firmware Update"), nil)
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

H.test("the property is hidden until a device lists an update", function()
  local hidden
  local setAttribs = C4.SetPropertyAttribs
  C4.SetPropertyAttribs = function(self, name, attribs)
    if name == "Firmware Update" then
      hidden = attribs == constants.HIDE_PROPERTY
    end
    return setAttribs(self, name, attribs)
  end
  H.boot({ ["IP Address"] = "" }, function()
    -- What a reset leaves of a value whose variable has an id
    local saved = values:getValues()
    saved["Firmware Update"] = { index = 1, id = 1000, deleted = true }
    values:_saveValues(saved, true)
  end)
  T.eq("hidden at a start after a driver reset", hidden, true)
  updates:listed({ PANEL })
  T.eq("shown once one is listed", hidden, false)

  H.boot({ ["IP Address"] = "" }, function()
    values:update("Firmware Update", "Done", "STRING", nil, nil, { property = false })
    hidden = nil
  end)
  T.eq("hidden when an entity of the device has the name", hidden, true)
  updates:listed({ { entity_type = "text_sensor", ref = "4", key = 4 } })
  T.eq("and that entity keeps its variable", H.variable("Firmware Update"), "Done")
  C4.SetPropertyAttribs = setAttribs
end)

H.test("the driver hands over each listing and the states after it", function()
  H.boot({ ["IP Address"] = "" })
  local hear
  ESPHomeClient.isConnected = function()
    return true
  end
  ESPHomeClient.getDeviceInfo = function()
    return deferred.new():resolve({ name = "panel" })
  end
  ESPHomeClient.listEntities = function(self)
    self.listed = { PANEL }
    return deferred.new():resolve({ ["update:0:1"] = PANEL })
  end
  ESPHomeClient.subscribeStates = function(_, callback)
    hear = callback
    return deferred.new():resolve(nil)
  end
  local function refresh()
    RefreshStatus()
    H.fire("RefreshStatus")
  end
  local function tell(message)
    message.key = 1
    hear(message, ESPHomeProtoSchema.Message.UpdateStateResponse)
  end

  refresh()
  T.eq("listed", shown(), "Not checked yet")
  tell(state("1", "2", true))
  T.eq("installing", shown(), "Installing 2")
  refresh()
  tell({ missing_state = true })
  T.eq("back, with no state of its own yet", shown(), "Not checked yet")
  tell(state("2", "2"))
  T.eq("installed", shown(), "Up to date (2)")
end)

T.finish()
