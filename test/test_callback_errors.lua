-- lib.logging's error hooks: a Lua error that a vendored dispatcher, timer or WebSocket, or deferred, catches in a
-- driver's callback goes to the driver's log at the Error level, once, and only while the log is on.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_callback_errors.lua

local T = require("testlib")

require("c4_shim")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.timer")
local WebSocket = require("drivers-common-public.module.websocket")
local deferred = require("deferred")
local log = require("lib.logging")

local function raise()
  error("callback failed")
end

--- How many times `needle` appears in `haystack`.
local function count(haystack, needle)
  local n, at = 0, 1
  while true do
    local found = haystack:find(needle, at, true)
    if not found then
      return n
    end
    n, at = n + 1, found + #needle
  end
end

log:setLogMode("Print")
log:setLogLevel("1 - Error")

T.section("lib.logging sets all three hooks")
T.truthy("the handler hook", type(ON_HANDLER_ERROR) == "function")
T.truthy("the timer hook", type(ON_TIMER_ERROR) == "function")
T.truthy("the rejection hook", type(ON_UNHANDLED_REJECTION) == "function")

T.section("A handler's error is logged once, at the Error level, and the router prints nothing of its own")
EC.RAISE = raise
local _, _, out = T.capture(function()
  ExecuteCommand("RAISE", {})
end)
T.contains("the log line names the handler", out, "[ERROR]: EC.RAISE Lua error:")
T.eq("once", count(out, "callback failed"), 1)
T.contains("with its traceback", out, "stack traceback")
T.excludes("without the router's print", out, "ExecuteCommand error")

T.section("A timer's error is logged, from SetTimer and from ExpireTimer")
SetTimer("Raising", ONE_SECOND, raise)
_, _, out = T.capture(ShimFireTimers)
T.contains("from SetTimer", out, "[ERROR]: Timer Raising Lua error:")
T.eq("once", count(out, "callback failed"), 1)
SetTimer("Expired", ONE_SECOND, raise)
_, _, out = T.capture(function()
  ExpireTimer("Expired")
end)
T.contains("from ExpireTimer", out, "[ERROR]: Timer Expired Lua error:")
T.eq("once", count(out, "callback failed"), 1)
T.excludes("without the timer's print", out, "Force Expire")

T.section("A WebSocket callback's error is logged, without the frame it was handed")
local ws = assert(WebSocket:new("ws://192.0.2.10/rpc"))
for _, name in ipairs({ "ProcessMessage", "ClosedByRemote", "Established", "Offline" }) do
  ws["Set" .. name .. "Function"](ws, raise)
  _, _, out = T.capture(function()
    ws[name](ws, "a frame")
  end)
  T.contains(name, out, "[ERROR]: WebSocket." .. name .. " Lua error:")
  T.eq("once", count(out, "callback failed"), 1)
  T.contains("with its traceback", out, "stack traceback")
  T.excludes("and not the frame", out, "a frame")
end

T.section("An unhandled rejection is logged")
_, _, out = T.capture(function()
  local d = deferred.new()
  d:next(raise)
  d:resolve()
end)
T.contains("as a rejection", out, "[ERROR]: Unhandled promise rejection:")
T.contains("with the error", out, "callback failed")

T.section("With the log off, an error prints nothing")
log:setLogMode("")
_, _, out = T.capture(function()
  ExecuteCommand("RAISE", {})
  SetTimer("Raising", ONE_SECOND, raise)
  ShimFireTimers()
end)
T.eq("nothing", out, "")

T.finish()
