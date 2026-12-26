--- Tests that the ESPHome driver gives a Finite Labs panel its encryption key, keeps that key, and leaves every other
--- device alone.
---
--- Run from the driver root:
---   make test
--- or:
---   ./test/run_test.sh test_key_setup.lua

local T = require("testlib")
local H = require("ble_driver_harness")
local deferred = require("deferred")
local ESPHomeClient = require("esphome.client")
local KeySetup = require("esphome.key_setup")
local persist = require("lib.persist")

function C4:GetDevicesByC4iName()
  return {}
end

local real = {}
for _, name in ipairs({ "connect", "setConfig", "isConnected", "getDeviceInfo", "setEncryptionKey", "listEntities" }) do
  real[name] = ESPHomeClient[name]
end

--- A device that answers at once. `device.key` is the key it has, `device.given` the ones it was sent.
local function fake(device)
  local connected, using = false, nil
  device.given = {}
  ESPHomeClient.setConfig = function(self, ip, port, password, key, useOpenssl)
    connected, using = false, not IsEmpty(key) and key or nil
    return real.setConfig(self, ip, port, password, key, useOpenssl)
  end
  ESPHomeClient.isConnected = function()
    return connected
  end
  ESPHomeClient.connect = function(self)
    self._fatalError = nil
    if device.key ~= nil and using == nil then
      self._fatalError = ESPHomeClient.KEY_REQUIRED
      return deferred.new():reject("Disconnected")
    elseif using ~= nil and using ~= (device.key or KeySetup.NO_KEY) then
      return deferred.new():reject("Handshake MAC failure")
    end
    connected = true
    return deferred.new():resolve(true)
  end
  ESPHomeClient.getDeviceInfo = function()
    return deferred.new():resolve({
      name = "panel",
      project_name = device.project,
      api_encryption_provisionable = device.provisionable ~= false and device.key == nil,
    })
  end
  ESPHomeClient.setEncryptionKey = function(_, key)
    table.insert(device.given, { key = key, using = using, saved = KeySetup.saved() })
    if device.refuses then
      return deferred.new():reject("The device didn't accept the encryption key")
    end
    device.key = key
    return deferred.new():resolve(nil)
  end
  ESPHomeClient.listEntities = function()
    device.listed = true
    return deferred.new():reject("Disconnected")
  end
  return device
end

H.use("esphome")

H.test("a new panel gets a key and the driver connects with it", function()
  persist:delete("PanelEncryptionKey")
  local device = fake({ project = "finitelabs.waveshare-touch-lcd-4b" })
  H.boot({ ["IP Address"] = "192.0.2.10" })
  H.fire("RefreshStatus")

  T.eq("one key was sent", #device.given, 1)
  T.eq("over the session for a device with no key", device.given[1].using, KeySetup.NO_KEY)
  T.eq("the key was saved before it was sent", device.given[1].saved, device.given[1].key)
  T.eq("the key is 32 bytes", #C4:Base64Decode(device.given[1].key), 32)
  T.eq("nothing else was asked of the panel first", device.listed, nil)

  H.fire("Heartbeat")
  T.eq("the driver uses the key", Properties["Encryption Key"], device.given[1].key)
  T.eq("and says so", Properties["Authentication Mode"], "Encryption Key")
  T.eq("and is connected", Properties["Driver Status"], "Connected")
end)

H.test("a panel that takes a key late can still be reached", function()
  persist:delete("PanelEncryptionKey")
  local device = fake({ project = "finitelabs.waveshare-touch-lcd-4b" })
  local answer = ESPHomeClient.setEncryptionKey
  ESPHomeClient.setEncryptionKey = function(_, key)
    table.insert(device.given, { key = key })
    return deferred.new():reject("Timed out")
  end
  H.boot({ ["IP Address"] = "192.0.2.10" })
  H.fire("RefreshStatus")
  H.fire("Heartbeat")
  ESPHomeClient.setEncryptionKey = answer
  H.fire("RefreshStatus")
  T.eq("the retry sends the key again", device.given[2].key, device.given[1].key)

  device.key = device.given[1].key
  H.fire("Heartbeat")
  T.eq("and the driver connects with it", Properties["Driver Status"], "Connected")
end)

H.test("two panels never get the same key", function()
  persist:delete("PanelEncryptionKey")
  local first = KeySetup.create()
  persist:delete("PanelEncryptionKey")
  T.check("the keys differ", KeySetup.create() ~= first)
end)

H.test("a driver whose setting was changed goes back to the key it gave", function()
  persist:set("PanelEncryptionKey", "c2F2ZWQ=", true)
  local device = fake({ project = "finitelabs.waveshare-touch-lcd-4b", key = "c2F2ZWQ=" })
  H.boot({ ["IP Address"] = "192.0.2.10", ["Authentication Mode"] = "None" })
  H.fire("Heartbeat")
  T.eq("the saved key is back", Properties["Encryption Key"], "c2F2ZWQ=")
  T.eq("and the driver is connected", Properties["Driver Status"], "Connected")
  T.eq("no new key was sent", #device.given, 0)
end)

H.test("a panel that has a key this driver never gave it stays disconnected", function()
  persist:delete("PanelEncryptionKey")
  fake({ project = "finitelabs.waveshare-touch-lcd-4b", key = "b3RoZXI=" })
  H.boot({ ["IP Address"] = "192.0.2.10" })
  H.fire("Heartbeat")
  T.eq("the setting is left alone", Properties["Authentication Mode"], "None")
  T.check("the status says a key is needed", Properties["Driver Status"]:find("requires encryption key", 1, true))
end)

H.test("a panel that refuses the key is tried again", function()
  local device = fake({ project = "finitelabs.waveshare-touch-lcd-4b", refuses = true })
  H.boot({ ["IP Address"] = "192.0.2.10" })
  H.fire("RefreshStatus")
  T.check("the status says so", Properties["Driver Status"]:find("Encryption setup failed", 1, true))
  T.eq("the setting is left alone", Properties["Authentication Mode"], "None")
  device.refuses = false
  H.fire("Heartbeat")
  H.fire("RefreshStatus")
  T.eq("the second try sends a key", #device.given, 2)
end)

for name, device in pairs({
  ["another maker's device"] = { project = "ratgdo.esphome" },
  ["a device with no project"] = {},
  ["our firmware built with no encryption"] = { project = "finitelabs.waveshare-touch-lcd-4b", provisionable = false },
}) do
  H.test(name .. " gets no key", function()
    fake(device)
    H.boot({ ["IP Address"] = "192.0.2.10" })
    H.fire("RefreshStatus")
    T.eq("no key was sent", #device.given, 0)
    T.eq("the driver goes on to its entities", device.listed, true)
  end)
end

for name, method in pairs(real) do
  ESPHomeClient[name] = method
end

T.finish()
