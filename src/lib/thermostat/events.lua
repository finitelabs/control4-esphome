--- Events: the proxy's preset schedule, and the holds the library runs over it.
---
--- The proxy runs the schedule. It sends SET_EVENT when a boundary changes the preset, and nothing when a
--- boundary selects the preset already in force, so the library keeps a copy of the events (SET_EVENTS) and
--- looks as each minute starts for such a boundary. A boundary applies its preset unless a Permanent hold is in force.
---
--- Under holds "library", the hold follows the state: leaving the scheduled preset raises Until Next, and
--- returning to it releases the hold. A hold the user set stays until released, matched or not.
---
--- Persisted: the events under "Schedule", the scheduled preset under "ScheduledPreset" ({} for none) and the
--- hold under "Hold".

local log = require("lib.logging")
local persist = require("lib.persist")
local Holds = require("lib.thermostat.holds")

require("drivers-common-public.global.timer")
require("lib.utils")

local MINUTE_S = 60
--- A timer fires late, so the minutes since the last look are each looked at, up to this many: past it the clock
--- was set, and those minutes were not lived through.
local CATCH_UP = 5

--- @class ThermostatEvent
--- @field preset string
--- @field weekday integer 0 Sunday to 6 Saturday; 7 is taken as Sunday.
--- @field hour integer
--- @field minute integer

--- @class ThermostatHold
--- @field mode string|nil
--- @field user boolean The user set it: it stays until released.
--- @field preset string|nil The preset the user chose, held over the schedule.

--- What Events asks of the thermostat.
--- @class ThermostatEventsHost
--- @field apply fun(name: string): boolean Apply a stored preset to the connected device; false when it can't be.
--- @field matches fun(name: string): boolean The device shows the preset.
--- @field known fun(name: string): boolean The preset is stored.
--- @field ready fun(name: string): boolean The preset is stored and the device can take it now.
--- @field runs fun(): boolean The device runs the schedule. When it doesn't, the schedule counts as empty.
--- @field changed fun() Something the proxy is told changed outside a command.

--- @class ThermostatEvents
--- @field library boolean Holds are the library's.
--- @field host ThermostatEventsHost
--- @field schedule ThermostatEvent[]
--- @field scheduled string|nil The preset the schedule has in force.
--- @field pending boolean The scheduled preset is still to be applied.
--- @field hold ThermostatHold
--- @field lastBoundary string|nil The minute a boundary last ran in.
--- @field polling boolean
--- @field looked integer|nil The last minute looked at, in minutes of os.time.
local Events = {}
Events.__index = Events

--- @param library boolean
--- @param host ThermostatEventsHost
--- @return ThermostatEvents
function Events.new(library, host)
  local self = setmetatable({
    library = library,
    host = host,
    schedule = {},
    pending = false,
    hold = { user = false },
    polling = false,
  }, Events)
  local stored = persist:get("Schedule", {})
  for _, e in ipairs(type(stored) == "table" and stored or {}) do
    if type(e) == "table" and type(e.preset) == "string" then
      self.schedule[#self.schedule + 1] = e
    end
  end
  local scheduled = persist:get("ScheduledPreset")
  if type(scheduled) == "table" and type(scheduled.preset) == "string" then
    self.scheduled = scheduled.preset
  end
  local hold = persist:get("Hold")
  if library and type(hold) == "table" then
    if type(hold.preset) == "string" then
      self.hold.preset = hold.preset
    end
    -- Only a user's hold stands on its own; any other follows from the first report.
    if hold.user == true and type(hold.mode) == "string" then
      self.hold.user, self.hold.mode = true, hold.mode
    end
  end
  self:_poll()
  return self
end

--- Whether the schedule has events.
--- @return boolean
function Events:any()
  return #self.schedule > 0
end

--- The hold mode shown under holds "library".
--- @return string
function Events:holdMode()
  return self.hold.mode or Holds.OFF
end

--- Whether the schedule has events and the device runs it.
--- @private
--- @return boolean
function Events:_runs()
  return #self.schedule > 0 and self.host.runs()
end

--- The preset that drives the device: the one held, else the scheduled one.
--- @return string|nil
function Events:active()
  return self.hold.preset or (self:_runs() and self.scheduled or nil)
end

--- @private
function Events:_saveHold()
  if self.library then
    persist:set("Hold", { mode = self.hold.mode, user = self.hold.user, preset = self.hold.preset })
  end
end

--- @private
--- @param name string|nil
function Events:_saveScheduled(name)
  persist:set("ScheduledPreset", name ~= nil and { preset = name } or {})
end

--- @private
--- @param mode string
function Events:_setHold(mode)
  if self.hold.mode ~= mode then
    self.hold.mode = mode
    self:_saveHold()
  end
end

--- @private
function Events:_poll()
  local want = #self.schedule > 0
  if want == self.polling then
    return
  end
  self.polling = want
  if want then
    self.looked = math.floor(os.time() / MINUTE_S)
    self:_nextMinute()
  else
    CancelTimer("Thermostat.boundary")
  end
end

--- Look again as the next minute starts.
--- @private
function Events:_nextMinute()
  SetTimer("Thermostat.boundary", (MINUTE_S - os.time() % MINUTE_S) * 1000, function()
    self:_nextMinute()
    self:_look()
  end)
end

--- Look at each minute since the last look.
--- @private
function Events:_look()
  local minute = math.floor(os.time() / MINUTE_S)
  local from = self.looked + 1
  if minute < from or minute - from >= CATCH_UP then
    from = minute
  end
  self.looked = minute
  for m = from, minute do
    self:_boundary(m * MINUTE_S)
  end
end

--- SET_EVENTS: the whole schedule. An empty frame comes at every client connection, so only losing the last
--- event counts as emptying it.
--- @param xmlText string|nil
function Events:replace(xmlText)
  local ok, xml = pcall(C4.ParseXml, C4, xmlText or "")
  if not ok or xml == nil then
    log:warn("SET_EVENTS carried no readable schedule; the stored one stands")
    return
  end
  local had = #self.schedule > 0
  local schedule = {}
  for _, node in pairs(xml.ChildNodes or {}) do
    local a = node.Attributes or {}
    local weekday, hour, minute = tointeger(a.weekday), tointeger(a.hour), tointeger(a.minute)
    if type(a.preset) == "string" and a.preset ~= "" and weekday and hour and minute then
      schedule[#schedule + 1] = { preset = a.preset, weekday = weekday, hour = hour, minute = minute }
    else
      log:warn("a schedule event is not complete; skipped")
    end
  end
  self.schedule = schedule
  persist:set("Schedule", schedule)
  if #schedule == 0 and had then
    self.scheduled, self.pending = nil, false
    self:_saveScheduled(nil)
    if self.hold.mode ~= Holds.PERMANENT then
      self.hold.user, self.hold.preset = false, nil
      self:_setHold(Holds.OFF)
    end
  end
  self:_poll()
  self.host.changed()
end

--- SET_EVENT: the schedule's preset now. A repeat of the one in force is ignored.
--- @param name string|nil
function Events:event(name)
  if type(name) ~= "string" or name == "" then
    log:warn("SET_EVENT named no preset")
    return
  end
  if name == self.scheduled and not self.pending then
    return
  end
  self.scheduled, self.pending = name, true
  if not self:run() then
    self:_saveScheduled(name)
    log:info("the scheduled preset %s is applied once it can be", name)
  end
end

--- Apply the scheduled preset and release the hold; false leaves it pending.
--- @return boolean applied
function Events:run()
  local name = self.scheduled
  if name == nil or not self:_runs() or not self.host.ready(name) then
    return false
  end
  if self.hold.mode == Holds.PERMANENT then
    return false
  end
  self.lastBoundary = os.date("%Y-%m-%d %H:%M")
  self.hold.user, self.hold.preset = false, nil
  self:_setHold(Holds.OFF)
  if not self.host.apply(name) then
    return false
  end
  self.pending = false
  self:_saveScheduled(name)
  return true
end

--- A pending scheduled preset, applied once both the device and the preset are there.
function Events:runPending()
  if self.pending then
    self:run()
  end
end

--- A boundary that selects the preset in force: the proxy sends nothing for it.
--- @private
--- @param at integer The minute's start, as os.time gives it.
function Events:_boundary(at)
  if not self:_runs() or self.scheduled == nil or self.hold.mode == Holds.PERMANENT then
    return
  end
  local key = os.date("%Y-%m-%d %H:%M", at)
  if key == self.lastBoundary then
    return
  end
  local now = os.date("*t", at)
  for _, e in ipairs(self.schedule) do
    if e.weekday % 7 == now.wday - 1 and e.hour == now.hour and e.minute == now.min and e.preset == self.scheduled then
      log:info("the schedule selects %s again", self.scheduled)
      if not self:run() then
        self.lastBoundary, self.pending = key, true
      end
      return
    end
  end
end

--- SET_PRESETS replaced the list: renamed presets keep their place, deleted ones are forgotten, and an edit to
--- the preset in force applies it again.
--- @param renames table<string, string>
--- @param editedActive boolean The preset in force before was edited.
function Events:presetsReplaced(renames, editedActive)
  local renamedSchedule = false
  for old, new in pairs(renames) do
    if self.scheduled == old then
      self.scheduled = new
      self:_saveScheduled(new)
    end
    if self.hold.preset == old then
      self.hold.preset = new
      self:_saveHold()
    end
    for _, e in ipairs(self.schedule) do
      if e.preset == old then
        e.preset, renamedSchedule = new, true
      end
    end
  end
  if renamedSchedule then
    persist:set("Schedule", self.schedule)
  end
  if self.scheduled and not self.host.known(self.scheduled) then
    self.scheduled, self.pending = nil, false
    self:_saveScheduled(nil)
  end
  if self.hold.preset and not self.host.known(self.hold.preset) then
    self.hold.preset, self.hold.user = nil, false
    if self.scheduled == nil then
      self:_setHold(Holds.OFF)
    end
    self:_saveHold()
  end
  if self.pending then
    self:run()
    return
  end
  local active = self:active()
  if editedActive and active and self.host.known(active) then
    self.host.apply(active)
  end
end

--- SET_PRESET: a preset chosen by hand holds over the schedule; an empty name releases it.
--- @param name string|nil
function Events:choose(name)
  if name == nil or name == "" then
    self.hold.user, self.hold.preset = false, nil
    self:_setHold(Holds.OFF)
    self:_saveHold()
    if self.scheduled and self:_runs() then
      self.host.apply(self.scheduled)
    end
    return
  end
  if not self.host.apply(name) or not self.library then
    return
  end
  self.hold.preset, self.hold.user = name, true
  if self.hold.mode == Holds.PERMANENT then
    self:_saveHold()
  elseif self:_runs() then
    self:_setHold(Holds.NEXT)
    self:_saveHold()
  else
    self.hold.user = false
    self:_setHold(Holds.OFF)
    self:_saveHold()
  end
end

--- SET_MODE_HOLD under holds "library".
--- @param mode string
--- @return boolean taken
function Events:setHold(mode)
  if mode == Holds.OFF then
    self.hold.user, self.hold.preset = false, nil
    self:_setHold(Holds.OFF)
    self:_saveHold()
    if self.scheduled and self:_runs() and self.host.apply(self.scheduled) then
      self.pending = false
    end
    return true
  end
  if mode ~= Holds.NEXT and mode ~= Holds.PERMANENT then
    return false
  end
  if not self:_runs() and mode ~= Holds.PERMANENT then
    log:warn("hold %s refused: with no schedule nothing would release it", mode)
    return false
  end
  self.hold.user = true
  self:_setHold(mode)
  self:_saveHold()
  -- Until Next holds against the event already due as well; the next event or boundary releases it.
  if mode == Holds.NEXT then
    self.pending = false
  end
  return true
end

--- After the state changed: raise Until Next off the scheduled preset and release it back on it, unless the
--- user set the hold. Until Next is released, whoever set it, once the device doesn't run the schedule.
function Events:reconcile()
  if not self.library then
    return
  end
  if self.hold.mode == Holds.NEXT and not self:_runs() then
    self.hold.user = false
    self:_setHold(Holds.OFF)
    return
  end
  if self.scheduled == nil or self.hold.user then
    return
  end
  self:_setHold(self:_runs() and not self.host.matches(self.scheduled) and Holds.NEXT or Holds.OFF)
end

return Events
