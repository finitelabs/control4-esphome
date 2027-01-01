--- Tests the Invert Contacts setting of the ESPHome, SwitchBot and Bluetooth Coordinator drivers. On Yes,
--- where a driver already in a project stays, contacts read as they always have. On No, where a newly
--- added driver starts with the setting hidden, a contact is Opened while its sensor is on. Changing it
--- tells each contact its state silently and fires nothing.
---
--- Run from the driver root:
---   make test
--- or:
---   ./test/run_test.sh test_invert_contacts.lua

local T = require("testlib")
local H = require("ble_driver_harness")
local bindings = require("lib.bindings")
local constants = require("constants")
local deferred = require("deferred")
local persist = require("lib.persist")
local ESPHomeClient = require("esphome.client")

local PROPERTY = "Invert Contacts"
local MAC = "AA:BB:CC:DD:EE:04"

--- Load a driver with nothing remembered of the setting, as Director does.
local function use(driver)
  package.loaded["esphome.contact_invert"] = nil
  package.loaded["esphome.entities.binary_sensor"] = nil
  package.loaded["esphome.ble.coordinator.presence_tracker"] = nil
  H.use(driver)
end

--- Set Invert Contacts as Composer does, and return the events that fired.
local function set(value)
  local fired, fire = {}, C4.FireEventByID
  C4.FireEventByID = function(_, idEvent)
    fired[#fired + 1] = idEvent
  end
  H.clearSent()
  Properties[PROPERTY] = value
  OnPropertyChanged(PROPERTY)
  C4.FireEventByID = fire
  return fired
end

--- What one binding was told since the last call, dropping the rest.
local function toldTo(namespace, key)
  local binding = bindings:getDynamicBinding(namespace, key)
  local got = {}
  for _, s in ipairs(H.sent) do
    if binding and s.binding == binding.bindingId then
      got[#got + 1] = s.command
    end
  end
  H.clearSent()
  return got
end

--- Check one contact whose sensor `turn` switches on or off, starting on `property`.
local function check(properties, prepare, namespace, key, turn)
  for _, case in ipairs({
    { "Yes", "CLOSED", "OPENED" },
    { "No", "OPENED", "CLOSED" },
  }) do
    local value, on, off = case[1], case[2], case[3]
    properties[PROPERTY] = value
    H.boot(properties, prepare)
    H.clearSent()
    turn(false)
    T.eq(value .. ": off first reads " .. off .. ", silently", toldTo(namespace, key), { "STATE_" .. off })
    turn(true)
    T.eq(value .. ": turning on reads " .. on, toldTo(namespace, key), { on })
    local other = value == "Yes" and "No" or "Yes"
    T.eq("changed to " .. other .. ", nothing fires", set(other), {})
    T.eq("and the contact is told silently", toldTo(namespace, key), { "STATE_" .. off })
    set(other)
    T.eq("setting the same value again tells nothing", toldTo(namespace, key), {})
    turn(true)
    T.eq("nor does a sensor still on", toldTo(namespace, key), {})
    turn(false)
    T.eq("turning off is told as a change", toldTo(namespace, key), { on })
    properties[PROPERTY] = other
    H.boot(properties)
    T.eq("the next load tells the contact nothing", toldTo(namespace, key), {})
  end
end

use("esphome")
local BinarySensorEntity = require("esphome.entities.binary_sensor")
-- The device never answers, so late init's connect stays off the network.
local connect = ESPHomeClient.connect
ESPHomeClient.connect = function()
  return deferred.new():reject("Connection refused")
end
for _, class in ipairs({ "motion", "smoke", "door", "" }) do
  H.test("an ESPHome sensor, class '" .. class .. "'", function()
    local entity = { key = 801, ref = "801", name = "Sensor", device_class = class }
    local sensor = BinarySensorEntity:new({})
    check(
      {},
      function()
        BinarySensorEntity.clearNotifiedState()
        sensor:discovered(entity)
      end,
      BinarySensorEntity.TYPE,
      "binary_sensor_801",
      function(on)
        sensor:updated(entity, { state = on })
      end
    )
  end)
end
ESPHomeClient.connect = connect

use("esphome_switchbot")
H.test("a SwitchBot motion sensor", function()
  check(
    { ["MAC Address"] = MAC },
    function()
      persist:delete("RelayContactStates")
      require("lib.values"):delete("Device Type")
    end,
    "SwitchBot",
    "contact_motion",
    function(on)
      -- The Contact Sensor's service data; its motion bit is byte 1 bit 6.
      H.rfp(5001, "BLE_ADVERTISEMENT", {
        mac = MAC,
        advertisement = SerializeSafe({
          rssi = -60,
          serviceData = { { uuid = "FD3D", data = on and "\100\64\100\0" or "\100\0\100\0" } },
        }),
      })
    end
  )
end)

H.test("changing it leaves a SwitchBot door contact alone", function()
  H.boot({ ["MAC Address"] = MAC }, function()
    persist:set("RelayContactStates", { door = "CLOSED" })
  end)
  set("No")
  T.eq("its state stays", persist:get("RelayContactStates").door, "CLOSED")
end)

use("esphome_bluetooth_coordinator")
H.test("a Coordinator's Present and Occupied", function()
  local states = { device_AABBCCDDEE04 = "CLOSED", room_11 = "CLOSED", room_12 = "OPENED" }
  H.boot(nil, function()
    persist:set("PresenceStates", states)
  end)
  T.eq("changed to No, nothing fires", set("No"), {})
  T.eq(
    "a device home and a room occupied turn to Opened, an empty room to Closed",
    persist:get("PresenceStates"),
    { device_AABBCCDDEE04 = "OPENED", room_11 = "OPENED", room_12 = "CLOSED" }
  )
end)

for _, driver in ipairs({ "esphome", "esphome_switchbot", "esphome_bluetooth_coordinator" }) do
  use(driver)
  H.test(driver .. " starts on No, with the setting hidden, only when it is added", function()
    local hidden
    local setAttribs = C4.SetPropertyAttribs
    C4.SetPropertyAttribs = function(self, name, attrib)
      if name == PROPERTY then
        hidden = attrib == constants.HIDE_PROPERTY
      end
      return setAttribs(self, name, attrib)
    end
    local function init(driverInitType)
      hidden = false
      OnDriverInit(driverInitType)
      return { Properties[PROPERTY], hidden }
    end
    H.boot(nil, function()
      persist:delete("InvertContactsHidden")
    end)
    T.eq("an update leaves it on Yes and shown", init("DIT_UPDATING"), { "Yes", false })
    T.eq("and so does a restart", init("DIT_STARTUP"), { "Yes", false })
    set("No")
    T.eq("set to No by hand, it stays shown", init("DIT_STARTUP"), { "No", false })
    set("Yes")
    T.eq("adding sets No and hides it", init("DIT_ADDING"), { "No", true })
    T.eq("a restart keeps both", init("DIT_STARTUP"), { "No", true })
    T.eq("and so does an update", init("DIT_UPDATING"), { "No", true })
    C4.SetPropertyAttribs = setAttribs
  end)
end

T.finish()
