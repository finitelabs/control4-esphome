-- The ESPHome Blind: how a cover maps onto the blind library, and what the driver sends the cover for each proxy
-- command, a stop at rest included.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_esphome_blind.lua

local T = require("testlib")

require("c4_shim")

-- Tests the cover's mapping: which covers are blinds, what each aspect has, what a state says and each command's body.
do
  require("lib.utils")

  local BlindAdapter = require("esphome.blind_adapter")

  T.section("blind_adapter: which covers are blinds")
  T.eq("no class", BlindAdapter.isBlind({}), true)
  T.eq("a shade", BlindAdapter.isBlind({ device_class = "shade" }), true)
  T.eq("not a garage door", BlindAdapter.isBlind({ device_class = "garage" }), false)
  T.eq("nor a gate", BlindAdapter.isBlind({ device_class = "gate" }), false)
  T.eq("nor a door", BlindAdapter.isBlind({ device_class = "door" }), false)

  T.section("blind_adapter: what each aspect has")
  T.eq(
    "a lift with position and stop",
    BlindAdapter.features({ supports_position = true, supports_stop = true }, "lift"),
    { aspect = "lift", position = true, go = true, stop = true, ends = true, motion = true }
  )
  T.eq(
    "a lift with neither",
    BlindAdapter.features({}, "lift"),
    { aspect = "lift", position = false, go = false, stop = false, ends = true, motion = true }
  )
  T.eq(
    "a tilt, which takes no stop",
    BlindAdapter.features({ supports_tilt = true, supports_stop = true }, "tilt"),
    { aspect = "tilt", position = true, go = true, stop = false, ends = false }
  )

  T.section("blind_adapter: what a state says")
  T.eq("half open", BlindAdapter.state({ position = 0.5 }, "lift"), { level = 50, moving = "stopped" })
  T.eq("a 0 left off the wire is closed", BlindAdapter.state({}, "lift"), { level = 0, moving = "stopped" })
  T.eq("NaN is not known", BlindAdapter.state({ position = 0 / 0 }, "lift").level, nil)
  T.eq("opening", BlindAdapter.state({ position = 0.2, current_operation = 1 }, "lift").moving, "opening")
  T.eq("closing", BlindAdapter.state({ position = 0.2, current_operation = 2 }, "lift").moving, "closing")
  T.eq(
    "the tilt is never told moving by the lift's operation",
    BlindAdapter.state({ tilt = 0.4, current_operation = 1 }, "tilt"),
    { level = 40, moving = "stopped" }
  )

  T.section("blind_adapter: each command's body")
  T.eq("open", BlindAdapter.body({ op = "open" }, "lift"), { has_position = true, position = 1.0 })
  T.eq("close", BlindAdapter.body({ op = "close" }, "lift"), { has_position = true, position = 0.0 })
  T.eq("a level", BlindAdapter.body({ op = "go", level = 25 }, "lift"), { has_position = true, position = 0.25 })
  T.eq("stop", BlindAdapter.body({ op = "stop" }, "lift"), { stop = true })
  T.eq("a tilt level", BlindAdapter.body({ op = "go", level = 40 }, "tilt"), { has_tilt = true, tilt = 0.4 })
  T.eq("no stop for a tilt", BlindAdapter.body({ op = "stop" }, "tilt"), nil)
end

-- Tests the driver against the ESPHome driver's messages: what the proxy is told, what goes to the cover for each
-- proxy command, and a stop held back while the cover is still. esphome-somfy sends a stop as Somfy's "My", which
-- takes a still motor to its favorite position.
do
  local HERE = debug.getinfo(1, "S").source:match("^@(.*)/") or "."
  local PROXY, ESPHOME = 5001, 5002

  Properties["Driver Status"] = ""
  Properties["Driver Version"] = ""
  Properties["Reverse Direction"] = "No"

  local config = C4.GetDriverConfigInfo
  function C4:GetDriverConfigInfo(section)
    if section == "minimum_os_version" then
      return "3.3.0"
    end
    return config(self, section)
  end

  function C4:GetProxyDevices()
    return 9001
  end

  function C4:GetDeviceVariable()
    return nil
  end

  local now = 1000000
  ShimSetClock(function()
    return now
  end)

  --- What the proxy is told, { command, params }, and the cover commands sent.
  local proxy, commands = {}, {}

  local function load()
    dofile(HERE .. "/../drivers/esphome_blind/driver.lua")
    function SendToProxy(idBinding, strCommand, tParams)
      if idBinding == PROXY then
        proxy[#proxy + 1] = { command = strCommand, params = tParams or {} }
      elseif idBinding == ESPHOME and strCommand == "ENTITY_COMMAND" then
        commands[#commands + 1] = DeserializeSafe(tParams.body)
      end
    end
    ShimLateInit()
    proxy, commands = {}, {}
  end

  local function report(entity, state, aspect)
    RFP.UPDATE_STATE(ESPHOME, "UPDATE_STATE", {
      entity = SerializeSafe(entity),
      state = SerializeSafe(state),
      aspect = aspect,
    })
  end

  --- The proxy's last message of `command`, or nil.
  local function last(command)
    for i = #proxy, 1, -1 do
      if proxy[i].command == command then
        return proxy[i].params
      end
    end
  end

  local function proxyCommand(command, params)
    commands = {}
    RFP[command](PROXY, command, params or {})
    return commands
  end

  local SOMFY = { key = 1, name = "Shade", supports_position = true, supports_stop = true, assumed_state = true }

  T.section("esphome_blind: the first state brings the blind online at its level")
  load()
  report(SOMFY, { position = 0.5 })
  T.eq("online", Select(last("ONLINE_CHANGED"), "STATE"), true)
  T.eq("with a level it takes", Select(last("SET_HAS_LEVEL"), "LEVEL_DISCRETE_CONTROL"), true)
  T.eq("shown stopped at 50", Select(last("STOPPED"), "LEVEL"), 50)

  T.section("esphome_blind: a level and the ends go to the cover as positions")
  T.eq(
    "a level of 30",
    proxyCommand("SET_LEVEL_TARGET", { LEVEL_TARGET = "30" }),
    { { has_position = true, position = 0.3 } }
  )
  T.eq("open", proxyCommand("OPEN"), { { has_position = true, position = 1.0 } })
  T.eq("close", proxyCommand("CLOSE"), { { has_position = true, position = 0.0 } })

  T.section("esphome_blind: a stop goes only to a cover that is moving")
  now = now + 60000
  report(SOMFY, { position = 0.5 })
  T.eq("a still cover is sent nothing", proxyCommand("STOP"), {})
  report(SOMFY, { position = 0.6, current_operation = 1 })
  T.eq("an opening cover is sent a stop", proxyCommand("STOP"), { { stop = true } })
  report(SOMFY, { position = 0.6 })
  proxyCommand("SET_LEVEL_TARGET", { LEVEL_TARGET = "90" })
  now = now + 500
  T.eq("a stop right after a move is sent before the cover reports moving", proxyCommand("STOP"), { { stop = true } })
  now = now + 60000
  report(SOMFY, { position = 0.7 })
  T.eq("but not once the move is long over and the cover still", proxyCommand("STOP"), {})
  proxyCommand("OPEN")
  report(SOMFY, { position = 0.9, current_operation = 1 })
  T.eq("a stop while opening is sent", proxyCommand("STOP"), { { stop = true } })
  report(SOMFY, { position = 0.9 })
  T.eq("a second stop right after is not", proxyCommand("STOP"), {})
  proxyCommand("SET_LEVEL_TARGET", { LEVEL_TARGET = "50" })
  proxyCommand("STOP")
  T.eq("nor a second stop before the cover reports", proxyCommand("STOP"), {})
  report(SOMFY, { position = 1.0 })
  proxyCommand("OPEN")
  T.eq("nor a stop after opening a cover already open", proxyCommand("STOP"), {})

  T.section("esphome_blind: a cover with no position")
  load()
  report({ key = 2, name = "Awning", supports_stop = true }, { position = 1.0 })
  T.eq("has no level", Select(last("SET_HAS_LEVEL"), "HAS_LEVEL"), false)
  T.eq("goes to the nearer end for a level", proxyCommand("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" }), {
    { has_position = true, position = 0.0 },
  })

  T.section("esphome_blind: a tilt")
  load()
  report({ key = 3, name = "Blind", supports_tilt = true, supports_stop = true }, { tilt = 0.4 }, "tilt")
  T.eq("is a louver", Select(last("SET_TYPE"), "TYPE"), 3)
  T.eq("with no stop", Select(last("SET_CAN_STOP"), "CAN_STOP"), false)
  T.eq("shown at its tilt", Select(last("STOPPED"), "LEVEL"), 40)
  T.eq(
    "takes a tilt level",
    proxyCommand("SET_LEVEL_TARGET", { LEVEL_TARGET = "80" }),
    { { has_tilt = true, tilt = 0.8 } }
  )

  T.section("esphome_blind: Reverse Direction swaps open and close")
  load()
  report(SOMFY, { position = 0.5 })
  Properties["Reverse Direction"] = "Yes"
  OnPropertyChanged("Reverse Direction")
  T.eq("open closes", proxyCommand("OPEN"), { { has_position = true, position = 0.0 } })
  Properties["Reverse Direction"] = "No"
  OnPropertyChanged("Reverse Direction")

  T.section("esphome_blind: a read is answered from the last state")
  load()
  report(SOMFY, { position = 0.2 })
  proxyCommand("SET_LEVEL_TARGET", { LEVEL_TARGET = "60" })
  report(SOMFY, { position = 0.4, current_operation = 1 })
  report(SOMFY, { position = 0.6 })
  ShimFireTimers()
  ShimFireTimers()
  T.eq("shown stopped where the cover came to rest", Select(last("STOPPED"), "LEVEL"), 60)

  T.section("esphome_blind: a disconnect takes the blind offline")
  RFP.UPDATE_DISCONNECT(ESPHOME, "UPDATE_DISCONNECT")
  T.eq("offline", Select(last("ONLINE_CHANGED"), "STATE"), false)
  T.eq("a command while offline sends nothing", proxyCommand("OPEN"), {})
  ShimSetClock(nil)
end

T.finish()
