-- A SwitchBot press or command that has to connect through a Bluetooth proxy: the connect timeout,
-- the per-channel queue during a connect, a CONNECTED without the characteristics, and a superseded
-- write or subscription.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_switchbot_connection.lua

local T = require("testlib")

require("c4_shim")

--- Tests that the esphome_switchbot driver gives up on a CONNECT its parent never
--- answers. Neither CONNECTED nor CONNECTION_FAILED comes back when the message is
--- lost or the proxy restarts mid-connect, and before the timeout the queued
--- command and the Busy status then sat there until something else reset them,
--- with the press replayed whenever a CONNECTED finally turned up. The timeout
--- has to free the proxy slot and fail the command the way CONNECTION_FAILED does.
---
--- The coordinator answers the timeout's DISCONNECT with DISCONNECTED. That answer
--- must not turn the failure back into "Listening", nor reset a press made since.
---
--- A press queued more than 60s before its CONNECTED is dropped and reported as
--- failed rather than sent late.
do
  local H = require("ble_driver_harness")
  local SwitchBot = require("esphome.ble.parsers.switchbot")
  local bindings = require("lib.bindings")
  local persist = require("lib.persist")
  local values = require("lib.values")

  H.use("esphome_switchbot")

  local ESPHOME = 5001
  local BOT = SwitchBot.DEVICE_NAMES[SwitchBot.DeviceTypeCode.BOT]
  local SERVICE = "CBA20D00-224D-11E6-9FB8-0002A5D5C51B"
  local TX = "CBA20002-224D-11E6-9FB8-0002A5D5C51B"
  local RX = "CBA20003-224D-11E6-9FB8-0002A5D5C51B"

  local SERVICES = SerializeSafe({
    {
      uuid = H.uuidPairs(SERVICE),
      characteristics = {
        { uuid = H.uuidPairs(TX), handle = 12 },
        { uuid = H.uuidPairs(RX), handle = 14 },
      },
    },
  })

  --- A Bot seen before, but with no GATT handles stored, so a press has to connect.
  local function boot()
    H.boot(nil, function()
      persist:delete("TX_HANDLE")
      persist:delete("RX_HANDLE")
      values:update("Device Type", BOT, "STRING")
    end)
  end

  local function press()
    H.rfp(bindings:getDynamicBinding("SwitchBot", "botRelay").bindingId, "ON")
  end

  local function connected()
    H.rfp(ESPHOME, "CONNECTED", { name = "Bot", mac = "AA:BB:CC:DD:EE:FF", deviceType = BOT, services = SERVICES })
  end

  --- The coordinator's answer to a DISCONNECT.
  local function disconnectAnswered()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "Requested" })
  end

  H.test("a CONNECT nobody answers times out, frees the slot and drops the press", function()
    boot()
    press()
    T.eq("the press asks the parent to connect", H.count("CONNECT", ESPHOME), 1)
    T.eq("and shows Busy", Properties["Driver Status"], "Busy")
    T.truthy("and arms the connect timeout", H.armed("ConnectionTimeout"))
    T.eq("which outlasts the parent's own", H.delay("ConnectionTimeout"), 200000)

    T.truthy("the timeout fires", H.fire("ConnectionTimeout"))
    T.eq("it sends DISCONNECT so the parent frees any half-open slot", H.count("DISCONNECT", ESPHOME), 1)
    T.eq("status says why, as CONNECTION_FAILED would", Properties["Driver Status"], "Connection Failed: timeout")
    T.eq("Connected is false", H.variable("Connected"), false)

    disconnectAnswered()
    T.eq("the parent's answer keeps the failure status", Properties["Driver Status"], "Connection Failed: timeout")
    T.eq("and Connected false", H.variable("Connected"), false)

    -- A CONNECTED that turns up after all must not replay the abandoned press.
    H.clearSent()
    connected()
    T.eq("the press is not written", H.count("GATT_WRITE", ESPHOME), 0)
    T.eq("nor anything subscribed", H.count("GATT_NOTIFY", ESPHOME), 0)
    T.truthy("the link is released", H.armed("DisconnectDelay"))
  end)

  H.test("the next press after a timeout connects afresh", function()
    boot()
    press()
    H.fire("ConnectionTimeout")
    H.clearSent()
    press()
    T.eq("it asks the parent to connect again", H.count("CONNECT", ESPHOME), 1)
    T.eq("and shows Busy", Properties["Driver Status"], "Busy")
    T.truthy("under a fresh timeout", H.armed("ConnectionTimeout"))

    -- The answer to the first attempt's DISCONNECT lands after the new press.
    disconnectAnswered()
    T.eq("the new press stays Busy", Properties["Driver Status"], "Busy")
    T.truthy("its timeout stays armed", H.armed("ConnectionTimeout"))
    connected()
    T.eq("and the new press is written once connected", H.count("GATT_WRITE", ESPHOME), 1)
  end)

  H.test("a DISCONNECTED on a live link still goes back to Listening, after a timeout too", function()
    boot()
    press()
    H.fire("ConnectionTimeout")
    disconnectAnswered()
    press()
    connected()
    T.eq("the press is written", H.count("GATT_WRITE", ESPHOME), 1)

    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    T.eq("the driver is listening again", Properties["Driver Status"], "Listening")
    T.eq("Connected is true", H.variable("Connected"), true)
  end)

  H.test("a lost ESPHome device is not taken for a closed link", function()
    boot()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "ESPHome device disconnected" })
    T.eq("the driver waits for the Bot", Properties["Driver Status"], "Waiting for data")
    T.eq("Connected is false", H.variable("Connected"), false)

    press()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "Not connected" })
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "ESPHome device disconnected" })
    T.eq("after a failed press too", Properties["Driver Status"], "Waiting for data")
    T.eq("Connected stays false", H.variable("Connected"), false)
  end)

  H.test("CONNECTED cancels the timeout", function()
    boot()
    press()
    connected()
    T.falsy("the timeout is cancelled", H.armed("ConnectionTimeout"))
    T.eq("and the queued press is written", H.count("GATT_WRITE", ESPHOME), 1)
    T.eq("nothing is disconnected", H.count("DISCONNECT", ESPHOME), 0)
    T.falsy("and no disconnect is scheduled before the write is answered", H.armed("DisconnectDelay"))
  end)

  H.test("CONNECTION_FAILED cancels the timeout", function()
    boot()
    press()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "No connection slots available" })
    T.falsy("the timeout is cancelled", H.armed("ConnectionTimeout"))
    T.eq("status says why", Properties["Driver Status"], "Connection Failed: No connection slots available")
  end)

  H.test("a CONNECTED after the timeout releases the link it was not asked for", function()
    boot()
    press()
    H.fire("ConnectionTimeout")
    disconnectAnswered()
    H.clearSent()

    connected()
    T.eq("the abandoned press is not written", H.count("GATT_WRITE", ESPHOME), 0)
    T.truthy("a disconnect is scheduled", H.armed("DisconnectDelay"))
    T.truthy("which fires", H.fire("DisconnectDelay"))
    T.eq("and sends DISCONNECT", H.count("DISCONNECT", ESPHOME), 1)

    H.rfp(ESPHOME, "DISCONNECTED", { reason = "Requested" })
    T.eq("the driver is listening again", Properties["Driver Status"], "Listening")
  end)

  H.test("a CONNECTION_FAILED after the timeout is ignored", function()
    boot()
    press()
    H.fire("ConnectionTimeout")
    disconnectAnswered()

    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "late" })
    T.eq("the timeout's status stands", Properties["Driver Status"], "Connection Failed: timeout")
  end)

  H.test("a CONNECTION_FAILED that lands once connected leaves the press alone", function()
    boot()
    press()
    H.fire("ConnectionTimeout")
    disconnectAnswered()
    press()
    connected()
    T.eq("the new press is written", H.count("GATT_WRITE", ESPHOME), 1)

    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "late" })
    T.eq("the driver stays Busy", Properties["Driver Status"], "Busy")
    H.rfp(ESPHOME, "GATT_WRITE_RESPONSE", { success = "true" })
    T.truthy("and the write answer still schedules the disconnect", H.armed("DisconnectDelay"))
  end)

  H.test("a Bot the parent connects at bind releases the link", function()
    boot()
    OBC[ESPHOME](ESPHOME, "ESPHOME_SWITCHBOT", true)
    connected()
    T.eq("nothing is subscribed", H.count("GATT_NOTIFY", ESPHOME), 0)
    T.eq("nor written", H.count("GATT_WRITE", ESPHOME), 0)
    T.eq("the disconnect waits the usual delay", H.delay("DisconnectDelay"), 4000)
    T.truthy("and fires", H.fire("DisconnectDelay"))
    T.eq("sending DISCONNECT", H.count("DISCONNECT", ESPHOME), 1)
  end)

  local RELAY = SwitchBot.DEVICE_NAMES[SwitchBot.DeviceTypeCode.RELAY_1]

  H.test("a late CONNECTION_FAILED leaves an encrypted Relay Switch press waiting on its IV alone", function()
    H.boot({ ["Key ID"] = "01", ["Encryption Key"] = string.rep("00", 16) }, function()
      persist:delete("TX_HANDLE")
      persist:delete("RX_HANDLE")
      values:update("Device Type", RELAY, "STRING")
    end)
    local relay = bindings:getDynamicBinding("SwitchBot", "channel1").bindingId
    H.rfp(relay, "ON")
    H.fire("ConnectionTimeout")
    disconnectAnswered()
    H.rfp(relay, "ON")
    H.rfp(ESPHOME, "CONNECTED", { name = "Relay", mac = "AA:BB:CC:DD:EE:FF", deviceType = RELAY, services = SERVICES })
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "14", success = "true" })
    T.eq("the IV is requested", Properties["Encryption Status"], "Requesting IV...")

    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "late" })
    T.eq("the driver stays Busy", Properties["Driver Status"], "Busy")
  end)

  H.test("the parent closing the link after its CONNECTION_FAILED keeps the failure", function()
    boot()
    press()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "timeout" })
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    T.eq("status stays the failure", Properties["Driver Status"], "Connection Failed: timeout")
    T.eq("and Connected false", H.variable("Connected"), false)
  end)

  H.test("the parent closing the link after its CONNECTION_FAILED keeps a press made since", function()
    boot()
    press()
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "timeout" })
    press()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "BLE connection closed" })
    T.eq("the second press is still Busy", Properties["Driver Status"], "Busy")
    H.clearSent()
    connected()
    T.eq("and is written once connected", H.count("GATT_WRITE", ESPHOME), 1)
  end)

  --- What os.time reads inside withClock.
  local now = 0

  --- Run fn with os.time pinned to `now`, so a test sets how long a press waited.
  --- @param fn function
  local function withClock(fn)
    local realTime = os.time
    os.time = function(...) -- luacheck: ignore
      if select("#", ...) > 0 then
        return realTime(...)
      end
      return now
    end
    local ok, err = pcall(fn)
    os.time = realTime -- luacheck: ignore
    assert(ok, err)
  end

  H.test("a press whose CONNECTED arrives 59s after it is written", function()
    withClock(function()
      now = 1000
      boot()
      press()
      now = 1059
      connected()
      T.eq("the press is written", H.count("GATT_WRITE", ESPHOME), 1)
    end)
  end)

  H.test("a press whose CONNECTED arrives 61s after it is dropped and reported failed", function()
    withClock(function()
      now = 1000
      boot()
      press()
      now = 1061
      H.clearSent()
      connected()
      T.eq("the press is not written", H.count("GATT_WRITE", ESPHOME), 0)
      T.eq("the link is released", H.count("DISCONNECT", ESPHOME), 1)
      T.eq("status says why", Properties["Driver Status"], "Error: Command expired")
      T.eq("Connected is false", H.variable("Connected"), false)
      T.eq("the relay is never closed", H.count("CLOSED"), 0)

      disconnectAnswered()
      T.eq("the parent's answer keeps the failure status", Properties["Driver Status"], "Error: Command expired")
    end)
  end)

  H.test("a newer press is timed from when it was made", function()
    withClock(function()
      now = 1000
      boot()
      press()
      now = 1050
      press()
      now = 1100
      connected()
      T.eq("the newer press is written", H.count("GATT_WRITE", ESPHOME), 1)
    end)
  end)
end

--- Tests the esphome_switchbot driver's commands sent while it connects.
---
--- Each command used to ask the parent to connect again, and a second CONNECT
--- mid-connect makes the parent start over: the first attempt then fails with
--- "GATT discovery failed", which dropped the queued command. The driver also
--- held one queued command, so turning on both channels of a Relay 2PM, as a
--- scene does, kept only the last one.
do
  local H = require("ble_driver_harness")
  local SwitchBot = require("esphome.ble.parsers.switchbot")
  local bindings = require("lib.bindings")
  local persist = require("lib.persist")
  local values = require("lib.values")

  H.use("esphome_switchbot")

  local ESPHOME = 5001
  local RELAY_2PM = SwitchBot.DEVICE_NAMES[SwitchBot.DeviceTypeCode.RELAY_2PM]
  local BOT = SwitchBot.DEVICE_NAMES[SwitchBot.DeviceTypeCode.BOT]
  local SERVICE = "CBA20D00-224D-11E6-9FB8-0002A5D5C51B"
  local TX = "CBA20002-224D-11E6-9FB8-0002A5D5C51B"
  local RX = "CBA20003-224D-11E6-9FB8-0002A5D5C51B"
  local CH1_ON = SwitchBot.Commands.RELAY_2PM_CH1_ON:sub(2)
  local CH1_OFF = SwitchBot.Commands.RELAY_2PM_CH1_OFF:sub(2)
  local CH2_ON = SwitchBot.Commands.RELAY_2PM_CH2_ON:sub(2)

  local SERVICES = SerializeSafe({
    {
      uuid = H.uuidPairs(SERVICE),
      characteristics = {
        { uuid = H.uuidPairs(TX), handle = 12 },
        { uuid = H.uuidPairs(RX), handle = 14 },
      },
    },
  })

  -- The shim has no AES-128-CTR, so a command's payload goes out as it is
  function C4:Encrypt(_cipher, _key, _iv, data)
    return data
  end

  --- A device seen before, with no GATT handles stored, so a command has to connect.
  local function boot(deviceType)
    H.boot({ ["Key ID"] = "01", ["Encryption Key"] = string.rep("0123456789abcdef", 2) }, function()
      persist:delete("TX_HANDLE")
      persist:delete("RX_HANDLE")
      values:update("Device Type", deviceType, "STRING")
    end)
  end

  local function channel(n, command)
    H.rfp(bindings:getDynamicBinding("SwitchBot", "channel" .. n).bindingId, command)
  end

  local function connected(deviceType)
    H.rfp(
      ESPHOME,
      "CONNECTED",
      { name = "SwitchBot", mac = "AA:BB:CC:DD:EE:FF", deviceType = deviceType, services = SERVICES }
    )
  end

  local function deviceSays(data)
    H.rfp(ESPHOME, "GATT_NOTIFY_DATA", { handle = "14", data = C4:Base64Encode(data) })
  end

  --- From CONNECTED to the IV answered, after which the first queued command goes out.
  local function relayReady()
    connected(RELAY_2PM)
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "14", success = "true" })
    deviceSays("\x01\x00\x00\x00" .. string.rep("\x11", 16))
  end

  --- The payloads of the commands written so far, the IV request left out.
  local function commandsWritten()
    local out = {}
    for _, sent in ipairs(H.sent) do
      if sent.command == "GATT_WRITE" then
        local data = C4:Base64Decode(sent.params.data)
        for _, payload in ipairs({ CH1_ON, CH1_OFF, CH2_ON }) do
          if data:find(payload, 1, true) then
            table.insert(out, payload)
          end
        end
      end
    end
    return out
  end

  H.test("both channels turned on during a connect go out in order, with one CONNECT", function()
    boot(RELAY_2PM)
    channel(1, "ON")
    channel(2, "ON")
    T.eq("one CONNECT", H.count("CONNECT", ESPHOME), 1)

    relayReady()
    T.eq("channel 1 goes out first", commandsWritten(), { CH1_ON })

    deviceSays("\x01")
    T.eq("channel 2 after channel 1's reply", commandsWritten(), { CH1_ON, CH2_ON })
    T.falsy("the link stays up for its reply", H.armed("DisconnectDelay"))

    deviceSays("\x01")
    T.truthy("then the link is released", H.armed("DisconnectDelay"))
    T.eq("still one CONNECT", H.count("CONNECT", ESPHOME), 1)
  end)

  H.test("a newer command for a channel replaces the one queued for it", function()
    boot(RELAY_2PM)
    channel(1, "ON")
    channel(2, "ON")
    channel(1, "OFF")
    relayReady()
    deviceSays("\x01")
    T.eq("channel 1's last command keeps its place", commandsWritten(), { CH1_OFF, CH2_ON })
  end)

  H.test("a connect that fails drops the queue and says so", function()
    boot(RELAY_2PM)
    channel(1, "ON")
    channel(2, "ON")
    H.rfp(ESPHOME, "CONNECTION_FAILED", { error = "GATT discovery failed" })
    T.eq("the failure is shown", Properties["Driver Status"], "Connection Failed: GATT discovery failed")

    H.clearSent()
    channel(1, "ON")
    T.eq("the next command connects again", H.count("CONNECT", ESPHOME), 1)
    relayReady()
    deviceSays("\x01")
    T.eq("and only it goes out", commandsWritten(), { CH1_ON })
  end)

  H.test("a second Bot press during a connect sends no second CONNECT", function()
    boot(BOT)
    H.rfp(bindings:getDynamicBinding("SwitchBot", "botRelay").bindingId, "ON")
    H.rfp(bindings:getDynamicBinding("SwitchBot", "botRelay").bindingId, "ON")
    T.eq("one CONNECT", H.count("CONNECT", ESPHOME), 1)
    connected(BOT)
    T.eq("the press is written once", H.count("GATT_WRITE", ESPHOME), 1)
  end)

  local function writeAnswered()
    H.rfp(ESPHOME, "GATT_WRITE_RESPONSE", { success = "true", error = "0" })
  end

  H.test("a command sent while another waits for its reply goes out after that reply", function()
    boot(RELAY_2PM)
    channel(1, "ON")
    relayReady()
    writeAnswered()
    channel(2, "ON")
    T.eq("channel 2 waits", commandsWritten(), { CH1_ON })
    T.eq("without connecting again", H.count("CONNECT", ESPHOME), 1)

    deviceSays("\x01")
    T.eq("and goes out on channel 1's reply", commandsWritten(), { CH1_ON, CH2_ON })
  end)

  H.test("a reply that never comes does not hold the next command", function()
    boot(RELAY_2PM)
    channel(1, "ON")
    relayReady()
    writeAnswered()
    channel(2, "ON")
    T.truthy("the reply is timed", H.armed("CommandReply"))
    T.truthy("the wait runs out", H.fire("CommandReply"))
    T.eq("channel 2 goes out", commandsWritten(), { CH1_ON, CH2_ON })
  end)

  H.test("a Plug Mini sends the next command on the write's answer and then lets the link go", function()
    local PLUG = SwitchBot.DEVICE_NAMES[SwitchBot.DeviceTypeCode.PLUG_MINI]
    boot(PLUG)
    channel(1, "ON")
    connected(PLUG)
    T.eq("the first command goes out", H.count("GATT_WRITE", ESPHOME), 1)
    channel(1, "OFF")
    T.eq("the next one waits for its answer", H.count("GATT_WRITE", ESPHOME), 1)

    writeAnswered()
    T.eq("and goes out on it", H.count("GATT_WRITE", ESPHOME), 2)
    T.falsy("the link stays up meanwhile", H.armed("DisconnectDelay"))

    writeAnswered()
    T.truthy("then the link is released", H.armed("DisconnectDelay"))
  end)

  --- What os.time reads inside withClock.
  local now = 0

  --- Run fn with os.time pinned to `now`, so a test sets how long a command waited.
  --- @param fn function
  local function withClock(fn)
    local realTime = os.time
    os.time = function(...) -- luacheck: ignore
      if select("#", ...) > 0 then
        return realTime(...)
      end
      return now
    end
    local ok, err = pcall(fn)
    os.time = realTime -- luacheck: ignore
    assert(ok, err)
  end

  H.test("a command queued over 60s is dropped and the next one still goes out", function()
    withClock(function()
      now = 1000
      boot(RELAY_2PM)
      channel(1, "ON")
      now = 1030
      channel(2, "ON")
      now = 1061
      relayReady()
      T.eq("only channel 2 goes out", commandsWritten(), { CH2_ON })
      T.falsy("and the attempt is not given up", Properties["Driver Status"] == "Error: Command expired")
    end)
  end)
end

--- Tests that the esphome_switchbot driver releases the link when CONNECTED
--- arrives without the device's GATT characteristics. Discovery can come back
--- with no services, and with no handles cached from an earlier connect the
--- driver has nothing to write to. It used to only set an error status, leaving
--- the parent holding the connection slot and the press queued.
---
--- The coordinator answers the DISCONNECT with DISCONNECTED. That answer must not
--- turn the failure back into "Listening".
---
--- With cached handles the link is usable, but an encrypted switch with no key
--- still has nothing it can send, and has to release the link there too.
do
  local H = require("ble_driver_harness")
  local SwitchBot = require("esphome.ble.parsers.switchbot")
  local bindings = require("lib.bindings")
  local persist = require("lib.persist")
  local values = require("lib.values")

  H.use("esphome_switchbot")

  local ESPHOME = 5001
  local BOT = SwitchBot.DEVICE_NAMES[SwitchBot.DeviceTypeCode.BOT]
  local RELAY = SwitchBot.DEVICE_NAMES[SwitchBot.DeviceTypeCode.RELAY_1]
  local SERVICE = "CBA20D00-224D-11E6-9FB8-0002A5D5C51B"
  local TX = "CBA20002-224D-11E6-9FB8-0002A5D5C51B"
  local RX = "CBA20003-224D-11E6-9FB8-0002A5D5C51B"

  local SERVICES = SerializeSafe({
    {
      uuid = H.uuidPairs(SERVICE),
      characteristics = {
        { uuid = H.uuidPairs(TX), handle = 12 },
        { uuid = H.uuidPairs(RX), handle = 14 },
      },
    },
  })
  local NO_CHARACTERISTICS = SerializeSafe({})

  --- A Bot seen before, but with no GATT handles stored, so a press has to connect.
  local function boot()
    H.boot(nil, function()
      persist:delete("TX_HANDLE")
      persist:delete("RX_HANDLE")
      values:update("Device Type", BOT, "STRING")
    end)
  end

  local function press()
    H.rfp(bindings:getDynamicBinding("SwitchBot", "botRelay").bindingId, "ON")
  end

  --- @param services string|nil Serialized services; nil leaves them out.
  --- @param deviceType string|nil Defaults to the Bot.
  local function connected(services, deviceType)
    H.rfp(ESPHOME, "CONNECTED", {
      name = "SwitchBot",
      mac = "AA:BB:CC:DD:EE:FF",
      deviceType = deviceType or BOT,
      services = services,
    })
  end

  --- The coordinator's answer to a DISCONNECT.
  local function disconnectAnswered()
    H.rfp(ESPHOME, "DISCONNECTED", { reason = "Requested" })
  end

  local CASES = {
    { name = "characteristics", services = NO_CHARACTERISTICS, status = "Error: Missing characteristics" },
    { name = "services", services = nil, status = "Error: Missing services" },
  }

  for _, case in ipairs(CASES) do
    H.test("CONNECTED without " .. case.name .. " frees the slot and drops the press", function()
      boot()
      press()
      connected(case.services)
      T.eq("it sends DISCONNECT once", H.count("DISCONNECT", ESPHOME), 1)
      T.eq("status says why", Properties["Driver Status"], case.status)
      T.eq("Connected is false", H.variable("Connected"), false)
      T.falsy("no connect timeout is left behind", H.armed("ConnectionTimeout"))

      disconnectAnswered()
      T.eq("the parent's answer keeps the failure status", Properties["Driver Status"], case.status)
      T.eq("and Connected false", H.variable("Connected"), false)

      -- A later CONNECTED with the characteristics must not replay the dropped press.
      H.clearSent()
      connected(SERVICES)
      T.eq("the press is not written", H.count("GATT_WRITE", ESPHOME), 0)
    end)

    H.test("the next press after a CONNECTED without " .. case.name .. " connects afresh", function()
      boot()
      press()
      connected(case.services)
      disconnectAnswered()

      H.clearSent()
      press()
      T.eq("it asks the parent to connect again", H.count("CONNECT", ESPHOME), 1)
      T.eq("and shows Busy", Properties["Driver Status"], "Busy")
      connected(SERVICES)
      T.eq("and is written once connected", H.count("GATT_WRITE", ESPHOME), 1)
    end)
  end

  H.test("handles cached from an earlier connect still carry a CONNECTED without characteristics", function()
    H.boot(nil, function()
      persist:set("TX_HANDLE", 12)
      persist:set("RX_HANDLE", 14)
      values:update("Device Type", BOT, "STRING")
    end)
    connected(NO_CHARACTERISTICS)
    T.eq("nothing is disconnected", H.count("DISCONNECT", ESPHOME), 0)
    T.eq("and no error is shown", Properties["Driver Status"]:find("Error", 1, true), nil)
  end)

  local NO_KEY_CASES = {
    { name = "with its characteristics", services = SERVICES },
    { name = "on cached handles", services = NO_CHARACTERISTICS },
  }

  for _, case in ipairs(NO_KEY_CASES) do
    H.test("an encrypted switch with no key releases a link that comes up " .. case.name, function()
      H.boot(nil, function()
        persist:set("TX_HANDLE", 12)
        persist:set("RX_HANDLE", 14)
        values:update("Device Type", RELAY, "STRING")
      end)
      -- Boot already shows this status; clear it so CONNECTED has to set it.
      Properties["Encryption Status"] = ""
      H.rfp(bindings:getDynamicBinding("SwitchBot", "channel1").bindingId, "ON")
      T.eq("the press asks the parent to connect", H.count("CONNECT", ESPHOME), 1)

      connected(case.services, RELAY)
      T.eq("Encryption Status says why", Properties["Encryption Status"], "Required - Not Configured")
      T.truthy("the disconnect is scheduled", H.armed("DisconnectDelay"))
      T.truthy("and fires", H.fire("DisconnectDelay"))
      T.eq("sending DISCONNECT once", H.count("DISCONNECT", ESPHOME), 1)

      disconnectAnswered()
      T.eq("the driver is listening again", Properties["Driver Status"], "Listening")
      T.eq("nothing was written", H.count("GATT_WRITE", ESPHOME), 0)
    end)
  end
end

--- Tests the esphome_switchbot driver against the parent's superseded answers.
---
--- The parent keys write callbacks by handle, so a write sent while an earlier
--- one to the same handle is unacknowledged makes the earlier one report
--- "Superseded by a newer request"; the newer write still answers. An encrypted
--- Relay writes the IV request, the device answers it by notification, and the
--- command goes out to the same handle at once. The IV write's superseded answer
--- was taken for the command failing: the driver stopped waiting for the
--- command's reply, so a device that refused the command, as with a wrong
--- encryption key, went unreported.
do
  local H = require("ble_driver_harness")
  local SwitchBot = require("esphome.ble.parsers.switchbot")
  local bindings = require("lib.bindings")
  local persist = require("lib.persist")
  local values = require("lib.values")

  H.use("esphome_switchbot")

  local ESPHOME = 5001
  local RELAY = SwitchBot.DEVICE_NAMES[SwitchBot.DeviceTypeCode.RELAY_1]
  local SERVICE = "CBA20D00-224D-11E6-9FB8-0002A5D5C51B"
  local TX = "CBA20002-224D-11E6-9FB8-0002A5D5C51B"
  local RX = "CBA20003-224D-11E6-9FB8-0002A5D5C51B"
  local SUPERSEDED = "Superseded by a newer request"

  local SERVICES = SerializeSafe({
    {
      uuid = H.uuidPairs(SERVICE),
      characteristics = {
        { uuid = H.uuidPairs(TX), handle = 12 },
        { uuid = H.uuidPairs(RX), handle = 14 },
      },
    },
  })

  -- The shim has no AES-128-CTR, and the device never sees what is written here
  function C4:Encrypt(_cipher, _key, _iv, data)
    return data
  end

  --- A Relay seen before, with its keys set and no GATT handles stored.
  local function boot()
    H.boot({ ["Key ID"] = "01", ["Encryption Key"] = string.rep("0123456789abcdef", 2) }, function()
      persist:delete("TX_HANDLE")
      persist:delete("RX_HANDLE")
      values:update("Device Type", RELAY, "STRING")
    end)
  end

  local function turnOn()
    H.rfp(bindings:getDynamicBinding("SwitchBot", "channel1").bindingId, "ON")
  end

  --- A device notification on the RX handle.
  local function deviceSays(data)
    H.rfp(ESPHOME, "GATT_NOTIFY_DATA", { handle = "14", data = C4:Base64Encode(data) })
  end

  --- The last GATT write sent.
  local function lastWrite()
    for i = #H.sent, 1, -1 do
      if H.sent[i].command == "GATT_WRITE" then
        return H.sent[i]
      end
    end
  end

  local function writeAnswered(success, err)
    H.rfp(ESPHOME, "GATT_WRITE_RESPONSE", { success = success and "true" or "false", error = err or "0" })
  end

  --- From CONNECTED to the IV request on the wire.
  local function connectAndRequestIV()
    H.rfp(ESPHOME, "CONNECTED", { name = "Relay", mac = "AA:BB:CC:DD:EE:FF", deviceType = RELAY, services = SERVICES })
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "14", success = "true" })
  end

  --- The device's IV, after which the queued command goes out.
  local function ivAnswered()
    deviceSays("\x01\x00\x00\x00" .. string.rep("\x11", 16))
  end

  H.test("the command superseding the IV request's write still gets its reply read", function()
    boot()
    turnOn()
    connectAndRequestIV()
    T.eq("the IV request goes out", H.count("GATT_WRITE", ESPHOME), 1)
    ivAnswered()
    T.eq("and the command after it, on the same handle", H.count("GATT_WRITE", ESPHOME), 2)
    T.eq("both on the TX handle", lastWrite().params.handle, "12")

    -- The IV write's answer, then the command's own
    writeAnswered(false, SUPERSEDED)
    T.falsy("the command is still awaited", H.armed("DisconnectDelay"))
    writeAnswered(true)

    -- The device refuses the command: a wrong key
    deviceSays("\x09")
    T.eq("its reply is read", Properties["Encryption Status"], "Error: Incorrect encryption key")
    T.truthy("and the link is released after it", H.armed("DisconnectDelay"))
  end)

  H.test("any other failed command write still ends the wait", function()
    boot()
    turnOn()
    connectAndRequestIV()
    ivAnswered()
    writeAnswered(false, "133")
    T.truthy("the link is released", H.armed("DisconnectDelay"))
  end)

  H.test("a superseded subscription is left to the newer one", function()
    boot()
    turnOn()
    H.rfp(ESPHOME, "CONNECTED", { name = "Relay", mac = "AA:BB:CC:DD:EE:FF", deviceType = RELAY, services = SERVICES })
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "14", success = "false", error = SUPERSEDED })
    T.truthy("no error is shown", Properties["Encryption Status"] ~= "Error: Notification subscription failed")

    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "14", success = "true" })
    T.eq("the newer answer requests the IV", H.count("GATT_WRITE", ESPHOME), 1)
  end)

  H.test("a subscription that really failed still says so", function()
    boot()
    turnOn()
    H.rfp(ESPHOME, "CONNECTED", { name = "Relay", mac = "AA:BB:CC:DD:EE:FF", deviceType = RELAY, services = SERVICES })
    H.rfp(ESPHOME, "GATT_NOTIFY_SUBSCRIBED", { handle = "14", success = "false", error = "133" })
    T.eq("the error is shown", Properties["Encryption Status"], "Error: Notification subscription failed")
  end)
end

T.finish()
