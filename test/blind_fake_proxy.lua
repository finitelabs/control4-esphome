-- The blind proxy as measured on dev (2026-10-30, proxies 792 and 794), for the tests of what a blind
-- driver tells it: STOPPED fires Stopped, Target Changed where its target moves and Level Changed
-- where its level does or it was moving (with Fully Opened or Fully Closed at an end it moved to), and
-- nothing for the level it shows stopped already; MOVING with no LEVEL_TARGET or RAMP_RATE is ignored, one to a new target fires Target Changed,
-- Moving and Opening or Closing, and each new LEVEL fires Level Changed. After a Director restart it
-- shows level 101.

local FakeBlindProxy = {}
FakeBlindProxy.__index = FakeBlindProxy

--- A proxy showing `level` (101 after a restart), stopped unless `moving`.
--- @param level number
--- @param moving? boolean
function FakeBlindProxy.new(level, moving)
  local self = setmetatable({}, FakeBlindProxy)
  self:show(level, moving)
  return self
end

--- Show `level` without telling anything, as a driver update or a restart leaves it.
function FakeBlindProxy:show(level, moving)
  self.level, self.target, self.stopped, self.fired = level, level, not moving, {}
end

local function event(self, name)
  self.fired[#self.fired + 1] = name
end

--- Take a notification the driver sends it.
--- @param cmd string
--- @param p table
function FakeBlindProxy:take(cmd, p)
  if cmd == "STOPPED" then
    local level = tonumber(p.LEVEL)
    if self.stopped and self.level == level then
      return
    end
    event(self, "Stopped")
    if self.target ~= level then
      event(self, "Target")
    end
    if self.level ~= level or not self.stopped then
      event(self, "Level")
    end
    if self.level ~= level then
      if level == 100 then
        event(self, "Opened")
      elseif level == 0 then
        event(self, "Closed")
      end
    end
    self.level, self.target, self.stopped = level, level, true
  elseif cmd == "MOVING" then
    local target, rate = tonumber(p.LEVEL_TARGET), tonumber(p.RAMP_RATE)
    if target == nil or rate == nil then
      return
    end
    local level = tonumber(p.LEVEL) or self.level
    if self.stopped or self.target ~= target then
      if self.target ~= target then
        event(self, "Target")
      end
      event(self, "Moving")
      event(self, target > level and "Opening" or "Closing")
    end
    if level ~= self.level then
      event(self, "Level")
    end
    self.level, self.target, self.stopped = level, target, false
  end
end

--- A notification in short: "moving 100>30", "stopped 30", "has level true, discrete true", "can stop false",
--- "type 3", "online false"; nil for one the tests do not follow.
--- @param cmd string
--- @param p table
--- @return string|nil
function FakeBlindProxy.describe(cmd, p)
  if cmd == "MOVING" then
    return string.format("moving %s>%s", tostring(p.LEVEL), tostring(p.LEVEL_TARGET))
  elseif cmd == "STOPPED" then
    return "stopped " .. tostring(p.LEVEL)
  elseif cmd == "SET_HAS_LEVEL" then
    return string.format("has level %s, discrete %s", tostring(p.HAS_LEVEL), tostring(p.LEVEL_DISCRETE_CONTROL))
  elseif cmd == "SET_CAN_STOP" then
    return "can stop " .. tostring(p.CAN_STOP)
  elseif cmd == "SET_TYPE" then
    return "type " .. tostring(p.TYPE)
  elseif cmd == "ONLINE_CHANGED" then
    return "online " .. tostring(p.STATE)
  end
  return nil
end

--- What it fired since the last call.
--- @return string[]
function FakeBlindProxy:saw()
  local out = self.fired
  self.fired = {}
  return out
end

--- Its Level (1004) and Stopped (1002) as C4:GetDeviceVariable reads them.
--- @param var integer
--- @return string|nil
function FakeBlindProxy:variable(var)
  return ({ [1004] = tostring(self.level), [1002] = self.stopped and "1" or "0" })[var]
end

return FakeBlindProxy
