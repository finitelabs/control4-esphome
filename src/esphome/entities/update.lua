local log = require("lib.logging")
local values = require("lib.values")
local ESPHomeClient = require("esphome.client")
local ESPHomeProtoSchema = require("esphome.proto_schema")

--- The property and variable that show the firmware update status.
--- @type string
local VALUE = "Firmware Update"

--- The device's updates in the order it listed them, each with its last state.
--- @type { client: ESPHomeClient, entity: table<string, any>, state: table<string, any>|nil }[]
local updates = {}

--- @class UpdateEntity:Entity
local UpdateEntity = {
  TYPE = ESPHomeClient.EntityType.UPDATE,
}
UpdateEntity.__index = UpdateEntity

--- Create a new instance of the update entity.
--- @param client ESPHomeClient The ESPHome client instance.
--- @return UpdateEntity entity A new instance of the UpdateEntity entity.
function UpdateEntity:new(client)
  local instance = setmetatable({}, self)
  instance.client = client
  return instance
end

--- @param state table<string, any>|nil
--- @return boolean available Whether the device has found firmware it doesn't run yet.
local function isAvailable(state)
  local latest = Select(state, "latest_version")
  return not IsEmpty(latest) and latest ~= Select(state, "current_version")
end

--- The first update being installed, else the first one available.
local function pending()
  for _, update in ipairs(updates) do
    if toboolean(Select(update.state, "in_progress")) then
      return update
    end
  end
  for _, update in ipairs(updates) do
    if isAvailable(update.state) then
      return update
    end
  end
end

--- @param text string
local function show(text)
  values:update(VALUE, text, "STRING")
end

--- Show the state of the updates, once the device has told one.
local function showState()
  local update = pending()
  if update ~= nil then
    local version = update.state.latest_version or ""
    local installing = toboolean(update.state.in_progress)
    show(installing and "Installing " .. version or "Version " .. version .. " is available")
    return
  end
  for _, known in ipairs(updates) do
    if known.state ~= nil then
      show("Up to date (" .. (known.state.current_version or "") .. ")")
      return
    end
  end
end

--- Take the updates of a device that has listed its entities. Their old states are dropped, because the last one before
--- a restart says the install is still running. The device sends them again after every listing.
--- @param entities table<string, any>[] Every entity the device listed.
--- @return void
function UpdateEntity:listed(entities)
  log:trace("UpdateEntity:listed(<%d entities>)", #entities)
  UpdateEntity.reset()
  for _, entity in ipairs(entities) do
    if entity.entity_type == UpdateEntity.TYPE then
      table.insert(updates, { client = self.client, entity = entity })
    end
  end
  if #updates == 0 then
    -- An entity can have this name too; its value has no property.
    if Select(values:getValue(VALUE), "property") ~= false then
      values:delete(VALUE)
    end
    return
  end
  local text = Select(values:getValue(VALUE), "value")
  if IsEmpty(text) or text:find("^Installing ") or text:find("^Checking ") then
    show("Not checked yet")
  end
end

--- Handle updates to the update entity state.
--- @param entity table<string, any> The entity data received from the ESPHome client.
--- @param state table<string, any> The state data received from the ESPHome client.
--- @return void
function UpdateEntity:updated(entity, state)
  log:trace("UpdateEntity:updated(%s, %s)", entity, state)
  for _, update in ipairs(updates) do
    if update.entity.ref == entity.ref then
      CancelTimer("FirmwareCheck")
      update.state = state
      showState()
    end
  end
end

--- Forget the updates.
function UpdateEntity.reset()
  CancelTimer("FirmwareCheck")
  updates = {}
end

--- @param update { client: ESPHomeClient, entity: table<string, any> }
--- @param command ProtoUpdateCommand
local function send(update, command)
  update.client
    :callServiceMethod(ESPHomeProtoSchema.RPC.APIConnection.update_command, {
      key = update.entity.key,
      device_id = update.entity.device_id,
      command = command,
    })
    :next(nil, function(err)
      log:error("Could not send the update command to %s; %s", ESPHomeClient.describeEntity(update.entity), err)
      showState()
    end)
end

--- Install the firmware the device has found, or have it check for new firmware.
function EC.Update_Firmware(params)
  log:trace("EC.Update_Firmware(%s)", params)
  if #updates == 0 or not updates[1].client:isConnected() then
    log:print("Connect to a device that offers firmware updates first")
    return
  end
  local update = pending()
  if update == nil then
    log:print("No new firmware is known; checking for it")
    show("Checking for an update")
    -- A device that can't reach its update address never answers.
    SetTimer("FirmwareCheck", 30 * ONE_SECOND, function()
      show("Could not check for an update")
    end)
    for _, known in ipairs(updates) do
      send(known, ESPHomeProtoSchema.Enum.UpdateCommand.UPDATE_COMMAND_CHECK)
    end
  elseif toboolean(update.state.in_progress) then
    log:print("The device is already installing firmware %s", update.state.latest_version)
  else
    log:print("Installing firmware %s", update.state.latest_version)
    show("Installing " .. update.state.latest_version)
    send(update, ESPHomeProtoSchema.Enum.UpdateCommand.UPDATE_COMMAND_UPDATE)
  end
end

return UpdateEntity
