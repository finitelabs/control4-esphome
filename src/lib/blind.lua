--- The Control4 blind proxy for one aspect of a blind (its lift, or its tilt), whatever the
--- transport. It keeps a model of the blind, judges each report the transport hears against the
--- command last sent (our own travel, another hand at a switch or remote, or a report from before
--- the command), and tells the proxy from that model alone. Nothing here knows a transport: a
--- driver hands it an adapter and feeds it what the device says.
---
--- Adapter, the transport:
---   adapter.send({ op = "open" | "close" | "stop" | "go", level = 0..100 with "go", id })
---   adapter.refresh() reads the level; its answer comes to :report with answer = true
--- The transport calls :declare(features), :report(state), :refused(id, unsupported) and :offline().
---   features = { aspect = "lift" | "tilt", position, go, stop, ends }: whether the device reports its
---              level, takes one, takes a stop, and takes open and close of their own
---   state    = { level, target, moving = "opening" | "closing" | "stopped", answer }
--- The driver calls :command(strCommand, tParams) with each proxy command, :load() at late init and
--- :bound() at a bind. Levels are Control4's: 0 closed, 100 open.
---
--- The proxy as measured on dev (OS 4.3.0, 2026-10-30): a STOPPED it shows already is silent; each
--- MOVING with a new LEVEL fires Level Changed, and one with no LEVEL_TARGET or RAMP_RATE is
--- ignored; after a Director restart it shows level 101 and its driver.xml capabilities again,
--- while a driver update keeps both; SET_CAN_STOP false deletes its Stopped, Opening and Closing
--- variables.

require("drivers-common-public.global.timer")
require("lib.utils")
local log = require("lib.logging")
local persist = require("lib.persist")

local LEVEL_UNKNOWN = 101
local PROXY_LEVEL_VARIABLE, PROXY_STOPPED_VARIABLE = 1004, 1002
-- A blind with no level shows closed 0, open 2, and 1 where a stop left it part way.
local NO_LEVEL_OPEN, NO_LEVEL_PART = 2, 1
local LOUVER = 3

-- A blind still for this long since its last report is read, and is shown where that read finds it.
local QUIET_MS = 6000
-- The quiet stretches to this many times the gap between the blind's reports in travel.
local QUIET_GAPS = 2.5
local QUIET_MAX_MS = 20000
-- A read unanswered this long leaves the blind where it was last heard (a battery motor answers on its poll).
local ANSWER_MS = 15000
-- A stop is read back once the motor has come to rest.
local STOP_READ_MS = 1500
-- Travel time per percent until the blind's own is measured: 30 s from end to end.
local TRAVEL_MS = 300
-- A report this near the target is the blind arrived: a motor can come to rest a percent off.
local ARRIVED = 1
-- A travel shorter than this teaches no travel time.
local LEARN_SPAN = 20

local P_TRAVEL = "Blind Travel"

--- @class BlindProxy
--- @field binding integer The proxy's binding.
--- @field adapter table The transport, { send, refresh }.
--- @field features table|nil What the device declared, nil before its first state.
--- @field level number|nil Where the model has the blind, nil while not known.
--- @field stale boolean Whether the blind may have moved since it was last heard: a read of it went unanswered.
--- @field run table|nil The travel under way, { target, from, last, at, id, progress, heard, gap, settling, probe,
--- stopping }.
--- @field told table What the proxy shows, { level, moving, target } on its own scale.
--- @field shownRead boolean Whether what the proxy shows was read since the load or bind.
--- @field caps string|nil The capabilities last told, as a key.
--- @field noStop boolean|nil Whether the proxy was told this load that the blind has no stop.
--- @field noGo boolean|nil Whether the blind refused a level as unsupported this load.
--- @field direction string "normal"; "reversed", open and closed swapped and the level turned about; or
--- "level", the level alone turned about.
--- @field online boolean Whether the transport has a device that takes commands.
--- @field sent integer The id of the last command.
local BlindProxy = {}
BlindProxy.__index = BlindProxy

--- @param binding integer The proxy's binding id.
--- @param adapter table The transport, { send = fun(command), refresh = fun() }.
--- @return BlindProxy
function BlindProxy.new(binding, adapter)
  local self = setmetatable({}, BlindProxy)
  self.binding = binding
  self.adapter = adapter
  self.features = nil
  self.level = nil
  self.stale = false
  self.run = nil
  self.told = {}
  self.shownRead = false
  self.caps = nil
  self.direction = "normal"
  self.online = false
  self.sent = 0
  return self
end

local function timer(self, what)
  return "Blind" .. self.binding .. what
end

local function clamp(level)
  return math.max(0, math.min(100, math.floor(level + 0.5)))
end

-- Whether the proxy shows a level of 0 to 100 (has_level), or only closed, part way and open.
local function leveled(self)
  local f = self.features
  return f == nil or f.position == true or f.go == true
end

-- A model level on the proxy's own scale.
local function scale(self, level)
  if level == nil then
    return leveled(self) and LEVEL_UNKNOWN or NO_LEVEL_PART
  elseif leveled(self) then
    return level
  end
  return level >= 100 and NO_LEVEL_OPEN or level <= 0 and 0 or NO_LEVEL_PART
end

-- The level the device means, seen from Control4's side of a blind whose level is turned about, and back.
local function flip(self, level)
  if level == nil or self.direction == "normal" then
    return level
  end
  return 100 - level
end

--- The milliseconds a travel from `from` to `to` is expected to take.
function BlindProxy:travelMs(from, to)
  local travel = persist:get(P_TRAVEL, {}) or {}
  local per = tonumber(travel[to > (from or 0) and "opening" or "closing"]) or TRAVEL_MS
  return math.floor(math.abs(to - (from or (to > 50 and 0 or 100))) * per)
end

-- Keep the travel time a whole travel of ours took, per percent, for the next one's ramp rate; one
-- that ended unanswered teaches none.
local function learn(self, run, level)
  if self.stale or not run.id or not run.progress or run.from == nil or math.abs(level - run.from) < LEARN_SPAN then
    return
  end
  local span = math.abs(level - run.from)
  local travel = persist:get(P_TRAVEL, {}) or {}
  local dir = level > run.from and "opening" or "closing"
  travel[dir] = math.floor((C4:GetTime() - run.at) / span)
  persist:set(P_TRAVEL, travel)
  log:debug("Travel time %s: %d ms per percent", dir, travel[dir])
end

--- Read what the proxy shows: what a load or a bind finds there is taken as told. A driver update
--- keeps the proxy's level, and a Director restart leaves it unknown.
function BlindProxy:readShown()
  self.shownRead = true
  local ok, level, stopped = pcall(function()
    local proxy = C4:GetProxyDevices()
    return C4:GetDeviceVariable(proxy, PROXY_LEVEL_VARIABLE), C4:GetDeviceVariable(proxy, PROXY_STOPPED_VARIABLE)
  end)
  self.told = {}
  if ok then
    self.told.level = tonumber(level)
    -- A blind left moving is shown stopped again whatever its level.
    self.told.moving = stopped == "0" or stopped == "false" or nil
  end
  log:debug("The proxy shows level %s, stopped %s", tostring(level), tostring(stopped))
end

local function tellStopped(self, level)
  local shown = scale(self, level)
  if self.told.level == shown and not self.told.moving then
    return
  end
  self.told = { level = shown }
  SendToProxy(self.binding, "STOPPED", { LEVEL = shown }, "NOTIFY")
end

-- Tell the proxy the blind is moving from `level` (nil where not known) to `target`: a turn about is
-- first told as a stop.
local function tellMoving(self, level, target)
  local shown, to = (level ~= nil or not leveled(self)) and scale(self, level) or nil, scale(self, target)
  local told = self.told
  if told.moving and told.target == to and told.level == shown then
    return
  end
  local turned = shown ~= nil and told.level ~= nil and told.target ~= nil
  if told.moving and turned and told.target ~= to and (to > shown) ~= (told.target > told.level) then
    tellStopped(self, level)
  end
  self.told = { level = shown, moving = true, target = to }
  SendToProxy(self.binding, "MOVING", {
    LEVEL = shown,
    LEVEL_TARGET = to,
    RAMP_RATE = self:travelMs(level, target),
  }, "NOTIFY")
end

local function cancelTimers(self)
  CancelTimer(timer(self, "Quiet"))
  CancelTimer(timer(self, "Answer"))
end

-- End the travel where the blind came to rest, and show it there.
local function finish(self, level)
  local run = self.run
  self.run = nil
  self.level = level
  cancelTimers(self)
  if run and level ~= nil then
    learn(self, run, level)
  end
  tellStopped(self, level)
end

-- Where a settled travel left the blind: where it was last heard, or for a blind that reports no level,
-- the end it went for (not known after a stop).
local function rest(self)
  local run = self.run
  if self.features and self.features.position or not run then
    return self.level
  end
  return not run.stopping and run.target or nil
end

-- Read the blind once it has been still for `ms`: the answer shows where it came to rest, and none
-- leaves it where it was last heard.
local function settleAfter(self, ms)
  CancelTimer(timer(self, "Answer"))
  SetTimer(timer(self, "Quiet"), ms, function()
    if not self.run then
      return
    end
    self.run.settling = true
    self.adapter.refresh()
    SetTimer(timer(self, "Answer"), ANSWER_MS, function()
      if self.run then
        log:debug("No answer to the read: the blind stays at %s", tostring(rest(self)))
        self.stale = true
        finish(self, rest(self))
      end
    end)
  end)
end

-- The quiet after a report in travel: the blind's own spacing between reports, where it has shown one.
local function quiet(run)
  local gap = run and run.gap
  return gap and math.min(QUIET_MAX_MS, math.max(QUIET_MS, math.floor(gap * QUIET_GAPS))) or QUIET_MS
end

-- Whether `level` is on from the last level the travel heard towards its target, and not past it.
local function towards(run, level)
  local last = run.last or run.from
  if run.target == nil or last == nil or level == last then
    return false
  end
  return (run.target > last) == (level > last) and (run.target > last) == (run.target > level)
end

-- Another hand moves the blind: it heads for the end it is moving towards, or for the target the device names.
-- One already there is at rest: a motor that reports only once it stops is heard first at the end.
local function another(self, from, level, target)
  target = target or (level > from and 100 or 0)
  if math.abs(target - level) <= ARRIVED then
    log:info("The blind was moved to %d by another hand", level)
    tellStopped(self, level)
    return
  end
  log:info("The blind is moving to %d by another hand", target)
  self.run = { target = target, from = from, at = C4:GetTime(), progress = true, heard = C4:GetTime() }
  tellMoving(self, level, target)
  settleAfter(self, quiet(self.run))
end

--- Send a command to the device under a new id.
--- @return integer id
local function send(self, op, level)
  self.sent = self.sent + 1
  local cmd = { op = op, id = self.sent }
  if self.direction == "reversed" and (op == "open" or op == "close") then
    cmd.op = op == "open" and "close" or "open"
  end
  if op == "go" then
    cmd.level = flip(self, level)
  end
  self.adapter.send(cmd)
  return self.sent
end

--- Move the blind to `target`: by its own open or close for an end it takes them for, else by its level.
--- @param target number
function BlindProxy:go(target)
  local f = self.features
  if not self.online or not f then
    log:info("The blind is offline: not moved to %s", tostring(target))
    return
  end
  target = clamp(target)
  local op = "go"
  if f.ends and (target == 0 or target == 100) then
    op = target == 100 and "open" or "close"
  elseif not f.go then
    -- A blind that takes no level goes to the end nearer the one asked for.
    op = target >= 50 and "open" or "close"
    target = op == "open" and 100 or 0
  end
  local id = send(self, op, target)
  -- From where the blind is not known, or may have moved since it was heard, the first report says.
  local from = not self.stale and self.level or nil
  self.run = { target = target, from = from ~= target and from or nil, at = C4:GetTime(), id = id }
  if from == target then
    settleAfter(self, STOP_READ_MS)
    return
  end
  tellMoving(self, from, target)
  -- A blind that is not heard in travel is read once its travel should be over.
  settleAfter(self, self:travelMs(from, target) + QUIET_MS)
end

--- Stop the blind where it is.
function BlindProxy:stop()
  if not self.online or not self.features then
    log:info("The blind is offline: not stopped")
    return
  end
  if not self.features.stop then
    log:info("The blind takes no stop")
    return
  end
  local id = send(self, "stop")
  self.run = self.run or { from = self.level, at = C4:GetTime() }
  self.run.id, self.run.stopping, self.run.target = id, true, nil
  settleAfter(self, STOP_READ_MS)
end

--- Take a proxy command. A blind with no level is sent only its ends and a stop (UP, DOWN, STOP), and a
--- blind with one also OPEN and CLOSE as commands of their own.
--- @param strCommand string
--- @param tParams table
--- @return boolean taken
function BlindProxy:command(strCommand, tParams)
  if strCommand == "SET_LEVEL_TARGET" then
    local target = tonumber(Select(tParams, "LEVEL_TARGET"))
    if target == nil then
      return true
    end
    if not leveled(self) then
      if target == NO_LEVEL_PART then
        return true
      end
      target = target >= NO_LEVEL_OPEN and 100 or 0
    end
    self:go(target)
  elseif strCommand == "STOP" then
    self:stop()
  elseif strCommand == "OPEN" or strCommand == "UP" then
    self:go(100)
  elseif strCommand == "CLOSE" or strCommand == "DOWN" then
    self:go(0)
  else
    return false
  end
  return true
end

-- Tell the proxy what this blind has: its level where it reports or takes one, its stop, and a tilt is a
-- louver. A Director restart puts back driver.xml's, so they are told at the first declaration of each load.
local function tellCapabilities(self)
  local f = self.features
  local key = table.concat({ tostring(leveled(self)), tostring(f.go), tostring(f.stop), f.aspect or "" }, ":")
  if key == self.caps then
    return
  end
  local first = self.caps == nil
  self.caps = key
  if leveled(self) then
    SendToProxy(self.binding, "SET_HAS_LEVEL", {
      HAS_LEVEL = true,
      LEVEL_CLOSED = 0,
      LEVEL_OPEN = 100,
      LEVEL_UNKNOWN = LEVEL_UNKNOWN,
      LEVEL_DISCRETE_CONTROL = f.go == true,
    }, "NOTIFY")
  else
    SendToProxy(self.binding, "SET_HAS_LEVEL", {
      HAS_LEVEL = false,
      LEVEL_CLOSED = 0,
      LEVEL_OPEN = NO_LEVEL_OPEN,
      LEVEL_DISCRETE_CONTROL = false,
    }, "NOTIFY")
  end
  -- Only a blind with no stop is told so: it deletes the proxy's Stopped, Opening and Closing variables.
  if not f.stop or self.noStop then
    self.noStop = not f.stop or nil
    SendToProxy(self.binding, "SET_CAN_STOP", { CAN_STOP = f.stop == true }, "NOTIFY")
  end
  if first and f.aspect == "tilt" then
    SendToProxy(self.binding, "SET_TYPE", { TYPE = LOUVER }, "NOTIFY")
  end
end

--- Take what the device has, at each state it sends.
--- @param features table { aspect, position, go, stop, ends }
function BlindProxy:declare(features)
  if self.noGo then
    features.go = false
  end
  self.features = features
  self.online = true
  tellCapabilities(self)
end

--- Take the device's refusal of a command: the blind did not move for it. One it does not support is not
--- sent again: a blind that refuses a level is driven by its ends from then on.
--- @param id integer
--- @param unsupported boolean|nil
function BlindProxy:refused(id, unsupported)
  local run = self.run
  if not run or run.id ~= id then
    return
  end
  log:warn("The blind refused its command%s", unsupported and " as unsupported" or "")
  if unsupported and run.target and run.target ~= 0 and run.target ~= 100 and self.features then
    self.noGo, self.features.go = true, false
    tellCapabilities(self)
  end
  finish(self, self.level)
end

--- Take the device's state: a report of its own, or the answer to a read.
--- @param state table { level, target, moving, answer }
function BlindProxy:report(state)
  if not self.shownRead then
    self:readShown()
  end
  local level = tonumber(state.level)
  level = level and flip(self, clamp(level))
  local target = tonumber(state.target)
  target = target and flip(self, clamp(target))
  local moving = state.moving
  -- A level alone turned about leaves the motor's own word of where it is heading true.
  if self.direction == "reversed" and (moving == "opening" or moving == "closing") then
    moving = moving == "opening" and "closing" or "opening"
  end
  local was = self.level
  self.level = level or self.level
  self.stale = self.stale and level == nil
  local run = self.run
  local now = C4:GetTime()

  if run and run.settling and state.answer then
    if level == nil or not towards(run, level) then
      finish(self, rest(self))
      return
    elseif run.probe == nil and math.abs(level - run.target) > ARRIVED then
      -- Further on than last heard: a blind still on its way, or one at rest past its last report. Read again.
      run.probe, run.last = level, level
      settleAfter(self, STOP_READ_MS)
      return
    end
    run.settling, run.probe = nil, nil
  end
  if level == nil then
    if moving == "stopped" and run then
      settleAfter(self, STOP_READ_MS)
    elseif moving and moving ~= "stopped" and not run and was ~= nil then
      another(self, was, was, moving == "opening" and 100 or 0)
    elseif not run and was == nil then
      tellStopped(self, nil)
    end
    return
  end

  if not run then
    local heads = moving == "opening" and 100 or moving == "closing" and 0 or nil
    if target and target ~= level and moving ~= "stopped" then
      another(self, was or level, level, target)
    elseif was ~= nil and math.abs(level - was) > ARRIVED and not state.answer and moving ~= "stopped" then
      another(self, was, level)
    elseif heads and heads ~= level then
      -- The device says it set off (a remote's open or close) before any level on the way.
      another(self, level, level, heads)
    else
      tellStopped(self, level)
    end
    return
  end

  if target and run.target and target ~= run.target then
    -- The device names a target not ours: another hand's, which wins.
    run.id, run.target = nil, target
  end
  if run.heard then
    run.gap = now - run.heard
  end
  if run.stopping then
    run.heard = now
    if moving == "stopped" or state.answer then
      finish(self, level)
    else
      settleAfter(self, STOP_READ_MS)
    end
    return
  end
  if run.target == nil then
    finish(self, level)
    return
  end
  if math.abs(level - run.target) <= ARRIVED then
    finish(self, level)
    return
  end
  if run.from == nil then
    -- Set off from where it is first heard: its travel is timed from here.
    run.from, run.at = level, now
    run.progress, run.heard, run.settling, run.last = true, now, nil, level
    tellMoving(self, level, run.target)
    settleAfter(self, quiet(run))
    return
  end
  if level == (run.last or run.from) then
    if moving == "stopped" then
      settleAfter(self, STOP_READ_MS)
    end
    return
  end
  local toward = towards(run, level)
  if not run.progress and not toward then
    -- The blind has not set off for the target yet (still finishing a travel it turned from): it sets off from here.
    run.from, run.last = level, level
    return
  end
  if toward then
    run.progress, run.heard, run.settling, run.last = true, now, nil, level
    tellMoving(self, level, run.target)
    if moving == "stopped" then
      settleAfter(self, STOP_READ_MS)
    else
      settleAfter(self, quiet(run))
    end
    return
  end
  -- Away from the travel's target, or past it: a hand other than ours.
  self.run = nil
  cancelTimers(self)
  if state.answer or moving == "stopped" then
    tellStopped(self, level)
  else
    another(self, was or run.from, level)
  end
end

--- The device can no longer be reached: a blind shown moving is shown stopped where it was last heard.
function BlindProxy:offline()
  self.online = false
  local run = self.run
  self.run = nil
  cancelTimers(self)
  if run or self.told.moving then
    tellStopped(self, self.level)
  end
end

--- Turn the blind about: "reversed" swaps open and closed, for a motor that turns the other way round,
--- and "level" turns only its level about, for one that reports and takes it the other way round. The
--- proxy is shown the level so.
--- @param direction string "normal", "reversed" or "level"
function BlindProxy:setDirection(direction)
  if direction == self.direction then
    return
  end
  local turned = (direction == "normal") ~= (self.direction == "normal")
  self.direction = direction
  if turned and self.level ~= nil then
    self.level = 100 - self.level
    if not self.run then
      tellStopped(self, self.level)
    end
  end
end

--- At late init: what the proxy shows is read at the first state, and the capabilities told again.
function BlindProxy:load()
  self.shownRead, self.caps, self.noStop, self.noGo = false, nil, nil, nil
end

--- At a bind or an unbind: what the proxy shows is the last blind's, read again at the first state.
function BlindProxy:bound()
  self.shownRead = false
  self.level = nil
  self.stale = false
  self.run = nil
  cancelTimers(self)
end

return BlindProxy
