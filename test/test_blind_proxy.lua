-- What a blind's proxy is told: its level at start only where it shows another, our own travel from
-- where the blind is to where it arrives, another hand's travel, a stop, a refused command, a blind
-- with no level and a tilt; and what the proxy, as measured on dev, then fires. lib.blind runs in
-- test/blind_rig.lua, a driver whose device is fed over its binding.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_blind_proxy.lua

require("c4_shim")
require("drivers-common-public.global.timer")
JSON = require("JSON") -- the driver's global, as driver.lua sets it

local persist = require("lib.persist")
local T = require("testlib")
local check = T.check

local HERE = debug.getinfo(1, "S").source:match("@(.*[/\\])") or "./"
local PROXY_BINDING, DEVICE_BINDING = 5001, 5002

-- The driver as the OSS build loads it, on the OS it asks for.
package.loaded["cloud-client-byte"] = true
local configInfo = C4.GetDriverConfigInfo
function C4:GetDriverConfigInfo(section)
  return section == "minimum_os_version" and "4.3.0" or configInfo(self, section)
end
function C4:GetVersionInfo()
  return { version = "4.3.0" }
end
function C4:UpdateProperty(name, value)
  Properties[name] = value
end
Properties["Driver Status"] = ""
Properties["Reverse Direction"] = "No"

-- The controller's clock in ms, which a case moves by hand.
local clock = 0
function C4:GetTime()
  return clock
end

-- The named timers armed and their delays, fired by hand.
local timers, delays = {}, {}
local setTimer, cancelTimer = SetTimer, CancelTimer
SetTimer = function(name, ms, fn, repeating)
  local timer = setTimer(name, ms, fn, repeating)
  timers[name], delays[name] = fn, ms
  return timer
end
CancelTimer = function(name)
  timers[name] = nil
  return cancelTimer(name)
end
local function fire(name)
  local fn = timers[name]
  timers[name] = nil
  if fn then
    fn()
  end
  return fn ~= nil
end
local QUIET, ANSWER = "Blind5001Quiet", "Blind5001Answer"

-- The blind proxy as measured on dev, and what the driver tells it.
local FakeBlindProxy = require("blind_fake_proxy")
local proxy, told
local function showing(level, moving)
  proxy = FakeBlindProxy.new(level, moving)
end

local PROXY = 792
function C4:GetProxyDevices()
  return PROXY
end
function C4:GetDeviceVariable(id, var)
  if id == PROXY then
    return proxy:variable(var)
  end
end

-- What the driver sends the device, and tells its proxy.
local mail = {}
function C4:SendToProxy(id, cmd, params)
  if id == DEVICE_BINDING then
    mail[#mail + 1] = { cmd = cmd, params = params }
  elseif id == PROXY_BINDING then
    local p = params or {}
    told[#told + 1] = FakeBlindProxy.describe(cmd, p)
    proxy:take(cmd, p)
    if cmd == "MOVING" and proxy.level == proxy.target then
      check("never told of a move to the level it shows, which no stop there would end", false, told[#told])
    end
  end
end

--- What the proxy was told since the last call.
local function heard()
  local out = told
  told = {}
  return out
end

--- What the proxy fired since the last call.
local function saw()
  return proxy:saw()
end

--- What the driver sent the device since the last call: "go 30", "open", "close", "stop", "read".
local function sent()
  local out = {}
  for _, m in ipairs(mail) do
    if m.cmd == "REFRESH_STATE" then
      out[#out + 1] = "read"
    else
      local body = DeserializeSafe(m.params.body)
      out[#out + 1] = body.op .. (body.level and (" " .. body.level) or "")
    end
  end
  mail = {}
  return out
end

--- The id of the last command the driver sent the device.
local function lastCommand()
  for i = #mail, 1, -1 do
    if mail[i].cmd == "ENTITY_COMMAND" then
      return DeserializeSafe(mail[i].params.body).id
    end
  end
end

local LIFT = {
  key = 1,
  name = "Blind",
  aspect = "lift",
  position = true,
  go = true,
  stop = true,
  ends = true,
  motion = true,
}
local entity = LIFT

--- The device's state pushed over the binding: a report of its own unless `change` says otherwise.
local function push(state, change, extra)
  local p = { entity = SerializeSafe(entity), state = SerializeSafe(state), change = change or "report" }
  for k, v in pairs(extra or {}) do
    p[k] = v
  end
  ReceivedFromProxy(DEVICE_BINDING, "UPDATE_STATE", p)
end

local function at(level, change)
  push({ key = 1, level = level }, change)
end

--- The read that is due, answered with `state`.
local function readFinds(state)
  clock = clock + delays[QUIET]
  fire(QUIET)
  sent()
  push(state, "answer")
end

local function ask(cmd, params)
  ReceivedFromProxy(PROXY_BINDING, cmd, params or {})
end

--- The driver loaded, or updated: its proxy and what it persists stay.
local function reload()
  timers, delays, mail, told = {}, {}, {}, {}
  dofile(HERE .. "blind_rig.lua")
  OnDriverInit()
  ShimLateInit()
end

--- The driver, loaded with its proxy showing `shows` (101 after a restart), and the device's first state.
--- @param shows number|nil
--- @param level number|nil The level the device's first state names, none to send none.
--- @param e? table The entity.
local function start(shows, level, e)
  clock = 1000000
  entity = e or LIFT
  showing(shows or 101)
  persist:delete("Blind Travel")
  persist:delete("Blind No Stop")
  persist:delete("Blind Type")
  reload()
  if level ~= nil then
    at(level, "snapshot")
  end
end

T.section("at a load the proxy is told the device's level only where it shows another")
do
  start(101, 40)
  T.eq("after a Director restart it shows 101, so the first state is told", heard(), {
    "online false",
    "online true",
    "has level true, discrete true",
    "stopped 40",
  })
  T.eq("which fires what any first level does", saw(), { "Stopped", "Target", "Level" })
  T.eq("and the device is asked for its state", sent(), { "read" })

  start(40, 40)
  T.eq("a driver update leaves the proxy at the level, so only what the blind has is told", heard(), {
    "online false",
    "online true",
    "has level true, discrete true",
  })
  T.eq("and nothing fires", saw(), {})
  at(40, "answer")
  T.eq("nor for the answer to the read the load asked", heard(), {})
end

T.section("our travel: moving from where the blind is, each report on the way, and stopped where it arrives")
do
  start(100, 100)
  heard()
  saw()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "30", RAMP_RATE = "0" })
  T.eq("a level goes to the device as one", sent(), { "go 30" })
  T.eq("and the proxy is told the blind is moving there", heard(), { "moving 100>30" })
  T.eq("which fires Moving and Closing", saw(), { "Target", "Moving", "Closing" })
  check(
    "a blind not heard in travel is read once its travel should be over",
    delays[QUIET] == 21000 + 6000,
    delays[QUIET]
  )

  clock = clock + 1000
  at(100)
  T.eq("a report of where it was before it set off is no news", heard(), {})
  for _, level in ipairs({ 80, 60, 40 }) do
    clock = clock + 2000
    at(level)
  end
  T.eq("each report on the way is its level", heard(), { "moving 80>30", "moving 60>30", "moving 40>30" })
  T.eq("and fires Level Changed each", saw(), { "Level", "Level", "Level" })
  check("a blind heard every 2 s is read after 6 s of quiet", delays[QUIET] == 6000, delays[QUIET])
  clock = clock + 2000
  at(30)
  T.eq("it arrives where it was sent", heard(), { "stopped 30" })
  T.eq("which fires Stopped and Level Changed", saw(), { "Stopped", "Level" })
  check("no read is left armed", timers[QUIET] == nil and timers[ANSWER] == nil)
  T.eq("the travel time it took is kept", persist:get("Blind Travel"), { closing = 128 })

  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0", RAMP_RATE = "0" })
  T.eq("an end goes as the blind's own close", sent(), { "close" })
  T.eq("and its ramp rate is the travel time it was seen to take", delays[QUIET], 30 * 128 + 6000)
  heard()
  saw()
end

T.section("a blind not heard in travel: read once its travel should be over, and again while it is still on its way")
do
  start(100, 100)
  heard()
  saw()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  heard()
  sent()
  clock = clock + 36000
  fire(QUIET)
  T.eq("once its travel should be over it is read", sent(), { "read" })
  at(20, "answer")
  T.eq("a read that finds it further on tells nothing yet", heard(), {})
  clock = clock + 1500
  fire(QUIET)
  T.eq("it is read again", sent(), { "read" })
  at(12, "answer")
  T.eq("and found further on again, it is on its way", heard(), { "moving 12>0" })
  clock = clock + 6000
  fire(QUIET)
  sent()
  at(0, "answer")
  T.eq("and it is shown where it arrives", heard(), { "stopped 0" })
  T.eq("its slower travel time is kept", persist:get("Blind Travel"), { closing = 435 })
  saw()
end

T.section("a read left unanswered: the next travel sets off from where the blind is next heard, timed from then")
do
  start(100, 100)
  heard()
  saw()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  clock = clock + 2000
  at(70)
  clock = clock + 2000
  at(40)
  clock = clock + 6000
  fire(QUIET)
  clock = clock + 15000
  fire(ANSWER)
  T.eq(
    "a read left unanswered shows the blind where it was last heard",
    heard(),
    { "moving 100>0", "moving 70>0", "moving 40>0", "stopped 40" }
  )
  T.eq("and a travel not seen to its end teaches no travel time", persist:get("Blind Travel"), nil)
  saw()
  sent()

  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  T.eq("the next travel is told with no level to set off from", heard(), { "moving nil>100" })
  check("and is read once a whole travel should be over", delays[QUIET] == 100 * 300 + 6000, delays[QUIET])
  clock = clock + 9000
  at(80, "answer")
  T.eq("the blind is first heard part way", heard(), { "moving 80>100" })
  clock = clock + 2000
  at(90)
  clock = clock + 2000
  at(100)
  T.eq("and arrives", heard(), { "moving 90>100", "stopped 100" })
  T.eq("its travel time counts from where it was first heard", persist:get("Blind Travel"), { opening = 200 })
  saw()
end

T.section("a read left unanswered, then a command to the level shown: the proxy is not left moving")
do
  start(40, 40)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "60" })
  clock = clock + 12000
  fire(QUIET)
  clock = clock + 15000
  fire(ANSWER)
  T.contains("shown where it was last heard", table.concat(heard(), "|"), "moving 40>60|stopped 40")
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "40" })
  T.eq("it is sent there", sent(), { "go 40" })
  T.eq("and shown there already", heard(), {})
  clock = clock + 2000
  at(52)
  T.eq("heard further off, it is moving there", heard(), { "moving 52>40" })
  clock = clock + 2000
  at(40)
  T.eq("until it arrives", heard(), { "stopped 40" })
  check("where the proxy shows it stopped", proxy.stopped, proxy.level)
end

T.section("a travel that ends a percent short and then reports its last percent is still ours, at rest")
do
  start(100, 100)
  heard()
  saw()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "30" })
  clock = clock + 2000
  at(70)
  clock = clock + 2000
  at(29)
  T.eq("a percent off the target ends the travel", heard(), { "moving 100>30", "moving 70>30", "stopped 29" })
  saw()
  clock = clock + 800
  at(30)
  T.eq("its last percent is the blind settling, shown stopped there", heard(), { "stopped 30" })
  T.eq("and fires no Opening", saw(), { "Stopped", "Target", "Level" })
  push({ key = 1, level = 30, target = 31, moving = "stopped" })
  T.eq("a stopped report naming another target is no move", heard(), {})
end

T.section("a stop: the blind is read once at rest and shown stopped there")
do
  start(100, 100)
  heard()
  saw()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  clock = clock + 2000
  at(70)
  heard()
  saw()
  sent()
  ask("STOP")
  T.eq("a stop goes to the device", sent(), { "stop" })
  T.eq("the proxy is told nothing till the blind is at rest", heard(), {})
  clock = clock + 400
  at(66)
  T.eq("a report as it comes to rest waits for the quiet", heard(), {})
  clock = clock + 1500
  fire(QUIET)
  T.eq("the blind is read", sent(), { "read" })
  at(65, "answer")
  T.eq("and shown stopped where the read finds it", heard(), { "stopped 65" })
  T.eq("which fires Stopped, Target Changed and Level Changed", saw(), { "Stopped", "Target", "Level" })
end

T.section("another hand: reports with no command are its travel, and once quiet the blind is read")
do
  start(100, 100)
  heard()
  saw()
  sent()
  clock = clock + 5000
  at(90)
  T.eq("a level no command asked for is moving to the end it heads for", heard(), { "moving 90>0" })
  T.eq("which fires what a move of ours does", saw(), { "Level", "Target", "Moving", "Closing" })
  clock = clock + 1000
  at(80)
  clock = clock + 1000
  at(70)
  T.eq("each further report is its level", heard(), { "moving 80>0", "moving 70>0" })
  saw()
  clock = clock + 2500
  fire(QUIET)
  T.eq("once quiet the blind is read", sent(), { "read" })
  at(68, "answer")
  T.eq("a read that finds it further on tells nothing yet", heard(), {})
  fire(QUIET)
  T.eq("it is read again", sent(), { "read" })
  at(68, "answer")
  T.eq("and found at the same level, it is shown stopped there", heard(), { "stopped 68" })
  T.eq("which fires Stopped", saw(), { "Stopped", "Target", "Level" })
  T.eq("another hand's travel teaches no travel time", persist:get("Blind Travel"), nil)

  clock = clock + 5000
  at(75)
  T.eq("another hand opening it heads for open", heard(), { "moving 75>100" })
  fire(QUIET)
  sent()
  clock = clock + 15000
  fire(ANSWER)
  T.eq("a read left unanswered shows it where it was last heard", heard(), { "stopped 75" })

  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "20" })
  sent()
  heard()
  clock = clock + 2000
  at(60)
  T.eq("our travel heard on its way", heard(), { "moving 60>20" })
  clock = clock + 2000
  at(70)
  T.eq(
    "a report away from our target is another hand's, its turn shown where it is heard",
    heard(),
    { "stopped 70", "moving 70>100" }
  )
  saw()
end

T.section("a level the blind refuses as unsupported: it stays put and is driven by its ends from then on")
do
  start(100, 100)
  heard()
  saw()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "50" })
  local id = lastCommand()
  sent()
  heard()
  saw()
  push({ key = 1, level = 100 }, "report", { refused = tostring(id), unsupported = "true" })
  T.eq("the proxy loses its level control and the blind is shown where it is", heard(), {
    "has level true, discrete false",
    "stopped 100",
  })
  T.eq("which fires what a stop at that end does", saw(), { "Stopped", "Target", "Level", "Opened" })
  at(100)
  T.eq("the device's next state does not give the level control back", heard(), {})
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "70" })
  T.eq("a level asked after goes as the nearer end", sent(), { "open" })
  heard()

  start(100, 100)
  heard()
  saw()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  local closeId = lastCommand()
  sent()
  heard()
  push({ key = 1, level = 100 }, "report", { refused = tostring(closeId) })
  T.eq("a close the blind refuses leaves it shown where it is, its level control kept", heard(), { "stopped 100" })
  push({ key = 1, level = 100 }, "report", { refused = "99" })
  T.eq("a refusal of a command not the last is no news", heard(), {})
end

T.section("a new level mid-travel: latest wins, and a turn about is told as a stop first")
do
  start(100, 100)
  heard()
  saw()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  clock = clock + 2000
  at(60)
  heard()
  saw()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "80" })
  T.eq("the new level goes to the device", sent(), { "go 80" })
  T.eq("the turn about is a stop and then the move", heard(), { "stopped 60", "moving 60>80" })
  T.eq("which fires what each does", saw(), { "Stopped", "Target", "Level", "Target", "Moving", "Opening" })
  clock = clock + 1000
  at(55)
  T.eq("a report of the old travel before the turn is no news", heard(), {})
  clock = clock + 1000
  at(70)
  T.eq("the new travel is heard", heard(), { "moving 70>80" })
  at(80)
  T.eq("and ends where it was sent", heard(), { "stopped 80" })
end

T.section("a second command before the first travel is heard: only one further on is told from where the blind set off")
do
  start(101, 0)
  heard()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "50" })
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "80" })
  T.eq("one further on is", heard(), { "moving 0>50", "moving 0>80" })
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  T.eq("a turn about back to there is a move from just off it", heard(), { "moving 1>0" })
  clock = clock + 1000
  at(5)
  T.eq("the blind is heard on its way back", heard(), { "moving 5>0" })
  clock = clock + 1000
  at(0)
  T.eq("and arrives", heard(), { "stopped 0" })

  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "80" })
  clock = clock + 20000
  heard()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "20" })
  T.eq("and so is one nearer, which it may have passed", heard(), { "moving nil>20" })
  readFinds({ key = 1, level = 0, moving = "closing" })
  T.eq("a device that says it is on its way back there shows it closing", heard(), { "moving 21>20" })
  push({ key = 1, level = 20, moving = "stopped" })
  T.eq("and it arrives where it was sent", heard(), { "stopped 20" })
end

T.section("a blind turned about goes on the old way for a moment: still the travel it was sent on")
do
  start(50, 50)
  heard()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "44" })
  clock = clock + 1300
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "58" })
  heard()
  for _, level in ipairs({ 48, 46, 48, 51, 55, 58 }) do
    clock = clock + 1000
    at(level)
  end
  T.eq("a blind that only gives its level", heard(), {
    "moving 48>58",
    "moving 51>58",
    "moving 55>58",
    "stopped 58",
  })

  start(50, 50)
  heard()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  clock = clock + 700
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "20" })
  heard()
  for _, on in ipairs({ { 52, "opening" }, { 55, "opening" }, { 53, "closing" }, { 45, "closing" }, { 20, "stopped" } }) do
    clock = clock + 1000
    push({ key = 1, level = on[1], moving = on[2] })
  end
  T.eq("and one that says which way it is moving", heard(), { "moving 53>20", "moving 45>20", "stopped 20" })
end

T.section("a blind turned about that stops short is shown stopped once it is at rest")
do
  start(101, 0)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  clock = clock + 15000
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  heard()
  clock = clock + 12000
  push({ key = 1, level = 18, moving = "stopped" })
  T.eq("it is heard where it stopped", heard(), { "moving 18>0" })
  check("and read soon", delays[QUIET] == 1500, delays[QUIET])
  readFinds({ key = 1, level = 18, moving = "stopped" })
  T.eq("which shows it stopped there", heard(), { "stopped 18" })
end

T.section("a blind sent back at once may not have left: it is read soon")
do
  local function sentBack()
    start(100, 100)
    ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
    clock = clock + 400
    heard()
    ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
    T.eq("it is moving back, from just off where it was", heard(), { "moving 99>100" })
    check("and read once a motor would be at rest", delays[QUIET] == 1500, delays[QUIET])
  end

  sentBack()
  readFinds({ key = 1, level = 100 })
  T.eq("found where it was, it is shown stopped there", heard(), { "stopped 100" })

  sentBack()
  readFinds({ key = 1, level = 80 })
  T.eq("found on its way, it is read again", heard(), {})
  readFinds({ key = 1, level = 90 })
  T.eq("and shown moving", heard(), { "moving 90>100" })

  sentBack()
  readFinds({ key = 1, level = 100, moving = "closing" })
  T.eq("one that has not turned yet is in no other hand", heard(), {})
  push({ key = 1, level = 99, moving = "closing" })
  T.eq("nor has it arrived a percent off", heard(), {})
  push({ key = 1, level = 98, moving = "opening" })
  T.eq("and it is heard once it has turned", heard(), { "moving 98>100" })
end

T.section("a blind stopped and then sent back before it is heard at rest is moving back")
for _, case in ipairs({
  { "a blind with a level", LIFT, "100", "0", { "moving 1>0" }, "stopped 0" },
  {
    "a blind with none",
    { key = 1, name = "Blind", aspect = "lift", position = false, go = false, stop = true, ends = true, motion = true },
    "2",
    "0",
    { "stopped 1", "moving 1>0" },
    "stopped 0",
  },
}) do
  local name, e, open, close, back, rest = unpack(case)
  start(0, nil, e)
  push({ key = 1, level = 0, moving = "stopped" }, "snapshot")
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = open })
  clock = clock + 5000
  ask("STOP")
  clock = clock + 1000
  heard()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = close })
  T.eq(name .. ": told so", heard(), back)
  readFinds({ key = 1, moving = "closing" })
  readFinds({ key = 1, moving = "closing" })
  T.eq(name .. ": and on its way until it stops", heard(), {})
  push({ key = 1, level = 0, moving = "stopped" })
  T.eq(name .. ": at that end", heard(), { rest })
end

T.section("a blind sent a third way before it is heard is told so")
do
  start(0, 0)
  ask("OPEN")
  push({ key = 1, level = 0, moving = "opening" })
  clock = clock + 5000
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "50" })
  clock = clock + 2000
  heard()
  saw()
  ask("CLOSE")
  T.eq("open, half way, then closed where it set off from", heard(), { "moving 1>0" })
  T.eq("which fires Closing", saw(), { "Level", "Target", "Closing" })
  readFinds({ key = 1, level = 0, moving = "closing" })
  T.eq("and it is on its way until it stops", heard(), {})
  push({ key = 1, level = 0, moving = "stopped" })
  T.eq("there", heard(), { "stopped 0" })
  check("where the proxy shows it stopped", proxy.stopped, proxy.level)

  start(
    0,
    nil,
    { key = 1, name = "Blind", aspect = "lift", position = false, go = false, stop = true, ends = true, motion = true }
  )
  push({ key = 1, level = 0, moving = "stopped" }, "snapshot")
  ask("UP")
  clock = clock + 5000
  ask("STOP")
  clock = clock + 500
  ask("UP")
  clock = clock + 5000
  heard()
  saw()
  ask("DOWN")
  T.eq("a blind with no level opened, stopped, opened on and then closed", heard(), { "stopped 1", "moving 1>0" })
  T.contains("fires Closing too", table.concat(saw(), "|"), "Moving|Closing")

  start(23, 23)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "40" })
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "30" })
  heard()
  ask("OPEN")
  T.eq("one sent on past where it was going is not where it set off from", heard(), { "moving nil>100" })

  start(0, 0)
  push({ key = 1, level = 0, moving = "opening" })
  push({ key = 1, level = 0, moving = "closing" })
  heard()
  ask("OPEN")
  T.eq("nor is one that a wall switch turned about before", heard(), { "moving nil>100" })

  start(0, 0)
  ask("OPEN")
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "50" })
  ask("STOP")
  at(8)
  heard()
  ask("OPEN")
  T.eq("one heard since its stop is told from there", heard(), { "moving 8>100" })

  start(0, 0)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "60" })
  ask("STOP")
  at(0)
  heard()
  ask("CLOSE")
  T.eq("unless it only gave the level it set off from", heard(), { "moving 1>0" })
end

T.section("a blind that says it is at rest before it sets off is moving once it says so")
do
  start(
    0,
    nil,
    { key = 1, name = "Blind", aspect = "lift", position = false, go = false, stop = true, ends = true, motion = true }
  )
  push({ key = 1, level = 0, moving = "stopped" }, "snapshot")
  ask("UP")
  clock = clock + 20000
  ask("DOWN")
  heard()
  push({ key = 1, level = 100, moving = "stopped" })
  T.eq("closed as it arrives open, it sets off from there", heard(), { "moving 2>0" })
  push({ key = 1, moving = "closing" })
  clock = clock + 5000
  ask("UP")
  T.eq("and opened again, it is told so", heard(), { "stopped 1", "moving 1>2" })

  start(0, 0)
  ask("OPEN")
  clock = clock + 20000
  ask("CLOSE")
  push({ key = 1, level = 99, moving = "opening" })
  push({ key = 1, level = 100, moving = "stopped" })
  push({ key = 1, level = 100, moving = "closing" })
  clock = clock + 5000
  heard()
  ask("OPEN")
  T.eq("and so is one heard finishing its way open first", heard(), { "moving nil>100" })
end

T.section("a blind sent to a level it may have passed, then turned about by another hand")
do
  start(0, 0)
  ask("OPEN")
  clock = clock + 8000
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "30" })
  heard()
  clock = clock + 1000
  push({ key = 1, level = 0, moving = "opening" })
  clock = clock + 3000
  push({ key = 1, level = 0, moving = "closing" })
  clock = clock + 1000
  push({ key = 1, level = 0, moving = "closing" })
  T.eq("its own turn shows it closing", heard(), { "moving 31>30" })
  push({ key = 1, level = 0, moving = "opening" })
  T.eq("and one after that is another hand's", heard(), { "moving nil>100" })
end

T.section("offline mid-travel: shown stopped where last heard, and a command while offline goes nowhere")
do
  start(100, 100)
  heard()
  saw()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  clock = clock + 2000
  at(60)
  heard()
  saw()
  ReceivedFromProxy(DEVICE_BINDING, "UPDATE_DISCONNECT", {})
  T.eq("the blind is shown stopped where last heard, and offline", heard(), { "stopped 60", "online false" })
  T.eq("Driver Status says so", Properties["Driver Status"], "Disconnected")
  check("no read is left armed", timers[QUIET] == nil and timers[ANSWER] == nil)
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  ask("STOP")
  T.eq("commands while offline go nowhere", sent(), {})
  at(60, "snapshot")
  T.eq("a state brings it back online, shown as it was", heard(), { "online true" })
  T.eq("Driver Status says so", Properties["Driver Status"], "Connected")
end

T.section("a blind with no level: closed 0, open 2, and part way 1 after a stop")
do
  local bare =
    { key = 1, name = "Blind", aspect = "lift", position = false, go = false, stop = true, ends = true, motion = true }
  start(101, nil, bare)
  push({ key = 1 }, "snapshot")
  T.eq("the proxy is told it has no level, and a blind not yet moved is part way", heard(), {
    "online false",
    "online true",
    "has level false, discrete false",
    "stopped 1",
  })
  sent()
  saw()
  ask("UP")
  T.eq("UP opens it", sent(), { "open" })
  T.eq("moving open", heard(), { "moving 1>2" })
  fire(QUIET)
  T.eq("once its travel time is over it is read", sent(), { "read" })
  push({ key = 1 }, "answer")
  T.eq("and shown open: it reports no level, so the end it went for", heard(), { "stopped 2" })
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  T.eq("the close end goes as its close", sent(), { "close" })
  ask("STOP")
  T.eq("a stop goes", sent(), { "stop" })
  fire(QUIET)
  sent()
  push({ key = 1 }, "answer")
  T.eq("and leaves it part way", heard(), { "moving 2>0", "stopped 1" })
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "1" })
  T.eq("part way is no level it can be sent to", sent(), {})
end

T.section("a blind with no level that says where it stopped: at an end, or part way")
do
  local bare =
    { key = 1, name = "Blind", aspect = "lift", position = false, go = false, stop = true, ends = true, motion = true }
  local PART = { key = 1, moving = "stopped", partWay = true }
  --- The blind closed, and then opened by a wall switch.
  local function opening()
    start(0, nil, bare)
    push({ key = 1, level = 0, moving = "stopped" }, "snapshot")
    heard()
    push({ key = 1, moving = "opening" })
    T.eq("a wall switch opens it", heard(), { "moving 0>2" })
  end

  opening()
  clock = clock + 3000
  push(PART)
  readFinds(PART)
  T.eq("and stops it part way", heard(), { "stopped 1" })
  push({ key = 1, moving = "closing" })
  T.eq("from where it is closed", heard(), { "moving 1>0" })
  push({ key = 1, level = 0, moving = "stopped" })
  T.eq("and it stops at that end", heard(), { "stopped 0" })

  opening()
  readFinds({ key = 1, moving = "opening" })
  T.eq("a read on the way doesn't show it open", heard(), {})
  push(PART)
  readFinds(PART)
  T.eq("so a later stop is part way too", heard(), { "stopped 1" })

  local function unanswered()
    clock = clock + delays[QUIET]
    fire(QUIET)
    clock = clock + delays[ANSWER]
    fire(ANSWER)
  end
  opening()
  push(PART)
  unanswered()
  T.eq("nor does the read after the stop need an answer", heard(), { "stopped 1" })
  opening()
  push(PART)
  push({ key = 1, moving = "opening" })
  unanswered()
  T.eq("but one that went on after it is open", heard(), { "stopped 2" })

  opening()
  push(PART)
  push({ key = 1, moving = "closing" })
  readFinds({ key = 1, moving = "closing" })
  T.eq("one stopped and sent back is shown going back", heard(), { "stopped 1", "moving 1>0" })
  push({ key = 1, level = 0, moving = "stopped" })
  T.eq("until it stops there", heard(), { "stopped 0" })

  sent()
  ask("UP")
  heard()
  clock = clock + 5000
  push(PART)
  readFinds(PART)
  T.eq("our own open stopped by a wall switch is part way", heard(), { "stopped 1" })
  ask("UP")
  heard()
  push({ key = 1, level = 100, moving = "stopped" })
  T.eq("and one that runs to the end is open", heard(), { "stopped 2" })

  push(PART, "snapshot")
  T.eq("a blind found part way after a move not heard is shown so", heard(), { "stopped 1" })
  push(PART)
  T.eq("once", heard(), {})

  start(0, nil, bare)
  push({ key = 1, level = 0, moving = "stopped" }, "snapshot")
  ask("UP")
  heard()
  readFinds({ key = 1, level = 0, moving = "stopped" })
  T.eq("one whose motor didn't run is shown at the end it says, not the one it was sent to", heard(), { "stopped 0" })
end

T.section("a stop for a blind with no level that is at rest leaves it shown as it was")
for _, case in ipairs({ { "one that names its ends", 100 }, { "one that never does" } }) do
  local name, rest = case[1], { key = 1, level = case[2], moving = "stopped" }
  start(
    0,
    nil,
    { key = 1, name = "Blind", aspect = "lift", position = false, go = false, stop = true, ends = true, motion = true }
  )
  push({ key = 1, level = 0, moving = "stopped" }, "snapshot")
  ask("UP")
  heard()
  push(rest)
  if timers[QUIET] then
    readFinds(rest)
  end
  T.eq(name .. ": opened", heard(), { "stopped 2" })
  ask("STOP")
  readFinds(rest)
  T.eq(name .. ": and still open after a stop", heard(), {})
end

T.section("a blind with no stop is told so, and a tilt is a louver")
do
  start(101, 20, { key = 1, name = "Blind", aspect = "lift", position = true, go = true, stop = false, ends = true })
  T.contains("a blind with no stop is told so", table.concat(heard(), "|"), "can stop false")
  ask("STOP")
  T.eq("and is sent none", sent(), { "read" })

  start(101, 30, { key = 1, name = "Blind Tilt", aspect = "tilt", position = true, go = true, stop = true })
  T.eq("a tilt is a louver, told once", heard(), {
    "online false",
    "online true",
    "has level true, discrete true",
    "type 3",
    "stopped 30",
  })
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  T.eq("its open end goes as a level, as it takes no open of its own", sent(), { "go 100" })
  at(30, "snapshot")
  T.eq("its capabilities are not told again", heard(), { "moving 30>100" })
end

T.section("Reverse Direction swaps open and closed both ways")
do
  start(101, 30)
  heard()
  sent()
  OnPropertyChanged("Reverse Direction") -- unchanged: nothing
  Properties["Reverse Direction"] = "Yes"
  OnPropertyChanged("Reverse Direction")
  T.eq("the level shown turns about", heard(), { "stopped 70" })
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  T.eq("its open is the device's close", sent(), { "close" })
  heard()
  at(10)
  T.eq("and the device's 10 is 90 shown", heard(), { "moving 90>100" })
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "40" })
  T.eq("a level goes turned about", sent(), { "go 60" })
  Properties["Reverse Direction"] = "No"
  OnPropertyChanged("Reverse Direction")
end

T.section("Reverse Direction's Level Only turns the level about and leaves open and closed as they are")
do
  start(101, 30)
  heard()
  sent()
  Properties["Reverse Direction"] = "Level Only"
  OnPropertyChanged("Reverse Direction")
  T.eq("the level shown turns about", heard(), { "stopped 70" })
  push({ key = 1, moving = "opening" })
  T.eq("the motor's own word that it is opening still heads for open", heard(), { "moving 70>100" })

  start(101, 30)
  heard()
  sent()
  OnPropertyChanged("Reverse Direction")
  heard()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  T.eq("its open is the device's own open", sent(), { "open" })
  heard()
  at(10)
  T.eq("and the device's 10 is 90 shown", heard(), { "moving 90>100" })
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "40" })
  T.eq("a level goes turned about", sent(), { "go 60" })
  at(60)
  T.eq("it turns about and arrives there", heard(), { "stopped 90", "moving 90>40", "stopped 40" })
  Properties["Reverse Direction"] = "Yes"
  OnPropertyChanged("Reverse Direction")
  T.eq("from Level Only to Yes the level shown stays", heard(), {})
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  T.eq("and close is now the device's open", sent(), { "open" })
  Properties["Reverse Direction"] = "No"
  OnPropertyChanged("Reverse Direction")
end

T.section("a device that names its target: ours is no news, another hand's is the move's target")
do
  start(101, 100)
  heard()
  saw()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "40" })
  heard()
  push({ key = 1, level = 100, target = 40 })
  T.eq("the target ours named is no news", heard(), {})
  at(40)
  T.eq("it ends where it was sent", heard(), { "stopped 40" })
  push({ key = 1, level = 40, target = 10 })
  T.eq("a target another hand named is where it is going", heard(), { "moving 40>10" })
  at(10)
  T.eq("and it stops there", heard(), { "stopped 10" })
end

T.section("a device that says it set off before any level on the way: another hand's move, unless it is at that end")
do
  start(101, 0)
  heard()
  saw()
  push({ key = 1, level = 0, moving = "closing" })
  T.eq("a close at the closed end is no move", heard(), {})
  push({ key = 1, level = 0, moving = "opening" })
  T.eq("an open is another hand opening it", heard(), { "moving 0>100" })
  push({ key = 1, level = 0, moving = "stopped" })
  T.eq("and a word that it stopped where it was waits for the read", heard(), {})
  check("which goes once it is at rest", delays[QUIET] == 1500, delays[QUIET])
end

T.section("a device that gives a new level only once it stops: on its way while it says so, whatever a read finds")
for _, case in ipairs({ { "the level it set off from", 0 }, { "no level" } }) do
  local name, onWay = case[1], case[2]
  --- The device moving: it gives `onWay` until it stops.
  local function going(moving, change)
    push({ key = 1, level = onWay, moving = moving }, change)
  end
  --- The read that is due, answered as the device is moving.
  local function readGoing(moving)
    clock = clock + delays[QUIET]
    fire(QUIET)
    T.eq(name .. ": it is read", sent(), { "read" })
    going(moving, "answer")
  end

  start(101, 0)
  heard()
  saw()
  sent()
  going("opening")
  T.eq(name .. ": a wall switch opens it", heard(), { "moving 0>100" })
  for _ = 1, 4 do
    clock = clock + 1000
    going("opening")
    readGoing("opening")
    T.eq(name .. ": and it is on its way until it says it stopped", heard(), {})
  end
  push({ key = 1, level = 100, moving = "stopped" })
  T.eq(name .. ": then it is shown where it is", heard(), { "stopped 100" })
  T.eq(
    name .. ": one move fires each event once",
    saw(),
    { "Target", "Moving", "Opening", "Stopped", "Level", "Opened" }
  )
  check(name .. ": and no read is left armed", timers[QUIET] == nil and timers[ANSWER] == nil)

  start(101, 0)
  heard()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  T.eq(name .. ": our own open", heard(), { "moving 0>100" })
  sent()
  readGoing("opening")
  readGoing("opening")
  T.eq(name .. ": a travel longer than expected is still under way", heard(), {})
  push({ key = 1, level = 100, moving = "stopped" })
  T.eq(name .. ": and ends where it was sent", heard(), { "stopped 100" })

  start(101, 0)
  heard()
  saw()
  sent()
  going("opening")
  clock = clock + 15000
  going("opening")
  heard()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  T.eq(name .. ": closed on its way open, it goes to the device", sent(), { "close" })
  T.eq(name .. ": and is moving there from just off it", heard(), { "moving 1>0" })
  going("closing")
  readGoing("closing")
  T.eq(name .. ": the end it set off from is not where it is yet", heard(), {})
  push({ key = 1, level = 0, moving = "stopped" })
  T.eq(name .. ": until it stops there", heard(), { "stopped 0" })

  start(101, 0)
  heard()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  clock = clock + 5000
  ask("STOP")
  heard()
  sent()
  readGoing("opening")
  T.eq(name .. ": a stop waits for the blind to come to rest", heard(), {})
  check(name .. ": which is read for soon", delays[QUIET] == 1500, delays[QUIET])
  push({ key = 1, level = 54, moving = "stopped" })
  T.eq(name .. ": and shows where it did", heard(), { "stopped 54" })

  start(101, 0)
  heard()
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  heard()
  sent()
  clock = clock + 5000
  push({ key = 1, level = 40, moving = "stopped" })
  heard()
  onWay = onWay and 40
  going("closing")
  T.eq(name .. ": one that says it is going the other way is in another hand", heard(), {
    "stopped 40",
    "moving 40>0",
  })
  readGoing("closing")
  T.eq(name .. ": once", heard(), {})
  push({ key = 1, level = 0, moving = "stopped" })
  T.eq(name .. ": which ends where it stops", heard(), { "stopped 0" })
end

T.section("a device that says which way it is moving: its word, whatever its levels suggest")
do
  start(101, 0)
  push({ key = 1, level = 0, moving = "opening" })
  push({ key = 1, level = 17, moving = "opening" })
  heard()
  push({ key = 1, level = 22, moving = "closing" })
  T.eq("turned by another hand above the last level heard, it is closing", heard(), { "stopped 22", "moving 22>0" })
  readFinds({ key = 1, level = 9, moving = "closing" })
  T.eq("a read that finds it further on is its level on the way", heard(), { "moving 9>0" })
  check("and another read is due", timers[QUIET] ~= nil and delays[QUIET] == 6000, delays[QUIET])
  push({ key = 1, level = 9, moving = "opening" })
  T.eq("turned again where it was last heard, it is opening", heard(), { "stopped 9", "moving 9>100" })

  start(60, 60)
  push({ key = 1, level = 60, target = 0, moving = "closing" })
  heard()
  readFinds({ key = 1, level = 48, target = 0, moving = "closing" })
  readFinds({ key = 1, level = 45, target = 0, moving = "closing" })
  T.eq("a device that gives its level only to a read", heard(), { "moving 48>0", "moving 45>0" })
  clock = clock + 600
  push({ key = 1, level = 60, target = 0, moving = "closing" })
  T.eq("and an older one in a report: it has not turned", heard(), {})
  push({ key = 1, level = 0, moving = "stopped" })
  T.eq("until it stops", heard(), { "stopped 0" })

  start(101, 0)
  push({ key = 1, level = 0, moving = "opening" })
  heard()
  push({ key = 1, level = 0, moving = "closing" })
  T.eq("one turned with no level heard on the way is closing from just off the end", heard(), { "moving 1>0" })

  start(101, 0)
  push({ key = 1, level = 0, target = 100, moving = "opening" })
  heard()
  push({ key = 1, level = 0, target = 50, moving = "opening" })
  T.eq("another target named on the way is told at once", heard(), { "moving nil>50" })

  start(101, 50)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  heard()
  clock = clock + 1000
  push({ key = 1, level = 50, moving = "closing" })
  T.eq("just after our command it may still tell of the travel before", heard(), {})
  check("so it is read soon", delays[QUIET] == 3000, delays[QUIET])
  readFinds({ key = 1, level = 50, moving = "closing" })
  T.eq("and a read that says the same shows another hand's move", heard(), { "moving nil>0" })
end

T.section("a blind that says it is on its way and then stops past its target is shown stopped there")
for _, case in ipairs({ { "a few percent on", 47 }, { "closed by another hand", 1 } }) do
  start(101, 100)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "50" })
  push({ key = 1, level = 100, moving = "closing" })
  heard()
  clock = clock + 12000
  push({ key = 1, level = case[2], moving = "stopped" })
  T.eq(case[1], heard(), { "stopped " .. case[2] })
end

T.section("a stopped blind that its device says is moving on is in another hand")
do
  start(101, 100)
  heard()
  ask("STOP")
  clock = clock + 1000
  push({ key = 1, level = 100, moving = "closing" })
  T.eq("a blind at rest when it was stopped waits for the read", heard(), {})
  readFinds({ key = 1, level = 100, moving = "closing" })
  T.eq("which shows it moving", heard(), { "moving 100>0" })
  push({ key = 1, level = 0, moving = "stopped" })
  T.eq("and it is heard where it stops", heard(), { "stopped 0" })

  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  clock = clock + 5000
  for _ = 1, 4 do
    readFinds({ key = 1, level = 0, moving = "opening" })
  end
  ask("STOP")
  heard()
  readFinds({ key = 1, level = 0, moving = "opening" })
  readFinds({ key = 1, level = 0, moving = "opening" })
  check("one stopped on its way is given a few reads to come to rest", delays[QUIET] == 1500, delays[QUIET])
  readFinds({ key = 1, level = 0, moving = "opening" })
  check("and is then moving on", delays[QUIET] == 6000, delays[QUIET])
  for _ = 1, 6 do
    readFinds({ key = 1, level = 0, moving = "opening" })
  end
  T.excludes("never shown stopped on the way", table.concat(heard(), "|"), "stopped")
  push({ key = 1, level = 100, moving = "stopped" })
  T.eq("until it stops", heard(), { "stopped 100" })
end

T.section("a device stuck saying it is on its way is not read for ever")
do
  start(101, 0)
  heard()
  sent()
  push({ key = 1, level = 0, moving = "opening" })
  heard()
  local reads = 0
  while fire(QUIET) and reads < 100 do
    reads = reads + 1
    push({ key = 1, level = 0, moving = "opening" }, "answer")
  end
  T.eq("it is read for two minutes, then shown stopped where it was last heard", reads, 21)
  T.eq("once", heard(), { "stopped 0" })
end

T.section("a device that names its stop before it gives the level it came to rest at")
do
  local TOLD = { key = 1, name = "Blind", aspect = "lift", position = true, go = true, stop = true, ends = true }
  start(101, 100, TOLD)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "0" })
  clock = clock + 12000
  ask("STOP")
  heard()
  saw()
  push({ key = 1, level = 100, moving = "stopped" })
  clock = clock + 500
  at(53)
  T.eq("is shown stopped once, where it did", heard(), { "stopped 53" })
  T.eq("with no second move", saw(), { "Stopped", "Target", "Level" })
  clock = clock + 60000
  push({ key = 1, level = 53, moving = "closing" })
  T.eq("and its remote's close is told at once", heard(), { "moving 53>0" })

  start(101, 100, TOLD)
  push({ key = 1, level = 100, moving = "closing" })
  clock = clock + 4000
  heard()
  push({ key = 1, level = 100, moving = "stopped" })
  clock = clock + 600
  at(47)
  T.eq("one its remote stopped gives its level on the way", heard(), { "moving 47>0" })
  check("and is read soon", delays[QUIET] == 1500, delays[QUIET])
  readFinds({ key = 1, level = 47 })
  T.eq("which shows it stopped", heard(), { "stopped 47" })
  clock = clock + 1000
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "20" })
  clock = clock + 1500
  heard()
  at(40)
  T.eq("sent on soon after, it is moving", heard(), { "moving 40>20" })
  check("and not taken for stopped", delays[QUIET] == 6000, delays[QUIET])
end

T.section("a device that gives the level it was last told again, at rest and on the way")
do
  local TOLD = { key = 1, name = "Blind", aspect = "lift", position = true, go = true, stop = true, ends = true }
  start(101, 100, TOLD)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "20" })
  clock = clock + 3000
  ask("STOP")
  clock = clock + 1500
  at(50)
  heard()
  clock = clock + 60000
  push({ key = 1, level = 50, target = 20 })
  push({ key = 1, level = 50, target = 20 })
  T.eq("is at rest still", heard(), {})
  ask("CLOSE")
  heard()
  clock = clock + 1000
  push({ key = 1, level = 50, target = 20 })
  clock = clock + 1000
  at(30)
  clock = clock + 2000
  at(0)
  T.eq("and goes where it is sent now", heard(), { "moving 30>0", "stopped 0" })
  clock = clock + 60000
  push({ key = 1, level = 0, target = 70 })
  T.eq("another level is its remote's or its app's", heard(), { "moving 0>70" })
end

T.section("a device with no level that only names the last command it was given")
do
  local TOLD = { key = 1, name = "Blind", aspect = "lift", position = false, go = false, stop = true, ends = true }
  start(0, nil, TOLD)
  push({ key = 1 }, "snapshot")
  ask("UP")
  push({ key = 1, moving = "opening" })
  clock = clock + 25000
  heard()
  push({ key = 1, moving = "closing" })
  T.eq("its remote's close on the way is told", heard(), { "stopped 1", "moving 1>0" })
  readFinds({ key = 1 })
  T.eq("and it is shown closed", heard(), { "stopped 0" })
  reload()
  push({ key = 1 }, "snapshot")
  heard()
  push({ key = 1, moving = "opening" })
  T.eq("its remote's open is told after a driver update too", heard(), { "moving 1>2" })
end

T.section("a proxy left moving is shown stopped")
do
  --- The proxy as an older driver left it: moving to the level it shows.
  local function stuck(level)
    showing(level, true)
    proxy.target, proxy.heading = level, nil
    reload()
    heard()
  end
  for _, level in ipairs({ 40, 0, 1, 100 }) do
    start(101, level)
    stuck(level)
    saw()
    at(level, "snapshot")
    check("at " .. level .. ", where it was stuck", proxy.stopped and proxy.level == level, proxy.level)
    T.excludes("with no false arrival", table.concat(saw(), "|", 1, 3), level == 1 and "Closed" or "none")
  end

  start(101, 40, { key = 1, name = "Blind", aspect = "lift", position = true, go = true, stop = false, ends = true })
  local variable = proxy.variable
  showing(40, true)
  function proxy:variable(var)
    return var ~= 1002 and variable(self, var) or nil
  end
  reload()
  at(40, "snapshot")
  check("one with no stop, whose proxy has no variable for it", proxy.stopped and proxy.level == 40, proxy.level)

  start(101, 30)
  showing(30, true)
  reload()
  fire("Blind5001Shown")
  T.eq("by a load that no state follows", { proxy.stopped, proxy.level }, { true, 30 })
  showing(30, true)
  reload()
  RFP.UPDATE_DISCONNECT(DEVICE_BINDING, "UPDATE_DISCONNECT", {})
  T.eq("or that finds the device offline", { proxy.stopped, proxy.level }, { true, 30 })
  saw()
  fire("Blind5001Shown")
  T.eq("once", saw(), {})
end

T.section("a device that says it moves is not there before it says it stopped")
do
  start(101, 100)
  ask("CLOSE")
  heard()
  readFinds({ key = 1, level = 16, moving = "closing" })
  readFinds({ key = 1, level = 1, moving = "closing" })
  T.eq("a percent off it is moving still", heard(), { "moving 16>0", "moving 1>0" })
  push({ key = 1, moving = "stopped" })
  readFinds({ key = 1, level = 0, moving = "stopped" })
  T.eq("and stopped at the end", heard(), { "stopped 0" })

  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "56" })
  clock = clock + 8000
  heard()
  for _, level in ipairs({ 57, 70 }) do
    clock = clock + 1500
    push({ key = 1, level = level, moving = "opening" })
  end
  push({ key = 1, level = 100, moving = "stopped" })
  T.eq("carried past by another hand it is not stopped on the way", heard(), { "moving 70>100", "stopped 100" })

  start(101, 50)
  push({ key = 1, level = 50, moving = "opening" })
  heard()
  readFinds({ key = 1, level = 99, moving = "opening" })
  push({ key = 1, level = 100, moving = "stopped" })
  T.eq("nor is one another hand moves there a percent early", heard(), { "moving 99>100", "stopped 100" })

  start(101, 60)
  heard()
  push({ key = 1, moving = "opening", target = 60 })
  T.eq("one that names an old target goes where it says it is opening to", heard(), { "moving 60>100" })
end

T.section("a motor sent to a level, whose device names its target and gives a level only once it stops")
do
  --- What the device says `after` ms after the last, as recorded of a motor.
  local function says(after, level, moving, target)
    clock = clock + after
    push({ key = 1, level = level, moving = moving, target = target })
  end
  start(101, 20)
  persist:set("Blind Travel", { closing = 62 })
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "80" })
  for _, after in ipairs({ 183, 68, 307, 1084, 1074 }) do
    says(after, 20, "opening", 80)
  end
  clock = clock + 284
  heard()
  saw()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "30" })
  says(173, 20, "closing", 30)
  T.eq("turned back to one it may have passed, it is closing at once", heard(), { "moving nil>30", "moving 31>30" })
  T.contains("which fires Closing", table.concat(saw(), "|"), "Closing")
  for _, after in ipairs({ 70, 140, 573, 1102 }) do
    says(after, 20, "closing", 30)
  end
  says(758, 30, "stopped")
  T.eq("and stopped there", heard(), { "stopped 30" })

  start(101, 100)
  persist:set("Blind Travel", { closing = 62 })
  ask("CLOSE")
  for _ = 1, 9 do
    says(1050, 100, "closing")
  end
  says(50, 0, "stopped")
  T.eq("a whole travel teaches how long it takes", persist:get("Blind Travel"), { closing = 95 })
  ask("OPEN")
  says(1000, 0, "opening")
  readFinds({ key = 1, level = 100, moving = "stopped" })
  T.eq("but not one that a read found over", persist:get("Blind Travel"), { closing = 95 })
  ask("CLOSE")
  says(1000, 100, "closing")
  clock = clock + 6000
  ask("CLOSE")
  says(1000, 100, "closing")
  says(2000, 0, "stopped")
  T.eq("nor one sent again on its way", persist:get("Blind Travel"), { closing = 95 })
end

T.section("a command refused by a blind on its way for another")
do
  start(101, 0)
  ask("OPEN")
  push({ key = 1, level = 0, moving = "opening" })
  clock = clock + 6000
  ask("STOP")
  local id = lastCommand()
  heard()
  saw()
  push({ key = 1, level = 0, moving = "opening" }, "report", { refused = tostring(id) })
  T.eq("leaves it moving", heard(), {})
  for _ = 1, 4 do
    readFinds({ key = 1, level = 0, moving = "opening" })
  end
  push({ key = 1, level = 100, moving = "stopped" })
  T.eq("until it stops", heard()[1], "stopped 100")
  T.excludes("and it was never closed", table.concat(saw(), "|"), "Closed")

  start(101, 0)
  ask("OPEN")
  push({ key = 1, level = 0, moving = "opening" })
  clock = clock + 6000
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "50" })
  id = lastCommand()
  heard()
  push({ key = 1, level = 0, moving = "opening" }, "report", { refused = tostring(id) })
  T.eq("a level refused on the way leaves it going where it was", heard(), { "moving nil>100" })
  push({ key = 1, level = 100, moving = "stopped" })
  T.eq("which is where it stops", heard(), { "stopped 100" })
end

T.section("commands close together, all refused")
do
  local BARE = { key = 1, name = "Blind", aspect = "lift", position = false, go = false, stop = true, ends = true }
  local function refusals(ids)
    for _, id in ipairs(ids) do
      push({ key = 1 }, "report", { refused = tostring(id) })
    end
  end
  for presses = 2, 3 do
    start(2, nil, BARE)
    push({ key = 1 }, "snapshot")
    ask("DOWN")
    readFinds({ key = 1 })
    local ids = {}
    for n = 1, presses do
      ask("UP")
      ids[n] = lastCommand()
      clock = clock + 200
    end
    heard()
    refusals(ids)
    T.eq(presses .. " opens, with no level heard: it is closed as before", heard(), { "stopped 0" })
    check("and nothing is waited for", timers[QUIET] == nil and timers[ANSWER] == nil)
  end

  start(101, 0)
  ask("OPEN")
  clock = clock + 2000
  at(20)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "10" })
  local first = lastCommand()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "5" })
  local second = lastCommand()
  push({ key = 1, level = 20 }, "report", { refused = tostring(first) })
  heard()
  push({ key = 1, level = 20 }, "report", { refused = tostring(second) })
  T.eq("on its way, it goes on to where it was going before both", heard(), { "stopped 20", "moving 20>100" })

  start(101, 0)
  ask("OPEN")
  clock = clock + 2000
  at(90)
  ask("CLOSE")
  local id = lastCommand()
  clock = clock + 2000
  at(100)
  heard()
  push({ key = 1, level = 100, moving = "stopped" }, "report", { refused = tostring(id) })
  T.eq("refused once it got to the end, it is only shown stopped there", heard(), { "stopped 100" })
end

T.section("a blind turned about by another hand before it was heard on its way")
do
  start(101, 50, { key = 1, name = "Blind", aspect = "lift", position = true, go = true, stop = true, ends = true })
  ask("CLOSE")
  heard()
  clock = clock + 4000
  at(55)
  clock = clock + 2000
  at(62)
  T.eq("is shown going the other way", heard(), { "stopped 55", "moving 55>100", "moving 62>100" })
end

T.section("Level Only leaves the end a blind with no level names")
do
  Properties["Reverse Direction"] = "Level Only"
  start(101, nil, { key = 1, name = "Blind", aspect = "lift", stop = true, ends = true, motion = true })
  push({ key = 1, level = 0, moving = "stopped" }, "snapshot")
  push({ key = 1, moving = "opening" })
  heard()
  push({ key = 1, level = 100, moving = "stopped" })
  T.eq("opened, it is open", heard(), { "stopped 2" })
  Properties["Reverse Direction"] = "No"
end

T.section("a device that only names the last command it was given, which it goes on saying at rest")
do
  local TOLD = { key = 1, name = "Blind", aspect = "lift", position = true, go = true, stop = true, ends = true }
  for _, change in ipairs({ "report", "answer" }) do
    local function says(level, moving)
      push({ key = 1, level = level, moving = moving }, change)
    end

    start(101, 0, TOLD)
    ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
    says(0, "opening")
    clock = clock + 2000
    at(40)
    clock = clock + 2000
    at(100)
    heard()
    says(100, "opening")
    says(100, "opening")
    T.eq(change .. ": open said after the final level, and again at the end, is no news", heard(), {})

    ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "40" })
    clock = clock + 2000
    at(70)
    clock = clock + 2000
    at(40)
    heard()
    says(40, "closing")
    says(40, "closing")
    T.eq(change .. ": nor is close said at rest part way, where it was sent", heard(), {})
    check(change .. ": and no read is left armed", timers[QUIET] == nil and timers[ANSWER] == nil)

    start(101, 50, TOLD)
    heard()
    says(50, "opening")
    T.eq(change .. ": the first heard since the load, of one at rest part way, says nothing either", heard(), {})
  end

  start(101, 0, TOLD)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "100" })
  heard()
  for _, held in ipairs({ 0, 45 }) do
    clock = clock + 36000
    fire(QUIET)
    push({ key = 1, level = held, moving = "opening" }, "answer")
    push({ key = 1, level = 45 }, "answer")
  end
  T.eq("stopped on its way at the wall, it is shown stopped though it still says open", heard(), { "stopped 45" })
  check("and is not read again", timers[QUIET] == nil and timers[ANSWER] == nil)

  start(101, 0, TOLD)
  heard()
  push({ key = 1, level = 0, moving = "opening" })
  T.eq("open said at the closed end is its remote's", heard(), { "moving 0>100" })
  clock = clock + 2000
  at(60)
  push({ key = 1, level = 60, moving = "stopped" })
  fire(QUIET)
  at(60, "answer")
  T.eq("and stopped part way", heard(), { "moving 60>100", "stopped 60" })
  push({ key = 1, level = 60, moving = "closing" })
  T.eq("then close is its remote's too", heard(), { "moving 60>0" })

  start(101, 100, TOLD)
  push({ key = 1, level = 100, moving = "stopped" })
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "20" })
  heard()
  for _, level in ipairs({ 90, 75, 60, 45, 30 }) do
    clock = clock + 2000
    push({ key = 1, level = level + 5, moving = "stopped" })
    clock = clock + 500
    at(level)
  end
  T.excludes("stop said again all the way to a level doesn't show it stopped", table.concat(heard(), "|"), "stopped")
  clock = clock + 2500
  at(20)
  T.eq("before it is there", heard(), { "stopped 20" })

  start(101, 100, TOLD)
  ask("CLOSE")
  clock = clock + 1500
  ask("OPEN")
  clock = clock + 1500
  at(100)
  heard()
  clock = clock + 600
  push({ key = 1, level = 100, moving = "closing" })
  T.eq("a close that an open took the place of, said once it is open again, is no remote's", heard(), {})
  clock = clock + 20000
  push({ key = 1, level = 100, moving = "opening" })
  push({ key = 1, level = 100, moving = "closing" })
  T.eq("but one said long after is", heard(), { "moving 100>0" })

  start(101, 100, TOLD)
  ask("CLOSE")
  clock = clock + 1000
  ask("OPEN")
  clock = clock + 1000
  ask("OPEN")
  clock = clock + 1000
  at(100)
  heard()
  clock = clock + 600
  push({ key = 1, level = 100, moving = "closing" })
  T.eq("nor is it with the open sent twice", heard(), {})

  start(101, 60, TOLD)
  push({ key = 1, level = 60, moving = "stopped" })
  heard()
  clock = clock + 20000
  push({ key = 1, level = 60, moving = "stopped" })
  clock = clock + 500
  at(20)
  T.eq("stop said again at rest, then a new level: it was moved there", heard(), { "stopped 20" })
end

T.section("another hand's move first heard at the end it heads for: the blind is at rest there")
do
  start(100, 100)
  heard()
  saw()
  clock = clock + 20000
  at(0)
  T.eq("a motor that reports only once it stops, heard at the closed end, is shown stopped there", heard(), {
    "stopped 0",
  })
  T.eq("which fires Fully Closed and no Moving or Closing", saw(), { "Stopped", "Target", "Level", "Closed" })
  check("and no read is left armed", timers[QUIET] == nil and timers[ANSWER] == nil)
  clock = clock + 20000
  at(100)
  T.eq("and so at the open end", heard(), { "stopped 100" })
  saw()
end

T.section("a state before the device has said what it has")
do
  local early = require("lib.blind").new(PROXY_BINDING, { send = function() end, refresh = function() end })
  local ok, err = pcall(early.report, early, { level = 50, moving = "closing" })
  T.truthy("raises nothing: " .. tostring(err), ok)
  heard()
end

--- Unbind the blind's device and bind another, `e`.
local function rebind(e)
  OBC[DEVICE_BINDING](DEVICE_BINDING, "BLIND_DEVICE", false)
  OBC[DEVICE_BINDING](DEVICE_BINDING, "BLIND_DEVICE", true)
  entity = e
end

T.section("unbind and bind: the proxy is read again, and the device asked for its state")
do
  start(101, 50)
  heard()
  sent()
  OBC[DEVICE_BINDING](DEVICE_BINDING, "BLIND_DEVICE", false)
  T.eq("an unbind is offline", heard(), { "online false" })
  OBC[DEVICE_BINDING](DEVICE_BINDING, "BLIND_DEVICE", true)
  T.eq("a bind asks for the state", sent(), { "read" })
  showing(35)
  at(35, "snapshot")
  T.eq("and a proxy showing the new blind's level is told only what that blind has", heard(), {
    "online true",
    "has level true, discrete true",
  })
end

T.section("another blind bound: the proxy is told its type, stop and level control, not the last one's")
do
  local tilt = { key = 2, name = "Blind Tilt", aspect = "tilt", position = true, go = true, stop = true }
  start(101, 50)
  heard()
  rebind(tilt)
  heard()
  at(50, "snapshot")
  T.contains("a tilt bound after a lift is a louver", table.concat(heard(), "|"), "type 3")
  rebind(LIFT)
  heard()
  at(50, "snapshot")
  T.contains("a lift bound after a tilt is told its own type again", table.concat(heard(), "|"), "type 0")
  T.eq("which the proxy shows", proxy.type, "Shade")
  rebind(LIFT)
  heard()
  at(50, "snapshot")
  T.excludes("once", table.concat(heard(), "|"), "type")

  start(101, 50)
  proxy.type = "Curtain"
  rebind(tilt)
  at(50, "snapshot")
  reload()
  at(50, "snapshot")
  T.eq("a tilt is a louver still after a driver update", proxy.type, "Louver")
  rebind(LIFT)
  at(50, "snapshot")
  T.eq("and the type picked in Composer comes back with a lift", proxy.type, "Curtain")

  rebind(tilt)
  at(50, "snapshot")
  proxy.type = "Shutter"
  rebind(LIFT)
  at(50, "snapshot")
  T.eq("unless another was picked since", proxy.type, "Shutter")

  start(101, 50)
  proxy.type = "Louver"
  rebind(LIFT)
  at(50, "snapshot")
  T.eq("a lift picked as a louver stays one", proxy.type, "Louver")

  start(101, 50, { key = 1, name = "Blind", aspect = "lift", position = true, go = true, stop = false, ends = true })
  heard()
  rebind(LIFT)
  heard()
  at(50, "snapshot")
  T.contains("a blind with a stop bound after one with none is told so", table.concat(heard(), "|"), "can stop true")
  rebind(LIFT)
  heard()
  at(50, "snapshot")
  T.excludes("once", table.concat(heard(), "|"), "can stop")

  start(101, 50, { key = 1, name = "Blind", aspect = "lift", position = true, go = true, stop = false, ends = true })
  OBC[DEVICE_BINDING](DEVICE_BINDING, "BLIND_DEVICE", false)
  reload()
  rebind(LIFT)
  heard()
  at(50, "snapshot")
  T.contains("and so after a driver update", table.concat(heard(), "|"), "can stop true")

  start(100, 100)
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "50" })
  push({ key = 1, level = 100 }, "report", { refused = tostring(lastCommand()), unsupported = "true" })
  heard()
  rebind({ key = 2, name = "Blind", aspect = "lift", position = true, go = true, stop = true, ends = true })
  heard()
  at(100, "snapshot")
  T.contains("a blind bound after one that refused a level", table.concat(heard(), "|"), "discrete true")
  sent()
  ask("SET_LEVEL_TARGET", { LEVEL_TARGET = "50" })
  T.eq("is sent a level as one", sent(), { "go 50" })
end

T.finish()
