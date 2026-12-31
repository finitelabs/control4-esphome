-- ShowOnlyInRoom, ShowInRoom, KeepOnlyInRoom and KeepOnlyInThisRoom (src/lib/utils.lua): which rooms are told to show
-- or hide a proxy, and which stay connected to it.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_show_only_in_room.lua

local T = require("testlib")

require("c4_shim")
require("lib.utils")

local KITCHEN, OFFICE, GARAGE = 10, 11, 12
local LIGHT, PROXY = 100, 101
-- Two thermostats' proxies.
local HALL, SPARE = 201, 203
-- A room's connections for its thermostat, by class, and a thermostat proxy's end of them.
local TEMPERATURE, TEMPERATURE_CONTROL, SELECTION = 12, 13, 7000

local project = {
  [KITCHEN] = { deviceName = "Kitchen", driverFileName = "roomdevice.c4i" },
  [OFFICE] = { deviceName = "Office", driverFileName = "roomdevice.c4i" },
  [GARAGE] = { deviceName = "Garage", driverFileName = "roomdevice.c4i" },
  [LIGHT] = { deviceName = "Pendant", driverFileName = "example_light.c4z", roomId = OFFICE },
  [PROXY] = { deviceName = "Pendant", driverFileName = "light_v2.c4i", roomId = OFFICE },
  [HALL] = { deviceName = "Hall Thermostat", driverFileName = "thermostatV2.c4i", roomId = OFFICE },
  [SPARE] = { deviceName = "Spare Thermostat", driverFileName = "thermostatV2.c4i", roomId = GARAGE },
}
ShimSetDevices(project)

local sent = {}
local shimSendToDevice = C4.SendToDevice
function C4:SendToDevice(id, command, params, ...)
  sent[id] = sent[id] or {}
  table.insert(sent[id], { command = command, params = params })
  return shimSendToDevice(self, id, command, params, ...)
end

local function hiddenState(isHidden)
  return {
    { command = "SET_DEVICE_HIDDEN_STATE", params = { PROXY_GROUP = "ALL", DEVICE_ID = PROXY, IS_HIDDEN = isHidden } },
  }
end

T.section("A proxy shown in one of three rooms is hidden in the other two")
ShowOnlyInRoom(PROXY, OFFICE)
T.eq("the office shows it", sent[OFFICE], hiddenState(false))
T.eq("the kitchen hides it", sent[KITCHEN], hiddenState(true))
T.eq("the garage hides it", sent[GARAGE], hiddenState(true))
T.eq("only the rooms are sent to", TableLength(sent), 3)

--- Connects rooms to the thermostats given and to no other, and forgets what the rooms were sent.
--- @param thermostats table<integer, integer> Each room's thermostat proxy.
local function connected(thermostats)
  ShimResetDynamicBindings()
  for room, proxy in pairs(thermostats) do
    C4:Bind(proxy, SELECTION, room, TEMPERATURE, "TEMPERATURE")
    C4:Bind(proxy, SELECTION, room, TEMPERATURE_CONTROL, "TEMPERATURE_CONTROL")
  end
  sent = {}
end

--- @return table<string, integer[]> proxies Each room's Temperature and Temperature Control thermostat, 0 for none.
local function thermostats()
  local found = {}
  for name, room in pairs({ kitchen = KITCHEN, office = OFFICE, garage = GARAGE }) do
    found[name] = {
      C4:GetBoundProviderDevice(room, TEMPERATURE),
      C4:GetBoundProviderDevice(room, TEMPERATURE_CONTROL),
    }
  end
  return found
end

--- Answers a room's lists as Control4 does, until `lists` is nil.
--- @param lists table<integer, table<string, integer>>|nil By room and list, the proxy it has.
local function showing(lists)
  ShimSetUIRequest(lists and function(room, request)
    local proxy = (lists[room] or {})[request:match("^GET_(%u+)_DEVICES$")]
    return "<sources>" .. (proxy and "<source><id>" .. proxy .. "</id></source>" or "") .. "</sources>"
  end)
end

--- @return table<string, boolean> hidden By room told, whether it was told to hide the proxy.
local function told()
  local found = {}
  for name, room in pairs({ kitchen = KITCHEN, office = OFFICE, garage = GARAGE }) do
    if sent[room] then
      found[name] = sent[room][1].params.IS_HIDDEN
    end
  end
  return found
end

T.section("ShowInRoom tells the room only when none of its lists has the proxy, and no other room")
connected({})
showing({ [KITCHEN] = { COMFORT = HALL }, [OFFICE] = { COMFORT = HALL }, [GARAGE] = { COMFORT = HALL } })
ShowInRoom(HALL, OFFICE)
T.eq("a thermostat, which shows everywhere, is left so", told(), {})
showing({ [KITCHEN] = { COMFORT = HALL } })
ShowInRoom(HALL, OFFICE)
T.eq("one its room doesn't show is shown there, and stays shown in the other", told(), { office = false })

T.section("Only a room that shows a proxy wrongly is told")
for _, list in ipairs({ "LIGHT", "BLIND", "COMFORT", "SECURITY", "WATCH", "LISTEN", "CAMERA", "POOL" }) do
  connected({})
  showing({ [OFFICE] = { [list] = PROXY } })
  KeepOnlyInRoom(PROXY, OFFICE)
  T.eq("one that shows in its own room's " .. list .. " list only is left to follow a move", told(), {})
end
showing({ [KITCHEN] = { COMFORT = HALL }, [OFFICE] = { COMFORT = HALL }, [GARAGE] = { COMFORT = HALL } })
KeepOnlyInRoom(HALL, OFFICE)
T.eq("a thermostat, which shows everywhere, is hidden in the other rooms", told(), { kitchen = true, garage = true })
connected({})
showing({ [KITCHEN] = { COMFORT = HALL } })
KeepOnlyInRoom(HALL, OFFICE)
T.eq("one moved after that is shown in its new room and hidden in the old", told(), { kitchen = true, office = false })
connected({})
showing({ [KITCHEN] = { COMFORT = HALL * 10 } })
KeepOnlyInRoom(HALL, OFFICE)
T.eq("a proxy in no list, as a button tile, which shows nowhere until told, has its own room told", told(), {
  office = false,
})

-- From here on the office is wrong to hide them and the other two to show them, so each room is told.
showing({ [KITCHEN] = { COMFORT = HALL, LIGHT = PROXY }, [GARAGE] = { COMFORT = HALL, LIGHT = PROXY } })

T.section("A thermostat every free room took is left its own room, and another's room is left alone")
connected({ [KITCHEN] = HALL, [OFFICE] = HALL, [GARAGE] = SPARE })
KeepOnlyInRoom(HALL, OFFICE)
T.eq(
  "only the kitchen is freed",
  thermostats(),
  { kitchen = { 0, 0 }, office = { HALL, HALL }, garage = { SPARE, SPARE } }
)
T.eq("the office shows it", sent[OFFICE][1].params.IS_HIDDEN, false)
T.eq("the kitchen hides it", sent[KITCHEN][1].params.IS_HIDDEN, true)
T.eq("the garage hides it", sent[GARAGE][1].params.IS_HIDDEN, true)

T.section("A thermostat moved to a room that has another takes nothing from it")
connected({ [KITCHEN] = HALL, [OFFICE] = SPARE })
KeepOnlyInRoom(HALL, OFFICE)
T.eq("the kitchen is freed, the office keeps its own", thermostats(), {
  kitchen = { 0, 0 },
  office = { SPARE, SPARE },
  garage = { 0, 0 },
})

T.section("A thermostat only its own room has keeps it, and a proxy with no room connection gets none")
local bound = {}
local shimBind, shimUnbind = C4.Bind, C4.Unbind
function C4:Bind(...)
  bound[#bound + 1] = { "Bind", ... }
  return shimBind(self, ...)
end
function C4:Unbind(...)
  bound[#bound + 1] = { "Unbind", ... }
  return shimUnbind(self, ...)
end
connected({ [OFFICE] = HALL, [GARAGE] = SPARE })
bound = {}
KeepOnlyInRoom(HALL, OFFICE)
T.eq("the office's connections are never touched", bound, {})
for name, proxy in pairs({ ["a thermostat"] = HALL, ["a light"] = PROXY }) do
  connected({ [GARAGE] = SPARE })
  bound = {}
  KeepOnlyInRoom(proxy, OFFICE)
  T.eq(name .. " is bound nowhere and frees nothing", bound, {})
  T.eq(name .. " is shown in the office", sent[OFFICE][1].params, {
    PROXY_GROUP = "ALL",
    DEVICE_ID = proxy,
    IS_HIDDEN = false,
  })
  T.eq(name .. " is hidden in the kitchen", sent[KITCHEN][1].params.IS_HIDDEN, true)
end
C4.Bind, C4.Unbind = shimBind, shimUnbind

-- The rooms told, and the connections made, when Navigators were last refreshed.
local refreshed
function RefreshNavs()
  refreshed = { told = TableLength(sent), rooms = thermostats() }
end

--- Runs KeepOnlyInThisRoom in this driver.
--- @param room integer|nil The room the item is in.
--- @param proxies table<integer, true>|nil
--- @param noRoomConnection? boolean Whether its first proxy has no connection for a room, as a floor thermostat.
--- @return string printed
local function keepOnlyInThisRoom(room, proxies, noRoomConnection)
  ShimSetDeviceBindings(HALL, {
    not noRoomConnection
        and { id = SELECTION, type = 2, provider = true, name = "Room Selection", class = "TEMPERATURE" }
      or nil,
  })
  ShimSetRoom(room)
  project[C4:GetDeviceID()] = { deviceName = "Hall Thermostat", driverFileName = "example.c4z", proxies = proxies }
  refreshed = nil
  local _, err, printed = T.capture(KeepOnlyInThisRoom)
  T.eq("it raises nothing", err, nil)
  return printed
end

T.section("The action keeps this driver's proxy in the room the item is in now")
connected({ [KITCHEN] = HALL, [GARAGE] = SPARE })
local printed = keepOnlyInThisRoom(OFFICE, { [HALL] = true, [HALL + 10] = true })
T.eq("every room is told before Navigators are refreshed, the kitchen is freed and the office connected", refreshed, {
  told = 3,
  rooms = { kitchen = { 0, 0 }, office = { HALL, HALL }, garage = { SPARE, SPARE } },
})
T.eq("its first proxy is the one shown", sent[OFFICE][1].params, {
  PROXY_GROUP = "ALL",
  DEVICE_ID = HALL,
  IS_HIDDEN = false,
})
T.truthy(
  "it prints what it did, and nothing about the office's connections",
  printed:find("Hall Thermostat now shows only in Office and is connected to no other room%s*$")
)

--- @param names string
local function namesOther(names)
  T.truthy(
    "it prints that another thermostat has the room's " .. names,
    printed:find(
      "is connected to no other room; another thermostat has this room's " .. names .. ", so change it",
      1,
      true
    )
  )
end

T.section("The action connects the room to the thermostat when the room has none, whatever it had before")
connected({ [GARAGE] = SPARE })
printed = keepOnlyInThisRoom(OFFICE, { [HALL] = true })
local ends = {}
for _, c in ipairs(ShimConnections()) do
  if c.consumer == OFFICE then
    ends[#ends + 1] = { c.provider, c.providerBinding, c.consumerBinding, c.class }
  end
end
T.eq("each connection is on its own class and the thermostat's room connection", ends, {
  { HALL, SELECTION, TEMPERATURE, "TEMPERATURE" },
  { HALL, SELECTION, TEMPERATURE_CONTROL, "TEMPERATURE_CONTROL" },
})
T.truthy("and nothing is left to connect", printed:find("is connected to no other room%s*$"))

T.section("The action says what keeps the room from using the thermostat")
connected({ [KITCHEN] = HALL, [OFFICE] = SPARE })
printed = keepOnlyInThisRoom(OFFICE, { [HALL] = true })
T.eq("a room with another thermostat keeps it", thermostats().office, { SPARE, SPARE })
namesOther("Temperature and Temperature Control")
connected({ [KITCHEN] = HALL, [OFFICE] = SPARE })
C4:Unbind(OFFICE, TEMPERATURE)
printed = keepOnlyInThisRoom(OFFICE, { [HALL] = true })
T.eq("it gets the one that was empty", thermostats().office, { HALL, SPARE })
namesOther("Temperature Control")
for _, half in ipairs({ false, true }) do
  connected(half and { [OFFICE] = SPARE } or {})
  C4:Unbind(OFFICE, TEMPERATURE_CONTROL)
  local before = thermostats().office
  function C4:Bind() end
  printed = keepOnlyInThisRoom(OFFICE, { [HALL] = true })
  C4.Bind = shimBind
  T.eq("a bind that doesn't hold changes nothing in the office", thermostats().office, before)
  T.truthy(
    "and it prints that the room couldn't be connected",
    printed:find("is connected to no other room; the room couldn't be connected to it%s*$")
  )
end

T.section("Ids a controller gives as strings")
do
  local rooms, provider = C4.GetDevicesByC4iName, C4.GetBoundProviderDevice
  function C4:GetDevicesByC4iName(...)
    local out = {}
    for id, name in pairs(rooms(self, ...) or {}) do
      out[tostring(id)] = name
    end
    return out
  end
  function C4:GetBoundProviderDevice(...)
    return tostring(provider(self, ...))
  end
  connected({ [KITCHEN] = HALL, [GARAGE] = SPARE })
  printed = keepOnlyInThisRoom(OFFICE, { [HALL] = true })
  C4.GetDevicesByC4iName, C4.GetBoundProviderDevice = rooms, provider
  T.eq("the kitchen is freed, the office connected and the garage left alone", thermostats(), {
    kitchen = { 0, 0 },
    office = { HALL, HALL },
    garage = { SPARE, SPARE },
  })
  T.eq("and the office alone shows it", {
    sent[OFFICE][1].params.IS_HIDDEN,
    sent[KITCHEN][1].params.IS_HIDDEN,
    sent[GARAGE][1].params.IS_HIDDEN,
  }, { false, true, true })
end

T.section("With no room, or no proxy, the action only prints")
for missing, run in pairs({
  room = function()
    return keepOnlyInThisRoom(nil, { [HALL] = true })
  end,
  proxy = function()
    return keepOnlyInThisRoom(OFFICE)
  end,
}) do
  connected({ [KITCHEN] = HALL })
  printed = run()
  T.truthy("it says there is no " .. missing, printed:find("this driver has no " .. missing, 1, true))
  T.eq("no room is told", sent, {})
  T.eq("the kitchen keeps it", thermostats().kitchen, { HALL, HALL })
  T.eq("Navigators are not refreshed", refreshed, nil)
end

T.section("A thermostat with no connection for a room is shown only there, and connected to nothing")
for _, others in ipairs({ {}, { [OFFICE] = SPARE } }) do
  connected(others)
  local bound = {}
  local shimBind = C4.Bind
  function C4:Bind(...)
    bound[#bound + 1] = { ... }
    return shimBind(self, ...)
  end
  printed = keepOnlyInThisRoom(OFFICE, { [HALL] = true }, true)
  C4.Bind = shimBind
  local when = others[OFFICE] and "with another thermostat in the room" or "in a room with none"
  T.eq(when .. ": nothing is bound", bound, {})
  T.truthy(
    when .. ": it prints that no room uses it",
    printed:find("Hall Thermostat now shows only in Office; it has no connection for a room", 1, true)
  )
  T.eq(when .. ": and says nothing of another thermostat", printed:find("another thermostat", 1, true), nil)
  T.eq(when .. ": Navigators are refreshed", refreshed ~= nil, true)
end

T.finish()
