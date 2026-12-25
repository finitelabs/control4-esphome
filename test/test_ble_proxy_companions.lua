-- What a Bluetooth proxy (esphome.capabilities.bluetooth_proxy) tells the drivers bound to its
-- devices and the coordinator: the service list and REFRESH_STATE, a link that closes, and the CCCD
-- write before a subscription is answered.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_ble_proxy_companions.lua

local T = require("testlib")

require("c4_shim")

--- Tests that a proxy reports a closed link to whoever holds it: the bound
--- device for a direct link, the coordinator for a link the coordinator made.
--- A link the coordinator asked to close is not reported again.
---
--- Runs the real ESPHome client and the bluetooth_proxy capability with only
--- the wire stubbed: requests are recorded, responses injected.
do
  require("lib.utils")
  require("drivers-common-public.global.lib")
  require("drivers-common-public.global.timer")

  local deferred = require("deferred")
  local ESPHomeProtoSchema = require("esphome.proto_schema")
  local ESPHomeClient = require("esphome.client")
  local BluetoothProxyCapability = require("esphome.capabilities.bluetooth_proxy")
  local BLEAddress = require("esphome.ble.address")

  local MAC = "AA:BB:CC:DD:EE:FF"
  local ADDRESS = BLEAddress.fromString(MAC)
  local COORDINATOR_BINDING = 6001
  local DEVICE_BINDING = 5013
  local Message = ESPHomeProtoSchema.Message

  function C4:SetTimer()
    local timer = {}
    function timer:Cancel() end
    return timer
  end

  local sent

  local function reset()
    sent = {}
    SendToProxy = function(binding, command, params)
      table.insert(sent, { binding = binding, command = command, params = params or {} })
    end
  end

  local function newClient()
    local client = ESPHomeClient:new()
    client.callServiceMethod = function()
      return deferred.new()
    end
    client._btConnections = { free = 3, limit = 3, allocated = {}, initialized = true }
    return client
  end

  local function answer(client, schema, message)
    message.address = ADDRESS
    client:_invokeCallback(schema.id, message, schema)
  end

  local function newProxy(client)
    local proxy = BluetoothProxyCapability:new(client)
    proxy._updateStatusProperty = function() end
    return proxy
  end

  local function slots(proxy, connected)
    proxy:_onConnectionSlots({ free = connected and 2 or 3, limit = 3, allocated = connected and { MAC } or {} })
  end

  local function sentTo(binding, command)
    local out = {}
    for _, s in ipairs(sent) do
      if s.binding == binding and s.command == command then
        table.insert(out, s)
      end
    end
    return out
  end

  --- A link the coordinator made, with its services discovered.
  local function coordinatorLink()
    local client = newClient()
    local proxy = newProxy(client)
    proxy._coordinatorBindingId = COORDINATOR_BINDING
    proxy:handleCoordinatorCommand("GATT_CONNECT", { mac = MAC, requestId = "r1" })
    answer(client, Message.BluetoothDeviceConnectionResponse, { connected = true, mtu = 247 })
    client._btConnections.allocated = { MAC }
    answer(client, Message.BluetoothGATTGetServicesResponse, { services = { { uuid = { 1, 2 }, handle = 10 } } })
    answer(client, Message.BluetoothGATTGetServicesDoneResponse, {})
    slots(proxy, true)
    return proxy
  end

  T.section("a coordinator link that closes is reported to the coordinator")
  do
    reset()
    local proxy = coordinatorLink()
    slots(proxy, false)
    local reports = sentTo(COORDINATOR_BINDING, "GATT_DISCONNECTED")
    T.eq("one report", #reports, 1)
    T.eq("for the device", reports[1] and reports[1].params.mac, MAC)
    T.eq("saying the link closed", reports[1] and reports[1].params.reason, "BLE connection closed")
    T.truthy("naming this proxy", reports[1] and reports[1].params.proxyId ~= nil)
  end

  T.section("a coordinator link it asked to close is not reported")
  do
    reset()
    local proxy = coordinatorLink()
    proxy:handleCoordinatorCommand("GATT_DISCONNECT", { mac = MAC })
    slots(proxy, false)
    T.eq("no report", #sentTo(COORDINATOR_BINDING, "GATT_DISCONNECTED"), 0)
  end

  T.section("a coordinator link is reported once")
  do
    reset()
    local proxy = coordinatorLink()
    slots(proxy, false)
    slots(proxy, false)
    T.eq("one report", #sentTo(COORDINATOR_BINDING, "GATT_DISCONNECTED"), 1)
  end

  T.section("a direct link that closes still reaches the bound device")
  do
    reset()
    local client = newClient()
    local proxy = newProxy(client)
    proxy._coordinatorBindingId = COORDINATOR_BINDING
    proxy._addedDevices[MAC] =
      { mac = MAC, name = "Lock", bindingId = DEVICE_BINDING, addressType = 0, passive = false }
    slots(proxy, true)
    slots(proxy, false)
    T.eq("the device hears DISCONNECTED", #sentTo(DEVICE_BINDING, "DISCONNECTED"), 1)
    T.eq("the coordinator hears nothing", #sentTo(COORDINATOR_BINDING, "GATT_DISCONNECTED"), 0)
  end
end

--- Tests that turning on a characteristic's notifications writes its CCCD
--- before the subscriber hears it is subscribed, through a direct proxy and
--- through the coordinator. ESPHome leaves that write to the API client on V3
--- connections; without it a Yale lock never answers its key exchange and
--- drops the link.
---
--- Runs the real ESPHome client and the bluetooth_proxy capability with only
--- the wire stubbed: requests are recorded, responses injected.
do
  require("lib.utils")
  require("drivers-common-public.global.lib")
  require("drivers-common-public.global.timer")

  local deferred = require("deferred")
  local ESPHomeProtoSchema = require("esphome.proto_schema")
  local ESPHomeClient = require("esphome.client")
  local BluetoothProxyCapability = require("esphome.capabilities.bluetooth_proxy")
  local BLEAddress = require("esphome.ble.address")

  local MAC = "AA:BB:CC:DD:EE:FF"
  local ADDRESS = BLEAddress.fromString(MAC)
  local COORDINATOR_BINDING = 6001
  local DEVICE_BINDING = 5013
  local Message = ESPHomeProtoSchema.Message
  local RPC = ESPHomeProtoSchema.RPC.APIConnection

  local NOTIFY_HANDLE = 121
  local CCCD_HANDLE = 122
  local PLAIN_HANDLE = 119

  --- A service with one notifying characteristic that has a CCCD, and one that
  --- does not notify.
  local SERVICES = {
    {
      uuid = { 1, 2 },
      handle = 118,
      characteristics = {
        { uuid = { 3, 4 }, handle = PLAIN_HANDLE, properties = 0x08 },
        {
          uuid = { 5, 6 },
          handle = NOTIFY_HANDLE,
          properties = 0x10,
          descriptors = { { short_uuid = 0x2902, handle = CCCD_HANDLE } },
        },
      },
    },
  }

  function C4:SetTimer()
    local timer = {}
    function timer:Cancel() end
    return timer
  end

  local requests
  local sent

  local function reset()
    requests = {}
    sent = {}
    SendToProxy = function(binding, command, params)
      table.insert(sent, { binding = binding, command = command, params = params or {} })
    end
  end

  --- A client whose requests go nowhere, with the device's link up.
  local function newClient()
    local client = ESPHomeClient:new()
    client.callServiceMethod = function(_, method, body)
      table.insert(requests, { method = method, body = body })
      return deferred.new()
    end
    client._btConnections = { free = 2, limit = 3, allocated = { MAC }, initialized = true }
    return client
  end

  local function answer(client, schema, message)
    message.address = ADDRESS
    client:_invokeCallback(schema.id, message, schema)
  end

  local function descriptorWrites()
    local out = {}
    for _, r in ipairs(requests) do
      if r.method == RPC.bluetooth_gatt_write_descriptor then
        table.insert(out, r.body)
      end
    end
    return out
  end

  local function subscribedAnswers()
    local out = {}
    for _, s in ipairs(sent) do
      if s.command == "GATT_NOTIFY_SUBSCRIBED" then
        table.insert(out, s)
      end
    end
    return out
  end

  local function notifyConfirmed(client, handle)
    answer(client, Message.BluetoothGATTNotifyResponse, { handle = handle })
  end

  local function descriptorWritten(client)
    answer(client, Message.BluetoothGATTWriteResponse, { handle = CCCD_HANDLE })
  end

  --------------------------------------------------------------------------------
  -- Through the coordinator
  --------------------------------------------------------------------------------

  local function coordinatorProxy(client)
    local proxy = BluetoothProxyCapability:new(client)
    proxy._coordinatorBindingId = COORDINATOR_BINDING
    return proxy
  end

  --- The coordinator's connect, answered with SERVICES.
  local function coordinatorConnected(client, proxy)
    client._btConnections.allocated = {}
    proxy:handleCoordinatorCommand("GATT_CONNECT", { mac = MAC, requestId = "r1" })
    answer(client, Message.BluetoothDeviceConnectionResponse, { connected = true, mtu = 247 })
    client._btConnections.allocated = { MAC }
    answer(client, Message.BluetoothGATTGetServicesResponse, { services = SERVICES })
    answer(client, Message.BluetoothGATTGetServicesDoneResponse, {})
  end

  local function coordinatorNotify(proxy, handle)
    proxy:handleCoordinatorCommand(
      "GATT_NOTIFY",
      { mac = MAC, handle = tostring(handle), enable = "true", requestId = "r2" }
    )
  end

  T.section("coordinator: a subscription writes the CCCD before it is answered")
  do
    reset()
    local client = newClient()
    local proxy = coordinatorProxy(client)
    coordinatorConnected(client, proxy)
    coordinatorNotify(proxy, NOTIFY_HANDLE)
    notifyConfirmed(client, NOTIFY_HANDLE)

    local writes = descriptorWrites()
    T.eq("one descriptor write", #writes, 1)
    T.eq("to the CCCD", writes[1] and writes[1].handle, CCCD_HANDLE)
    T.eq("turning notifications on", writes[1] and writes[1].data, "\1\0")
    T.eq("not answered before the write is", #subscribedAnswers(), 0)

    descriptorWritten(client)
    local answers = subscribedAnswers()
    T.eq("answered once written", #answers, 1)
    T.eq("as a success", answers[1] and answers[1].params.success, "true")
    T.eq("to the coordinator", answers[1] and answers[1].binding, COORDINATOR_BINDING)
  end

  T.section("coordinator: a failed CCCD write still answers")
  do
    reset()
    local client = newClient()
    local proxy = coordinatorProxy(client)
    coordinatorConnected(client, proxy)
    coordinatorNotify(proxy, NOTIFY_HANDLE)
    notifyConfirmed(client, NOTIFY_HANDLE)
    answer(client, Message.BluetoothGATTErrorResponse, { handle = CCCD_HANDLE, error = 3 })
    T.eq("answered", #subscribedAnswers(), 1)
  end

  T.section("coordinator: a characteristic without a CCCD is answered at once")
  do
    reset()
    local client = newClient()
    local proxy = coordinatorProxy(client)
    coordinatorConnected(client, proxy)
    coordinatorNotify(proxy, PLAIN_HANDLE)
    notifyConfirmed(client, PLAIN_HANDLE)
    T.eq("no descriptor write", #descriptorWrites(), 0)
    T.eq("answered", #subscribedAnswers(), 1)
  end

  T.section("coordinator: services from a released link are not reused")
  do
    reset()
    local client = newClient()
    local proxy = coordinatorProxy(client)
    coordinatorConnected(client, proxy)
    proxy:handleCoordinatorCommand("GATT_DISCONNECT", { mac = MAC })
    coordinatorNotify(proxy, NOTIFY_HANDLE)
    notifyConfirmed(client, NOTIFY_HANDLE)
    T.eq("no descriptor write from the old link's services", #descriptorWrites(), 0)
  end

  --------------------------------------------------------------------------------
  -- Through a direct proxy
  --------------------------------------------------------------------------------

  T.section("direct: a subscription writes the CCCD before the child hears it")
  do
    reset()
    local client = newClient()
    local proxy = BluetoothProxyCapability:new(client)
    proxy._addedDevices[MAC] =
      { mac = MAC, name = "Lock", bindingId = DEVICE_BINDING, addressType = 0, passive = false, services = SERVICES }
    proxy:handleCommand(MAC, DEVICE_BINDING, "GATT_NOTIFY", { handle = tostring(NOTIFY_HANDLE), enable = "true" }, {})
    notifyConfirmed(client, NOTIFY_HANDLE)

    local writes = descriptorWrites()
    T.eq("one descriptor write", #writes, 1)
    T.eq("to the CCCD", writes[1] and writes[1].handle, CCCD_HANDLE)
    T.eq("not answered before the write is", #subscribedAnswers(), 0)

    descriptorWritten(client)
    local answers = subscribedAnswers()
    T.eq("answered once written", #answers, 1)
    T.eq("to the child", answers[1] and answers[1].binding, DEVICE_BINDING)
  end

  T.section("direct: without cached services the child is answered at once")
  do
    reset()
    local client = newClient()
    local proxy = BluetoothProxyCapability:new(client)
    proxy._addedDevices[MAC] =
      { mac = MAC, name = "Lock", bindingId = DEVICE_BINDING, addressType = 0, passive = false }
    proxy:handleCommand(MAC, DEVICE_BINDING, "GATT_NOTIFY", { handle = tostring(NOTIFY_HANDLE), enable = "true" }, {})
    notifyConfirmed(client, NOTIFY_HANDLE)
    T.eq("no descriptor write", #descriptorWrites(), 0)
    T.eq("answered", #subscribedAnswers(), 1)
  end
end

--- Tests what a Bluetooth proxy tells the drivers bound to its devices: that the ESPHome connection closed,
--- the full service list of a device whose link is up, and the state a driver asks for with REFRESH_STATE.
---
--- Runs the real ESPHome client and the bluetooth_proxy capability with only the wire stubbed: requests are
--- recorded, responses injected.
do
  require("lib.utils")
  require("drivers-common-public.global.lib")
  require("drivers-common-public.global.timer")

  local deferred = require("deferred")
  local ESPHomeProtoSchema = require("esphome.proto_schema")
  local ESPHomeClient = require("esphome.client")
  local BluetoothProxyCapability = require("esphome.capabilities.bluetooth_proxy")
  local BLEAddress = require("esphome.ble.address")

  local LOCK, SENSOR = "AA:BB:CC:DD:EE:01", "AA:BB:CC:DD:EE:02"
  local LOCK_BINDING, SENSOR_BINDING, COORDINATOR_BINDING = 5013, 5014, 6001
  local Message = ESPHomeProtoSchema.Message
  local SERVICES = { { uuid = { 1, 2 }, handle = 10, characteristics = {} } }

  function C4:SetTimer()
    local timer = {}
    function timer:Cancel() end
    return timer
  end

  -- Each binding of a device here has a driver bound to it.
  function C4:GetBoundConsumerDevices()
    return { [900] = "Bound Driver" }
  end

  local sent

  local function reset()
    sent = {}
    SendToProxy = function(binding, command, params)
      table.insert(sent, { binding = binding, command = command, params = params or {} })
    end
  end

  --- A client whose ESPHome connection is up, with the lock's link allocated.
  local function newClient()
    local client = ESPHomeClient:new()
    client.callServiceMethod = function()
      return deferred.new()
    end
    client.isConnected = function(self)
      return self._up
    end
    client.initBluetoothProxy = function()
      return deferred.new():resolve()
    end
    client._up = true
    client._btConnections = { free = 2, limit = 3, allocated = { LOCK }, initialized = true }
    return client
  end

  --- A proxy with the lock (active, its link up) and a sensor (passive) added and bound.
  local function newProxy(client, lockServices)
    local proxy = BluetoothProxyCapability:new(client)
    proxy._updateStatusProperty = function() end
    proxy._addedDevices[LOCK] = {
      name = "Lock",
      deviceType = "Yale Lock",
      bindingId = LOCK_BINDING,
      addressType = 0,
      passive = false,
      services = lockServices,
    }
    proxy._addedDevices[SENSOR] =
      { name = "Sensor", deviceType = "BTHome", bindingId = SENSOR_BINDING, addressType = 0, passive = true }
    proxy._previousAllocated = { [LOCK] = true }
    return proxy
  end

  local function sentTo(binding, command)
    local out = {}
    for _, s in ipairs(sent) do
      if s.binding == binding and s.command == command then
        table.insert(out, s)
      end
    end
    return out
  end

  --- How many services the last CONNECTED to the lock carried, or nil if none was sent.
  local function lockServiceCount()
    local connected = sentTo(LOCK_BINDING, "CONNECTED")
    local last = connected[#connected]
    return last and #(DeserializeSafe(last.params.services) or {})
  end

  --- Run one case; a throw is one failed check, not the end of the run.
  local function case(name, fn)
    T.section(name)
    local ok, err = pcall(fn)
    T.check("ran without throwing", ok, err)
  end

  case("the ESPHome connection closing tells each bound device once", function()
    reset()
    local client = newClient()
    local proxy = newProxy(client, SERVICES)
    client._up = false
    proxy:disconnected()
    T.eq("the lock hears DISCONNECTED", #sentTo(LOCK_BINDING, "DISCONNECTED"), 1)
    T.eq("so does the sensor", #sentTo(SENSOR_BINDING, "DISCONNECTED"), 1)
    T.eq(
      "saying the ESPHome device is gone",
      Select(sentTo(SENSOR_BINDING, "DISCONNECTED"), 1, "params", "reason"),
      "ESPHome device disconnected"
    )
    T.eq("the lock's services are dropped with its link", proxy._addedDevices[LOCK].services, nil)

    proxy:_onConnectionSlots({ free = 3, limit = 3, allocated = {} })
    T.eq("the first slot report after it does not tell the lock again", #sentTo(LOCK_BINDING, "DISCONNECTED"), 1)

    proxy:disconnected(true)
    T.eq("nor does a second close before the next connection", #sentTo(LOCK_BINDING, "DISCONNECTED"), 1)
  end)

  case("the ESPHome connection closing tells the coordinator the proxy is gone", function()
    reset()
    local proxy = BluetoothProxyCapability:new(newClient())
    proxy._updateStatusProperty = function() end
    proxy._coordinatorConnected = true
    proxy._coordinatorBindingId = COORDINATOR_BINDING
    proxy:disconnected()
    local told = sentTo(COORDINATOR_BINDING, "PROXY_DISCONNECTED")
    T.eq("the coordinator hears PROXY_DISCONNECTED", #told, 1)
    T.eq("naming this proxy", Select(told, 1, "params", "proxyId"), tostring(C4:GetDeviceID()))
  end)

  case("a refresh hands a device whose link is up its full service list", function()
    reset()
    local proxy = newProxy(newClient(), SERVICES)
    proxy:discovered({ bluetooth_proxy_feature_flags = 1 })
    T.eq("the lock hears CONNECTED with its services", lockServiceCount(), 1)
  end)

  case("a device whose link is up with no services cached has them discovered before CONNECTED", function()
    reset()
    local client = newClient()
    local proxy = newProxy(client, nil)
    proxy:onBindingChanged(LOCK_BINDING, true)
    T.eq("no CONNECTED before the services are known", lockServiceCount(), nil)
    local address = BLEAddress.fromString(LOCK)
    client:_invokeCallback(
      Message.BluetoothGATTGetServicesResponse.id,
      { address = address, services = SERVICES },
      Message.BluetoothGATTGetServicesResponse
    )
    client:_invokeCallback(
      Message.BluetoothGATTGetServicesDoneResponse.id,
      { address = address },
      Message.BluetoothGATTGetServicesDoneResponse
    )
    T.eq("then CONNECTED with them", lockServiceCount(), 1)
  end)

  case("a device's REFRESH_STATE gets what a bind gives it", function()
    reset()
    local client = newClient()
    local proxy = newProxy(client, SERVICES)
    RFP[SENSOR_BINDING] = nil
    proxy:handleCommand(SENSOR, SENSOR_BINDING, "REFRESH_STATE", {}, {})
    T.eq("the sensor hears CONNECTED_PASSIVE", #sentTo(SENSOR_BINDING, "CONNECTED_PASSIVE"), 1)
    proxy:handleCommand(LOCK, LOCK_BINDING, "REFRESH_STATE", {}, {})
    T.eq("the lock hears CONNECTED with its services", lockServiceCount(), 1)

    reset()
    client._up = false
    proxy:handleCommand(SENSOR, SENSOR_BINDING, "REFRESH_STATE", {}, {})
    T.eq("with the ESPHome device gone, the sensor hears DISCONNECTED", #sentTo(SENSOR_BINDING, "DISCONNECTED"), 1)
    T.eq("and no CONNECTED_PASSIVE", #sentTo(SENSOR_BINDING, "CONNECTED_PASSIVE"), 0)
  end)

  case("a lock's REFRESH_ADVERTISEMENT opens no connection", function()
    reset()
    local client = newClient()
    local connects = 0
    client.bluetoothDeviceConnect = function()
      connects = connects + 1
      return deferred.new()
    end
    client._btConnections.allocated = {}
    local proxy = newProxy(client)
    proxy:handleCommand(LOCK, LOCK_BINDING, "REFRESH_ADVERTISEMENT", {}, {})
    T.eq("no connect", connects, 0)
    T.eq("and no answer", #sent, 0)
    proxy:handleCommand(LOCK, LOCK_BINDING, "REFRESH_STATE", {}, {})
    T.eq("a REFRESH_STATE does connect", connects, 1)
  end)
end

T.finish()
