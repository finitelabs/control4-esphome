-- The C4 variable an ESPHome entity makes: when it takes programming's writes, what a write the
-- device rejects does, and one named like a driver setting leaving the setting alone.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_entity_variables.lua

local T = require("testlib")

require("c4_shim")

-- A writable entity's variable takes programming's writes from discovery, before the device's first state.
--
-- A text, select, date, time or datetime has its variable from discovery, blank until the device reports. A number
-- or switch whose variable was kept from an earlier load takes writes at once; a new one has no variable until its
-- first state, since a number has no neutral value and a switch would read as off.
do
  require("lib.utils")
  require("drivers-common-public.global.handlers") -- OnVariableChanged

  local deferred = require("deferred")
  local values = require("lib.values")

  --- A client that takes every command, counting them; `connected` false rejects them instead.
  local connected = true
  local sent = 0
  local client = {
    callServiceMethod = function()
      sent = sent + 1
      if connected then
        return deferred.new():resolve(nil)
      end
      return deferred.new():reject("Not connected to ESPHome device")
    end,
  }

  --- Set a variable as programming does: Director stores the value, then tells the driver.
  local function program(name, value)
    Variables[name] = value
    OnVariableChanged(name)
  end

  local nextKey = 100
  --- A new entity of `module`, discovered only.
  local function discover(module, name)
    nextKey = nextKey + 1
    local Entity = require("esphome.entities." .. module)
    local entity = { key = nextKey, ref = tostring(nextKey), name = name, options = { "Eco", "Boost" } }
    local instance = Entity:new(client)
    if instance.discovered then
      instance:discovered(entity)
    end
    return instance, entity
  end

  T.section("a text, select, date, time or datetime is writable from discovery, blank until it reports")
  for _, case in ipairs({
    { "text", "Label", "Porch" },
    { "select", "Mode", "Boost" },
    { "date", "Start Date", "2026-03-04" },
    { "time", "Start Time", "07:45:00" },
    { "datetime", "Alarm", "2026-03-04 07:45:00" },
  }) do
    local module, name, programmed = unpack(case)
    discover(module, name)
    T.eq(module .. ": the variable is there and blank", Variables[name], "")
    sent = 0
    program(name, programmed)
    T.eq(module .. ": a value programming sets reaches the device", sent, 1)
  end

  T.section("a number or switch kept from an earlier load is writable from discovery")
  for _, case in ipairs({
    { "number", "Volume", "Volume", "NUMBER", "20", "35" },
    { "switch", "Relay", "Relay State", "BOOL", "0", "1" },
  }) do
    local module, name, variable, varType, kept, programmed = unpack(case)
    -- An earlier load stored the device's value; this load has no handler for the variable yet
    values:update(variable, kept, varType, function() end)
    OVC[variable:gsub("%s+", "_")] = nil
    discover(module, name)
    T.eq(module .. ": the variable keeps its value", Variables[variable], kept)
    sent = 0
    program(variable, programmed)
    T.eq(module .. ": a value programming sets reaches the device", sent, 1)
  end

  T.section("a new number or switch has no variable until its first state")
  discover("number", "Brightness")
  T.eq("number", Variables["Brightness"], nil)
  discover("switch", "Pump")
  T.eq("switch", Variables["Pump State"], nil)

  T.section("a value the device rejects before its first state goes back to blank")
  discover("text", "Note")
  connected, sent = false, 0
  program("Note", "Back door")
  T.eq("it is sent", sent, 1)
  T.eq("and goes back to blank", Variables["Note"], "")
  connected = true
end

-- A variable that programming sets, which the device does not take, goes back
-- to the device's value.
--
-- Director stores the value programming sets before the driver hears of it. A
-- command to a device the driver is not connected to is rejected, so without a
-- revert the variable kept a value the device never took until its next report.
do
  require("lib.utils")
  require("drivers-common-public.global.handlers") -- OnVariableChanged

  local deferred = require("deferred")

  --- A client that answers each command as `connected` says, counting what it was sent.
  local connected = false
  local sent = 0
  local client = {
    callServiceMethod = function()
      sent = sent + 1
      if connected then
        return deferred.new():resolve(nil)
      end
      return deferred.new():reject("Not connected to ESPHome device")
    end,
  }

  --- Set a variable as programming does: Director stores the value, then tells the driver.
  local function program(name, value)
    Variables[name] = value
    OnVariableChanged(name)
  end

  for _, case in ipairs({
    { "switch", "Relay", "Relay State", { state = false }, "0", "1" },
    { "number", "Volume", "Volume", { state = 20 }, "20", "35" },
    { "select", "Mode", "Mode", { state = "Eco" }, "Eco", "Boost" },
    { "text", "Label", "Label", { state = "Hall" }, "Hall", "Porch" },
    { "date", "Start Date", "Start Date", { year = 2026, month = 1, day = 2 }, "2026-01-02", "2026-03-04" },
    { "time", "Start Time", "Start Time", { hour = 6, minute = 30, second = 0 }, "06:30:00", "07:45:00" },
    {
      "datetime",
      "Alarm",
      "Alarm",
      { epoch_seconds = os.time({ year = 2026, month = 1, day = 2, hour = 6, min = 30, sec = 0 }) },
      "2026-01-02 06:30:00",
      "2026-03-04 07:45:00",
    },
  }) do
    local module, entityName, variable, state, reported, programmed = unpack(case)
    T.section("a " .. module .. " set while its device is offline")
    local Entity = require("esphome.entities." .. module)
    local entity = { key = 1, ref = "1", name = entityName, options = { "Eco", "Boost" } }
    local instance = Entity:new(client)
    if instance.discovered then
      instance:discovered(entity)
    end
    instance:updated(entity, state)
    T.eq("the device's value", Variables[variable], reported)

    connected, sent = false, 0
    program(variable, programmed)
    T.eq("is sent to the device", sent, 1)
    T.eq("and, rejected, goes back to the device's value", Variables[variable], reported)

    connected = true
    program(variable, programmed)
    T.eq("connected, a value sent waits for the device's report", Variables[variable], programmed)
    Variables[variable] = reported
  end

  T.section("a date, time or datetime set to a value it cannot read")
  for _, case in ipairs({
    { "date", "Start Date", { year = 2026, month = 1, day = 2 }, "2026-01-02" },
    { "time", "Start Time", { hour = 6, minute = 30, second = 0 }, "06:30:00" },
    {
      "datetime",
      "Alarm",
      { epoch_seconds = os.time({ year = 2026, month = 1, day = 2, hour = 6, min = 30, sec = 0 }) },
      "2026-01-02 06:30:00",
    },
  }) do
    local module, name, state, reported = unpack(case)
    local entity = { key = 1, ref = "1", name = name }
    require("esphome.entities." .. module):new(client):updated(entity, state)
    connected, sent = true, 0
    program(name, "soon")
    T.eq(module .. ": nothing is sent", sent, 0)
    T.eq(module .. ": and it goes back to the device's value", Variables[name], reported)
  end
end

-- Tests that an ESPHome entity named like one of the driver's settings, such as wifi_info's
-- "IP Address" text sensor, never writes that setting or runs its handler, and that its
-- variable is still made under its name.
do
  require("lib.utils")
  require("drivers-common-public.global.handlers") -- OnPropertyChanged

  local deferred = require("deferred")
  local values = require("lib.values")

  local client = {
    callServiceMethod = function()
      return deferred.new():resolve(nil)
    end,
  }

  local SETTINGS = {
    ["IP Address"] = "192.168.2.50",
    ["MAC Address"] = "AA:BB:CC:DD:EE:FF",
    ["Port"] = "6053",
    ["Log Level"] = "3 - Info",
  }

  --- The setting handlers that ran, in order.
  local ran = {}
  for name, value in pairs(SETTINGS) do
    Properties[name] = value
    OPC[(name:gsub(" ", "_"))] = function(propertyValue)
      table.insert(ran, name .. " = " .. tostring(propertyValue))
    end
  end

  --- The settings written, in order. The shim's UpdateProperty does not change Properties, so this is the check.
  local written = {}
  local updateProperty = C4.UpdateProperty
  function C4:UpdateProperty(name, value)
    if SETTINGS[name] then
      table.insert(written, name .. " = " .. tostring(value))
    end
    return updateProperty(self, name, value)
  end

  local nextKey = 100
  --- A new entity of `module` named `name`, discovered, then reporting `state`.
  local function report(module, name, state)
    nextKey = nextKey + 1
    local Entity = require("esphome.entities." .. module)
    local entity = { key = nextKey, ref = tostring(nextKey), name = name, options = { "3 - Info", "6 - Ultra" } }
    local instance = Entity:new(client)
    if instance.discovered then
      instance:discovered(entity)
    end
    instance:updated(entity, { key = entity.key, state = state })
  end

  for _, case in ipairs({
    { "text_sensor", "IP Address", "192.168.2.77", "192.168.2.77" },
    { "text_sensor", "MAC Address", "11:22:33:44:55:66", "11:22:33:44:55:66" },
    { "sensor", "Port", 1234, 1234 },
    { "select", "Log Level", "6 - Ultra", "6 - Ultra" },
  }) do
    local module, name, state, shown = unpack(case)
    T.section("a " .. module .. " named " .. name)
    ran, written = {}, {}
    report(module, name, state)
    T.eq("the setting is not written", written, {})
    T.eq("its handler does not run", ran, {})
    T.eq("the entity's value is kept under its name", values:getValue(name).value, shown)
  end

  T.section("deleting the entity's value leaves the setting too")
  ran, written = {}, {}
  values:delete("IP Address")
  T.eq("the setting is not written", written, {})
  T.eq("its handler does not run", ran, {})
end

T.finish()
