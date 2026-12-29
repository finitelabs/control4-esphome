-- lib/variable-listeners.lua: a variable taken away and added back, as its driver updates, is listened to again, and a
-- placeholder it holds meanwhile isn't taken for its value.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_variable_listeners.lua

local T = require("testlib")

require("c4_shim")

local variableListeners = require("lib.variable-listeners")

local DOOR, THERMOSTAT, STATE, TEMPERATURE = 594, 600, 1001, 1131
local HOLD = string.format("VariableListener::%d:%d", THERMOSTAT, TEMPERATURE)

local director = require("variable_fake").install({
  [DOOR] = { variables = { ["1001"] = { name = "STATE", value = "Closed" } } },
  [THERMOSTAT] = { variables = { ["1131"] = { name = "TEMPERATURE_C", value = "21" } } },
})

--- Listen to a variable and list what is heard after its current value.
local function hear(deviceId, variableId)
  local heard = {}
  variableListeners.register(deviceId, variableId, function(device, variable, value)
    heard[#heard + 1] = value
    heard.from = device .. ":" .. variable
  end)
  heard[1] = nil
  return heard
end

T.section("A driver deletes its variable and adds it back")
do
  local heard = hear(DOOR, STATE)
  director.set(DOOR, STATE, "Opened")
  T.eq("a change is heard", heard, { "Opened", from = "594:1001" })

  director.add(DOOR, STATE, "Closed")
  T.eq("the value it comes back with is heard, and not the empty one before it", heard[2], "Closed")
  T.eq("once", #heard, 2)
  director.set(DOOR, STATE, "Opened")
  T.eq("and so is each later change", heard[3], "Opened")

  director.add(DOOR, STATE, "Partial")
  director.set(DOOR, STATE, "")
  T.eq("after a second update too, an emptied variable included", { heard[4], heard[5] }, { "Partial", "" })
end

T.section("A driver's own variable comes back as 0")
do
  local heard = hear(DOOR, STATE)
  director.add(DOOR, STATE, "0")
  T.eq("the 0 is heard at once, and not the empty value before it", { #heard, heard[1] }, { 1, "0" })
end

T.section("A thermostat's proxy reads 0 until its driver reports")
do
  local heard = hear(THERMOSTAT, TEMPERATURE)
  director.rebuild(THERMOSTAT, TEMPERATURE, "0")
  T.eq("the 0 isn't heard", #heard, 0)
  director.set(THERMOSTAT, TEMPERATURE, "22")
  T.eq("the temperature is", heard[1], "22")
  director.set(THERMOSTAT, TEMPERATURE, "0")
  T.eq("and a 0 after it", heard[2], "0")
  ShimFireTimers(HOLD)
  T.eq("nothing waits any longer", #heard, 2)

  director.rebuild(THERMOSTAT, TEMPERATURE, "0")
  director.rebuild(THERMOSTAT, TEMPERATURE, "0")
  ShimFireTimers(HOLD)
  T.eq("a 0 that stays is taken in the end, once", { #heard, heard[3] }, { 3, "0" })
  director.set(THERMOSTAT, TEMPERATURE, "23")
  T.eq("and changes are heard after it", heard[4], "23")
end

T.section("A variable that is blank once it is back")
do
  local heard = hear(DOOR, STATE)
  director.add(DOOR, STATE, "")
  T.eq("the blank isn't heard at first", #heard, 0)
  ShimFireTimers(string.format("VariableListener::%d:%d", DOOR, STATE))
  T.eq("but is once the wait is over", { #heard, heard[1] }, { 1, "" })
end

T.section("A variable that isn't there yet")
do
  local heard = hear(DOOR, 1002)
  T.falsy("Director refuses its listener", director.listening(DOOR, 1002))
  director.add(DOOR, 1002, "Ready")
  T.eq("it is heard once its driver adds it", heard[1], "Ready")
end

T.section("A variable nothing listens to")
do
  director.add(DOOR, 1003, "Ready")
  T.falsy("is left alone", director.listening(DOOR, 1003))

  UnregisterVariableListener(DOOR, STATE)
  director.add(DOOR, STATE, "Opened")
  T.falsy("and so is one nothing listens to any more", director.listening(DOOR, STATE))

  local heard = hear(THERMOSTAT, TEMPERATURE)
  director.rebuild(THERMOSTAT, TEMPERATURE, "0")
  UnregisterVariableListener(THERMOSTAT, TEMPERATURE)
  ShimFireTimers(HOLD)
  T.eq("one let go while it waits hears nothing", #heard, 0)
end

T.finish()
