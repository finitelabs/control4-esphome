-- The SwitchBot driver's connections: a Bot changing mode keeps the button connections in use,
-- and a relay bound before the device reports is told no state.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_switchbot_bindings.lua

local T = require("testlib")

require("c4_shim")

local H = require("ble_driver_harness")
local SwitchBot = require("esphome.ble.parsers.switchbot")
local bindings = require("lib.bindings")
local values = require("lib.values")

H.use("esphome_switchbot")

local ESPHOME = 5001
local KEYPAD = 300
local BOT = SwitchBot.DEVICE_NAMES[SwitchBot.DeviceTypeCode.BOT]
local RELAY_2PM = SwitchBot.DEVICE_NAMES[SwitchBot.DeviceTypeCode.RELAY_2PM]

-- The mode byte of a Bot's service data
local PRESS, SWITCH_OFF, SWITCH_ON = "\0", "\192", "\128"

--- A driver with no connections yet that knows its device's type.
local function boot(deviceType)
  H.boot(nil, function()
    ShimResetDynamicBindings()
    bindings:reset()
    values:update("Device Type", deviceType, "STRING")
  end)
end

local function advertise(mode)
  H.rfp(ESPHOME, "BLE_ADVERTISEMENT", {
    mac = "AA:BB:CC:DD:EE:FF",
    deviceType = BOT,
    advertisement = SerializeSafe({ rssi = -60, serviceData = { { uuid = "FD3D", data = "H" .. mode .. "\100" } } }),
  })
end

local function bindingId(key)
  return Select(bindings:getDynamicBinding("SwitchBot", key), "bindingId")
end

--- What a relay bound to one of the driver's connections is told.
local function toldAtBind(key)
  local id = bindingId(key)
  H.clearSent()
  OBC[id](id, "RELAY", true, KEYPAD, 1)
  local out = {}
  for _, s in ipairs(H.sent) do
    out[#out + 1] = s.binding == id and s.command or nil
  end
  return table.concat(out, ",")
end

H.test("a Bot's unused buttons follow its mode", function()
  boot(BOT)
  advertise(PRESS)
  T.truthy("Press in Press mode", bindingId("press"))
  advertise(SWITCH_OFF)
  T.falsy("Press goes in Switch mode", bindingId("press"))
  T.truthy("Turn On comes", bindingId("on"))
  T.truthy("so does Turn Off", bindingId("off"))
  T.truthy("and Toggle", bindingId("toggle"))
  advertise(PRESS)
  T.truthy("Press is back", bindingId("press"))
  T.falsy("Turn On goes", bindingId("on"))
  T.falsy("so does Turn Off", bindingId("off"))
  T.falsy("and Toggle", bindingId("toggle"))
end)

H.test("a keypad button on Press survives a change to Switch mode and back", function()
  boot(BOT)
  advertise(PRESS)
  local press = bindingId("press")
  C4:Bind(C4:GetDeviceID(), press, KEYPAD, 1, "BUTTON_LINK")
  advertise(SWITCH_OFF)
  T.eq("Press stays", bindingId("press"), press)
  T.truthy("next to Turn On", bindingId("on"))

  H.clearSent()
  H.rfp(press, "DO_CLICK")
  T.eq("and still works the Bot", H.count("CONNECT", ESPHOME), 1)

  H.boot(nil, function()
    values:update("Device Type", BOT, "STRING")
    values:update("Mode", "Switch", "STRING")
  end)
  T.eq("it stays after a driver update", bindingId("press"), press)
  H.rfp(press, "DO_CLICK")
  T.eq("and works the Bot then", H.count("CONNECT", ESPHOME), 1)

  advertise(PRESS)
  T.eq("back in Press mode it is the same connection", bindingId("press"), press)
  T.truthy("with the keypad on it", C4:GetBoundConsumerDevices(C4:GetDeviceID(), press))
end)

H.test("of the Switch mode buttons, only the one in use stays", function()
  boot(BOT)
  advertise(SWITCH_OFF)
  local toggle = bindingId("toggle")
  C4:Bind(C4:GetDeviceID(), toggle, KEYPAD, 1, "BUTTON_LINK")
  advertise(PRESS)
  T.eq("Toggle stays", bindingId("toggle"), toggle)
  T.falsy("Turn On goes", bindingId("on"))
  T.falsy("so does Turn Off", bindingId("off"))
end)

H.test("a Bot that was on when it left Switch mode is open, and a kept Toggle still works it", function()
  boot(BOT)
  advertise(SWITCH_ON)
  local toggle = bindingId("toggle")
  C4:Bind(C4:GetDeviceID(), toggle, KEYPAD, 1, "BUTTON_LINK")
  H.clearSent()
  advertise(PRESS)
  T.eq("its relay is told it opened", H.count("OPENED", bindingId("botRelay")), 1)
  T.eq("and one bound after that is told open", toldAtBind("botRelay"), "STATE_OPENED")
  H.clearSent()
  H.rfp(toggle, "DO_CLICK")
  T.eq("Toggle works the Bot", H.count("CONNECT", ESPHOME), 1)
end)

H.test("a relay bound before the device reports is told nothing", function()
  boot(RELAY_2PM)
  T.eq("channel 1", toldAtBind("channel1"), "")
  T.eq("channel 2", toldAtBind("channel2"), "")
  values:update("Channel 1 State", "On", "STRING")
  values:update("Channel 2 State", "Off", "STRING")
  T.eq("channel 1, once read on", toldAtBind("channel1"), "STATE_CLOSED")
  T.eq("channel 2, once read off", toldAtBind("channel2"), "STATE_OPENED")
end)

H.test("a Bot's relay is told its state, or open in Press mode", function()
  boot(BOT)
  T.eq("nothing before the Bot is heard", toldAtBind("botRelay"), "")
  advertise(PRESS)
  T.eq("open in Press mode, which reports no state", toldAtBind("botRelay"), "STATE_OPENED")
  advertise(SWITCH_ON)
  T.eq("closed when on in Switch mode", toldAtBind("botRelay"), "STATE_CLOSED")
end)

T.finish()
