-- The blind proxy as measured on a controller (OS 4.3.0), for the tests of what a blind driver tells it. STOPPED
-- fires Stopped, Target Changed where its target was another, Level Changed, and Fully Opened or Fully Closed at an
-- end; it is ignored, even by a proxy that shows the blind moving, where its level and its target are that level
-- already. MOVING with no LEVEL_TARGET or RAMP_RATE is ignored; its LEVEL fires Level Changed where it is new, and a new
-- target Target Changed. The target against the level says opening or closing: the first of a travel fires Moving
-- with it, and a turn about only it. A target that is the level says neither, nor does one from a level not known.
-- After a Director restart it shows level 101, not known.

local UNKNOWN = 101

-- What its Type variable says for each number SET_TYPE takes; "Invalid" for any other.
local TYPES = {
  [0] = "Shade",
  "Group",
  "Blind",
  "Louver",
  "Curtain",
  "Shutter",
  "Blackout",
  "Opaque Glass",
  "Awning",
  "Door",
  "Screen",
}

local FakeBlindProxy = {}
FakeBlindProxy.__index = FakeBlindProxy

--- A proxy showing `level` (101 after a restart), stopped unless `moving`.
--- @param level number
--- @param moving? boolean
function FakeBlindProxy.new(level, moving)
  local self = setmetatable({}, FakeBlindProxy)
  self.type = "Shade"
  self:show(level, moving)
  return self
end

--- Show `level` without telling anything, as a driver update or a restart leaves it: at rest there, or on its way
--- to the further end.
function FakeBlindProxy:show(level, moving)
  self.level, self.target, self.stopped, self.heading, self.fired = level, level, not moving, nil, {}
  if moving then
    self.target = level < 50 and 100 or 0
    self.heading = self.target > level and "Opening" or "Closing"
  end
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
    if self.level == level and self.target == level then
      return
    end
    event(self, "Stopped")
    if self.target ~= level then
      event(self, "Target")
    end
    event(self, "Level")
    if level == 100 then
      event(self, "Opened")
    elseif level == 0 then
      event(self, "Closed")
    end
    self.level, self.target, self.stopped, self.heading = level, level, true, nil
  elseif cmd == "MOVING" then
    local target, rate = tonumber(p.LEVEL_TARGET), tonumber(p.RAMP_RATE)
    if target == nil or rate == nil then
      return
    end
    local level = tonumber(p.LEVEL) or self.level
    if level ~= self.level then
      event(self, "Level")
    end
    if target ~= self.target then
      event(self, "Target")
    end
    local heading = level ~= UNKNOWN and (target > level and "Opening" or target < level and "Closing") or nil
    if self.stopped or heading and not self.heading then
      event(self, "Moving")
    end
    if heading and heading ~= self.heading then
      event(self, heading)
    end
    self.level, self.target, self.stopped, self.heading = level, target, false, heading or self.heading
  elseif cmd == "SET_TYPE" then
    self.type = TYPES[tonumber(p.TYPE)] or "Invalid"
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

--- Its Stopped (1002), Level (1004), Target (1005) and Type (1006) as C4:GetDeviceVariable reads them.
--- @param var integer
--- @return string|nil
function FakeBlindProxy:variable(var)
  return ({
    [1002] = self.stopped and "1" or "0",
    [1004] = tostring(self.level),
    [1005] = tostring(self.target),
    [1006] = self.type,
  })[var]
end

return FakeBlindProxy
