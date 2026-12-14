--- What a navigator reads of the devices it shows: the proxy each one is, and the devices in a room's lists.

require("lib.utils")

local Xml = require("esphome.navigator.xml")

--- @class RoomDevice
--- @field id integer The device.
--- @field type string Its type in the room's list, as `LIGHT` or `SPECIAL_SECURITY_CONTACTS`.

local Devices = {}

--- The proxy a device is, as `tv` or `relaysingle_relay_c4`. A proxy's own document leaves its proxy element empty
--- and names it as its control.
--- @param device integer The device.
--- @return string proxy The proxy's name, or "" where it names none.
function Devices.proxy(device)
  local proxy = Xml.text(GetDeviceData(device, "proxy")) or ""
  if proxy == "" then
    proxy = Xml.text(GetDeviceData(device, "control")) or ""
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
  local sources = Select(Xml.root(SendUIRequest(room, "GET_" .. list .. "_DEVICES", {})), "source")
  local devices = {}
  for _, source in ipairs(Xml.list(sources)) do
    local id, kind = tointeger(Xml.text(Select(source, "id"))), Xml.text(Select(source, "type")) or ""
    if id ~= nil and kind ~= "" and (special or not kind:match("^SPECIAL")) then
      table.insert(devices, { id = id, type = kind })
    end
  end
  return devices
end

return Devices
