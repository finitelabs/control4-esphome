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

local LIFT = { key = 1, name = "Blind", aspect = "lift", position = true, go = true, stop = true, ends = true }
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

local function ask(cmd, params)
  ReceivedFromProxy(PROXY_BINDING, cmd, params or {})
end

--- The driver, loaded with its proxy showing `shows` (101 after a restart), and the device's first state.
--- @param shows number|nil
--- @param level number|nil The level the device's first state names, none to send none.
--- @param e? table The entity.
local function start(shows, level, e)
  clock, timers, delays, mail, told = 1000000, {}, {}, {}, {}
  entity = e or LIFT
  showing(shows or 101)
  persist:delete("Blind Travel")
  dofile(HERE .. "blind_rig.lua")
  OnDriverInit()
  ShimLateInit()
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
  T.eq("a driver update leaves the proxy at the level, so nothing of it is told", heard(), {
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
  T.eq("which fires what a move of ours does", saw(), { "Target", "Moving", "Closing", "Level" })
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
  T.eq("which fires Stopped, Target Changed and Level Changed", saw(), { "Stopped", "Target", "Level" })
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
  local bare = { key = 1, name = "Blind", aspect = "lift", position = false, go = false, stop = true, ends = true }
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
  T.eq("and a proxy showing the new blind's level is told none", heard(), { "online true" })
end

T.finish()
