--- Answers what the device asks of its controller: the states it imports with its `homeassistant` sensors and the
--- actions it calls with `homeassistant.action`.
---
--- Both go to the companion drivers bound to the Companion Drivers connection, and their answers come back the same
--- way:
---
---   to companions (NOTIFY):  DEVICE_CONNECTED, DEVICE_DISCONNECTED,
---                            IMPORT { entity_id, attribute },
---                            ACTION { action, data (serialized), is_event }
---   from companions:         STATE { entity_id, attribute, state }, REQUEST_IMPORTS

local log = require("lib.logging")
local redact = require("lib.redact")

--- @class CompanionLinkImport
--- @field entityId string
--- @field attribute string
--- @field once boolean

--- @class CompanionLink
--- @field client ESPHomeClient
--- @field linked boolean Whether this connection's imports and actions are taken.
--- @field imports table<string, CompanionLinkImport> What the device imports this connection, by key.
--- @field sent table<string, string> The state last sent for each import this connection.
--- @field onNavigator? fun() Called once a connection, when the device turns out to be a Navigator panel.
local CompanionLink = {}
CompanionLink.__index = CompanionLink

--- The Companion Drivers connection in driver.xml.
CompanionLink.BINDING = 5001

--- What a Navigator panel's own entity is named, whatever its panel name is: the control4_navigator component imports it.
local NAVIGATOR = "^navigator%."

--- @param entityId string
--- @param attribute string
--- @return string
local function importKey(entityId, attribute)
  return entityId .. "\n" .. attribute
end

--- An action's data as the log may show it: below Ultra, a Home Assistant action's `code` is masked with the secrets
--- the redaction knows.
--- @param data table<string, string> The action's data.
--- @return any shown The data, or a copy with its code and other secrets masked.
local function loggable(data)
  if log:getLogLevel() >= log.LogLevel.ULTRA then
    return data
  end
  local shown = {}
  for k, v in pairs(data) do
    shown[k] = k == "code" and redact.REDACTED or v
  end
  return redact.forLog(shown)
end

--- @param client ESPHomeClient
--- @return CompanionLink
function CompanionLink:new(client)
  local instance = setmetatable({}, self)
  instance.client = client
  instance.linked = false
  instance.imports = {}
  instance.sent = {}
  return instance
end

--- Tell every bound companion something.
--- @param command string
--- @param params? table<string, any>
function CompanionLink:tell(command, params)
  SendToProxy(self.BINDING, command, params or {}, "NOTIFY", true)
end

--- The device is connected: take its imports and its actions. Every status refresh ends here, and the device lists
--- its imports once a connection, so only a new connection starts them afresh.
function CompanionLink:connected()
  if not self.linked then
    self.linked = true
    self.imports, self.sent = {}, {}
    self:tell("DEVICE_CONNECTED")
  end
  -- Each is subscribed once a connection; one that failed is tried again on the next refresh.
  self.client:subscribeImports(function(entityId, attribute, once)
    self:imported(entityId, attribute, once)
  end)
  self.client:subscribeActions(function(action, data, isEvent)
    self:action(action, data, isEvent)
  end)
end

--- The device is gone: nothing is imported any more.
function CompanionLink:disconnected()
  self.linked = false
  self.imports, self.sent = {}, {}
  self:tell("DEVICE_DISCONNECTED")
end

--- The device imports a state: ask the companions for it.
--- @param entityId string
--- @param attribute string
--- @param once boolean The device wants the value once, not its changes.
function CompanionLink:imported(entityId, attribute, once)
  local wasNavigator = self:isNavigator()
  log:debug("Device imports %s %s%s", entityId, attribute, once and " (once)" or "")
  local key = importKey(entityId, attribute)
  self.imports[key] = { entityId = entityId, attribute = attribute, once = once }
  self.sent[key] = nil
  self:tell("IMPORT", { entity_id = entityId, attribute = attribute })
  if not wasNavigator and self.onNavigator and self:isNavigator() then
    self.onNavigator()
  end
end

--- @return boolean navigator Whether the device draws the ESPHome Navigator's pages.
function CompanionLink:isNavigator()
  for _, import in pairs(self.imports) do
    if import.entityId:find(NAVIGATOR) then
      return true
    end
  end
  return false
end

--- Give the device a state, if it imports it and it changed.
--- @param entityId string
--- @param attribute string "" for the entity's own state.
--- @param state string
function CompanionLink:publish(entityId, attribute, state)
  local key = importKey(entityId, attribute)
  local import = self.imports[key]
  state = tostring(state)
  if import == nil or self.sent[key] == state or not self.client:isConnected() then
    return
  end
  self.sent[key] = state
  if import.once then
    self.imports[key] = nil
  end
  self.client:sendImportedState(entityId, attribute, state):next(nil, function(error)
    self.sent[key] = nil
    log:warn("Could not send %s %s to the device; %s", entityId, attribute, error)
  end)
end

--- The device called an action or fired an event: pass it to the companions.
--- @param action string
--- @param data table<string, string>
--- @param isEvent boolean
function CompanionLink:action(action, data, isEvent)
  log:debug("Device %s %s %s", isEvent and "fired" or "called", action, loggable(data))
  SendSecretToProxy(
    self.BINDING,
    "ACTION",
    { action = action, data = SerializeSafe(data), is_event = isEvent and "1" or "0" },
    "NOTIFY",
    true
  )
end

--- Tell the companions what the device imports again, for one that just bound or loaded.
function CompanionLink:announce()
  if not self.client:isConnected() then
    self:tell("DEVICE_DISCONNECTED")
    return
  end
  self:tell("DEVICE_CONNECTED")
  for _, import in pairs(self.imports) do
    self:tell("IMPORT", { entity_id = import.entityId, attribute = import.attribute })
  end
end

--- A message from a companion.
--- @param strCommand string
--- @param tParams table<string, any>
function CompanionLink:received(strCommand, tParams)
  if strCommand == "STATE" then
    local entityId = Select(tParams, "entity_id")
    if IsEmpty(entityId) then
      return
    end
    self:publish(
      tostring(entityId),
      tostring(Select(tParams, "attribute") or ""),
      tostring(Select(tParams, "state") or "")
    )
  elseif strCommand == "REQUEST_IMPORTS" then
    self:announce()
  end
end

return CompanionLink
