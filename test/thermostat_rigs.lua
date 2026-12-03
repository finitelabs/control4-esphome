--- The esphome_climate conformance rigs: the driver as it ships, behind a fake of the ESPHome connection alone.
--- Each rig is one kind of ESPHome entity: a two-point climate, a single-target climate and a water heater. The
--- fake takes each ENTITY_COMMAND body as ESPHome does and answers with a report of its whole state, as the
--- main driver relays one.

local bit = require("bit")
local Rig = require("thermostat_rig")
local Schema = require("esphome.proto_schema")

local ROOT = (debug.getinfo(1, "S").source:match("^@(.*)/") or ".") .. "/.."
local ESPHOME = 5002
-- ESPHome answers each command with a report of its own, seen within 250 ms.
local ANSWER_MS = 50

local Mode = Schema.Enum.ClimateMode
local Fan = Schema.Enum.ClimateFanMode
local Swing = Schema.Enum.ClimateSwingMode
local WaterHeater = Schema.Enum.WaterHeaterMode
local HasField = Schema.Enum.WaterHeaterCommandHasField

local MODE_NAMES = {
  [Mode.CLIMATE_MODE_OFF] = "Off",
  [Mode.CLIMATE_MODE_HEAT] = "Heat",
  [Mode.CLIMATE_MODE_COOL] = "Cool",
  [Mode.CLIMATE_MODE_HEAT_COOL] = "Auto",
  [Mode.CLIMATE_MODE_AUTO] = "Auto",
  [Mode.CLIMATE_MODE_FAN_ONLY] = "Fan Only",
  [Mode.CLIMATE_MODE_DRY] = "Dry",
}
local MODES = {
  Off = Mode.CLIMATE_MODE_OFF,
  Heat = Mode.CLIMATE_MODE_HEAT,
  Cool = Mode.CLIMATE_MODE_COOL,
  Auto = Mode.CLIMATE_MODE_HEAT_COOL,
  ["Fan Only"] = Mode.CLIMATE_MODE_FAN_ONLY,
  Dry = Mode.CLIMATE_MODE_DRY,
}
local FAN_NAMES = {
  [Fan.CLIMATE_FAN_ON] = "On",
  [Fan.CLIMATE_FAN_OFF] = "Off",
  [Fan.CLIMATE_FAN_AUTO] = "Auto",
  [Fan.CLIMATE_FAN_LOW] = "Low",
  [Fan.CLIMATE_FAN_MEDIUM] = "Medium",
  [Fan.CLIMATE_FAN_HIGH] = "High",
}
local FANS = {}
for value, name in pairs(FAN_NAMES) do
  FANS[name] = value
end
local WATER_HEATER_NAMES = {
  [WaterHeater.WATER_HEATER_MODE_OFF] = "Off",
  [WaterHeater.WATER_HEATER_MODE_ECO] = "Eco Mode",
  [WaterHeater.WATER_HEATER_MODE_HEAT_PUMP] = "Heat Pump",
}

--- A two-point heat pump with humidity, swing and a custom fan mode.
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
      Mode.CLIMATE_MODE_FAN_ONLY,
      Mode.CLIMATE_MODE_DRY,
    },
    supported_fan_modes = { Fan.CLIMATE_FAN_AUTO, Fan.CLIMATE_FAN_LOW, Fan.CLIMATE_FAN_HIGH },
    supported_custom_fan_modes = { "Turbo" },
    supported_swing_modes = { Swing.CLIMATE_SWING_OFF, Swing.CLIMATE_SWING_VERTICAL },
    supports_two_point_target_temperature = true,
    supports_current_temperature = true,
    supports_action = true,
    supports_current_humidity = true,
    supports_target_humidity = true,
    visual_min_temperature = 10,
    visual_max_temperature = 32,
    visual_target_temperature_step = 0.5,
    visual_current_temperature_step = 0.1,
  }
end

--- A single-target mini-split that reports no action.
--- @return table<string, any>
local function singleEntity()
  return {
    key = 2,
    name = "Mini Split",
    supported_modes = {
      Mode.CLIMATE_MODE_OFF,
      Mode.CLIMATE_MODE_HEAT,
      Mode.CLIMATE_MODE_COOL,
      Mode.CLIMATE_MODE_AUTO,
    },
    supported_fan_modes = {
      Fan.CLIMATE_FAN_AUTO,
      Fan.CLIMATE_FAN_LOW,
      Fan.CLIMATE_FAN_MEDIUM,
      Fan.CLIMATE_FAN_HIGH,
    },
    supports_two_point_target_temperature = false,
    supports_current_temperature = true,
    visual_min_temperature = 16,
    visual_max_temperature = 31,
    visual_target_temperature_step = 0.5,
  }
end

--- A heat pump water heater, as the entity glue relays one: in climate shape, its mode in custom_preset.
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

--- A fake ESPHome entity behind the driver's ESPHome connection.
--- @param h ThermostatRigHarness
--- @param entity table<string, any>
--- @param state ThermostatRigState
--- @return ThermostatRigDevice
local function device(h, entity, state)
  local waterHeater = entity.is_water_heater == true
  local s = {
    current_temperature = state.temperature or 21,
    mode = waterHeater and WaterHeater.WATER_HEATER_MODE_ECO or MODES[state.hvacMode or "Heat"],
    target_temperature = state.single or (waterHeater and 50 or 22),
    target_temperature_low = state.heat or 20,
    target_temperature_high = state.cool or 25,
    fan_mode = Fan.CLIMATE_FAN_AUTO,
    custom_fan_mode = "",
    swing_mode = Swing.CLIMATE_SWING_OFF,
    current_humidity = 45,
    target_humidity = 40,
  }
  local connected = true

  --- The state as the main driver relays it: zeros left off, as protobuf does.
  local function wire()
    local out = { current_temperature = s.current_temperature }
    if waterHeater then
      out.mode = s.mode ~= WaterHeater.WATER_HEATER_MODE_OFF and Mode.CLIMATE_MODE_HEAT or nil
      out.custom_preset = WATER_HEATER_NAMES[s.mode]
      out.target_temperature = s.target_temperature
      return out
    end
    out.mode = s.mode ~= 0 and s.mode or nil
    if entity.supports_two_point_target_temperature then
      out.target_temperature_low = s.target_temperature_low
      out.target_temperature_high = s.target_temperature_high
      out.current_humidity = s.current_humidity
      out.target_humidity = s.target_humidity
      out.action = s.mode == Mode.CLIMATE_MODE_OFF and nil or 4 -- IDLE
    else
      out.target_temperature = s.target_temperature
    end
    if s.custom_fan_mode ~= "" then
      out.custom_fan_mode = s.custom_fan_mode
    else
      out.fan_mode = s.fan_mode ~= 0 and s.fan_mode or nil
    end
    out.swing_mode = s.swing_mode ~= 0 and s.swing_mode or nil
    return out
  end

  local function report()
    if connected then
      ReceivedFromProxy(ESPHOME, "UPDATE_STATE", { entity = SerializeSafe(entity), state = SerializeSafe(wire()) })
    end
  end

  --- @param body table<string, any>
  --- @param command string|nil
  local function take(body, command)
    if command == "water_heater_command" then
      local has = tonumber(body.has_fields) or 0
      if bit.band(has, HasField.WATER_HEATER_COMMAND_HAS_MODE) ~= 0 then
        s.mode = body.mode
      end
      if bit.band(has, HasField.WATER_HEATER_COMMAND_HAS_TARGET_TEMPERATURE) ~= 0 then
        s.target_temperature = body.target_temperature
      end
    else
      for _, f in ipairs({
        "mode",
        "target_temperature",
        "target_temperature_low",
        "target_temperature_high",
        "swing_mode",
        "target_humidity",
      }) do
        if body["has_" .. f] then
          s[f] = body[f]
        end
      end
      if body.has_fan_mode then
        s.fan_mode, s.custom_fan_mode = body.fan_mode, ""
      end
      if body.has_custom_fan_mode then
        s.custom_fan_mode = body.custom_fan_mode
      end
    end
    h.clock.at(ANSWER_MS, report)
  end

  local prior = C4.SendToProxy
  C4.SendToProxy = function(self, id, cmd, params, ...)
    if tonumber(id) == ESPHOME then
      if not connected then
        return
      end
      if cmd == "ENTITY_COMMAND" then
        take(DeserializeSafe(params.body), params.command)
      elseif cmd == "REFRESH_STATE" then
        h.clock.at(ANSWER_MS, report)
      end
      return
    end
    return prior(self, id, cmd, params, ...)
  end

  --- @type ThermostatRigDevice
  local fake = {}

  function fake.state()
    --- @type ThermostatRigState
    local out = { temperature = s.current_temperature }
    if waterHeater then
      out.hvacMode = s.mode == WaterHeater.WATER_HEATER_MODE_OFF and "Off" or "Heat"
      out.single = s.target_temperature
      return out
    end
    out.hvacMode = MODE_NAMES[s.mode]
    out.fanMode = s.custom_fan_mode ~= "" and s.custom_fan_mode or FAN_NAMES[s.fan_mode]
    if entity.supports_two_point_target_temperature then
      out.heat, out.cool = s.target_temperature_low, s.target_temperature_high
    else
      out.single = s.target_temperature
    end
    return out
  end

  function fake.set(change)
    if change.temperature then
      s.current_temperature = change.temperature
    end
    if change.hvacMode then
      if waterHeater then
        s.mode = change.hvacMode == "Off" and WaterHeater.WATER_HEATER_MODE_OFF or WaterHeater.WATER_HEATER_MODE_ECO
      else
        s.mode = MODES[change.hvacMode]
      end
    end
    if change.fanMode then
      if FANS[change.fanMode] then
        s.fan_mode, s.custom_fan_mode = FANS[change.fanMode], ""
      else
        s.custom_fan_mode = change.fanMode
      end
    end
    s.target_temperature = change.single or s.target_temperature
    s.target_temperature_low = change.heat or s.target_temperature_low
    s.target_temperature_high = change.cool or s.target_temperature_high
    h.clock.at(ANSWER_MS, report)
  end

  function fake.drop()
    connected = false
    ReceivedFromProxy(ESPHOME, "UPDATE_DISCONNECT", {})
  end

  function fake.back()
    connected = true
    h.clock.at(ANSWER_MS, report)
  end

  return fake
end

--- A rig for one entity. OnDriverInit is not called: its --#ifdef DRIVERCENTRAL arms are plain comments in
--- unpreprocessed source, so both would run and need the cloud client. The rig leaves gInitialized as
--- OnDriverInit would, as the repo's other driver harnesses do.
--- @param name string
--- @param entity fun(): table<string, any>
--- @return ThermostatRig
local function rig(name, entity)
  --- @type ThermostatRig
  local r = { name = name, settleMs = 1000 }
  function r.load(h, state)
    local fake = device(h, entity(), state or {})
    gInitialized = false
    dofile(ROOT .. "/drivers/esphome_climate/driver.lua")
    ShimLateInit()
    return fake
  end
  return r
end

return {
  version = Rig.VERSION,
  rigs = {
    esphome_climate = {
      rig("a two-point climate", dualEntity),
      rig("a single-target climate", singleEntity),
      rig("a water heater", waterHeaterEntity),
    },
  },
}
