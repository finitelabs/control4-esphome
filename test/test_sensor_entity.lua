-- esphome.entities.sensor (and number): a non-finite reading, and the binding payloads a sensor sends
-- its consumers.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_sensor_entity.lua

local T = require("testlib")

require("c4_shim")

-- A non-finite reading must not reach a C4 variable, the push memo, or a proxy.
--
-- ESPHome reports NaN for any float an entity has not measured yet, and sets
-- missing_state on the same message. Before protobuf v0.6.9 that NaN decoded as
-- ~5.1e38, so tonumber() produced a finite number and the old `or 0` fallback
-- never fired; with a correct decoder it is a real NaN, and NaN ~= NaN made both
-- the persisted-value change check and the lastPushed memo compare false on
-- every message.
do
  local SensorEntity = require("esphome.entities.sensor")
  local NumberEntity = require("esphome.entities.number")
  local values = require("lib.values")

  local NAN = 0 / 0
  local INF = math.huge

  --- Record proxy pushes. Stubs the C4 method rather than the SendToProxy global
  --- so the driver's own parameter handling still runs.
  --- @return table pushes, function restore
  local function captureProxy()
    local pushes = {}
    local real = C4.SendToProxy
    C4.SendToProxy = function(_, idBinding, strCommand, tParams)
      pushes[#pushes + 1] = { bindingId = idBinding, command = strCommand, params = tParams }
    end
    return pushes, function()
      C4.SendToProxy = real
    end
  end

  --- Record every variable create/assign the driver makes.
  --- @return table writes, function restore
  local function captureVariableWrites()
    local writes = {}
    local realAdd, realSet = C4.AddVariable, C4.SetVariable
    C4.AddVariable = function(self, name, value, varType, readOnly, hidden)
      writes[#writes + 1] = { name = name, value = value, how = "add", readOnly = readOnly }
      return realAdd(self, name, value, varType, readOnly, hidden)
    end
    C4.SetVariable = function(self, name, value)
      writes[#writes + 1] = { name = name, value = value, how = "set" }
      return realSet(self, name, value)
    end
    return writes, function()
      C4.AddVariable, C4.SetVariable = realAdd, realSet
    end
  end

  --- A distinct entity per case, so no case inherits another's memo or variable.
  local nextKey = 4200
  local function sensorEntity(name, overrides)
    nextKey = nextKey + 1
    local entity = {
      key = nextKey,
      ref = tostring(nextKey),
      name = name,
      device_class = "temperature",
      unit_of_measurement = "°C",
    }
    for k, v in pairs(overrides or {}) do
      entity[k] = v
    end
    return entity
  end

  --- Drive `updated` `count` times with one reading, counting pushes and writes.
  --- @return table result { pushes = table, writes = table, variable = any }
  local function drive(item, entity, state, count, discover)
    SensorEntity.clearNotifiedState()
    local pushes, restoreProxy = captureProxy()
    local writes, restoreWrites = captureVariableWrites()
    if discover then
      item:discovered(entity)
    end
    for _ = 1, count do
      item:updated(entity, state)
    end
    restoreProxy()
    restoreWrites()
    return {
      pushes = pushes,
      writes = writes,
      variable = Variables[entity.name],
      persisted = values:getValue(entity.name),
    }
  end

  local sensor = SensorEntity:new({})
  local number = NumberEntity:new({
    callServiceMethod = function()
      error("a non-finite reading must not command the device")
    end,
  })

  T.section("SensorEntity:updated drops a NaN reading")

  local nanEntity = sensorEntity("Attic Temperature NaN")
  local nan = drive(sensor, nanEntity, { key = nanEntity.key, state = NAN, missing_state = true }, 5, true)
  T.eq("no proxy push for 5 NaN readings", #nan.pushes, 0)
  T.eq("no variable write for 5 NaN readings", #nan.writes, 0)
  T.eq("variable stays unset", nan.variable, nil)
  T.eq("nothing persisted", nan.persisted, nil)

  T.section("SensorEntity:updated still reports a finite reading")

  local okEntity = sensorEntity("Attic Temperature Finite")
  local ok = drive(sensor, okEntity, { key = okEntity.key, state = 21.5 }, 5, true)
  T.eq("one proxy push for 5 identical finite readings", #ok.pushes, 1)
  T.eq("pushed VALUE_CHANGED", ok.pushes[1] and ok.pushes[1].command, "VALUE_CHANGED")
  T.eq("pushed the value", ok.pushes[1] and ok.pushes[1].params and ok.pushes[1].params.VALUE, 21.5)
  T.eq("pushed the scale", ok.pushes[1] and ok.pushes[1].params and ok.pushes[1].params.SCALE, "CELSIUS")
  T.eq("one variable write for 5 identical finite readings", #ok.writes, 1)
  T.eq("variable holds the reading", tonumber(ok.variable), 21.5)

  T.section("SensorEntity:updated drops infinity and a missing state")

  local infEntity = sensorEntity("Attic Temperature Inf")
  local inf = drive(sensor, infEntity, { key = infEntity.key, state = INF }, 3, true)
  T.eq("no push for infinity", #inf.pushes, 0)
  T.eq("no variable write for infinity", #inf.writes, 0)

  local missingEntity = sensorEntity("Attic Temperature Missing")
  local missing = drive(sensor, missingEntity, { key = missingEntity.key, state = 21.5, missing_state = true }, 3, true)
  T.eq("no push when missing_state is set", #missing.pushes, 0)
  T.eq("no variable write when missing_state is set", #missing.writes, 0)

  T.section("NumberEntity:updated drops a NaN reading")

  local numberNan = sensorEntity("Fan Speed NaN", { device_class = nil, unit_of_measurement = nil })
  local numNan = drive(number, numberNan, { key = numberNan.key, state = NAN, missing_state = true }, 5, false)
  T.eq("no variable write for 5 NaN readings", #numNan.writes, 0)
  T.eq("variable stays unset", numNan.variable, nil)
  T.eq("nothing persisted", numNan.persisted, nil)

  T.section("NumberEntity:updated still reports a finite reading")

  local numberOk = sensorEntity("Fan Speed Finite", { device_class = nil, unit_of_measurement = nil })
  local numOk = drive(number, numberOk, { key = numberOk.key, state = 42 }, 5, false)
  T.eq("one variable write for 5 identical finite readings", #numOk.writes, 1)
  T.eq("variable holds the reading", tonumber(numOk.variable), 42)

  T.section("NumberEntity:updated comes up writable on the first finite reading after NaN")

  -- The early return skips values:update, and with it the setCallback that makes
  -- the variable writable. That must delay writability, not forfeit it. Drop the
  -- callback argument from the update call in number.lua and every number entity
  -- is created read-only: writable is derived from _callbacks[name], and
  -- setCallback only runs from inside update.
  local numberLate = sensorEntity("Fan Speed Late", { device_class = nil, unit_of_measurement = nil })
  local lateNan = drive(number, numberLate, { key = numberLate.key, state = NAN, missing_state = true }, 3, false)
  T.eq("no variable while only NaN has been reported", #lateNan.writes, 0)

  local lateOk = drive(number, numberLate, { key = numberLate.key, state = 42 }, 1, false)
  T.eq("the first finite reading creates the variable", #lateOk.writes, 1)
  T.eq("created rather than assigned", lateOk.writes[1] and lateOk.writes[1].how, "add")
  T.eq("variable holds the reading", tonumber(lateOk.variable), 42)
  T.eq("created writable, so AddVariable's readOnly is false", lateOk.writes[1] and lateOk.writes[1].readOnly, false)

  --- The readOnly flag as C4 reports it back, rather than as the driver passed it.
  local function readOnlyFlag(name)
    for _, variable in pairs(C4:GetDeviceVariables(C4:GetDeviceID())) do
      if variable.name == name then
        return variable.readonly
      end
    end
  end
  T.eq("C4 reports the variable as writable", readOnlyFlag(numberLate.name), "False")
end

-- Tests that sensor binding payloads carry every key convention a consumer may
-- read, and that the drivers build them with the shared helper.
--
-- The helpers' own behavior is covered by test_sensor_params.lua. What is
-- checked here is the call sites. A thermostat bound to a sensor reads the
-- temperature from CELSIUS and never looks at VALUE or SCALE, and a payload
-- without TIMESTAMP crashes it before the reading is ever considered.
--
-- src/esphome/entities/sensor.lua is driven for real. The drivers/*/driver.lua
-- sends cannot be: a driver.lua cannot be loaded far enough to reach those
-- handlers, so the test reads each driver.lua's text instead.
--
-- Regression test for DRV-121.
do
  require("lib.utils")

  -- Resolved from this file rather than the working directory: make test runs from
  -- the driver root, test/run_test.sh does not.
  local root = (debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "./") .. ".."

  --- Everything sent since the last reset.
  ---
  --- Captured at C4.SendToProxy rather than the global SendToProxy of the same
  --- name: the global is a wrapper in lib/utils.lua that forwards through C4Call,
  --- so stubbing it would measure the argument the caller passed instead of what
  --- came out the far end of the path the driver actually takes.
  local sends = {}
  C4.SendToProxy = function(_, idBinding, strCommand, tParams)
    table.insert(sends, { idBinding = idBinding, command = strCommand, params = tParams })
  end

  RFP = RFP or {}
  OBC = OBC or {}

  local SensorEntity = require("esphome.entities.sensor")

  --- Discover an entity and return the binding id it registered handlers under.
  --- Read as the difference against the ids already present rather than by
  --- scanning RFP afterwards: pairs order is arbitrary, so a scan would return
  --- whichever entity happened to hash last.
  local function discover(entity)
    local before = {}
    for id in pairs(RFP) do
      before[id] = true
    end
    SensorEntity:discovered(entity)
    for id in pairs(RFP) do
      if not before[id] and type(id) == "number" then
        return id
      end
    end
    return nil
  end

  --------------------------------------------------------------------------------
  T.section("a temperature sensor reports every key convention")
  --------------------------------------------------------------------------------

  local celsiusEntity = {
    key = 1,
    ref = "1",
    name = "Hall Temp",
    device_class = "temperature",
    unit_of_measurement = "°C",
  }

  discover(celsiusEntity)
  sends = {}
  SensorEntity:updated(celsiusEntity, { state = 21.5 })
  local reported = sends[1]

  T.check("an update pushes a VALUE_CHANGED", reported ~= nil, "no send")
  T.eq("as VALUE_CHANGED", reported.command, "VALUE_CHANGED")
  T.eq("VALUE is the measured number", reported.params.VALUE, 21.5)
  T.eq("SCALE names the measured scale", reported.params.SCALE, "CELSIUS")
  T.eq("CELSIUS is what a bound thermostat reads", reported.params.CELSIUS, 21.5)
  T.eq("FAHRENHEIT is converted alongside", reported.params.FAHRENHEIT, 70.7)

  --------------------------------------------------------------------------------
  T.section("an entity reporting Fahrenheit keeps VALUE in its own scale")
  --------------------------------------------------------------------------------

  -- An ESPHome sensor converted to Fahrenheit in its config reports Fahrenheit
  -- with unit_of_measurement riding along. Rewriting VALUE to Celsius would change
  -- the number every already-bound consumer reads, so CELSIUS is added alongside.
  local fahrenheitEntity = {
    key = 2,
    ref = "2",
    name = "Attic Temp",
    device_class = "temperature",
    unit_of_measurement = "°F",
  }

  discover(fahrenheitEntity)
  sends = {}
  SensorEntity:updated(fahrenheitEntity, { state = 70.7 })
  local fahrenheit = sends[1]

  T.eq("VALUE is left as measured", fahrenheit.params.VALUE, 70.7)
  T.eq("SCALE says so", fahrenheit.params.SCALE, "FAHRENHEIT")
  T.eq("CELSIUS is converted for a bound thermostat", fahrenheit.params.CELSIUS, 21.5)

  --------------------------------------------------------------------------------
  T.section("a Kelvin entity is converted too")
  --------------------------------------------------------------------------------

  local kelvinEntity = {
    key = 3,
    ref = "3",
    name = "Probe Temp",
    device_class = "temperature",
    unit_of_measurement = "K",
  }

  discover(kelvinEntity)
  sends = {}
  SensorEntity:updated(kelvinEntity, { state = 294.7 })
  local kelvin = sends[1]

  T.eq("VALUE stays in Kelvin", kelvin.params.VALUE, 294.7)
  T.eq("SCALE says so", kelvin.params.SCALE, "KELVIN")
  T.eq("CELSIUS is converted", kelvin.params.CELSIUS, 21.6)

  --------------------------------------------------------------------------------
  T.section("humidity carries no temperature keys")
  --------------------------------------------------------------------------------

  -- PERCENT is not a temperature scale, so a CELSIUS here would be a converted
  -- humidity reading: a number a bound thermostat would happily act on.
  local humidityEntity = {
    key = 4,
    ref = "4",
    name = "Hall Humidity",
    device_class = "humidity",
    unit_of_measurement = "%",
  }

  local humidityBinding = discover(humidityEntity)
  sends = {}
  SensorEntity:updated(humidityEntity, { state = 55 })
  local humidity = sends[1]

  T.eq("VALUE is the percentage", humidity.params.VALUE, 55)
  T.eq("SCALE is PERCENT", humidity.params.SCALE, "PERCENT")
  T.eq("no CELSIUS", humidity.params.CELSIUS, nil)
  T.eq("no FAHRENHEIT", humidity.params.FAHRENHEIT, nil)

  --------------------------------------------------------------------------------
  T.section("the cached-value replies carry the same payload")
  --------------------------------------------------------------------------------

  -- sendCachedValue is the second send site in entities/sensor.lua, reached when a
  -- consumer asks (GET_VALUE) and when one first binds (OBC). A fix applied only
  -- to the update path would leave a newly bound thermostat with the old payload.
  T.check("the humidity entity registered a binding", humidityBinding ~= nil, "no RFP entry")

  sends = {}
  RFP[humidityBinding](humidityBinding, "GET_VALUE", {})
  local onRequest = sends[1]

  T.check("GET_VALUE answers", onRequest ~= nil, "no send")
  T.eq("with a TIMESTAMP", type(onRequest and onRequest.params.TIMESTAMP), "number")
  T.eq("and a SCALE", onRequest and onRequest.params.SCALE, "PERCENT")

  sends = {}
  OBC[humidityBinding](humidityBinding, "HUMIDITY_VALUE", true)
  local onBind = sends[1]

  T.check("binding seeds the consumer", onBind ~= nil, "no send")
  T.eq("with a TIMESTAMP", type(onBind and onBind.params.TIMESTAMP), "number")

  --------------------------------------------------------------------------------
  T.section("TIMESTAMP is present and fresh on every payload")
  --------------------------------------------------------------------------------

  -- A bound thermostat crashes on a payload with no stamp and discards one
  -- stamped older than 900 seconds, so both properties are asserted rather than
  -- presence alone.
  local now = os.time()
  for _, case in ipairs({
    { what = "celsius", captured = reported },
    { what = "fahrenheit", captured = fahrenheit },
    { what = "kelvin", captured = kelvin },
    { what = "humidity", captured = humidity },
  }) do
    local stamp = case.captured.params.TIMESTAMP
    T.check(case.what .. ": TIMESTAMP is a number", type(stamp) == "number", type(stamp))
    T.check(
      case.what .. ": TIMESTAMP is epoch seconds inside a thermostat's 900s gate",
      type(stamp) == "number" and stamp > now - 900 and stamp <= now,
      stamp
    )
  end

  --------------------------------------------------------------------------------
  T.section("every VALUE_CHANGED send in the drivers is built by the helper")
  --------------------------------------------------------------------------------

  -- The four drivers cannot be loaded, so their sends are read from their files.
  -- Matched over the whole file rather than line by line, so a send whose
  -- arguments are wrapped across lines is parsed like any other.

  local function readFile(path)
    local fh = io.open(path, "r")
    if not fh then
      return nil
    end
    local body = fh:read("*a")
    fh:close()
    return body
  end

  local function ls(dir)
    local names = {}
    local pipe = io.popen(string.format("ls %q 2>/dev/null", dir))
    if not pipe then
      return names
    end
    for name in pipe:lines() do
      table.insert(names, name)
    end
    pipe:close()
    return names
  end

  local function stripComments(src)
    local out = {}
    for line in (src .. "\n"):gmatch("([^\n]*)\n") do
      table.insert(out, (line:gsub("%-%-.*$", "")))
    end
    return table.concat(out, "\n")
  end

  local sources = {}
  for _, name in ipairs(ls(root .. "/drivers")) do
    local body = readFile(root .. "/drivers/" .. name .. "/driver.lua")
    if body then
      sources["drivers/" .. name] = stripComments(body)
    end
  end
  local entitySource = readFile(root .. "/src/esphome/entities/sensor.lua")
  if entitySource then
    sources["src/esphome/entities/sensor.lua"] = stripComments(entitySource)
  end

  T.check("the sources are readable", next(sources) ~= nil, "nothing could be read")

  -- Bounded on the open paren so SensorValueParamsX would not satisfy it.
  local function isHelperCall(params)
    return params ~= nil and params:match("^SensorValueParams%s*%(") ~= nil
  end

  local function oneLine(text)
    return (text:gsub("%s+", " "))
  end

  --- Every VALUE_CHANGED send in a source as { label, params }, the number of
  --- sends seen, and the number of SendToProxy occurrences %b() could not read as
  --- a call.
  local function valueChangedSends(src)
    local seen, parsed, unreadable = 0, {}, 0
    for _ in src:gmatch("SendToProxy") do
      unreadable = unreadable + 1
    end
    for call in src:gmatch("SendToProxy%s*(%b())") do
      unreadable = unreadable - 1
      if call:find('"VALUE_CHANGED"', 1, true) then
        seen = seen + 1
        local params = call:sub(2, -2):match('"VALUE_CHANGED"%s*,%s*(.-)%s*$')
        if params then
          table.insert(parsed, { label = oneLine("SendToProxy" .. call), params = params })
        end
      end
    end
    return seen, parsed, unreadable
  end

  local totalSends, totalParsed, totalUnreadable = 0, 0, 0
  for name, src in pairs(sources) do
    local seen, parsed, unreadable = valueChangedSends(src)
    totalSends = totalSends + seen
    totalUnreadable = totalUnreadable + unreadable
    totalParsed = totalParsed + #parsed
    for _, send in ipairs(parsed) do
      T.check(name .. ": " .. send.label, isHelperCall(send.params), oneLine(send.params))
    end
  end

  -- A rename or refactor that stopped matching would otherwise pass silently.
  T.check("the scan found sends to check", totalParsed > 0, totalParsed)

  -- Two ways a send goes unchecked, both of which move only the assertion count:
  -- %b() cannot read the call, or it can but no payload argument parses out of it.
  T.check(
    "every SendToProxy occurrence was read as a call",
    totalUnreadable == 0,
    string.format("%d occurrences did not parse as SendToProxy(...)", totalUnreadable)
  )
  T.check(
    "every VALUE_CHANGED send yielded a payload argument",
    totalParsed == totalSends,
    string.format("parsed %d of %d sends", totalParsed, totalSends)
  )

  --------------------------------------------------------------------------------
  T.section("an unchanged reading is pushed again after two minutes")
  --------------------------------------------------------------------------------

  -- A thermostat times out a remote sensor that stops reporting, so a room that
  -- holds steady must still reach it. A device that stops reporting must not, or
  -- the timeout could never catch it: the push rides on the device's own update.
  do
    local realTime = os.time
    local now = 1000000
    os.time = function() -- luacheck: ignore
      return now
    end

    local steady = {
      key = 5,
      ref = "5",
      name = "Office Temp",
      device_class = "temperature",
      unit_of_measurement = "°C",
    }
    discover(steady)
    sends = {}
    SensorEntity:updated(steady, { state = 20.3 })
    T.eq("the first reading is pushed", #sends, 1)

    now = now + 119
    SensorEntity:updated(steady, { state = 20.3 })
    T.eq("the same reading within two minutes is not", #sends, 1)

    now = now + 1
    SensorEntity:updated(steady, { state = 20.3 })
    T.eq("the same reading at two minutes is", #sends, 2)
    T.eq("carrying the reading", sends[2] and sends[2].params.CELSIUS, 20.3)

    now = now + 30
    SensorEntity:updated(steady, { state = 20.4 })
    T.eq("a change is pushed at once", #sends, 3)

    now = now + 30
    SensorEntity:updated(steady, { state = 20.4 })
    T.eq("and the two minutes count from that push", #sends, 3)

    os.time = realTime -- luacheck: ignore
  end
end

T.finish()
