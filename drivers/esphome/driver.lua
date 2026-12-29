--- ESPHome Driver
--- Owns the connection to one ESPHome device and offers a connection for each of its
--- entities and Bluetooth devices, which the companion drivers connect to.

--#ifndef DRIVERCENTRAL
DRIVER_GITHUB_REPO = "finitelabs/control4-esphome"
--#endif

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local log = require("lib.logging")
local bindings = require("lib.bindings")
local events = require("lib.events")
--#ifndef DRIVERCENTRAL
local driverFilenames = require("lib.driver-filenames")
local githubUpdater = require("lib.github-updater")
--#endif
local updateSettings = require("lib.update-settings")
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local diagnostics = require("lib.diagnostics")
--#endif
local persist = require("lib.persist")
local values = require("lib.values")

local ESPHomeClient = require("esphome.client")
local ESPHomeProtoSchema = require("esphome.proto_schema")
local LocalScannerNode = require("esphome.ble.local_scanner_node")

local bleScanner = require("esphome.ble.scanner")
local bleScannerProperties = require("esphome.ble.scanner_properties")

local BluetoothProxyCapability = require("esphome.capabilities.bluetooth_proxy")
local CompanionLink = require("esphome.companion_link")
local CompanionSetup = require("esphome.companion_setup")
local DuplicateSets = require("esphome.duplicate_sets") -- TODO: Remove in a later release, as its file says.
local EntityRefs = require("esphome.entity_refs")
local KeySetup = require("esphome.key_setup")
local companions = require("lib.companions")

local BinarySensorEntity = require("esphome.entities.binary_sensor")
local ButtonEntity = require("esphome.entities.button")
local ClimateEntity = require("esphome.entities.climate")
local CoverEntity = require("esphome.entities.cover")
local DateEntity = require("esphome.entities.date")
local DateTimeEntity = require("esphome.entities.datetime")
local EventEntity = require("esphome.entities.event")
local FanEntity = require("esphome.entities.fan")
local LightEntity = require("esphome.entities.light")
local LockEntity = require("esphome.entities.lock")
local NumberEntity = require("esphome.entities.number")
local SensorEntity = require("esphome.entities.sensor")
local SwitchEntity = require("esphome.entities.switch")
local SelectEntity = require("esphome.entities.select")
local TextEntity = require("esphome.entities.text")
local TextSensorEntity = require("esphome.entities.text_sensor")
local TimeEntity = require("esphome.entities.time")
local UpdateEntity = require("esphome.entities.update")
local WaterHeaterEntity = require("esphome.entities.water_heater")

local constants = require("constants")

local esphome = ESPHomeClient:new()
local localScannerNode = LocalScannerNode:new(esphome)

bleScanner:addNode(localScannerNode)

local bluetoothProxyCapability = BluetoothProxyCapability:new(esphome)
local companionLink = CompanionLink:new(esphome)

RFP[CompanionLink.BINDING] = function(_idBinding, strCommand, tParams)
  companionLink:received(strCommand, tParams)
end
OBC[CompanionLink.BINDING] = function(_idBinding, _strClass, bIsBound)
  if toboolean(bIsBound) then
    companionLink:announce()
  end
end

--- @type table<EntityType, Entity>
local Entities = {
  [BinarySensorEntity.TYPE] = BinarySensorEntity:new(esphome),
  [ButtonEntity.TYPE] = ButtonEntity:new(esphome),
  [ClimateEntity.TYPE] = ClimateEntity:new(esphome),
  [CoverEntity.TYPE] = CoverEntity:new(esphome),
  [DateEntity.TYPE] = DateEntity:new(esphome),
  [DateTimeEntity.TYPE] = DateTimeEntity:new(esphome),
  [EventEntity.TYPE] = EventEntity:new(esphome),
  [FanEntity.TYPE] = FanEntity:new(esphome),
  [LightEntity.TYPE] = LightEntity:new(esphome),
  [LockEntity.TYPE] = LockEntity:new(esphome),
  [NumberEntity.TYPE] = NumberEntity:new(esphome),
  [SelectEntity.TYPE] = SelectEntity:new(esphome),
  [SensorEntity.TYPE] = SensorEntity:new(esphome),
  [SwitchEntity.TYPE] = SwitchEntity:new(esphome),
  [TextEntity.TYPE] = TextEntity:new(esphome),
  [TextSensorEntity.TYPE] = TextSensorEntity:new(esphome),
  [TimeEntity.TYPE] = TimeEntity:new(esphome),
  [UpdateEntity.TYPE] = UpdateEntity:new(esphome),
  [WaterHeaterEntity.TYPE] = WaterHeaterEntity:new(esphome),
}

--#ifndef DRIVERCENTRAL
--- Get all ESPHome driver instances sorted by device ID
--- @return integer[] deviceIds Sorted list of device IDs
local function getESPHomeDriverIds()
  local drivers = C4:GetDevicesByC4iName(C4:GetDriverFileName()) or {}
  --- @type integer[]
  local ids = {}
  for id, _ in pairs(drivers) do
    table.insert(ids, tointeger(id))
  end
  table.sort(ids)
  return ids
end
--#endif

function OnDriverInit()
  --#ifdef DRIVERCENTRAL
  drivercentral:startClient()
  --#else
  C4:AllowExecute(true)
  --#endif
  gInitialized = false
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")

  -- Restore persisted state
  values:restoreValues()
  bindings:restoreBindings()
end

--- The Authentication Mode that sends the device a key created by this driver. Once the device has the key, it is
--- stored in the hidden Encryption Key property.
--- @type string
local AUTOMATIC_ENCRYPTION = "Automatic Encryption"

--- The Authentication Modes listed now, comma separated.
--- @type string|nil
local listedModes = nil

--- List the Authentication Modes. Automatic Encryption is only listed for a device it works with, and while in use.
--- @param canEncrypt boolean Whether the device can take a key, or may have the one created by this driver.
local function listAuthenticationModes(canEncrypt)
  log:trace("listAuthenticationModes(%s)", canEncrypt)
  local mode = Properties["Authentication Mode"]
  local modes = "None,Password,Encryption Key"
  if canEncrypt or mode == AUTOMATIC_ENCRYPTION then
    modes = modes .. "," .. AUTOMATIC_ENCRYPTION
  end
  if modes ~= listedModes then
    listedModes = modes
    C4:UpdatePropertyList("Authentication Mode", modes, mode)
  end
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end
  companions:begin(CompanionSetup.known())
  -- A panel added before automatic setup keeps the Navigator its integrator added, or none.
  if persist:get("NavigatorSetup") == nil then
    persist:set("NavigatorSetup", true)
    if Select(values:getValue("MAC Address"), "value") ~= nil then
      companions:markDone({ CompanionSetup.NAVIGATOR })
    end
  end

  -- Restore persisted events (C4:AddEvent is unavailable before OnDriverLateInit)
  events:restoreEvents()

  -- Firmware version is usually an entity and will be picked up by state updates
  C4:SetPropertyAttribs("Firmware Version", constants.HIDE_PROPERTY)

  -- Shown once the device lists an update
  local firmwareUpdate = values:getValue("Firmware Update")
  if Select(firmwareUpdate, "value") == nil or firmwareUpdate.property == false then
    C4:SetPropertyAttribs("Firmware Update", constants.HIDE_PROPERTY)
  end

  -- Hide Bluetooth Proxy properties until we detect support
  bluetoothProxyCapability:setPropertiesAttribs(constants.HIDE_PROPERTY)

  -- Back the device selection property before anything can reach it. The
  -- selection is persisted configuration, so it must not wait on the connect
  -- that detects proxy support.
  bluetoothProxyCapability:registerDeviceSelectionProperty()

  listAuthenticationModes(KeySetup.saved() ~= nil)

  -- Fire OnPropertyChanged to set the initial Headers and other Property
  -- global sets, they'll change if Property is changed.
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true
  Connect()
  --#ifndef DRIVERCENTRAL
  SetTimer("UpdateCheck", 30 * ONE_MINUTE, function()
    -- Only the lowest-numbered item checks, worked out each time in case that item was removed
    if Select(getESPHomeDriverIds(), 1) == C4:GetDeviceID() and toboolean(Properties["Automatic Updates"]) then
      log:info("Checking for driver update (leader instance)")
      UpdateDrivers()
    end
  end, true)
  --#endif
  --#ifdef DRIVERCENTRAL
  -- The heartbeat drops the connection while the gate holds the driver stopped, and reconnects at its next tick.
  drivercentral:startGate(diagnostics:wrap(function(licensed)
    log:info(licensed and "License active; reconnecting" or "No active license; disconnecting")
  end, "LicenseGate"))
  --#endif
end

--#ifdef DRIVERCENTRAL
OnDriverLateInit = diagnostics:wrapLateInit(OnDriverLateInit)
--#endif

function OPC.Automatic_Updates(propertyValue)
  log:trace("OPC.Automatic_Updates('%s')", propertyValue)
  if gInitialized then
    updateSettings:share("Automatic Updates", propertyValue)
  end
end

--#ifndef DRIVERCENTRAL
function OPC.Update_Channel(propertyValue)
  log:trace("OPC.Update_Channel('%s')", propertyValue)
  if gInitialized then
    updateSettings:share("Update Channel", propertyValue)
  end
end
--#endif

--- An update setting changed on another item.
function EC.SET_UPDATE_SETTING(params)
  log:trace("EC.SET_UPDATE_SETTING(%s)", params)
  updateSettings:take(params)
end

--#ifdef DRIVERCENTRAL
--- Not logged: the value is the code.
function OPC.Support_Code(propertyValue)
  supportCode:enter(propertyValue)
end

--- Turns Cloud Monitoring on or off.
--- @param propertyValue string
function OPC.Cloud_Monitoring(propertyValue)
  diagnostics:setEnabled(propertyValue == "Enabled")
end

--- Prints a diagnostics report, and sends it while Cloud Monitoring is on.
function EC.DiagnosticsSnapshot()
  diagnostics:dumpSnapshot()
end
--#endif

function OPC.Driver_Version(propertyValue)
  log:trace("OPC.Driver_Version('%s')", propertyValue)
  C4:UpdateProperty("Driver Version", C4:GetDriverConfigInfo("version"))
end

--- Whether the driver dropped the connection itself and has not reconnected. The device was not lost, so
--- sub-drivers are told it is suspended.
local suspended = false

--- Drop the connection to end or change the device log subscription, which has no unsubscribe.
local function disconnectForLogs()
  suspended = true
  esphome:disconnect()
end

function OPC.Log_Mode(propertyValue)
  log:trace("OPC.Log_Mode('%s')", propertyValue)
  log:setLogMode(propertyValue)
  CancelTimer("LogMode")
  if not log:isEnabled() then
    -- If log mode is disabled and we're subscribed to logs, disconnect to stop logs
    if esphome:isLogsSubscribed() then
      disconnectForLogs()
    end
    UpdateProperty("Log Level", "3 - Info", true)
    return
  end
  log:warn("Log mode '%s' will expire in 3 hours", propertyValue)
  SetTimer("LogMode", 3 * ONE_HOUR, function()
    log:warn("Setting log mode to 'Off' (timer expired)")
    UpdateProperty("Log Mode", "Off", true)
  end)
  OnPropertyChanged("Log Level")
end

function OPC.Log_Level(propertyValue)
  log:trace("OPC.Log_Level('%s')", propertyValue)
  log:setLogLevel(propertyValue)
  -- If subscribed to logs, disconnect to resubscribe at new level
  if esphome:isLogsSubscribed() then
    disconnectForLogs()
  end
end

function OPC.Restart_Bluetooth_Proxy_When_Stuck(propertyValue)
  log:trace("OPC.Restart_Bluetooth_Proxy_When_Stuck('%s')", propertyValue)
  bluetoothProxyCapability:onRestartButtonChanged(propertyValue)
end

function OPC.IP_Address(propertyValue)
  log:trace("OPC.IP_Address('%s')", propertyValue)
  if not gInitialized then
    return
  end
  listAuthenticationModes(KeySetup.saved() ~= nil)
  Connect()
end

function OPC.Port(propertyValue)
  log:trace("OPC.Port('%s')", propertyValue)
  if not gInitialized then
    return
  end
  listAuthenticationModes(KeySetup.saved() ~= nil)
  Connect()
end

function OPC.Authentication_Mode(propertyValue)
  log:trace("OPC.Authentication_Mode('%s')", propertyValue)
  if propertyValue == "None" then
    UpdateProperty("Password", "")
    UpdateProperty("Encryption Key", "")
    C4:SetPropertyAttribs("Password", constants.HIDE_PROPERTY)
    C4:SetPropertyAttribs("Encryption Key", constants.HIDE_PROPERTY)
    C4:SetPropertyAttribs("Use OpenSSL", constants.HIDE_PROPERTY)
  end
  if propertyValue == "Password" then
    UpdateProperty("Encryption Key", "")
    C4:SetPropertyAttribs("Password", constants.SHOW_PROPERTY)
    C4:SetPropertyAttribs("Encryption Key", constants.HIDE_PROPERTY)
    C4:SetPropertyAttribs("Use OpenSSL", constants.HIDE_PROPERTY)
  end
  if propertyValue == "Encryption Key" then
    UpdateProperty("Password", "")
    C4:SetPropertyAttribs("Password", constants.HIDE_PROPERTY)
    C4:SetPropertyAttribs("Encryption Key", constants.SHOW_PROPERTY)
    C4:SetPropertyAttribs("Use OpenSSL", constants.SHOW_PROPERTY)
  end
  if propertyValue == AUTOMATIC_ENCRYPTION then
    UpdateProperty("Password", "")
    if gInitialized then
      -- Selecting it sets the device up, also one erased since, which no longer has its key.
      UpdateProperty("Encryption Key", "")
    end
    C4:SetPropertyAttribs("Password", constants.HIDE_PROPERTY)
    C4:SetPropertyAttribs("Encryption Key", constants.HIDE_PROPERTY)
    C4:SetPropertyAttribs("Use OpenSSL", constants.SHOW_PROPERTY)
  end
  if not gInitialized then
    return
  end
  Connect()
end

OPC.suppressDebug["Password"] = true
function OPC.Password(propertyValue)
  log:trace("OPC.Password('%s')", not IsEmpty(propertyValue) and "****" or "")
  if not gInitialized then
    return
  end
  Connect()
end

OPC.suppressDebug["Encryption Key"] = true
function OPC.Encryption_Key(propertyValue)
  log:trace("OPC.Encryption_Key('%s')", not IsEmpty(propertyValue) and "****" or "")
  if not gInitialized then
    return
  end
  Connect()
end

function OPC.Use_OpenSSL(propertyValue)
  log:trace("OPC.Use_OpenSSL('%s')", propertyValue)
  if not gInitialized then
    return
  end
  Connect()
end

--- Map ESPHome log levels to driver log methods
--- @type table<ProtoLogLevel, fun(log: Log, format: string, ...: any)>
local ESPHOME_LOG_LEVEL_MAP = {
  [ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_ERROR] = log.error,
  [ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_WARN] = log.warn,
  [ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_INFO] = log.info,
  [ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_CONFIG] = log.info,
  [ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_DEBUG] = log.debug,
  [ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_VERBOSE] = log.trace,
  [ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_VERY_VERBOSE] = log.ultra,
}

--- Map driver log level (0-6) to ESPHome log level for subscription.
--- Driver levels: 0-Fatal, 1-Error, 2-Warning, 3-Info, 4-Debug, 5-Trace, 6-Ultra
--- ESPHome levels: 0-NONE, 1-ERROR, 2-WARN, 3-INFO, 4-CONFIG, 5-DEBUG, 6-VERBOSE, 7-VERY_VERBOSE
--- @type table<integer, ProtoLogLevel?>
local DRIVER_TO_ESPHOME_LOG_LEVEL = {
  [0] = ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_ERROR, -- Fatal -> ERROR
  [1] = ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_ERROR, -- Error -> ERROR
  [2] = ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_WARN, -- Warning -> WARN
  [3] = ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_INFO, -- Info -> INFO
  [4] = ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_DEBUG, -- Debug -> DEBUG
  [5] = ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_VERBOSE, -- Trace -> VERBOSE
  [6] = ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_VERY_VERBOSE, -- Ultra -> VERY_VERBOSE
}

--- Strip ANSI escape codes from a string.
--- @param str string The string to strip
--- @return string stripped The string without ANSI codes
local function stripAnsiCodes(str)
  -- Match ANSI escape sequences: ESC [ ... m (where ... is digits/semicolons)
  return (str:gsub("\027%[[0-9;]*m", ""))
end

--- Subscribe to ESPHome device logs and forward them to the driver log.
--- Uses the current driver log level to determine ESPHome subscription level.
local function subscribeToDeviceLogs()
  if not esphome:isConnected() then
    log:debug("Cannot subscribe to device logs: not connected")
    return
  end

  -- Map driver log level to ESPHome log level
  local driverLevel = log:getLogLevel()
  local esphomeLevel = DRIVER_TO_ESPHOME_LOG_LEVEL[driverLevel] or ESPHomeProtoSchema.Enum.LogLevel.LOG_LEVEL_DEBUG

  esphome
    :subscribeLogs(function(level, message)
      local logMethod = level and ESPHOME_LOG_LEVEL_MAP[level] or log.debug
      logMethod(log, "[ESPHome] %s", stripAnsiCodes(message or ""))
    end, esphomeLevel)
    :next(function()
      log:info("Subscribed to ESPHome device logs at level %d", esphomeLevel)
    end, function(err)
      log:error("Failed to subscribe to device logs: %s", err)
    end)
end

function OPC.Device_Log_Forwarding(propertyValue)
  log:trace("OPC.Device_Log_Forwarding('%s')", propertyValue)
  if not gInitialized then
    return
  end

  if toboolean(propertyValue) and log:isEnabled() then
    subscribeToDeviceLogs()
  elseif esphome:isLogsSubscribed() then
    -- Disconnect to stop the log stream (no API to unsubscribe)
    -- Heartbeat timer will automatically reconnect without log subscription
    disconnectForLogs()
  end
end

function OPC.Bluetooth_Scan_Duration(propertyValue)
  log:trace("OPC.Bluetooth_Scan_Duration('%s')", propertyValue)
  bleScanner:setScanDuration(propertyValue)
end

function OPC.Bluetooth_Proxy_Room(propertyValue)
  log:trace("OPC.Bluetooth_Proxy_Room('%s')", propertyValue)
  if not gInitialized then
    return
  end
  -- Notify coordinator of room change
  bluetoothProxyCapability:onRoomChanged()
end

function OPC.Minimum_Room_RSSI_Override_dBm(propertyValue)
  log:trace("OPC.Minimum_Room_RSSI_Override_dBm('%s')", propertyValue)
  if not gInitialized then
    return
  end
  -- Notify coordinator of minRssiOverride change
  bluetoothProxyCapability:onMinRssiOverrideChanged()
end

--- Update the Driver Status property and the Connected variable so
--- Programming can react to connect/disconnect.
--- @param status string The human-readable connection status.
--- @param connected boolean Whether this status represents a live connection;
--- callers pass it explicitly so rewording a status can never silently flip
--- the Connected variable.
local function updateStatus(status, connected)
  log:trace("updateStatus(%s, %s)", status, connected)
  status = not IsEmpty(status) and status or "Unknown"
  if type(connected) ~= "boolean" then
    error(string.format("updateStatus(%s): connected must be an explicit boolean", tostring(status)), 2)
  end
  UpdateProperty("Driver Status", status)
  values:update("Connected", connected, "BOOL")
end

--- Backoff period in seconds after a fatal connection error before retrying.
local FATAL_ERROR_BACKOFF = 120

--- The status when the device refuses the key created by this driver.
--- @type string
local DIFFERENT_KEY = "The device has a different encryption key"

--- Whether the last heartbeat saw a live connection. Deliberately outside
--- Connect(), because changing IP, port or credentials re-runs it: a copy scoped
--- there would reset to false and the next heartbeat would see no transition, so
--- sub-drivers would never be told the device went away.
local wasConnected = false

--- The encryption setup or check under way, so one that a later Connect() replaced ends without a trace.
--- @type table|nil
local encryptionSetup = nil

--- Connect with this encryption key in place of the one in the properties.
--- @param key string The key, base64 encoded.
--- @return Deferred<void, string> result A promise that resolves once connected.
local function connectWith(key)
  esphome:setConfig(Properties["IP Address"], Properties["Port"], nil, key, Properties["Use OpenSSL"] == "Yes")
  return esphome:connect()
end

--- Find out whether a device that refuses an unencrypted connection has no key yet, to list Automatic Encryption for
--- it. ESPHome is removing the unencrypted connection that reports this.
local function checkForNoKey()
  log:trace("checkForNoKey()")
  local check = {}
  encryptionSetup = check
  updateStatus(ESPHomeClient.KEY_REQUIRED, false)
  SetTimer("Heartbeat", FATAL_ERROR_BACKOFF * ONE_SECOND, Connect)
  connectWith(KeySetup.NO_KEY):next(function()
    if encryptionSetup == check then
      esphome:disconnect()
      listAuthenticationModes(true)
    end
  end, function(err)
    log:debug("The device has an encryption key; %s", err)
  end)
end

--- Give the device a key over the session ESPHome encrypts for a device that has none, then connect with that key. A
--- key created before is tried first, since the device already has it if its answer was lost or the setting was
--- changed.
local function setUpEncryption()
  log:info("Setting up encryption")
  updateStatus("Setting up encryption", false)
  local setup = {}
  encryptionSetup = setup
  -- Starts over if the device never answers.
  SetTimer("Heartbeat", 30 * ONE_SECOND, Connect)

  local function giveKey()
    return connectWith(KeySetup.NO_KEY):next(function()
      local key = KeySetup.create()
      return esphome:setEncryptionKey(key):next(function()
        return key
      end)
    end)
  end

  local saved = KeySetup.saved()
  local ready = saved == nil and giveKey()
    or connectWith(saved):next(function()
      return saved
    end, function(err)
      return err == ESPHomeClient.KEY_REFUSED and giveKey() or reject(err)
    end)
  ready:next(function(key)
    if encryptionSetup ~= setup then
      return
    end
    -- The device starts using the key shortly after it answers.
    SetTimer("Heartbeat", ONE_SECOND, function()
      UpdateProperty("Encryption Key", key)
      Connect()
    end)
  end, function(err)
    if encryptionSetup ~= setup then
      return
    end
    local refused = err == ESPHomeClient.KEY_REFUSED and DIFFERENT_KEY or esphome:getFatalError()
    log:error("Could not set up encryption; %s", refused or err)
    updateStatus(refused or ("Encryption setup failed: " .. tostring(err)), false)
    SetTimer("Heartbeat", (refused and FATAL_ERROR_BACKOFF or 10) * ONE_SECOND, Connect)
  end)
end

function Connect()
  log:trace("Connect()")
  encryptionSetup = nil
  if not gInitialized then
    updateStatus("Initializing...", false)
    return
  end

  esphome:setConfig(
    Properties["IP Address"],
    Properties["Port"],
    Properties["Password"],
    Properties["Encryption Key"],
    Properties["Use OpenSSL"] == "Yes"
  )

  local lastFatalErrorTime = 0 -- Track when the last fatal error occurred

  --- @param suspend? boolean The driver dropped the connection itself; the device was not lost.
  local function notifyEntitiesDisconnected(suspend)
    companionLink:disconnected()
    local ok, proxyErr = pcall(bluetoothProxyCapability.disconnected, bluetoothProxyCapability, suspend)
    if not ok then
      log:error("Bluetooth proxy disconnected handler failed: %s", proxyErr or "unknown error")
      --#ifdef DRIVERCENTRAL
      diagnostics:captureError(tostring(proxyErr), nil, "ESPHome.BluetoothProxyDisconnected")
      --#endif
    end
    for _, handler in pairs(Entities) do
      if type(handler.disconnected) == "function" then
        local success, err = pcall(handler.disconnected, handler, suspend)
        if not success then
          log:error("Entity disconnected handler failed: %s", err or "unknown error")
          --#ifdef DRIVERCENTRAL
          diagnostics:captureError(tostring(err), nil, "ESPHome.EntityDisconnected")
          --#endif
        end
      end
    end
  end

  --- Drop the connection and tell sub-drivers straight away. The guards below
  --- return before the heartbeat's transition check, and one of them also stops
  --- the heartbeat, so there is no later cycle to notice the drop.
  local function disconnectAndNotify()
    esphome:disconnect()
    if wasConnected then
      log:info("Connection closed, notifying sub-drivers")
      notifyEntitiesDisconnected(suspended)
      wasConnected = false
    end
  end

  local heartbeat = function()
    --#ifdef DRIVERCENTRAL
    if not drivercentral:licensed() then
      updateStatus(drivercentral.UNLICENSED_STATUS, false)
      -- A connection already lost was the device going away, not the lapse.
      suspended = suspended or esphome:isConnected()
      disconnectAndNotify()
      return
    end
    --#endif
    if not esphome:isConfigured() then
      updateStatus("Not configured", false)
      suspended = false
      disconnectAndNotify()
      CancelTimer("Heartbeat")
      return
    end

    local connected = esphome:isConnected()
    if wasConnected and not connected then
      log:info("Connection lost, notifying sub-drivers")
      notifyEntitiesDisconnected(suspended)
    end
    wasConnected = connected

    local now = os.time()
    if not esphome:isConnected() then
      -- Check for fatal error and apply backoff
      local fatalError = esphome:getFatalError()
      if fatalError then
        if lastFatalErrorTime == 0 then
          -- First time seeing this error, record the time
          lastFatalErrorTime = now
        end
        local secondsSinceFailure = now - lastFatalErrorTime
        if secondsSinceFailure < FATAL_ERROR_BACKOFF then
          local remaining = FATAL_ERROR_BACKOFF - secondsSinceFailure
          updateStatus(fatalError .. " (retry in " .. remaining .. "s)", false)
          return
        end
        -- Backoff period elapsed, reset and try again
        lastFatalErrorTime = 0
      end

      if Properties["Authentication Mode"] == AUTOMATIC_ENCRYPTION and IsEmpty(Properties["Encryption Key"]) then
        setUpEncryption()
        return
      end

      updateStatus("Connecting", false)
      esphome:connect():next(function()
        lastFatalErrorTime = 0 -- Clear on successful connection
        wasConnected = true
        suspended = false
        -- If using password authentication, show "waiting for authentication" status
        -- until first successful operation confirms auth succeeded
        if Properties["Authentication Mode"] == "Password" and not IsEmpty(Properties["Password"]) then
          updateStatus("Connection established, waiting for authentication", false)
        else
          updateStatus("Connected", true)
        end
        RefreshStatus()
      end, function(reason)
        if reason == ESPHomeClient.SUPERSEDED then
          -- A newer connection attempt replaced this one; it publishes its own status.
          log:debug("Connection attempt superseded by a newer one; leaving the status to it")
          return
        end
        if reason == ESPHomeClient.KEY_REFUSED and Properties["Authentication Mode"] == AUTOMATIC_ENCRYPTION then
          reason = DIFFERENT_KEY
        end
        updateStatus("Connection failed: " .. reason, false)
        -- Sub-drivers told the device was suspended learn it is lost: it did not come back.
        if suspended then
          suspended = false
          notifyEntitiesDisconnected()
        end
        if esphome:getFatalError() == ESPHomeClient.KEY_REQUIRED then
          -- The client is still closing the refused connection, and would also close one opened now.
          SetTimer("Heartbeat", ONE_SECOND, checkForNoKey)
        end
      end)
    else
      updateStatus("Connected", true)
    end
  end
  -- Perform the initial refresh then schedule it on a repeating timer
  SetTimer("Heartbeat", 10 * ONE_SECOND, heartbeat, true)
  heartbeat()
end

--- Whether a refresh chain is currently in flight. The ESPHome API has no
--- request correlation, so two concurrent refreshes would displace each
--- other's response callbacks in the client registry; refreshes are
--- serialized instead.
local refreshInFlight = false

--- The entities the device listed last, for Auto Setup.
--- @type table<string, table>|nil
local gEntities = nil

--- The entities a setup by itself started with since start, so a refresh that lists no new one starts none, and a
--- failing add isn't tried at every refresh.
--- @type table<string, boolean>
local gOffered = {}

--- Gives the device's entities their companion drivers, named after them, in this driver's room (a climate's in the
--- room its name names), connected. By itself, only entities not set up before get one, so a companion the integrator
--- deletes stays deleted; Auto Setup gives every entity one, and takes a companion bound to nothing that
--- has the name it would give.
--- @param auto? boolean Whether this driver started it, not the action.
--- @return boolean started Whether a setup started: not while another runs or before the device has listed its
--- entities.
local function addCompanions(auto)
  if companions.running then
    if not auto then
      log:info("Auto Setup is already running")
    end
    return false
  end
  if gEntities == nil or not esphome:isConnected() then
    if not auto then
      UpdateProperty("Driver Status", "Connect to the device before adding companion drivers")
    end
    return false
  end
  local needs = CompanionSetup.needs(esphome, gEntities, companionLink:isNavigator())
  if #needs == 0 then
    if not auto then
      log:info("Auto Setup: the device has no entity that takes a companion driver")
    end
    return false
  end
  local options = {
    spares = "named",
    progress = function(done, total)
      UpdateProperty("Driver Status", string.format("Adding companion driver %d of %d...", done, total))
    end,
  }
  local run = auto and companions:setupNew(needs, options) or companions:setup(needs, options)
  run:next(function(result)
    log:info(
      "Auto Setup: %d kept, %d bound again, %d spares, %d added, %d failed",
      result.kept,
      result.rebound,
      result.spares,
      result.added,
      result.failed
    )
    if #result.missing > 0 then
      UpdateProperty("Driver Status", "Not on the controller: " .. table.concat(result.missing, ", "))
    elseif result.failed > 0 then
      UpdateProperty("Driver Status", string.format("%d entities got no companion driver", result.failed))
    elseif esphome:isConnected() then
      updateStatus("Connected", true)
    end
  end, function(err)
    log:warn("Auto Setup failed: %s", err)
  end)
  return true
end

--- Sets up the entities found for the first time, once a listing has one not offered since start. An entity counts as
--- offered only once a setup started with it, not while another ran.
local function autoAddCompanions()
  local needs = CompanionSetup.needs(esphome, gEntities, companionLink:isNavigator())
  local fresh = false
  for _, need in ipairs(needs) do
    fresh = fresh or not gOffered[need.key]
  end
  if fresh and companions.running then
    SetTimer("AddCompanions", ONE_SECOND * 10, autoAddCompanions)
  elseif fresh and addCompanions(true) then
    for _, need in ipairs(needs) do
      gOffered[need.key] = true
    end
  end
end

-- A panel is recognized by what it imports, which it reports after its entities.
companionLink.onNavigator = autoAddCompanions

--- Selects or deselects a Bluetooth device. It is set up when it is selected, and forgotten when it is deselected, so it
--- is set up again if it is selected again. One whose connection goes because a coordinator took over is not forgotten:
--- its companion is the coordinator's.
function OPC.Select_Bluetooth_Devices(propertyValue)
  log:trace("OPC.Select_Bluetooth_Devices('%s')", propertyValue)
  if not gInitialized then
    return
  end

  local before = CompanionSetup.bluetoothKeys()
  bleScannerProperties:handleSelection(BluetoothProxyCapability.PROPERTY_NAME, propertyValue)
  local after = CompanionSetup.bluetoothKeys()

  local gone, added = {}, false
  for key in pairs(before) do
    if not after[key] then
      gone[#gone + 1] = key
      gOffered[key] = nil
    end
  end
  for key in pairs(after) do
    added = added or not before[key]
  end
  if #gone > 0 then
    companions:forget(gone)
  end
  if added then
    autoAddCompanions()
  end
end

function RefreshStatus()
  log:trace("RefreshStatus()")
  -- Debounce the status refresh calls
  SetTimer("RefreshStatus", ONE_SECOND * 3, function()
    -- It could only fail and read Refresh failed over the status the heartbeat set; a connect refreshes itself.
    if not esphome:isConnected() then
      return
    end
    if refreshInFlight then
      -- Re-arm and try again once the running chain settles (every chain
      -- settles: responses and timeouts resolve it, disconnect rejects it).
      log:debug("Status refresh already in flight; retrying after it settles")
      RefreshStatus()
      return
    end
    refreshInFlight = true
    -- sendMessage can raise synchronously (encode, handshake assert, write);
    -- the chain's error handler only exists once the deferred is returned, so
    -- a raise here must clear the flag itself or it wedges permanently.
    local ok, result = pcall(esphome.getDeviceInfo, esphome)
    if not ok then
      refreshInFlight = false
      local startError = tostring(result or "unknown error")
      log:error("An error occurred refreshing device status; %s", startError)
      --#ifdef DRIVERCENTRAL
      diagnostics:captureError(startError, nil, "ESPHome.RefreshStatus")
      --#endif
      updateStatus("Refresh failed: " .. startError, false)
      esphome:disconnect()
      return
    end
    local version
    result
      :next(function(deviceInfo)
        log:debug("Device Info: %s", deviceInfo)
        version = Select(deviceInfo, "esphome_version")
        -- First successful operation confirms authentication succeeded
        updateStatus("Connected", true)
        values:update("Name", esphome:getDeviceName() or "N/A", "STRING")
        values:update("Model", Select(deviceInfo, "model") or "N/A", "STRING")
        values:update("Manufacturer", Select(deviceInfo, "manufacturer") or "N/A", "STRING")
        values:update("MAC Address", Select(deviceInfo, "mac_address") or "N/A", "STRING")

        -- A device with this driver's key can't take another, but the mode is still needed to connect to it.
        local hasMadeKey = Properties["Encryption Key"] == KeySetup.saved()
        listAuthenticationModes(hasMadeKey or toboolean(Select(deviceInfo, "api_encryption_provisionable")))
        bluetoothProxyCapability:discovered(deviceInfo)
      end)
      :next(function()
        return esphome:listEntities()
      end)
      :next(function(entities)
        -- TODO: Remove in a later release, as the file says.
        local success, ret = xpcall(function()
          DuplicateSets.merge(esphome.listed, version)
        end, debug.traceback)
        if not success then
          log:error("Merging second sets of connections failed; %s", ret)
          --#ifdef DRIVERCENTRAL
          diagnostics:captureError(tostring(ret):match("^[^\n]*"), tostring(ret), "ESPHome.DuplicateSets")
          --#endif
        end

        success, ret = xpcall(function()
          EntityRefs.keep(esphome.listed)
        end, debug.traceback)
        if not success then
          log:error("Looking up the entities' saved connections failed; %s", ret)
          --#ifdef DRIVERCENTRAL
          diagnostics:captureError(tostring(ret):match("^[^\n]*"), tostring(ret), "ESPHome.EntityRefs")
          --#endif
        end

        -- Call registered handler for each entity type, in the device's order, as Composer lists connections in the order
        -- they were made.
        for _, entity in ipairs(esphome.listed) do
          if Entities[entity.entity_type] ~= nil and type(Entities[entity.entity_type].discovered) == "function" then
            log:debug("Calling Entities['%s']:discovered(%s) handler", entity.entity_type, entity)
            success, ret = xpcall(function()
              Entities[entity.entity_type]:discovered(entity)
            end, debug.traceback)
            local errMessage = ""
            if not success then
              if type(ret) == "string" and ret ~= "" then
                errMessage = errMessage .. "; " .. ret
              end
              log:error("Entities['%s']:discovered() handler failed%s", entity.entity_type, errMessage)
              --#ifdef DRIVERCENTRAL
              diagnostics:captureError(tostring(ret):match("^[^\n]*"), tostring(ret), "ESPHome.EntityDiscovered")
              --#endif
            end
          else
            log:debug("No Entities['%s']:discovered() handler", entity.entity_type)
          end
        end

        Entities[UpdateEntity.TYPE]:listed(esphome.listed)

        success, ret = xpcall(function()
          companionLink:connected()
        end, debug.traceback)
        if not success then
          log:error("Companion link setup failed; %s", ret)
          --#ifdef DRIVERCENTRAL
          diagnostics:captureError(tostring(ret):match("^[^\n]*"), tostring(ret), "ESPHome.CompanionLinkConnected")
          --#endif
        end

        gEntities = entities
        success, ret = xpcall(autoAddCompanions, debug.traceback)
        if not success then
          log:error("Companion driver setup failed; %s", ret)
          --#ifdef DRIVERCENTRAL
          diagnostics:captureError(tostring(ret):match("^[^\n]*"), tostring(ret), "ESPHome.CompanionSetup")
          --#endif
        end

        success, ret = xpcall(function()
          bluetoothProxyCapability:setRestartButtons(entities)
        end, debug.traceback)
        if not success then
          log:error("Bluetooth proxy restart button discovery failed; %s", ret)
          --#ifdef DRIVERCENTRAL
          diagnostics:captureError(tostring(ret):match("^[^\n]*"), tostring(ret), "ESPHome.RestartButtonsDiscovered")
          --#endif
        end

        return entities
      end)
      :next(function(entities)
        return esphome:subscribeStates(function(state, messageSchema)
          local key = Select(state, "key")
          if type(key) ~= "number" then
            log:warn("Received state update with an invalid key: %s", state)
            return
          end
          if toboolean(Select(state, "missing_state")) then
            log:debug("Received a missing state update for key %s", key)
            return
          end

          local entity = Select(entities, ESPHomeClient.getEntityId(messageSchema, state))
          if IsEmpty(Select(entity, "entity_type")) then
            log:warn("Received state update for unknown entity with key %s", state.key)
            return
          end
          --- @cast entity -nil

          state.key = nil -- Just remove this as its no longer needed

          log:info("State update for %s entity -> %s", ESPHomeClient.describeEntity(entity), state)

          if Entities[entity.entity_type] ~= nil and type(Entities[entity.entity_type].updated) == "function" then
            log:debug("Calling Entities['%s']:updated(%s, %s) handler", entity.entity_type, entity, state)
            local success, ret = xpcall(function()
              Entities[entity.entity_type]:updated(entity, state)
            end, debug.traceback)
            local errMessage = ""
            if not success then
              if type(ret) == "string" and ret ~= "" then
                errMessage = errMessage .. "; " .. ret
              end
              log:error("Entities['%s']:updated() handler failed%s", entity.entity_type, errMessage)
              --#ifdef DRIVERCENTRAL
              diagnostics:captureError(tostring(ret):match("^[^\n]*"), tostring(ret), "ESPHome.EntityUpdated")
              --#endif
            end
          else
            log:debug("No Entities['%s']:updated() handler", entity.entity_type)
          end
        end)
      end)
      :next(function()
        -- Subscribe to device logs if forwarding is enabled and log mode is on
        if toboolean(Properties["Device Log Forwarding"]) and log:isEnabled() then
          subscribeToDeviceLogs()
        end
      end)
      :next(function()
        refreshInFlight = false
        log:info("Successfully refreshed device status")
      end, function(error)
        refreshInFlight = false
        if error == ESPHomeClient.SUPERSEDED then
          -- A newer refresh displaced this one's response callbacks. The winner is still
          -- running, so treating this as a failure would tear down its connection; the
          -- loser just steps aside. Compared by identity so a device-supplied error can
          -- never impersonate it. Refreshes are serialized, so this should be
          -- unreachable today; it keeps displacement safe if that ever regresses.
          log:debug("Status refresh superseded by a newer refresh; leaving it to the winner")
          return
        end
        if type(error) ~= "string" then
          error = "unknown error"
        end
        log:error("An error occurred refreshing device status; %s", error)
        updateStatus("Refresh failed: " .. error, false)
        esphome:disconnect()
      end)
  end)
end

--- Answer a sub-driver's REFRESH_STATE, sent when it loads or is bound. One loaded or bound since the driver
--- dropped the connection itself was not told the device is suspended, and no state comes until it reconnects.
--- @param idBinding number The sub-driver's binding.
function RefreshState(idBinding)
  log:trace("RefreshState(%s)", idBinding)
  if suspended then
    SendToProxy(idBinding, "UPDATE_DISCONNECT", { suspended = true }, "NOTIFY")
    return
  end
  RefreshStatus()
end

--- Property values for reset.
--- @type table<string, string>
local RESET_PROPERTY_VALUES = {
  ["Driver Status"] = "Reset - Reconnecting...",
  ["Driver Version"] = "",
  ["Log Level"] = "3 - Info",
  ["Log Mode"] = "Off",
  ["Device Log Forwarding"] = "Off",
  ["Use OpenSSL"] = "Yes",
  ["Bluetooth Proxy Status"] = "",
  ["Bluetooth Scan Duration"] = "30",
  ["Bluetooth Proxy Room"] = "",
  ["Minimum Room RSSI Override (dBm)"] = "-100",
  ["Name"] = "N/A",
  ["Model"] = "N/A",
  ["Manufacturer"] = "N/A",
  ["MAC Address"] = "N/A",
  ["Firmware Version"] = "N/A",
  ["Firmware Update"] = "",
  --#ifdef DRIVERCENTRAL
  ["Cloud Monitoring"] = "Enabled",
  --#endif
}

function EC.Auto_Setup(params)
  log:trace("EC.Auto_Setup(%s)", params)
  addCompanions()
end

--- Drop the connection and connect again at once, without waiting out the backoff after a fatal error.
function EC.Reconnect(params)
  log:trace("EC.Reconnect(%s)", params)
  log:print("Reconnecting to the ESPHome device")
  suspended = suspended or esphome:isConnected()
  Connect()
end

function EC.Reset_Driver(params)
  log:trace("EC.Reset_Driver(%s)", params)
  if Select(params, "Are You Sure?") ~= "Yes" then
    return
  end
  log:print("Resetting driver to initial state")

  -- A fresh install has no companion driver on its Companion Drivers connection.
  local wired = GetDeviceBindings(tointeger(C4:GetDeviceID()))
  for _, consumer in pairs(Select(wired, CompanionLink.BINDING, "boundconsumers") or {}) do
    C4:Unbind(tointeger(consumer.deviceid), tointeger(consumer.bindingid))
  end

  companions:reset()
  gOffered, gEntities = {}, nil

  -- Reset all dynamic bindings
  bindings:reset()

  -- Reset all values (variables and properties)
  values:reset()

  -- Delete the event entities' events
  events:reset()
  EntityRefs.reset()

  -- Forget the Bluetooth proxy's restart button
  bluetoothProxyCapability:resetRestart()

  -- Clear in-memory notify memos so recreated bindings receive the next state
  BinarySensorEntity.clearNotifiedState()
  CoverEntity.clearNotifiedState()
  SensorEntity.clearNotifiedState()
  SwitchEntity.clearNotifiedState()
  UpdateEntity.reset()

  -- Reset BLE scanner state
  bleScanner:abortScan()
  bleScanner:reset()

  -- Reset scanner properties (clears device selections)
  bleScannerProperties:reset()

  -- Reset properties to default values
  for propName, defaultValue in pairs(RESET_PROPERTY_VALUES) do
    UpdateProperty(propName, defaultValue, true)
  end

  -- Hide Bluetooth Proxy properties until capability is re-detected
  bluetoothProxyCapability:setPropertiesAttribs(constants.HIDE_PROPERTY)

  -- Hide Firmware Version property (usually comes from entity)
  C4:SetPropertyAttribs("Firmware Version", constants.HIDE_PROPERTY)
  C4:SetPropertyAttribs("Firmware Update", constants.HIDE_PROPERTY)

  -- Trigger Authentication Mode handler to set correct visibility for
  -- Password, Encryption Key, and Use OpenSSL based on preserved setting
  OnPropertyChanged("Authentication Mode")

  -- Escape hatch: never let a wedged in-flight flag survive a driver reset
  refreshInFlight = false
  RefreshStatus()
end

-- GATT command handlers for Bluetooth Coordinator
-- These route ExecuteCommand calls to the bluetooth_proxy capability

function EC.GATT_CONNECT(tParams)
  log:trace("EC.GATT_CONNECT(%s)", tParams)
  bluetoothProxyCapability:handleCoordinatorCommand("GATT_CONNECT", tParams)
end

function EC.GATT_DISCONNECT(tParams)
  log:trace("EC.GATT_DISCONNECT(%s)", tParams)
  bluetoothProxyCapability:handleCoordinatorCommand("GATT_DISCONNECT", tParams)
end

function EC.GATT_WRITE(tParams)
  log:trace("EC.GATT_WRITE(%s)", tParams)
  bluetoothProxyCapability:handleCoordinatorCommand("GATT_WRITE", tParams)
end

function EC.GATT_READ(tParams)
  log:trace("EC.GATT_READ(%s)", tParams)
  bluetoothProxyCapability:handleCoordinatorCommand("GATT_READ", tParams)
end

function EC.GATT_NOTIFY(tParams)
  log:trace("EC.GATT_NOTIFY(%s)", tParams)
  bluetoothProxyCapability:handleCoordinatorCommand("GATT_NOTIFY", tParams)
end

--#ifndef DRIVERCENTRAL
-- Action: Update Drivers
function EC.Update_Drivers()
  log:trace("EC.Update_Drivers()")
  log:print("Updating drivers")
  UpdateDrivers(true)
end

--- Update the driver from the GitHub repository.
--- @param forceUpdate? boolean Force the update even if the driver is up to date (optional).
function UpdateDrivers(forceUpdate)
  log:trace("UpdateDrivers(%s)", forceUpdate)
  githubUpdater
    :updateAll(DRIVER_GITHUB_REPO, driverFilenames, Properties["Update Channel"] == "Prerelease", forceUpdate)
    :next(function(updatedDrivers)
      if not IsEmpty(updatedDrivers) then
        log:info("Updated driver(s): %s", table.concat(updatedDrivers, ","))
      else
        log:info("No driver updates available")
      end
    end, function(error)
      log:error("An error occurred updating drivers: %s", error)
    end)
end
--#endif
