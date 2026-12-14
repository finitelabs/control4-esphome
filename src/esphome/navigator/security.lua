--- A room's security panel, as its Security pill shows and arms it: the partition bound to the room, what it says of
--- itself, the ways it arms, and what it answers an arm with. It is armed one of the ways the partition lists, with a
--- code where it asks for one, and past its open zones once they were shown.

require("lib.utils")
require("drivers-common-public.global.lib")

local Security = {}

--- The room's binding its security panel is bound to.
local SECURITY_BINDING = 14

--- What a security panel's partition says of itself: 1 while disarmed, its state, what it is in alarm for, and how it
--- is armed.
local PARTITION = { DISARMED = 1002, STATE = 1007, ALARM_TYPE = 1011, ARMED_TYPE = 1012 }
--- The partition's variables the Security pill shows.
Security.WATCHED = { PARTITION.DISARMED, PARTITION.STATE }
--- The partition's variables its own page shows.
Security.PAGE_WATCHED = { PARTITION.DISARMED, PARTITION.STATE, PARTITION.ALARM_TYPE, PARTITION.ARMED_TYPE }

--- What the Security pill says of a partition's state. Any other state shows none.
local WORDS = {
  DISARMED_READY = "Disarmed",
  ARMED = "Armed",
  EXIT_DELAY = "Exit Delay",
}

--- What a partition's page says of each state of it, but armed and in alarm, which say how.
local STATES = {
  DISARMED_READY = "Disarmed Ready",
  DISARMED_NOT_READY = "Disarmed Not Ready",
  EXIT_DELAY = "Exit Delay",
  ENTRY_DELAY = "Entry Delay",
  OFFLINE = "Offline",
}

--- @class PartitionSetup
--- @field armTypes string[] The ways it arms, in the panel's own words, as Arm This Area or Night.
--- @field codeToArm boolean Whether it asks for a code before it arms.

--- @class OnDataToUIEvent What a device sent its navigators.
--- @field device integer|nil The device that sent it.
--- @field data table<string, any> What it sent, each element by its name, as ParseXml gives it.

--- The text of an element.
--- @param value any The element, as ParseXml gives it.
--- @return string|nil text Empty for an empty element; nil where there is none.
local function text(value)
  if type(value) == "table" and next(value) == nil then
    return ""
  end
  return type(value) == "string" and value or nil
end

--- The elements of a list, a lone one as a list of one.
--- @param value any The element or elements, as ParseXml gives them.
--- @return any[] elements Empty where there are none.
local function each(value)
  if value == nil then
    return {}
  end
  return IsList(value) and value or { value }
end

--- What a partition answers a request with, below the answer's outer element.
--- @param panel integer The partition.
--- @param request string What it is asked for, as `GET_SETUP`.
--- @return table<string, any> answer Each element by its name; empty when it answers nothing.
local function ask(panel, request)
  local ok, tree = pcall(ParseXml, tostring(SendUIRequest(panel, request, {}) or ""))
  local _, answer = next(ok and tree or {})
  return type(answer) == "table" and answer or {}
end

--- What an OnDataToUI system event holds: the device that sent it and what it sent.
--- @param event string The event, as XML.
--- @return OnDataToUIEvent sent What it holds.
local function received(event)
  local sent = { data = {} }
  local ok, tree = pcall(ParseXml, event)
  for _, param in ipairs(each(ok and Select(tree, "c4soap", "param") or nil)) do
    local name = Select(param, "_attr", "name")
    if name == "iddevice" then
      sent.device = tointeger(param[1])
    elseif name == "data" and type(param) == "table" then
      sent.data = param
    end
  end
  return sent
end

--- The security panel's partition bound to a room.
--- @param room integer The room.
--- @return integer|nil panel Nil where none is bound.
function Security.panel(room)
  local panel = tointeger(C4:GetBoundProviderDevice(room, SECURITY_BINDING))
  return panel ~= nil and panel > 0 and panel or nil
end

--- Whether a device is a security panel's partition.
--- @param device integer The device.
--- @return boolean partition True for a partition.
function Security.isPartition(device)
  return (C4:GetDevicesByC4iName("security.c4i") or {})[device] ~= nil
end

--- Whether a partition is disarmed, which is when it can be armed.
--- @param panel integer The partition.
--- @return boolean disarmed True while disarmed.
function Security.disarmed(panel)
  return tonumber(C4:GetDeviceVariable(panel, PARTITION.DISARMED)) == 1
end

--- A partition's state, in capitals whatever its driver writes, how it is armed and what it is in alarm for.
--- @param panel integer The partition.
--- @return string state As `DISARMED_READY`.
--- @return string armedType As `Away`.
--- @return string alarmType As `Fire`.
function Security.state(panel)
  return tostring(C4:GetDeviceVariable(panel, PARTITION.STATE) or ""):upper(),
    tostring(C4:GetDeviceVariable(panel, PARTITION.ARMED_TYPE) or ""),
    tostring(C4:GetDeviceVariable(panel, PARTITION.ALARM_TYPE) or "")
end

--- What the Security pill says of a partition: Disarmed, Armed or Exit Delay.
--- @param panel integer The partition.
--- @return string|nil text Nil for any other state.
function Security.text(panel)
  return WORDS[(Security.state(panel))]
end

--- What a partition's page says of it: Disarmed Ready, Armed Away, Fire Alarm and the like.
--- @param panel integer The partition.
--- @return string|nil status Nil for a state it does not name.
function Security.status(panel)
  local state, how, alarm = Security.state(panel)
  if state == "ARMED" then
    return how ~= "" and "Armed " .. how or "Armed"
  elseif state == "ALARM" then
    return alarm ~= "" and alarm .. " Alarm" or "Alarm"
  end
  return STATES[state]
end

--- How a partition arms, from its setup.
--- @param panel integer The partition.
--- @return PartitionSetup setup The ways it arms, and whether it asks for a code.
function Security.setup(panel)
  local answer = ask(panel, "GET_SETUP")
  local setup = { armTypes = {}, codeToArm = toboolean(answer.code_required_to_arm) }
  for name in (text(answer.arm_types) or ""):gmatch("[^,]+") do
    name = name:match("^%s*(.-)%s*$")
    if not IsEmpty(name) then
      table.insert(setup.armTypes, name)
    end
  end
  return setup
end

--- Arm a partition one of its ways, with the code typed for it, if any, and past its open zones once they were shown.
--- The partition answers this driver when it cannot arm, as it answers the touch screen whose Arm button was touched.
--- @param panel integer The partition.
--- @param armType string One of the ways it lists.
--- @param code? string The code typed for it.
--- @param bypass? boolean Whether to arm past its open zones.
function Security.arm(panel, armType, code, bypass)
  SendSecretToDevice(panel, "PARTITION_ARM", {
    ArmType = armType,
    UserCode = code or "",
    Bypass = bypass and "True" or "False",
    InterfaceID = tostring(C4:GetDeviceID()),
  }, true)
end

--- Give up an arm the partition held for its open zones to be bypassed.
--- @param panel integer The partition.
function Security.cancelArm(panel)
  SendToDevice(panel, "ARM_CANCEL", { InterfaceID = tostring(C4:GetDeviceID()) })
end

--- @class OpenZone
--- @field id integer The zone.
--- @field name string Its name.
--- @field text string What it reports, as Open or Motion detected.

--- What an open zone reports, by its type. Doors, windows, gates and the like are Open.
local ZONE_TEXTS = {
  [5] = "Motion detected",
  [6] = "Fire detected",
  [7] = "Gas detected",
  [8] = "CO detected",
  [9] = "Heat detected",
  [10] = "Water detected",
  [11] = "Smoke detected",
  [12] = "Pressure detected",
  [13] = "Glass break detected",
  [16] = "Temperature threshold exceeded",
}

--- A partition's open zones, the rooms they are in in the order given, and those of other rooms after them.
--- @param panel integer The partition.
--- @param rooms integer[] The rooms in the project's order.
--- @return OpenZone[] zones Empty while none is open.
function Security.openZones(panel, rooms)
  local places = {}
  for index, room in ipairs(rooms) do
    places[room] = index
  end
  --- @type OpenZone[]
  local zones = {}
  --- @type table<OpenZone, number[]>
  local keys = {}
  for _, zone in ipairs(each(ask(panel, "GET_ZONE_LIST").zone)) do
    zone = type(zone) == "table" and zone or {}
    local id = tointeger(text(zone.id))
    if id ~= nil and toboolean(text(zone.is_open)) then
      local open = {
        id = id,
        name = text(zone.name) or "",
        text = ZONE_TEXTS[tointeger(text(zone.type_id))] or "Open",
      }
      keys[open] = { places[tointeger(text(zone.room_id))] or math.huge, #zones }
      table.insert(zones, open)
    end
  end
  table.sort(zones, function(a, b)
    if keys[a][1] ~= keys[b][1] then
      return keys[a][1] < keys[b][1]
    end
    return keys[a][2] < keys[b][2]
  end)
  return zones
end

--- Disarm a partition with the code typed for it.
--- @param panel integer The partition.
--- @param code string The code typed for it.
function Security.disarm(panel, code)
  SendSecretToDevice(panel, "PARTITION_DISARM", { UserCode = code, InterfaceID = tostring(C4:GetDeviceID()) }, true)
end

--- What a partition answered an arm with, from what it sent its navigators: the partition, and what it asks for to
--- arm, as KEYPAD for a code. Nil for anything else, and for an arm another touch screen asked for.
--- @param event string The OnDataToUI system event.
--- @return integer|nil panel The partition that answered.
--- @return string|nil action What it asks for, as KEYPAD.
function Security.armFailed(event)
  local sent = received(event)
  local failed, panel = sent.data.arm_failed, sent.device
  if failed == nil or panel == nil then
    return nil, nil
  end
  failed = type(failed) == "table" and failed or {}
  -- A panel that does not say whose arm it was answers every touch screen.
  local interface = tointeger(text(failed.interface_id))
  if interface ~= nil and interface ~= tointeger(C4:GetDeviceID()) then
    return nil, nil
  end
  return panel, text(failed.action) or ""
end

--- The partition one of whose zones opened, closed or was bypassed, from what it sent its navigators; nil for
--- anything else.
--- @param event string The OnDataToUI system event.
--- @return integer|nil panel The partition.
function Security.zoneChanged(event)
  local sent = received(event)
  return sent.data.zone_state ~= nil and sent.device or nil
end

return Security
