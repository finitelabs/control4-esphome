#!/usr/bin/env luajit
--- esphome_climate's adapter: what an ESPHome climate or water heater entity reports becomes the thermostat's
--- state, and what the thermostat commands becomes the ESPHome command body. The driver loads as it ships behind
--- the fake thermostat proxy (thermostat_proxy_fake), with the ESPHome connection on binding 5002 captured. What
--- the library does with a state (presets, holds, the display scale, what the proxy is told) is its own tests'.
---
--- Run: ./run_test.sh test_climate_driver.lua

local T = require("testlib")
local F = require("c4_fixtures")
local P = require("thermostat_proxy_fake")
local Drivers = require("thermostat_drivers")
local persist = require("lib.persist")
local log = require("lib.logging")
local Schema = require("esphome.proto_schema")

local HERE = debug.getinfo(1, "S").source:match("^@(.*)/") or "."
local DRIVER = HERE .. "/../drivers/esphome_climate/driver.lua"
local ESPHOME = 5002
local SETTLE_MS = 2000

local Mode = Schema.Enum.ClimateMode
local Action = Schema.Enum.ClimateAction
local Fan = Schema.Enum.ClimateFanMode
local Swing = Schema.Enum.ClimateSwingMode
local WaterHeater = Schema.Enum.WaterHeaterMode
local HasField = Schema.Enum.WaterHeaterCommandHasField

local NAN = 0 / 0

local KEYS = {
  "thermostat_scale",
  "Presets",
  "Schedule",
  "ScheduledPreset",
  "Hold",
  "RemoteReading",
  "RemoteSensorInUse",
  "LastWaterHeaterMode",
}

--- A two-point heat pump.
--- @return table<string, any>
local function dualEntity()
  return {
    key = 1,
    name = "Heat Pump",
    supported_modes = {
      Mode.CLIMATE_MODE_OFF,
      Mode.CLIMATE_MODE_HEAT_COOL,
      Mode.CLIMATE_MODE_COOL,
      Mode.CLIMATE_MODE_HEAT,
    },
    supported_fan_modes = { Fan.CLIMATE_FAN_ON, Fan.CLIMATE_FAN_AUTO, Fan.CLIMATE_FAN_HIGH },
    supported_custom_fan_modes = { "Turbo" },
    supported_swing_modes = { Swing.CLIMATE_SWING_OFF, Swing.CLIMATE_SWING_VERTICAL, Swing.CLIMATE_SWING_BOTH },
    supports_two_point_target_temperature = true,
    supports_current_temperature = true,
    supports_action = true,
    supports_current_humidity = true,
    supports_target_humidity = true,
    visual_min_temperature = 10,
    visual_max_temperature = 32,
    visual_target_temperature_step = 0.5,
  }
end

--- A single-target unit with no action, no swing choice and no fan On.
--- @return table<string, any>
local function singleEntity()
  return {
    key = 2,
    name = "Mini Split",
    supported_modes = {
      Mode.CLIMATE_MODE_OFF,
      Mode.CLIMATE_MODE_HEAT,
      Mode.CLIMATE_MODE_AUTO,
      Mode.CLIMATE_MODE_DRY,
    },
    supported_fan_modes = { Fan.CLIMATE_FAN_AUTO, Fan.CLIMATE_FAN_LOW },
    supported_swing_modes = { Swing.CLIMATE_SWING_OFF },
    supports_two_point_target_temperature = false,
    supports_current_temperature = true,
    visual_min_temperature = 16,
    visual_max_temperature = 31,
    visual_target_temperature_step = 0.5,
  }
end

--- A water heater as the entity glue relays it.
--- @return table<string, any>
local function waterHeaterEntity()
  return {
    key = 3,
    name = "Water Heater",
    is_water_heater = true,
    supported_modes = {
      WaterHeater.WATER_HEATER_MODE_OFF,
      WaterHeater.WATER_HEATER_MODE_ECO,
      WaterHeater.WATER_HEATER_MODE_HEAT_PUMP,
    },
    supports_current_temperature = true,
    min_temperature = 35,
    max_temperature = 65,
    target_temperature_step = 0.5,
  }
end

--- @class ClimateHarness
--- @field clock table
--- @field proxy ThermostatFakeProxy
--- @field entity table<string, any>
--- @field state table<string, any>
--- @field sent { cmd: string, params: table }[] What the driver sent on the ESPHome connection.
--- @field errors string[]
--- @field status string|nil The Driver Status last set.
--- @field push fun(state: table<string, any>|nil)
--- @field body fun(): table<string, any>|nil, string|nil
--- @field done fun()

--- Load the driver afresh with an entity that reports `state` whenever asked, and let it connect.
--- @param entity table<string, any>
--- @param state table<string, any>
--- @param properties table<string, string>|nil
--- @return ClimateHarness
local function load(entity, state, properties)
  for _, key in ipairs(KEYS) do
    persist:delete(key)
  end
  local clock = F.virtualClock()
  local proxy = P.install(clock)
  local xml = Drivers.xml(Drivers.root(), "esphome_climate") or ""
  Drivers.seedProperties(xml)
  for k, v in pairs(properties or {}) do
    Properties[k] = v
  end
  local restoreConfig = Drivers.answerConfig(xml)
  --- @type ClimateHarness
  local h = { clock = clock, proxy = proxy, entity = entity, state = state, sent = {}, errors = {} }
  local logError = log.error
  log.error = function(self, fmt, ...)
    h.errors[#h.errors + 1] = string.format(tostring(fmt), ...)
    return logError(self, fmt, ...)
  end
  function h.push(s)
    h.state = s or h.state
    ReceivedFromProxy(ESPHOME, "UPDATE_STATE", { entity = SerializeSafe(h.entity), state = SerializeSafe(h.state) })
  end
  local priorUpdate = C4.UpdateProperty
  C4.UpdateProperty = function(self, name, value, ...)
    if name == "Driver Status" then
      h.status = value
    end
    return priorUpdate(self, name, value, ...)
  end
  local prior = C4.SendToProxy
  C4.SendToProxy = function(self, id, cmd, params, ...)
    if tonumber(id) == ESPHOME then
      h.sent[#h.sent + 1] = { cmd = cmd, params = params or {} }
      if cmd == "REFRESH_STATE" then
        clock.at(50, function()
          h.push()
        end)
      end
      return
    end
    return prior(self, id, cmd, params, ...)
  end
  function h.body()
    for i = #h.sent, 1, -1 do
      if h.sent[i].cmd == "ENTITY_COMMAND" then
        return DeserializeSafe(h.sent[i].params.body), h.sent[i].params.command
      end
    end
    return nil, nil
  end
  function h.done()
    C4.SendToProxy = prior
    C4.UpdateProperty = priorUpdate
    log.error = logError
    restoreConfig()
    proxy:restore()
    clock.restore()
    ShimResetTemperatureScale()
  end
  gInitialized = false
  dofile(DRIVER)
  ShimLateInit()
  clock.run(SETTLE_MS)
  return h
end

--- Run one group: a raise in it fails by name and the run goes on.
--- @param name string
--- @param fn fun()
local function test(name, fn)
  T.section(name)
  local ok, err = xpcall(fn, debug.traceback)
  if not ok then
    T.check(name .. " runs to its end", false, err)
  end
end

test("a dual entity connects with its modes, fans and swing as the ESPHome entity lists them", function()
  local h = load(dualEntity(), {
    mode = Mode.CLIMATE_MODE_HEAT,
    action = Action.CLIMATE_ACTION_HEATING,
    current_temperature = 21,
    target_temperature_low = 20,
    target_temperature_high = 25,
    fan_mode = Fan.CLIMATE_FAN_AUTO,
  })
  T.eq("connected", h.proxy.connected, true)
  T.eq("HEAT_COOL is Auto", h.proxy:last("ALLOWED_HVAC_MODES_CHANGED").MODES, "Off,Auto,Cool,Heat")
  T.eq(
    "the mapped fan modes, then the custom ones",
    h.proxy:last("ALLOWED_FAN_MODES_CHANGED"),
    { MODES = "On,Auto,High,Turbo" }
  )
  T.eq("dual setpoints", h.proxy.caps.HAS_SINGLE_SETPOINT, "false")
  T.eq("its range", h.proxy.caps.HEAT_SETPOINT_MIN_C, "10")
  T.eq("humidity", h.proxy.caps.HAS_HUMIDITY, "true")
  T.eq("extras", h.proxy.caps.HAS_EXTRAS, "true")
  local setup = h.proxy:last("EXTRAS_SETUP_CHANGED")
  T.check("a Swing list of the entity's swing modes", setup and setup.XML:find('label="Swing"', 1, true) ~= nil, setup)
  T.check("with Both", setup and setup.XML:find('value="Both"', 1, true) ~= nil, setup)
  T.eq("the state from the action", h.proxy:last("HVAC_STATE_CHANGED"), { STATE = "Heating" })
  T.eq("no error", h.errors, {})
  h.done()
end)

test("a single-target entity has one setpoint; a lone swing Off is no choice", function()
  local h = load(singleEntity(), {
    mode = Mode.CLIMATE_MODE_HEAT,
    current_temperature = 21,
    target_temperature = 22,
    fan_mode = Fan.CLIMATE_FAN_AUTO,
  })
  T.eq("single setpoint", h.proxy.caps.HAS_SINGLE_SETPOINT, "true")
  T.eq("AUTO is Auto", h.proxy:last("ALLOWED_HVAC_MODES_CHANGED").MODES, "Off,Heat,Auto,Dry")
  T.eq("the target is the single setpoint", h.proxy:last("SINGLE_SETPOINT_CHANGED").SETPOINT, "72")
  T.eq("no extras", h.proxy.caps.HAS_EXTRAS, "false")
  T.eq("without an action, Heat reads Heating", h.proxy:last("HVAC_STATE_CHANGED"), { STATE = "Heating" })
  h.done()
end)

test("states map as the proxy names them", function()
  local h = load(dualEntity(), { mode = Mode.CLIMATE_MODE_HEAT, action = Action.CLIMATE_ACTION_IDLE })
  local cases = {
    { Action.CLIMATE_ACTION_COOLING, "Cooling" },
    { Action.CLIMATE_ACTION_DRYING, "Drying" },
    { Action.CLIMATE_ACTION_FAN, "Fan Only" },
    { Action.CLIMATE_ACTION_DEFROSTING, "Heating" },
    { Action.CLIMATE_ACTION_IDLE, "Idle" },
  }
  for _, c in ipairs(cases) do
    h.push({ mode = Mode.CLIMATE_MODE_HEAT, action = c[1] })
    h.clock.run(100)
    T.eq("action " .. c[1], h.proxy:last("HVAC_STATE_CHANGED"), { STATE = c[2] })
  end
  h.done()
  h = load(singleEntity(), { mode = Mode.CLIMATE_MODE_AUTO })
  T.eq("without an action, Auto reads Idle", h.proxy:last("HVAC_STATE_CHANGED"), { STATE = "Idle" })
  h.push({ mode = Mode.CLIMATE_MODE_DRY })
  h.clock.run(100)
  T.eq("and Dry reads Drying", h.proxy:last("HVAC_STATE_CHANGED"), { STATE = "Drying" })
  h.done()
end)

test("a zero ESPHome leaves off the wire is a zero, where the entity reports the field", function()
  local h = load(dualEntity(), {
    mode = Mode.CLIMATE_MODE_COOL,
    action = Action.CLIMATE_ACTION_COOLING,
    current_temperature = 24,
    target_temperature_low = 20,
    target_temperature_high = 25,
    fan_mode = Fan.CLIMATE_FAN_HIGH,
  })
  -- Off, ON and a reading of 0 are all left off the wire.
  h.push({ target_temperature_low = 20, target_temperature_high = 25 })
  h.clock.run(100)
  T.eq("no mode is Off", h.proxy:last("HVAC_MODE_CHANGED"), { MODE = "Off" })
  T.eq("no action is Off", h.proxy:last("HVAC_STATE_CHANGED"), { STATE = "Off" })
  T.eq("no fan_mode is On, which the entity lists", h.proxy:last("FAN_MODE_CHANGED"), { MODE = "On" })
  T.eq("no current_temperature is 0", h.proxy:last("TEMPERATURE_CHANGED").TEMPERATURE, "32")
  T.eq("no current_humidity is 0", h.proxy:last("HUMIDITY_CHANGED"), { HUMIDITY = "0" })
  h.done()

  h = load(singleEntity(), { mode = Mode.CLIMATE_MODE_HEAT, target_temperature = 22, fan_mode = Fan.CLIMATE_FAN_LOW })
  h.proxy:mark()
  h.push({ mode = Mode.CLIMATE_MODE_HEAT, target_temperature = 22 })
  h.clock.run(100)
  T.eq("no fan_mode is not On where the entity has no On", h.proxy:count("FAN_MODE_CHANGED"), 0)
  T.eq("no humidity is invented", h.proxy:count("HUMIDITY_CHANGED"), 0)
  h.done()
end)

test("a NaN reading or setpoint is not passed on", function()
  local relayed = DeserializeSafe(SerializeSafe({ x = NAN })).x
  T.check("a NaN survives the relay", relayed ~= relayed, "lost")
  local h = load(dualEntity(), {
    mode = Mode.CLIMATE_MODE_HEAT,
    current_temperature = 21,
    target_temperature_low = 20,
    target_temperature_high = 25,
  })
  h.proxy:mark()
  h.push({
    mode = Mode.CLIMATE_MODE_HEAT,
    current_temperature = NAN,
    target_temperature_low = NAN,
    target_temperature_high = 26,
    current_humidity = NAN,
  })
  h.clock.run(100)
  T.eq("no temperature told", h.proxy:count("TEMPERATURE_CHANGED"), 0)
  T.eq("no heat setpoint told", h.proxy:count("HEAT_SETPOINT_CHANGED"), 0)
  T.eq("no humidity told", h.proxy:count("HUMIDITY_CHANGED"), 0)
  T.eq("the finite cool setpoint is", h.proxy:last("COOL_SETPOINT_CHANGED").SETPOINT, "79")
  T.eq("no error", h.errors, {})
  h.done()
end)

test("a command becomes one climate_command with only what it sets", function()
  local h = load(dualEntity(), {
    mode = Mode.CLIMATE_MODE_HEAT,
    current_temperature = 21,
    target_temperature_low = 20,
    target_temperature_high = 25,
    fan_mode = Fan.CLIMATE_FAN_AUTO,
  })
  h.proxy:send("SET_MODE_HVAC", { MODE = "Auto" })
  h.clock.run(100)
  local body, command = h.body()
  T.eq("Auto is HEAT_COOL, before AUTO", body, { has_mode = true, mode = Mode.CLIMATE_MODE_HEAT_COOL })
  T.eq("on climate_command", command, nil)
  h.proxy:setpoint("COOL", 80)
  h.clock.run(100)
  body = h.body()
  T.eq("cool is target_temperature_high", body.has_target_temperature_high, true)
  T.check("in Celsius", math.abs(body.target_temperature_high - 26.5) < 1e-9, body.target_temperature_high)
  T.eq("and nothing else", body.has_mode, nil)
  h.proxy:send("SET_MODE_FAN", { MODE = "High" })
  h.clock.run(100)
  T.eq("a mapped fan", h.body(), { has_fan_mode = true, fan_mode = Fan.CLIMATE_FAN_HIGH })
  h.proxy:send("SET_MODE_FAN", { MODE = "Turbo" })
  h.clock.run(100)
  T.eq("a custom fan", h.body(), { has_custom_fan_mode = true, custom_fan_mode = "Turbo" })
  h.proxy:send("SET_SETPOINT_HUMIDIFY", { SETPOINT = "50" })
  h.clock.run(100)
  T.eq("the humidity target", h.body(), { has_target_humidity = true, target_humidity = 50 })
  h.done()

  h = load(singleEntity(), { mode = Mode.CLIMATE_MODE_HEAT, target_temperature = 22 })
  h.proxy:send("SET_MODE_HVAC", { MODE = "Auto" })
  h.clock.run(100)
  T.eq("Auto is AUTO where there is no HEAT_COOL", h.body(), { has_mode = true, mode = Mode.CLIMATE_MODE_AUTO })
  h.proxy:setpoint("SINGLE", 70)
  h.clock.run(100)
  T.eq("the single setpoint is target_temperature", h.body().has_target_temperature, true)
  h.done()
end)

test("swing rides on Extras and presets", function()
  local h = load(dualEntity(), {
    mode = Mode.CLIMATE_MODE_HEAT,
    target_temperature_low = 20,
    target_temperature_high = 25,
    swing_mode = Swing.CLIMATE_SWING_VERTICAL,
  })
  local state = h.proxy:last("EXTRAS_STATE_CHANGED")
  T.check("the swing shown", state and state.XML:find('value="Vertical"', 1, true) ~= nil, state)
  h.push({ mode = Mode.CLIMATE_MODE_HEAT, target_temperature_low = 20, target_temperature_high = 25 })
  h.clock.run(100)
  state = h.proxy:last("EXTRAS_STATE_CHANGED")
  T.check("no swing_mode is Off", state and state.XML:find('value="Off"', 1, true) ~= nil, state)
  h.proxy:send("THERMOSTAT_EXTRA_swingMode", { value = "Both" })
  h.clock.run(100)
  T.eq("an Extras choice", h.body(), { has_swing_mode = true, swing_mode = Swing.CLIMATE_SWING_BOTH })
  local fields = h.proxy:last("PRESET_FIELDS_CHANGED")
  T.check("a swing preset field", fields and fields.XML:find('id="swing"', 1, true) ~= nil, fields)
  h.done()
end)

test("a water heater: Off and Heat, its mode on Extras, water_heater_command bodies", function()
  local h = load(waterHeaterEntity(), {
    mode = Mode.CLIMATE_MODE_HEAT,
    custom_preset = "Heat Pump",
    current_temperature = 48,
    target_temperature = 50,
  })
  T.eq("Off and Heat", h.proxy:last("ALLOWED_HVAC_MODES_CHANGED").MODES, "Off,Heat")
  T.eq("single setpoint", h.proxy.caps.HAS_SINGLE_SETPOINT, "true")
  T.eq("no presets", h.proxy.caps.CAN_PRESET, "false")
  local setup = h.proxy:last("EXTRAS_SETUP_CHANGED")
  T.check("an Operating Mode list", setup and setup.XML:find('label="Operating Mode"', 1, true) ~= nil, setup)
  T.check("without Off", setup and setup.XML:find('value="Off"', 1, true) == nil, setup)
  local state = h.proxy:last("EXTRAS_STATE_CHANGED")
  T.check("its mode shown", state and state.XML:find('value="Heat Pump"', 1, true) ~= nil, state)

  h.proxy:send("SET_MODE_HVAC", { MODE = "Off" })
  h.clock.run(100)
  local body, command = h.body()
  T.eq("Off", body, { has_fields = HasField.WATER_HEATER_COMMAND_HAS_MODE, mode = WaterHeater.WATER_HEATER_MODE_OFF })
  T.eq("on water_heater_command", command, "water_heater_command")
  h.push({ custom_preset = "Off", current_temperature = 48, target_temperature = 50 })
  h.clock.run(100)
  h.proxy:send("SET_MODE_HVAC", { MODE = "Heat" })
  h.clock.run(100)
  T.eq(
    "Heat turns on in the mode it last ran in",
    h.body(),
    { has_fields = HasField.WATER_HEATER_COMMAND_HAS_MODE, mode = WaterHeater.WATER_HEATER_MODE_HEAT_PUMP }
  )
  h.proxy:setpoint("SINGLE", 131)
  h.clock.run(100)
  body = h.body()
  T.eq("a setpoint", body.has_fields, HasField.WATER_HEATER_COMMAND_HAS_TARGET_TEMPERATURE)
  T.check("in Celsius", math.abs(body.target_temperature - 55) < 1e-9, body.target_temperature)
  h.proxy:send("THERMOSTAT_EXTRA_waterHeaterMode", { value = "Eco Mode" })
  h.clock.run(100)
  T.eq(
    "an Extras mode",
    h.body(),
    { has_fields = HasField.WATER_HEATER_COMMAND_HAS_MODE, mode = WaterHeater.WATER_HEATER_MODE_ECO }
  )
  T.eq("no error", h.errors, {})
  h.done()

  h = load(waterHeaterEntity(), { custom_preset = "Off", target_temperature = 50 })
  h.proxy:send("SET_MODE_HVAC", { MODE = "Heat" })
  h.clock.run(100)
  T.eq(
    "with no last mode, Heat turns on in its first",
    h.body(),
    { has_fields = HasField.WATER_HEATER_COMMAND_HAS_MODE, mode = WaterHeater.WATER_HEATER_MODE_ECO }
  )
  h.done()
end)

test("a remote sensor's reading goes to the Remote Temperature Service, and back to the device's own", function()
  local h = load(dualEntity(), {
    mode = Mode.CLIMATE_MODE_HEAT,
    current_temperature = 21,
    target_temperature_low = 20,
    target_temperature_high = 25,
  }, { ["Remote Temperature Service"] = "set_remote_temp", ["Internal Temperature Service"] = "use_internal" })
  ReceivedFromProxy(ESPHOME, "UPDATE_USER_SERVICES", { service_names = SerializeSafe({ "set_remote_temp" }) })
  h.clock.run(100)
  T.eq("the remote sensor binding is the first dynamic one", h.errors, {})
  h.proxy:send("SET_REMOTE_SENSOR", { IN_USE = "true" })
  ReceivedFromProxy(10, "VALUE_CHANGED", { CELSIUS = "19.5" })
  h.clock.run(1000)
  local call
  for _, s in ipairs(h.sent) do
    if s.cmd == "SET_REMOTE_TEMPERATURE" and s.params.temperature then
      call = s.params
    end
  end
  T.eq("the reading goes to the service", call, { service_name = "set_remote_temp", temperature = "19.5" })
  T.eq("and is shown", h.proxy:last("TEMPERATURE_CHANGED").TEMPERATURE, "67")
  h.proxy:send("SET_REMOTE_SENSOR", { IN_USE = "false" })
  h.clock.run(1000)
  local last = h.sent[#h.sent]
  T.eq("not in use, the Internal Temperature Service is called", last.params, { service_name = "use_internal" })
  h.done()
end)

test("a lost ESPHome connection is told, and a refresh on rebinding", function()
  local h = load(dualEntity(), { mode = Mode.CLIMATE_MODE_HEAT, target_temperature_low = 20 })
  ReceivedFromProxy(ESPHOME, "UPDATE_DISCONNECT", {})
  h.clock.run(100)
  T.eq("disconnect: not connected", h.proxy.connected, false)
  T.eq("the status says so", h.status, "Disconnected")
  h.push()
  h.clock.run(100)
  T.eq("the next state connects", h.proxy.connected, true)
  OBC[ESPHOME](ESPHOME, "ESPHOME_CLIMATE", false)
  h.clock.run(100)
  T.eq("unbound: not connected", h.proxy.connected, false)
  local before = #h.sent
  OBC[ESPHOME](ESPHOME, "ESPHOME_CLIMATE", true)
  T.eq("bound: the state is asked for", h.sent[before + 1] and h.sent[before + 1].cmd, "REFRESH_STATE")
  h.clock.run(200)
  T.eq("and connects", h.proxy.connected, true)
  h.done()
end)

test("another entity bound does not show what the last one read", function()
  local h = load(singleEntity(), { mode = Mode.CLIMATE_MODE_HEAT, current_temperature = 21, target_temperature = 20 })
  T.truthy("the first one's temperature shows", h.proxy:last("TEMPERATURE_CHANGED"))
  OBC[ESPHOME](ESPHOME, "ESPHOME_CLIMATE", false)
  h.clock.run(100)
  h.state = { mode = Mode.CLIMATE_MODE_HEAT, current_temperature = NAN, target_temperature = 18 }
  h.proxy:mark()
  OBC[ESPHOME](ESPHOME, "ESPHOME_CLIMATE", true)
  h.clock.run(200)
  T.eq("the next one connects", h.proxy.connected, true)
  T.eq("with no temperature until it gives one", h.proxy:told("TEMPERATURE_CHANGED"), {})
  h.done()
end)

test("Show Only in This Room keeps the thermostat to its room", function()
  local h = load(singleEntity(), { mode = Mode.CLIMATE_MODE_HEAT, current_temperature = 21, target_temperature = 20 })
  local kept = 0
  local keep = KeepOnlyInThisRoom
  KeepOnlyInThisRoom = function()
    kept = kept + 1
  end
  EC.Show_Only_in_This_Room()
  KeepOnlyInThisRoom = keep
  T.eq("it runs once", kept, 1)
  h.done()
end)

T.finish()
