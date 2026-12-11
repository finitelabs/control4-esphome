-- Our copy of drivers-common-public's handlers.lua and timer.lua, where it differs from Snap One's: how a call
-- reaches a driver's handler, UpdateProperty's checks, and dispatch when Director won't name the firing device.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_dispatch.lua

local T = require("testlib")

require("c4_shim")

-- How handlers.lua and timer.lua hand a call to a driver's handler, where our copy
-- differs from Snap One's: OnPropertyChanged's name sanitizer, and the
-- ON_HANDLER_ERROR and ON_TIMER_ERROR hooks with the traceback, and a one-shot timer under 1 ms, which
-- Director refuses, running on the next tick. lib.logging
-- sets both hooks, so losing one would turn them off silently. A router prints an
-- error itself only when no hook is set. A driver's late
-- init calls OnPropertyChanged for each property without a pcall, which relies on
-- the router keeping a handler's error to itself.
do
  local F = require("c4_fixtures")

  require("drivers-common-public.global.handlers")
  require("drivers-common-public.global.timer")

  local function raise()
    error("handler failed")
  end

  T.section("OnPropertyChanged finds a handler by the name's letters and digits")
  local seen = {}
  OPC.Scan_Duration_seconds = function(value)
    seen.scan = value
  end
  OPC.PM2_5 = function(value)
    seen.pm = value
  end
  Properties["Scan Duration (seconds)"], Properties["PM2.5"] = "30", "12"
  OnPropertyChanged("Scan Duration (seconds)")
  OnPropertyChanged("PM2.5")
  T.eq("a run of spaces and brackets becomes one _", seen.scan, "30")
  T.eq("so does a dot", seen.pm, "12")

  T.section("A handler that raises reaches ON_HANDLER_ERROR with its traceback")
  EC.RAISE, OBC[5001], OCS[5001], OSE.RAISE, OVC.RAISE, RFN[5001], RFP.RAISE, TC.RAISE, UIR.RAISE =
    raise, raise, raise, raise, raise, raise, raise, raise, raise
  OPC.Scan_Duration_seconds = raise
  RegisterDeviceEvent(2787, 1, raise)
  RegisterVariableListener(2787, 1012, raise)

  local dispatchers = {
    { "EC.RAISE", ExecuteCommand, "RAISE", {} },
    { "OBC.5001", OnBindingChanged, 5001, "TCP", true, 2787, 1 },
    { "OCS.5001", OnConnectionStatusChanged, 5001, 80, "ONLINE" },
    { "ODE.2787", OnDeviceEvent, 2787, 1 },
    { "OPC.Scan_Duration_seconds", OnPropertyChanged, "Scan Duration (seconds)" },
    { "OSE.RAISE", OnSystemEvent, '<event name="RAISE"/>' },
    { "OVC.RAISE", OnVariableChanged, "RAISE", 1 },
    { "OWVC.2787", OnWatchedVariableChanged, 2787, 1012, "1" },
    { "RFN.5001", ReceivedFromNetwork, 5001, 80, "data" },
    { "RFP.RAISE", ReceivedFromProxy, 5001, "RAISE", {} },
    { "TC.RAISE", TestCondition, "RAISE", {} },
    { "UIR.RAISE", UIRequest, "RAISE", {} },
  }
  for _, case in ipairs(dispatchers) do
    local source, err
    ON_HANDLER_ERROR = function(hookSource, hookErr)
      source, err = hookSource, hookErr
    end
    local _, _, out = T.capture(function()
      case[2](unpack(case, 3))
    end)
    T.check(
      case[1] .. " reports to the hook",
      source == case[1] and tostring(err):find("stack traceback", 1, true) ~= nil,
      tostring(source) .. ": " .. tostring(err)
    )
    T.excludes("and prints nothing of its own", out, "handler failed")
  end
  ON_HANDLER_ERROR = nil

  T.section("OnPropertyChanged keeps a handler's error, so a late-init replay runs every property")
  do
    local ran = {}
    OPC.First = function()
      ran[#ran + 1] = "First"
      raise()
    end
    OPC.Second = function()
      ran[#ran + 1] = "Second"
    end
    Properties.First, Properties.Second = "", ""
    local ok, err, out = T.capture(function()
      for _, p in ipairs({ "First", "Second" }) do
        OnPropertyChanged(p)
      end
    end)
    T.check("the error isn't raised again", ok, tostring(err))
    T.eq("the next property still runs", ran, { "First", "Second" })
    T.contains("and the router prints the error, the hook unset", out, "OnPropertyChanged error")
  end

  T.section("A timer callback that raises reaches ON_TIMER_ERROR with its traceback")
  local timerId, timerErr
  ON_TIMER_ERROR = function(hookTimerId, hookErr)
    timerId, timerErr = hookTimerId, hookErr
  end
  SetTimer("RaisingTimer", ONE_SECOND, raise)
  T.capture(ShimFireTimers)
  T.eq("from SetTimer", timerId, "RaisingTimer")
  T.contains("with the traceback", timerErr, "stack traceback")
  timerId, timerErr = nil, nil
  SetTimer("ExpiredTimer", ONE_SECOND, raise)
  local _, _, expiredOut = T.capture(function()
    ExpireTimer("ExpiredTimer")
  end)
  T.eq("and from ExpireTimer", timerId, "ExpiredTimer")
  T.contains("with the traceback", timerErr, "stack traceback")
  T.excludes("which prints nothing of its own", expiredOut, "handler failed")
  ON_TIMER_ERROR = nil

  T.section("A one-shot timer under 1 ms runs on the next tick, where Director refuses the delay")
  do
    local clock = F.virtualClock()
    local fired = {}
    local function note(name)
      return function()
        fired[#fired + 1] = name .. "@" .. (clock.now() - 1000000)
      end
    end

    local zero = SetTimer("Zero", 0, note("zero"))
    local negative = SetTimer("Negative", -250, note("negative"))
    SetTimer("Half", 0.5, note("half"))
    T.check("SetTimer returns a handle for a delay of 0", type(zero) == "userdata", tostring(zero))
    T.check("and stores it before the callback runs", Timer["Zero"] == zero and #fired == 0, fired)
    T.check("as it does for a negative delay", type(negative) == "userdata" and Timer["Negative"] == negative)
    CancelTimer("Half")
    clock.run(1)
    T.eq("each runs once on the next tick, and one cancelled before then never", fired, { "zero@1", "negative@1" })
    clock.run(10)
    T.eq("and not again", #fired, 2)

    local ticks = 0
    local function again()
      ticks = ticks + 1
      if ticks < 5 then
        SetTimer("Again", 0, again)
      end
    end
    SetTimer("Again", 0, again)
    T.eq("a callback that re-arms itself at 0 has not run inside SetTimer", ticks, 0)
    clock.run(1)
    T.eq("it runs once on the tick", ticks, 1)
    clock.run(3)
    T.eq("and once on each tick after", ticks, 4)
    clock.run(10)
    T.eq("until it stops re-arming", ticks, 5)

    SetTimer("Changed", ONE_SECOND, note("changed"))
    local changedAt = clock.now() - 1000000
    ChangeTimer("Changed", 0)
    clock.run(1)
    T.eq("ChangeTimer to 0 runs it on the next tick", fired[3], "changed@" .. (changedAt + 1))
    T.eq("Director refused none of these", clock.errors, {})

    local _, spin = T.capture(function()
      return SetTimer("Spin", 0, note("spin"), true)
    end)
    T.eq("a repeating timer under 1 ms is still refused", spin, nil)
    T.check("and has no slot", Timer["Spin"] == nil)
    T.contains("as Director refuses it", clock.errors[1] or "", "delay of 0 ms")
    clock.restore()
  end

  T.section("Upstream's UIRequest reply and Select, which the port took")
  UIR.NOTHING = function() end
  T.eq("UIRequest replies with XML when its handler returns none", UIRequest("NOTHING", {}), "<result>success</result>")
  T.eq("Select returns nil at a nil key, not the table it reached", Select({ a = { b = 1 } }, "a", nil, "b"), nil)
end

-- UpdateProperty drops a value driver.xml does not allow (upstream Handlers 37).
-- The fork reads the config once per load instead of on every call, reading it
-- again while it comes back nil as upstream does, and a DYNAMIC_LIST update before
-- any UpdatePropertyList call no longer throws.
do
  require("drivers-common-public.global.handlers")

  local CONFIG = table.concat({
    "<properties>",
    "<property><name>Mode</name><type>LIST</type><items><item>Auto</item><item>Off</item></items></property>",
    "<property><name>Level</name><type>RANGED_INTEGER</type><minimum>0</minimum><maximum>10</maximum></property>",
    "<property><name>Offset</name><type>RANGED_FLOAT</type><minimum>-1.5</minimum><maximum>1.5</maximum></property>",
    "<property><name>Target</name><type>DYNAMIC_LIST</type><items></items></property>",
    "<property><name>Status</name><type>STRING</type></property>",
    "</properties>",
  })

  local config, configReads = nil, 0
  function C4:GetDriverConfigInfo(section)
    if section == "config" then
      configReads = configReads + 1
      return config
    end
  end

  local sent
  function C4:UpdateProperty(name, value)
    sent = value
    Properties[name] = value
  end

  Properties.Mode, Properties.Level, Properties.Offset, Properties.Target, Properties.Status = "Off", "0", "0", "", ""

  --- Returns what reached C4:UpdateProperty, what was printed, and whether it threw.
  local function update(name, value)
    sent = nil
    local ok, err, output = T.capture(function()
      UpdateProperty(name, value)
    end)
    return sent, output, ok and "" or err
  end

  T.section("A config that reads back nil is read again on the next call")
  T.eq("a value goes unchecked while it is nil", update("Mode", "On"), "On")
  config = CONFIG
  T.eq("and is checked once it reads back", update("Mode", "Heat"), nil)

  T.section("A value is checked against driver.xml")
  T.eq("a listed item is sent", update("Mode", "Auto"), "Auto")
  local value, output = update("Mode", "On")
  T.eq("an unlisted item is not", value, nil)
  T.contains("and says why", output, "Value not in list")
  T.eq("an integer in range is sent", update("Level", 7), "7")
  T.eq("one out of range is not", update("Level", 11), nil)
  T.eq("nor is a fraction", update("Level", 2.5), nil)
  T.eq("a float in range is sent", update("Offset", -0.5), "-0.5")
  T.eq("one out of range is not", update("Offset", 2), nil)
  T.eq("an unchecked type is sent as is", update("Status", "anything"), "anything")
  T.eq("the config is not read again once it has read back", configReads, 2)

  T.section("A DYNAMIC_LIST is checked only once UpdatePropertyList has set it")
  local _, _, err = update("Target", "Kitchen")
  T.eq("an update before any UpdatePropertyList does not throw", err, "")
  T.eq("and is sent", sent, "Kitchen")
  UpdatePropertyList("Target", { "Kitchen", "Den" })
  T.eq("a listed item is sent", update("Target", "Den"), "Den")
  T.eq("an unlisted one is not", update("Target", "Garage"), nil)
end

-- Tests for handler dispatch when Director will not name the firing device.
--
-- C4:GetDeviceDisplayName returns *no value* (arity 0, not nil) for an id that
-- is not a project item. Director's synthetic delay (100000) and variables
-- (100001) agents are exactly that, and 100001 is where every Composer global
-- lives. OnWatchedVariableChanged used to concatenate that result directly, so
-- the throw landed on the line building the debug string -- above the dispatch
-- to the driver's callback and above the xpcall that would have reported it.
-- The driver saw silence, not an error: watched globals never updated, and a
-- restart appeared to fix it until the next change. OnDeviceEvent had the same
-- unguarded call.
--
-- HandlerDebug returns early unless DEBUGPRINT, but `init` is built before the
-- call, so debug being off did not spare production. Both states are covered.
--
-- Regression test for DRV-95.
do
  T.section("a watched variable on a device Director won't name")
  require("drivers-common-public.global.lib") -- Select, GetDeviceDisplayNameOrId
  require("drivers-common-public.global.handlers") -- OWVC, ODE, OnWatchedVariableChanged, OnDeviceEvent

  -- The shim owns C4:GetDevices / GetDeviceDisplayName / GetDeviceVariables. A
  -- device with no deviceName is the nameless case the fix turns on: the shim
  -- returns no value at all (arity 0), as the controller does, so code that
  -- concatenates the result directly still throws. 100001 is Director's variables
  -- agent -- variables, no name -- and 100000 is the delay agent.
  ShimSetDevices({
    [2787] = { deviceName = "InfluxDB Data Logger" },
    [2341] = { deviceName = "Master Bathroom Humidity", variables = { ["1012"] = { name = "HUMIDITY" } } },
    [100001] = { variables = { ["2301"] = { name = "MB_HIGH_HUMIDITY_DIFF_THRESHOLD" } } },
  })

  -- ── The regression: a variable on the nameless agent ──────────────────────────

  DEBUGPRINT = false

  local fired = {}
  RegisterVariableListener(100001, 2301, function(idDevice, idVariable, strValue)
    table.insert(fired, { idDevice, idVariable, strValue })
  end)

  -- T.capture collects whatever HandlerDebug prints, so the debug line itself can
  -- be asserted rather than only the dispatch it precedes.
  local ok, err, debugOutput = T.capture(function()
    OnWatchedVariableChanged(100001, 2301, "2")
  end)
  T.check("the callback runs for a device Director will not name", ok and #fired == 1, err or ("fired=" .. #fired))
  T.check("it receives the new value", fired[1] and fired[1][3] == "2", fired[1] and fired[1][3])

  -- ── The same variable with debug on: the line is built, and it is readable ────

  DEBUGPRINT = true
  fired = {}
  ok, err, debugOutput = T.capture(function()
    OnWatchedVariableChanged(100001, 2301, "3")
  end)
  T.check("debug on does not throw either", ok and #fired == 1, err or ("fired=" .. #fired))
  T.contains(
    "the nameless device falls back to its id",
    debugOutput,
    "OnWatchedVariableChanged: device 100001 [100001]"
  )
  T.contains("the variable name still resolves", debugOutput, "MB_HIGH_HUMIDITY_DIFF_THRESHOLD [2301]")

  -- ── A named device is unaffected ──────────────────────────────────────────────

  fired = {}
  RegisterVariableListener(2341, 1012, function(idDevice, idVariable, strValue)
    table.insert(fired, { idDevice, idVariable, strValue })
  end)
  ok, err, debugOutput = T.capture(function()
    OnWatchedVariableChanged(2341, 1012, "54")
  end)
  T.check("a named device still dispatches", ok and #fired == 1, err or ("fired=" .. #fired))
  T.contains(
    "and still prints its display name, not its id",
    debugOutput,
    "OnWatchedVariableChanged: Master Bathroom Humidity [2341]"
  )

  -- ── OnDeviceEvent carried the identical bug ───────────────────────────────────

  local eventsSeen = {}
  RegisterDeviceEvent(100001, 1, function(firingDeviceId, eventId)
    table.insert(eventsSeen, { firingDeviceId, eventId })
  end)

  ok, err, debugOutput = T.capture(function()
    OnDeviceEvent(100001, 1)
  end)
  T.check("OnDeviceEvent dispatches for a nameless device", ok and #eventsSeen == 1, err or ("seen=" .. #eventsSeen))
  T.contains("and falls back to the id in its debug line", debugOutput, "OnDeviceEvent: device 100001 [100001]")

  -- ── The helper itself ─────────────────────────────────────────────────────────

  T.check("GetDeviceDisplayNameOrId prefers the real name", GetDeviceDisplayNameOrId(2787) == "InfluxDB Data Logger")
  T.check("GetDeviceDisplayNameOrId falls back for 100001", GetDeviceDisplayNameOrId(100001) == "device 100001")
  T.check("GetDeviceDisplayNameOrId falls back for 100000", GetDeviceDisplayNameOrId(100000) == "device 100000")
  T.check("GetDeviceDisplayNameOrId tolerates a nil id", GetDeviceDisplayNameOrId(nil) == "device nil")

  DEBUGPRINT = false
end

T.finish()
