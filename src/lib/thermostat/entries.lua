--- Entries: a weekly schedule the device keeps, shown in the proxy's schedule editor.
---
--- The proxy is told each entry with whole-number setpoints in the display scale and that scale as Units, so
--- an entry lands on the editor's grid. Its edits come back in tenths of a kelvin. An edit is shown at once
--- and stays shown until the device's schedule agrees or feedback.waitMs passes.

local Scale = require("lib.thermostat.scale")

require("drivers-common-public.global.timer")

--- The cool setpoint told for a device with none: the editor reads 0 as unset.
local COOL_PLACEHOLDER = 35

--- The editor's grid: whole degrees in either scale.
--- @type ThermostatResolution
local WHOLE = { c = 1, f = 1 }

--- @class ThermostatPendingEntry
--- @field entry ThermostatEntry
--- @field deadline integer C4:GetTime() ms.

--- @class ThermostatEntries
--- @field reported table<integer, ThermostatEntry> The device's entries, by key.
--- @field pending table<integer, ThermostatPendingEntry> Edits not yet confirmed, by key.
--- @field onExpired fun()
local Entries = {}
Entries.__index = Entries

Entries.COOL_PLACEHOLDER = COOL_PLACEHOLDER

--- @param day integer
--- @param index integer
--- @return integer
local function key(day, index)
  return day * 1000 + index
end

--- @param onExpired fun() An edit's time ran out: the device's entry is shown again.
--- @return ThermostatEntries
function Entries.new(onExpired)
  return setmetatable({ reported = {}, pending = {}, onExpired = onExpired }, Entries)
end

--- A setpoint as the editor shows it: a whole number in the display scale.
--- @param c number
--- @param D "C"|"F"
--- @return number
function Entries.shownSetpoint(c, D)
  return Scale.shown(c, D, WHOLE)
end

--- Whether two entries show the same in the editor.
--- @param a ThermostatEntry
--- @param b ThermostatEntry
--- @param D "C"|"F"
--- @return boolean
local function same(a, b, D)
  --- @param x number|nil
  --- @param y number|nil
  local function sp(x, y)
    if x == nil or y == nil then
      return x == y
    end
    return Scale.sameShown(x, y, D, WHOLE)
  end
  return a.minutes == b.minutes and a.enabled == b.enabled and sp(a.heat, b.heat) and sp(a.cool, b.cool)
end

--- The device's entries, whole or the ones that changed. An edit the device now shows is confirmed.
--- @param list ThermostatEntry[]
--- @param D "C"|"F"
function Entries:report(list, D)
  for _, e in ipairs(list) do
    local k = key(e.day, e.index)
    self.reported[k] = e
    local p = self.pending[k]
    if p and same(p.entry, e, D) then
      self.pending[k] = nil
    end
  end
  self:_arm()
end

--- The entries shown, by day then index.
--- @return ThermostatEntry[]
function Entries:shown()
  local keys = {}
  for k in pairs(self.reported) do
    keys[#keys + 1] = k
  end
  for k in pairs(self.pending) do
    if not self.reported[k] then
      keys[#keys + 1] = k
    end
  end
  table.sort(keys)
  local out = {}
  for _, k in ipairs(keys) do
    out[#out + 1] = self.pending[k] and self.pending[k].entry or self.reported[k]
  end
  return out
end

--- Edits from the editor. A setpoint the editor shows unchanged keeps the stored value, so an edit to one
--- field never moves another by a rounding. A setpoint the device has not is dropped, and so is the cool
--- placeholder echoed back for an entry with no cool. On a device with only a cool setpoint, the editor sends
--- that setpoint as HeatSetpoint too.
--- @param edits ThermostatEntry[] Each with what the editor sent; a field it did not send is nil.
--- @param D "C"|"F"
--- @param waitMs integer
--- @param has { heat: boolean, cool: boolean } The setpoints the device's entries carry.
--- @return ThermostatEntry[] changed
function Entries:edit(edits, D, waitMs, has)
  local changed = {}
  local now = C4:GetTime()
  for _, e in ipairs(edits) do
    local k = key(e.day, e.index)
    local base = self.pending[k] and self.pending[k].entry or self.reported[k] or {}
    --- @param new number|nil
    --- @param old number|nil
    local function keep(new, old)
      if new == nil then
        return old
      end
      if old ~= nil and Entries.shownSetpoint(new, D) == Entries.shownSetpoint(old, D) then
        return old
      end
      return new
    end
    local heat, cool = e.heat, e.cool
    if not has.heat then
      if has.cool and heat ~= nil and (cool == nil or keep(cool, base.cool) == base.cool) then
        cool = heat
      end
      heat = nil
    end
    if not has.cool then
      cool = nil
    end
    -- An entry told with no cool setpoint was told the placeholder, which the editor echoes back.
    if
      cool ~= nil
      and base.cool == nil
      and Entries.shownSetpoint(cool, D) == Entries.shownSetpoint(COOL_PLACEHOLDER, D)
    then
      cool = nil
    end
    local entry = {
      day = e.day,
      index = e.index,
      minutes = e.minutes or base.minutes or 0,
      enabled = e.enabled,
      heat = keep(heat, base.heat),
      cool = keep(cool, base.cool),
    }
    if entry.enabled == nil then
      entry.enabled = base.enabled ~= false
    end
    if base.day == nil or not same(entry, base, D) then
      self.pending[k] = { entry = entry, deadline = now + waitMs }
      changed[#changed + 1] = entry
    end
  end
  self:_arm()
  return changed
end

--- Every edit ends; the device's entries stay.
function Entries:reset()
  self.pending = {}
  CancelTimer("Thermostat.entries")
end

--- @private
function Entries:_arm()
  local earliest
  for _, p in pairs(self.pending) do
    if earliest == nil or p.deadline < earliest then
      earliest = p.deadline
    end
  end
  if earliest == nil then
    CancelTimer("Thermostat.entries")
    return
  end
  SetTimer("Thermostat.entries", earliest - C4:GetTime(), function()
    local now, closed = C4:GetTime(), false
    for k, p in pairs(self.pending) do
      if p.deadline <= now then
        self.pending[k], closed = nil, true
      end
    end
    self:_arm()
    if closed then
      self.onExpired()
    end
  end)
end

return Entries
