--- A room's chips, as the Home Screen agent keeps them: the order its users put them in, the ones they hid, and the
--- lights its lighting chip counts and turns off. The agent runs a chip's action and tells its navigators when any of
--- this changes.

require("lib.utils")
local JSON = require("JSON")
local Security = require("esphome.navigator.security")

local Chips = {}

local AGENT_FILE = "homescreen_agent.c4z"

--- The agent's name for each group a navigator draws as a pill.
Chips.IDS = {
  watch = "watch",
  listen = "listen",
  lights = "lighting",
  shades = "shades",
  comfort = "comfort",
  security = "security",
}

--- @class HomeScreenLight
--- @field id integer|string The light.
--- @field excluded boolean|nil Whether the lighting chip leaves it out.

--- @class HomeScreenRoomLights
--- @field id integer|string The room.
--- @field lights HomeScreenLight[]|nil The room's lights.

--- @class HomeScreenAnswer What the agent answers with, decoded.
--- @field chip_order string[]|nil The chips, in the order the room's users put them.
--- @field chip_visibility table<string, boolean>|nil False for each chip they hid.
--- @field site_mode string|nil What the lighting chip does: `no_action` for nothing.
--- @field room_lights HomeScreenRoomLights[]|nil The lights of each room.

--- @class RoomChips
--- @field order string[] The groups, in the order the room's users put its chips, less the ones they hid.
--- @field excluded table<integer, boolean> The lights the lighting chip leaves out.
--- @field lightsOff boolean Whether the lighting chip turns the room's lights off; false for a room set to do nothing.

--- The Home Screen agent, when the project has one.
--- @return integer|nil agent Its device id.
function Chips.agent()
  for id in pairs(C4:GetDevicesByC4iName(AGENT_FILE) or {}) do
    return tointeger(id)
  end
  return nil
end

--- What the agent answers a request with: JSON, inside XML.
--- @param agent integer The Home Screen agent.
--- @param request string What it is asked for, as `GET_CHIP_ORDER`.
--- @param room integer The room it is asked about.
--- @return HomeScreenAnswer|nil answer Nil where it answers nothing that decodes.
local function ask(agent, request, room)
  local ok, tree = pcall(ParseXml, tostring(SendUIRequest(agent, request, { RoomID = tostring(room) }) or ""))
  local body = ok and Select(tree, "json_data") or nil
  if type(body) ~= "string" then
    return nil
  end
  local ok, decoded = pcall(JSON.decode, JSON, body)
  return ok and type(decoded) == "table" and decoded or nil
end

--- A room's chips. Nil where the project has no Home Screen agent, which leaves the groups in a navigator's own order.
--- @param room integer The room.
--- @return RoomChips|nil chips Nil where there is no agent or it keeps no order.
function Chips.read(room)
  local agent = Chips.agent()
  if agent == nil then
    return nil
  end
  local settings = ask(agent, "GET_CHIP_ORDER", room)
  if settings == nil or type(settings.chip_order) ~= "table" then
    return nil
  end
  local groups = {}
  for group, chip in pairs(Chips.IDS) do
    groups[chip] = group
  end
  local hidden = type(settings.chip_visibility) == "table" and settings.chip_visibility or {}
  local chips = { order = {}, excluded = {}, lightsOff = true }
  for _, chip in ipairs(settings.chip_order) do
    if groups[chip] ~= nil and hidden[chip] ~= false then
      table.insert(chips.order, groups[chip])
    end
  end
  local lighting = ask(agent, "GET_LIGHTING", room) or {}
  chips.lightsOff = lighting.site_mode ~= "no_action"
  for _, place in ipairs(type(lighting.room_lights) == "table" and lighting.room_lights or {}) do
    if tonumber(place.id) == room then
      for _, light in ipairs(type(place.lights) == "table" and place.lights or {}) do
        if light.excluded == true then
          chips.excluded[tointeger(light.id)] = true
        end
      end
    end
  end
  return chips
end

--- What the agent is told to run a chip's action: turn the room off, for Watch and Listen, or its lights, or arm
--- the room's security panel Away.
--- @param group string As `lights`.
--- @param room integer The room.
--- @return string|nil action Nil for a group with no action, or a room with no security panel.
function Chips.action(group, room)
  if group == "watch" or group == "listen" then
    return "__END_SESSION_" .. group:upper() .. "_" .. room
  elseif group == "lights" then
    return "__LIGHTS_OFF_" .. room
  elseif group == "security" then
    local panel = Security.panel(room)
    return panel ~= nil and "__ARM_PARTITION_" .. panel or nil
  end
  return nil
end

--- Have the agent run a chip's action.
--- @param group string As `lights`.
--- @param room integer The room.
--- @return boolean ran False where there is no agent or the group has no action.
function Chips.run(group, room)
  local agent, action = Chips.agent(), Chips.action(group, room)
  if agent == nil or action == nil then
    return false
  end
  SendUIRequest(agent, action, {})
  return true
end

--- Whether what the agent sent its navigators says the chips' order or the lighting chip's lights changed.
--- @param name string What it sent.
--- @return boolean changed True for a change to either.
function Chips.changed(name)
  return name == "CHIP_ORDER_DATA" or name == "LIGHTING_DATA"
end

return Chips
