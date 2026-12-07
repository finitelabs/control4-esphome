-- What the lock, fan and light companions tell their proxy around a load: the first report after a
-- load, a bind or a reconnect, an ESPHome connection removed, and a report before late init.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_companion_start_tell.lua

local T = require("testlib")

require("c4_shim")

--- Tests what the lock and fan companions tell their proxy on the first report
--- after a load, a bind or a reconnect. A lock's LOCK_STATUS_CHANGED and a fan's
--- ON or OFF fire the proxy's events, so they go out only for a real change
--- against what the proxy shows. A lock status the proxy does not show yet
--- initializes it with the silent LOCK_STATUS_INITIALIZE.
do
  -- From this file: make test runs at the repo root, run_test.sh in test/.
  local HERE = debug.getinfo(1, "S").source:match("^@(.*)/") or "."
  local PROXY, ESPHOME = 5001, 5002
  local PROXY_DEVICE = 9001

  Properties["Driver Status"] = ""
  Properties["Driver Version"] = ""

  -- Late init stops without a minimum OS version, which the shim lacks.
  local config = C4.GetDriverConfigInfo
  function C4:GetDriverConfigInfo(section)
    if section == "minimum_os_version" then
      return "3.3.0"
    end
    return config(self, section)
  end

  -- The fan's speed count is filled in by the build.
  __FAN_SPEED_COUNT__ = 4

  --- The proxy's variables by id: the lock's LockStatus (1000), the fan's CURRENT_SPEED (1001).
  local shows = {}

  function C4:GetProxyDevices()
    return PROXY_DEVICE
  end

  function C4:GetDeviceVariable(deviceId, variableId)
    if deviceId == PROXY_DEVICE then
      return shows[variableId]
    end
  end

  local told = {}

  --- Load a companion as a driver update or controller start does, with the proxy showing `variables`.
  local function load(name, variables)
    shows = variables
    dofile(HERE .. "/../drivers/" .. name .. "/driver.lua")
    function SendToProxy(idBinding, strCommand)
      if idBinding == PROXY and strCommand ~= "ONLINE_CHANGED" then
        told[#told + 1] = strCommand
      end
    end
    ShimLateInit()
    told = {}
  end

  --- What the proxy is told, besides online, for one report from the device.
  local function report(state)
    told = {}
    RFP.UPDATE_STATE(ESPHOME, "UPDATE_STATE", {
      entity = SerializeSafe({ key = 1, name = "Device" }),
      state = SerializeSafe(state),
    })
    local got = {}
    for _, command in ipairs(told) do
      if command:find("^LOCK_STATUS_") or command == "ON" or command == "OFF" then
        got[#got + 1] = command
      end
    end
    return got
  end

  local LOCKED, UNLOCKED = { state = 1 }, { state = 2 }

  T.section("esphome_lock: after a driver update, the status the proxy shows is told nothing")
  load("esphome_lock", { [1000] = "locked" })
  T.eq("the first report tells nothing", report(LOCKED), {})
  T.eq("nor does a repeat", report(LOCKED), {})
  T.eq("a change is told once", report(UNLOCKED), { "LOCK_STATUS_CHANGED" })

  T.section("esphome_lock: after a controller start, the first status initializes the proxy")
  load("esphome_lock", { [1000] = "unknown" })
  T.eq("it is told silently", report(LOCKED), { "LOCK_STATUS_INITIALIZE" })
  T.eq("and a repeat tells nothing", report(LOCKED), {})

  T.section("esphome_lock: after a disconnect, the same status is told nothing")
  load("esphome_lock", { [1000] = "locked" })
  report(LOCKED)
  RFP.UPDATE_DISCONNECT(ESPHOME, "UPDATE_DISCONNECT")
  T.eq("the report after it tells nothing", report(LOCKED), {})
  RFP.UPDATE_DISCONNECT(ESPHOME, "UPDATE_DISCONNECT")
  T.eq("one that changed while it was away is told as a change", report(UNLOCKED), { "LOCK_STATUS_CHANGED" })

  T.section("esphome_lock: a bind tells nothing, and the lock bound after a removal initializes the proxy")
  load("esphome_lock", { [1000] = "locked" })
  report(LOCKED)
  OBC[ESPHOME](ESPHOME, "ESPHOME", true)
  T.eq("bound again: the same status tells nothing", report(LOCKED), {})
  OBC[ESPHOME](ESPHOME, "ESPHOME", false)
  OBC[ESPHOME](ESPHOME, "ESPHOME", true)
  T.eq("removed and bound: its status initializes the proxy", report(LOCKED), { "LOCK_STATUS_INITIALIZE" })

  local ON, OFF = { state = true, speed_level = 2 }, { state = false }

  T.section("esphome_fan: an unchanged fan is told nothing after a load or reconnect")
  load("esphome_fan", { [1001] = "2" })
  T.eq("the first report after a load tells nothing", report(ON), {})
  RFP.UPDATE_DISCONNECT(ESPHOME, "UPDATE_DISCONNECT")
  T.eq("nor does the report after a reconnect", report(ON), {})
  T.eq("a change is told", report(OFF), { "OFF" })

  T.section("esphome_fan: a fan that changed while the driver was down is told")
  load("esphome_fan", { [1001] = "0" })
  T.eq("on, against a proxy that shows it off", report(ON), { "ON" })
  load("esphome_fan", { [1001] = "2" })
  T.eq("off, against a proxy that shows it on", report(OFF), { "OFF" })

  T.section("esphome_fan: a proxy that cannot be read is told the fan's state")
  load("esphome_fan", {})
  T.eq("its first report is told", report(OFF), { "OFF" })
end

--- A fan or lock companion whose ESPHome connection is removed has no device to
--- report it, so it shows offline. A bind tells nothing: it also fires at a
--- controller start, before the device reports.
do
  -- From this file: make test runs at the repo root, run_test.sh in test/.
  local HERE = debug.getinfo(1, "S").source:match("^@(.*)/") or "."
  local PROXY, ESPHOME = 5001, 5002

  Properties["Driver Status"] = ""
  Properties["Driver Version"] = ""

  -- Late init stops without a minimum OS version, which the shim lacks.
  local config = C4.GetDriverConfigInfo
  function C4:GetDriverConfigInfo(section)
    if section == "minimum_os_version" then
      return "3.3.0"
    end
    return config(self, section)
  end

  -- The fan's speed count is filled in by the build.
  __FAN_SPEED_COUNT__ = 4

  local sent = {}

  --- The device's report, after which the proxy's record starts over.
  local function report(state)
    RFP.UPDATE_STATE(ESPHOME, "UPDATE_STATE", {
      entity = SerializeSafe({ key = 1, name = "Device" }),
      state = SerializeSafe(state),
    })
    sent = {}
  end

  for _, case in ipairs({
    { "esphome_fan", { state = true, speed_level = 2 } },
    { "esphome_lock", { state = 1 } },
  }) do
    local name, state = case[1], case[2]
    T.section(name .. ": its ESPHome connection removed, it shows offline")
    dofile(HERE .. "/../drivers/" .. name .. "/driver.lua")
    function SendToProxy(idBinding, strCommand, tParams)
      if idBinding == PROXY then
        sent[#sent + 1] = { command = strCommand, params = tParams or {} }
      end
    end
    ShimLateInit()
    report(state)
    OBC[ESPHOME](ESPHOME, "ESPHOME", true)
    T.eq("bound, as at a controller start: the proxy is told nothing", sent, {})
    report(state)
    OBC[ESPHOME](ESPHOME, "ESPHOME", false)
    T.eq("removed: the proxy is told only that it is offline", sent, {
      { command = "ONLINE_CHANGED", params = { STATE = false } },
    })
    T.eq("and its Connected variable is false", Variables["Connected"], "0")
  end
end

--- Tests a companion whose device reports before the companion's late init, as
--- at a controller start when the ESPHome driver connects first. Late init tells
--- the proxy offline and asks for a fresh report, which must bring it online.
do
  -- From this file: make test runs at the repo root, run_test.sh in test/.
  local HERE = debug.getinfo(1, "S").source:match("^@(.*)/") or "."
  local PROXY, ESPHOME = 5001, 5002
  local PROXY_DEVICE = 9001

  Properties["Driver Status"] = ""
  Properties["Driver Version"] = ""

  -- Late init stops without a minimum OS version, which the shim lacks.
  local config = C4.GetDriverConfigInfo
  function C4:GetDriverConfigInfo(section)
    if section == "minimum_os_version" then
      return "3.3.0"
    end
    return config(self, section)
  end

  -- The fan's speed count is filled in by the build.
  __FAN_SPEED_COUNT__ = 4

  function C4:GetProxyDevices()
    return PROXY_DEVICE
  end

  function C4:GetDeviceVariable() end

  -- The light reads the project's LED colors, which the shim has no stub for.
  function C4:GetProjectProperty() end

  local online, toldEarly

  --- Load a companion, hand it `report` before its late init, run late init, then
  --- answer its REFRESH_STATE with the same report. Returns whether the proxy was
  --- last told online, and whether anything reached the proxy before late init.
  local function startWithEarlyReport(name, report)
    online, toldEarly = nil, false
    -- Each driver has a Lua state of its own, where init leaves this false until late init.
    gInitialized = false
    dofile(HERE .. "/../drivers/" .. name .. "/driver.lua")
    local late = false
    function SendToProxy(idBinding, strCommand, tParams)
      if idBinding == PROXY then
        toldEarly = toldEarly or not late
        if strCommand == "ONLINE_CHANGED" then
          online = tParams.STATE
        end
      end
    end
    local function push()
      RFP.UPDATE_STATE(ESPHOME, "UPDATE_STATE", {
        entity = SerializeSafe(report.entity),
        state = SerializeSafe(report.state),
      })
    end
    push()
    late = true
    ShimLateInit()
    push()
    return online, toldEarly
  end

  local REPORTS = {
    esphome_light = {
      entity = { key = 1, name = "Light", supported_color_modes = { 3 } },
      state = { state = true, brightness = 1.0 },
    },
    esphome_lock = { entity = { key = 1, name = "Lock" }, state = { state = 1 } },
    esphome_fan = { entity = { key = 1, name = "Fan" }, state = { state = true } },
  }

  for _, name in ipairs({ "esphome_light", "esphome_lock", "esphome_fan" }) do
    T.section(name .. ": a report before late init, then the one late init asks for")
    local isOnline, early = startWithEarlyReport(name, REPORTS[name])
    T.eq("the proxy is left online", isOnline, true)
    T.eq("nothing reaches the proxy before late init", early, false)
  end
end

T.finish()
