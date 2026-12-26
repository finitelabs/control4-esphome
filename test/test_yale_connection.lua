-- The Yale lock driver's connection to its lock through a Bluetooth proxy: a connect nobody answers,
-- the connect queue, a CONNECTED without the lock's characteristics, recovery after the reconnects run
-- out, and a proxy that needs a restart, in Poll and Persistent mode.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_yale_connection.lua

local T = require("testlib")

require("c4_shim")

--- Tests that the esphome_yale driver gives up on a CONNECT its parent never
--- answers. Neither CONNECTED nor CONNECTION_FAILED comes back when the message is
--- lost or the proxy restarts mid-connect, and before the timeout the queued
--- command and the connecting state then sat there until something else reset
--- them. The timeout has to free the proxy slot and hand over to the driver's
--- recovery path.
---
--- It and the handshake failures both send DISCONNECT and schedule recovery
--- themselves. The coordinator answers every DISCONNECT with DISCONNECTED, which
--- used to schedule recovery a second time: two reconnect attempts spent on one
--- failure, and a queued lock or unlock retried as a status read.
---
--- A lock or unlock tapped more than 60s before it would be written, retries
--- included, is dropped rather than run late. The lock never saw it, so the proxy
--- is told no status for it; Driver Status says why.
do
  local H = require("ble_driver_harness")
  local yale_protocol = require("esphome.ble.yale_protocol")

  H.use("esphome_yale")

  local PROXY, ESPHOME = 5001, 5002
  local OFFLINE_KEY = string.rep("0123456789ABCDEF", 2)
  local PERSISTENT = { ["Connection Mode"] = "Persistent", ["Offline Key"] = OFFLINE_KEY }

  local SERVICES = SerializeSafe({
    {
      uuid = H.uuidPairs(yale_protocol.UUID.SERVICE),
      characteristics = {
        { uuid = H.uuidPairs(yale_protocol.UUID.WRITE), handle = 20 },
        { uuid = H.uuidPairs(yale_protocol.UUID.READ), handle = 22 },
        { uuid = H.uuidPairs(yale_protocol.UUID.SECURE_WRITE), handle = 24 },
        { uuid = H.uuidPairs(yale_protocol.UUID.SECURE_READ), handle = 26 },
      },
    },
  })

  -- The shim models only AES-128-CBC. The lock never answers the key exchange in
  -- these cases, so what the handshake write carries does not matter: pass the
  -- block through for ECB so startHandshake can send it.
  local realEncrypt = C4.Encrypt
  function C4:Encrypt(cipher, key, iv, data, options)
    if cipher == "AES-128-ECB" then
      return data
    end
    return realEncrypt(self, cipher, key, iv, data, options)
  end
  local realDecrypt = C4.Decrypt
  function C4:Decrypt(cipher, key, iv, data, options)
    if cipher == "AES-128-ECB" then
      return data
    end
    return realDecrypt(self, cipher, key, iv, data, options)
  end

  local function lock()
    H.rfp(PROXY, "LOCK")
  end

  local function connected()
    H.rfp(ESPHOME, "CONNECTED", { name = "Front Door", mac = "AA:BB:CC:DD:EE:FF", services = SERVICES })
  end

  --- Up to the key exchange being on the wire, awaiting the lock's answer.
  local function startHandshake()
    connected()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "true" })
  end

  --- The lock's answer on the secure read: an 18-byte block led by its opcode.
  --- @param opcode integer
  local function secureAnswer(opcode)
    local block = string.char(opcode) .. string.rep("\0", 17)
    H.rfp(ESPHOME, "GATT_NOTIFY_DATA", { handle = "26", data = C4:Base64Encode(block) })
  end

  --- Through the handshake, up to the regular-read subscription being sent.
  local function handshakeDone()
    startHandshake()
    secureAnswer(yale_protocol.Opcode.SEC_MOBILE_TO_LOCK_KEY_EXCHANGE_RESP)
    secureAnswer(yale_protocol.Opcode.SEC_INITIALIZATION_RESP)
  end

  --- The coordinator's answer to a DISCONNECT.
  local function disconnectAnswered()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "Requested" })
  end

  --- The command the armed Reconnect will retry. It only reaches the wire after a
  --- full handshake, which the shim cannot run, so read it from the timer.
  local function retryCommand()
    local fn = TimerFunctions[Timer.Reconnect]
    for i = 1, math.huge do
      local name, value = debug.getupvalue(fn, i)
      if name == nil or name == "retryCommand" then
        return value
      end
    end
  end

  H.test("a CONNECT nobody answers times out, frees the slot and polls again", function()
    H.boot({ ["Offline Key"] = OFFLINE_KEY })
    lock()
    T.eq("LOCK asks the parent to connect", H.count("CONNECT", ESPHOME), 1)
    T.truthy("and arms the connect timeout", H.armed("ConnectionTimeout"))
    T.eq("which outlasts the parent's own", H.delay("ConnectionTimeout"), 200000)

    T.truthy("the timeout fires", H.fire("ConnectionTimeout"))
    T.eq("it sends DISCONNECT so the parent frees any half-open slot", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("Connected is false", H.variable("Connected"), false)
    T.eq("the driver waits for the next poll", Properties["Driver Status"], "Listening (next poll in 60s)")
    T.truthy("the poll is armed", H.armed("PollCycle"))

    H.clearSent()
    T.truthy("the poll fires", H.fire("PollCycle"))
    T.eq("and connects again", H.count("CONNECT", ESPHOME), 1)
    T.truthy("under a fresh timeout", H.armed("ConnectionTimeout"))
  end)

  H.test("the parent's DISCONNECTED answer to that DISCONNECT leaves recovery armed", function()
    -- The coordinator answers every DISCONNECT, connected or not.
    H.boot({ ["Offline Key"] = OFFLINE_KEY })
    lock()
    H.fire("ConnectionTimeout")
    disconnectAnswered()
    T.eq("Connected stays false", H.variable("Connected"), false)
    T.truthy("the poll is still armed", H.armed("PollCycle"))
    T.falsy("and no connect timeout is left behind", H.armed("ConnectionTimeout"))
  end)

  H.test("in Persistent mode the timeout retries the command with backoff", function()
    H.boot(PERSISTENT)
    lock()
    T.truthy("the timeout fires", H.fire("ConnectionTimeout"))
    T.eq("it sends DISCONNECT", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("status shows the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("Connected is false", H.variable("Connected"), false)
    T.truthy("the reconnect is armed", H.armed("Reconnect"))

    H.clearSent()
    T.truthy("the reconnect fires", H.fire("Reconnect"))
    T.eq("and connects again", H.count("CONNECT", ESPHOME), 1)
    T.truthy("under a fresh timeout", H.armed("ConnectionTimeout"))
  end)

  H.test("in Persistent mode the answer to that DISCONNECT is not a second failure", function()
    H.boot(PERSISTENT)
    lock()
    H.fire("ConnectionTimeout")
    T.eq("the timeout is the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("which retries the lock", retryCommand(), "lock")

    disconnectAnswered()
    T.eq("the answer leaves it the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.truthy("with the reconnect still armed", H.armed("Reconnect"))
    T.eq("and still retrying the lock", retryCommand(), "lock")

    H.clearSent()
    T.truthy("the reconnect fires", H.fire("Reconnect"))
    T.eq("and connects again", H.count("CONNECT", ESPHOME), 1)
  end)

  H.test("a handshake the lock never answers times out once, whatever the parent answers", function()
    H.boot(PERSISTENT)
    lock()
    startHandshake()
    T.eq("the key exchange goes to the secure write handle", H.count("GATT_WRITE", ESPHOME), 1)
    T.eq("on handle 24", H.sent[#H.sent].params.handle, "24")

    T.truthy("the handshake timeout fires", H.fire("HandshakeTimeout"))
    T.eq("it sends DISCONNECT", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("status shows the first retry", Properties["Driver Status"], "Reconnecting (1/5)")

    disconnectAnswered()
    T.eq("the answer leaves it the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("still retrying the lock", retryCommand(), "lock")

    H.clearSent()
    T.truthy("the reconnect fires", H.fire("Reconnect"))
    T.eq("and connects again", H.count("CONNECT", ESPHOME), 1)
  end)

  H.test("a failed handshake write fails once, whatever the parent answers", function()
    H.boot(PERSISTENT)
    lock()
    startHandshake()
    H.rfp(ESPHOME, "GATT_WRITE_RESPONSE", { success = "false", error = "133" })
    T.eq("it sends DISCONNECT", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("status shows the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.falsy("the handshake timeout is cancelled", H.armed("HandshakeTimeout"))

    disconnectAnswered()
    T.eq("the answer leaves it the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("and retries the lock", retryCommand(), "lock")
  end)

  H.test("a write answer that arrives after the attempt is over is not a second failure", function()
    H.boot(PERSISTENT)
    lock()
    startHandshake()
    H.fire("HandshakeTimeout")
    H.rfp(ESPHOME, "GATT_WRITE_RESPONSE", { success = "false", error = "133" })
    T.eq("only the timeout disconnected", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("it stays the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("still retrying the lock", retryCommand(), "lock")
  end)

  H.test("a link dropped mid-handshake still recovers, after an earlier failure too", function()
    H.boot(PERSISTENT)
    lock()
    H.fire("ConnectionTimeout")
    disconnectAnswered()
    H.fire("Reconnect")

    -- The retry connects, so a DISCONNECTED now is the lock going away.
    startHandshake()
    H.clearSent()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    T.eq("it counts as the second failure", Properties["Driver Status"], "Reconnecting (2/5)")
    T.truthy("the reconnect is armed", H.armed("Reconnect"))
    T.eq("to retry the lock", retryCommand(), "lock")
    T.falsy("the handshake timeout is cancelled", H.armed("HandshakeTimeout"))
    T.eq("nothing more is sent to a link that is gone", H.count("DISCONNECT", ESPHOME), 0)
  end)

  H.test("CONNECTED cancels the timeout", function()
    H.boot({ ["Offline Key"] = OFFLINE_KEY })
    lock()
    connected()
    T.falsy("the timeout is cancelled", H.armed("ConnectionTimeout"))
    T.eq("and the handshake starts with the secure-read subscription", H.count("GATT_NOTIFY", ESPHOME), 1)
    T.eq("nothing is disconnected", H.count("DISCONNECT", ESPHOME), 0)
  end)

  H.test("CONNECTION_FAILED cancels the timeout", function()
    H.boot({ ["Offline Key"] = OFFLINE_KEY })
    lock()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "No connection slots available" })
    T.falsy("the timeout is cancelled", H.armed("ConnectionTimeout"))
    T.truthy("the failure path arms the poll", H.armed("PollCycle"))
  end)

  H.test("a CONNECTION_FAILED after the timeout is not a second failure", function()
    H.boot(PERSISTENT)
    lock()
    H.fire("ConnectionTimeout")
    disconnectAnswered()
    T.eq("the timeout is the first retry", Properties["Driver Status"], "Reconnecting (1/5)")

    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "timeout" })
    T.eq("the late answer leaves it the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("still retrying the lock", retryCommand(), "lock")
  end)

  H.test("a CONNECTION_FAILED that lands once connected leaves the link alone", function()
    H.boot(PERSISTENT)
    lock()
    H.fire("ConnectionTimeout")
    disconnectAnswered()
    H.fire("Reconnect")
    startHandshake()
    H.clearSent()

    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "timeout" })
    T.eq("it stays the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.falsy("nothing is scheduled to reconnect", H.armed("Reconnect"))
    T.truthy("and the handshake is still waiting on the lock", H.armed("HandshakeTimeout"))
  end)

  --- A forwarded advertisement from the lock.
  local function advertised()
    H.rfp(ESPHOME, "BLE_ADVERTISEMENT", { mac = "AA:BB:CC:DD:EE:FF", advertisement = SerializeSafe({ rssi = -60 }) })
  end

  H.test("in Persistent mode advertisements cannot hold a connect timeout off", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    T.eq("UNLOCK asks the parent to connect", H.count("CONNECT", ESPHOME), 1)
    advertised()
    advertised()
    T.eq("the advertisements send no CONNECT", H.count("CONNECT", ESPHOME), 1)
    T.truthy("the timeout fires", H.fire("ConnectionTimeout"))
    T.eq("and retries the unlock", retryCommand(), "unlock")
  end)

  H.test("in Poll mode the first advertisement during a connect sends nothing", function()
    H.boot({ ["Connection Mode"] = "Poll", ["Offline Key"] = OFFLINE_KEY })
    H.rfp(PROXY, "UNLOCK")
    T.eq("UNLOCK asks the parent to connect", H.count("CONNECT", ESPHOME), 1)
    advertised()
    T.eq("the advertisement sends no CONNECT", H.count("CONNECT", ESPHOME), 1)
  end)

  for _, mode in ipairs({ "Persistent", "Poll" }) do
    H.test("in " .. mode .. " mode a freshly bound lock whose parent's own connect fails still connects", function()
      H.boot({ ["Connection Mode"] = mode, ["Offline Key"] = OFFLINE_KEY })
      OBC[ESPHOME](ESPHOME, "ESPHOME_YALE", true)
      H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "No connection slots available" })
      H.fire("Reconnect")
      H.fire("PollCycle")
      advertised()
      T.eq("it asks the parent to connect", H.count("CONNECT", ESPHOME), 1)
    end)
  end

  for _, mode in ipairs({ "Persistent", "Poll" }) do
    H.test("in " .. mode .. " mode a lock freshly bound to a parent that does not connect it connects", function()
      -- The coordinator connects nothing at bind.
      H.boot({ ["Connection Mode"] = mode, ["Offline Key"] = OFFLINE_KEY })
      OBC[ESPHOME](ESPHOME, "ESPHOME_YALE", true)
      advertised()
      T.eq("its first advertisement asks the parent to connect", H.count("CONNECT", ESPHOME), 1)
      T.eq("and brings it online", Properties["Driver Status"], "Listening")
    end)
  end

  H.test("a failed secure-read subscription releases the link and retries the unlock", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    connected()
    H.clearSent()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "false" })
    T.eq("it sends DISCONNECT", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("status shows the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("and retries the unlock", retryCommand(), "unlock")
    T.falsy("the setup timeout is cancelled", H.armed("SubscribeTimeout"))
  end)

  H.test("a secure-read subscription nobody answers releases the link and retries the unlock", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    connected()
    T.truthy("CONNECTED arms the setup timeout", H.armed("SubscribeTimeout"))
    T.eq("which outlasts the parent's notify and descriptor waits", H.delay("SubscribeTimeout"), 25000)
    H.clearSent()
    T.truthy("the timeout fires", H.fire("SubscribeTimeout"))
    T.eq("it sends DISCONNECT", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("status shows the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("and retries the unlock", retryCommand(), "unlock")
  end)

  H.test("the subscription answer hands over to the handshake timeout", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    startHandshake()
    T.falsy("the setup timeout is cancelled", H.armed("SubscribeTimeout"))
    T.truthy("and the handshake timeout armed", H.armed("HandshakeTimeout"))
  end)

  H.test("a failed subscription answer to an abandoned attempt is not a second failure", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    connected()
    H.fire("SubscribeTimeout")
    disconnectAnswered()
    H.clearSent()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "false" })
    T.eq("nothing more is sent", H.count("DISCONNECT", ESPHOME), 0)
    T.eq("it stays the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("still retrying the unlock", retryCommand(), "unlock")
  end)

  H.test("in Persistent mode an advertisement between CONNECTED and the handshake keeps the unlock", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    connected()
    advertised()
    T.eq("the advertisement sends no CONNECT", H.count("CONNECT", ESPHOME), 1)
    T.falsy("nor re-arms the connect timeout", H.armed("ConnectionTimeout"))
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    T.eq("the unlock is the command retried", retryCommand(), "unlock")
  end)

  for _, mode in ipairs({ "Persistent", "Poll" }) do
    H.test("in " .. mode .. " mode a restart asks for the next advertisement and opens no connection", function()
      H.boot({ ["Connection Mode"] = mode, ["Offline Key"] = OFFLINE_KEY })
      local asked = {}
      for _, s in ipairs(H.bootSent) do
        if s.binding == ESPHOME then
          table.insert(asked, s.command)
        end
      end
      -- REFRESH_STATE would make a direct proxy connect on its own
      T.eq("all it sends its parent", table.concat(asked, ","), "REFRESH_ADVERTISEMENT")
      advertised()
      T.eq("the next advertisement connects, once", H.count("CONNECT", ESPHOME), 1)
      T.eq("and brings it online", Properties["Driver Status"], "Listening")
    end)
  end

  --- A restart with the link still up at the parent.
  local function restartConnected(properties)
    local all = { ["Connection Mode"] = "Persistent", ["Offline Key"] = OFFLINE_KEY, ["Driver Status"] = "Connected" }
    for name, value in pairs(properties or {}) do
      all[name] = value
    end
    H.boot(all)
    H.sent = H.bootSent
  end

  H.test("a restart while connected closes the old link, then connects", function()
    restartConnected()
    T.eq("closes the old link", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("does not connect over it", H.count("CONNECT", ESPHOME), 0)
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    T.eq("its closing is no failure", H.armed("Reconnect"), false)
    advertised()
    T.eq("an advertisement waits for it too", H.count("CONNECT", ESPHOME), 0)
    H.fire("OldLinkClosed")
    T.eq("then connects, with no further advertisement", H.count("CONNECT", ESPHOME), 1)
    advertised()
    T.eq("once", H.count("CONNECT", ESPHOME), 1)
    startHandshake()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    T.eq("losing the new link is a failure", H.armed("Reconnect"), true)
  end)

  H.test("a lock sent while the old link closes goes out on the new one", function()
    restartConnected()
    lock()
    T.eq("waits", H.count("CONNECT", ESPHOME), 0)
    H.fire("OldLinkClosed")
    T.eq("connects once", H.count("CONNECT", ESPHOME), 1)
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "x" })
    H.clearSent()
    H.fire("Reconnect")
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "x" })
    T.eq("and is still the command retried", H.armed("Reconnect"), true)
  end)

  H.test("a restart while connected with no key closes and connects nothing", function()
    restartConnected({ ["Offline Key"] = "" })
    T.eq("no disconnect", H.count("DISCONNECT", ESPHOME), 0)
    T.eq("no wait", H.armed("OldLinkClosed"), false)
  end)

  H.test("unbinding while the old link closes connects nothing", function()
    restartConnected()
    OBC[ESPHOME](ESPHOME, "ESPHOME_YALE", false)
    T.eq("no wait", H.armed("OldLinkClosed"), false)
  end)

  H.test("in Persistent mode the first advertisement connects and the next ones wait for it", function()
    H.boot(PERSISTENT)
    advertised()
    T.eq("the first advertisement asks the parent to connect", H.count("CONNECT", ESPHOME), 1)
    T.truthy("under the connect timeout", H.armed("ConnectionTimeout"))
    advertised()
    T.eq("the next one sends no CONNECT", H.count("CONNECT", ESPHOME), 1)
  end)

  H.test("in Poll mode the first advertisement with nothing queued reads status", function()
    H.boot({ ["Connection Mode"] = "Poll", ["Offline Key"] = OFFLINE_KEY })
    advertised()
    T.eq("it asks the parent to connect", H.count("CONNECT", ESPHOME), 1)
    advertised()
    T.eq("once", H.count("CONNECT", ESPHOME), 1)
  end)

  H.test("in Poll mode a lock rebound after its first status read connects when the parent's connect fails", function()
    H.boot({ ["Connection Mode"] = "Poll", ["Offline Key"] = OFFLINE_KEY })
    advertised()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "No connection slots available" })
    OBC[ESPHOME](ESPHOME, "ESPHOME_YALE", true)
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "No connection slots available" })
    H.clearSent()
    advertised()
    T.eq("it asks the parent to connect", H.count("CONNECT", ESPHOME), 1)
  end)

  H.test("in Poll mode a running lock moved to the coordinator connects on its next advertisement", function()
    H.boot({ ["Connection Mode"] = "Poll", ["Offline Key"] = OFFLINE_KEY })
    advertised()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "No connection slots available" })
    OBC[ESPHOME](ESPHOME, "ESPHOME_YALE", true)
    H.clearSent()
    advertised()
    T.eq("it asks the parent to connect", H.count("CONNECT", ESPHOME), 1)
  end)

  for _, mode in ipairs({ "Persistent", "Poll" }) do
    H.test("in " .. mode .. " mode an advertisement after the parent's bind-time CONNECTED sends nothing", function()
      H.boot({ ["Connection Mode"] = mode, ["Offline Key"] = OFFLINE_KEY })
      OBC[ESPHOME](ESPHOME, "ESPHOME_YALE", true)
      connected()
      advertised()
      T.eq("no CONNECT goes over the link being set up", H.count("CONNECT", ESPHOME), 0)
    end)
  end

  H.test("in Poll mode an advertisement between CONNECTED and the handshake sends nothing", function()
    H.boot({ ["Connection Mode"] = "Poll", ["Offline Key"] = OFFLINE_KEY })
    H.rfp(PROXY, "UNLOCK")
    connected()
    advertised()
    T.eq("the advertisement sends no CONNECT", H.count("CONNECT", ESPHOME), 1)
    T.falsy("nor re-arms the connect timeout", H.armed("ConnectionTimeout"))
  end)

  H.test("in Poll mode an advertisement during a Request Status connect sends nothing", function()
    H.boot({ ["Connection Mode"] = "Poll", ["Offline Key"] = OFFLINE_KEY })
    EC.Request_Status()
    advertised()
    T.eq("one CONNECT", H.count("CONNECT", ESPHOME), 1)
  end)

  H.test("the parent closing the link after its CONNECTION_FAILED is not a second failure", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "timeout" })
    T.eq("the failure is the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    T.eq("the close leaves it the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.truthy("with the reconnect still armed", H.armed("Reconnect"))
  end)

  H.test("a failed subscription answer for a dropped link leaves the retry's connect alone", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    connected()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    H.fire("Reconnect")
    H.clearSent()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "false" })
    T.eq("nothing is disconnected", H.count("DISCONNECT", ESPHOME), 0)
    T.eq("it stays the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.truthy("and the retry's connect timeout is still armed", H.armed("ConnectionTimeout"))
  end)

  H.test("a subscription answer after the setup timeout starts no handshake", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    connected()
    H.fire("SubscribeTimeout")
    disconnectAnswered()
    H.clearSent()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "true" })
    T.eq("no key exchange is written", H.count("GATT_WRITE", ESPHOME), 0)
    T.falsy("no handshake timeout is armed", H.armed("HandshakeTimeout"))
    T.eq("it stays the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
  end)

  H.test("the regular-read subscription sends the queued unlock once answered", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    handshakeDone()
    T.eq("the handshake connects", Properties["Driver Status"], "Connected")
    T.truthy("the regular-read subscription is under the setup timeout", H.armed("SubscribeTimeout"))
    H.clearSent()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "22", success = "true" })
    T.falsy("the answer cancels it", H.armed("SubscribeTimeout"))
    T.eq("and the unlock goes to the write handle", H.count("GATT_WRITE", ESPHOME), 1)
    T.eq("on handle 20", H.sent[#H.sent].params.handle, "20")
  end)

  H.test("a failed regular-read subscription releases the link and retries the unlock", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    handshakeDone()
    H.clearSent()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "22", success = "false" })
    T.eq("it sends DISCONNECT", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("status shows the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("Connected is false", H.variable("Connected"), false)
    T.eq("and retries the unlock", retryCommand(), "unlock")
  end)

  H.test("a regular-read subscription nobody answers releases the link and retries the unlock", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    handshakeDone()
    H.clearSent()
    T.truthy("the timeout fires", H.fire("SubscribeTimeout"))
    T.eq("it sends DISCONNECT", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("status shows the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.eq("and retries the unlock", retryCommand(), "unlock")
  end)

  --- Persistent mode, every retry of a lock spent on a connect nobody answers.
  local function retriesRunOut()
    H.boot(PERSISTENT)
    lock()
    for _ = 1, 5 do
      H.fire("ConnectionTimeout")
      H.fire("Reconnect")
    end
    H.fire("ConnectionTimeout")
  end

  H.test("a failed connect by the parent restarts the retries once they have run out", function()
    retriesRunOut()
    T.eq("the retries run out", Properties["Driver Status"], "Listening (reconnect failed)")
    T.falsy("with nothing armed", H.armed("Reconnect"))

    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "No connection slots available" })
    T.eq("the parent's failure starts a fresh round", Properties["Driver Status"], "Reconnecting (1/5)")
    T.truthy("the reconnect is armed", H.armed("Reconnect"))
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "No connection slots available" })
    T.eq("a second one does not spend an attempt", Properties["Driver Status"], "Reconnecting (1/5)")
  end)

  H.test("once the retries have run out a late failure leaves a tap's link being set up alone", function()
    retriesRunOut()
    H.rfp(PROXY, "UNLOCK")
    connected()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "timeout" })
    T.falsy("nothing is scheduled to reconnect", H.armed("Reconnect"))
    T.truthy("and the subscription is still waited on", H.armed("SubscribeTimeout"))
  end)

  H.test("once the retries have run out a late failure leaves the parent's handshake alone", function()
    retriesRunOut()
    startHandshake()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "timeout" })
    T.falsy("nothing is scheduled to reconnect", H.armed("Reconnect"))
    T.truthy("and the handshake is still waiting on the lock", H.armed("HandshakeTimeout"))
  end)

  H.test("a failed regular-read answer for a dropped link leaves the retry's connect alone", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    handshakeDone()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    H.fire("Reconnect")
    H.clearSent()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "22", success = "false" })
    T.eq("nothing is disconnected", H.count("DISCONNECT", ESPHOME), 0)
    T.eq("it stays the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
  end)

  H.test("a failed subscription on the parent's bind-time link releases it at once", function()
    H.boot(PERSISTENT)
    OBC[ESPHOME](ESPHOME, "ESPHOME_YALE", true)
    connected()
    H.clearSent()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "false" })
    T.eq("it sends DISCONNECT", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("status shows the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
  end)

  H.test("a second answer to the secure-read subscription starts no second handshake", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    startHandshake()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "true" })
    T.eq("one key exchange", H.count("GATT_WRITE", ESPHOME), 1)
  end)

  --- The proxy's answer to a subscription a newer one to the same handle replaced.
  local function superseded()
    H.rfp(
      ESPHOME,
      "GATT_NOTIFY_SUBSCRIBED",
      { handle = "26", success = "false", error = "Superseded by a newer request" }
    )
  end

  H.test("in Poll mode an unlock tapped while the parent's link subscribes outlives the superseded answer", function()
    H.boot({ ["Connection Mode"] = "Poll", ["Offline Key"] = OFFLINE_KEY })
    OBC[ESPHOME](ESPHOME, "ESPHOME_YALE", true)
    connected()
    H.rfp(PROXY, "UNLOCK")
    -- The direct parent answers a CONNECT for a connected lock at once
    connected()
    H.clearSent()
    superseded()
    T.eq("nothing is disconnected", H.count("DISCONNECT", ESPHOME), 0)
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "true" })
    T.eq("the newer answer starts the handshake", H.count("GATT_WRITE", ESPHOME), 1)
  end)

  H.test("a dropped link's subscription superseded by the retry's leaves the retry alone", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "UNLOCK")
    connected()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    H.fire("Reconnect")
    connected()
    H.clearSent()
    superseded()
    T.eq("nothing is disconnected", H.count("DISCONNECT", ESPHOME), 0)
    T.eq("it stays the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
    T.truthy("and the retry's subscription is still waited on", H.armed("SubscribeTimeout"))
  end)

  H.test("once the retries have run out the parent closing the link after its failure is not a second one", function()
    H.boot(PERSISTENT)
    lock()
    for _ = 1, 6 do
      connected()
      H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
      H.fire("Reconnect")
    end
    T.eq("the retries run out on dropped links", Properties["Driver Status"], "Listening (reconnect failed)")
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "Connection failed with code 133" })
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    T.eq("the close leaves it the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
  end)

  H.test("once the retries have run out a late failure leaves the parent's link being set up alone", function()
    retriesRunOut()
    connected()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "GATT discovery failed" })
    T.falsy("nothing is scheduled to reconnect", H.armed("Reconnect"))
    T.truthy("and the subscription is still waited on", H.armed("SubscribeTimeout"))
  end)

  --- What os.time reads inside withClock.
  local now = 0

  --- Run fn with os.time pinned to `now`, and every cipher passed through so the
  --- command written to the lock can be read.
  --- @param fn function
  local function withClock(fn)
    local realTime, encrypt, decrypt = os.time, C4.Encrypt, C4.Decrypt
    os.time = function(...) -- luacheck: ignore
      if select("#", ...) > 0 then
        return realTime(...)
      end
      return now
    end
    function C4:Encrypt(_cipher, _key, _iv, data)
      return data
    end
    function C4:Decrypt(_cipher, _key, _iv, data)
      return data
    end
    local ok, err = pcall(fn)
    os.time, C4.Encrypt, C4.Decrypt = realTime, encrypt, decrypt -- luacheck: ignore
    assert(ok, err)
  end

  --- From CONNECTED to the queued command on the wire.
  local function session()
    handshakeDone()
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "22", success = "true" })
  end

  --- The opcode of the last command written to the regular write handle.
  local function lastCommand()
    for i = #H.sent, 1, -1 do
      local s = H.sent[i]
      if s.command == "GATT_WRITE" and s.params.handle == "20" then
        return string.byte(C4:Base64Decode(s.params.data), 2)
      end
    end
  end

  --- The last lock status sent to the proxy.
  local function lastLockStatus()
    for i = #H.sent, 1, -1 do
      local s = H.sent[i]
      if s.command == "LOCK_STATUS_CHANGED" and s.binding == PROXY then
        return s.params.LOCK_STATUS
      end
    end
  end

  for _, mode in ipairs({
    { name = "Poll", props = { ["Offline Key"] = OFFLINE_KEY } },
    { name = "Persistent", props = PERSISTENT },
  }) do
    H.test(mode.name .. ": an unlock whose CONNECTED arrives 59s after the tap goes out", function()
      withClock(function()
        now = 1000
        H.boot(mode.props)
        H.rfp(PROXY, "UNLOCK")
        now = 1059
        session()
        T.eq("the unlock is written", lastCommand(), yale_protocol.Opcode.UNLOCK)
        T.eq("and nothing reports a fault", lastLockStatus(), nil)
      end)
    end)

    H.test(mode.name .. ": an unlock whose CONNECTED arrives 61s after the tap is dropped", function()
      withClock(function()
        now = 1000
        H.boot(mode.props)
        H.rfp(PROXY, "UNLOCK")
        now = 1061
        session()
        T.eq("a status read goes out instead", lastCommand(), yale_protocol.Opcode.GET_STATUS)
        T.eq("the proxy is told no status for it", lastLockStatus(), nil)
        T.eq("nor is Lock Status", Properties["Lock Status"] ~= "fault", true)
        T.eq("and Driver Status says why", Properties["Driver Status"], "Error: Unlock expired")
      end)
    end)
  end

  H.test("Persistent: a lock retried after the connect timeout is dropped when the retry connects", function()
    withClock(function()
      now = 1000
      H.boot(PERSISTENT)
      lock()
      now = 1200
      H.fire("ConnectionTimeout")
      T.eq("the timeout retries the lock", retryCommand(), "lock")
      now = 1205
      H.fire("Reconnect")
      H.clearSent()
      session()
      T.eq("a status read goes out instead", lastCommand(), yale_protocol.Opcode.GET_STATUS)
      T.eq("the proxy is told no status for it", lastLockStatus(), nil)
      T.eq("and Driver Status says why", Properties["Driver Status"], "Error: Lock expired")
    end)
  end)
end

--- Tests that a Yale lock or unlock sent while a connect is in flight waits for
--- that connect.
do
  local H = require("ble_driver_harness")
  local yale_protocol = require("esphome.ble.yale_protocol")

  H.use("esphome_yale")

  local PROXY, ESPHOME = 5001, 5002
  local OFFLINE_KEY = string.rep("0123456789ABCDEF", 2)
  local POLL = { ["Offline Key"] = OFFLINE_KEY }
  local PERSISTENT = { ["Connection Mode"] = "Persistent", ["Offline Key"] = OFFLINE_KEY }
  local SUPERSEDED = "Superseded by a newer request"

  local SERVICES = SerializeSafe({
    {
      uuid = H.uuidPairs(yale_protocol.UUID.SERVICE),
      characteristics = {
        { uuid = H.uuidPairs(yale_protocol.UUID.WRITE), handle = 20 },
        { uuid = H.uuidPairs(yale_protocol.UUID.READ), handle = 22 },
        { uuid = H.uuidPairs(yale_protocol.UUID.SECURE_WRITE), handle = 24 },
        { uuid = H.uuidPairs(yale_protocol.UUID.SECURE_READ), handle = 26 },
      },
    },
  })

  -- The shim has only padded AES-128-CBC: pass blocks through so the lock's
  -- answers can be written as plaintext
  function C4:Encrypt(_cipher, _key, _iv, data)
    return data
  end
  function C4:Decrypt(_cipher, _key, _iv, data)
    return data
  end

  local function secureAnswer(opcode)
    return C4:Base64Encode(string.char(opcode) .. string.rep("\0", 3) .. "LOCKBYTE" .. string.rep("\0", 6))
  end

  --- From CONNECTED to the queued command on the wire.
  local function session()
    H.rfp(ESPHOME, "CONNECTED", { name = "Front Door", mac = "AA:BB:CC:DD:EE:FF", services = SERVICES })
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "true" })
    H.rfp(ESPHOME, "GATT_NOTIFY_DATA", {
      handle = "26",
      data = secureAnswer(yale_protocol.Opcode.SEC_MOBILE_TO_LOCK_KEY_EXCHANGE_RESP),
    })
    H.rfp(
      ESPHOME,
      "GATT_NOTIFY_DATA",
      { handle = "26", data = secureAnswer(yale_protocol.Opcode.SEC_INITIALIZATION_RESP) }
    )
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "22", success = "true" })
  end

  --- The lock and unlock commands written to the lock, in order.
  local function lockWrites()
    local writes = {}
    for _, s in ipairs(H.sent) do
      if s.command == "GATT_WRITE" and s.params.handle == "20" then
        local opcode = string.byte(C4:Base64Decode(s.params.data), 2)
        if opcode == yale_protocol.Opcode.LOCK then
          table.insert(writes, "LOCK")
        elseif opcode == yale_protocol.Opcode.UNLOCK then
          table.insert(writes, "UNLOCK")
        end
      end
    end
    return table.concat(writes, ",")
  end

  --- A Persistent-mode lock whose link dropped before its handshake: the lock now
  --- waits on Reconnect.
  local function lockDroppedBeforeHandshake()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "LOCK")
    H.rfp(ESPHOME, "CONNECTED", { name = "Front Door", mac = "AA:BB:CC:DD:EE:FF", services = SERVICES })
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "true" })
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    T.truthy("the lock waits on Reconnect", H.armed("Reconnect"))
  end

  --- The opcode of the last command written to the regular write handle.
  local function lastCommand()
    for i = #H.sent, 1, -1 do
      local s = H.sent[i]
      if s.command == "GATT_WRITE" and s.params.handle == "20" then
        return string.byte(C4:Base64Decode(s.params.data), 2)
      end
    end
  end

  for _, mode in ipairs({ { name = "Poll", props = POLL }, { name = "Persistent", props = PERSISTENT } }) do
    H.test(mode.name .. ": a lock during a status connect waits for it and goes out", function()
      H.boot(mode.props)
      EC.Request_Status()
      H.rfp(PROXY, "LOCK")
      T.eq("one CONNECT", H.count("CONNECT", ESPHOME), 1)

      session()
      T.eq("the lock is what goes out", lastCommand(), yale_protocol.Opcode.LOCK)
    end)
  end

  H.test("a connect the parent superseded leaves the newer one and its command alone", function()
    H.boot(POLL)
    H.rfp(PROXY, "UNLOCK")
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = SUPERSEDED })
    T.falsy("no poll is scheduled over it", H.armed("PollCycle"))
    T.truthy("the connect is still timed", H.armed("ConnectionTimeout"))

    session()
    T.eq("the unlock goes out", lastCommand(), yale_protocol.Opcode.UNLOCK)
  end)

  H.test("any other connect failure still ends the attempt", function()
    H.boot(POLL)
    H.rfp(PROXY, "UNLOCK")
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "GATT discovery failed" })
    T.truthy("the next poll is scheduled", H.armed("PollCycle"))
  end)

  H.test("in Persistent mode an unlock tapped while a lock waits to retry replaces it", function()
    lockDroppedBeforeHandshake()
    H.rfp(PROXY, "UNLOCK")
    T.falsy("the lock's retry is dropped", H.armed("Reconnect"))
    H.clearSent()
    session()
    T.eq("only the unlock goes out", lockWrites(), "UNLOCK")
  end)

  H.test("in Persistent mode a lock whose connect fails is retried, not swapped for a status read", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "LOCK")
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "GATT discovery failed" })
    T.eq("a retry is scheduled", Properties["Driver Status"], "Reconnecting (1/5)")
    H.fire("Reconnect")
    H.clearSent()
    session()
    T.eq("the retry sends the lock", lockWrites(), "LOCK")
  end)

  H.test("in Persistent mode an unlock tapped after a failed connect replaces the lock's retry", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "LOCK")
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "No connection slots available" })
    H.rfp(PROXY, "UNLOCK")
    T.falsy("the retry is dropped", H.armed("Reconnect"))
    H.clearSent()
    session()
    T.eq("the unlock goes out", lockWrites(), "UNLOCK")
  end)

  H.test("in Persistent mode Request Status while a lock waits to retry sends the lock now", function()
    lockDroppedBeforeHandshake()
    EC.Request_Status()
    T.falsy("the retry is not left to fire later", H.armed("Reconnect"))
    H.clearSent()
    session()
    T.eq("the lock goes out", lockWrites(), "LOCK")
  end)

  H.test("a lock waiting to retry is dropped with a change of Connection Mode", function()
    lockDroppedBeforeHandshake()
    UpdateProperty("Connection Mode", "Poll")
    OPC.Connection_Mode("Poll")
    H.clearSent()
    EC.Request_Status()
    session()
    T.eq("the status read sends no lock", lockWrites(), "")
  end)

  for _, mode in ipairs({ { name = "Poll", props = POLL }, { name = "Persistent", props = PERSISTENT } }) do
    H.test(mode.name .. ": Request Status during a lock's connect keeps the lock", function()
      H.boot(mode.props)
      H.rfp(PROXY, "LOCK")
      EC.Request_Status()
      T.eq("one CONNECT", H.count("CONNECT", ESPHOME), 1)
      H.clearSent()
      session()
      T.eq("the lock goes out", lockWrites(), "LOCK")
    end)
  end

  --- A lock tapped, then the link up to the given point of its setup.
  local function lockConnectedTo(point)
    H.rfp(ESPHOME, "CONNECTED", { name = "Front Door", mac = "AA:BB:CC:DD:EE:FF", services = SERVICES })
    if point == "connected" then
      return
    end
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "true" })
    if point == "handshake" then
      return
    end
    H.rfp(ESPHOME, "GATT_NOTIFY_DATA", {
      handle = "26",
      data = secureAnswer(yale_protocol.Opcode.SEC_MOBILE_TO_LOCK_KEY_EXCHANGE_RESP),
    })
    H.rfp(
      ESPHOME,
      "GATT_NOTIFY_DATA",
      { handle = "26", data = secureAnswer(yale_protocol.Opcode.SEC_INITIALIZATION_RESP) }
    )
  end

  --- The rest of the setup from that point, up to the queued command on the wire.
  local function setupFinishedFrom(point)
    if point == "connected" then
      H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "true" })
    end
    if point == "connected" or point == "handshake" then
      H.rfp(ESPHOME, "GATT_NOTIFY_DATA", {
        handle = "26",
        data = secureAnswer(yale_protocol.Opcode.SEC_MOBILE_TO_LOCK_KEY_EXCHANGE_RESP),
      })
      H.rfp(
        ESPHOME,
        "GATT_NOTIFY_DATA",
        { handle = "26", data = secureAnswer(yale_protocol.Opcode.SEC_INITIALIZATION_RESP) }
      )
    end
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "22", success = "true" })
  end

  local SETUP_POINTS = {
    { name = "before the secure read is subscribed", point = "connected" },
    { name = "during the handshake", point = "handshake" },
    { name = "while the regular read subscribes", point = "regular read" },
  }

  for _, at in ipairs(SETUP_POINTS) do
    H.test("Request Status " .. at.name .. " keeps the queued lock", function()
      H.boot(POLL)
      H.rfp(PROXY, "LOCK")
      lockConnectedTo(at.point)
      H.clearSent()
      EC.Request_Status()
      T.eq("no second CONNECT", H.count("CONNECT", ESPHOME), 0)
      setupFinishedFrom(at.point)
      T.eq("the lock goes out once", lockWrites(), "LOCK")
    end)

    H.test("during a status connect, a lock tapped " .. at.name .. " waits for it", function()
      H.boot(POLL)
      EC.Request_Status()
      lockConnectedTo(at.point)
      H.clearSent()
      H.rfp(PROXY, "LOCK")
      T.eq("no second CONNECT", H.count("CONNECT", ESPHOME), 0)
      T.eq("nothing is written yet", lockWrites(), "")
      setupFinishedFrom(at.point)
      T.eq("the lock goes out once", lockWrites(), "LOCK")
    end)
  end
end

--- Tests that the esphome_yale driver releases the link and recovers when
--- CONNECTED arrives without the lock's GATT characteristics. Discovery can come
--- back with no services, and with no handles cached from an earlier connect the
--- driver has nothing to talk to. It used to only set an error status: the parent
--- kept the connection slot, Poll mode never polled again and Persistent mode
--- never reconnected.
do
  local H = require("ble_driver_harness")
  local persist = require("lib.persist")

  H.use("esphome_yale")

  local PROXY, ESPHOME = 5001, 5002
  local OFFLINE_KEY = string.rep("0123456789ABCDEF", 2)
  local PERSISTENT = { ["Connection Mode"] = "Persistent", ["Offline Key"] = OFFLINE_KEY }
  local HANDLES = { "WRITE_HANDLE", "READ_HANDLE", "SECURE_WRITE_HANDLE", "SECURE_READ_HANDLE" }
  local NO_CHARACTERISTICS = SerializeSafe({})

  --- A lock that has never connected: no handles cached to fall back on.
  local function boot(properties)
    H.boot(properties, function()
      for _, key in ipairs(HANDLES) do
        persist:delete(key)
      end
    end)
  end

  local function lock()
    H.rfp(PROXY, "LOCK")
  end

  --- @param services string|nil Serialized services; nil leaves them out.
  local function connected(services)
    H.rfp(ESPHOME, "CONNECTED", { name = "Front Door", mac = "AA:BB:CC:DD:EE:FF", services = services })
  end

  --- The coordinator's answer to a DISCONNECT.
  local function disconnectAnswered()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "Requested" })
  end

  --- The command the armed Reconnect will retry.
  local function retryCommand()
    local fn = TimerFunctions[Timer.Reconnect]
    for i = 1, math.huge do
      local name, value = debug.getupvalue(fn, i)
      if name == nil or name == "retryCommand" then
        return value
      end
    end
  end

  local CASES = {
    { name = "characteristics", services = NO_CHARACTERISTICS },
    { name = "services", services = nil },
  }

  for _, case in ipairs(CASES) do
    H.test("Poll mode: CONNECTED without " .. case.name .. " frees the slot and polls again", function()
      boot({ ["Offline Key"] = OFFLINE_KEY })
      lock()
      connected(case.services)
      T.eq("it sends DISCONNECT once", H.count("DISCONNECT", ESPHOME), 1)
      T.eq("Connected is false", H.variable("Connected"), false)
      T.truthy("the poll is armed", H.armed("PollCycle"))
      T.falsy("no connect timeout is left behind", H.armed("ConnectionTimeout"))

      disconnectAnswered()
      T.eq("the parent's answer leaves Connected false", H.variable("Connected"), false)
      T.truthy("and the poll armed", H.armed("PollCycle"))

      H.clearSent()
      T.truthy("the poll fires", H.fire("PollCycle"))
      T.eq("and connects again", H.count("CONNECT", ESPHOME), 1)
    end)

    H.test("Persistent mode: CONNECTED without " .. case.name .. " frees the slot and reconnects", function()
      boot(PERSISTENT)
      lock()
      connected(case.services)
      T.eq("it sends DISCONNECT once", H.count("DISCONNECT", ESPHOME), 1)
      T.eq("status shows the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
      T.eq("Connected is false", H.variable("Connected"), false)
      T.truthy("the reconnect is armed", H.armed("Reconnect"))
      T.eq("to retry the lock", retryCommand(), "lock")

      disconnectAnswered()
      T.eq("the parent's answer leaves it the first retry", Properties["Driver Status"], "Reconnecting (1/5)")
      T.truthy("with the reconnect still armed", H.armed("Reconnect"))
      T.eq("and still retrying the lock", retryCommand(), "lock")

      H.clearSent()
      T.truthy("the reconnect fires", H.fire("Reconnect"))
      T.eq("and connects again", H.count("CONNECT", ESPHOME), 1)
    end)
  end

  H.test("handles cached from an earlier connect still carry a CONNECTED without characteristics", function()
    H.boot(nil, function()
      for i, key in ipairs(HANDLES) do
        persist:set(key, 18 + 2 * i)
      end
    end)
    lock()
    connected(NO_CHARACTERISTICS)
    T.eq("nothing is disconnected", H.count("DISCONNECT", ESPHOME), 0)
    T.eq("the handshake starts on the cached secure-read handle", H.count("GATT_NOTIFY", ESPHOME), 1)
    T.eq("which is handle 26", H.sent[#H.sent].params.handle, "26")
  end)
end

--- Tests that a Yale lock shows a Bluetooth proxy needing a restart in its
--- Driver Status, where its retry and poll text would otherwise hide it.
do
  local H = require("ble_driver_harness")
  local constants = require("constants")

  H.use("esphome_yale")

  local PROXY, ESPHOME = 5001, 5002
  local OFFLINE_KEY = string.rep("0123456789ABCDEF", 2)
  local POLL = { ["Offline Key"] = OFFLINE_KEY }
  local PERSISTENT = { ["Connection Mode"] = "Persistent", ["Offline Key"] = OFFLINE_KEY }
  local NEEDS_RESTART = constants.BLUETOOTH_PROXY_NEEDS_RESTART

  H.test("in Poll mode a proxy needing a restart is shown over the poll schedule", function()
    H.boot(POLL)
    EC.Request_Status()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = NEEDS_RESTART })
    T.eq("the status names the proxy", Properties["Driver Status"], NEEDS_RESTART)
    T.truthy("and the next poll is still scheduled", H.armed("PollCycle"))
  end)

  H.test("in Poll mode any other failure still shows the poll schedule", function()
    H.boot(POLL)
    EC.Request_Status()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "GATT discovery failed" })
    T.eq("the status is the schedule", Properties["Driver Status"], "Listening (next poll in 60s)")
  end)

  H.test("in Persistent mode a proxy needing a restart is shown over the retry count", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "LOCK")
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = NEEDS_RESTART })
    T.eq("the status names the proxy", Properties["Driver Status"], NEEDS_RESTART)
    T.truthy("and the lock is still retried", H.armed("Reconnect"))
  end)

  H.test("once the retries have run out the parent's failed connect still names the proxy", function()
    H.boot(PERSISTENT)
    H.rfp(PROXY, "LOCK")
    for _ = 1, 5 do
      H.fire("ConnectionTimeout")
      H.fire("Reconnect")
    end
    H.fire("ConnectionTimeout")
    T.eq("the retries ran out", Properties["Driver Status"], "Listening (reconnect failed)")

    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = NEEDS_RESTART })
    T.eq("the status names the proxy", Properties["Driver Status"], NEEDS_RESTART)
    T.truthy("and a fresh round is armed", H.armed("Reconnect"))
  end)
end

--- Tests how the esphome_yale driver recovers when it cannot reach the lock:
---
--- - Persistent mode gives up after its reconnect attempts. A later
---   advertisement starts a fresh round, no sooner than five minutes after, so
---   a lock that comes back in range reconnects and one that stays away costs
---   no connection attempts.
--- - The lock proxy is told the lock is offline when the reconnects run out and
---   when the ESPHome connection is removed, once each time.
--- - Poll mode with no Offline Key stops polling and says why, and a key
---   entered later starts it again.
do
  local H = require("ble_driver_harness")
  local yale_protocol = require("esphome.ble.yale_protocol")

  H.use("esphome_yale")

  local PROXY, ESPHOME = 5001, 5002
  local OFFLINE_KEY = string.rep("0123456789ABCDEF", 2)
  local PERSISTENT = { ["Connection Mode"] = "Persistent", ["Offline Key"] = OFFLINE_KEY }
  local MAC = "AA:BB:CC:DD:EE:FF"

  local SERVICES = SerializeSafe({
    {
      uuid = H.uuidPairs(yale_protocol.UUID.SERVICE),
      characteristics = {
        { uuid = H.uuidPairs(yale_protocol.UUID.WRITE), handle = 20 },
        { uuid = H.uuidPairs(yale_protocol.UUID.READ), handle = 22 },
        { uuid = H.uuidPairs(yale_protocol.UUID.SECURE_WRITE), handle = 24 },
        { uuid = H.uuidPairs(yale_protocol.UUID.SECURE_READ), handle = 26 },
      },
    },
  })

  -- A clock the test steps; the driver reads it through os.time.
  local now = 1000000
  local realTime = os.time
  os.time = function(date) -- luacheck: ignore
    return date and realTime(date) or now
  end

  local function advertise()
    H.rfp(ESPHOME, "BLE_ADVERTISEMENT", { mac = MAC, advertisement = SerializeSafe({ rssi = -60 }) })
  end

  local function failConnect()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "Connection timed out" })
  end

  --- The ONLINE_CHANGED states told to the lock proxy since the last clearSent.
  local function toldOnline()
    local states = {}
    for _, s in ipairs(H.sent) do
      if s.command == "ONLINE_CHANGED" and s.binding == PROXY then
        table.insert(states, tostring(s.params.STATE))
      end
    end
    return states
  end

  H.test(
    "Persistent: after its reconnects run out, an advertisement five minutes later starts a fresh round",
    function()
      H.boot(PERSISTENT)
      advertise()
      T.eq("the first advertisement connects", H.count("CONNECT", ESPHOME), 1)
      for _ = 1, 5 do
        failConnect()
        H.fire("Reconnect")
      end
      H.clearSent()
      failConnect()
      T.eq("the sixth failure gives up", Properties["Driver Status"], "Listening (reconnect failed)")
      T.falsy("with no reconnect armed", H.armed("Reconnect"))
      T.eq("and tells the lock proxy the lock is offline", toldOnline(), { "false" })
      T.eq("no advertisement is asked for yet", H.count("REFRESH_ADVERTISEMENT", ESPHOME), 0)
      T.truthy("but one will be", H.armed("ReconnectRound"))
      T.eq("once it can start a round", H.delay("ReconnectRound"), 301000)

      H.clearSent()
      now = now + 60
      advertise()
      T.eq("an advertisement a minute later connects nothing", H.count("CONNECT", ESPHOME), 0)
      now = now + 300
      H.fire("ReconnectRound")
      T.eq("five minutes after giving up it asks for one", H.count("REFRESH_ADVERTISEMENT", ESPHOME), 1)
      advertise()
      T.eq("which starts a fresh round", H.count("CONNECT", ESPHOME), 1)
    end
  )

  H.test("removing the ESPHome connection tells the lock proxy the lock is offline, once", function()
    H.boot(PERSISTENT)
    advertise()
    H.clearSent()
    OBC[ESPHOME](ESPHOME, "ESPHOME_YALE", false)
    T.eq("offline is told", toldOnline(), { "false" })
    H.clearSent()
    OBC[ESPHOME](ESPHOME, "ESPHOME_YALE", false)
    T.eq("and not again", toldOnline(), {})
  end)

  H.test("Poll: with no Offline Key it stops polling and says why, and a key entered later starts it again", function()
    H.boot({})
    H.rfp(PROXY, "LOCK")
    H.rfp(ESPHOME, "CONNECTED", { name = "Front Door", mac = MAC, services = SERVICES })
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "26", success = "true" })
    H.fire("DisconnectDelay")
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "requested" })
    T.falsy("no poll is armed", H.armed("PollCycle"))
    T.eq("Driver Status says why", Properties["Driver Status"], "Error: Offline key required")

    H.clearSent()
    Properties["Offline Key"] = OFFLINE_KEY
    OnPropertyChanged("Offline Key")
    T.eq("an Offline Key puts it back to listening", Properties["Driver Status"], "Listening")
    T.eq("and asks for its next advertisement", H.count("REFRESH_ADVERTISEMENT", ESPHOME), 1)
    advertise()
    T.eq("which reads the lock", H.count("CONNECT", ESPHOME), 1)
  end)

  for _, mode in ipairs({ "Persistent", "Poll" }) do
    H.test(mode .. ": a first Offline Key entered while listening connects at the next advertisement", function()
      H.boot({ ["Connection Mode"] = mode })
      advertise()
      T.eq("with no key it only listens", H.count("CONNECT", ESPHOME), 0)
      Properties["Offline Key"] = OFFLINE_KEY
      OnPropertyChanged("Offline Key")
      T.eq("it asks for the next advertisement", H.count("REFRESH_ADVERTISEMENT", ESPHOME), 1)
      advertise()
      T.eq("which connects", H.count("CONNECT", ESPHOME), 1)
    end)

    H.test("a change to " .. mode .. " mode connects at the next advertisement", function()
      H.boot({ ["Connection Mode"] = mode == "Poll" and "Persistent" or "Poll", ["Offline Key"] = OFFLINE_KEY })
      Properties["Connection Mode"] = mode
      OnPropertyChanged("Connection Mode")
      T.eq("it asks for the next advertisement", H.count("REFRESH_ADVERTISEMENT", ESPHOME), 1)
      advertise()
      T.eq("which connects", H.count("CONNECT", ESPHOME), 1)
    end)
  end

  for _, property in ipairs({
    { name = "Offline Key", value = string.rep("FEDCBA9876543210", 2) },
    { name = "Key Slot", value = "2" },
  }) do
    H.test("Persistent: a corrected " .. property.name .. " connects soon after the reconnects ran out", function()
      H.boot(PERSISTENT)
      advertise()
      for _ = 1, 5 do
        failConnect()
        H.fire("Reconnect")
      end
      failConnect()
      T.eq("the driver has given up", Properties["Driver Status"], "Listening (reconnect failed)")
      H.clearSent()
      now = now + 60
      Properties[property.name] = property.value
      OnPropertyChanged(property.name)
      T.eq("it asks for the next advertisement", H.count("REFRESH_ADVERTISEMENT", ESPHOME), 1)
      advertise()
      T.eq("which connects", H.count("CONNECT", ESPHOME), 1)
    end)
  end

  H.test("clearing the Offline Key asks for nothing", function()
    H.boot(PERSISTENT)
    Properties["Offline Key"] = ""
    OnPropertyChanged("Offline Key")
    T.eq("no advertisement is asked for", H.count("REFRESH_ADVERTISEMENT", ESPHOME), 0)
  end)

  H.test("Reset Driver connects at the next advertisement", function()
    H.boot(PERSISTENT)
    EC.Reset_Driver({ ["Are You Sure?"] = "Yes" })
    T.truthy("it asks for the next advertisement", H.count("REFRESH_ADVERTISEMENT", ESPHOME) > 0)
    advertise()
    T.eq("which connects", H.count("CONNECT", ESPHOME), 1)
  end)
end

T.finish()
