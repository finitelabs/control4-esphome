--- What a navigator reads of the devices it shows: the proxy each one is, and the devices in a room's lists.

require("lib.utils")

--- @class RoomDevice
--- @field id integer The device.
--- @field type string Its type in the room's list, as `LIGHT` or `SPECIAL_SECURITY_CONTACTS`.

local Devices = {}

--- An element's text: an empty element parses as a table, and one with attributes keeps its text at 1.
--- @param node any What ParseXml gives for the element.
--- @return string text Its text, or "" for none.
local function text(node)
  if type(node) == "table" then
    node = node[1]
  end
  return node ~= nil and tostring(node) or ""
end

--- The proxy a device is, as `tv` or `relaysingle_relay_c4`. A proxy's own document leaves its proxy element empty
--- and names it as its control.
--- @param device integer The device.
--- @return string proxy The proxy's name, or "" where it names none.
function Devices.proxy(device)
  local proxy = text(GetDeviceData(device, "proxy"))
  if proxy == "" then
    proxy = text(GetDeviceData(device, "control"))
  end
  return proxy
end

--- The devices in one of a room's lists, in its order, without the list's special entries unless asked for them.
--- The room leaves out what Composer hides from its navigators.
--- @param room integer The room.
--- @param list string The list, as `LIGHT` or `WATCH`.
--- @param special? boolean Keep the special entries, as SPECIAL_SECURITY_CONTACTS.
--- @return RoomDevice[] devices Each device's id and type; empty for a reply that is not a list.
function Devices.inRoom(room, list, special)
  local ok, reply = pcall(ParseXml, SendUIRequest(room, "GET_" .. list .. "_DEVICES", {}))
  local _, root = next(ok and type(reply) == "table" and reply or {})
  local sources = Select(root, "source")
  local devices = {}
  for _, source in ipairs(IsList(sources) and sources or { sources }) do
    local id, kind = tointeger(text(Select(source, "id"))), text(Select(source, "type"))
    if id ~= nil and kind ~= "" and (special or not kind:match("^SPECIAL")) then
      table.insert(devices, { id = id, type = kind })
    end
  end
  return devices
end

return Devices
