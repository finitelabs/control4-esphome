--- The thermostat's facts: the checks and defaults of the profile and of each device, the static capabilities
--- the build writes into driver.xml, and the dynamic set the proxy is told. Pure.

local Scale = require("lib.thermostat.scale")
local Holds = require("lib.thermostat.holds")

local Caps = {}

--- The thermostatV2 proxy binding a profile names by default.
--- @type integer
Caps.PROXY = 5001

--- A setpoint range by default, Celsius.
Caps.RANGE_MIN, Caps.RANGE_MAX = 5, 35

--- A step by default, Celsius.
Caps.STEP = 0.5

--- How long a commanded value is shown before a report that disagrees is taken, by default (ms).
Caps.WAIT_MS = 5000

--- How long a remote reading stays fresh by default (s).
Caps.REMOTE_TIMEOUT_S = 900

--- Percent between humidify and dehumidify by default.
Caps.HUMIDITY_DEADBAND = 10

--- The range of the temperature readings the proxy is told, Celsius.
Caps.TEMPERATURE_MIN, Caps.TEMPERATURE_MAX = -40, 100

local SETPOINT_MODELS = { single = true, heat = true, cool = true, dual = true }

--- The setpoint kinds each model has.
--- @type table<ThermostatSetpoints, ThermostatSetpointKind[]>
Caps.KINDS = {
  single = { "single" },
  heat = { "heat" },
  cool = { "cool" },
  dual = { "heat", "cool" },
}

local HUMIDITY_SETPOINTS =
  { humidify = { "humidify" }, dehumidify = { "dehumidify" }, both = { "humidify", "dehumidify" } }

local PROFILE_BOOLEANS = { humidity = true, outdoor = true, presets = true, extras = true, customFanModes = true }
local PROFILE_LISTS = {
  hvacModes = true,
  hvacStates = true,
  fanModes = true,
  fanStates = true,
  holdModes = true,
  humidityModes = true,
  humidityStates = true,
}
local PROFILE_FIELDS = {
  api = true,
  proxy = true,
  outputs = true,
  remoteSensor = true,
  setpoints = true,
  schedule = true,
  scheduleDefault = true,
  holds = true,
}

local DEVICE_FIELDS = {
  setpoints = true,
  ranges = true,
  step = true,
  temperatureStep = true,
  deadband = true,
  hvacModes = true,
  fanModes = true,
  holdModes = true,
  humidityModes = true,
  humidity = true,
  humidityRanges = true,
  outdoor = true,
  presets = true,
  schedule = true,
  remote = true,
  presetFields = true,
  extras = true,
  feedback = true,
}

local EXTRA_TYPES = {
  list = true,
  button = true,
  number = true,
  slider = true,
  switch = true,
  checkbox = true,
  text = true,
}

--- The keys of a table, sorted, so errors come in one order.
--- @param t table
--- @return string[]
local function sortedKeys(t)
  local keys = {}
  for k in pairs(t) do
    keys[#keys + 1] = tostring(k)
  end
  table.sort(keys)
  return keys
end

--- @param v any
--- @return boolean
local function whole(v)
  return Scale.finite(v) and v >= 0 and v == math.floor(v)
end

--- @param v any
--- @return boolean
local function positive(v)
  return Scale.finite(v) and v > 0
end

--- @param errors string[]
--- @param where string
--- @param t table
--- @param known table<string, boolean>
local function unknown(errors, where, t, known)
  for _, k in ipairs(sortedKeys(t)) do
    if not known[k] then
      errors[#errors + 1] = string.format("%s%s is not a field this version knows; ignored", where, k)
    end
  end
end

--- A list of names checked: strings, not empty, no commas, no repeats. Nil with the reason.
--- @param v any
--- @return string[]|nil
--- @return string|nil
local function names(v)
  if type(v) ~= "table" then
    return nil, "must be a list of names"
  end
  local out, seen = {}, {}
  for i, name in ipairs(v) do
    if type(name) ~= "string" or name == "" or name:find(",", 1, true) then
      return nil, string.format("item %d must be a name without a comma", i)
    end
    if not seen[name] then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  return out, nil
end

--- @param list string[]
--- @return table<string, boolean>
local function set(list)
  local s = {}
  for _, v in ipairs(list or {}) do
    s[v] = true
  end
  return s
end

--- @param list string[]|nil
--- @param name string
--- @return boolean
local function has(list, name)
  for _, v in ipairs(list or {}) do
    if v == name then
      return true
    end
  end
  return false
end

--- A range checked, or nil.
--- @param v any
--- @param lo number|nil The least a range may reach.
--- @param hi number|nil The most a range may reach.
--- @return ThermostatRange|nil
local function range(v, lo, hi)
  if type(v) ~= "table" or not (Scale.finite(v.min) and Scale.finite(v.max)) or v.min > v.max then
    return nil
  end
  if (lo and v.min < lo) or (hi and v.max > hi) then
    return nil
  end
  return { min = v.min, max = v.max }
end

-----------------------------------------------------------------------------------------------------
-- The profile
-----------------------------------------------------------------------------------------------------

--- @param errors string[]
--- @param d table
--- @return ThermostatScheduleDefault|nil
local function scheduleDefault(errors, d)
  if type(d) ~= "table" then
    errors[#errors + 1] = 'profile.scheduleDefault is required with schedule "entries": { entries, heat, cool }'
    return nil
  end
  unknown(
    errors,
    "profile.scheduleDefault.",
    d,
    { entries = true, heat = true, cool = true, names = true, minutes = true }
  )
  if not (whole(d.entries) and d.entries > 0) then
    errors[#errors + 1] = "profile.scheduleDefault.entries must be a whole number above 0"
    return nil
  end
  if not (Scale.finite(d.heat) and Scale.finite(d.cool)) then
    errors[#errors + 1] = "profile.scheduleDefault.heat and cool must be Celsius numbers"
    return nil
  end
  local out = { entries = d.entries, heat = d.heat, cool = d.cool, names = {}, minutes = {} }
  for i = 1, d.entries do
    local name = d.names and d.names[i]
    out.names[i] = type(name) == "string" and name ~= "" and name or string.format("Entry %d", i)
    local m = d.minutes and d.minutes[i]
    out.minutes[i] = whole(m) and m < 1440 and m or math.floor((i - 1) * 1440 / d.entries)
  end
  return out
end

--- Check a driver's profile and fill its defaults. An error is the driver's own, so Thermostat.new raises with
--- it; the api itself is Thermostat.new's to check.
--- @param p table|nil
--- @return ThermostatProfile|nil profile Nil with the errors.
--- @return string[] errors
function Caps.profile(p)
  if type(p) ~= "table" then
    return nil, { "the profile is required: what every device behind this driver can do" }
  end
  local errors = {}
  for _, k in ipairs(sortedKeys(p)) do
    if PROFILE_BOOLEANS[k] then
      if type(p[k]) ~= "boolean" then
        errors[#errors + 1] = string.format("profile.%s must be true or false", k)
      end
    elseif not PROFILE_LISTS[k] and not PROFILE_FIELDS[k] then
      errors[#errors + 1] = string.format("profile.%s is not a field this version knows", k)
    end
  end
  --- @type ThermostatProfile
  local out = { api = p.api, proxy = Caps.PROXY, holds = "device" }
  for k in pairs(PROFILE_BOOLEANS) do
    out[k] = p[k] == true
  end
  if p.proxy ~= nil then
    if whole(p.proxy) and p.proxy > 0 then
      out.proxy = p.proxy
    else
      errors[#errors + 1] = "profile.proxy must be a binding id"
    end
  end
  if p.outputs ~= nil then
    if type(p.outputs) ~= "table" then
      errors[#errors + 1] = "profile.outputs must be { temperature, humidity } binding ids"
    else
      unknown(errors, "profile.outputs.", p.outputs, { temperature = true, humidity = true })
      out.outputs = {}
      for _, name in ipairs({ "temperature", "humidity" }) do
        local id = p.outputs[name]
        if id ~= nil then
          if whole(id) and id > 0 then
            out.outputs[name] = id
          else
            errors[#errors + 1] = string.format("profile.outputs.%s must be a binding id", name)
          end
        end
      end
    end
  end
  if p.remoteSensor ~= nil then
    if whole(p.remoteSensor) and p.remoteSensor > 0 then
      out.remoteSensor = p.remoteSensor
    else
      errors[#errors + 1] = "profile.remoteSensor must be a binding id"
    end
  end
  if type(p.setpoints) ~= "table" or #p.setpoints == 0 then
    errors[#errors + 1] =
      'profile.setpoints is required: the models a device may declare, of "single", "heat", "cool", "dual"'
  else
    out.setpoints = {}
    for _, model in ipairs(p.setpoints) do
      if SETPOINT_MODELS[model] then
        out.setpoints[#out.setpoints + 1] = model
      else
        errors[#errors + 1] = string.format("profile.setpoints has %q, not a setpoint model", tostring(model))
      end
    end
  end
  for _, k in ipairs(sortedKeys(PROFILE_LISTS)) do
    if p[k] ~= nil then
      local list, why = names(p[k])
      if list then
        out[k] = list
      else
        errors[#errors + 1] = string.format("profile.%s %s", k, why)
      end
    end
  end
  for _, k in ipairs({ "hvacModes", "hvacStates" }) do
    if not out[k] or #out[k] == 0 then
      errors[#errors + 1] = string.format("profile.%s is required and not empty", k)
    end
  end
  if p.schedule ~= nil then
    if p.schedule == "presets" or p.schedule == "entries" then
      out.schedule = p.schedule
    else
      errors[#errors + 1] = 'profile.schedule must be "presets" or "entries"'
    end
  end
  if out.schedule == "presets" and not out.presets then
    errors[#errors + 1] = 'profile.schedule "presets" needs presets'
  end
  if out.schedule == "entries" then
    out.scheduleDefault = scheduleDefault(errors, p.scheduleDefault)
  elseif p.scheduleDefault ~= nil then
    errors[#errors + 1] = 'profile.scheduleDefault is for schedule "entries"'
  end
  if p.holds ~= nil then
    if p.holds == "device" or p.holds == "library" then
      out.holds = p.holds
    else
      errors[#errors + 1] = 'profile.holds must be "device" or "library"'
    end
  end
  if out.holds == "library" then
    if out.schedule ~= "presets" then
      errors[#errors + 1] = 'profile.holds "library" needs schedule "presets"'
    end
    if p.holdModes ~= nil then
      errors[#errors + 1] = 'profile.holdModes is the library\'s own under holds "library"'
    end
    out.holdModes = Holds.libraryModes(true)
  else
    local holds = { Holds.OFF }
    for _, mode in ipairs(out.holdModes or {}) do
      local name = Holds.name(mode)
      if name ~= Holds.OFF and not has(holds, name) then
        holds[#holds + 1] = name
      end
    end
    out.holdModes = holds
  end
  if #errors > 0 then
    return nil, errors
  end
  return out, {}
end

-----------------------------------------------------------------------------------------------------
-- The device
-----------------------------------------------------------------------------------------------------

--- @param errors string[]
--- @param d table
--- @param name string
--- @param allowed boolean The profile allows it.
--- @param default boolean
--- @return boolean
local function flag(errors, d, name, allowed, default)
  local v = d[name]
  if v == nil then
    return allowed and default
  end
  if type(v) ~= "boolean" then
    errors[#errors + 1] = string.format("%s must be true or false; ignored", name)
    return allowed and default
  end
  if v and not allowed then
    errors[#errors + 1] = string.format("%s is beyond the profile; dropped", name)
    return false
  end
  return v
end

--- A device's list of modes, held to the profile's.
--- @param errors string[]
--- @param d table
--- @param name string
--- @param vocabulary string[]|nil
--- @param rename (fun(mode: string): string)|nil How each is named before it is held to the profile's.
--- @param open boolean|nil Every name is kept, the profile's or not.
--- @return string[]|nil
local function modes(errors, d, name, vocabulary, rename, open)
  if d[name] == nil then
    return nil
  end
  local list, why = names(d[name])
  if not list then
    errors[#errors + 1] = string.format("%s %s; ignored", name, why)
    return nil
  end
  local known, out = set(vocabulary), {}
  for _, given in ipairs(list) do
    local mode = rename and rename(given) or given
    if open or known[mode] then
      out[#out + 1] = mode
    else
      errors[#errors + 1] = string.format("%s has %q, beyond the profile; dropped", name, mode)
    end
  end
  return out
end

--- @param errors string[]
--- @param v any
--- @param name string
--- @param default number
--- @return number
local function step(errors, v, name, default)
  if v == nil then
    return default
  end
  if positive(v) then
    return v
  end
  errors[#errors + 1] = string.format("%s must be a Celsius step above 0; taken as %s", name, Scale.format(default))
  return default
end

--- @param errors string[]
--- @param sections any
--- @return ThermostatExtraSection[]
local function extras(errors, sections)
  if type(sections) ~= "table" then
    errors[#errors + 1] = "extras must be a list of sections; ignored"
    return {}
  end
  local out, ids = {}, {}
  for i, s in ipairs(sections) do
    if type(s) ~= "table" or type(s.label) ~= "string" or type(s.objects) ~= "table" then
      errors[#errors + 1] = string.format("extras section %d must be { label, objects }; dropped", i)
    else
      local section = { label = s.label, objects = {} }
      for j, o in ipairs(s.objects) do
        local where = string.format("extras section %d object %d", i, j)
        if type(o) ~= "table" or not EXTRA_TYPES[o.type] then
          errors[#errors + 1] = where .. " has no known type; dropped"
        elseif type(o.id) ~= "string" or o.id == "" or ids[o.id] then
          errors[#errors + 1] = where .. " needs an id no other object has; dropped"
        elseif type(o.label) ~= "string" then
          errors[#errors + 1] = where .. " needs a label; dropped"
        elseif o.type == "list" and not names(o.items) then
          errors[#errors + 1] = where .. " is a list without items; dropped"
        elseif
          (o.type == "number" or o.type == "slider")
          and not (Scale.finite(o.min) and Scale.finite(o.max) and positive(o.res) and o.min <= o.max)
        then
          errors[#errors + 1] = where .. " needs min, max and res; dropped"
        else
          ids[o.id] = true
          section.objects[#section.objects + 1] = {
            type = o.type,
            id = o.id,
            label = o.label,
            items = o.type == "list" and names(o.items) or nil,
            min = o.min,
            max = o.max,
            res = o.res,
            buttontext = type(o.buttontext) == "string" and o.buttontext or nil,
            hidden = o.hidden == true,
          }
        end
      end
      if #section.objects > 0 then
        out[#out + 1] = section
      end
    end
  end
  return out
end

--- Check a connection's facts against the profile and fill their defaults. Nothing here refuses the device
--- whole: a field that fails is logged and takes its default, and a fact beyond the profile is dropped.
--- @param d table|nil
--- @param profile ThermostatProfile A checked profile.
--- @return ThermostatDevice|nil device Nil only when d is not a table.
--- @return string[] errors
function Caps.device(d, profile)
  if type(d) ~= "table" then
    return nil, { "the device is not a table" }
  end
  local errors = {}
  unknown(errors, "", d, DEVICE_FIELDS)
  --- @type ThermostatDevice
  local out = {}
  out.setpoints = profile.setpoints[1]
  if has(profile.setpoints, d.setpoints) then
    out.setpoints = d.setpoints
  else
    errors[#errors + 1] =
      string.format("setpoints %q is not one of the profile's; taken as %q", tostring(d.setpoints), out.setpoints)
  end
  out.step = step(errors, d.step, "step", Caps.STEP)
  out.temperatureStep = step(errors, d.temperatureStep, "temperatureStep", Caps.STEP)
  out.ranges = {}
  local given = type(d.ranges) == "table" and d.ranges or {}
  if d.ranges ~= nil and type(d.ranges) ~= "table" then
    errors[#errors + 1] = "ranges must be a table of { min, max } by setpoint kind; ignored"
  end
  for _, kind in ipairs(Caps.KINDS[out.setpoints]) do
    local r = given[kind] ~= nil and range(given[kind]) or nil
    if given[kind] ~= nil and not r then
      errors[#errors + 1] = string.format("ranges.%s must be { min, max } in Celsius; taken as 5 to 35", kind)
    end
    out.ranges[kind] = r or { min = Caps.RANGE_MIN, max = Caps.RANGE_MAX }
  end
  if d.deadband ~= nil then
    if out.setpoints ~= "dual" then
      errors[#errors + 1] = 'deadband is for "dual" setpoints; ignored'
    elseif Scale.finite(d.deadband) and d.deadband >= 0 then
      out.deadband = d.deadband
    else
      errors[#errors + 1] = "deadband must be a Celsius gap of 0 or more; ignored"
    end
  end
  out.hvacModes = modes(errors, d, "hvacModes", profile.hvacModes)
  if not out.hvacModes or #out.hvacModes == 0 then
    errors[#errors + 1] = "hvacModes is required; taken as the profile's"
    out.hvacModes = profile.hvacModes
  end
  out.fanModes = modes(errors, d, "fanModes", profile.fanModes, nil, profile.customFanModes) or {}
  out.humidityModes = modes(errors, d, "humidityModes", profile.humidityModes) or {}
  if profile.holds == "library" then
    if d.holdModes ~= nil then
      errors[#errors + 1] = 'holdModes is the library\'s own under holds "library"; ignored'
    end
  else
    local holds = { Holds.OFF }
    for _, mode in ipairs(modes(errors, d, "holdModes", profile.holdModes, Holds.name) or {}) do
      if mode ~= Holds.OFF and not has(holds, mode) then
        holds[#holds + 1] = mode
      end
    end
    out.holdModes = holds
  end
  if d.humidity ~= nil then
    if not profile.humidity then
      errors[#errors + 1] = "humidity is beyond the profile; dropped"
    elseif type(d.humidity) ~= "table" then
      errors[#errors + 1] = "humidity must be { current, setpoints, deadband }; ignored"
    else
      unknown(errors, "humidity.", d.humidity, { current = true, setpoints = true, deadband = true })
      local h = { current = d.humidity.current == true, deadband = Caps.HUMIDITY_DEADBAND }
      if d.humidity.setpoints ~= nil then
        if HUMIDITY_SETPOINTS[d.humidity.setpoints] then
          h.setpoints = d.humidity.setpoints
        else
          errors[#errors + 1] = 'humidity.setpoints must be "humidify", "dehumidify" or "both"; ignored'
        end
      end
      if d.humidity.deadband ~= nil then
        if whole(d.humidity.deadband) and d.humidity.deadband <= 100 then
          h.deadband = d.humidity.deadband
        else
          errors[#errors + 1] = "humidity.deadband must be a whole percent; ignored"
        end
      end
      out.humidity = h
    end
  end
  out.humidityRanges = {}
  local hgiven = type(d.humidityRanges) == "table" and d.humidityRanges or {}
  for _, kind in ipairs(out.humidity and out.humidity.setpoints and HUMIDITY_SETPOINTS[out.humidity.setpoints] or {}) do
    local r = hgiven[kind] ~= nil and range(hgiven[kind], 0, 100) or nil
    if hgiven[kind] ~= nil and not r then
      errors[#errors + 1] =
        string.format("humidityRanges.%s must be { min, max } from 0 to 100; taken as 0 to 100", kind)
    end
    out.humidityRanges[kind] = r or { min = 0, max = 100 }
  end
  out.outdoor = flag(errors, d, "outdoor", profile.outdoor, false)
  out.presets = flag(errors, d, "presets", profile.presets, profile.presets)
  out.schedule = flag(errors, d, "schedule", profile.schedule ~= nil, profile.schedule ~= nil)
  if out.schedule and profile.schedule == "presets" and not out.presets then
    errors[#errors + 1] = "a preset schedule needs presets; schedule dropped"
    out.schedule = false
  end
  if d.remote ~= nil then
    if not profile.remoteSensor then
      errors[#errors + 1] = "remote is beyond the profile; dropped"
    elseif type(d.remote) ~= "table" then
      errors[#errors + 1] = "remote must be { timeoutS, resendS }; ignored"
    else
      unknown(errors, "remote.", d.remote, { timeoutS = true, resendS = true })
      local r = { timeoutS = Caps.REMOTE_TIMEOUT_S }
      if d.remote.timeoutS ~= nil then
        if whole(d.remote.timeoutS) and d.remote.timeoutS > 0 then
          r.timeoutS = d.remote.timeoutS
        else
          errors[#errors + 1] = "remote.timeoutS must be a whole number of seconds above 0; ignored"
        end
      end
      if d.remote.resendS ~= nil then
        if whole(d.remote.resendS) and d.remote.resendS > 0 then
          r.resendS = d.remote.resendS
        else
          errors[#errors + 1] = "remote.resendS must be a whole number of seconds above 0; ignored"
        end
      end
      out.remote = r
    end
  end
  if d.presetFields ~= nil then
    if not out.presets then
      errors[#errors + 1] = "presetFields needs presets; dropped"
    elseif type(d.presetFields) ~= "table" then
      errors[#errors + 1] = "presetFields must be a list of { id, label, items }; ignored"
    else
      out.presetFields = {}
      for i, f in ipairs(d.presetFields) do
        local items = type(f) == "table" and names(f.items)
        if items and type(f.id) == "string" and f.id ~= "" and type(f.label) == "string" then
          out.presetFields[#out.presetFields + 1] = { id = f.id, label = f.label, items = items }
        else
          errors[#errors + 1] = string.format("presetFields item %d must be { id, label, items }; dropped", i)
        end
      end
    end
  end
  if d.extras ~= nil then
    if not profile.extras then
      errors[#errors + 1] = "extras is beyond the profile; dropped"
    else
      out.extras = extras(errors, d.extras)
    end
  end
  out.feedback = { waitMs = Caps.WAIT_MS }
  if d.feedback ~= nil then
    if type(d.feedback) ~= "table" then
      errors[#errors + 1] = "feedback must be { waitMs, retryMs }; ignored"
    else
      unknown(errors, "feedback.", d.feedback, { waitMs = true, retryMs = true })
      if d.feedback.waitMs ~= nil then
        if whole(d.feedback.waitMs) then
          out.feedback.waitMs = d.feedback.waitMs
        else
          errors[#errors + 1] = "feedback.waitMs must be a whole number of ms; ignored"
        end
      end
      if d.feedback.retryMs ~= nil then
        if whole(d.feedback.retryMs) and d.feedback.retryMs > 0 then
          out.feedback.retryMs = d.feedback.retryMs
        else
          errors[#errors + 1] = "feedback.retryMs must be a whole number of ms above 0; ignored"
        end
      end
    end
  end
  return out, errors
end

--- Whether two checked values are the same, compared all the way down.
--- @param a any
--- @param b any
--- @return boolean
function Caps.same(a, b)
  if a == b then
    return true
  end
  if type(a) ~= "table" or type(b) ~= "table" then
    return false
  end
  for k, v in pairs(a) do
    if not Caps.same(v, b[k]) then
      return false
    end
  end
  for k in pairs(b) do
    if a[k] == nil then
      return false
    end
  end
  return true
end

--- The humidity setpoint kinds a device has.
--- @param device ThermostatDevice
--- @return ThermostatHumidityKind[]
function Caps.humidityKinds(device)
  return device.humidity and device.humidity.setpoints and HUMIDITY_SETPOINTS[device.humidity.setpoints] or {}
end

--- Whether a device has a setpoint kind.
--- @param device ThermostatDevice
--- @param kind ThermostatSetpointKind|ThermostatHumidityKind
--- @return boolean
function Caps.hasKind(device, kind)
  return device.ranges[kind] ~= nil or device.humidityRanges[kind] ~= nil
end

--- A range as the proxy is told it: its ends moved inward onto each scale's resolution, so a told bound never
--- lies outside what the device takes.
--- @param r ThermostatRange
--- @param res ThermostatResolution
--- @return ThermostatBounds
function Caps.bounds(r, res)
  local minF, maxF = Scale.c2f(r.min), Scale.c2f(r.max)
  local b = {
    minC = Scale.ceilTo(r.min, res.c),
    maxC = Scale.floorTo(r.max, res.c),
    minF = Scale.ceilTo(minF, res.f),
    maxF = Scale.floorTo(maxF, res.f),
  }
  -- A range narrower than a resolution keeps its ends rounded.
  if b.minC > b.maxC then
    b.minC, b.maxC = Scale.roundTo(r.min, res.c), Scale.roundTo(r.max, res.c)
  end
  if b.minF > b.maxF then
    b.minF, b.maxF = Scale.roundTo(minF, res.f), Scale.roundTo(maxF, res.f)
  end
  return b
end

-----------------------------------------------------------------------------------------------------
-- What the proxy is told
-----------------------------------------------------------------------------------------------------

--- @param v boolean
--- @return string
local function bool(v)
  return v and "True" or "False"
end

--- @param list string[]|nil
--- @return string
local function csv(list)
  return table.concat(list or {}, ",")
end

--- CAN_HEAT, CAN_COOL, CAN_AUTO and HAS_SINGLE_SETPOINT for a model and its modes.
--- @param model ThermostatSetpoints
--- @param hvacModes string[]
--- @return boolean canHeat
--- @return boolean canCool
--- @return boolean canAuto
--- @return boolean single
function Caps.model(model, hvacModes)
  if model == "single" then
    return false, false, false, true
  elseif model == "heat" then
    return true, false, false, false
  elseif model == "cool" then
    return false, true, false, false
  end
  return true, true, has(hvacModes, "Auto"), false
end

--- The static capabilities of a driver.xml, derived from the profile, in the order the build writes them.
--- Each value the proxy is told at runtime corrects these; the lists of states are read from here only.
--- @param profile ThermostatProfile A checked profile.
--- @return ThermostatCapRow[]
function Caps.static(profile)
  local canHeat, canCool, canAuto, single = Caps.model(profile.setpoints[1], profile.hvacModes)
  local res = Scale.resolution(Caps.STEP)
  local b = Caps.bounds({ min = Caps.RANGE_MIN, max = Caps.RANGE_MAX }, res)
  local t = Caps.bounds({ min = Caps.TEMPERATURE_MIN, max = Caps.TEMPERATURE_MAX }, res)
  local rows = {}
  --- @param key string
  --- @param value string|number
  local function row(key, value)
    rows[#rows + 1] = { key = key, value = type(value) == "number" and Scale.format(value) or value }
  end
  row("has_connection_status", "True")
  row("can_inc_dec_setpoints", "True")
  row("can_change_scale", "True")
  row("has_vacation_mode", "False")
  row("can_lock_buttons", "False")
  row("can_calibrate", "False")
  row("has_temperature", "True")
  row("has_outdoor_temperature", bool(profile.outdoor))
  row("has_humidity", bool(profile.humidity))
  row("can_humidify", "False")
  row("can_dehumidify", "False")
  row("has_remote_sensor", bool(profile.remoteSensor ~= nil))
  row("has_extras", bool(profile.extras))
  row("can_heat", bool(canHeat))
  row("can_cool", bool(canCool))
  row("can_do_auto", bool(canAuto))
  row("has_single_setpoint", bool(single))
  row("hvac_modes", csv(profile.hvacModes))
  row("hvac_states", csv(profile.hvacStates))
  row("fan_modes", csv(profile.fanModes))
  row("fan_states", csv(profile.fanStates))
  row("hold_modes", csv(profile.holdModes))
  row("humidity_modes", csv(profile.humidityModes))
  row("humidity_states", csv(profile.humidityStates))
  row("can_preset", bool(profile.presets))
  row("can_preset_schedule", bool(profile.schedule == "presets"))
  row("scheduling", bool(profile.schedule == "entries"))
  row("current_temperature_min_c", t.minC)
  row("current_temperature_max_c", t.maxC)
  row("current_temperature_min_f", t.minF)
  row("current_temperature_max_f", t.maxF)
  row("current_temperature_resolution_c", res.c)
  row("current_temperature_resolution_f", res.f)
  row("outdoor_temperature_resolution_c", res.c)
  row("outdoor_temperature_resolution_f", res.f)
  for _, kind in ipairs({ "heat", "cool", "single" }) do
    row("setpoint_" .. kind .. "_min_c", b.minC)
    row("setpoint_" .. kind .. "_max_c", b.maxC)
    row("setpoint_" .. kind .. "_min_f", b.minF)
    row("setpoint_" .. kind .. "_max_f", b.maxF)
    row("setpoint_" .. kind .. "_resolution_c", res.c)
    row("setpoint_" .. kind .. "_resolution_f", res.f)
  end
  row("setpoint_heatcool_deadband_c", 0)
  row("setpoint_heatcool_deadband_f", 0)
  for _, kind in ipairs({ "humidify", "dehumidify" }) do
    row("setpoint_" .. kind .. "_min", 0)
    row("setpoint_" .. kind .. "_max", 100)
    row("setpoint_" .. kind .. "_resolution", 1)
  end
  row("setpoint_humidity_deadband", Caps.HUMIDITY_DEADBAND)
  return rows
end

--- driver.xml's schedule_default element for schedule "entries": one schedule_day_info block, setpoints in
--- tenths of a degree Celsius. The proxy shows no entry the device reports while there is more than one block.
--- @param profile ThermostatProfile A checked profile.
--- @param indent string The element's own indent.
--- @return string|nil
function Caps.scheduleDefault(profile, indent)
  local d = profile.scheduleDefault
  if profile.schedule ~= "entries" or not d then
    return nil
  end
  --- @param c number
  --- @return string
  local function tenths(c)
    return tostring(math.floor(c * 10 + 0.5))
  end
  local attrs =
    string.format('Entries="%d" DefaultHeat="%s" DefaultCool="%s"', d.entries, tenths(d.heat), tenths(d.cool))
  local lines = {
    "<schedule_default " .. attrs .. ">",
    indent .. "  <schedule_day_info " .. attrs .. ">",
  }
  for i = 1, d.entries do
    lines[#lines + 1] = string.format(
      '%s    <schedule_entry Name="%s" Time="%d" Enabled="True" Heat="%s" Cool="%s" />',
      indent,
      d.names[i]:gsub("&", "&amp;"):gsub('"', "&quot;"):gsub("<", "&lt;"),
      d.minutes[i],
      tenths(d.heat),
      tenths(d.cool)
    )
  end
  lines[#lines + 1] = indent .. "  </schedule_day_info>"
  lines[#lines + 1] = indent .. "</schedule_default>"
  return table.concat(lines, "\n")
end

--- The full dynamic set the proxy is told for a device: every key, every time.
--- @param device ThermostatDevice A checked device.
--- @param profile ThermostatProfile A checked profile.
--- @return ThermostatDynamicCaps
function Caps.dynamic(device, profile)
  local canHeat, canCool, canAuto, single = Caps.model(device.setpoints, device.hvacModes)
  local res = Scale.resolution(device.step)
  local tres = Scale.resolution(device.temperatureStep)
  local humidityKinds = set(Caps.humidityKinds(device))
  --- @type ThermostatDynamicCaps
  local caps = {
    CAN_HEAT = canHeat,
    CAN_COOL = canCool,
    CAN_AUTO = canAuto,
    HAS_SINGLE_SETPOINT = single,
    CAN_CHANGE_SCALE = true,
    HAS_TEMPERATURE = true,
    HAS_OUTDOOR_TEMPERATURE = device.outdoor,
    HAS_HUMIDITY = device.humidity ~= nil and device.humidity.current,
    CAN_HUMIDIFY = humidityKinds.humidify == true,
    CAN_DEHUMIDIFY = humidityKinds.dehumidify == true,
    HAS_EXTRAS = device.extras ~= nil and #device.extras > 0,
    CAN_PRESET = device.presets,
    CAN_PRESET_SCHEDULE = profile.schedule == "presets" and device.schedule,
    HAS_SCHEDULE = profile.schedule == "entries" and device.schedule,
    TEMPERATURE_RESOLUTION_C = tres.c,
    TEMPERATURE_RESOLUTION_F = tres.f,
    TEMPERATURE_MIN_C = Caps.TEMPERATURE_MIN,
    TEMPERATURE_MAX_C = Caps.TEMPERATURE_MAX,
    TEMPERATURE_MIN_F = Scale.c2f(Caps.TEMPERATURE_MIN),
    TEMPERATURE_MAX_F = Scale.c2f(Caps.TEMPERATURE_MAX),
  }
  if device.outdoor then
    caps.OUTDOOR_TEMPERATURE_RESOLUTION_C = tres.c
    caps.OUTDOOR_TEMPERATURE_RESOLUTION_F = tres.f
  end
  for kind, r in pairs(device.ranges) do
    local b = Caps.bounds(r, res)
    local key = kind:upper() .. "_SETPOINT_"
    caps[key .. "MIN_C"], caps[key .. "MAX_C"] = b.minC, b.maxC
    caps[key .. "MIN_F"], caps[key .. "MAX_F"] = b.minF, b.maxF
    caps[key .. "RESOLUTION_C"], caps[key .. "RESOLUTION_F"] = res.c, res.f
  end
  if device.setpoints == "dual" then
    local db = device.deadband or 0
    caps.HEATCOOL_SETPOINTS_DEADBAND_C = Scale.ceilTo(db, res.c)
    caps.HEATCOOL_SETPOINTS_DEADBAND_F = Scale.ceilTo(Scale.deltaF(db), res.f)
  end
  for kind, r in pairs(device.humidityRanges) do
    local key = kind:upper() .. "_SETPOINT_"
    caps[key .. "MIN"], caps[key .. "MAX"], caps[key .. "RESOLUTION"] = math.ceil(r.min), math.floor(r.max), 1
  end
  if humidityKinds.humidify and humidityKinds.dehumidify then
    caps.HUMIDITY_SETPOINTS_DEADBAND = device.humidity.deadband
  end
  return caps
end

--- The hold modes the proxy is told for a device.
--- @param device ThermostatDevice
--- @param profile ThermostatProfile
--- @param hasEvents boolean
--- @return string[]
function Caps.holdModes(device, profile, hasEvents)
  if profile.holds == "library" then
    return Holds.libraryModes(hasEvents and device.schedule)
  end
  return device.holdModes
end

return Caps
