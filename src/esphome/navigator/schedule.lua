--- A thermostat's schedule, read and written through its proxy. A thermostat that keeps presets has events: at a
--- weekday, hour and minute it takes a preset, a named set of setpoints. One that keeps no presets has slots instead:
--- each day the same few, each with its own time, heat and cool setpoints, and whether it is in use. Weekdays count
--- from 0 for Sunday.

--- @class ScheduleEvent
--- @field weekday integer The day it falls on.
--- @field hour integer The hour it starts.
--- @field minute integer The minute it starts.
--- @field preset string The preset it takes.

--- @class ScheduleSlot
--- @field weekday integer The day it falls on.
--- @field index integer Its place in the day.
--- @field name string Its name.
--- @field time integer Minutes after midnight.
--- @field enabled boolean Whether it is in use.
--- @field heat? integer In tenths of a kelvin.
--- @field cool? integer In tenths of a kelvin.

--- @class SchedulePreset
--- @field name string Its name.
--- @field fields table<string, string> By the field's id, as `heat_setpoint_f`.

local Schedule = {}

--- The days as the schedule shows them: Monday first, Sunday last.
Schedule.DAYS = {
  { weekday = 1, short = "Mon", name = "Monday" },
  { weekday = 2, short = "Tue", name = "Tuesday" },
  { weekday = 3, short = "Wed", name = "Wednesday" },
  { weekday = 4, short = "Thu", name = "Thursday" },
  { weekday = 5, short = "Fri", name = "Friday" },
  { weekday = 6, short = "Sat", name = "Saturday" },
  { weekday = 0, short = "Sun", name = "Sunday" },
}

--- A day's name by its weekday.
--- @param weekday integer From 0 for Sunday.
--- @return string name Empty for no such day.
function Schedule.dayName(weekday)
  for _, day in ipairs(Schedule.DAYS) do
    if day.weekday == weekday then
      return day.name
    end
  end
  return ""
end

--- Every node with a name, anywhere under a node, in order.
--- @param node C4XmlNode|nil The node.
--- @param name string The name.
--- @param found? C4XmlNode[] The nodes found so far.
--- @return C4XmlNode[] found Empty where there are none.
local function nodes(node, name, found)
  found = found or {}
  if type(node) ~= "table" then
    return found
  end
  if node.Name == name then
    table.insert(found, node)
  end
  for _, child in ipairs(node.ChildNodes or {}) do
    nodes(child, name, found)
  end
  return found
end

--- A document's tree.
--- @param xml string The document.
--- @return C4XmlNode|nil tree Nil for an empty or broken document.
local function parse(xml)
  if IsEmpty(xml) then
    return nil
  end
  local ok, tree = pcall(C4.ParseXml, C4, xml)
  return ok and type(tree) == "table" and tree or nil
end

--- What a node says of a name: its attribute, or a child of that name.
--- @param node C4XmlNode The node.
--- @param name string The attribute's or child's name.
--- @return string|nil value Nil where it has neither.
local function read(node, name)
  local value = (node.Attributes or {})[name]
  if value ~= nil then
    return tostring(value)
  end
  for _, child in ipairs(node.ChildNodes or {}) do
    if child.Name == name then
      return tostring(child.Value or "")
    end
  end
  return nil
end

--- A thermostat's presets, by name.
--- @param thermostat integer The thermostat.
--- @return SchedulePreset[] presets Empty where it keeps none.
function Schedule.presets(thermostat)
  local presets = {}
  for _, node in ipairs(nodes(parse(tostring(SendUIRequest(thermostat, "GET_PRESETS", {}) or "")), "preset")) do
    local name = read(node, "name")
    if not IsEmpty(name) then
      local preset = { name = name, fields = {} }
      -- The fields are a document of their own, carried in an attribute.
      local fields = parse(read(node, "preset_fields") or "")
      for _, field in ipairs(nodes(fields, "field")) do
        local id = read(field, "id")
        if id ~= nil then
          preset.fields[id] = read(field, "value") or ""
        end
      end
      table.insert(presets, preset)
    end
  end
  return presets
end

--- A thermostat's preset events, sorted by day and time.
--- @param thermostat integer The thermostat.
--- @return ScheduleEvent[] events Empty where it has none.
function Schedule.events(thermostat)
  local events = {}
  local xml = tostring(SendUIRequest(thermostat, "GET_PRESET_EVENTS", {}) or "")
  for _, node in ipairs(nodes(parse(xml), "event")) do
    local weekday, hour, minute =
      tonumber(read(node, "weekday")), tonumber(read(node, "hour")), tonumber(read(node, "minute"))
    local preset = read(node, "preset")
    if weekday ~= nil and hour ~= nil and minute ~= nil and preset ~= nil then
      table.insert(events, { weekday = weekday % 7, hour = hour, minute = minute, preset = preset })
    end
  end
  table.sort(events, function(a, b)
    if a.weekday ~= b.weekday then
      return a.weekday < b.weekday
    end
    if a.hour * 60 + a.minute ~= b.hour * 60 + b.minute then
      return a.hour * 60 + a.minute < b.hour * 60 + b.minute
    end
    return a.preset < b.preset
  end)
  return events
end

--- A thermostat's slots, sorted by day and index.
--- @param thermostat integer The thermostat.
--- @return ScheduleSlot[] slots Empty where it has none.
function Schedule.slots(thermostat)
  local slots = {}
  local xml = tostring(SendUIRequest(thermostat, "GET_SCHEDULE", {}) or "")
  for _, node in ipairs(nodes(parse(xml), "schedule_entry")) do
    local weekday, index = tonumber(read(node, "DayOfWeek")), tonumber(read(node, "EntryIndex"))
    if weekday ~= nil and index ~= nil then
      table.insert(slots, {
        weekday = weekday % 7,
        index = index,
        name = read(node, "EntryName") or "",
        time = tonumber(read(node, "EntryTime")) or 0,
        enabled = toboolean(read(node, "IsEnabled")),
        heat = tonumber(read(node, "HeatSetpoint")),
        cool = tonumber(read(node, "CoolSetpoint")),
      })
    end
  end
  table.sort(slots, function(a, b)
    if a.weekday ~= b.weekday then
      return a.weekday < b.weekday
    end
    return a.index < b.index
  end)
  return slots
end

--- The events or slots of one day.
--- @generic T : ScheduleEvent|ScheduleSlot
--- @param all T[] The events or slots.
--- @param weekday integer The day, from 0 for Sunday.
--- @return T[] found Those of the day, in their order.
function Schedule.of(all, weekday)
  local found = {}
  for _, entry in ipairs(all) do
    if entry.weekday == weekday then
      table.insert(found, entry)
    end
  end
  return found
end

--- A temperature in tenths of a kelvin, as a slot holds it, in the thermostat's scale.
--- @param tenths integer The temperature, in tenths of a kelvin.
--- @param fahrenheit boolean Whether the thermostat's scale is Fahrenheit.
--- @return number temperature In the thermostat's scale.
function Schedule.fromKelvin(tenths, fahrenheit)
  local celsius = (tenths - 2731.5) / 10
  return fahrenheit and celsius * 9 / 5 + 32 or celsius
end

--- A temperature in the thermostat's scale, in tenths of a kelvin.
--- @param value number The temperature, in the thermostat's scale.
--- @param fahrenheit boolean Whether the thermostat's scale is Fahrenheit.
--- @return integer tenths In tenths of a kelvin.
function Schedule.toKelvin(value, fahrenheit)
  local celsius = fahrenheit and (value - 32) * 5 / 9 or value
  return math.floor(celsius * 10 + 2731.5 + 0.5)
end

--- A time of day, as the project's clock shows one.
--- @param minutes integer After midnight.
--- @param clock24 boolean Whether the project shows a 24-hour clock.
--- @return string text The time.
function Schedule.time(minutes, clock24)
  local hour, minute = math.floor(minutes / 60) % 24, minutes % 60
  if clock24 then
    return string.format("%02d:%02d", hour, minute)
  end
  return string.format("%d:%02d %s", (hour + 11) % 12 + 1, minute, hour < 12 and "AM" or "PM")
end

--- An hour on its own, as the hour of a time being set.
--- @param hour integer From 0 to 23.
--- @param clock24 boolean Whether the project shows a 24-hour clock.
--- @return string text The hour.
function Schedule.hour(hour, clock24)
  if clock24 then
    return string.format("%02d", hour)
  end
  return string.format("%d %s", (hour + 11) % 12 + 1, hour < 12 and "AM" or "PM")
end

--- The document that changes slots: each with its day, index, time, whether it is in use and its setpoints.
--- @param slots ScheduleSlot[] The slots that change.
--- @return string xml The document.
function Schedule.update(slots)
  local parts = { "<ScheduleUpdate>" }
  for _, slot in ipairs(slots) do
    local line = string.format(
      '<ScheduleEntryUpdate DayOfWeek="%d" EntryIndex="%d" IsEnabled="%s" EntryTime="%d"',
      slot.weekday,
      slot.index,
      slot.enabled and "true" or "false",
      slot.time
    )
    if slot.heat ~= nil then
      line = line .. string.format(' HeatSetpoint="%d"', slot.heat)
    end
    if slot.cool ~= nil then
      line = line .. string.format(' CoolSetpoint="%d"', slot.cool)
    end
    table.insert(parts, line .. "/>")
  end
  table.insert(parts, "</ScheduleUpdate>")
  return table.concat(parts)
end

return Schedule
