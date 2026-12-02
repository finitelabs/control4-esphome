--- A room's home screen: the favorites kept for the room, in the order its users put them. The Identity agent keeps
--- them, and tells its navigators when they change.

require("lib.utils")

--- @class RoomFavorite
--- @field category string What it points at: a menu (watch, listen, lights, shades, comfort, security), `items` for a
---   device, `scenes` for a lighting scene, `mediaservicetab` for a tab of a media service, and more.
--- @field data string The rest of its path: a device's or a scene's id, a service and its tab.
--- @field menu string|nil The menu a navigator files it under: watch, listen, comfort or security.
--- @field type string|nil What a device is, where the room says: light, fan, shade, thermostat, contactrelay,
---   uibutton, light-scene.

local Favorites = {}

local AGENT_FILE = "control4_agent_identity.c4i"
--- The user whose favorites a room's navigators show.
local USER = "primaryuser"
--- A navigator shows no more favorites than this.
local MOST = 96

--- The Identity agent, when the project has one.
--- @return integer|nil
function Favorites.agent()
  for id in pairs(C4:GetDevicesByC4iName(AGENT_FILE) or {}) do
    return tointeger(id)
  end
  return nil
end

--- A room's favorites, in the order its users put them.
--- @param room integer
--- @return RoomFavorite[] favorites Empty when the room keeps none.
function Favorites.read(room)
  local agent = Favorites.agent()
  if agent == nil then
    return {}
  end
  local reply = tostring(C4:SendUIRequest(agent, "GET_LOCATION", { USERNAME = USER, LOCATION_ID = room }) or "")
  local favorites = {}
  for entry in reply:gmatch("<favorite>(.-)</favorite>") do
    local path = (entry:match("<path>([^<]*)</path>") or ""):match("/rooms/%d+/(.+)$")
    local category, data = (path or ""):match("^([%w_%-]+)[/?]?(.*)$")
    if category ~= nil and #favorites < MOST then
      table.insert(favorites, {
        category = category,
        data = data,
        menu = entry:match("<menu>([^<]*)</menu>"),
        type = entry:match("<type>([^<]*)</type>"),
      })
    end
  end
  return favorites
end

--- Whether what the agent sent its navigators says a room's favorites are no longer what they were.
--- @param name string What the agent sent: favorites_changed, favorites_cleared and others.
--- @param room integer|nil The room it names, when it names one.
--- @param mine integer The room asked about.
--- @return boolean
function Favorites.changed(name, room, mine)
  return name == "favorites_cleared" or (name == "favorites_changed" and room == mine)
end

return Favorites
