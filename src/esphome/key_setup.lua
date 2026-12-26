--- Gives a Finite Labs panel its encryption key. The ready-made firmware ships without one, and ESPHome takes one from
--- the first controller that connects.

local log = require("lib.logging")
local persist = require("lib.persist")
local random = require("crypto.random")

--- @class KeySetup
local KeySetup = {}

--- The key ESPHome accepts from a client only while the device has none: 32 zero bytes, base64 encoded.
--- @type string
KeySetup.NO_KEY = string.rep("A", 43) .. "="

--- Our firmware's project names start with this. Another device may be shared with a client that would be locked out.
--- @type string
local PROJECT_PREFIX = "finitelabs."

--- @type string
local PERSIST_KEY = "PanelEncryptionKey"

--- Whether the device is one of our panels and still waits for its key.
--- @param deviceInfo ProtoDeviceInfoResponse
--- @return boolean wanted
function KeySetup.wanted(deviceInfo)
  local project = Select(deviceInfo, "project_name") or ""
  return toboolean(Select(deviceInfo, "api_encryption_provisionable")) == true
    and project:sub(1, #PROJECT_PREFIX) == PROJECT_PREFIX
end

--- The key to give the panel: one made and saved before the panel can have it, and that same one in every retry, as
--- the panel may still take a key whose answer never came.
--- @return string key The key, base64 encoded.
function KeySetup.create()
  log:trace("KeySetup.create()")
  local key = KeySetup.saved() or C4:Base64Encode(random.bytes(32))
  persist:set(PERSIST_KEY, key, true)
  return key
end

--- The last key made, if any.
--- @return string|nil key The key, base64 encoded.
function KeySetup.saved()
  return persist:get(PERSIST_KEY, nil, true)
end

return KeySetup
