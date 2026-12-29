--- Tests Authentication Mode's Automatic Encryption: the ESPHome driver gives a device that has no key one of its own,
--- keeps it in the hidden Encryption Key property, and does none of it in another mode. It is listed only for a device it
--- works with.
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
local constants = require("constants")
local persist = require("lib.persist")

function C4:GetDevicesByC4iName()
  return {}
end

local shown = {}
function C4:SetPropertyAttribs(name, attribs)
  shown[name] = attribs
end

--- Every list Authentication Mode was given since the last boot, and the selection each was given with.
local lists = {}
function C4:UpdatePropertyList(name, items, selected)
  if name == "Authentication Mode" then
    table.insert(lists, { items = items, selected = selected })
    Properties[name] = selected
  end
end

local real = {}
for _, name in ipairs({ "connect", "setConfig", "isConnected", "getDeviceInfo", "setEncryptionKey", "listEntities" }) do
  real[name] = ESPHomeClient[name]
end

local SAVED = "AutomaticEncryptionKey"
local PLAINTEXT = "Encryption mismatch: device not configured for encryption"

--- A device that answers at once. `device.key` is the key it has, `device.given` the ones it was sent, `device.tried`
--- the ones it was connected to with.
local function fake(device)
  local connected, using = false, nil
  device.given, device.tried = {}, {}
  ESPHomeClient.setConfig = function(self, ip, port, password, key, useOpenssl)
    connected, using = false, not IsEmpty(key) and key or nil
    return real.setConfig(self, ip, port, password, key, useOpenssl)
  end
  ESPHomeClient.isConnected = function()
    return connected
  end
  ESPHomeClient.connect = function(self)
    self._fatalError = nil
    table.insert(device.tried, using or "none")
    if device.offline then
      return deferred.new():reject("Connection timeout")
    elseif device.plaintext and using ~= nil then
      self._fatalError = PLAINTEXT
      return deferred.new():reject("Disconnected")
    elseif (device.key ~= nil or device.strict) and using == nil then
      self._fatalError = ESPHomeClient.KEY_REQUIRED
      return deferred.new():reject("Disconnected")
    elseif using ~= nil and using ~= (device.key or KeySetup.NO_KEY) then
      return deferred.new():reject("Handshake MAC failure")
    end
    connected = true
    return deferred.new():resolve(true)
  end
  ESPHomeClient.getDeviceInfo = function()
    device.asked = true
    return deferred.new():resolve({
      name = "node",
      api_encryption_provisionable = not device.plaintext and not device.old and device.key == nil or nil,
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
    return deferred.new():reject("Disconnected")
  end
  return device
end

--- Starts the driver as added to a project, with these settings.
local function boot(mode, key)
  lists = {}
  H.boot({ ["IP Address"] = "192.0.2.10", ["Authentication Mode"] = mode, ["Encryption Key"] = key or "" })
end

--- Picks an Authentication Mode, as in Composer.
local function pick(mode)
  Properties["Authentication Mode"] = mode
  OPC.Authentication_Mode(mode)
end

local ALWAYS = "None,Password,Encryption Key"
local WITH_AUTOMATIC = ALWAYS .. ",Automatic Encryption"

--- The Authentication Modes listed now.
local function listed()
  return #lists > 0 and lists[#lists].items or nil
end

--- Has the driver ask the connected device about itself.
local function ask()
  H.fire("Heartbeat")
  H.fire("RefreshStatus")
end

H.use("esphome")

H.test("picking Automatic Encryption gives a device with no key one of its own", function()
  persist:delete(SAVED)
  local device = fake({})
  boot("None")
  T.eq("nothing is sent before it is picked", #device.given, 0)

  pick("Automatic Encryption")
  T.eq("one key was sent", #device.given, 1)
  T.eq("over the session for a device with no key", device.given[1].using, KeySetup.NO_KEY)
  T.eq("the key was saved before it was sent", device.given[1].saved, device.given[1].key)
  T.eq("the key is 32 bytes", #C4:Base64Decode(device.given[1].key), 32)

  H.fire("Heartbeat")
  T.eq("the key is in its property", Properties["Encryption Key"], device.given[1].key)
  T.eq("which is hidden", shown["Encryption Key"], constants.HIDE_PROPERTY)
  T.eq("the mode stays as picked", Properties["Authentication Mode"], "Automatic Encryption")
  T.eq("and the driver is connected", Properties["Driver Status"], "Connected")
end)

for _, mode in ipairs({ "None", "Password", "Encryption Key" }) do
  H.test("a device with no key gets none with " .. mode, function()
    persist:delete(SAVED)
    local device = fake({})
    boot(mode, mode == "Encryption Key" and "b3RoZXI=" or nil)
    H.fire("Heartbeat")
    T.eq("no key was sent", #device.given, 0)
  end)
end

H.test("a key entered by hand gives way to the driver's own", function()
  persist:delete(SAVED)
  local device = fake({})
  boot("Encryption Key", "b3RoZXI=")
  pick("Automatic Encryption")
  H.fire("Heartbeat")
  T.eq("one key was sent", #device.given, 1)
  T.eq("it is the one in use", Properties["Encryption Key"], device.given[1].key)
  T.eq("and the driver is connected", Properties["Driver Status"], "Connected")
end)

H.test("a restart connects with the key and sends nothing", function()
  persist:set(SAVED, "c2F2ZWQ=", true)
  local device = fake({ key = "c2F2ZWQ=" })
  boot("Automatic Encryption", "c2F2ZWQ=")
  H.fire("Heartbeat")
  T.eq("the driver is connected", Properties["Driver Status"], "Connected")
  T.eq("no key was sent", #device.given, 0)
  T.eq("only the key was tried", device.tried[1], "c2F2ZWQ=")
end)

H.test("a device that takes a key late can still be reached", function()
  persist:delete(SAVED)
  local device = fake({})
  local answer = ESPHomeClient.setEncryptionKey
  ESPHomeClient.setEncryptionKey = function(_, key)
    table.insert(device.given, { key = key })
    return deferred.new():reject("Timed out")
  end
  boot("None")
  pick("Automatic Encryption")
  T.check("the status says so", Properties["Driver Status"]:find("Encryption setup failed", 1, true))
  H.fire("Heartbeat")
  T.eq("the retry sends the key again", device.given[2].key, device.given[1].key)

  ESPHomeClient.setEncryptionKey = answer
  device.key = device.given[1].key
  H.fire("Heartbeat")
  H.fire("Heartbeat")
  T.eq("and the driver connects with it", Properties["Driver Status"], "Connected")
  T.eq("with no new key", #device.given, 2)
end)

H.test("another mode and back keeps the device's key", function()
  persist:delete(SAVED)
  local device = fake({})
  boot("None")
  pick("Automatic Encryption")
  H.fire("Heartbeat")
  pick("None")
  T.eq("None empties the property", Properties["Encryption Key"], "")
  pick("Automatic Encryption")
  H.fire("Heartbeat")
  T.eq("the key is back", Properties["Encryption Key"], device.key)
  T.eq("and the driver is connected", Properties["Driver Status"], "Connected")
  T.eq("no new key was sent", #device.given, 1)
end)

H.test("an erased device gets its key only when the mode is picked again", function()
  persist:delete(SAVED)
  local device = fake({})
  boot("None")
  pick("Automatic Encryption")
  H.fire("Heartbeat")
  device.key = nil
  boot("Automatic Encryption", device.given[1].key)
  H.fire("Heartbeat")
  T.eq("not by itself", #device.given, 1)
  T.check("the status says why", Properties["Driver Status"]:find("different encryption key", 1, true))
  pick("None")
  pick("Automatic Encryption")
  H.fire("Heartbeat")
  T.eq("it was sent again", #device.given, 2)
  T.eq("and the driver is connected", Properties["Driver Status"], "Connected")
end)

H.test("a device that already has another key is left alone", function()
  persist:delete(SAVED)
  local device = fake({ key = "b3RoZXI=" })
  boot("None")
  pick("Automatic Encryption")
  T.eq("no key was sent", #device.given, 0)
  T.eq("the status says why", Properties["Driver Status"], "The device has a different encryption key")
  T.eq("none was saved for it", KeySetup.saved(), nil)
  T.eq("the property stays empty", Properties["Encryption Key"], "")
end)

H.test("a device without encryption gets no key", function()
  persist:delete(SAVED)
  local device = fake({ plaintext = true })
  boot("None")
  pick("Automatic Encryption")
  T.eq("no key was sent", #device.given, 0)
  T.eq("the status says why", Properties["Driver Status"], PLAINTEXT)
end)

H.test("a device that is offline is set up when it is back", function()
  persist:delete(SAVED)
  local device = fake({ offline = true })
  boot("None")
  pick("Automatic Encryption")
  T.eq("the status says why", Properties["Driver Status"], "Encryption setup failed: Connection timeout")
  device.offline = false
  H.fire("Heartbeat")
  H.fire("Heartbeat")
  T.eq("it has a key", #device.given, 1)
  T.eq("and the driver is connected", Properties["Driver Status"], "Connected")
end)

H.test("a mode picked while the device is asked replaces the setup", function()
  persist:delete(SAVED)
  local device = fake({})
  local pending = deferred.new()
  ESPHomeClient.setEncryptionKey = function()
    return pending
  end
  boot("None")
  pick("Automatic Encryption")
  pick("None")
  local status = Properties["Driver Status"]
  pending:reject("Disconnected")
  T.eq("the ended setup leaves the status alone", Properties["Driver Status"], status)
  T.eq("and the property empty", Properties["Encryption Key"], "")
  T.eq("the device has no key", device.key, nil)
end)

H.test("Automatic Encryption is listed once a device says it can take a key", function()
  persist:delete(SAVED)
  local device = fake({ offline = true })
  boot("None")
  T.eq("not before it answers", listed(), ALWAYS)
  device.offline = false
  ask()
  T.eq("then it is", listed(), WITH_AUTOMATIC)
  T.eq("and the mode is left as it was", lists[#lists].selected, "None")
  local sent = #lists
  device.asked = false
  RefreshStatus()
  H.fire("RefreshStatus")
  T.check("the device was asked again", device.asked)
  T.eq("the same list is not sent again", #lists, sent)
end)

for name, device in pairs({
  ["without encryption"] = { plaintext = true },
  ["whose ESPHome is too old to take a key"] = { old = true },
}) do
  H.test("it is not listed for a device " .. name, function()
    persist:delete(SAVED)
    fake(device)
    boot("None")
    ask()
    T.check("the device was asked", device.asked)
    T.eq("the other modes are listed", listed(), ALWAYS)

    persist:set(SAVED, "c2F2ZWQ=", true)
    boot("None")
    device.asked = false
    T.eq("a key made before lists it until the device answers", listed(), WITH_AUTOMATIC)
    ask()
    T.check("the device was asked again", device.asked)
    T.eq("and no longer then", listed(), ALWAYS)
  end)
end

H.test("it is not listed for a device with a key of its own", function()
  persist:delete(SAVED)
  local device = fake({ key = "b3RoZXI=" })
  boot("Encryption Key", "b3RoZXI=")
  ask()
  T.check("the device was asked", device.asked)
  T.eq("the other modes are listed", listed(), ALWAYS)
  T.eq("and the mode is left as it was", lists[#lists].selected, "Encryption Key")
end)

H.test("it stays listed while in use, and after for the device that has the key", function()
  persist:delete(SAVED)
  local device = fake({})
  boot("None")
  ask()
  pick("Automatic Encryption")
  ask()
  T.eq("the device has its key", #device.given, 1)
  T.eq("it is listed", listed(), WITH_AUTOMATIC)
  boot("Automatic Encryption", device.key)
  T.eq("also right after a restart", listed(), WITH_AUTOMATIC)
  T.eq("which leaves it selected", lists[1].selected, "Automatic Encryption")
  pick("None")
  ask()
  T.eq("and in another mode, which can't connect", listed(), WITH_AUTOMATIC)
  boot("None")
  T.eq("and after a restart in that mode", listed(), WITH_AUTOMATIC)
end)

H.test("it stays listed when the driver's own key is used in Encryption Key mode", function()
  persist:delete(SAVED)
  local device = fake({})
  boot("None")
  ask()
  pick("Automatic Encryption")
  ask()
  device.asked = false
  pick("Encryption Key")
  ask()
  T.check("the device was asked again", device.asked)
  T.eq("it is listed", listed(), WITH_AUTOMATIC)
  pick("None")
  ask()
  T.eq("also once that key is gone from the property", listed(), WITH_AUTOMATIC)
end)

H.test("it is listed for a device with no key that takes no unencrypted connection", function()
  persist:delete(SAVED)
  local device = fake({ strict = true })
  boot("None")
  T.eq("the check waits for the refused connection to close", #device.tried, 1)
  H.fire("Heartbeat")
  T.eq("it is listed", listed(), WITH_AUTOMATIC)
  T.eq("no key was sent", #device.given, 0)
  T.eq("the status says why it can't connect", Properties["Driver Status"], ESPHomeClient.KEY_REQUIRED)
  H.fire("Heartbeat")
  H.fire("Heartbeat")
  T.eq("which a retry leaves", Properties["Driver Status"], ESPHomeClient.KEY_REQUIRED)
  pick("Automatic Encryption")
  H.fire("Heartbeat")
  T.eq("picking it connects", Properties["Driver Status"], "Connected")
end)

H.test("it is not listed for a device with a key of its own that refuses None", function()
  persist:delete(SAVED)
  local device = fake({ key = "b3RoZXI=", strict = true })
  boot("None")
  H.fire("Heartbeat")
  T.eq(
    "the device was tried without a key, then as one with none",
    table.concat(device.tried, " "),
    "none " .. KeySetup.NO_KEY
  )
  T.eq("it is not listed", listed(), ALWAYS)
  T.eq("the status says why it can't connect", Properties["Driver Status"], ESPHomeClient.KEY_REQUIRED)
end)

H.test("a check that a new setting replaced lists nothing", function()
  persist:delete(SAVED)
  local device = fake({ strict = true })
  local pending, connect = deferred.new(), ESPHomeClient.connect
  ESPHomeClient.connect = function(self)
    return #device.tried == 1 and table.insert(device.tried, "pending") == nil and pending or connect(self)
  end
  boot("None")
  H.fire("Heartbeat")
  T.eq("the check is under way", device.tried[2], "pending")
  device.offline = true
  OPC.IP_Address(Properties["IP Address"])
  pending:resolve(true)
  T.eq("it is not listed", listed(), ALWAYS)
end)

for _, name in ipairs({ "IP Address", "Port" }) do
  H.test("a new " .. name .. " forgets what the last device could do", function()
    persist:delete(SAVED)
    local device = fake({})
    boot("None")
    ask()
    T.eq("the last device can take a key", listed(), WITH_AUTOMATIC)
    device.offline = true
    OPC[(name:gsub(" ", "_"))](Properties[name])
    T.eq("the new one has not said", listed(), ALWAYS)
  end)
end

H.test("two drivers never make the same key", function()
  persist:delete(SAVED)
  local first = KeySetup.create()
  persist:delete(SAVED)
  T.check("the keys differ", KeySetup.create() ~= first)
end)

for name, method in pairs(real) do
  ESPHomeClient[name] = method
end

T.section("The client says why the device refused it, though closing its socket is reported first")
local socket = {}
for _, event in ipairs({ "OnConnect", "OnDisconnect", "OnError", "OnRead" }) do
  socket[event] = function(self, handler)
    self[event .. "Handler"] = handler
    return self
  end
end
function socket.Connect(self)
  return self
end
function socket.ReadUpTo() end
function socket.Write() end
function socket.Close(self)
  self:OnDisconnectHandler()
end
local createTcpClient = C4.CreateTCPClient
function C4:CreateTCPClient()
  return socket
end
local function frame(payload)
  return string.char(1, 0, #payload) .. payload
end
local client = ESPHomeClient:new()
client:setConfig("192.0.2.10", 6053, nil, KeySetup.NO_KEY, false)
local reason
client:connect():next(nil, function(err)
  reason = err
end)
socket:OnConnectHandler()
socket:OnReadHandler(frame("\1node\0AABBCCDDEEFF\0"))
socket:OnReadHandler(frame("\1Handshake MAC failure"))
T.eq("a refused key", reason, ESPHomeClient.KEY_REFUSED)

client:connect():next(nil, function(err)
  reason = err
end)
socket:OnErrorHandler(113, "No route to host")
T.eq("an unreachable device", reason, "No route to host")

client:setConfig("192.0.2.10", 6053, nil, nil, false)
client:connect():next(nil, function(err)
  reason = err
end)
socket:OnConnectHandler()
socket:OnReadHandler(frame("\1node\0AABBCCDDEEFF\0"))
T.eq("a device that takes no unencrypted connection", reason, ESPHomeClient.KEY_REQUIRED)

client:connect():next(nil, function(err)
  reason = err
end)
client:connect()
T.eq("an attempt a newer one replaced", reason, ESPHomeClient.SUPERSEDED)
C4.CreateTCPClient = createTcpClient

T.finish()
