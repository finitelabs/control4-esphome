--- ThermostatLedger: each state aspect's reported value, and the window a command opens over it.
---
--- A command shows its value at once and opens a window of feedback.waitMs on each aspect it sets. A report
--- that agrees closes the window. One that disagrees is taken as stale while the window is open, unless it
--- is "final". A report that waits on a command holds that command's windows open until a report without it.
--- A refusal or the window's end shows the reported value again.

local Caps = require("lib.thermostat.caps")

require("drivers-common-public.global.timer")

--- The aspects the ledger keeps, in the order a command carries them.
--- @type ThermostatAspect[]
local ASPECTS =
  { "hvacMode", "fanMode", "holdMode", "humidityMode", "heat", "cool", "single", "humidify", "dehumidify" }

local TEMPERATURES = { heat = true, cool = true, single = true }
local HUMIDITIES = { humidify = true, dehumidify = true }

--- @class ThermostatWindow
--- @field value string|number The commanded value.
--- @field id integer The command that opened it.
--- @field deadline integer|nil When it ends, C4:GetTime() ms; nil while the device waits on the command.

--- @class ThermostatLedger
--- @field device ThermostatDevice|nil
--- @field reported table<ThermostatAspect, string|number>
--- @field windows table<ThermostatAspect, ThermostatWindow>
--- @field last ThermostatCommand|nil The newest state command, resent while its windows are open.
--- @field onExpired fun() A window ended without agreement.
--- @field onRetry fun(cmd: ThermostatCommand) Resend the newest command.
local Ledger = {}
Ledger.__index = Ledger

Ledger.ASPECTS = ASPECTS

--- @param onExpired fun()
--- @param onRetry fun(cmd: ThermostatCommand)
--- @return ThermostatLedger
function Ledger.new(onExpired, onRetry)
  return setmetatable({ reported = {}, windows = {}, onExpired = onExpired, onRetry = onRetry }, Ledger)
end

--- @param device ThermostatDevice
function Ledger:declare(device)
  self.device = device
end

--- Whether a reported value agrees with a commanded one: a temperature within half the device's step, a
--- humidity within half a percent, anything else exactly.
--- @param aspect ThermostatAspect
--- @param a any
--- @param b any
--- @return boolean
function Ledger:agrees(aspect, a, b)
  if TEMPERATURES[aspect] then
    local step = self.device and self.device.step or Caps.STEP
    return type(a) == "number" and type(b) == "number" and math.abs(a - b) <= step / 2 + 1e-9
  elseif HUMIDITIES[aspect] then
    return type(a) == "number" and type(b) == "number" and math.abs(a - b) <= 0.5
  end
  return a == b
end

--- The value shown for an aspect: the commanded one while its window is open, else the reported one.
--- @param aspect ThermostatAspect
--- @return string|number|nil
function Ledger:shown(aspect)
  local w = self.windows[aspect]
  if w then
    return w.value
  end
  return self.reported[aspect]
end

--- A state command went to the adapter: each aspect it sets shows its value.
--- @param cmd ThermostatCommand
function Ledger:sent(cmd)
  local now = C4:GetTime()
  local wait = self.device and self.device.feedback.waitMs or 0
  for aspect in pairs(cmd.sets) do
    if cmd[aspect] ~= nil then
      self.windows[aspect] = { value = cmd[aspect], id = cmd.id, deadline = now + wait }
    end
  end
  self.last = cmd
  self:_arm()
  self:_armRetry()
end

--- A report's aspects: each is the device's value, and settles the window it agrees with.
--- @param report ThermostatReport
function Ledger:heard(report)
  for _, aspect in ipairs(ASPECTS) do
    local v = report[aspect]
    if v ~= nil then
      self.reported[aspect] = v
      local w = self.windows[aspect]
      if w and (self:agrees(aspect, v, w.value) or (report.kind == "final" and report.waits ~= w.id)) then
        self.windows[aspect] = nil
      end
    end
  end
  local now = C4:GetTime()
  local wait = self.device and self.device.feedback.waitMs or 0
  for _, w in pairs(self.windows) do
    if report.waits ~= nil and w.id == report.waits then
      w.deadline = nil
    elseif w.deadline == nil then
      w.deadline = now + wait
    end
  end
  self:_arm()
end

--- The device refused command id: its windows close.
--- @param id integer
--- @return boolean closed Some window closed.
function Ledger:refused(id)
  local closed = false
  for aspect, w in pairs(self.windows) do
    if w.id == id then
      self.windows[aspect] = nil
      closed = true
    end
  end
  self:_arm()
  return closed
end

--- Whether any window is open.
--- @return boolean
function Ledger:open()
  return next(self.windows) ~= nil
end

--- Every window ends; the reported values stay.
function Ledger:reset()
  self.windows = {}
  self.last = nil
  CancelTimer("Thermostat.window")
  CancelTimer("Thermostat.retry")
end

--- Another device may follow: the reported values go.
function Ledger:forget()
  self.reported = {}
end

--- Arm the timer for the earliest window's end.
--- @private
function Ledger:_arm()
  local earliest
  for _, w in pairs(self.windows) do
    if w.deadline and (earliest == nil or w.deadline < earliest) then
      earliest = w.deadline
    end
  end
  if earliest == nil then
    CancelTimer("Thermostat.window")
    return
  end
  SetTimer("Thermostat.window", earliest - C4:GetTime(), function()
    self:_expire()
  end)
end

--- Close every window whose time is up.
--- @private
function Ledger:_expire()
  local now, closed = C4:GetTime(), false
  for aspect, w in pairs(self.windows) do
    if w.deadline and w.deadline <= now then
      self.windows[aspect] = nil
      closed = true
    end
  end
  self:_arm()
  if closed then
    self.onExpired()
  end
end

--- While the newest command's windows are open, resend it every feedback.retryMs.
--- @private
function Ledger:_armRetry()
  local retryMs = self.device and self.device.feedback.retryMs
  if not retryMs or not self.last then
    CancelTimer("Thermostat.retry")
    return
  end
  SetTimer("Thermostat.retry", retryMs, function()
    local last = self.last
    for _, w in pairs(self.windows) do
      if last and w.id == last.id then
        self.onRetry(last)
        self:_armRetry()
        return
      end
    end
  end)
end

return Ledger
