--- The display scale: the scale the proxy shows temperatures in, and the one values are told in.
---
--- The choice is persisted, so a load tells it at once. The proxy's SCALE variable is read only when there is
--- no choice yet: during a load it can be unreadable, and a scale told from a guess then would replace the
--- user's choice. An untouched proxy holds the bare letter "F"; once a scale is told or chosen in Navigator it
--- holds the whole word. So a word is a choice, and a letter is none.

local log = require("lib.logging")
local persist = require("lib.persist")
local Scale = require("lib.thermostat.scale")
local variableListeners = require("lib.variable-listeners")

require("drivers-common-public.global.handlers")
require("drivers-common-public.global.timer")
require("lib.utils")

--- The proxy's SCALE variable, read by id.
local SCALE_VARIABLE = 1100

--- The persist key of the choice: { letter = "C"|"F", chosen = boolean }.
local KEY = "thermostat_scale"

--- How often, and how many times, an unreadable SCALE variable is read again.
local RETRY_MS, RETRIES = 2000, 30

--- @class ThermostatDisplay
--- @field proxy integer The proxy binding.
--- @field letter "C"|"F"|nil The scale told; nil until one is known.
--- @field chosen boolean The user chose it; otherwise it follows the project's scale.
--- @field listening integer|nil The proxy device whose SCALE variable is listened to.
--- @field tries integer Reads of the SCALE variable left.
--- @field onChange fun(letter: "C"|"F") Called when the scale told changes.
local Display = {}
Display.__index = Display

--- @param proxy integer
--- @param onChange fun(letter: "C"|"F")
--- @return ThermostatDisplay
function Display.new(proxy, onChange)
  return setmetatable({ proxy = proxy, chosen = false, tries = 0, onChange = onChange }, Display)
end

--- The project's scale.
--- @return "C"|"F"
function Display.project()
  return Scale.letter(C4:GetTemperatureScale()) or "F"
end

--- The scale values are told in: the display scale, or the project's while none is known.
--- @return "C"|"F"
function Display:values()
  return self.letter or Display.project()
end

--- From start: the persisted choice, else the proxy's variable, else nothing until it can be read.
function Display:start()
  local record = persist:get(KEY)
  if type(record) == "table" and Scale.letter(record.letter) then
    if record.chosen == true then
      self:_adopt(Scale.letter(record.letter), true)
    else
      self:_adopt(Display.project(), false)
    end
    self:_listen()
    return
  end
  self.tries = RETRIES
  self:_resolve()
end

--- Each connection: an unresolved scale is read again, and a proxy bound since is listened to.
function Display:online()
  if not self.letter then
    self.tries = RETRIES
    self:_resolve()
  else
    self:_listen()
  end
end

--- SET_SCALE: the user's choice.
--- @param s string
--- @return boolean taken
function Display:set(s)
  local letter = Scale.letter(s)
  if not letter then
    log:warn("SET_SCALE %q is not a scale; ignored", tostring(s))
    return false
  end
  self:_adopt(letter, true)
  return true
end

--- The proxy device, read off the binding.
--- @private
--- @return integer|nil
function Display:_proxyId()
  return (next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), self.proxy) or {}))
end

--- The proxy's SCALE variable, or nil when it can't be read.
--- @private
--- @return string|nil
function Display:_read()
  local id = self:_proxyId()
  if id == nil then
    return nil
  end
  local ok, value = pcall(C4.GetDeviceVariable, C4, id, SCALE_VARIABLE)
  if not ok or type(value) ~= "string" or value == "" then
    return nil
  end
  return value
end

--- Read the proxy's variable; until it can be read, nothing is told and it is read again.
--- @private
function Display:_resolve()
  local value = self:_read()
  if value then
    CancelTimer("Thermostat.scale")
    local letter = Scale.letter(value)
    if #value > 1 and letter then
      self:_adopt(letter, true)
    else
      self:_adopt(Display.project(), false)
    end
    self:_listen()
    return
  end
  self.tries = self.tries - 1
  if self.tries <= 0 then
    log:debug("the proxy's scale is not readable yet; read again at the next connection")
    return
  end
  SetTimer("Thermostat.scale", RETRY_MS, function()
    if not self.letter then
      self:_resolve()
    end
  end)
end

--- Listen to the proxy's SCALE variable, once per proxy device.
--- @private
function Display:_listen()
  local id = self:_proxyId()
  if id == nil or self.listening == id then
    return
  end
  self.listening = id
  variableListeners.register(id, SCALE_VARIABLE, function(_, _, value)
    self:_heard(value)
  end)
end

--- The proxy's SCALE variable changed: a word other than the scale told is the user's choice.
--- @private
--- @param value string
function Display:_heard(value)
  local letter = Scale.letter(value)
  if type(value) ~= "string" or #value <= 1 or not letter or letter == self.letter then
    return
  end
  self:_adopt(letter, true)
end

--- @private
--- @param letter "C"|"F"
--- @param chosen boolean
function Display:_adopt(letter, chosen)
  persist:set(KEY, { letter = letter, chosen = chosen })
  local changed = letter ~= self.letter
  self.letter, self.chosen = letter, chosen
  if changed then
    self.onChange(letter)
  end
end

return Display
