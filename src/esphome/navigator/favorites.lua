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
--- @return integer|nil agent Its device id.
function Favorites.agent()
  for id in pairs(C4:GetDevicesByC4iName(AGENT_FILE) or {}) do
    return tointeger(id)
  end
  return nil
end

--- What the agent answers a request about a room with, below the answer's outer element.
--- @param agent integer The Identity agent.
--- @param request string What it is asked for, as `GET_LOCATION`.
--- @param params table<string, string|integer> The request's parameters.
--- @return table<string, any> answer Each element by its name; empty when it answers nothing.
local function ask(agent, request, params)
  local ok, tree = pcall(ParseXml, tostring(SendUIRequest(agent, request, params) or ""))
  local _, answer = next(ok and tree or {})
  return type(answer) == "table" and answer or {}
end

--- The text of an element.
--- @param value any The element, as ParseXml gives it.
--- @return string|nil text Empty for an empty element; nil where there is none.
local function text(value)
  if type(value) == "table" and next(value) == nil then
    return ""
  end
  return type(value) == "string" and value or nil
end

--- A room's favorites, in the order its users put them.
--- @param room integer The room.
--- @return RoomFavorite[] favorites Empty when the room keeps none.
function Favorites.read(room)
  local agent = Favorites.agent()
  if agent == nil then
    return {}
  end
  local entries = Select(ask(agent, "GET_LOCATION", { USERNAME = USER, LOCATION_ID = room }), "favorites", "favorite")
    or {}
  local favorites = {}
  for _, entry in ipairs(IsList(entries) and entries or { entries }) do
    entry = type(entry) == "table" and entry or {}
    local path = (text(entry.path) or ""):match("/rooms/%d+/(.+)$")
    local category, data = (path or ""):match("^([%w_%-]+)[/?]?(.*)$")
    if category ~= nil and #favorites < MOST then
      table.insert(favorites, {
        category = category,
        data = data,
        menu = text(entry.menu),
        type = text(entry.type),
      })
    end
  end
  return favorites
end

--- The wallpaper a room's users chose for it: a photo they put up, when they chose one, or one of the controller's.
--- @param room integer The room.
--- @return string|nil path Its path on the controller; nil when the room has none.
function Favorites.wallpaper(room)
  local agent = Favorites.agent()
  if agent == nil then
    return nil
  end
  local preferences = ask(agent, "GET_LOCATION_PREFERENCES", {
    USERNAME = USER,
    LOCATION_ID = room,
    IDS = "wallpaper,use_user_wallpaper,user_wallpaper",
  })
  --- A preference's value; nil where it is empty.
  local function value(id)
    local found = text(preferences[id])
    return not IsEmpty(found) and found or nil
  end
  if toboolean(value("use_user_wallpaper")) and value("user_wallpaper") ~= nil then
    return value("user_wallpaper")
  end
  return value("wallpaper")
end

--- Whether what the agent sent its navigators says a room's favorites or wallpaper are no longer what they were.
--- @param name string What the agent sent: favorites_changed, favorites_cleared, location_preference and others.
--- @param room integer|nil The room it names, when it names one.
--- @param mine integer|nil The room asked about; nil for every room.
--- @return boolean changed True where they changed.
function Favorites.changed(name, room, mine)
  return name == "favorites_cleared"
    or ((name == "favorites_changed" or name == "location_preference") and (mine == nil or room == mine))
end

return Favorites
