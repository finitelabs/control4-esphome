--- A thermostat as a panel shows it. What it offers is read from the setup and the state it gives its navigators,
--- so a row appears only for what the thermostat says it can do: its modes, a fan or hold choice when there is
--- more than one, the setpoints its mode uses, and their limits and step in its own scale.

require("lib.utils")

--- @class ThermostatLimits
--- @field min number
--- @field max number
--- @field step number

--- @class ThermostatChoice
--- @field title string The page's title, and the row's label on the thermostat's page.
--- @field row string The first word of a choice row's id.
--- @field command string
--- @field param string
--- @field offered string The field of ThermostatInfo holding what can be chosen.
--- @field current string The field holding what is chosen now.

--- @class ThermostatDial
--- @field connected boolean
--- @field mode string
--- @field state string
--- @field temperature number|nil In the thermostat's own scale.

--- @class ThermostatInfo
--- @field connected boolean
--- @field fahrenheit boolean
--- @field temperature number|nil
--- @field humidity number|nil
--- @field message string
--- @field state string What the equipment is doing, as `Heat`.
--- @field mode string
--- @field fanMode string
--- @field holdMode string
--- @field preset string
--- @field modes string[]
--- @field fanModes string[]
--- @field holdModes string[]
--- @field presets string[]
--- @field canHeat boolean
--- @field canCool boolean
--- @field single boolean One setpoint rather than one for heat and one for cool.
--- @field setpoints table<string, number> By `heat`, `cool` and `single`, in the thermostat's scale.
--- @field limits table<string, ThermostatLimits> By the same.

local Comfort = {}

--- Thermostat variables whose change means its pages are built again.
Comfort.WATCHED =
  { 1100, 1104, 1105, 1106, 1107, 1112, 1120, 1121, 1122, 1130, 1131, 1132, 1133, 1134, 1135, 1138, 1144, 1149, 1150 }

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
}

--- The command that sets each setpoint, and what its row is called.
Comfort.SETPOINTS = {
  heat = { command = "SET_SETPOINT_HEAT", label = "Heat to", icon = "heat" },
  cool = { command = "SET_SETPOINT_COOL", label = "Cool to", icon = "cool" },
  single = { command = "SET_SETPOINT_SINGLE", label = "Set to", icon = "thermostat" },
}

--- A hold that needs a date and a time, which a panel has no way to enter.
local HOLD_UNTIL = "hold until"

--- Limits for a thermostat that gives none.
local DEFAULT_LIMITS = { f = { min = -40, max = 120 }, c = { min = -40, max = 48 } }

--- @param xml string
--- @param name string
--- @return string|nil
local function field(xml, name)
  return xml:match("<" .. name .. ">([^<]*)</" .. name .. ">")
end

--- @param value string|nil
--- @return boolean
local function yes(value)
  local text = tostring(value or ""):lower()
  return text == "true" or text == "t" or (tonumber(text) or 0) > 0
end

--- @param value string|nil A list separated by commas.
--- @return string[]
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

--- A thermostat's temperature in its own scale, for a list of thermostats: nil while it is offline or reports none.
--- @param thermostat integer
--- @return number|nil
function Comfort.temperature(thermostat)
  local dial = Comfort.dial(thermostat)
  return dial.connected and dial.temperature or nil
end

--- What a thermostat's dial shows: whether it is there, its mode, what it is doing and its temperature.
--- @param thermostat integer
--- @return ThermostatDial
function Comfort.dial(thermostat)
  local state = tostring(C4:SendUIRequest(thermostat, "GET_STATE", {}) or "")
  local connected = field(state, "is_connected")
  local scale = tostring(field(state, "scale") or ""):lower():sub(1, 1) == "c" and "c" or "f"
  return {
    connected = connected == nil or yes(connected),
    mode = tostring(field(state, "hvac_mode") or ""),
    state = tostring(field(state, "hvac_state") or ""),
    temperature = tonumber(field(state, "current_temperature_" .. scale)),
  }
end

--- Everything a thermostat's pages show, asked of it the way a navigator does.
--- @param thermostat integer
--- @return ThermostatInfo
function Comfort.read(thermostat)
  local setup = tostring(C4:SendUIRequest(thermostat, "GET_SETUP", {}) or "")
  local state = tostring(C4:SendUIRequest(thermostat, "GET_STATE", {}) or "")
  local scale = tostring(field(state, "scale") or ""):lower():sub(1, 1) == "c" and "c" or "f"
  local connected = field(state, "is_connected")

  --- @type ThermostatInfo
  local info = {
    -- A thermostat that does not say is taken to be there.
    connected = connected == nil or yes(connected),
    fahrenheit = scale == "f",
    temperature = tonumber(field(state, "current_temperature_" .. scale)),
    humidity = yes(field(setup, "has_humidity")) and tonumber(field(state, "humidity")) or nil,
    message = tostring(field(state, "message") or ""),
    state = tostring(field(state, "hvac_state") or ""),
    mode = tostring(field(state, "hvac_mode") or ""),
    fanMode = tostring(field(state, "fan_mode") or ""),
    holdMode = tostring(field(state, "hold_mode") or ""),
    preset = tostring(field(state, "preset") or ""),
    modes = list(field(setup, "hvac_modes")),
    fanModes = list(field(setup, "fan_modes")),
    holdModes = {},
    presets = yes(field(setup, "can_preset")) and list(field(setup, "preset_names")) or {},
    canHeat = yes(field(setup, "can_heat")),
    canCool = yes(field(setup, "can_cool")),
    single = yes(field(setup, "has_single_setpoint")),
    setpoints = {},
    limits = {},
  }
  for _, mode in ipairs(list(field(setup, "hold_modes"))) do
    if mode:lower() ~= HOLD_UNTIL then
      table.insert(info.holdModes, mode)
    end
  end
  for kind in pairs(Comfort.SETPOINTS) do
    info.setpoints[kind] = tonumber(field(state, "setpoint_" .. kind .. "_" .. scale))
    -- In Celsius a single setpoint is held to the cool setpoint's limits.
    local limited = (kind == "single" and scale == "c") and "cool" or kind
    info.limits[kind] = {
      min = tonumber(field(setup, "setpoint_" .. limited .. "_min_" .. scale)) or DEFAULT_LIMITS[scale].min,
      max = tonumber(field(setup, "setpoint_" .. limited .. "_max_" .. scale)) or DEFAULT_LIMITS[scale].max,
      step = tonumber(field(setup, "setpoint_" .. limited .. "_resolution_" .. scale)) or 1,
    }
    if info.limits[kind].step <= 0 then
      info.limits[kind].step = 1
    end
  end
  return info
end

--- The setpoints a thermostat's mode uses, of those it has.
--- @param info ThermostatInfo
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

--- A setpoint one step up or down, kept within the thermostat's limits.
--- @param info ThermostatInfo
--- @param kind string
--- @param from number
--- @param direction integer 1 or -1.
--- @return number
function Comfort.step(info, kind, from, direction)
  local limits = info.limits[kind]
  return math.max(limits.min, math.min(limits.max, from + direction * limits.step))
end

return Comfort
