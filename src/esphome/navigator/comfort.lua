--- A thermostat as a panel shows it. What it offers is read from the setup and the state it gives its navigators,
--- so a row appears only for what the thermostat says it can do: its modes, a fan or hold choice when there is
--- more than one, the setpoints its mode uses, and their limits and step in its own scale.

require("lib.utils")

--- @class ThermostatLimits
--- @field min number The lowest it can be set to.
--- @field max number The highest it can be set to.
--- @field step number How far one step moves it.

--- @class ThermostatChoice
--- @field title string The page's title, and the row's label on the thermostat's page.
--- @field row string The first word of a choice row's id.
--- @field command string The command that makes the choice.
--- @field param string The command's parameter holding what is chosen.
--- @field offered string The field of ThermostatInfo holding what can be chosen.
--- @field current string The field holding what is chosen now.

--- @class ThermostatDial
--- @field connected boolean Whether the thermostat is there.
--- @field mode string Its HVAC mode.
--- @field state string What its equipment is doing.
--- @field temperature number|nil In the thermostat's own scale.

--- @class ThermostatInfo
--- @field connected boolean Whether it is there.
--- @field fahrenheit boolean Whether its scale is Fahrenheit.
--- @field temperature number|nil In its own scale.
--- @field humidity number|nil As a percentage, where it reports one.
--- @field humidityMode string Its humidity mode.
--- @field humidityState string What the humidifier or dehumidifier is doing, as `Humidify`.
--- @field humidityModes string[] The humidity modes it offers.
--- @field canHumidify boolean Whether it has a humidifier.
--- @field canDehumidify boolean Whether it has a dehumidifier.
--- @field message string What it says, if anything.
--- @field state string What the equipment is doing, as `Heat`.
--- @field mode string Its HVAC mode.
--- @field fanMode string Its fan mode.
--- @field fanState string What the fan is doing, `Off` or empty while it stands.
--- @field holdMode string Its hold.
--- @field preset string The preset in use.
--- @field modes string[] The HVAC modes it offers.
--- @field fanModes string[] The fan modes it offers.
--- @field holdModes string[] The holds it offers that a panel can set.
--- @field presets string[] Its presets, where it keeps them.
--- @field canHeat boolean Whether it heats.
--- @field canCool boolean Whether it cools.
--- @field single boolean One setpoint rather than one for heat and one for cool.
--- @field hasHumidity boolean Whether it reports the humidity, whether or not it has a humidifier to set.
--- @field canChangeScale boolean Whether it can be switched between Fahrenheit and Celsius.
--- @field hasExtras boolean Whether its driver adds settings of its own.
--- @field scheduled boolean Whether it keeps a schedule a navigator can show.
--- @field canPreset boolean Whether its schedule is of presets, rather than of the same few slots each day.
--- @field slotsPerDay integer How many slots each day of a schedule without presets has.
--- @field deadband number How far apart its heat and cool setpoints are kept, in its scale.
--- @field setpoints table<string, number> By `heat`, `cool` and `single`, in the thermostat's scale.
--- @field limits table<string, ThermostatLimits> By the same.

local Comfort = {}

--- Thermostat variables whose change means its pages are built again.
Comfort.WATCHED = {
  1100,
  1104,
  1105,
  1106,
  1107,
  1108,
  1112,
  1120,
  1121,
  1122,
  1130,
  1131,
  1132,
  1133,
  1134,
  1135,
  1138,
  1139,
  1140,
  1141,
  1142,
  1143,
  1144,
  1149,
  1150,
}

--- The pages a thermostat's choices open, by the first word of the page's id.
--- @type table<string, ThermostatChoice>
Comfort.CHOICES = {
  modes = {
    title = "Mode",
    row = "mode",
    command = "SET_MODE_HVAC",
    param = "MODE",
    offered = "modes",
    current = "mode",
  },
  fans = {
    title = "Fan",
    row = "fan",
    command = "SET_MODE_FAN",
    param = "MODE",
    offered = "fanModes",
    current = "fanMode",
  },
  holds = {
    title = "Hold",
    row = "hold",
    command = "SET_MODE_HOLD",
    param = "MODE",
    offered = "holdModes",
    current = "holdMode",
  },
  presets = {
    title = "Preset",
    row = "preset",
    command = "SET_PRESET",
    param = "NAME",
    offered = "presets",
    current = "preset",
  },
  humiditymodes = {
    title = "Humidity Mode",
    row = "humiditymode",
    command = "SET_MODE_HUMIDITY",
    param = "MODE",
    offered = "humidityModes",
    current = "humidityMode",
  },
}

--- The command that sets each setpoint, and what its row is called. A humidity setpoint is a percentage, set as a
--- whole number; the others are temperatures in the thermostat's scale.
Comfort.SETPOINTS = {
  heat = { command = "SET_SETPOINT_HEAT", label = "Heat to", icon = "heat" },
  cool = { command = "SET_SETPOINT_COOL", label = "Cool to", icon = "cool" },
  single = { command = "SET_SETPOINT_SINGLE", label = "Set to", icon = "thermostat" },
  humidify = { command = "SET_SETPOINT_HUMIDIFY", label = "Humidify to", icon = "water", humidity = true },
  dehumidify = { command = "SET_SETPOINT_DEHUMIDIFY", label = "Dehumidify to", icon = "water", humidity = true },
}

--- A hold that needs a date and a time, which a panel has no way to enter.
local HOLD_UNTIL = "hold until"

--- Limits for a thermostat that gives none.
local DEFAULT_LIMITS = { f = { min = -40, max = 120 }, c = { min = -40, max = 48 } }

--- What a thermostat answers a request with, below the answer's outer element.
--- @param thermostat integer The thermostat asked.
--- @param request string What it is asked for, as `GET_SETUP`.
--- @return table<string, any> answer Each element by its name; empty when it answers nothing.
local function ask(thermostat, request)
  local ok, tree = pcall(ParseXml, tostring(SendUIRequest(thermostat, request, {}) or ""))
  local _, answer = next(ok and tree or {})
  return type(answer) == "table" and answer or {}
end

--- The text of one element of an answer.
--- @param answer table<string, any> The answer, as ask gives it.
--- @param name string The element's name.
--- @return string|nil text Empty for an empty element; nil where there is none.
local function field(answer, name)
  local value = answer[name]
  if type(value) == "table" and next(value) == nil then
    return ""
  end
  return type(value) == "string" and value or nil
end

--- The entries of a list in one value.
--- @param value string|nil A list separated by commas.
--- @return string[] entries Each entry, trimmed, less the empty ones.
local function list(value)
  local entries = {}
  for entry in tostring(value or ""):gmatch("[^,]+") do
    local trimmed = entry:match("^%s*(.-)%s*$")
    if trimmed:find("%w") then
      table.insert(entries, trimmed)
    end
  end
  return entries
end

--- A temperature in the steps a thermostat shows it in, as whole degrees or halves; as it is where it names none.
--- @param value number|nil The temperature.
--- @param setup table<string, any> The thermostat's setup, as ask gives it.
--- @param scale "f"|"c" The thermostat's scale.
--- @return number|nil temperature Nil where value is.
local function shown(value, setup, scale)
  local step = tonumber(field(setup, "current_temperature_resolution_" .. scale))
  if value == nil or step == nil or step <= 0 then
    return value
  end
  return math.floor(value / step + 0.5) * step
end

--- A thermostat's temperature in its own scale, for a list of thermostats: nil while it is offline or reports none.
--- @param thermostat integer The thermostat.
--- @return number|nil temperature In its own scale.
function Comfort.temperature(thermostat)
  local dial = Comfort.dial(thermostat)
  return dial.connected and dial.temperature or nil
end

--- What a thermostat's dial shows: whether it is there, its mode, what it is doing and its temperature.
--- @param thermostat integer The thermostat.
--- @return ThermostatDial dial What its dial shows.
function Comfort.dial(thermostat)
  local setup, state = ask(thermostat, "GET_SETUP"), ask(thermostat, "GET_STATE")
  local connected = field(state, "is_connected")
  local scale = tostring(field(state, "scale") or ""):lower():sub(1, 1) == "c" and "c" or "f"
  return {
    connected = connected == nil or toboolean(connected),
    mode = tostring(field(state, "hvac_mode") or ""),
    state = tostring(field(state, "hvac_state") or ""),
    temperature = shown(tonumber(field(state, "current_temperature_" .. scale)), setup, scale),
  }
end

--- Whether a thermostat's driver says it keeps a schedule, among its capabilities.
--- @param thermostat integer The thermostat.
--- @return boolean scheduling True where its capabilities say so.
function Comfort.scheduling(thermostat)
  return toboolean(GetDeviceData(thermostat, "capabilities", "scheduling"))
end

--- Everything a thermostat's pages show, from its setup and its state.
--- @param thermostat integer The thermostat.
--- @return ThermostatInfo info What its pages show.
function Comfort.read(thermostat)
  local setup, state = ask(thermostat, "GET_SETUP"), ask(thermostat, "GET_STATE")
  local scale = tostring(field(state, "scale") or ""):lower():sub(1, 1) == "c" and "c" or "f"
  local connected = field(state, "is_connected")

  --- @type ThermostatInfo
  local info = {
    -- A thermostat that does not say is taken to be there.
    connected = connected == nil or toboolean(connected),
    fahrenheit = scale == "f",
    temperature = shown(tonumber(field(state, "current_temperature_" .. scale)), setup, scale),
    humidity = toboolean(field(setup, "has_humidity")) and tonumber(field(state, "humidity")) or nil,
    message = tostring(field(state, "message") or ""),
    state = tostring(field(state, "hvac_state") or ""),
    mode = tostring(field(state, "hvac_mode") or ""),
    fanMode = tostring(field(state, "fan_mode") or ""),
    fanState = tostring(field(state, "fan_state") or ""),
    holdMode = tostring(field(state, "hold_mode") or ""),
    humidityMode = tostring(field(state, "humidity_mode") or ""),
    humidityState = tostring(field(state, "humidity_state") or ""),
    humidityModes = list(field(setup, "humidity_modes")),
    canHumidify = toboolean(field(setup, "can_humidify")),
    canDehumidify = toboolean(field(setup, "can_dehumidify")),
    preset = tostring(field(state, "preset") or ""),
    modes = list(field(setup, "hvac_modes")),
    fanModes = list(field(setup, "fan_modes")),
    holdModes = {},
    presets = toboolean(field(setup, "can_preset")) and list(field(setup, "preset_names")) or {},
    canHeat = toboolean(field(setup, "can_heat")),
    canCool = toboolean(field(setup, "can_cool")),
    single = toboolean(field(setup, "has_single_setpoint")),
    hasHumidity = toboolean(field(setup, "has_humidity")),
    canChangeScale = toboolean(field(setup, "can_change_scale")),
    hasExtras = toboolean(field(setup, "has_extras")),
    scheduled = toboolean(field(setup, "can_preset_schedule")) or Comfort.scheduling(thermostat),
    canPreset = toboolean(field(setup, "can_preset")),
    slotsPerDay = tonumber(field(setup, "schedule_entries_per_day")) or 0,
    deadband = tonumber(field(setup, "setpoint_heatcool_deadband_" .. scale)) or 0,
    setpoints = {},
    limits = {},
  }
  for _, mode in ipairs(list(field(setup, "hold_modes"))) do
    if mode:lower() ~= HOLD_UNTIL then
      table.insert(info.holdModes, mode)
    end
  end
  for kind, setpoint in pairs(Comfort.SETPOINTS) do
    if setpoint.humidity then
      local res = field(setup, "setpoint_" .. kind .. "_res") or field(setup, "setpoint_" .. kind .. "_resolution")
      info.setpoints[kind] = tonumber(field(state, "setpoint_" .. kind))
      info.limits[kind] = {
        min = tonumber(field(setup, "setpoint_" .. kind .. "_min")) or 0,
        max = tonumber(field(setup, "setpoint_" .. kind .. "_max")) or 100,
        step = tonumber(res) or 1,
      }
    else
      info.setpoints[kind] = tonumber(field(state, "setpoint_" .. kind .. "_" .. scale))
      -- In Celsius a single setpoint is held to the cool setpoint's limits.
      local limited = (kind == "single" and scale == "c") and "cool" or kind
      info.limits[kind] = {
        min = tonumber(field(setup, "setpoint_" .. limited .. "_min_" .. scale)) or DEFAULT_LIMITS[scale].min,
        max = tonumber(field(setup, "setpoint_" .. limited .. "_max_" .. scale)) or DEFAULT_LIMITS[scale].max,
        step = tonumber(field(setup, "setpoint_" .. limited .. "_resolution_" .. scale)) or 1,
      }
    end
    if info.limits[kind].step <= 0 then
      info.limits[kind].step = 1
    end
  end
  return info
end

--- The setpoints a thermostat's mode uses, of those it has.
--- @param info ThermostatInfo The thermostat, as Comfort.read gives it.
--- @return string[] kinds Of `single`, `heat` and `cool`.
function Comfort.setpoints(info)
  local mode, kinds = info.mode:lower(), {}
  if not info.connected or mode == "" then
    return kinds
  end
  if info.single then
    if not mode:find("off", 1, true) and info.setpoints.single ~= nil then
      table.insert(kinds, "single")
    end
    return kinds
  end
  local auto = mode:find("auto", 1, true) ~= nil
  if (auto or mode:find("heat", 1, true)) and info.canHeat and info.setpoints.heat ~= nil then
    table.insert(kinds, "heat")
  end
  if (auto or mode:find("cool", 1, true)) and info.canCool and info.setpoints.cool ~= nil then
    table.insert(kinds, "cool")
  end
  return kinds
end

--- The humidity setpoints a thermostat's humidity mode uses, of those it has.
--- @param info ThermostatInfo The thermostat, as Comfort.read gives it.
--- @return string[] kinds Of `humidify` and `dehumidify`.
function Comfort.humiditySetpoints(info)
  local mode, kinds = info.humidityMode:upper(), {}
  if not info.connected or mode == "" then
    return kinds
  end
  local auto = mode:find("AUTO", 1, true) ~= nil
  local dehumidify = mode:find("DEHUMIDIFY", 1, true) ~= nil
  local humidify = not dehumidify and mode:find("HUMIDIFY", 1, true) ~= nil
  if (auto or humidify) and info.canHumidify and info.setpoints.humidify ~= nil then
    table.insert(kinds, "humidify")
  end
  if (auto or dehumidify) and info.canDehumidify and info.setpoints.dehumidify ~= nil then
    table.insert(kinds, "dehumidify")
  end
  return kinds
end

--- A setpoint one step up or down, kept within the thermostat's limits.
--- @param info ThermostatInfo The thermostat, as Comfort.read gives it.
--- @param kind string Which setpoint, as `heat`.
--- @param from number Where it is now.
--- @param direction integer 1 or -1.
--- @return number setpoint Where one step takes it.
function Comfort.step(info, kind, from, direction)
  local limits = info.limits[kind]
  return InRange(from + direction * limits.step, limits.min, limits.max)
end

--- A setpoint asked for by its value, as a drag on the dial gives it: held to the thermostat's step and limits.
--- @param info ThermostatInfo The thermostat, as Comfort.read gives it.
--- @param kind string Which setpoint, as `heat`.
--- @param value number The value asked for.
--- @return number setpoint The nearest step within its limits.
function Comfort.snap(info, kind, value)
  local limits = info.limits[kind]
  return InRange(math.floor(value / limits.step + 0.5) * limits.step, limits.min, limits.max)
end

return Comfort
