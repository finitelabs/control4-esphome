-- How the Bluetooth coordinator routes a bound device's connect through its proxies: a link the
-- proxy reports closed, and the RSSI Freshness of the readings it picks a proxy by.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_coordinator_routing.lua

local T = require("testlib")

require("c4_shim")

--- Tests that the Bluetooth Coordinator tells a bound device when the proxy
--- holding its link reports that the link closed. A Yale lock that refuses its
--- key drops the link right after the key exchange; without this the driver
--- waited out its handshake timeout and never checked the Yale cloud for a key.
do
  local H = require("ble_driver_harness")
  local bindings = require("lib.bindings")
  local persist = require("lib.persist")

  H.use("esphome_bluetooth_coordinator")

  local PROXY_BINDING = 5001
  local SCANNER, OTHER_SCANNER = 101, 102
  local MAC = "AA:BB:CC:DD:EE:01"

  --- What the coordinator sent proxies with C4:SendToDevice.
  local toDevices = {}
  function C4:SendToDevice(deviceId, command, params)
    table.insert(toDevices, { deviceId = deviceId, command = command, params = params or {} })
  end

  local function lastRequestId(command)
    for i = #toDevices, 1, -1 do
      if toDevices[i].command == command then
        return toDevices[i].params.requestId
      end
    end
  end

  local function proxyConnected(proxy)
    OBC[PROXY_BINDING](PROXY_BINDING, "ESPHOME_BLUETOOTH", true, proxy, 1)
    H.rfp(PROXY_BINDING, "PROXY_CONNECTED", {
      proxyId = tostring(proxy),
      roomId = "20",
      roomName = "Kitchen",
      connectionSlots = "3",
      freeSlots = "3",
      featureFlags = "0",
    })
  end

  local function advertise(proxy, rssi)
    H.rfp(PROXY_BINDING, "BLE_ADVERTISEMENT", {
      proxyId = tostring(proxy),
      advertisement = SerializeSafe({ mac = MAC, rssi = rssi }),
    })
  end

  --- The lock's binding on the coordinator.
  local function lockBinding()
    return bindings:getDynamicBinding("coordinator", "bt_" .. MAC:gsub(":", "")).bindingId
  end

  --- A coordinator with two proxies and a Yale lock, connected through SCANNER.
  local function lockConnected()
    H.boot(nil, function()
      for _, name in ipairs({ "presence_tracker", "proxy_registry", "device_registry", "router" }) do
        package.loaded["esphome.ble.coordinator." .. name] = nil
      end
      persist:set("SelectedDevices", {
        [MAC] = {
          mac = MAC,
          name = "Front Door",
          deviceType = "Yale Lock",
          bindingClass = "ESPHOME_YALE",
          passive = false,
          addressType = 0,
        },
      })
    end)
    proxyConnected(SCANNER)
    proxyConnected(OTHER_SCANNER)
    advertise(SCANNER, -60)
    advertise(OTHER_SCANNER, -80)
    toDevices = {}

    local binding = lockBinding()
    H.rfp(binding, "CONNECT", {})
    H.rfp(PROXY_BINDING, "GATT_CONNECT_RESPONSE", {
      proxyId = tostring(SCANNER),
      mac = MAC,
      requestId = lastRequestId("GATT_CONNECT"),
      success = "true",
      services = SerializeSafe({}),
      mtu = "247",
    })
    T.eq("the lock is connected", H.count("CONNECTED", binding), 1)
    H.clearSent()
    return binding
  end

  local function linkClosed(proxy)
    H.rfp(PROXY_BINDING, "GATT_DISCONNECTED", {
      proxyId = tostring(proxy),
      mac = MAC,
      reason = "BLE connection closed",
    })
  end

  local function disconnectedReasons(binding)
    local out = {}
    for _, s in ipairs(H.sent) do
      if s.command == "DISCONNECTED" and s.binding == binding then
        table.insert(out, s.params.reason)
      end
    end
    return table.concat(out, ",")
  end

  H.test("a link the proxy reports closed reaches the lock", function()
    local binding = lockConnected()
    linkClosed(SCANNER)
    T.eq("the lock hears DISCONNECTED", disconnectedReasons(binding), "BLE connection closed")

    linkClosed(SCANNER)
    T.eq("a second report is not passed on", disconnectedReasons(binding), "BLE connection closed")
  end)

  H.test("a closed link is not used for the next write", function()
    local binding = lockConnected()
    linkClosed(SCANNER)
    -- Proxies are chosen by smoothed RSSI, so the other proxy needs a run of readings to lead
    for _ = 1, 20 do
      advertise(SCANNER, -90)
      advertise(OTHER_SCANNER, -40)
    end
    toDevices = {}
    H.rfp(binding, "GATT_WRITE", { handle = "119", data = C4:Base64Encode("x"), response = "true" })
    T.eq("the write goes to the proxy with the stronger signal", toDevices[1] and toDevices[1].deviceId, OTHER_SCANNER)
  end)

  H.test("a report from a proxy that no longer holds the link is ignored", function()
    local binding = lockConnected()
    linkClosed(OTHER_SCANNER)
    T.eq("nothing reaches the lock", disconnectedReasons(binding), "")
  end)

  H.test("after the lock asks to disconnect, the proxy's report adds nothing", function()
    local binding = lockConnected()
    H.rfp(binding, "DISCONNECT", {})
    T.eq("the lock hears its requested DISCONNECTED", disconnectedReasons(binding), "Requested")
    linkClosed(SCANNER)
    T.eq("and no second one", disconnectedReasons(binding), "Requested")
  end)

  H.test("a proxy that loses its ESPHome connection tells the lock, and is used again once it is back", function()
    local binding = lockConnected()
    local proxies = require("esphome.ble.coordinator.proxy_registry")
    H.rfp(PROXY_BINDING, "PROXY_DISCONNECTED", { proxyId = tostring(SCANNER) })
    T.eq("the lock hears DISCONNECTED", disconnectedReasons(binding), "Bluetooth proxy disconnected")
    T.falsy("the proxy reads disconnected", proxies:isProxyConnected(SCANNER))
    T.truthy("its scanner node stays", require("esphome.ble.scanner"):getNode(SCANNER))

    toDevices = {}
    H.rfp(binding, "CONNECT", {})
    T.eq("a new connection goes through the other proxy", Select(toDevices, 1, "deviceId"), OTHER_SCANNER)

    H.rfp(PROXY_BINDING, "PROXY_CONNECTED", {
      proxyId = tostring(SCANNER),
      roomId = "20",
      roomName = "Kitchen",
      connectionSlots = "3",
      freeSlots = "3",
      featureFlags = "0",
    })
    T.truthy("the proxy reads connected again once it reports back", proxies:isProxyConnected(SCANNER))
  end)

  local SENSOR = "AA:BB:CC:DD:EE:02"

  --- A coordinator with a passive sensor selected and no proxy yet.
  local function sensorSelected()
    H.boot(nil, function()
      for _, name in ipairs({ "presence_tracker", "proxy_registry", "device_registry", "router" }) do
        package.loaded["esphome.ble.coordinator." .. name] = nil
      end
      persist:set("SelectedDevices", {
        [SENSOR] = {
          mac = SENSOR,
          name = "Hallway Sensor",
          deviceType = "BTHome",
          bindingClass = "ESPHOME_BTHOME",
          passive = true,
          addressType = 0,
        },
      })
    end)
    H.clearSent()
    return bindings:getDynamicBinding("coordinator", "bt_" .. SENSOR:gsub(":", "")).bindingId
  end

  local function proxyLost(proxy)
    H.rfp(PROXY_BINDING, "PROXY_DISCONNECTED", { proxyId = tostring(proxy) })
  end

  H.test("a passive device's REFRESH_STATE gets what a bind gives it", function()
    local binding = sensorSelected()
    proxyConnected(SCANNER)
    H.clearSent()
    H.rfp(binding, "REFRESH_STATE", {})
    T.eq("the sensor hears CONNECTED_PASSIVE", H.count("CONNECTED_PASSIVE", binding), 1)
  end)

  H.test("a passive device hears when the last proxy goes, and when one is back", function()
    local binding = sensorSelected()
    proxyConnected(SCANNER)
    proxyConnected(OTHER_SCANNER)
    H.clearSent()
    proxyLost(SCANNER)
    T.eq("nothing while another proxy is up", disconnectedReasons(binding), "")
    proxyLost(OTHER_SCANNER)
    T.eq("DISCONNECTED once none is", disconnectedReasons(binding), "ESPHome device disconnected")
    OBC[PROXY_BINDING](PROXY_BINDING, "ESPHOME_BLUETOOTH", false, OTHER_SCANNER, 1)
    T.eq("not again when that proxy is unbound", disconnectedReasons(binding), "ESPHome device disconnected")

    proxyConnected(SCANNER)
    T.eq("CONNECTED_PASSIVE when a proxy is back", H.count("CONNECTED_PASSIVE", binding), 1)
    proxyConnected(OTHER_SCANNER)
    T.eq("once", H.count("CONNECTED_PASSIVE", binding), 1)
  end)

  H.test("unbinding the only proxy tells a passive device too", function()
    local binding = sensorSelected()
    proxyConnected(SCANNER)
    H.clearSent()
    OBC[PROXY_BINDING](PROXY_BINDING, "ESPHOME_BLUETOOTH", false, SCANNER, 1)
    T.eq("the sensor hears DISCONNECTED", disconnectedReasons(binding), "ESPHome device disconnected")
  end)

  H.test("with no proxy, a device that asks or binds hears DISCONNECTED until one connects", function()
    local binding = sensorSelected()
    H.rfp(binding, "REFRESH_STATE", {})
    T.eq("on REFRESH_STATE", disconnectedReasons(binding), "ESPHome device disconnected")
    H.clearSent()
    OBC[binding](binding, "ESPHOME_BTHOME", true, 300, 1)
    T.eq("on a bind", disconnectedReasons(binding), "ESPHome device disconnected")
    T.eq("and no CONNECTED_PASSIVE", H.count("CONNECTED_PASSIVE", binding), 0)
    proxyConnected(SCANNER)
    T.eq("until a proxy connects", H.count("CONNECTED_PASSIVE", binding), 1)
  end)

  H.test("an active device's next advertisement is passed on after an outage, the same or not", function()
    local binding = lockConnected()
    advertise(SCANNER, -60)
    T.eq("a repeat is not passed on", H.count("BLE_ADVERTISEMENT", binding), 0)
    proxyLost(SCANNER)
    proxyLost(OTHER_SCANNER)
    proxyConnected(SCANNER)
    advertise(SCANNER, -60)
    T.eq("the first after the outage is", H.count("BLE_ADVERTISEMENT", binding), 1)
    advertise(SCANNER, -60)
    T.eq("and a repeat after it is not", H.count("BLE_ADVERTISEMENT", binding), 1)
  end)

  H.test("a device's next advertisement is passed on after its driver restarts or is bound, the same or not", function()
    local binding = lockConnected()
    advertise(SCANNER, -60)
    T.eq("a repeat is not passed on", H.count("BLE_ADVERTISEMENT", binding), 0)

    H.rfp(binding, "REFRESH_STATE", {})
    advertise(SCANNER, -60)
    T.eq("the first after a restart is", H.count("BLE_ADVERTISEMENT", binding), 1)
    advertise(SCANNER, -60)
    T.eq("and a repeat after it is not", H.count("BLE_ADVERTISEMENT", binding), 1)

    H.clearSent()
    OBC[binding](binding, "ESPHOME_YALE", true, 300, 1)
    advertise(SCANNER, -60)
    T.eq("the first after a bind is", H.count("BLE_ADVERTISEMENT", binding), 1)
    advertise(SCANNER, -60)
    T.eq("and a repeat after it is not", H.count("BLE_ADVERTISEMENT", binding), 1)
  end)

  H.test("a device's REFRESH_ADVERTISEMENT gets its next advertisement and nothing else", function()
    local binding = lockConnected()
    toDevices = {}
    H.rfp(binding, "REFRESH_ADVERTISEMENT", {})
    T.eq("nothing is sent to it at once", #H.sent, 0)
    T.eq("nor to a proxy", #toDevices, 0)
    advertise(SCANNER, -60)
    T.eq("the same advertisement is passed on", H.count("BLE_ADVERTISEMENT", binding), 1)
    advertise(SCANNER, -60)
    T.eq("and a repeat after it is not", H.count("BLE_ADVERTISEMENT", binding), 1)
  end)

  H.test("a lock whose link goes with the last proxy hears it once", function()
    local binding = lockConnected()
    proxyLost(OTHER_SCANNER)
    T.eq("nothing for the proxy it does not use", disconnectedReasons(binding), "")
    proxyLost(SCANNER)
    T.eq("one DISCONNECTED", disconnectedReasons(binding), "ESPHome device disconnected")
  end)
end

--- Tests that the Bluetooth Coordinator's RSSI Freshness setting decides which readings count when it picks a proxy
--- to connect a device through: a reading older than the setting is not used.
do
  local H = require("ble_driver_harness")
  local bindings = require("lib.bindings")
  local persist = require("lib.persist")

  H.use("esphome_bluetooth_coordinator")

  local PROXY_BINDING = 5001
  local SCANNER = 101
  local MAC = "AA:BB:CC:DD:EE:01"
  local FRESHNESS = "RSSI Freshness (seconds)"

  -- A clock the test steps; the registries read it through os.time.
  local now = 1000000
  local realTime = os.time
  os.time = function(date) -- luacheck: ignore
    return date and realTime(date) or now
  end

  --- What the coordinator sent proxies with C4:SendToDevice.
  local toDevices = {}
  function C4:SendToDevice(deviceId, command, params)
    table.insert(toDevices, { deviceId = deviceId, command = command, params = params or {} })
  end

  --- How many times the coordinator asked a proxy to connect the lock.
  local function connectRequests()
    local n = 0
    for _, sent in ipairs(toDevices) do
      if sent.command == "GATT_CONNECT" then
        n = n + 1
      end
    end
    return n
  end

  --- A coordinator with one proxy that heard a Yale lock, booted with `freshness`.
  local function heardByProxy(freshness)
    H.boot({ [FRESHNESS] = freshness }, function()
      for _, name in ipairs({ "presence_tracker", "proxy_registry", "device_registry", "router" }) do
        package.loaded["esphome.ble.coordinator." .. name] = nil
      end
      persist:set("SelectedDevices", {
        [MAC] = {
          mac = MAC,
          name = "Front Door",
          deviceType = "Yale Lock",
          bindingClass = "ESPHOME_YALE",
          passive = false,
          addressType = 0,
        },
      })
    end)
    OBC[PROXY_BINDING](PROXY_BINDING, "ESPHOME_BLUETOOTH", true, SCANNER, 1)
    H.rfp(PROXY_BINDING, "PROXY_CONNECTED", {
      proxyId = tostring(SCANNER),
      roomId = "20",
      roomName = "Kitchen",
      connectionSlots = "3",
      freeSlots = "3",
      featureFlags = "0",
    })
    H.rfp(PROXY_BINDING, "BLE_ADVERTISEMENT", {
      proxyId = tostring(SCANNER),
      advertisement = SerializeSafe({ mac = MAC, rssi = -60 }),
    })
  end

  --- Ask the coordinator to connect the lock `age` seconds after the proxy last heard it.
  local function connectAfter(age)
    now = now + age
    toDevices = {}
    H.rfp(bindings:getDynamicBinding("coordinator", "bt_" .. MAC:gsub(":", "")).bindingId, "CONNECT", {})
    return connectRequests()
  end

  H.test("a reading older than RSSI Freshness is not used to pick a proxy", function()
    heardByProxy("20")
    T.eq("30 s old against 20 s: no proxy is asked", connectAfter(30), 0)
  end)

  H.test("a reading within RSSI Freshness is used", function()
    heardByProxy("20")
    T.eq("10 s old against 20 s: the proxy is asked", connectAfter(10), 1)
  end)

  H.test("the default of 60 s keeps a 30-s-old reading", function()
    heardByProxy("60")
    T.eq("30 s old against 60 s: the proxy is asked", connectAfter(30), 1)
  end)

  H.test("a change to RSSI Freshness takes effect at once", function()
    heardByProxy("60")
    Properties[FRESHNESS] = "20"
    OnPropertyChanged(FRESHNESS)
    T.eq("30 s old against the new 20 s: no proxy is asked", connectAfter(30), 0)
  end)
end

T.finish()
