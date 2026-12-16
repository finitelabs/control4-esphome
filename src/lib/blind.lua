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
---   features = { aspect = "lift" | "tilt", position, go, stop, ends, motion }: whether the device reports its
---              level, takes one, takes a stop, takes open and close of their own, and says opening or closing
---              for as long as it moves and only then. Without motion, `moving` and `target` are taken for the
---              last command the device was given, which it may give again at any time
---   state    = { level, target, moving = "opening" | "closing" | "stopped", partWay, answer }; a device that
---              gives a new level only once it stops may go on giving the last one, or none, while `moving` says
---              it moves (with motion). partWay = true: one that reports no level says it is at rest at neither end. Without it
---              such a blind is taken to have reached the end it went for.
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
local PROXY_STOPPED_VARIABLE, PROXY_LEVEL_VARIABLE, PROXY_TARGET_VARIABLE = 1002, 1004, 1005
local PROXY_TYPE_VARIABLE = 1006
-- A blind with no level shows closed 0, open 2, and 1 where a stop left it part way.
local NO_LEVEL_OPEN, NO_LEVEL_PART = 2, 1
-- The number that sets each type the proxy's variable names; the proxy shows any other as Invalid.
local TYPES = {
  Shade = 0,
  Group = 1,
  Blind = 2,
  Louver = 3,
  Curtain = 4,
  Shutter = 5,
  Blackout = 6,
  ["Opaque Glass"] = 7,
  Awning = 8,
  Door = 9,
  Screen = 10,
}

-- A blind still for this long since its last report is read, and is shown where that read finds it.
local QUIET_MS = 6000
-- The quiet stretches to this many times the gap between the blind's reports in travel.
local QUIET_GAPS = 2.5
local QUIET_MAX_MS = 20000
-- A read unanswered this long leaves the blind where it was last heard (a battery motor answers on its poll).
local ANSWER_MS = 15000
-- A stop is read back once the motor has come to rest.
local STOP_READ_MS = 1500
-- A read that finds the blind still moving is followed by another, up to this many times (two minutes): a
-- device can be stuck saying it moves, and its battery motor would be read for ever.
local MOVING_READS = 20
-- A blind still moving at this many reads after a stop is moving on: the stop was lost, or another hand moves it.
local STOP_READS = 3
-- For this long after a command that moves the blind, the device may still tell of the travel before it.
local TURN_MS = 3000
-- Travel time per percent until the blind's own is measured: 30 s from end to end.
local TRAVEL_MS = 300
-- A report this near the target is the blind arrived: a motor can come to rest a percent off.
local ARRIVED = 1
-- A travel shorter than this teaches no travel time.
local LEARN_SPAN = 20

local P_TRAVEL = "Blind Travel"
-- Whether the proxy was told that the blind has no stop. Kept, as the proxy keeps that through a driver update.
local P_NO_STOP = "Blind No Stop"
-- The type the blind had before a tilt made it a louver.
local P_TYPE = "Blind Type"

--- @class BlindProxy
--- @field binding integer The proxy's binding.
--- @field adapter table The transport, { send, refresh }.
--- @field features table|nil What the device declared, nil before its first state.
--- @field level number|nil Where the model has the blind, nil while not known.
--- @field stale boolean Whether the blind may have moved since it was last heard: a read of it went unanswered.
--- @field run table|nil The travel under way, { target, from, last, at, id, progress, heard, gap, settling, probe,
--- stopping, turned, begun, way, reads, mid, before, partWay }: `last` is the last level heard on the way, `id` the
--- command of ours it carries out, `begun` whether the device has said it is on its way for it, `way` the end it first
--- said it moves to, `mid` whether the blind was shown moving already when the command came, on the travel `before`
--- where it was ours, and `partWay` whether a blind with no level said last that it stopped part way.
--- @field told table What the proxy was told, { level, moving, target } on its own scale; no level where it was told
--- of a travel from one not known.
--- @field shows number|nil The level the proxy shows, on its own scale.
--- @field word number|string|nil The last command a device with no motion named: the end it opens or closes to, or
--- "stopped"; nil while not known.
--- @field owed number|nil The end the last travel went towards, until such a device names it: it can do so late.
--- @field past number|nil The end a command went towards that another replaced before such a device named it:
--- it can still do so, up to TURN_MS after the blind came to rest.
--- @field restAt number|nil When the last travel ended.
--- @field aim number|nil The last level such a device was sent to or named as its target.
--- @field heardAt number|nil When a new level was last heard.
--- @field stoppedAt number|nil When such a device last said it stopped.
--- @field shownRead boolean Whether what the proxy shows was read since the load or bind.
--- @field caps string|nil The capabilities last told, as a key.
--- @field noGo boolean|nil Whether the blind refused a level as unsupported since the load or bind.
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
  self.shows = nil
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

-- Whether `direction` turns the level about. The end a blind with no level names is the motor's word, which turning its
-- level alone leaves true.
local function turns(self, direction)
  return direction == "reversed" or direction == "level" and leveled(self)
end

-- The level the device means, seen from Control4's side of a blind whose level is turned about, and back.
local function flip(self, level)
  return level and turns(self, self.direction) and 100 - level or level
end

--- The milliseconds a travel from `from` to `to` is expected to take.
function BlindProxy:travelMs(from, to)
  local travel = persist:get(P_TRAVEL, {}) or {}
  local per = tonumber(travel[to > (from or 0) and "opening" or "closing"]) or TRAVEL_MS
  return math.floor(math.abs(to - (from or (to > 50 and 0 or 100))) * per)
end

-- Keep the travel time a whole travel of ours took, per percent, for the next one's ramp rate. One that ended
-- unanswered teaches none, nor does one no level was heard of that a read found over, as it can have ended long before,
-- or that was sent again on its way.
local function learn(self, run, level)
  local heard = run.progress or run.begun and not (run.settling or run.mid)
  if self.stale or not run.id or not heard or run.from == nil or math.abs(level - run.from) < LEARN_SPAN then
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
  local ok, level, stopped, target = pcall(function()
    local proxy = C4:GetProxyDevices()
    return C4:GetDeviceVariable(proxy, PROXY_LEVEL_VARIABLE),
      C4:GetDeviceVariable(proxy, PROXY_STOPPED_VARIABLE),
      C4:GetDeviceVariable(proxy, PROXY_TARGET_VARIABLE)
  end)
  self.told = {}
  if ok then
    self.told.level = tonumber(level)
    self.shows = self.told.level
    -- A blind left moving is shown stopped again whatever its level.
    -- A blind with no stop has no variable that says so.
    self.told.moving = stopped == "0" or stopped == "false" or stopped == nil and level ~= target or nil
    if self.told.moving and self.shows and self.shows == tonumber(target) then
      -- Left moving to the level it shows, where it takes no stop: it is stopped just off it first.
      local off = self.shows <= 1 and self.shows + 1 or self.shows - 1
      self.told, self.shows = { level = off }, off
      SendToProxy(self.binding, "STOPPED", { LEVEL = off }, "NOTIFY")
    end
  end
  log:debug("The proxy shows level %s, stopped %s", tostring(level), tostring(stopped))
end

local function tellStopped(self, level)
  local shown = scale(self, level)
  if self.told.level == shown and not self.told.moving then
    return
  end
  self.told, self.shows = { level = shown }, shown
  SendToProxy(self.binding, "STOPPED", { LEVEL = shown }, "NOTIFY")
end

-- Tell the proxy the blind is moving from `level` (nil where not known) to `target`: a turn about is
-- first told as a stop.
local function tellMoving(self, level, target)
  local shown, to = (level ~= nil or not leveled(self)) and scale(self, level) or nil, scale(self, target)
  local told = self.told
  if told.moving and told.target == to and (shown == nil or told.level == shown) then
    return
  end
  local turned = shown ~= nil and told.level ~= nil and told.target ~= nil
  if told.moving and turned and told.target ~= to and (to > shown) ~= (told.target > told.level) then
    tellStopped(self, level)
  end
  local at = shown
  if (shown or self.shows) == to then
    -- The proxy ignores a stop at a level that is its own and its target, and would show the blind moving for good. One
    -- at rest there is left so, and one turned back to it is shown just off it, on the side it was going to.
    if not self.told.moving then
      return
    end
    at = (to == 0 or to ~= scale(self, 100) and (told.target or 0) > to) and to + 1 or to - 1
  end
  self.told, self.shows = { level = shown, moving = true, target = to }, at or self.shows
  SendToProxy(self.binding, "MOVING", {
    LEVEL = at,
    LEVEL_TARGET = to,
    RAMP_RATE = self:travelMs(level, target),
  }, "NOTIFY")
end

-- Show a blind that the proxy was left moving at a load or bind stopped where the proxy has it.
local function stopLeft(self)
  self:readShown()
  if self.told.moving then
    self.told = { level = self.shows }
    SendToProxy(self.binding, "STOPPED", { LEVEL = self.shows }, "NOTIFY")
  end
end

local function cancelTimers(self)
  CancelTimer(timer(self, "Quiet"))
  CancelTimer(timer(self, "Answer"))
end

-- End the travel where the blind came to rest, and show it there.
local function finish(self, level)
  local run = self.run
  self.run, self.restAt = nil, C4:GetTime()
  self.level = level
  cancelTimers(self)
  if run and level ~= nil then
    learn(self, run, level)
  end
  tellStopped(self, level)
end

-- Where the blind is at rest: where it was last heard, or for a blind that reports no level, the end its
-- travel went for (not known after a stop, or where the device says it is part way).
local function rest(self, partWay)
  local run = self.run
  if self.features and self.features.position then
    return self.level
  elseif partWay then
    return nil
  elseif not run or run.stopping and not self.told.moving then
    -- A stop leaves a blind at rest where it is.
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
        local level = rest(self, self.run.partWay)
        log:debug("No answer to the read: the blind stays at %s", tostring(level))
        self.stale = true
        finish(self, level)
      end
    end)
  end)
end

-- The quiet after a report in travel: the blind's own spacing between reports, where it has shown one.
local function quiet(run)
  local gap = run and run.gap
  return gap and math.min(QUIET_MAX_MS, math.max(QUIET_MS, math.floor(gap * QUIET_GAPS))) or QUIET_MS
end

-- Whether `level` is on from the last level the travel heard towards its target, and not past it. The first level
-- of a travel from a level not known is.
local function towards(run, level)
  local last = run.last or run.from
  if run.target == nil or level == last then
    return false
  elseif last == nil then
    return true
  end
  return (run.target > last) == (level > last) and (run.target > last) == (run.target > level)
end

-- Another hand moves the blind: it heads for the end it is moving towards, or for the target the device names.
-- One already there is at rest: a motor that reports only once it stops is heard first at the end.
-- `from` and `level` are nil where the blind was not heard on its way.
-- `going` is whether the device says it moves still: one a percent off is then not there yet.
local function another(self, from, level, target, going)
  self.run = nil
  cancelTimers(self)
  target = target or (level > from and 100 or 0)
  if from ~= nil and target ~= from then
    self.owed = target > from and 100 or 0
  end
  local near = going and self.features and self.features.motion and 0 or ARRIVED
  if level ~= nil and math.abs(target - level) <= near then
    log:info("The blind was moved to %d by another hand", level)
    tellStopped(self, level)
    return
  end
  log:info("The blind is moving to %d by another hand", target)
  local now = C4:GetTime()
  self.run = { target = target, from = from, at = now, progress = true, heard = now }
  if level ~= from then
    self.run.last = level
  end
  tellMoving(self, level, target)
  settleAfter(self, quiet(self.run))
end

-- A copy of a travel, for a command that can be refused.
local function copy(run)
  local out = {}
  for k, v in pairs(run) do
    out[k] = v
  end
  return out
end

-- The end a blind at `at` moves to on its way to `target`, nil where that can't be told.
local function endFor(target, at)
  if target == 0 or target == 100 then
    return target
  end
  return at and at ~= target and (target > at and 100 or 0) or nil
end

-- The device says, in a report or the answer to our `read`, that the blind is moving to the end `heads` during a
-- travel. Its word decides which way the blind goes, and the travel goes on until it says otherwise.
local function underway(self, heads, level, target, read)
  local run, was, now = self.run, self.level, C4:GetTime()
  local shown = self.told.moving
  -- Some devices give the level the blind set off from until it stops, so only a new one is news.
  local moved = level ~= nil and level ~= was
  -- Where the blind is, nil once it has left where it was at rest and no level has been heard since.
  local at = moved and level or run.last or not shown and was or nil
  if read then
    run.settling, run.probe = nil, nil
    run.reads = moved and not run.stopping and 0 or (run.reads or 0) + 1
  end
  if run.stopping or not shown then
    if moved then
      self.level, run.last = level, level
    end
    if run.stopping and not read then
      -- It may not have come to rest yet: the read due says.
      return
    elseif shown and run.reads < STOP_READS then
      settleAfter(self, STOP_READ_MS)
    else
      another(self, at, at, target or heads, true)
    end
    return
  end

  local renamed = target ~= nil and target ~= run.target
  -- One that names our target tells of our travel, not of the one before.
  local early = run.id and (renamed or not target) and not (run.begun or run.progress) and now - run.at < TURN_MS
  if renamed and not early then
    -- The device names a target not ours: another hand's, which wins.
    run.id, run.target = nil, target
  end
  -- Sent to a level from one not known, it goes the way the device first said once it had time to turn.
  local way = endFor(run.target, moved and level or run.last or run.from) or run.way
  local astray = way ~= nil and way ~= heads
  if early and (renamed or astray) then
    -- The travel before, and ours sets off from here; or another hand's, which the read will tell.
    if moved then
      self.level, run.from = level, level
    end
    settleAfter(self, TURN_MS)
    return
  elseif moved and math.abs(level - run.target) <= ARRIVED then
    -- It is there once it says it stopped: it can run on, or another hand can take it past.
    self.level = level
    run.last, run.progress, run.begun = level, true, true
    if endFor(run.target, level) == heads and level ~= run.target then
      tellMoving(self, level, run.target)
    end
    settleAfter(self, STOP_READ_MS)
    return
  elseif astray then
    if target then
      -- A blind on its way to the target the device names can't be where its level says: that one is old.
      another(self, nil, nil, target, true)
    else
      self.level = moved and level or was
      another(self, at, at, heads, true)
    end
    return
  else
    run.begun = run.begun or way ~= nil
    if not early then
      run.way = run.way or heads
    end
    -- A report of a level back from the last one heard is an older one: a read can have had a newer.
    if moved and (read or not run.last or (level > was) == (heads == 100)) then
      if not read then
        run.gap = run.heard and now - run.heard
      end
      if run.from == nil then
        run.from, run.at = level, now
      end
      self.level = level
      run.progress, run.heard, run.settling, run.last = true, now, nil, level
      tellMoving(self, level, run.target)
      settleAfter(self, quiet(run))
      return
    elseif renamed then
      tellMoving(self, run.last, run.target)
    elseif not early and not (run.last or run.from) and leveled(self) and endFor(run.target, self.shows) ~= heads then
      -- The proxy works out opening or closing from the level it shows, which is an old one.
      tellMoving(self, run.target + (heads == 100 and -1 or 1), run.target)
    end
  end
  if read and run.reads > MOVING_READS then
    finish(self, rest(self))
  elseif read then
    settleAfter(self, quiet(run))
  end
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
  local id, mid = send(self, op, target), self.told.moving
  -- A command this one replaces can still be named once the blind is at rest.
  local owed = endFor(target, self.level)
  self.past = self.run and (self.owed ~= owed and self.owed or self.past) or nil
  self.stoppedAt, self.owed = nil, owed
  if op == "go" then
    self.aim = target
  end
  -- From where the blind is not known, or may have moved since it was heard, the first report says.
  local from = not self.stale and self.level or nil
  local run = self.run
  local back, turned = from == target, false
  if from and run and (run.from == nil or run.from == from) and not run.last and self.told.moving then
    -- Under way with no level heard yet, it is no longer where it was last heard: only a target further on from there
    -- is sure to be ahead of it.
    local went = run.target
    turned = not (run.from and went) or (target - went) * (went - from) < 0
    from = not turned and from or nil
  end
  self.run = {
    target = target,
    from = from ~= target and from or nil,
    at = C4:GetTime(),
    id = id,
    turned = turned,
    mid = mid,
    before = mid and run and copy(run) or nil,
  }
  if from ~= target then
    tellMoving(self, from, target)
  end
  -- A blind that is not heard in travel is read once its travel should be over, and one sent to where it was last
  -- heard soon, as it may not have left.
  settleAfter(self, back and STOP_READ_MS or self:travelMs(from, target) + QUIET_MS)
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
  local before = self.told.moving and self.run and copy(self.run) or nil
  self.run = self.run or { from = self.level, at = C4:GetTime() }
  self.run.before = before
  self.run.id, self.run.stopping, self.run.target, self.run.reads = id, true, nil, nil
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

-- Show a tilt as a louver, and a lift bound after one as the type the blind had before: the proxy keeps its type
-- through a bind, an update and a restart. Any other lift keeps the type it has, as picked in Composer.
local function tellType(self, tilt)
  local ok, shown = pcall(function()
    return C4:GetDeviceVariable(C4:GetProxyDevices(), PROXY_TYPE_VARIABLE)
  end)
  shown = ok and TYPES[shown] or nil
  if tilt then
    if shown and shown ~= TYPES.Louver then
      persist:set(P_TYPE, shown)
    end
    SendToProxy(self.binding, "SET_TYPE", { TYPE = TYPES.Louver }, "NOTIFY")
    return
  end
  local before = persist:get(P_TYPE)
  persist:set(P_TYPE, nil)
  if before and shown == TYPES.Louver then
    SendToProxy(self.binding, "SET_TYPE", { TYPE = before }, "NOTIFY")
  end
end

-- Tell the proxy what this blind has: its level where it reports or takes one, its stop, and its type. A
-- Director restart puts back driver.xml's and a bind brings another blind, so they are told at the first
-- declaration after each.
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
  if not f.stop or persist:get(P_NO_STOP) then
    persist:set(P_NO_STOP, not f.stop or nil)
    SendToProxy(self.binding, "SET_CAN_STOP", { CAN_STOP = f.stop == true }, "NOTIFY")
  end
  if first then
    tellType(self, f.aspect == "tilt")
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
  local after = run
  while after and after.before and after.before.id ~= id do
    after = after.before
  end
  if after and after.before then
    -- Others followed it: none of them can go back to it.
    after.before = after.before.before
    return
  elseif not run or run.id ~= id then
    return
  end
  log:warn("The blind refused its command%s", unsupported and " as unsupported" or "")
  if unsupported and run.target and run.target ~= 0 and run.target ~= 100 and self.features then
    self.noGo, self.features.go = true, false
    tellCapabilities(self)
  end
  local before = run.before
  if before then
    -- It was on its way before the command, and still is.
    self.run = before
    before.settling, before.probe, before.last = nil, nil, run.last or before.last
    if before.target and before.target ~= (run.last or run.from) then
      tellMoving(self, before.last, before.target)
    end
    settleAfter(self, STOP_READ_MS)
    return
  end
  finish(self, self.level)
end

-- What a device with no motion says that is news. Its word and its target are the last command it was given, which it
-- can name late and may name again at any time.
local function news(self, moving, heads, level, target, answer)
  local run, now = self.run, C4:GetTime()
  if target then
    local again = target == self.aim and not (run and run.target == target)
    self.aim = target
    target = not again and target or nil
  end
  if not moving then
    return nil, nil, target
  end
  if moving ~= "stopped" then
    self.stoppedAt = nil
  elseif run and run.stopping then
    self.stoppedAt = now
  elseif not run or self.word and self.word ~= "stopped" and not (run.id and now - run.at < TURN_MS) then
    -- Said again on the way, or named as our next travel sets off, it is an old one.
    self.stoppedAt = now
  end
  if not self.features.position then
    -- The only sign there is of another hand.
    return moving, heads, target
  end
  local word, last, owed = heads or moving, self.word, self.owed
  self.word = word
  if word == owed then
    self.owed = nil
  end
  if not heads then
    return moving, nil, target
  elseif run and (level == nil or level == self.level) then
    return nil, nil, target, target == nil or target == run.target
  end
  -- It is news only of a blind at rest, and only where it is another one, or the first heard and away from the end the
  -- blind stands at. The last travel's can come after its final level.
  local late = word == owed and now - (self.heardAt or 0) < TURN_MS
    or word == self.past and now - (self.restAt or 0) < TURN_MS
  if run or answer or word == last or late or last == nil and level ~= 100 - heads then
    return nil, nil, target
  end
  return moving, heads, target
end

--- Take the device's state: a report of its own, or the answer to a read.
--- @param state table { level, target, moving, partWay, answer }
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
  -- The end the device says the blind is moving to.
  local heads = moving == "opening" and 100 or moving == "closing" and 0 or nil
  self.stale = self.stale and level == nil
  local run = self.run
  local now = C4:GetTime()
  if level ~= nil and level ~= self.level then
    self.heardAt = now
  end
  if self.features and not self.features.motion then
    local idle
    moving, heads, target, idle = news(self, moving, heads, level, target, state.answer)
    if idle then
      return
    end
  end
  -- A device that names its stop as it is told it gives the level it came to rest at after.
  local settled = self.stoppedAt ~= nil and now - self.stoppedAt < TURN_MS
  local read = run and run.settling and state.answer
  if run and heads then
    run.partWay = nil
    underway(self, heads, level, target, read)
    return
  end
  local was = self.level
  self.level = level or self.level

  if read then
    if level == nil or not towards(run, level) then
      finish(self, level or rest(self, state.partWay))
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
      run.partWay = state.partWay
      settleAfter(self, STOP_READ_MS)
    elseif heads and not run and (was ~= nil or not leveled(self)) then
      another(self, was, was, target and target ~= was and endFor(target, was) == heads and target or heads, true)
    elseif not run and rest(self, state.partWay) == nil then
      self.level = nil
      tellStopped(self, nil)
    end
    return
  end

  if not run then
    if target and target ~= level and moving ~= "stopped" then
      another(self, was or level, level, target, heads ~= nil)
    elseif was ~= nil and math.abs(level - was) > ARRIVED and not (state.answer or settled) and moving ~= "stopped" then
      another(self, was, level, heads, heads ~= nil)
    elseif heads and heads ~= level then
      -- The device says it set off (a remote's open or close) before any level on the way.
      another(self, level, level, heads, true)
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
    if moving == "stopped" and settled and level == was and not state.answer then
      -- Where it was before it stopped: the read due finds where it came to rest.
      return
    elseif moving == "stopped" or settled or state.answer then
      finish(self, level)
    else
      run.last = level ~= was and level or run.last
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
  -- A blind that says it stopped is read once it is at rest, and one that says nothing once it is quiet.
  local settle = (moving == "stopped" or settled) and STOP_READ_MS or quiet(run)
  -- One still at rest where it sets off from has not been heard on its way.
  local onWay = moving ~= "stopped" and level or nil
  if run.from == nil then
    -- Set off from where it is first heard: its travel is timed from here.
    run.from, run.at = level, now
    run.heard, run.settling, run.last = now, nil, onWay
    -- A blind turned about may still be finishing the travel it turned from.
    run.progress = not run.turned
    tellMoving(self, level, run.target)
    settleAfter(self, settle)
    return
  end
  if level == (run.last or run.from) then
    if moving == "stopped" then
      settleAfter(self, settle)
    end
    return
  end
  local toward = towards(run, level)
  if not run.progress and not run.begun and not toward and (run.mid or now - run.at < TURN_MS) then
    -- The blind has not set off for the target yet (still finishing a travel it turned from): it sets off from here.
    run.from, run.last = level, onWay
    return
  end
  if toward then
    run.progress, run.heard, run.settling, run.last = true, now, nil, level
    tellMoving(self, level, run.target)
    settleAfter(self, settle)
    return
  end
  -- Away from the travel's target, or past it: a hand other than ours.
  if state.answer or moving == "stopped" then
    self.run = nil
    cancelTimers(self)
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
  if not self.shownRead then
    stopLeft(self)
  elseif run or self.told.moving then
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
  local turned = turns(self, direction) ~= turns(self, self.direction)
  self.direction, self.word, self.owed, self.past, self.aim = direction, nil, nil, nil, nil
  if turned and self.level ~= nil then
    self.level = 100 - self.level
    if not self.run then
      tellStopped(self, self.level)
    end
  end
end

-- Forget what was read of the proxy, and what the last blind said and refused.
local function forget(self)
  self.shownRead, self.caps, self.noGo = false, nil, nil
  self.word, self.owed, self.past, self.aim, self.stoppedAt = nil, nil, nil, nil, nil
end

--- At late init: what the proxy shows is read at the first state, and the capabilities told again. A blind left moving
--- by the load is shown stopped if none comes.
function BlindProxy:load()
  forget(self)
  SetTimer(timer(self, "Shown"), ANSWER_MS, function()
    if not self.shownRead then
      stopLeft(self)
    end
  end)
end

--- At a bind or an unbind: what the proxy shows is the last blind's, read again at the first state, and
--- what it has is told again.
function BlindProxy:bound()
  forget(self)
  self.level = nil
  self.stale = false
  self.run = nil
  cancelTimers(self)
end

return BlindProxy
