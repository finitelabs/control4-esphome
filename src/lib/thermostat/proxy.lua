--- ThermostatProxy: everything the thermostatV2 proxy is told. It is the only module that sends to it.
---
--- Each notify is told when its params differ from the ones it was last told, so a value the proxy already
--- has is never told again. Every temperature carries its scale, so a change of display scale re-tells each
--- one; one told in the device's reportScale, whose params don't change with it, is re-told whenever the scale
--- is. A connection forgets what was told, and the whole state is told again.
---
--- Every send is a literal SendToProxy( call, since a suite may replace the global after it loads.

local log = require("lib.logging")
local values = require("lib.values")
local Entries = require("lib.thermostat.entries")
local Scale = require("lib.thermostat.scale")

require("drivers-common-public.global.lib")
require("lib.utils")

--- What the proxy is to show, worked out by the thermostat.
--- @class ThermostatView
--- @field online boolean
--- @field scale "C"|"F" The display scale: values are told in it, unless the device has a reportScale.
--- @field tellScale boolean The scale is the display scale, not a fallback: SCALE_CHANGED is told.
--- @field device ThermostatDevice|nil
--- @field caps ThermostatDynamicCaps|nil
--- @field holdModes string[]|nil
--- @field values table<ThermostatAspect, string|number> The shown state aspects; temperatures in Celsius.
--- @field temperature number|nil The room temperature shown, Celsius.
--- @field outdoor number|nil
--- @field humidity number|nil
--- @field hvacState string|nil
--- @field fanState string|nil
--- @field humidityState string|nil
--- @field remoteInUse boolean|nil
--- @field extrasSetup string|nil
--- @field extrasState string|nil
--- @field message string|nil
--- @field presetFields string|nil PRESET_FIELDS_CHANGED's document, with presets.
--- @field preset string|nil The preset shown, "None" for none, with presets.
--- @field entries ThermostatEntry[]|nil The device's weekly schedule, with schedule "entries".

--- The setpoint notify of each kind.
local SETPOINT_NOTIFY = {
  heat = "HEAT_SETPOINT_CHANGED",
  cool = "COOL_SETPOINT_CHANGED",
  single = "SINGLE_SETPOINT_CHANGED",
  humidify = "HUMIDIFY_SETPOINT_CHANGED",
  dehumidify = "DEHUMIDIFY_SETPOINT_CHANGED",
}

--- The notifies that tell each aspect, for a re-tell.
--- @type table<string, string>
local ASPECT_NOTIFY = {
  hvacMode = "HVAC_MODE_CHANGED",
  fanMode = "FAN_MODE_CHANGED",
  holdMode = "HOLD_MODE_CHANGED",
  humidityMode = "HUMIDITY_MODE_CHANGED",
  heat = SETPOINT_NOTIFY.heat,
  cool = SETPOINT_NOTIFY.cool,
  single = SETPOINT_NOTIFY.single,
  humidify = SETPOINT_NOTIFY.humidify,
  dehumidify = SETPOINT_NOTIFY.dehumidify,
  preset = "PRESET_CHANGED",
}

--- @class ThermostatProxy
--- @field profile ThermostatCaps
--- @field told table<string, string> Each notify's params as last told, serialized.
--- @field connected boolean|nil What CONNECTION last told.
--- @field presetRefilled boolean|nil The preset was told again since the load.
local ThermostatProxy = {}
ThermostatProxy.__index = ThermostatProxy

ThermostatProxy.ASPECT_NOTIFY = ASPECT_NOTIFY

--- @param profile ThermostatCaps
--- @return ThermostatProxy
function ThermostatProxy.new(profile)
  return setmetatable({ profile = profile, told = {} }, ThermostatProxy)
end

--- Params as one string, keys sorted.
--- @param params table<string, string>
--- @return string
local function serialize(params)
  local keys = {}
  for k in pairs(params) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = k .. "=" .. params[k]
  end
  return table.concat(parts, "\0")
end

--- A capability value as the proxy takes it.
--- @param v boolean|number|string
--- @return string
local function capValue(v)
  if type(v) == "number" then
    return Scale.format(v)
  end
  return tostring(v)
end

--- Tell a notify unless the proxy has these params already.
--- @private
--- @param name string
--- @param params table<string, string>
--- @param force boolean|nil
--- @param key string|nil What the dedupe keys on, when a notify carries more than one thing. Default the name.
--- @return boolean told
function ThermostatProxy:_tell(name, params, force, key)
  key = key or name
  local s = serialize(params)
  if not force and self.told[key] == s then
    return false
  end
  self.told[key] = s
  SendToProxy(self.profile.proxy, name, params, "NOTIFY")
  return true
end

--- @private
--- @param connected boolean
function ThermostatProxy:_connection(connected)
  self.connected = connected
  SendToProxy(self.profile.proxy, "CONNECTION", { CONNECTED = tostring(connected) }, "NOTIFY")
  values:update("Connected", connected, "BOOL")
end

--- Not connected: told every time, so the Connected variable exists even after the driver's values were reset.
function ThermostatProxy:offline()
  self:_connection(false)
  if self.profile.humidityOnly then
    self:_tell("DYNAMIC_CAPABILITIES_CHANGED", {
      CAN_HUMIDIFY = "false",
      CAN_DEHUMIDIFY = "false",
      HAS_HUMIDITY = "false",
      HAS_TEMPERATURE = "false",
    })
  end
end

--- A new connection: everything is told again.
function ThermostatProxy:forget()
  self.told = {}
end

--- The Extras documents and the banner: told connected or not, with or without a device.
--- @private
--- @param view ThermostatView
--- @param force table<string, boolean>
function ThermostatProxy:_panel(view, force)
  if view.extrasSetup ~= nil then
    self:_tell("EXTRAS_SETUP_CHANGED", { XML = view.extrasSetup }, force.EXTRAS_SETUP_CHANGED)
  end
  if view.extrasState ~= nil then
    self:_tell("EXTRAS_STATE_CHANGED", { XML = view.extrasState }, force.EXTRAS_STATE_CHANGED)
  end
  if view.message ~= nil then
    self:_tell("MESSAGE_CHANGED", { MESSAGE = view.message }, force.MESSAGE_CHANGED)
  end
end

--- Tell what differs from what the proxy was told. Offline, only the scale, the Extras, the banner and what
--- `force` names are told.
--- @param view ThermostatView
--- @param force table<string, boolean>|nil Notifies told even unchanged.
function ThermostatProxy:sync(view, force)
  force = force or {}
  local D = view.scale
  local scaleTold = view.tellScale and self:_tell("SCALE_CHANGED", { SCALE = D }, force.SCALE_CHANGED)
  local device = view.device
  if not device then
    self:_panel(view, force)
    return
  end
  if view.online then
    local caps = {}
    for k, v in pairs(view.caps) do
      caps[k] = capValue(v)
    end
    self:_tell("DYNAMIC_CAPABILITIES_CHANGED", caps)
    if not self.profile.humidityOnly then
      self:_tell("ALLOWED_HVAC_MODES_CHANGED", {
        MODES = table.concat(device.hvacModes, ","),
        CAN_HEAT = caps.CAN_HEAT,
        CAN_COOL = caps.CAN_COOL,
        CAN_AUTO = caps.CAN_AUTO,
      })
    end
    if #device.fanModes > 0 then
      self:_tell("ALLOWED_FAN_MODES_CHANGED", { MODES = table.concat(device.fanModes, ",") })
    end
    if #device.humidityModes > 0 then
      self:_tell("ALLOWED_HUMIDITY_MODES_CHANGED", { MODES = table.concat(device.humidityModes, ",") })
    end
    -- The proxy takes no hold mode beyond Off until it hears the list, and shows Off once it does.
    if
      not self.profile.humidityOnly
      and self:_tell("ALLOWED_HOLD_MODES_CHANGED", { MODES = table.concat(view.holdModes or {}, ",") })
    then
      force.HOLD_MODE_CHANGED = true
    end
    if view.presetFields ~= nil then
      self:_tell("PRESET_FIELDS_CHANGED", { XML = view.presetFields })
    end
  end
  local only = not view.online and force or nil
  --- @param name string
  --- @param params table<string, string>
  --- @param again boolean|nil Told even unchanged.
  local function tell(name, params, again)
    if only == nil or only[name] then
      self:_tell(name, params, force[name] or again)
    end
  end
  local res = Scale.resolution(device.step)
  local tres = Scale.resolution(device.temperatureStep)
  local toldScale = device.reportScale or D
  local again = scaleTold and device.reportScale ~= nil
  --- @param c number
  --- @param r ThermostatResolution
  --- @return string
  local function temp(c, r)
    if device.reportScale then
      return Scale.format(Scale.toScale(c, device.reportScale))
    end
    return Scale.format(Scale.shown(c, D, r))
  end
  local v = view.values
  if view.temperature ~= nil then
    tell("TEMPERATURE_CHANGED", { TEMPERATURE = temp(view.temperature, tres), SCALE = toldScale }, again)
  end
  if device.outdoor and view.outdoor ~= nil then
    tell("OUTDOOR_TEMPERATURE_CHANGED", { TEMPERATURE = temp(view.outdoor, tres), SCALE = toldScale }, again)
  end
  for _, kind in ipairs({ "heat", "cool", "single" }) do
    if device.ranges[kind] and v[kind] ~= nil then
      tell(SETPOINT_NOTIFY[kind], { SETPOINT = temp(v[kind], res), SCALE = toldScale }, again)
    end
  end
  if v.hvacMode ~= nil then
    tell("HVAC_MODE_CHANGED", { MODE = v.hvacMode })
  end
  if view.hvacState ~= nil then
    tell("HVAC_STATE_CHANGED", { STATE = view.hvacState })
  end
  if #device.fanModes > 0 and v.fanMode ~= nil then
    tell("FAN_MODE_CHANGED", { MODE = v.fanMode })
  end
  if view.fanState ~= nil then
    tell("FAN_STATE_CHANGED", { STATE = view.fanState })
  end
  if v.holdMode ~= nil then
    tell("HOLD_MODE_CHANGED", { MODE = v.holdMode })
  end
  if view.preset ~= nil then
    tell("PRESET_CHANGED", { NAME = view.preset })
  end
  if device.humidity and device.humidity.current and view.humidity ~= nil then
    local humidity = tostring(math.floor(view.humidity + 0.5))
    tell("HUMIDITY_CHANGED", { HUMIDITY = humidity })
    if view.online and self.profile.misreportHumidityAsTemperature then
      -- Navigator opens on a temperature dial it cannot hide, so misreportHumidityAsTemperature shows the humidity
      -- there, with HAS_TEMPERATURE (Caps.dynamic). Tag the mirrored number in the project's scale so it is displayed
      -- without conversion; the proxy's other-scale temperature variable holds it converted.
      tell("TEMPERATURE_CHANGED", { TEMPERATURE = humidity, SCALE = D })
    end
  end
  if #device.humidityModes > 0 and v.humidityMode ~= nil then
    tell("HUMIDITY_MODE_CHANGED", { MODE = v.humidityMode })
  end
  if view.humidityState ~= nil then
    tell("HUMIDITY_STATE_CHANGED", { STATE = view.humidityState })
  end
  for _, kind in ipairs({ "humidify", "dehumidify" }) do
    if device.humidityRanges[kind] and v[kind] ~= nil then
      tell(SETPOINT_NOTIFY[kind], { SETPOINT = tostring(math.floor(v[kind] + 0.5)) })
    end
  end
  if view.online and view.entries then
    local placeholder = Scale.format(Entries.shownSetpoint(Entries.COOL_PLACEHOLDER, D))
    for _, e in ipairs(view.entries) do
      local heat = e.heat or (not device.ranges.heat and e.cool) or nil
      if heat == nil then
        log:warn("schedule day %d entry %d has no setpoint; not told", e.day, e.index)
      else
        local cool = e.cool and Scale.format(Entries.shownSetpoint(e.cool, D)) or placeholder
        self:_tell("SCHEDULE_ENTRY_CHANGED", {
          DayIndex = tostring(e.day),
          EntryIndex = tostring(e.index),
          TimeMinutes = tostring(e.minutes),
          EnabledFlag = tostring(e.enabled),
          HeatSetpoint = Scale.format(Entries.shownSetpoint(heat, D)),
          CoolSetpoint = cool,
          Units = D,
        }, false, "SCHEDULE_ENTRY_CHANGED:" .. e.day .. ":" .. e.index)
      end
    end
  end
  if view.remoteInUse ~= nil then
    tell("REMOTE_SENSOR_CHANGED", { IN_USE = tostring(view.remoteInUse) })
  end
  self:_panel(view, force)
  -- A driver update blanks the proxy's variables but not the state it holds, and it skips a notify that repeats that
  -- state: HVAC_STATE would stay blank until the next change. FORCE_INFO has it write them all from that state, once a
  -- connection, and only after a temperature is told, or it would write a made-up one.
  if view.online and self.told.TEMPERATURE_CHANGED then
    self:_tell("FORCE_INFO", {})
  end
  -- The update blanks the preset variable too, which FORCE_INFO leaves blank and the same name again does not fill.
  if view.online and not self.presetRefilled and view.preset ~= nil and view.preset ~= "" then
    self.presetRefilled = true
    self:_tell("PRESET_CHANGED", { NAME = "" }, true)
    self:_tell("PRESET_CHANGED", { NAME = view.preset }, true)
  end
  if view.online and self.connected ~= true then
    self:_connection(true)
  end
end

return ThermostatProxy
