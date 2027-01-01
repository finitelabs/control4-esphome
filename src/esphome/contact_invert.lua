--- The Invert Contacts property. A driver being added starts on No with the property hidden. One already
--- in a project gets the property's default, Yes, which is how its contacts have always read.

local persist = require("lib.persist")
local constants = require("constants")

local PROPERTY = "Invert Contacts"
local HIDDEN_KEY = "InvertContactsHidden"

local ContactInvert = {}

--- The property's value last seen, so a change can be told from the replay at load.
--- @type string|nil
local lastValue

--- Start a driver being added on No, and keep the property hidden on it. Call from OnDriverInit.
--- @param driverInitType string|nil Director's init type: "DIT_ADDING", "DIT_STARTUP" or "DIT_UPDATING".
function ContactInvert.init(driverInitType)
  if driverInitType == "DIT_ADDING" then
    C4:UpdateProperty(PROPERTY, "No")
    persist:set(HIDDEN_KEY, true)
  end
  if persist:get(HIDDEN_KEY) then
    C4:SetPropertyAttribs(PROPERTY, constants.HIDE_PROPERTY)
  end
end

--- The state a contact reads: OPENED while its sensor is on, or the reverse when inverted.
--- @param active boolean Whether the sensor is on.
--- @return string state "OPENED" or "CLOSED".
function ContactInvert.state(active)
  if Properties[PROPERTY] ~= "No" then
    active = not active
  end
  return active and "OPENED" or "CLOSED"
end

--- Whether the property changed since the last call. Call from its handler, which also runs at each load.
--- @return boolean
function ContactInvert.changed()
  local before = lastValue
  lastValue = Properties[PROPERTY]
  return before ~= nil and before ~= lastValue
end

return ContactInvert
