-- lib.companions: which companion each binding gets, what is added, named, shown and bound, and what is left alone.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_companions.lua

local T = require("testlib")

require("c4_shim")
local F = require("c4_fixtures")
local bindings = require("lib.bindings")
local companions = require("lib.companions")
local persist = require("lib.persist")

local ME = C4:GetDeviceID()
local LIGHT = "example_light.c4z"
local KITCHEN, OFFICE = 10, 11
local OTHER_HUB = 200

local refreshed, shown, given = 0, {}, {}
function RefreshNavs()
  refreshed = refreshed + 1
end
function C4:SendToDevice(id, command, params)
  if command == "SET_DEVICE_HIDDEN_STATE" then
    shown[#shown + 1] = string.format("%d %d %s", id, params.DEVICE_ID, tostring(params.IS_HIDDEN))
  elseif command == "SET_UPDATE_SETTING" then
    given[#given + 1] = string.format("%d %s=%s", id, params.Name, params.Value)
  end
end

--- @param binding integer
--- @param name? string
--- @param room? integer
--- @return CompanionNeed
local function need(binding, name, room)
  return {
    binding = binding,
    file = LIGHT,
    consumer = 5002,
    class = "EXAMPLE_LIGHT",
    name = name or "Pendant",
    room = room,
  }
end

--- A project with two rooms and the companions given, each with its proxy one id above it; this driver is in the
--- kitchen.
--- @param devices? table<integer, table>
local function project(devices)
  ShimResetDynamicBindings()
  local all = {
    [KITCHEN] = { deviceName = "Kitchen", driverFileName = "roomdevice.c4i" },
    [OFFICE] = { deviceName = "Office", driverFileName = "roomdevice.c4i" },
  }
  for id, device in pairs(devices or {}) do
    device.proxies = { [id + 1] = true }
    all[id] = device
    all[id + 1] = { deviceName = device.deviceName, driverFileName = "proxy.c4i", roomId = device.roomId }
  end
  ShimSetDevices(all)
  ShimSetRoom(KITCHEN)
  ShimSetDriverFiles({ LIGHT })
  companions:reset()
  refreshed, shown, given = 0, {}, {}
end

--- A companion already in the project.
--- @param name string
--- @param room integer
local function existing(name, room)
  return { deviceName = name, driverFileName = LIGHT, roomId = room }
end

--- Runs a setup to its end, answering every add and firing every timer as it goes.
--- @param needs CompanionNeed[]
--- @param options? CompanionOptions
--- @return CompanionResult|nil result
local function run(needs, options)
  local result
  companions:setup(needs, options):next(function(r)
    result = r
  end)
  for _ = 1, 20 do
    if result then
      break
    end
    ShimAnswerAdds()
    ShimFireTimers()
  end
  return result
end

--- Whether the kitchen, which doesn't list a proxy here, was told to show it and no room was told to hide it.
--- @param proxy integer
--- @return boolean
local function shownInKitchen(proxy)
  local seen = false
  for _, line in ipairs(shown) do
    if line:find("true", 1, true) then
      return false
    end
    seen = seen or line == string.format("%d %d false", KITCHEN, proxy)
  end
  return seen
end

local function consumerOf(binding)
  return next(C4:GetBoundConsumerDevices(ME, binding) or {})
end

T.section("A binding with no companion gets a new one, named, in this driver's room, shown there")
project()
local result = run({ need(5012, "Kitchen Pendant") })
local light = consumerOf(5012)
T.eq("one was added", result and result.added, 1)
T.eq("it is bound to the binding", light and C4:GetBoundProviderDevice(light, 5002), ME)
T.eq("its proxy has the need's name", light and C4:GetDeviceDisplayName(light + 1), "Kitchen Pendant")
T.eq("it is in this driver's room", light and C4:GetDevices({ DeviceIds = tostring(light) })[light].roomId, KITCHEN)
table.sort(shown)
T.eq("its room, which doesn't list it, is told to show it, and no other room is told", shown, {
  string.format("%d %d false", KITCHEN, light + 1),
})
T.eq("Navigators are refreshed once", refreshed, 1)

T.section("A new light, which shows in its own room only, is told nothing, so it can be moved")
do
  local addDevice, new = C4.AddDevice, nil
  function C4:AddDevice(file, room, name, done)
    return addDevice(self, file, room, name, function(id, ...)
      new = id
      return done(id, ...)
    end)
  end
  ShimSetUIRequest(function(room, request)
    return room == KITCHEN and request == "GET_LIGHT_DEVICES" and new and "<id>" .. new + 1 .. "</id>" or ""
  end)
  for _, late in ipairs({ false, true }) do
    project()
    companions:setup({ need(5012) })
    if late then
      ShimFireTimers()
    end
    ShimAnswerAdds()
    ShimFireTimers()
    local when = late and "added after its timeout" or "added in time"
    T.truthy(when .. ": it is on its binding", consumerOf(5012))
    T.eq(when .. ": no room is told", shown, {})
    T.eq(when .. ": Navigators are refreshed", refreshed, 1)
  end
  C4.AddDevice = addDevice
  ShimSetUIRequest(nil)
end

T.section("A new thermostat, which shows in every room and takes each free one, is left so")
do
  local TEMPERATURE, TEMPERATURE_CONTROL, SELECTION = 12, 13, 7000
  local addDevice, proxy = C4.AddDevice, nil
  function C4:AddDevice(file, room, name, done)
    return addDevice(self, file, room, name, function(id, ...)
      proxy = id + 1
      for _, free in ipairs({ KITCHEN, OFFICE }) do
        C4:Bind(proxy, SELECTION, free, TEMPERATURE, "TEMPERATURE")
        C4:Bind(proxy, SELECTION, free, TEMPERATURE_CONTROL, "TEMPERATURE_CONTROL")
      end
      ShimSetUIRequest(function(_, request)
        return request == "GET_COMFORT_DEVICES" and "<id>" .. proxy .. "</id>" or ""
      end)
      return done(id, ...)
    end)
  end
  project()
  run({ need(5012, "Hall") })
  T.truthy("it is on its binding", consumerOf(5012))
  T.eq("no room is told", shown, {})
  T.eq("both rooms stay connected to it", {
    C4:GetBoundProviderDevice(KITCHEN, TEMPERATURE),
    C4:GetBoundProviderDevice(OFFICE, TEMPERATURE),
    C4:GetBoundProviderDevice(OFFICE, TEMPERATURE_CONTROL),
  }, { proxy, proxy, proxy })
  C4.AddDevice = addDevice
  ShimSetUIRequest(nil)
end

T.section("A new companion Director binds by itself, before the add answers, is added, not failed")
do
  local addDevice, bind, binds = C4.AddDevice, Bind, 0
  function C4:AddDevice(file, room, name, done)
    return addDevice(self, file, room, name, function(id, ...)
      C4:Bind(ME, 5012, id, 5002, "EXAMPLE_LIGHT")
      return done(id, ...)
    end)
  end
  function Bind(...)
    binds = binds + 1
    return bind(...)
  end
  for _, late in ipairs({ false, true }) do
    project()
    companions:begin()
    binds = 0
    local autobound
    companions:setup({ need(5012) }):next(function(r)
      autobound = r
    end)
    if late then
      ShimFireTimers()
    end
    ShimAnswerAdds()
    ShimFireTimers()
    local when = late and "added after its timeout" or "added in time"
    local id = consumerOf(5012)
    T.truthy(when .. ": it is on its binding", id)
    T.eq(when .. ": it is counted", autobound and { autobound.added, autobound.failed }, late and { 0, 1 } or { 1, 0 })
    T.eq(when .. ": it is not bound twice", binds, 0)
    T.eq(when .. ": Navigators are refreshed", refreshed, 1)
    C4:Unbind(id, 5002)
    local again = run({ need(5012) })
    T.eq(when .. ": unbound, it is bound again, so it was remembered", again and again.rebound, 1)
  end
  C4.AddDevice, Bind = addDevice, bind
end

T.section("A need's own room is where a new one goes")
project()
run({ need(5012, "Desk Lamp", OFFICE) })
light = consumerOf(5012)
T.eq("it is in the office", light and C4:GetDevices({ DeviceIds = tostring(light) })[light].roomId, OFFICE)

T.section("A binding already bound is left alone, its companion and name too")
project({ [500] = existing("Island", KITCHEN) })
Bind(ME, 5012, 500, 5002, "EXAMPLE_LIGHT")
result = run({ need(5012, "Kitchen Pendant") })
T.eq("it is kept", result and result.kept, 1)
T.eq("nothing is added", ShimPendingAdds(), 0)
T.eq("the companion keeps its name", C4:GetDeviceDisplayName(500), "Island")
T.eq("Navigators are not refreshed", refreshed, 0)

T.section("A binding removed in Connections is bound again to the same companion")
C4:Unbind(500, 5002)
result = run({ need(5012, "Kitchen Pendant") })
T.eq("it is bound again", result and result.rebound, 1)
T.eq("to the companion it had", consumerOf(5012), 500)
T.eq("nothing is added", result and result.added, 0)

T.section("A companion bound to another hub is left there, and the binding gets a new one")
project()
run({ need(5012) })
local first = consumerOf(5012)
C4:Unbind(first, 5002)
Bind(OTHER_HUB, 7000, first, 5002, "EXAMPLE_LIGHT")
result = run({ need(5012) })
T.eq("a new one is added", result and result.added, 1)
T.neq("the binding has the new one", consumerOf(5012), first)
T.eq("the first stays with the other hub", C4:GetBoundProviderDevice(first, 5002), OTHER_HUB)

T.section("A deleted companion is replaced")
project()
run({ need(5012) })
first = consumerOf(5012)
C4:Unbind(first, 5002)
ShimSetDeviceHidden(first, true)
result = run({ need(5012) })
T.eq("a new one is added", result and result.added, 1)
T.neq("and bound", consumerOf(5012), first)

T.section("A missing driver file adds nothing, and is tried once")
project()
ShimSetDriverFiles({})
local adds = 0
local addDevice = C4.AddDevice
C4.AddDevice = function(...)
  adds = adds + 1
  return addDevice(...)
end
result = run({ need(5012), need(5013) })
C4.AddDevice = addDevice
T.eq("it is reported missing, once", result and result.missing, { LIGHT })
T.eq("one add was tried", adds, 1)
T.eq("nothing is bound", consumerOf(5012) or consumerOf(5013), nil)
T.eq("Navigators are not refreshed", refreshed, 0)

T.section("Spares: none by default")
project({ [500] = existing("Pantry", KITCHEN) })
result = run({ need(5012) })
T.eq("a new one is added", result and result.added, 1)
T.eq("the spare stays bound to nothing", C4:GetBoundProviderDevice(500, 5002), 0)

T.section("Spares: one in the need's room is taken and keeps its name")
project({ [500] = existing("Pantry", KITCHEN), [510] = existing("Desk", OFFICE) })
result = run({ need(5012, "Kitchen Pendant") }, { spares = "room" })
T.eq("the kitchen spare is bound", consumerOf(5012), 500)
T.eq("it keeps its name", C4:GetDeviceDisplayName(500), "Pantry")
T.eq("nothing is added", result and result.added, 0)
T.eq("Navigators are refreshed", refreshed, 1)

T.section("Spares: one in another room is left alone under 'room'")
project({ [510] = existing("Desk", OFFICE) })
result = run({ need(5012) }, { spares = "room" })
T.eq("a new one is added", result and result.added, 1)
T.eq("the office spare stays bound to nothing", C4:GetBoundProviderDevice(510, 5002), 0)

T.section("Spares: 'any' takes one from any room, renamed with renameSpares")
project({ [510] = existing("Desk", OFFICE) })
result = run({ need(5012, "Kitchen Pendant") }, { spares = "any", renameSpares = true })
T.eq("the office spare is bound", consumerOf(5012), 510)
T.eq("it is renamed", C4:GetDeviceDisplayName(510), "Kitchen Pendant")

T.section("Spares: 'named' takes one from any room only with the need's name")
project({ [500] = existing("Pantry", KITCHEN), [510] = existing("Kitchen Pendant", OFFICE) })
result = run({ need(5012, "Kitchen Pendant"), need(5013, "Hall Pendant") }, { spares = "named" })
T.eq("the one with its name is bound, from another room", consumerOf(5012), 510)
T.eq("a need no spare has the name of gets a new one", result and { result.spares, result.added }, { 1, 1 })
T.eq("the spare with another name stays bound to nothing", C4:GetBoundProviderDevice(500, 5002), 0)

T.section("A companion another binding had is not a spare")
project({ [500] = existing("Pantry", KITCHEN) })
Bind(ME, 5012, 500, 5002, "EXAMPLE_LIGHT")
run({ need(5012) })
C4:Unbind(500, 5002)
result = run({ need(5013) }, { spares = "any" })
T.eq("a new one is added for the other binding", result and result.added, 1)
T.eq("the first binding's companion stays bound to nothing", C4:GetBoundProviderDevice(500, 5002), 0)

T.section("Adds go one at a time, spaced")
project()
local done
companions:setup({ need(5012), need(5013) }):next(function(r)
  done = r
end)
T.eq("one add at a time", ShimPendingAdds(), 1)
ShimAnswerAdds()
T.eq("the next waits for the spacing", ShimPendingAdds(), 0)
ShimFireTimers()
T.eq("then it is added", ShimPendingAdds(), 1)
ShimAnswerAdds()
ShimFireTimers()
T.eq("both are added", done and done.added, 2)

T.section("A new companion starts with this driver's update settings, and no other is sent them")
project({ [500] = existing("Island", KITCHEN), [510] = existing("Pantry", KITCHEN) })
Bind(ME, 5010, 500, 5002, "EXAMPLE_LIGHT")
Properties["Automatic Updates"], Properties["Update Channel"] = "Off", "Prerelease"
companions:setup({ need(5010), need(5011), need(5012), need(5013) }, { spares = "room" })
ShimAnswerAdds()
light = consumerOf(5012)
table.sort(given)
T.eq("as soon as it is added", given, {
  string.format("%d Automatic Updates=Off", light),
  string.format("%d Update Channel=Prerelease", light),
})
for _ = 1, 20 do
  ShimAnswerAdds()
  ShimFireTimers()
end
T.eq("the next one too", #given, 4)
Properties["Update Channel"] = nil
project()
run({ need(5012) })
T.eq("but for one this driver doesn't have", given, { string.format("%d Automatic Updates=Off", consumerOf(5012)) })
Properties["Automatic Updates"] = nil

T.section("A second setup while one runs is refused")
project()
local refused
companions:setup({ need(5012) })
companions:setup({ need(5013) }):next(nil, function(err)
  refused = err
end)
T.eq("it is refused", refused, "a companion setup is already running")
ShimAnswerAdds()
ShimFireTimers()

local function lights()
  local n = 0
  for _ in pairs(C4:GetDevices({ C4iNames = LIGHT })) do
    n = n + 1
  end
  return n
end

T.section("'wanted' is asked just before each add, and a need it turns down is passed over")
project({ [500] = existing("Island", KITCHEN), [510] = existing("Pantry", KITCHEN) })
Bind(ME, 5010, 500, 5002, "EXAMPLE_LIGHT")
local needs = {}
for i, name in ipairs({ "Island", "Pantry", "Porch", "Desk", "Stairs", "Hall" }) do
  needs[i] = need(5009 + i, name)
  needs[i].spot = name:lower()
end
local asked, steps = {}, {}
result = run(needs, {
  spares = "room",
  wanted = function(asking)
    asked[#asked + 1] = string.format("%s with %d in the project", asking.spot, lights())
    return asking.spot ~= "porch" and asking.spot ~= "hall"
  end,
  progress = function(at, total)
    steps[#steps + 1] = string.format("%d/%d", at, total)
  end,
})
T.eq("it is asked for each need about to get a new one, after the add before it", asked, {
  "porch with 2 in the project",
  "desk with 2 in the project",
  "stairs with 3 in the project",
  "hall with 4 in the project",
})
T.eq("the others get their companions, and nothing counts as failed", result, {
  kept = 1,
  rebound = 0,
  spares = 1,
  added = 2,
  unwanted = 2,
  failed = 0,
  missing = {},
  stopped = false,
})
T.truthy("the ones wanted are bound", consumerOf(5013) and consumerOf(5014))
T.eq("the ones turned down have nothing", consumerOf(5012) or consumerOf(5015), nil)
T.eq("nothing was added for them", lights(), 4)
T.eq("progress counts every need", steps, { "1/6", "2/6", "3/6", "4/6", "5/6", "6/6" })
result = run({ need(5012, "Porch") })
T.eq("a later setup that wants it adds it", result and result.added, 1)

T.section("'wanted' is not asked again for a driver file the controller doesn't have")
project()
ShimSetDriverFiles({})
asked = {}
result = run({ need(5012), need(5013) }, {
  wanted = function(asking)
    asked[#asked + 1] = asking.binding
    return true
  end,
})
T.eq("it is asked for the first only", asked, { 5012 })
T.eq("the file is reported missing, and no need as not wanted", result and { result.missing, result.unwanted }, {
  { LIGHT },
  0,
})

T.section("An add that answers after its timeout fails, the next goes on, and the late one takes its binding")
project()
Properties["Automatic Updates"] = "Off"
done = nil
companions:setup({ need(5012), need(5013) }):next(function(r)
  done = r
end)
ShimFireTimers()
T.eq("the second is asked for while the first has no answer", ShimPendingAdds(), 2)
ShimAnswerAdds()
ShimFireTimers()
T.eq("one failed and one was added", done and { done.failed, done.added }, { 1, 1 })
light = consumerOf(5012)
T.truthy("the late one is bound to the first binding", light)
T.truthy("and shown in its room", light and shownInKitchen(light + 1))
table.sort(given)
local other = consumerOf(5013)
T.eq("both start with this driver's update settings", given, {
  string.format("%d Automatic Updates=Off", math.min(light, other)),
  string.format("%d Automatic Updates=Off", math.max(light, other)),
})
Properties["Automatic Updates"] = nil
result = run({ need(5012), need(5013) })
T.eq("a second setup keeps both", result and { result.kept, result.added }, { 2, 0 })
T.eq("the project has two", lights(), 2)

T.section("A late answer and a second setup's add for the same binding leave one companion on it")
project()
companions:setup({ need(5012) })
ShimFireTimers()
done = nil
companions:setup({ need(5012) }):next(function(r)
  done = r
end)
T.eq("both adds are unanswered", ShimPendingAdds(), 2)
ShimAnswerAdds()
ShimFireTimers()
local onBinding = 0
for _ in pairs(C4:GetBoundConsumerDevices(ME, 5012) or {}) do
  onBinding = onBinding + 1
end
T.eq("one companion is on the binding", onBinding, 1)
T.eq("the second setup's add counts failed", done and { done.added, done.failed }, { 0, 1 })
local left
for id in pairs(C4:GetDevices({ C4iNames = LIGHT })) do
  if C4:GetBoundProviderDevice(id, 5002) == 0 then
    left = id
  end
end
T.truthy("the one left bound to nothing is shown in its room", left and shownInKitchen(left + 1))

T.section("A companion whose bind does not hold is bound again by the next setup, not added beside")
project()
local bind = C4.Bind
C4.Bind = function() end
result = run({ need(5012) })
C4.Bind = bind
T.eq("it failed", result and result.failed, 1)
local only = next(C4:GetDevices({ C4iNames = LIGHT }))
T.truthy("it is shown in its room", only and shownInKitchen(only + 1))
result = run({ need(5012) })
T.eq("the next setup binds it again", result and { result.rebound, result.added }, { 1, 0 })
T.eq("the project has one", lights(), 1)

-- The companion's .c4z as the host embeds it in its own package.
local EMBEDDED = "example_light package 20261125"

--- Sets up the controller's driver store and the host's package. `stored` is what the store holds, `running` is the
--- version the project's companions run, `version` is the host's own version, and `embedded` is the copy the host
--- embeds. Returns a function that undoes the setup.
--- @param opts { stored?: string, running?: string, embedded?: string, version?: string }
local function store(opts)
  local root, package, unpacked = ShimFiles("C4Z_ROOT"), ShimFiles("C4Z/c4z"), ShimFiles("C4Z_ROOT/example_light")
  root[LIGHT], package[LIGHT], unpacked["driver.xml"] = opts.stored, opts.embedded, nil
  if opts.running then
    unpacked["driver.xml"] = "<devicedata><version>" .. opts.running .. "</version></devicedata>"
  end
  local config = C4.GetDriverConfigInfo
  function C4:GetDriverConfigInfo(section)
    if section == "version" then
      return opts.version
    end
    return config(self, section)
  end
  return function()
    C4.GetDriverConfigInfo = config
  end
end

--- @param capture table
--- @return integer count The update requests sent for the companion's file.
local function updatesSent(capture)
  local count = 0
  for _, write in ipairs(capture.writes) do
    if write:find("UpdateProjectC4i", 1, true) and write:find(LIGHT, 1, true) then
      count = count + 1
    end
  end
  return count
end

--- Installs the copy the host embeds, as a host does at start.
--- @return string|nil refused The reason the install was refused, or nil if it wasn't.
local function install()
  local refused
  InstallDrivers({ { name = LIGHT } }):next(nil, function(err)
    refused = err
  end)
  return refused
end

T.section("A companion the host embeds is put in the store and added when the store has none")
project()
ShimSetDriverFiles({})
local restore = store({ embedded = EMBEDDED, version = "20261125" })
local tcp = F.captureTcpClient()
result = run({ need(5012, "Kitchen Pendant") })
T.eq("the store has the embedded copy", ShimFiles("C4Z_ROOT")[LIGHT], EMBEDDED)
T.eq("one was added", result and { result.added, #result.missing }, { 1, 0 })
T.eq("no update is asked for, with no companion in the project", updatesSent(tcp), 0)
tcp.restore()
restore()

T.section("A companion the host does not embed, and the store does not have, is missing")
project()
ShimSetDriverFiles({})
restore = store({ version = "20261125" })
result = run({ need(5012) })
T.eq("it is missing", result and result.missing, { LIGHT })
T.eq("nothing is put in the store", ShimFiles("C4Z_ROOT")[LIGHT], nil)
restore()

T.section("Companions on an older version are updated to the one the host embeds")
project({ [500] = existing("Island", KITCHEN) })
restore = store({ stored = "older package", running = "20261101", embedded = EMBEDDED, version = "20261125" })
tcp = F.captureTcpClient()
T.eq("the install is not refused", install(), nil)
T.eq("the store has the embedded copy", ShimFiles("C4Z_ROOT")[LIGHT], EMBEDDED)
T.eq("Director is asked to update them once", updatesSent(tcp), 1)
tcp.restore()
restore()

T.section("Companions on the host's version or newer are left alone, and so is the store")
for _, running in ipairs({ "20261125", "20261201" }) do
  restore = store({ stored = "their package", running = running, embedded = EMBEDDED, version = "20261125" })
  tcp = F.captureTcpClient()
  T.eq("the install is not refused, running " .. running, install(), nil)
  T.eq("the store keeps its copy, running " .. running, ShimFiles("C4Z_ROOT")[LIGHT], "their package")
  T.eq("no update is asked for, running " .. running, updatesSent(tcp), 0)
  tcp.restore()
  restore()
end

T.section("A copy in the store with no companion of it in the project is left as it is")
restore = store({ stored = "newer package 20261201", embedded = EMBEDDED, version = "20261125" })
T.eq("the install is not refused", install(), nil)
T.eq("the store keeps its copy", ShimFiles("C4Z_ROOT")[LIGHT], "newer package 20261201")
restore()

T.section("An update lost on an earlier start is asked for again")
project({ [500] = existing("Island", KITCHEN) })
restore = store({ stored = EMBEDDED, running = "20261101", embedded = EMBEDDED, version = "20261125" })
tcp = F.captureTcpClient()
install()
T.eq("Director is asked to update them", updatesSent(tcp), 1)
tcp.restore()
restore()

T.section("When a write fails, the install is refused and the store keeps what it had")
local write = C4.FileWrite
local function refuseWrites()
  C4.FileWrite = function()
    return -1
  end
end
restore = store({ embedded = EMBEDDED, version = "20261125" })
refuseWrites()
T.eq("with no copy, the install is refused", install(), "failed to write " .. LIGHT)
T.eq("the store has none", ShimFiles("C4Z_ROOT")[LIGHT], nil)
C4.FileWrite = write
restore()
restore = store({ stored = "older package", running = "20261101", embedded = EMBEDDED, version = "20261125" })
tcp = F.captureTcpClient()
C4.FileWrite = function(self, fh, count, data)
  if data == EMBEDDED then
    return -1
  end
  return write(self, fh, count, data)
end
T.eq(
  "with an older copy, the install is refused",
  install(),
  "failed to write " .. LIGHT .. "; the old file was put back"
)
T.eq("the older copy is put back", ShimFiles("C4Z_ROOT")[LIGHT], "older package")
T.eq("no update is asked for", updatesSent(tcp), 0)
C4.FileWrite = write
tcp.restore()
restore()

T.section("Two needs for one file put it in the store and ask for its update once")
project({ [500] = existing("Island", KITCHEN) })
restore = store({ stored = "older package", running = "20261101", embedded = EMBEDDED, version = "20261125" })
tcp = F.captureTcpClient()
run({ need(5012, "Kitchen Pendant"), need(5013, "Island") })
T.eq("Director is asked once", updatesSent(tcp), 1)
tcp.restore()
restore()

T.section("Setup still works when the controller won't open the store")
project()
local setDir = C4.FileSetDir
C4.FileSetDir = function(self, dir, ...)
  if dir == "C4Z_ROOT" then
    error("Invalid alias: C4Z_ROOT")
  end
  return setDir(self, dir, ...)
end
T.truthy("the install is refused", install())
result = run({ need(5012, "Kitchen Pendant") })
T.eq("a setup still adds", result and result.added, 1)
result = run({ need(5013, "Island") })
T.eq("and the next setup runs too", result and result.added, 1)
C4.FileSetDir = setDir

--- A need with a key.
--- @param binding integer
--- @param key string
--- @return CompanionNeed
local function keyed(binding, key)
  local n = need(binding, key)
  n.key = key
  return n
end

--- A project with no record yet, as an item that starts for the first time or was updated from a version with none.
--- @param devices? table<integer, table>
local function unrecorded(devices)
  project(devices)
  persist:delete("CompanionsSetUp")
end

--- Deletes a binding's companion, as an integrator does in Composer.
--- @param binding integer
local function delete(binding)
  local id = consumerOf(binding)
  C4:Unbind(id, 5002)
  ShimSetDeviceHidden(id, true)
end

--- @param needs CompanionNeed[]
--- @return CompanionResult|nil
local function runNew(needs)
  local result
  companions:setupNew(needs):next(function(r)
    result = r
  end)
  for _ = 1, 20 do
    if result then
      break
    end
    ShimAnswerAdds()
    ShimFireTimers()
  end
  return result
end

T.section("A new item sets up each device once: one deleted later isn't added again by itself")
unrecorded()
companions:begin({})
result = runNew({ keyed(5012, "porch"), keyed(5013, "hall") })
T.eq("both are added", result and result.added, 2)
delete(5012)
result = runNew({ keyed(5012, "porch"), keyed(5013, "hall"), keyed(5014, "desk") })
T.eq("only the new device gets one", result and { result.added, result.kept }, { 1, 0 })
T.eq("the deleted one stays deleted", consumerOf(5012), nil)
result = run({ keyed(5012, "porch"), keyed(5013, "hall"), keyed(5014, "desk") })
T.eq("the action adds it again", result and { result.added, result.kept }, { 1, 2 })

T.section("An item updated from a version with no record adds nothing for the devices it had")
unrecorded()
companions:begin({ "porch", "hall" })
result = runNew({ keyed(5012, "porch"), keyed(5013, "hall"), keyed(5014, "desk") })
T.eq("only the device found after the update gets one", result and result.added, 1)
T.eq("the ones it had, set up by hand or not at all, are left alone", consumerOf(5012) or consumerOf(5013), nil)

T.section("begin records only once, so a later start changes nothing")
unrecorded()
companions:begin({})
companions:begin({ "porch" })
result = runNew({ keyed(5012, "porch") })
T.eq("the device is still new", result and result.added, 1)

T.section("A setup that gives no companion records nothing, so the next one tries again")
unrecorded()
companions:begin({})
ShimSetDriverFiles({})
ShimFiles("C4Z_ROOT")[LIGHT], ShimFiles("C4Z/c4z")[LIGHT] = nil, nil
result = runNew({ keyed(5012, "porch") })
T.eq("the file is missing", result and result.missing, { LIGHT })
ShimSetDriverFiles({ LIGHT })
result = runNew({ keyed(5012, "porch") })
T.eq("the next setup adds it", result and result.added, 1)
unrecorded()
companions:begin({})
companions:setupNew({ keyed(5012, "porch") }, {
  wanted = function()
    return false
  end,
})
result = runNew({ keyed(5012, "porch") })
T.eq("one turned down by wanted is added later", result and result.added, 1)

T.section("A need with no key is passed over by setupNew")
unrecorded()
companions:begin({})
result = runNew({ need(5012) })
T.eq("nothing is added", result and result.added, 0)

T.section("markDone, forget, forgetAll and reset")
unrecorded()
companions:begin({})
companions:markDone({ "porch" })
result = runNew({ keyed(5012, "porch") })
T.eq("a device marked done gets nothing", result and result.added, 0)
companions:forget({ "porch" })
result = runNew({ keyed(5012, "porch") })
T.eq("a device forgotten is set up again", result and result.added, 1)
local porch = consumerOf(5012)
C4:Unbind(porch, 5002)
companions:forgetAll()
result = runNew({ keyed(5012, "porch") })
T.eq("after forgetAll the companion it had is bound again, not added beside", result and result.rebound, 1)
T.eq("it is the same companion", consumerOf(5012), porch)
result = runNew({ keyed(5012, "porch") })
T.eq("one bound again is recorded, so the next run passes it over", result and { result.kept, result.rebound }, {
  0,
  0,
})
local reset = consumerOf(5012)
C4:Unbind(reset, 5002)
companions:reset()
companions:begin({ "porch" })
result = runNew({ keyed(5012, "porch") })
T.eq("after reset, and a start, the device is set up again, with a new companion", result and result.added, 1)

T.section("A need kept or given a spare is recorded")
unrecorded({ [500] = existing("Pantry", KITCHEN), [510] = existing("Island", KITCHEN) })
companions:begin({})
Bind(ME, 5012, 500, 5002, "EXAMPLE_LIGHT")
result = run({ keyed(5012, "porch"), keyed(5013, "hall") }, { spares = "room" })
T.eq("one kept, one given a spare", result and { result.kept, result.spares }, { 1, 1 })
C4:Unbind(500, 5002)
C4:Unbind(510, 5002)
result = runNew({ keyed(5012, "porch"), keyed(5013, "hall") })
T.eq("neither is set up again by itself", result and { result.added, result.rebound }, { 0, 0 })

T.section("A forget, forgetAll or reset while a setup runs isn't undone when it ends")
for _, case in ipairs({ "forget", "forgetAll", "reset" }) do
  unrecorded()
  companions:begin({})
  local ended
  companions:setupNew({ keyed(5012, "porch"), keyed(5013, "hall") }):next(function(r)
    ended = r
  end)
  ShimAnswerAdds()
  if case == "forget" then
    companions:forget({ "porch" })
  else
    companions[case](companions)
  end
  for _ = 1, 20 do
    if ended then
      break
    end
    ShimAnswerAdds()
    ShimFireTimers()
  end
  delete(5012)
  delete(5013)
  result = runNew({ keyed(5012, "porch"), keyed(5013, "hall") })
  T.eq(case .. ": the forgotten device is set up again", result and result.added, case == "forget" and 1 or 2)
end

T.section("Only begin starts the record")
unrecorded()
run({ keyed(5012, "porch") })
companions:markDone({ "desk" })
companions:forgetAll()
companions:reset()
companions:begin({ "porch" })
delete(5012)
result = runNew({ keyed(5012, "porch"), keyed(5014, "desk") })
T.eq(
  "setup, markDone, forgetAll and reset before it record nothing, and begin records what it is given",
  result and result.added,
  1
)
T.truthy("the device begin was given gets nothing", consumerOf(5012) == nil)

T.section("forget drops only the keys it is given")
unrecorded()
companions:begin({ "porch", "hall" })
companions:forget({ "porch" })
result = runNew({ keyed(5012, "porch"), keyed(5013, "hall") })
T.eq("the other stays recorded", result and result.added, 1)

T.section("A need whose bind does not hold is not recorded")
unrecorded()
companions:begin({})
local bind = C4.Bind
C4.Bind = function() end
result = runNew({ keyed(5012, "porch") })
C4.Bind = bind
T.eq("it failed", result and result.failed, 1)
result = runNew({ keyed(5012, "porch") })
T.eq("the next run binds it again", result and result.rebound, 1)

T.section("setupNew is rejected until begin has run, and begin is the library's restore")
unrecorded()
local refusal
companions:setupNew({ keyed(5012, "porch") }):next(nil, function(err)
  refusal = err
end)
T.eq("it is rejected", refusal, "begin has not run")
T.eq("nothing is added", ShimPendingAdds(), 0)
T.eq("a driver owes begin in OnDriverLateInit", companions.RESTORE, { method = "begin", phase = "OnDriverLateInit" })

T.section("No way of failing records a need")
do
  local bind = C4.Bind
  local function failing(name, setupProject, options)
    unrecorded(setupProject and setupProject() or nil)
    companions:begin({})
    if setupProject then
      Bind(ME, 5012, 500, 5002, "EXAMPLE_LIGHT")
      run({ keyed(5012, "porch") })
      C4:Unbind(500, 5002)
      companions:forget({ "porch" })
    end
    C4.Bind = function() end
    result = run({ keyed(5012, "porch") }, options)
    C4.Bind = bind
    T.eq(name .. ": it failed", result and result.failed, 1)
    result = runNew({ keyed(5012, "porch") })
    T.eq(name .. ": the next run sets it up", result and (result.rebound + result.spares + result.added), 1)
  end
  failing("a rebind to the companion it had", function()
    return { [500] = existing("Pantry", KITCHEN) }
  end)
  unrecorded({ [500] = existing("Pantry", KITCHEN) })
  companions:begin({})
  C4.Bind = function() end
  result = run({ keyed(5012, "porch") }, { spares = "room" })
  C4.Bind = bind
  T.eq("a spare's bind: it failed", result and result.failed, 1)
  result = runNew({ keyed(5012, "porch") })
  T.eq("a spare's bind: the next run sets it up", result and result.rebound, 1)
end
unrecorded()
companions:begin({})
local ended
companions:setupNew({ keyed(5012, "porch") }):next(function(r)
  ended = r
end)
ShimFireTimers()
T.eq("an add that never answers fails", ended and ended.failed, 1)
ShimAnswerAdds()
T.truthy("and binds when it answers late", consumerOf(5012))
result = runNew({ keyed(5012, "porch") })
T.eq("the late one isn't recorded by its own run, so the next keeps it", result and result.kept, 1)
result = runNew({ keyed(5012, "porch") })
T.eq("and records it", result and result.kept, 0)

T.section("A reset while a setup runs ends it")
unrecorded()
companions:begin({})
ended, refreshed = nil, 0
local addsAsked = 0
local addDevice = C4.AddDevice
C4.AddDevice = function(...)
  addsAsked = addsAsked + 1
  return addDevice(...)
end
companions:setupNew({ keyed(5012, "porch"), keyed(5013, "hall") }):next(function(r)
  ended = r
end)
ShimAnswerAdds()
companions:reset()
for _ = 1, 20 do
  ShimAnswerAdds()
  ShimFireTimers()
end
C4.AddDevice = addDevice
T.eq("no add is asked for after it", addsAsked, 1)
T.eq("it resolves with the one added before, as stopped", ended and { ended.added, ended.stopped }, { 1, true })
T.eq("nothing is added after it", consumerOf(5013), nil)
T.eq("no companion is remembered", persist:get("Companions"), nil)
companions:setupNew({ keyed(5014, "desk") }):next(function(r)
  ended = r
end)
T.eq("an add under way at the reset", ShimPendingAdds(), 1)
companions:reset()
ShimAnswerAdds()
for _ = 1, 20 do
  ShimFireTimers()
end
T.eq("is left bound to nothing", consumerOf(5014), nil)
T.eq("and remembered by nothing", persist:get("Companions"), nil)
companions:setupNew({ keyed(5015, "stairs") })
ShimFireTimers()
companions:reset()
ShimAnswerAdds()
T.eq("an add that answers after its timeout and a reset binds nothing", consumerOf(5015), nil)
T.eq("and is remembered by nothing", persist:get("Companions"), nil)

T.section("A need kept after a reset remembers nothing")
unrecorded({ [500] = existing("Island", KITCHEN) })
companions:begin({})
Bind(ME, 5013, 500, 5002, "EXAMPLE_LIGHT")
persist:set("Companions", nil)
ended = nil
companions:setupNew({ keyed(5012, "porch"), keyed(5013, "hall") }):next(function(r)
  ended = r
end)
ShimAnswerAdds()
companions:reset()
for _ = 1, 20 do
  ShimAnswerAdds()
  ShimFireTimers()
end
T.eq("the run stops before the kept need", ended and { ended.kept, ended.stopped }, { 0, true })
T.eq("so nothing is remembered", persist:get("Companions"), nil)

T.section("A setup asked for straight after a reset runs, and the one it ended doesn't touch it")
unrecorded()
companions:begin({})
local first, second
companions:setupNew({ keyed(5012, "porch") }):next(function(r)
  first = r
end)
companions:reset()
companions:setupNew({ keyed(5013, "hall") }):next(function(r)
  second = r
end, function(err)
  second = err
end)
T.eq("it isn't refused", type(second), "nil")
T.eq("both adds are asked for", ShimPendingAdds(), 2)
ShimAnswerAdds()
T.eq("the first resolves as stopped", first and first.stopped, true)
T.eq("the second is still running", companions.running, true)
for _ = 1, 20 do
  ShimAnswerAdds()
  ShimFireTimers()
end
T.eq("the second adds and records its device", second and { second.added, second.stopped }, { 1, false })
T.eq("the first's companion is left bound to nothing", consumerOf(5012), nil)
result = runNew({ keyed(5013, "hall") })
T.eq("the second's device is recorded", result and result.kept, 0)

T.section("Adds for one binding before and after a reset each keep their own timeout")
for _, oldAnswers in ipairs({ false, true }) do
  unrecorded()
  companions:begin({})
  local held, addDevice = {}, C4.AddDevice
  C4.AddDevice = function(...)
    held[#held + 1] = { ... }
  end
  local function answer(i)
    addDevice(unpack(held[i]))
    ShimAnswerAdds()
  end
  local old, new
  companions:setupNew({ keyed(5012, "porch") }):next(function(r)
    old = r
  end)
  companions:reset()
  companions:setupNew({ keyed(5012, "porch") }):next(function(r)
    new = r
  end)
  local when = oldAnswers and "the ended add answers, the new one never: "
    or "the new add answers, the ended one never: "
  answer(oldAnswers and 1 or 2)
  for _ = 1, 20 do
    ShimFireTimers()
  end
  C4.AddDevice = addDevice
  T.eq(when .. "the ended setup resolves as stopped", old and old.stopped, true)
  T.eq(when .. "the new setup resolves", new and new.stopped, false)
  T.eq(when .. "a later setup isn't refused", companions.running, false)
end

T.section("A reset inside progress or wanted ends the run there")
unrecorded({ [500] = existing("Island", KITCHEN) })
companions:begin({})
Bind(ME, 5012, 500, 5002, "EXAMPLE_LIGHT")
persist:set("Companions", nil)
result = run({ keyed(5012, "porch") }, {
  progress = function()
    companions:reset()
  end,
})
T.eq("a reset in progress keeps no need", result and { result.kept, result.stopped }, { 0, true })
T.eq("and remembers nothing", persist:get("Companions"), nil)
unrecorded()
companions:begin({})
do
  local asked, addDevice = 0, C4.AddDevice
  C4.AddDevice = function(...)
    asked = asked + 1
    return addDevice(...)
  end
  result = run({ keyed(5012, "porch") }, {
    wanted = function()
      companions:reset()
      return true
    end,
  })
  C4.AddDevice = addDevice
  T.eq("a reset in wanted adds nothing", result and { result.added, result.stopped }, { 0, true })
  T.eq("no add is asked for", asked, 0)
end

T.section("A need whose binding a late add took isn't recorded, and forget before begin records nothing")
unrecorded()
companions:begin({})
companions:setupNew({ keyed(5012, "porch") })
ShimFireTimers()
ended = nil
companions:setupNew({ keyed(5012, "porch") }):next(function(r)
  ended = r
end)
ShimAnswerAdds()
for _ = 1, 20 do
  ShimFireTimers()
end
T.eq("the second run's add found the binding taken", ended and ended.failed, 1)
C4:Unbind(consumerOf(5012), 5002)
result = runNew({ keyed(5012, "porch") })
T.eq("so the next run sets it up again", result and result.rebound + result.added, 1)
unrecorded()
companions:forget({ "porch" })
companions:begin({ "porch" })
result = runNew({ keyed(5012, "porch") })
T.eq("forget before begin doesn't start the record", result and result.added, 0)

T.section("A setup during which forgetAll ran resolves, and the next records again")
unrecorded()
companions:begin({})
ended, refreshed = nil, 0
companions:setupNew({ keyed(5012, "porch") }):next(function(r)
  ended = r
end)
companions:forgetAll()
for _ = 1, 20 do
  ShimAnswerAdds()
  ShimFireTimers()
end
T.eq("it resolves", ended and ended.added, 1)
T.eq("Navigators are refreshed", refreshed, 1)
result = runNew({ keyed(5013, "hall") })
T.eq("the next setup adds", result and result.added, 1)
result = runNew({ keyed(5013, "hall") })
T.eq("and records it", result and result.kept, 0)

T.section("A companion added as a reset ends its setup still gets the second install")
project()
ShimSetDriverFiles({})
restore = store({ stored = "older package", embedded = EMBEDDED, version = "20261125" })
tcp = F.captureTcpClient()
do
  local addDevice = C4.AddDevice
  function C4:AddDevice(file, room, name, done)
    return addDevice(self, file, room, name, function(...)
      ShimFiles("C4Z_ROOT/example_light")["driver.xml"] = "<devicedata><version>20261101</version></devicedata>"
      return done(...)
    end)
  end
  companions:setup({ need(5012) })
  companions:reset()
  ShimAnswerAdds()
  C4.AddDevice = addDevice
end
T.eq("Director is asked to update it", updatesSent(tcp), 1)
tcp.restore()
restore()

T.section("Taking a spare doesn't install the file again")
project({ [500] = existing("Island", KITCHEN) })
restore = store({ stored = "older package", running = "20261101", embedded = EMBEDDED, version = "20261125" })
tcp = F.captureTcpClient()
run({ need(5012) }, { spares = "room" })
T.eq("Director is asked to update it once, at the start", updatesSent(tcp), 1)
tcp.restore()
restore()

T.section("begin installs nothing: a host's embedded drivers are lib.embedded's")
do
  local installs, installDrivers = 0, InstallDrivers
  InstallDrivers = function()
    installs = installs + 1
    return resolve({})
  end
  unrecorded()
  companions:begin({})
  InstallDrivers = installDrivers
  T.eq("no install is asked for", installs, 0)
end

T.section("roomNamed finds the room a name names, by whole words, the longest")
ShimSetDevices({
  [10] = { deviceName = "Bathroom", driverFileName = "roomdevice.c4i" },
  [11] = { deviceName = "Master Bathroom", driverFileName = "roomdevice.c4i" },
  [12] = { deviceName = "Den", driverFileName = "roomdevice.c4i" },
  [13] = { deviceName = "Kid's Room", driverFileName = "roomdevice.c4i" },
  [15] = { deviceName = "Bedroom", driverFileName = "roomdevice.c4i" },
  [14] = { deviceName = "Bedroom", driverFileName = "roomdevice.c4i" },
})
T.eq("of two rooms of one name, the lowest id", companions.roomNamed("Bedroom Lamp"), 14)
T.eq("the longest of two that match", companions.roomNamed("Master Bathroom Floor"), 11)
T.eq("case ignored", companions.roomNamed("bathroom heat"), 10)
T.eq("not inside a word", companions.roomNamed("Garden Lights"), nil)
T.eq("punctuation ignored", companions.roomNamed("Kid's Room: Floor"), 13)
T.eq("none", companions.roomNamed("Sunroom"), nil)
for _, ids in ipairs({ { 900014, 900015 }, { 70031, 1031 }, { 2047, 513 } }) do
  local low, high = math.min(ids[1], ids[2]), math.max(ids[1], ids[2])
  ShimSetDevices({
    [ids[2]] = { deviceName = "Office", driverFileName = "roomdevice.c4i" },
    [ids[1]] = { deviceName = "Office", driverFileName = "roomdevice.c4i" },
  })
  T.eq("and with ids " .. low .. " and " .. high, companions.roomNamed("Office Light"), low)
end

T.section("markGone renames the companion of a device that is gone, once, and takes it off when it is back")
project({ [500] = existing("Island", KITCHEN), [510] = existing("Pantry", KITCHEN) })
Bind(ME, 5012, 500, 5002, "EXAMPLE_LIGHT")
Bind(ME, 5013, 510, 5002, "EXAMPLE_LIGHT")
local GONE = " - REMOVED"
companions:markGone({ [5012] = true, [5013] = false }, GONE)
T.eq("the gone one is renamed", C4:GetDeviceDisplayName(501), "Island - REMOVED")
T.eq("the other is left", C4:GetDeviceDisplayName(511), "Pantry")
companions:markGone({ [5012] = true }, GONE)
T.eq("only once", C4:GetDeviceDisplayName(501), "Island - REMOVED")
companions:markGone({ [5012] = false }, GONE)
T.eq("back, the suffix comes off", C4:GetDeviceDisplayName(501), "Island")
companions:markGone({ [5014] = true }, GONE)
T.eq("a binding with no companion changes nothing", C4:GetDeviceDisplayName(511), "Pantry")

T.section("A companion with two proxies is shown by its first")
project()
do
  local addDevice = C4.AddDevice
  function C4:AddDevice(file, room, name, done)
    return addDevice(self, file, room, name, function(id, info, ...)
      if type(info) == "table" and info.ChildNodes then
        table.insert(info.ChildNodes, { Name = "proxy", Value = tostring(id + 50), Attributes = {}, ChildNodes = {} })
      end
      return done(id, info, ...)
    end)
  end
  run({ need(5012) })
  C4.AddDevice = addDevice
end
light = consumerOf(5012)
T.eq("its first proxy is shown in its room", shown, { string.format("%d %d false", KITCHEN, light + 1) })

T.section("A file the store had, whose version wasn't known, is installed again once a companion is added from it")
project()
ShimSetDriverFiles({})
restore = store({ stored = "older package", embedded = EMBEDDED, version = "20261125" })
tcp = F.captureTcpClient()
do
  local addDevice = C4.AddDevice
  function C4:AddDevice(file, room, name, done)
    return addDevice(self, file, room, name, function(...)
      ShimFiles("C4Z_ROOT/example_light")["driver.xml"] = "<devicedata><version>20261101</version></devicedata>"
      return done(...)
    end)
  end
  result = run({ need(5012) })
  C4.AddDevice = addDevice
end
T.eq("one was added", result and result.added, 1)
T.eq("Director is asked to update it", updatesSent(tcp), 1)
T.eq("the store has the embedded copy", ShimFiles("C4Z_ROOT")[LIGHT], EMBEDDED)
tcp.restore()
restore()

T.section("A deleted binding's number, given to another device, doesn't get the old device's companion")
project()
run({ keyed(5012, "porch") })
light = consumerOf(5012)
C4:RemoveDynamicBinding(5012)
result = run({ keyed(5012, "hall") })
T.eq("the new device gets a new companion", result and { result.rebound, result.added }, { 0, 1 })
T.eq("the old device's companion is left bound to nothing", C4:GetBoundProviderDevice(light, 5002), 0)
project()
run({ keyed(5012, "porch") })
light = consumerOf(5012)
C4:RemoveDynamicBinding(5012)
result = run({ keyed(5012, "porch") })
T.eq("the same device on the number is bound again to its own", result and result.rebound, 1)
T.eq("which is the one it had", consumerOf(5012), light)

T.section("A need with no key goes by its dynamic binding's namespace and key")
project()
bindings:reset()
local porch = bindings:getOrAddDynamicBinding("light", "porch", "CONTROL", true, "Porch", "EXAMPLE_LIGHT")
run({ need(porch.bindingId) })
light = consumerOf(porch.bindingId)
bindings:deleteBinding("light", "porch")
local hall = bindings:getOrAddDynamicBinding("light", "hall", "CONTROL", true, "Hall", "EXAMPLE_LIGHT")
T.eq("the new binding has the deleted one's number", hall.bindingId, porch.bindingId)
result = run({ need(hall.bindingId) })
T.eq("it gets a new companion", result and { result.rebound, result.added }, { 0, 1 })
T.eq("the deleted binding's companion is left bound to nothing", C4:GetBoundProviderDevice(light, 5002), 0)
bindings:reset()

T.section("A companion remembered before keys were is bound again to the need on its binding, and takes its key")
project({ [500] = existing("Island", KITCHEN) })
persist:set("Companions", { ["5012"] = 500 })
result = run({ keyed(5012, "porch") })
T.eq("it is bound again", result and result.rebound, 1)
T.eq("and remembered with the need's key", persist:get("Companions"), { ["5012"] = { id = 500, key = "porch" } })
C4:RemoveDynamicBinding(5012)
result = run({ keyed(5012, "hall") })
T.eq("so another device given the number later doesn't get it", result and { result.rebound, result.added }, { 0, 1 })
T.eq("and it is left bound to nothing", C4:GetBoundProviderDevice(500, 5002), 0)
project({ [500] = existing("Island", KITCHEN) })
Bind(ME, 5012, 500, 5002, "EXAMPLE_LIGHT")
persist:set("Companions", { ["5012"] = 500 })
result = run({ keyed(5012, "porch") })
T.eq("one still bound is kept", result and result.kept, 1)
T.eq("and takes the key too", persist:get("Companions"), { ["5012"] = { id = 500, key = "porch" } })

T.finish()
