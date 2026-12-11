--- Presets: the proxy keeps them and sends the whole list with SET_PRESETS; the library stores it, tells the
--- proxy the fields a preset may set, and turns a preset into the changes it asks of the device.
---
--- A preset is its field values as the proxy sent them, by field id, persisted under "Presets". A setpoint
--- field comes in both scales, and the Celsius one is read first.

local log = require("lib.logging")
local persist = require("lib.persist")
local Caps = require("lib.thermostat.caps")
local Scale = require("lib.thermostat.scale")

require("drivers-common-public.global.lib")

local KEY = "Presets"

--- @alias ThermostatPresetValues table<string, string>

--- @class ThermostatPresets
--- @field list table<string, ThermostatPresetValues> By name.
local Presets = {}
Presets.__index = Presets

--- @return ThermostatPresets
function Presets.new()
  local list = {}
  local stored = persist:get(KEY, {})
  if type(stored) == "table" then
    for name, fields in pairs(stored) do
      if type(name) == "string" and type(fields) == "table" then
        list[name] = fields
      end
    end
  end
  return setmetatable({ list = list }, Presets)
end

--- @param name string|nil
--- @return ThermostatPresetValues|nil
function Presets:get(name)
  return name ~= nil and self.list[name] or nil
end

--- A preset's values as one string, to tell an edit from a resend; nil for no preset.
--- @param fields ThermostatPresetValues|nil
--- @return string|nil
function Presets.signature(fields)
  if fields == nil then
    return nil
  end
  local keys = {}
  for k in pairs(fields) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = k .. "=" .. tostring(fields[k])
  end
  return table.concat(parts, ";")
end

--- The fields of one preset's preset_fields document.
--- @param raw string|nil
--- @return ThermostatPresetValues
local function parseFields(raw)
  if type(raw) ~= "string" or raw == "" then
    return {}
  end
  local ok, xml = pcall(C4.ParseXml, C4, raw)
  if not ok or type(xml) ~= "table" or xml.ChildNodes == nil then
    return {}
  end
  local fields = {}
  for _, field in pairs(xml.ChildNodes) do
    local a = field.Attributes
    if a and type(a.id) == "string" and type(a.value) == "string" and a.value ~= "" then
      fields[a.id] = a.value
    end
  end
  return fields
end

--- SET_PRESETS: the whole list, replacing the stored one. A preset that names a previous_name was renamed.
--- @param xmlText string|nil
--- @return table<string, string>|nil renames The new name of each renamed preset, by its old name; nil when the
---   list could not be read and the stored one stands.
--- @return table<string, ThermostatPresetValues> before The list before.
function Presets:replace(xmlText)
  local ok, xml = pcall(C4.ParseXml, C4, xmlText or "")
  if not ok or type(xml) ~= "table" then
    log:warn("SET_PRESETS carried no readable list; the stored presets stand")
    return nil, self.list
  end
  local before, list, renames = self.list, {}, {}
  for _, node in pairs(xml.ChildNodes or {}) do
    local a = node.Attributes or {}
    if type(a.name) == "string" and a.name ~= "" then
      local fields = parseFields(a.preset_fields)
      if next(fields) == nil then
        log:warn("preset %q sets no field; not stored", a.name)
      else
        list[a.name] = fields
      end
      if type(a.previous_name) == "string" and a.previous_name ~= "" and a.previous_name ~= a.name then
        renames[a.previous_name] = a.name
      end
    end
  end
  self.list = list
  local same = true
  for name, fields in pairs(list) do
    same = same and Presets.signature(fields) == Presets.signature(before[name])
  end
  for name in pairs(before) do
    same = same and list[name] ~= nil
  end
  if not same then
    persist:set(KEY, list)
  end
  return renames, before
end

--- A setpoint field in Celsius: its _c value, else its _f value converted.
--- @param fields ThermostatPresetValues
--- @param id string "heat_setpoint", "cool_setpoint" or "single_setpoint".
--- @return number|nil
local function celsius(fields, id)
  local c = tonumber(fields[id .. "_c"])
  if Scale.finite(c) then
    return c
  end
  local f = tonumber(fields[id .. "_f"])
  if Scale.finite(f) then
    return Scale.f2c(f)
  end
  return nil
end

--- @param list string[]|nil
--- @param v string|nil
--- @return boolean
local function has(list, v)
  for _, m in ipairs(list or {}) do
    if m == v then
      return true
    end
  end
  return false
end

--- What a preset asks of a device, before the device's step, range and deadband: the state aspects, and the
--- device's own preset fields. A field the device does not offer is left out.
--- @param fields ThermostatPresetValues
--- @param device ThermostatDevice
--- @return table<ThermostatAspect, string|number> changes
--- @return table<string, string> own
function Presets.changes(fields, device)
  local changes, own = {}, {}
  if has(device.hvacModes, fields.hvac_mode) then
    changes.hvacMode = fields.hvac_mode
  end
  if has(device.fanModes, fields.fan_mode) then
    changes.fanMode = fields.fan_mode
  end
  if has(device.humidityModes, fields.humidity_mode) then
    changes.humidityMode = fields.humidity_mode
  end
  local heat, cool = celsius(fields, "heat_setpoint"), celsius(fields, "cool_setpoint")
  if device.setpoints == "single" then
    local v = celsius(fields, "single_setpoint")
    if v == nil then
      if fields.hvac_mode == "Heat" then
        v = heat or cool
      else
        v = cool or heat
      end
    end
    changes.single = v
  else
    if device.ranges.heat then
      changes.heat = heat
    end
    if device.ranges.cool then
      changes.cool = cool
    end
  end
  for _, kind in ipairs({ "humidify", "dehumidify" }) do
    local v = tonumber(fields[kind .. "_setpoint"])
    if device.humidityRanges[kind] and Scale.finite(v) then
      changes[kind] = v
    end
  end
  for _, f in ipairs(device.presetFields or {}) do
    if has(f.items, fields[f.id]) then
      own[f.id] = fields[f.id]
    end
  end
  return changes, own
end

--- PRESET_FIELDS_CHANGED's document for a device: the fields a preset may set on it.
--- @param device ThermostatDevice
--- @return string
function Presets.fieldsXml(device)
  local parts = { "<preset_fields>" }
  local res = Scale.resolution(device.step)
  --- @param id string
  --- @param label string
  --- @param lo number
  --- @param hi number
  --- @param r number
  local function number(id, label, lo, hi, r)
    parts[#parts + 1] = string.format(
      '<field id="%s" type="number" label="%s" min="%s" max="%s" res="%s"/>',
      id,
      label,
      Scale.format(lo),
      Scale.format(hi),
      Scale.format(r)
    )
  end
  --- @param id string
  --- @param label string
  --- @param items string[]|nil
  local function list(id, label, items)
    if not items or #items == 0 then
      return
    end
    parts[#parts + 1] = string.format('<field id="%s" type="list" label="%s"><list>', XMLEncode(id), XMLEncode(label))
    for _, item in ipairs(items) do
      parts[#parts + 1] = string.format('<item text="%s" value="%s"/>', XMLEncode(item), XMLEncode(item))
    end
    parts[#parts + 1] = "</list></field>"
  end
  local labels = { single = "Setpoint", heat = "Heat Setpoint", cool = "Cool Setpoint" }
  for _, kind in ipairs({ "single", "heat", "cool" }) do
    local r = device.ranges[kind]
    if r then
      local b = Caps.bounds(r, res)
      number(kind .. "_setpoint_f", labels[kind], b.minF, b.maxF, res.f)
      number(kind .. "_setpoint_c", labels[kind], b.minC, b.maxC, res.c)
    end
  end
  list("hvac_mode", "HVAC Mode", device.hvacModes)
  list("fan_mode", "Fan Mode", device.fanModes)
  list("humidity_mode", "Humidity Mode", device.humidityModes)
  local hlabels = { humidify = "Humidify Setpoint", dehumidify = "Dehumidify Setpoint" }
  for _, kind in ipairs({ "humidify", "dehumidify" }) do
    local r = device.humidityRanges[kind]
    if r then
      number(kind .. "_setpoint", hlabels[kind], math.ceil(r.min), math.floor(r.max), device.humidity.step)
    end
  end
  for _, f in ipairs(device.presetFields or {}) do
    list(f.id, f.label, f.items)
  end
  parts[#parts + 1] = "</preset_fields>"
  return table.concat(parts)
end

return Presets
