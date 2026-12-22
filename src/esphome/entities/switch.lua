local log = require("lib.logging")
local bindings = require("lib.bindings")
local values = require("lib.values")
local entityValues = require("esphome.entity_values")
local ESPHomeClient = require("esphome.client")
local ESPHomeProtoSchema = require("esphome.proto_schema")

--- Last relay state notified per switch this load. CLOSED/OPENED fire the
--- bound relay driver's programming, and ESPHome re-sends every state at each
--- reconnect, so only a change is notified that way.
--- @type table<string, string>
local lastNotified = {}

--- The state each switch last reported on this connection, for its light; none while the device is away.
--- @type table<string, boolean>
local reported = {}

--- A switch's light connection is keyed by this and the switch's ref.
local LIGHT_KEY_PREFIX = "light_"

--- How long after a light's command its true state is told again. ESPHome answers a switch command only with a
--- state change, so a switch that ignores one says nothing.
local LIGHT_CONFIRM_MS = 5000

--- @class SwitchEntity:Entity
local SwitchEntity = {
  TYPE = ESPHomeClient.EntityType.SWITCH,
}
SwitchEntity.__index = SwitchEntity

--- Clear the in-memory notify memo (driver reset).
function SwitchEntity.clearNotifiedState()
  lastNotified = {}
  reported = {}
end

--- Tell a relay binding the switch's stored state without firing programming.
--- @param bindingId number The relay binding ID.
--- @param entity table<string, any> The switch entity.
local function tellStoredState(bindingId, entity)
  local known = Select(values:getValue(entity.name .. " State"), "value")
  if known ~= nil then
    SendToProxy(bindingId, toboolean(known) and "STATE_CLOSED" or "STATE_OPENED", {}, "NOTIFY")
  end
end

--- Tell the ESPHome Light on a switch the state it last reported, as an ESPHome light that only turns on and off.
--- @param entity table<string, any> The switch entity.
--- @return boolean told False when it has reported none on this connection.
local function tellLight(entity)
  local on = reported[entity.ref]
  local binding = bindings:getDynamicBinding(SwitchEntity.TYPE, LIGHT_KEY_PREFIX .. entity.ref)
  if on == nil or binding == nil then
    return false
  end
  SendToProxy(binding.bindingId, "UPDATE_STATE", {
    entity = SerializeSafe({
      name = entity.name,
      supported_color_modes = { ESPHomeProtoSchema.Enum.ColorMode.COLOR_MODE_ON_OFF },
    }),
    state = SerializeSafe({ state = on }),
  }, "NOTIFY")
  return true
end

--- Create a new instance of the switch entity.
--- @param client ESPHomeClient The ESPHome client instance.
--- @return SwitchEntity entity A new instance of the SwitchEntity entity.
function SwitchEntity:new(client)
  local instance = setmetatable({}, self)
  instance.client = client
  return instance
end

--- The State variable's write callback: the value goes to the device, and one it rejects goes back to its last report.
--- @param self SwitchEntity
--- @param entity table<string, any> The entity data received from the ESPHome client.
--- @return fun(newValue: string|integer|number): void
local function writer(self, entity)
  return function(newValue)
    -- Convert the Control4 value (0/1 string) to a boolean for ESPHome
    local boolValue = toboolean(newValue)
    self.client
      :callServiceMethod(ESPHomeProtoSchema.RPC.APIConnection.switch_command, {
        key = entity.key,
        device_id = entity.device_id,
        state = boolValue,
      })
      :next(function()
        log:info("Commanded %s to %s", ESPHomeClient.describeEntity(entity), boolValue and "on" or "off")
      end, function(error)
        log:error(
          "Failed to command %s to %s: %s",
          ESPHomeClient.describeEntity(entity),
          boolValue and "on" or "off",
          error
        )
        -- Director keeps the value programming set, which the device never took.
        entityValues.update(entity.name .. " State", Select(values:getValue(entity.name .. " State"), "value"), "BOOL")
      end)
  end
end

--- Handle the discovery of a switch entity.
--- @param entity table<string, any> The entity data received from the ESPHome client.
--- @return void
function SwitchEntity:discovered(entity)
  log:trace("SwitchEntity:discovered(%s)", entity)
  local kept = values:getValue(entity.name .. " State")
  if kept ~= nil and not kept.deleted and kept.varType ~= nil then
    values:setCallback(entity.name .. " State", writer(self, entity))
  end
  local bindingId = assert(
    bindings:getOrAddDynamicBinding(self.TYPE, "switch_" .. entity.ref, "PROXY", true, entity.name, "RELAY")
  ).bindingId

  RFP[bindingId] = function(idBinding, strCommand, tParams, args)
    log:trace("RFP idBinding=%s strCommand=%s tParams=%s args=%s", idBinding, strCommand, tParams, args)
    local known = Select(values:getValue(entity.name .. " State"), "value")
    local state
    local pulseTime = 0
    if strCommand == "ON" or strCommand == "CLOSE" then
      state = true
    elseif strCommand == "OFF" or strCommand == "OPEN" then
      state = false
    elseif strCommand == "TOGGLE" then
      state = not toboolean(known)
    elseif strCommand == "TRIGGER" then
      state = true
      pulseTime = tonumber_locale(tParams.TIME) or 0
    elseif strCommand == "GET_STATE" then
      tellStoredState(bindingId, entity)
      return
    else
      -- A command sent with no state reads as off on the device.
      log:debug("Ignoring relay command %s for %s", strCommand, ESPHomeClient.describeEntity(entity))
      return
    end

    self.client
      :callServiceMethod(ESPHomeProtoSchema.RPC.APIConnection.switch_command, {
        key = entity.key,
        device_id = entity.device_id,
        state = state,
      })
      :next(function()
        log:debug("Command %s sent to %s", state and "on" or "off", ESPHomeClient.describeEntity(entity))
      end, function(error)
        log:error(
          "An error occurred sending command %s to %s; %s",
          state and "on" or "off",
          ESPHomeClient.describeEntity(entity),
          error
        )
      end)
    if pulseTime > 0 then
      SetTimer("FinishPulse_" .. entity.ref, pulseTime, function()
        log:debug("Turning off %s after pulse time of %dms", ESPHomeClient.describeEntity(entity), pulseTime)
        self.client
          :callServiceMethod(ESPHomeProtoSchema.RPC.APIConnection.switch_command, {
            key = entity.key,
            device_id = entity.device_id,
            state = false,
          })
          :next(function()
            log:debug("Command off sent to %s", ESPHomeClient.describeEntity(entity))
          end, function(error)
            log:error("An error occurred sending command off to %s; %s", ESPHomeClient.describeEntity(entity), error)
          end)
      end)
    end
  end
  OBC[bindingId] = function(_idBinding, _strClass, bIsBound)
    if bIsBound then
      tellStoredState(bindingId, entity)
    end
    RefreshStatus()
  end
  self:addLight(entity)
end

--- Add a switch's light connection, for a switch whose load is a light, and take an ESPHome Light's messages on it.
--- @param entity table<string, any> The entity data received from the ESPHome client.
--- @return void
function SwitchEntity:addLight(entity)
  local bindingId = assert(
    bindings:getOrAddDynamicBinding(
      self.TYPE,
      LIGHT_KEY_PREFIX .. entity.ref,
      "PROXY",
      true,
      entity.name .. " Light",
      "ESPHOME_LIGHT"
    )
  ).bindingId
  RFP[bindingId] = function(idBinding, strCommand, tParams, args)
    log:trace("RFP idBinding=%s strCommand=%s tParams=%s args=%s", idBinding, strCommand, tParams, args)
    if strCommand == "REFRESH_STATE" then
      if not tellLight(entity) then
        RefreshState(idBinding)
      end
    elseif strCommand == "ENTITY_COMMAND" then
      local state = Select(DeserializeSafe(Select(tParams, "body")), "state")
      if type(state) ~= "boolean" then
        log:warn("Ignoring a light command with no on or off for %s", ESPHomeClient.describeEntity(entity))
        return
      end
      SetTimer("ConfirmLight_" .. entity.ref, LIGHT_CONFIRM_MS, function()
        tellLight(entity)
      end)
      self.client
        :callServiceMethod(ESPHomeProtoSchema.RPC.APIConnection.switch_command, {
          key = entity.key,
          device_id = entity.device_id,
          state = state,
        })
        :next(function()
          log:debug("Light command %s sent to %s", state and "on" or "off", ESPHomeClient.describeEntity(entity))
        end, function(error)
          log:error(
            "An error occurred sending light command %s to %s; %s",
            state and "on" or "off",
            ESPHomeClient.describeEntity(entity),
            error
          )
          tellLight(entity)
        end)
    end
  end
  OBC[bindingId] = RefreshStatus
end

--- Tell each switch's ESPHome Light that the ESPHome device has disconnected; the relays are not told.
--- @param suspended? boolean The driver dropped the connection itself, at a lapse or to resubscribe the device
--- logs: the device was not lost.
--- @return void
function SwitchEntity:disconnected(suspended)
  log:trace("SwitchEntity:disconnected(%s)", suspended)
  reported = {}
  for key, binding in pairs(bindings:getDynamicBindings(self.TYPE)) do
    if key:sub(1, #LIGHT_KEY_PREFIX) == LIGHT_KEY_PREFIX then
      SendToProxy(binding.bindingId, "UPDATE_DISCONNECT", { suspended = suspended or nil }, "NOTIFY")
    end
  end
end

--- Handle updates to the switch entity state.
--- @param entity table<string, any> The entity data received from the ESPHome client.
--- @param state table<string, any> The state data received from the ESPHome client.
--- @return void
function SwitchEntity:updated(entity, state)
  log:trace("SwitchEntity:updated(%s, %s)", entity, state)

  local value = toboolean(state.state)
  local stored = Select(values:getValue(entity.name .. " State"), "value")
  entityValues.update(entity.name .. " State", value and "1" or "0", "BOOL", writer(self, entity))

  local relayBinding = bindings:getDynamicBinding(self.TYPE, "switch_" .. entity.ref)
  if relayBinding ~= nil then
    local relayState = value and "CLOSED" or "OPENED"
    local told = lastNotified[entity.ref]
    lastNotified[entity.ref] = relayState
    if told == nil then
      -- The first state this load is a change only if it differs from the one stored before it.
      local changed = stored ~= nil and toboolean(stored) ~= value
      SendToProxy(relayBinding.bindingId, changed and relayState or "STATE_" .. relayState, {}, "NOTIFY")
    elseif told ~= relayState then
      SendToProxy(relayBinding.bindingId, relayState, {}, "NOTIFY")
    end
  end

  reported[entity.ref] = value
  tellLight(entity)
end

return SwitchEntity
