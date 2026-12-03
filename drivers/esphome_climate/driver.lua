require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
--#ifndef DRIVERCENTRAL
local mainDriverCatchup = require("esphome.main_driver_catchup")
--#endif

JSON = require("JSON")
local ESPHomeProtoSchema = require("esphome.proto_schema")

local log = require("lib.logging")
--#ifdef DRIVERCENTRAL
local updateSettings = require("lib.update-settings")
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local diagnostics = require("lib.diagnostics")
--#endif
local values = require("lib.values")
local constants = require("constants")
local bindings = require("lib.bindings")
local persist = require("lib.persist")
local Thermostat = require("lib.thermostat")

local ESPHOME_BINDING = 5002

local SELECT_OPTION = constants.SELECT_OPTION
local NONE_OPTION = "None"
local REMOTE_BINDING_NAMESPACE = "remote_sensor"
local REMOTE_BINDING_KEY = "temperature"
-- The first dynamic CONTROL binding, which the remote sensor's has always been.
local REMOTE_BINDING = 10
-- Devices drop a remote reading that is not refreshed; Midea follow-me lapses within minutes.
local REMOTE_RESEND_S = 60
-- A sensor sends no offline signal, so a reading older than the Remote Temperature Timeout is taken as one gone
-- quiet. "Disabled" keeps a reading for a year.
local REMOTE_TIMEOUT_S = {
  ["Disabled"] = 365 * 24 * 60 * 60,
  ["5 Minutes"] = 5 * 60,
  ["10 Minutes"] = 10 * 60,
  ["30 Minutes"] = 30 * 60,
  ["1 Hour"] = 60 * 60,
  ["1.5 Hours"] = 90 * 60,
  ["2 Hours"] = 120 * 60,
}
local DEFAULT_REMOTE_TIMEOUT = "30 Minutes"
local LAST_WATER_HEATER_MODE_KEY = "LastWaterHeaterMode"

-- The setpoint range a device that reports none is given, Celsius.
local DEFAULT_RANGE = { min = 0, max = 120 }

local ClimateMode = ESPHomeProtoSchema.Enum.ClimateMode
local ClimateAction = ESPHomeProtoSchema.Enum.ClimateAction
local ClimateFanMode = ESPHomeProtoSchema.Enum.ClimateFanMode
local ClimateSwingMode = ESPHomeProtoSchema.Enum.ClimateSwingMode
local WaterHeaterMode = ESPHomeProtoSchema.Enum.WaterHeaterMode
local WaterHeaterHasField = ESPHomeProtoSchema.Enum.WaterHeaterCommandHasField

--- The entity the device last reported; nil while it is not connected.
--- @type table<string, any>|nil
local ENTITY
local USER_SERVICES_DISCOVERED = false

--- Update the Driver Status property.
--- @param status string
local function updateStatus(status)
  log:trace("updateStatus(%s)", status)
  UpdateProperty("Driver Status", status)
end

--- Read a numeric state field, treating a missing one as zero when the entity reports that field. Protobuf
--- leaves a zero off the wire, so missing here means zero (OFF, for the enums), not unchanged. A present but
--- non-finite reading is not missing, so it returns nil rather than zero.
--- @param state table<string, any> The decoded state.
--- @param name string The field name.
--- @param reported boolean|nil Whether the entity reports this field.
--- @return number|nil value
local function stateNumber(state, name, reported)
  local raw = Select(state, name)
  if raw == nil and reported then
    return 0
  end
  return tofinite(raw)
end

--- ESPHome ClimateMode -> HVAC mode.
local CLIMATE_MODE_TO_C4 = {
  [ClimateMode.CLIMATE_MODE_OFF] = "Off",
  [ClimateMode.CLIMATE_MODE_HEAT] = "Heat",
  [ClimateMode.CLIMATE_MODE_COOL] = "Cool",
  [ClimateMode.CLIMATE_MODE_HEAT_COOL] = "Auto",
  [ClimateMode.CLIMATE_MODE_AUTO] = "Auto",
  [ClimateMode.CLIMATE_MODE_FAN_ONLY] = "Fan Only",
  [ClimateMode.CLIMATE_MODE_DRY] = "Dry",
}

--- HVAC mode -> ESPHome ClimateMode; Auto is the entity's own (getAutoMode).
local C4_TO_CLIMATE_MODE = TableReverse(CLIMATE_MODE_TO_C4)
C4_TO_CLIMATE_MODE["Auto"] = nil

--- ESPHome ClimateAction -> HVAC state. Defrost is a heating-cycle sub-state the proxy has no state for.
local CLIMATE_ACTION_TO_C4 = {
  [ClimateAction.CLIMATE_ACTION_OFF] = "Off",
  [ClimateAction.CLIMATE_ACTION_HEATING] = "Heating",
  [ClimateAction.CLIMATE_ACTION_COOLING] = "Cooling",
  [ClimateAction.CLIMATE_ACTION_IDLE] = "Idle",
  [ClimateAction.CLIMATE_ACTION_DRYING] = "Drying",
  [ClimateAction.CLIMATE_ACTION_FAN] = "Fan Only",
  [ClimateAction.CLIMATE_ACTION_DEFROSTING] = "Heating",
}

--- ESPHome ClimateMode -> HVAC state, for a unit that does not report its action.
local CLIMATE_MODE_TO_C4_STATE = {
  [ClimateMode.CLIMATE_MODE_OFF] = "Off",
  [ClimateMode.CLIMATE_MODE_HEAT] = "Heating",
  [ClimateMode.CLIMATE_MODE_COOL] = "Cooling",
  [ClimateMode.CLIMATE_MODE_HEAT_COOL] = "Idle",
  [ClimateMode.CLIMATE_MODE_AUTO] = "Idle",
  [ClimateMode.CLIMATE_MODE_FAN_ONLY] = "Fan Only",
  [ClimateMode.CLIMATE_MODE_DRY] = "Drying",
}

--- ESPHome ClimateFanMode -> fan mode.
local CLIMATE_FAN_MODE_TO_C4 = {
  [ClimateFanMode.CLIMATE_FAN_ON] = "On",
  [ClimateFanMode.CLIMATE_FAN_OFF] = "Off",
  [ClimateFanMode.CLIMATE_FAN_AUTO] = "Auto",
  [ClimateFanMode.CLIMATE_FAN_LOW] = "Low",
  [ClimateFanMode.CLIMATE_FAN_MEDIUM] = "Medium",
  [ClimateFanMode.CLIMATE_FAN_HIGH] = "High",
  [ClimateFanMode.CLIMATE_FAN_MIDDLE] = "Middle",
  [ClimateFanMode.CLIMATE_FAN_FOCUS] = "Focus",
  [ClimateFanMode.CLIMATE_FAN_DIFFUSE] = "Diffuse",
  [ClimateFanMode.CLIMATE_FAN_QUIET] = "Quiet",
}

--- Fan mode -> ESPHome ClimateFanMode; any other name is a custom fan mode.
local C4_TO_CLIMATE_FAN_MODE = TableReverse(CLIMATE_FAN_MODE_TO_C4)

--- ESPHome ClimateSwingMode -> swing name. thermostatV2 has no swing, so it rides on Extras and presets.
local CLIMATE_SWING_MODE_TO_C4 = {
  [ClimateSwingMode.CLIMATE_SWING_OFF] = "Off",
  [ClimateSwingMode.CLIMATE_SWING_BOTH] = "Both",
  [ClimateSwingMode.CLIMATE_SWING_VERTICAL] = "Vertical",
  [ClimateSwingMode.CLIMATE_SWING_HORIZONTAL] = "Horizontal",
}

--- Swing name -> ESPHome ClimateSwingMode.
local C4_TO_CLIMATE_SWING_MODE = TableReverse(CLIMATE_SWING_MODE_TO_C4)

--- The Extras object and preset field for swing.
local SWING_EXTRA_ID = "swingMode"
local SWING_FIELD_ID = "swing"
--- The Extras object for a water heater's operating mode.
local WATER_HEATER_EXTRA_ID = "waterHeaterMode"

--- Water heater mode name -> ESPHome WaterHeaterMode. The entity glue reports the mode by this name.
local C4_TO_WATER_HEATER_MODE = {
  ["Off"] = WaterHeaterMode.WATER_HEATER_MODE_OFF,
  ["Eco Mode"] = WaterHeaterMode.WATER_HEATER_MODE_ECO,
  ["Electric"] = WaterHeaterMode.WATER_HEATER_MODE_ELECTRIC,
  ["Performance"] = WaterHeaterMode.WATER_HEATER_MODE_PERFORMANCE,
  ["High Demand"] = WaterHeaterMode.WATER_HEATER_MODE_HIGH_DEMAND,
  ["Heat Pump"] = WaterHeaterMode.WATER_HEATER_MODE_HEAT_PUMP,
  ["Gas"] = WaterHeaterMode.WATER_HEATER_MODE_GAS,
}

--- ESPHome WaterHeaterMode -> water heater mode name.
local WATER_HEATER_MODE_TO_C4 = TableReverse(C4_TO_WATER_HEATER_MODE)

--- The names of a list's values, in the list's order, each once.
--- @param list any[]|nil
--- @param lookup table<any, string>
--- @return string[]
local function mapped(list, lookup)
  local out, seen = {}, {}
  for _, raw in ipairs(list or {}) do
    local name = lookup[raw]
    if name ~= nil and not seen[name] then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  return out
end

--- @param list any[]|nil
--- @param value any
--- @return boolean
local function listHas(list, value)
  for _, item in ipairs(list or {}) do
    if item == value then
      return true
    end
  end
  return false
end

--- The ESPHome mode for Auto: HEAT_COOL (the user's setpoints) before AUTO (the device's own).
--- @param entity table<string, any>
--- @return integer|nil
local function getAutoMode(entity)
  if listHas(entity.supported_modes, ClimateMode.CLIMATE_MODE_HEAT_COOL) then
    return ClimateMode.CLIMATE_MODE_HEAT_COOL
  end
  if listHas(entity.supported_modes, ClimateMode.CLIMATE_MODE_AUTO) then
    return ClimateMode.CLIMATE_MODE_AUTO
  end
  return nil
end

--- The swing names a climate entity offers, or none when it offers no choice: a lone "Off" is not one.
--- @param entity table<string, any>
--- @return string[]
local function swingNames(entity)
  if entity.is_water_heater then
    return {}
  end
  local names = mapped(entity.supported_swing_modes, CLIMATE_SWING_MODE_TO_C4)
  return #names > 1 and names or {}
end

--- A water heater's operating modes other than Off.
--- @param entity table<string, any>
--- @return string[]
local function waterHeaterModeNames(entity)
  local out = {}
  for _, name in ipairs(mapped(entity.supported_modes, WATER_HEATER_MODE_TO_C4)) do
    if name ~= "Off" then
      out[#out + 1] = name
    end
  end
  return out
end

--- Whether a Remote Temperature Service is chosen.
--- @return boolean
local function remoteChosen()
  local service = Properties["Remote Temperature Service"]
  return not IsEmpty(service) and service ~= SELECT_OPTION
end

--- What this entity can do.
--- @param entity table<string, any>
--- @return ThermostatDevice
local function deviceOf(entity)
  local waterHeater = entity.is_water_heater == true
  local min = tofinite(entity.visual_min_temperature or entity.min_temperature)
  local max = tofinite(entity.visual_max_temperature or entity.max_temperature)
  local range = DEFAULT_RANGE
  if min ~= nil and max ~= nil and min < max then
    range = { min = min, max = max }
  end
  local single = waterHeater or not entity.supports_two_point_target_temperature
  --- @type ThermostatDevice
  local d = {
    setpoints = single and "single" or "dual",
    ranges = single and { single = range } or { heat = range, cool = range },
  }
  local step = tofinite(entity.visual_target_temperature_step or entity.target_temperature_step)
  if step ~= nil and step > 0 then
    d.step = step
  end
  local temperatureStep = tofinite(entity.visual_current_temperature_step)
  if temperatureStep ~= nil and temperatureStep > 0 then
    d.temperatureStep = temperatureStep
  end
  if remoteChosen() then
    local timeout = REMOTE_TIMEOUT_S[Properties["Remote Temperature Timeout"]]
      or REMOTE_TIMEOUT_S[DEFAULT_REMOTE_TIMEOUT]
    d.remote = { timeoutS = timeout, resendS = REMOTE_RESEND_S }
  end
  if waterHeater then
    d.hvacModes = { "Off", "Heat" }
    d.presets = false
    d.schedule = false
    local names = waterHeaterModeNames(entity)
    if #names > 0 then
      d.extras = {
        {
          label = "Operating Mode",
          objects = { { type = "list", id = WATER_HEATER_EXTRA_ID, label = "Mode", items = names } },
        },
      }
    end
    return d
  end
  d.hvacModes = mapped(entity.supported_modes, CLIMATE_MODE_TO_C4)
  local fanModes = mapped(entity.supported_fan_modes, CLIMATE_FAN_MODE_TO_C4)
  for _, custom in ipairs(entity.supported_custom_fan_modes or {}) do
    if not listHas(fanModes, custom) then
      fanModes[#fanModes + 1] = custom
    end
  end
  d.fanModes = fanModes
  if entity.supports_current_humidity or entity.supports_target_humidity then
    d.humidity = {
      current = entity.supports_current_humidity == true,
      setpoints = entity.supports_target_humidity and "humidify" or nil,
    }
  end
  local swing = swingNames(entity)
  if #swing > 0 then
    d.presetFields = { { id = SWING_FIELD_ID, label = "Swing", items = swing } }
    d.extras = {
      { label = "Swing", objects = { { type = "list", id = SWING_EXTRA_ID, label = "Swing", items = swing } } },
    }
  end
  return d
end

--- The last unmapped mode and action warned about. State pushes repeat every few seconds, so each is warned
--- once per value.
local warnedMode = nil
local warnedAction = nil

--- One device state, from the entity and its state.
--- @param entity table<string, any>
--- @param state table<string, any>
--- @return ThermostatReport
local function reportOf(entity, state)
  --- @type ThermostatReport
  local r = { kind = "push" }
  -- ESPHome reports NaN for a float not yet supplied, so readings go through stateNumber.
  r.temperature = stateNumber(state, "current_temperature", entity.supports_current_temperature)

  local mode = tointeger(stateNumber(state, "mode", true))
  if mode ~= nil then
    r.hvacMode = CLIMATE_MODE_TO_C4[mode]
    if r.hvacMode == nil and warnedMode ~= mode then
      warnedMode = mode
      log:warn("Unmapped ESPHome climate mode %s; HVAC mode not updated", mode)
    end
  end
  local action = tointeger(stateNumber(state, "action", entity.supports_action))
  if action ~= nil then
    r.hvacState = CLIMATE_ACTION_TO_C4[action]
    if r.hvacState == nil and warnedAction ~= action then
      warnedAction = action
      log:warn("Unmapped ESPHome climate action %s; HVAC state not updated", action)
    end
  elseif mode ~= nil then
    r.hvacState = CLIMATE_MODE_TO_C4_STATE[mode]
  end

  if entity.is_water_heater or not entity.supports_two_point_target_temperature then
    r.single = tofinite(Select(state, "target_temperature"))
  else
    r.heat = tofinite(Select(state, "target_temperature_low"))
    r.cool = tofinite(Select(state, "target_temperature_high"))
  end

  if entity.is_water_heater then
    -- The entity glue carries the operating mode as custom_preset.
    local preset = Select(state, "custom_preset")
    if listHas(waterHeaterModeNames(entity), preset) then
      r.extras = { [WATER_HEATER_EXTRA_ID] = preset }
      local mode = C4_TO_WATER_HEATER_MODE[preset]
      if persist:get(LAST_WATER_HEATER_MODE_KEY) ~= mode then
        persist:set(LAST_WATER_HEATER_MODE_KEY, mode)
      end
    end
    return r
  end

  -- ESPHome also leaves fan_mode off when the unit has none set, so a missing one is read as On only where On is
  -- one of the unit's fan modes.
  local custom = Select(state, "custom_fan_mode")
  if custom ~= nil and custom ~= "" then
    r.fanMode = custom
  else
    local fanOn = ClimateFanMode.CLIMATE_FAN_ON
    local fan = tointeger(stateNumber(state, "fan_mode", listHas(entity.supported_fan_modes, fanOn)))
    r.fanMode = fan ~= nil and CLIMATE_FAN_MODE_TO_C4[fan] or nil
  end

  if #swingNames(entity) > 0 then
    -- Absent means OFF: protobuf drops zero values.
    local swing = CLIMATE_SWING_MODE_TO_C4[tointeger(Select(state, "swing_mode")) or ClimateSwingMode.CLIMATE_SWING_OFF]
    if swing ~= nil then
      r.extras = { [SWING_EXTRA_ID] = swing }
      r.fields = { [SWING_FIELD_ID] = swing }
    end
  end

  r.humidity = stateNumber(state, "current_humidity", entity.supports_current_humidity)
  if entity.supports_target_humidity then
    r.humidify = stateNumber(state, "target_humidity", true)
  end
  return r
end

--- Put an ENTITY_COMMAND on the ESPHome connection.
--- @param body table<string, any>
--- @param command string|nil The RPC method. Default climate_command.
local function sendEntityCommand(body, command)
  log:trace("sendEntityCommand(%s, %s)", body, command)
  local params = { body = SerializeSafe(body) }
  if command then
    params.command = command
  end
  SendToProxy(ESPHOME_BINDING, "ENTITY_COMMAND", params)
end

--- The mode a water heater turns on in: the last it ran in, else its first other than Off.
--- @param entity table<string, any>
--- @return integer|nil
local function waterHeaterOnMode(entity)
  local last = persist:get(LAST_WATER_HEATER_MODE_KEY)
  if type(last) == "number" and listHas(entity.supported_modes, last) then
    return last
  end
  for _, m in ipairs(entity.supported_modes or {}) do
    if m ~= WaterHeaterMode.WATER_HEATER_MODE_OFF then
      return m
    end
  end
  return nil
end

--- Call an ESPHome user service with a remote reading, or with none.
--- @param service string
--- @param celsius number|nil
local function callTemperatureService(service, celsius)
  log:trace("callTemperatureService(%s, %s)", service, celsius)
  local params = { service_name = service }
  if celsius ~= nil then
    params.temperature = tostring(celsius)
  end
  SendToProxy(ESPHOME_BINDING, "SET_REMOTE_TEMPERATURE", params)
end

--- Hand the device back its own sensor through the Internal Temperature Service, when one is chosen.
local function revertToInternalTemperature()
  local service = Properties["Internal Temperature Service"]
  if IsEmpty(service) or service == NONE_OPTION then
    log:info("No internal temperature service configured - device will auto-revert")
    return
  end
  callTemperatureService(service, nil)
end

--- esphome_climate's adapter: its transport is the ESPHome connection on binding 5002.
--- @class ESPHomeClimateAdapter : ThermostatAdapter
local Adapter = {}
Adapter.__index = Adapter

--- @type Thermostat
local thermostat

--- A state command for a climate entity, as one climate_command.
--- @param entity table<string, any>
--- @param cmd ThermostatCommand
--- @return table<string, any>|nil body
local function climateBody(entity, cmd)
  local body = {}
  local sets = cmd.sets
  if sets.hvacMode then
    local mode = cmd.hvacMode == "Auto" and getAutoMode(entity) or C4_TO_CLIMATE_MODE[cmd.hvacMode]
    if mode == nil then
      return nil
    end
    body.has_mode, body.mode = true, mode
  end
  if sets.heat then
    body.has_target_temperature_low, body.target_temperature_low = true, cmd.heat
  end
  if sets.cool then
    body.has_target_temperature_high, body.target_temperature_high = true, cmd.cool
  end
  if sets.single then
    body.has_target_temperature, body.target_temperature = true, cmd.single
  end
  if sets.fanMode then
    local fan = C4_TO_CLIMATE_FAN_MODE[cmd.fanMode]
    if fan ~= nil then
      body.has_fan_mode, body.fan_mode = true, fan
    else
      body.has_custom_fan_mode, body.custom_fan_mode = true, cmd.fanMode
    end
  end
  if sets.humidify then
    body.has_target_humidity, body.target_humidity = true, cmd.humidify
  end
  local swing = cmd.fields and C4_TO_CLIMATE_SWING_MODE[cmd.fields[SWING_FIELD_ID]]
  if swing ~= nil and #swingNames(entity) > 0 then
    body.has_swing_mode, body.swing_mode = true, swing
  end
  return body
end

--- A state command for a water heater, as one water_heater_command.
--- @param entity table<string, any>
--- @param cmd ThermostatCommand
--- @return table<string, any>|nil body
local function waterHeaterBody(entity, cmd)
  local body = { has_fields = 0 }
  if cmd.sets.hvacMode then
    local mode = cmd.hvacMode == "Off" and WaterHeaterMode.WATER_HEATER_MODE_OFF or waterHeaterOnMode(entity)
    if mode == nil then
      return nil
    end
    body.has_fields = body.has_fields + WaterHeaterHasField.WATER_HEATER_COMMAND_HAS_MODE
    body.mode = mode
  end
  if cmd.sets.single then
    body.has_fields = body.has_fields + WaterHeaterHasField.WATER_HEATER_COMMAND_HAS_TARGET_TEMPERATURE
    body.target_temperature = cmd.single
  end
  return body
end

--- Put one command on the ESPHome connection.
--- @param cmd ThermostatCommand
function Adapter:send(cmd)
  local entity = ENTITY
  if entity == nil then
    log:warn("No ESPHome entity to send command %s to", cmd.id)
    thermostat:refused(cmd.id)
    return
  end
  if cmd.kind == "state" then
    if entity.is_water_heater then
      local body = waterHeaterBody(entity, cmd)
      if body == nil then
        thermostat:refused(cmd.id)
        return
      end
      sendEntityCommand(body, "water_heater_command")
    else
      local body = climateBody(entity, cmd)
      if body == nil then
        log:warn("The ESPHome entity has no mode for %s", cmd.hvacMode)
        thermostat:refused(cmd.id)
        return
      end
      sendEntityCommand(body)
    end
  elseif cmd.kind == "extra" then
    local extra = cmd.extra
    if extra.id == SWING_EXTRA_ID and C4_TO_CLIMATE_SWING_MODE[extra.value] ~= nil then
      sendEntityCommand({ has_swing_mode = true, swing_mode = C4_TO_CLIMATE_SWING_MODE[extra.value] })
    elseif extra.id == WATER_HEATER_EXTRA_ID and C4_TO_WATER_HEATER_MODE[extra.value] ~= nil then
      sendEntityCommand({
        has_fields = WaterHeaterHasField.WATER_HEATER_COMMAND_HAS_MODE,
        mode = C4_TO_WATER_HEATER_MODE[extra.value],
      }, "water_heater_command")
    else
      log:warn("Unknown Extras value %s for %s", extra.value, extra.id)
      thermostat:refused(cmd.id)
    end
  elseif cmd.kind == "remote" then
    if cmd.remote.inUse and cmd.remote.celsius ~= nil then
      callTemperatureService(Properties["Remote Temperature Service"], cmd.remote.celsius)
    elseif not cmd.remote.inUse then
      revertToInternalTemperature()
    end
  end
end

--- Ask the device for its whole state.
function Adapter:refresh()
  SendToProxy(ESPHOME_BINDING, "REFRESH_STATE", {}, "NOTIFY")
end

thermostat = Thermostat.new(setmetatable({}, Adapter), {
  api = 1,
  outputs = { temperature = 5010, humidity = 5011 },
  remoteSensor = REMOTE_BINDING,
  setpoints = { "dual", "single" },
  hvacModes = { "Off", "Heat", "Cool", "Auto", "Fan Only", "Dry" },
  hvacStates = { "Off", "Heating", "Cooling", "Idle", "Drying", "Fan Only" },
  fanModes = { "Auto", "On", "Off", "Low", "Medium", "Middle", "High", "Focus", "Diffuse", "Quiet" },
  customFanModes = true,
  humidity = true,
  presets = true,
  schedule = "presets",
  holds = "library",
  extras = true,
})

--- Declare the device again when what it can do changes with a property.
local function redeclare()
  if ENTITY ~= nil then
    thermostat:declare(deviceOf(ENTITY))
  end
end

---------------------------------------------------------------------------
-- The ESPHome connection
---------------------------------------------------------------------------

function RFP.UPDATE_DISCONNECT(idBinding, strCommand, tParams, args)
  log:trace("RFP.UPDATE_DISCONNECT(%s, %s)", idBinding, strCommand)
  if idBinding ~= ESPHOME_BINDING then
    return
  end
  -- The device's firmware can change while it is away, so its next report declares it afresh.
  ENTITY = nil
  USER_SERVICES_DISCOVERED = false
  updateStatus("Disconnected")
  thermostat:lost()
end

function RFP.UPDATE_STATE(idBinding, strCommand, tParams, args)
  log:trace("RFP.UPDATE_STATE(%s, %s, %s, %s)", idBinding, strCommand, tParams, args)
  if idBinding ~= ESPHOME_BINDING then
    log:error("RFP.UPDATE_STATE called with idBinding %s, expected %s", idBinding, ESPHOME_BINDING)
    return
  end
  local entity = DeserializeSafe(Select(tParams, "entity"))
  local state = DeserializeSafe(Select(tParams, "state"))
  if IsEmpty(entity) or IsEmpty(state) then
    log:error("RFP.UPDATE_STATE called with invalid parameters: %s", tParams)
    return
  end
  ENTITY = entity
  updateStatus("Connected")
  thermostat:declare(deviceOf(entity))
  thermostat:report(reportOf(entity, state))
end

OBC[ESPHOME_BINDING] = function(_idBinding, _strClass, isBound)
  ENTITY = nil
  USER_SERVICES_DISCOVERED = false
  if isBound then
    SendToProxy(ESPHOME_BINDING, "REFRESH_STATE", {}, "NOTIFY")
  else
    updateStatus("Disconnected")
    thermostat:lost()
  end
end

---------------------------------------------------------------------------
-- Remote temperature sensor, through ESPHome user services
---------------------------------------------------------------------------

--- Add the Remote Temperature Sensor binding.
local function configureRemoteSensor()
  log:info("Configuring remote temperature sensor")
  local binding = bindings:getOrAddDynamicBinding(
    REMOTE_BINDING_NAMESPACE,
    REMOTE_BINDING_KEY,
    "CONTROL",
    false,
    "Remote Temperature Sensor",
    "TEMPERATURE_VALUE"
  )
  if binding == nil then
    log:error("Failed to create dynamic binding for remote temperature sensor")
  elseif binding.bindingId ~= REMOTE_BINDING then
    log:error("The remote temperature sensor binding is %d, not %d", binding.bindingId, REMOTE_BINDING)
  end
end

--- Remove the Remote Temperature Sensor binding and hand the device back its own sensor.
local function unconfigureRemoteSensor()
  log:info("Unconfiguring remote temperature sensor")
  if ENTITY ~= nil then
    revertToInternalTemperature()
  end
  bindings:deleteBinding(REMOTE_BINDING_NAMESPACE, REMOTE_BINDING_KEY)
end

--- Update a DYNAMIC_LIST property with discovered ESPHome service names.
--- @param propertyName string
--- @param serviceNames string[]
--- @param includeNoneOption boolean List None first, else (Select).
local function updateServiceList(propertyName, serviceNames, includeNoneOption)
  local items = { includeNoneOption and NONE_OPTION or SELECT_OPTION }
  for _, name in ipairs(serviceNames) do
    items[#items + 1] = name
  end
  local current = Properties[propertyName]
  local defaultValue = listHas(items, current) and current or items[1]
  C4:UpdatePropertyList(propertyName, table.concat(items, ","), defaultValue)
end

function RFP.UPDATE_USER_SERVICES(idBinding, strCommand, tParams)
  log:trace("RFP.UPDATE_USER_SERVICES(%s, %s, %s)", idBinding, strCommand, tParams)
  if idBinding ~= ESPHOME_BINDING then
    return
  end
  local serviceNames = DeserializeSafe(Select(tParams, "service_names")) or {}
  log:info("Discovered %d user-defined ESPHome services: %s", #serviceNames, serviceNames)
  USER_SERVICES_DISCOVERED = #serviceNames > 0
  local attrib = USER_SERVICES_DISCOVERED and constants.SHOW_PROPERTY or constants.HIDE_PROPERTY
  C4:SetPropertyAttribs("Remote Temperature Service", attrib)
  C4:SetPropertyAttribs("Internal Temperature Service", attrib)
  if not USER_SERVICES_DISCOVERED then
    C4:SetPropertyAttribs("Remote Temperature Timeout", constants.HIDE_PROPERTY)
  end
  updateServiceList("Remote Temperature Service", serviceNames, false)
  updateServiceList("Internal Temperature Service", serviceNames, true)
  -- UpdatePropertyList resets a service no longer listed to (Select), so the choice is evaluated again.
  OnPropertyChanged("Remote Temperature Service")
end

function OPC.Remote_Temperature_Service(propertyValue)
  log:trace("OPC.Remote_Temperature_Service('%s')", propertyValue)
  if not gInitialized then
    return
  end
  local configured = bindings:getDynamicBinding(REMOTE_BINDING_NAMESPACE, REMOTE_BINDING_KEY) ~= nil
  if remoteChosen() then
    if USER_SERVICES_DISCOVERED then
      C4:SetPropertyAttribs("Remote Temperature Timeout", constants.SHOW_PROPERTY)
    end
    if not configured then
      configureRemoteSensor()
    end
  else
    C4:SetPropertyAttribs("Remote Temperature Timeout", constants.HIDE_PROPERTY)
    if configured then
      unconfigureRemoteSensor()
    end
  end
  redeclare()
end

function OPC.Remote_Temperature_Timeout(propertyValue)
  log:trace("OPC.Remote_Temperature_Timeout('%s')", propertyValue)
  if gInitialized then
    redeclare()
  end
end

function OPC.Internal_Temperature_Service(propertyValue)
  log:trace("OPC.Internal_Temperature_Service('%s')", propertyValue)
  if not gInitialized then
    return
  end
  if propertyValue == NONE_OPTION or IsEmpty(propertyValue) then
    log:info("Internal Temperature Service set to None (device will auto-revert)")
  else
    log:info("Internal Temperature Service set to '%s'", propertyValue)
  end
end

---------------------------------------------------------------------------
-- Driver lifecycle and settings
---------------------------------------------------------------------------

function OnDriverInit()
  --#ifdef DRIVERCENTRAL
  drivercentral:startClient()
  --#else
  C4:AllowExecute(true)
  --#endif
  gInitialized = false
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")
  values:restoreValues()
  bindings:restoreBindings()
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  -- Shown once the device lists its user services.
  C4:SetPropertyAttribs("Remote Temperature Service", constants.HIDE_PROPERTY)
  C4:SetPropertyAttribs("Internal Temperature Service", constants.HIDE_PROPERTY)
  C4:SetPropertyAttribs("Remote Temperature Timeout", constants.HIDE_PROPERTY)
  gInitialized = true
  updateStatus("Disconnected")
  thermostat:start()

  --#ifndef DRIVERCENTRAL
  mainDriverCatchup.schedule()
  --#endif
end

--#ifdef DRIVERCENTRAL
OnDriverLateInit = diagnostics:wrapLateInit(OnDriverLateInit)
--#endif

function OPC.Driver_Status(propertyValue)
  log:trace("OPC.Driver_Status('%s')", propertyValue)
  if not gInitialized then
    UpdateProperty("Driver Status", "Initializing", false)
    return
  end
end

function OPC.Driver_Version(propertyValue)
  log:trace("OPC.Driver_Version('%s')", propertyValue)
  C4:UpdateProperty("Driver Version", C4:GetDriverConfigInfo("version"))
end

--#ifdef DRIVERCENTRAL
function OPC.Automatic_Updates(propertyValue)
  log:trace("OPC.Automatic_Updates('%s')", propertyValue)
  if gInitialized then
    updateSettings:share("Automatic Updates", propertyValue)
  end
end

--- An update setting changed on another item.
function EC.SET_UPDATE_SETTING(params)
  log:trace("EC.SET_UPDATE_SETTING(%s)", params)
  updateSettings:take(params)
end

--- Not logged: the value is the code.
function OPC.Support_Code(propertyValue)
  supportCode:enter(propertyValue)
end

--- Turns Cloud Monitoring on or off.
--- @param propertyValue string
function OPC.Cloud_Monitoring(propertyValue)
  diagnostics:setEnabled(propertyValue == "Enabled")
end

--- Prints a diagnostics report, and sends it while Cloud Monitoring is on.
function EC.DiagnosticsSnapshot()
  diagnostics:dumpSnapshot()
end
--#endif

function OPC.Log_Mode(propertyValue)
  log:trace("OPC.Log_Mode('%s')", propertyValue)
  log:setLogMode(propertyValue)
  CancelTimer("LogMode")
  if not log:isEnabled() then
    UpdateProperty("Log Level", "3 - Info", true)
    return
  end
  log:warn("Log mode '%s' will expire in 3 hours", propertyValue)
  SetTimer("LogMode", 3 * ONE_HOUR, function()
    log:warn("Setting log mode to 'Off' (timer expired)")
    UpdateProperty("Log Mode", "Off", true)
  end)
  OnPropertyChanged("Log Level")
end

function OPC.Log_Level(propertyValue)
  log:trace("OPC.Log_Level('%s')", propertyValue)
  log:setLogLevel(propertyValue)
end
