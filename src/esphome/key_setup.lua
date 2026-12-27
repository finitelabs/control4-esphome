--- The encryption key the driver makes for a device that has none. ESPHome takes one from the first client that offers it.

local log = require("lib.logging")
local persist = require("lib.persist")
local random = require("crypto.random")

--- @class KeySetup
local KeySetup = {}

--- The key ESPHome accepts from a client only while the device has none: 32 zero bytes, base64 encoded.
--- @type string
KeySetup.NO_KEY = string.rep("A", 43) .. "="

--- @type string
local PERSIST_KEY = "AutomaticEncryptionKey"

--- The key to give the device: one made and saved before the device can have it, and that same one in every retry, as
--- the device may still take a key whose answer never came.
--- @return string key The key, base64 encoded.
function KeySetup.create()
  log:trace("KeySetup.create()")
  local key = KeySetup.saved() or C4:Base64Encode(random.bytes(32))
  persist:set(PERSIST_KEY, key, true)
  return key
end

--- The key made before, if any. It outlives the Encryption Key property, which another Authentication Mode empties.
--- @return string|nil key The key, base64 encoded.
function KeySetup.saved()
  return persist:get(PERSIST_KEY, nil, true)
end

return KeySetup
