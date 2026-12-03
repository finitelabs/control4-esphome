--- Extras: the sections a device declares, composed into the one document the proxy takes, and the state of
--- their objects. Every object's command is THERMOSTAT_EXTRA_ followed by its id, so an action names the
--- object it came from whatever its type.

require("drivers-common-public.global.lib")

local Extras = {}

--- The command prefix of every object.
Extras.PREFIX = "THERMOSTAT_EXTRA_"

--- @param v any
--- @return string
local function attr(v)
  return XMLEncode(tostring(v))
end

--- @param hidden boolean|nil
--- @return string
local function hiddenText(hidden)
  return hidden and "True" or "False"
end

--- The object of a declared id, or nil.
--- @param device ThermostatDevice|nil
--- @param id string
--- @return ThermostatExtraObject|nil
function Extras.object(device, id)
  for _, section in ipairs(device and device.extras or {}) do
    for _, object in ipairs(section.objects) do
      if object.id == id then
        return object
      end
    end
  end
  return nil
end

--- EXTRAS_SETUP_CHANGED's document, with each object's current value and visibility; nil with no sections.
--- @param device ThermostatDevice
--- @param state table<string, string>
--- @param hidden table<string, boolean>
--- @return string|nil
function Extras.setup(device, state, hidden)
  if not device.extras or #device.extras == 0 then
    return nil
  end
  local parts = { "<extras_setup><extra>" }
  for _, section in ipairs(device.extras) do
    parts[#parts + 1] = '<section label="' .. attr(section.label) .. '">'
    for _, o in ipairs(section.objects) do
      local hide = hidden[o.id]
      if hide == nil then
        hide = o.hidden
      end
      local a = {
        'type="' .. o.type .. '"',
        'id="' .. attr(o.id) .. '"',
        'label="' .. attr(o.label) .. '"',
        'command="' .. Extras.PREFIX .. attr(o.id) .. '"',
        'hidden="' .. hiddenText(hide) .. '"',
      }
      if state[o.id] ~= nil then
        a[#a + 1] = 'value="' .. attr(state[o.id]) .. '"'
      end
      if o.buttontext then
        a[#a + 1] = 'buttontext="' .. attr(o.buttontext) .. '"'
      end
      for _, k in ipairs({ "min", "max", "res" }) do
        if o[k] ~= nil then
          a[#a + 1] = k .. '="' .. attr(o[k]) .. '"'
        end
      end
      if o.items then
        parts[#parts + 1] = "<object " .. table.concat(a, " ") .. '><list maxselections="1" minselections="1">'
        for _, item in ipairs(o.items) do
          parts[#parts + 1] = '<item text="' .. attr(item) .. '" value="' .. attr(item) .. '"/>'
        end
        parts[#parts + 1] = "</list></object>"
      else
        parts[#parts + 1] = "<object " .. table.concat(a, " ") .. "/>"
      end
    end
    parts[#parts + 1] = "</section>"
  end
  parts[#parts + 1] = "</extra></extras_setup>"
  return table.concat(parts)
end

--- EXTRAS_STATE_CHANGED's document: every declared object with a value or a visibility; nil with none.
--- @param device ThermostatDevice
--- @param state table<string, string>
--- @param hidden table<string, boolean>
--- @return string|nil
function Extras.state(device, state, hidden)
  local parts = {}
  for _, section in ipairs(device.extras or {}) do
    for _, o in ipairs(section.objects) do
      local a = { 'id="' .. attr(o.id) .. '"' }
      if state[o.id] ~= nil then
        a[#a + 1] = 'value="' .. attr(state[o.id]) .. '"'
      end
      if hidden[o.id] ~= nil then
        a[#a + 1] = 'hidden="' .. hiddenText(hidden[o.id]) .. '"'
      end
      if #a > 1 then
        parts[#parts + 1] = "<object " .. table.concat(a, " ") .. "/>"
      end
    end
  end
  if #parts == 0 then
    return nil
  end
  return "<extras_state><extra>" .. table.concat(parts) .. "</extra></extras_state>"
end

--- An action on an object: its value, which the proxy sends as "value" or under the object's id.
--- @param id string
--- @param tParams table<string, string>
--- @return ThermostatExtraCommand
function Extras.action(id, tParams)
  local params = {}
  for k, v in pairs(tParams) do
    params[k] = tostring(v)
  end
  return { id = id, value = params.value or params[id] or "", params = params }
end

return Extras
