--- The thermostat's facts: the checks and defaults of the profile and of each device, the profile drawn from
--- driver.xml's static capabilities and held to them, and the dynamic set the proxy is told. Pure.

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

local SETPOINT_MODELS = { single = true, heat = true, cool = true, dual = true, none = true }

--- The setpoint kinds each model has.
--- @type table<ThermostatSetpoints, ThermostatSetpointKind[]>
Caps.KINDS = {
  single = { "single" },
  heat = { "heat" },
  cool = { "cool" },
  dual = { "heat", "cool" },
  none = {},
}

local HUMIDITY_SETPOINTS =
  { humidify = { "humidify" }, dehumidify = { "dehumidify" }, both = { "humidify", "dehumidify" } }

local PROFILE_BOOLEANS = {
  humidity = true,
  outdoor = true,
  presets = true,
  customFanModes = true,
  customHumidityModes = true,
  humidityOnly = true,
  misreportHumidityAsTemperature = true,
}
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
  ranges = true,
  schedule = true,
  scheduleDefault = true,
  holds = true,
  extras = true,
}

local DEVICE_FIELDS = {
  setpoints = true,
  ranges = true,
  step = true,
  temperatureStep = true,
  reportScale = true,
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

--- @param errors string[]
--- @param sections any
--- @param where string What each error names first.
--- @param taken table<string, boolean>|nil Ids already used.
--- @return ThermostatExtraSection[]
local function extras(errors, sections, where, taken)
  if type(sections) ~= "table" then
    errors[#errors + 1] = where .. "extras must be a list of sections; ignored"
    return {}
  end
  local out, ids = {}, {}
  for id in pairs(taken or {}) do
    ids[id] = true
  end
  for i, s in ipairs(sections) do
    if type(s) ~= "table" or type(s.label) ~= "string" or type(s.objects) ~= "table" then
      errors[#errors + 1] = string.format("%sextras section %d must be { label, objects }; dropped", where, i)
    else
      local section = { label = s.label, objects = {} }
      for j, o in ipairs(s.objects) do
        local at = string.format("%sextras section %d object %d", where, i, j)
        if type(o) ~= "table" or not EXTRA_TYPES[o.type] then
          errors[#errors + 1] = at .. " has no known type; dropped"
        elseif type(o.id) ~= "string" or o.id == "" or ids[o.id] then
          errors[#errors + 1] = at .. " needs an id no other object has; dropped"
        elseif type(o.label) ~= "string" then
          errors[#errors + 1] = at .. " needs a label; dropped"
        elseif o.type == "list" and not names(o.items) then
          errors[#errors + 1] = at .. " is a list without items; dropped"
        elseif
          (o.type == "number" or o.type == "slider")
          and not (Scale.finite(o.min) and Scale.finite(o.max) and positive(o.res) and o.min <= o.max)
        then
          errors[#errors + 1] = at .. " needs min, max and res; dropped"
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

--- Check the whole proxy surface and fill its defaults; the api itself is Thermostat.new's to check.
--- @param p table|nil
--- @return ThermostatCaps|nil profile Nil with the errors.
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
  --- @type ThermostatCaps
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
  out.extras = false
  if type(p.extras) == "boolean" then
    out.extras = p.extras
  elseif type(p.extras) == "table" then
    out.extras = extras(errors, p.extras, "profile.")
  elseif p.extras ~= nil then
    errors[#errors + 1] = "profile.extras must be true, false or a list of sections"
  end
  if p.ranges ~= nil then
    if type(p.ranges) ~= "table" then
      errors[#errors + 1] = "profile.ranges must be a table of { min, max } by setpoint kind"
    else
      out.ranges = {}
      for _, kind in ipairs(sortedKeys(p.ranges)) do
        local r = range(p.ranges[kind])
        if not (kind == "heat" or kind == "cool" or kind == "single") then
          errors[#errors + 1] = string.format("profile.ranges.%s is not a setpoint kind", kind)
        elseif not r then
          errors[#errors + 1] = string.format("profile.ranges.%s must be { min, max } in Celsius", kind)
        else
          out.ranges[kind] = r
        end
      end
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
    if not out.humidityOnly and (not out[k] or #out[k] == 0) then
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

--- A setpoint kind's default range: the profile's, else 5 to 35.
--- @param profile ThermostatCaps A checked profile.
--- @param kind ThermostatSetpointKind
--- @return ThermostatRange
function Caps.range(profile, kind)
  local r = profile.ranges and profile.ranges[kind]
  if r then
    return { min = r.min, max = r.max }
  end
  return { min = Caps.RANGE_MIN, max = Caps.RANGE_MAX }
end

-----------------------------------------------------------------------------------------------------
-- driver.xml
-----------------------------------------------------------------------------------------------------

--- What a driver gives Thermostat.new: what driver.xml can't hold.
local GIVEN_FIELDS = {
  api = true,
  proxy = true,
  outputs = true,
  remoteSensor = true,
  setpoints = true,
  holds = true,
  extras = true,
  customFanModes = true,
  customHumidityModes = true,
  misreportHumidityAsTemperature = true,
}

--- The profile fields driver.xml holds, each by the capability that holds it.
local IN_DRIVER_XML = {
  humidity = "has_humidity",
  humidityOnly = "has_temperature",
  outdoor = "has_outdoor_temperature",
  presets = "can_preset",
  schedule = "can_preset_schedule or scheduling",
  scheduleDefault = "schedule_default",
  ranges = "setpoint_heat_min_c, setpoint_heat_max_c and the cool and single ones",
  hvacModes = "hvac_modes",
  hvacStates = "hvac_states",
  fanModes = "fan_modes",
  fanStates = "fan_states",
  holdModes = "hold_modes",
  humidityModes = "humidity_modes",
  humidityStates = "humidity_states",
}

--- The capability each list is read from.
local LIST_CAPS = {
  hvacModes = "hvac_modes",
  hvacStates = "hvac_states",
  fanModes = "fan_modes",
  fanStates = "fan_states",
  holdModes = "hold_modes",
  humidityModes = "humidity_modes",
  humidityStates = "humidity_states",
}

--- Check what a driver gives Thermostat.new. An error is the driver's own, so Thermostat.new raises with it.
--- @param p table
--- @return ThermostatProfile given With the proxy binding's default.
--- @return string[] errors
function Caps.given(p)
  local errors = {}
  for _, k in ipairs(sortedKeys(p)) do
    if IN_DRIVER_XML[k] then
      errors[#errors + 1] = string.format("profile.%s is driver.xml's: declare %s there", k, IN_DRIVER_XML[k])
    elseif not GIVEN_FIELDS[k] then
      errors[#errors + 1] = string.format("profile.%s is not a field this version knows", k)
    end
  end
  if p.proxy ~= nil and not (whole(p.proxy) and p.proxy > 0) then
    errors[#errors + 1] = "profile.proxy must be a binding id"
  end
  if p.remoteSensor ~= nil and not (whole(p.remoteSensor) and p.remoteSensor > 0) then
    errors[#errors + 1] = "profile.remoteSensor must be a binding id"
  end
  if p.outputs ~= nil then
    if type(p.outputs) ~= "table" then
      errors[#errors + 1] = "profile.outputs must be { temperature, humidity } binding ids"
    else
      for _, name in ipairs({ "temperature", "humidity" }) do
        local id = p.outputs[name]
        if id ~= nil and not (whole(id) and id > 0) then
          errors[#errors + 1] = string.format("profile.outputs.%s must be a binding id", name)
        end
      end
    end
  end
  if p.holds ~= nil and p.holds ~= "device" and p.holds ~= "library" then
    errors[#errors + 1] = 'profile.holds must be "device" or "library"'
  end
  for _, k in ipairs({ "customFanModes", "customHumidityModes", "misreportHumidityAsTemperature" }) do
    if p[k] ~= nil and type(p[k]) ~= "boolean" then
      errors[#errors + 1] = string.format("profile.%s must be true or false", k)
    end
  end
  if type(p.extras) == "boolean" then
    errors[#errors + 1] = "profile.extras takes the driver's own sections; declare has_extras in driver.xml"
  elseif p.extras ~= nil then
    extras(errors, p.extras, "profile.")
  end
  if p.setpoints ~= nil then
    if type(p.setpoints) ~= "table" then
      errors[#errors + 1] = "profile.setpoints must be a list of setpoint models"
    else
      for _, model in ipairs(p.setpoints) do
        if not SETPOINT_MODELS[model] then
          errors[#errors + 1] = string.format("profile.setpoints has %q, not a setpoint model", tostring(model))
        end
      end
    end
  end
  local out = {}
  for k, v in pairs(p) do
    out[k] = v
  end
  out.proxy = p.proxy or Caps.PROXY
  return out, errors
end

--- @param s string
--- @return string
local function unescape(s)
  return (s:gsub("&quot;", '"'):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&apos;", "'"):gsub("&amp;", "&"))
end

--- @param attrs string
--- @param name string
--- @return string|nil
local function attr(attrs, name)
  return attrs:match("%f[%w]" .. name .. '%s*=%s*"([^"]*)"')
end

--- schedule_default's inner XML as Caps.profile takes a scheduleDefault: one schedule_day_info block, setpoints in
--- tenths of a degree Celsius.
--- @param errors string[]
--- @param inner string
--- @return table|nil
local function scheduleOf(errors, inner)
  local blocks = 0
  for _ in inner:gmatch("<schedule_day_info[%s>]") do
    blocks = blocks + 1
  end
  if blocks ~= 1 then
    errors[#errors + 1] = string.format(
      "driver.xml's schedule_default needs one schedule_day_info, not %d: the proxy shows no entry the device"
        .. " reports while there is more than one",
      blocks
    )
    return nil
  end
  local attrs = inner:match("<schedule_day_info([^>]*)>") or ""
  local heat, cool = tonumber(attr(attrs, "DefaultHeat")), tonumber(attr(attrs, "DefaultCool"))
  local d = {
    entries = tonumber(attr(attrs, "Entries")),
    heat = heat and heat / 10,
    cool = cool and cool / 10,
    names = {},
    minutes = {},
  }
  for entry in inner:gmatch("<schedule_entry([^>]*)>") do
    d.names[#d.names + 1] = unescape(attr(entry, "Name") or "")
    d.minutes[#d.minutes + 1] = tonumber(attr(entry, "Time"))
  end
  if d.entries and #d.names ~= d.entries then
    errors[#errors + 1] =
      string.format('driver.xml\'s schedule_day_info says Entries="%d" and has %d schedule_entry', d.entries, #d.names)
  end
  return d
end

--- The whole profile Caps.profile checks: the driver's, and what driver.xml's capabilities hold.
--- @param given ThermostatProfile What Caps.given returned.
--- @param read fun(key: string): string A capability as driver.xml declares it, "" for one it lacks.
--- @return table profile
--- @return string[] errors
function Caps.fromDriverXml(given, read)
  local errors = {}
  --- @param key string
  --- @return boolean
  local function flag(key)
    local v = read(key)
    if v:lower() == "true" then
      return true
    elseif v:lower() == "false" then
      return false
    end
    errors[#errors + 1] = v == "" and string.format("driver.xml has no %s: it must be True or False", key)
      or string.format("driver.xml's %s is %s: it must be True or False", key, v)
    return false
  end
  local p = {}
  for k, v in pairs(given) do
    p[k] = v
  end
  p.humidity = flag("has_humidity")
  p.humidityOnly = not flag("has_temperature") and p.humidity
  if given.misreportHumidityAsTemperature and not p.humidityOnly then
    errors[#errors + 1] = "profile.misreportHumidityAsTemperature is for a humidity-only proxy, so driver.xml's"
      .. " has_temperature must be False and has_humidity True; ignored"
    p.misreportHumidityAsTemperature = nil
  end
  p.outdoor = flag("has_outdoor_temperature")
  p.presets = flag("can_preset")
  local presetSchedule, scheduling = flag("can_preset_schedule"), flag("scheduling")
  if presetSchedule and scheduling then
    errors[#errors + 1] = "driver.xml's can_preset_schedule and scheduling are both True: a thermostat has one schedule"
  end
  p.schedule = presetSchedule and "presets" or scheduling and "entries" or nil
  if p.schedule == "entries" then
    p.scheduleDefault = scheduleOf(errors, read("schedule_default"))
  end
  local single, heat, cool = flag("has_single_setpoint"), flag("can_heat"), flag("can_cool")
  local model = single and "single" or heat and cool and "dual" or heat and "heat" or cool and "cool" or nil
  if p.humidityOnly then
    if
      model
      or #(given.setpoints or {}) > 0
      or p.outdoor
      or given.remoteSensor
      or (given.outputs and given.outputs.temperature)
    then
      errors[#errors + 1] = "a humidity-only proxy cannot declare a temperature control or binding"
      p.setpoints = nil
    else
      p.setpoints = { "none" }
    end
  elseif model then
    p.setpoints = { model }
    for _, other in ipairs(given.setpoints or {}) do
      if not has(p.setpoints, other) then
        p.setpoints[#p.setpoints + 1] = other
      end
    end
  else
    p.setpoints = nil
    errors[#errors + 1] = "driver.xml's can_heat, can_cool and has_single_setpoint are all False: it names no setpoint"
  end
  p.ranges = {}
  for _, kind in ipairs({ "heat", "cool", "single" }) do
    local lo = tonumber(read("setpoint_" .. kind .. "_min_c"))
    local hi = tonumber(read("setpoint_" .. kind .. "_max_c"))
    if lo and hi then
      p.ranges[kind] = { min = lo, max = hi }
    else
      errors[#errors + 1] =
        string.format("driver.xml needs setpoint_%s_min_c and setpoint_%s_max_c, in Celsius", kind, kind)
    end
  end
  for _, field in ipairs(sortedKeys(LIST_CAPS)) do
    local v = read(LIST_CAPS[field])
    if v ~= "" then
      local list = {}
      for name in v:gmatch("[^,]+") do
        list[#list + 1] = name:match("^%s*(.-)%s*$")
      end
      p[field] = list
    end
  end
  if given.holds == "library" then
    p.holdModes = nil
  end
  local hasExtras = flag("has_extras")
  if type(given.extras) == "table" and not hasExtras then
    errors[#errors + 1] = "profile.extras gives the driver's own sections, so driver.xml's has_extras must be True"
  end
  p.extras = hasExtras and (given.extras or true) or false
  return p, errors
end

--- @param a string What driver.xml declares.
--- @param b string What the profile needs.
--- @return boolean
local function same(a, b)
  if a == b then
    return true
  end
  local la, lb = a:lower(), b:lower()
  if (la == "true" or la == "false") and la == lb then
    return true
  end
  local na, nb = tonumber(a), tonumber(b)
  if na and nb then
    return math.abs(na - nb) < 1e-9
  end
  return (a:gsub("%s*,%s*", ",")) == b
end

--- driver.xml's capabilities, held to every one the profile drawn from them needs.
--- @param profile ThermostatCaps A checked profile.
--- @param read fun(key: string): string
--- @return string[] errors
function Caps.compare(profile, read)
  local errors = {}
  for _, row in ipairs(Caps.expected(profile)) do
    local actual = read(row.key)
    if not same(actual, row.value) then
      if actual == "" then
        errors[#errors + 1] = string.format("driver.xml has no %s: it must be %s", row.key, row.value)
      elseif row.value == "" then
        errors[#errors + 1] = string.format("driver.xml's %s is %s: it must be empty", row.key, actual)
      else
        errors[#errors + 1] = string.format("driver.xml's %s is %s: it must be %s", row.key, actual, row.value)
      end
    end
  end
  return errors
end

--- The profile a driver runs on: what it gave and what driver.xml's capabilities hold, checked, with every
--- capability held to what that profile needs.
--- @param given ThermostatProfile What Caps.given returned.
--- @param read fun(key: string): string
--- @return ThermostatCaps|nil profile Nil when the errors leave no thermostat to run.
--- @return string[] errors
function Caps.load(given, read)
  local drawn, errors = Caps.fromDriverXml(given, read)
  local checked, more = Caps.profile(drawn)
  for _, err in ipairs(more) do
    for field, cap in pairs(IN_DRIVER_XML) do
      err = err:gsub("profile%." .. field .. "%f[^%w]", "driver.xml's " .. cap)
    end
    errors[#errors + 1] = err
  end
  if checked then
    for _, err in ipairs(Caps.compare(checked, read)) do
      errors[#errors + 1] = err
    end
  end
  return checked, errors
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

--- Check a connection's facts against the profile and fill their defaults. Nothing here refuses the device
--- whole: a field that fails is logged and takes its default, and a fact beyond the profile is dropped.
--- @param d table|nil
--- @param profile ThermostatCaps A checked profile.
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
  elseif d.setpoints ~= nil or #profile.setpoints > 1 then
    errors[#errors + 1] =
      string.format("setpoints %q is not one of the profile's; taken as %q", tostring(d.setpoints), out.setpoints)
  end
  out.step = step(errors, d.step, "step", Caps.STEP)
  out.reportScale = (d.reportScale == "F" or d.reportScale == "C") and d.reportScale or nil
  if d.reportScale ~= nil and out.reportScale == nil then
    errors[#errors + 1] = 'reportScale must be "C" or "F"; ignored'
  end
  out.temperatureStep = step(errors, d.temperatureStep, "temperatureStep", Caps.STEP)
  out.ranges = {}
  local given = type(d.ranges) == "table" and d.ranges or {}
  if d.ranges ~= nil and type(d.ranges) ~= "table" then
    errors[#errors + 1] = "ranges must be a table of { min, max } by setpoint kind; ignored"
  end
  for _, kind in ipairs(Caps.KINDS[out.setpoints]) do
    local r = given[kind] ~= nil and range(given[kind]) or nil
    if given[kind] ~= nil and not r then
      errors[#errors + 1] = string.format("ranges.%s must be { min, max } in Celsius; taken as the default", kind)
    end
    out.ranges[kind] = r or Caps.range(profile, kind)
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
  out.hvacModes = modes(errors, d, "hvacModes", profile.hvacModes) or profile.hvacModes or {}
  if not profile.humidityOnly and #out.hvacModes == 0 then
    errors[#errors + 1] = "hvacModes is empty; taken as the profile's"
    out.hvacModes = profile.hvacModes
  end
  out.fanModes = modes(errors, d, "fanModes", profile.fanModes, nil, profile.customFanModes) or profile.fanModes or {}
  out.humidityModes = modes(
    errors,
    d,
    "humidityModes",
    profile.humidityModes,
    nil,
    profile.humidity and profile.customHumidityModes
  ) or profile.humidityModes or {}
  if profile.holds == "library" then
    if d.holdModes ~= nil then
      errors[#errors + 1] = 'holdModes is the library\'s own under holds "library"; ignored'
    end
  else
    local holds = { Holds.OFF }
    for _, mode in ipairs(modes(errors, d, "holdModes", profile.holdModes, Holds.name) or profile.holdModes) do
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
      unknown(errors, "humidity.", d.humidity, { current = true, setpoints = true, deadband = true, step = true })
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
      h.step = 1
      if d.humidity.step ~= nil then
        if whole(d.humidity.step) and d.humidity.step >= 1 then
          h.step = d.humidity.step
        else
          errors[#errors + 1] = "humidity.step must be a whole percent of 1 or more; ignored"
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
      local taken = {}
      for _, section in ipairs(type(profile.extras) == "table" and profile.extras or {}) do
        for _, o in ipairs(section.objects) do
          taken[o.id] = true
        end
      end
      out.extras = extras(errors, d.extras, "", taken)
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
  if model == "none" then
    return false, false, false, false
  elseif model == "single" then
    return false, false, false, true
  elseif model == "heat" then
    return true, false, false, false
  elseif model == "cool" then
    return false, true, false, false
  end
  return true, true, has(hvacModes, "Auto"), false
end

--- Every static capability driver.xml declares for the profile, in its order. Each value the proxy is told at
--- runtime corrects these; the lists of states are read from here only.
--- @param profile ThermostatCaps A checked profile.
--- @return ThermostatCapRow[]
function Caps.expected(profile)
  local canHeat, canCool, canAuto, single = Caps.model(profile.setpoints[1], profile.hvacModes)
  local res = Scale.resolution(Caps.STEP)
  local t = Caps.bounds({ min = Caps.TEMPERATURE_MIN, max = Caps.TEMPERATURE_MAX }, res)
  local rows = {}
  --- @param key string
  --- @param value string|number
  local function row(key, value)
    rows[#rows + 1] = { key = key, value = type(value) == "number" and Scale.format(value) or value }
  end
  row("has_connection_status", "True")
  row("can_inc_dec_setpoints", "True")
  row("can_change_scale", bool(not profile.humidityOnly))
  row("has_vacation_mode", "False")
  row("can_lock_buttons", "False")
  row("can_calibrate", "False")
  row("has_temperature", bool(not profile.humidityOnly))
  row("has_outdoor_temperature", bool(profile.outdoor))
  row("has_humidity", bool(profile.humidity))
  row("can_humidify", "False")
  row("can_dehumidify", "False")
  row("has_remote_sensor", bool(profile.remoteSensor ~= nil))
  row("has_extras", bool(profile.extras ~= false))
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
    local b = Caps.bounds(Caps.range(profile, kind), res)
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

--- The full dynamic set the proxy is told for a device: every key, every time.
--- @param device ThermostatDevice A checked device.
--- @param profile ThermostatCaps A checked profile.
--- @return ThermostatDynamicCaps
function Caps.dynamic(device, profile)
  local canHeat, canCool, canAuto, single = Caps.model(device.setpoints, device.hvacModes)
  local res = Scale.resolution(device.step)
  local tres = Scale.resolution(device.temperatureStep)
  local humidityKinds = set(Caps.humidityKinds(device))
  local hasHumidity = device.humidity ~= nil and device.humidity.current
  --- @type ThermostatDynamicCaps
  local caps = {
    CAN_HEAT = canHeat,
    CAN_COOL = canCool,
    CAN_AUTO = canAuto,
    HAS_SINGLE_SETPOINT = single,
    CAN_CHANGE_SCALE = not profile.humidityOnly,
    HAS_TEMPERATURE = not profile.humidityOnly or (profile.misreportHumidityAsTemperature and hasHumidity),
    HAS_OUTDOOR_TEMPERATURE = device.outdoor,
    HAS_HUMIDITY = hasHumidity,
    CAN_HUMIDIFY = humidityKinds.humidify == true,
    CAN_DEHUMIDIFY = humidityKinds.dehumidify == true,
    HAS_EXTRAS = (device.extras ~= nil and #device.extras > 0) or type(profile.extras) == "table",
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
    caps[key .. "MIN"], caps[key .. "MAX"], caps[key .. "RESOLUTION"] =
      math.ceil(r.min), math.floor(r.max), device.humidity.step
  end
  if humidityKinds.humidify and humidityKinds.dehumidify then
    caps.HUMIDITY_SETPOINTS_DEADBAND = device.humidity.deadband
  end
  return caps
end

--- The hold modes the proxy is told for a device.
--- @param device ThermostatDevice
--- @param profile ThermostatCaps
--- @param hasEvents boolean
--- @return string[]
function Caps.holdModes(device, profile, hasEvents)
  if profile.holds == "library" then
    return Holds.libraryModes(hasEvents and device.schedule)
  end
  return device.holdModes
end

return Caps
