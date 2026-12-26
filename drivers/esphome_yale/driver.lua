--- ESPHome Yale/August BLE Lock Driver
--- Hybrid of esphome_lock (lock proxy) and esphome_switchbot (BLE GATT).
require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
--#ifndef DRIVERCENTRAL
local mainDriverCatchup = require("esphome.main_driver_catchup")
--#endif

JSON = require("JSON")

local log = require("lib.logging")
--#ifdef DRIVERCENTRAL
local updateSettings = require("lib.update-settings")
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local diagnostics = require("lib.diagnostics")
--#endif
local bindings = require("lib.bindings")
local values = require("lib.values")
local persist = require("lib.persist")
local constants = require("constants")
local UUID = require("esphome.ble.uuid")
local yale_protocol = require("esphome.ble.yale_protocol")
local StateTell = require("esphome.state_tell")
local http = require("lib.http")

--- Update the Driver Status property and the Connected variable so
--- Programming can react to connect/disconnect.
--- @param status string The human-readable connection status.
--- @param connected boolean Whether this status represents a live connection;
--- callers pass it explicitly so rewording a status can never silently flip
--- the Connected variable.
local function updateStatus(status, connected)
  log:trace("updateStatus(%s, %s)", status, connected)
  if type(connected) ~= "boolean" then
    error(string.format("updateStatus(%s): connected must be an explicit boolean", tostring(status)), 2)
  end
  UpdateProperty("Driver Status", status)
  values:update("Connected", connected, "BOOL")
end

--------------------------------------------------------------------------------
-- Constants
--------------------------------------------------------------------------------

--- Binding IDs
local PROXY_BINDING = 5001
local ESPHOME_BINDING = 5002

--- Namespace for dynamic bindings
local BINDINGS_NAMESPACE = "Yale"

--- Disconnect delay after command completion (ms)
local DISCONNECT_DELAY_MS = 5000

--- Keepalive interval for persistent connection (ms) - poll status to keep BLE alive
local KEEPALIVE_INTERVAL_MS = 20000 -- 20 seconds

--- Status poll delay after lock/unlock command (ms)
local STATUS_POLL_DELAY_MS = 1500

--- Post-operation jam detection delay (ms) - re-query lock status to catch late jams
local JAM_CHECK_DELAY_MS = 10000

--- Handshake timeout (ms) - abort and retry if lock doesn't respond
local HANDSHAKE_TIMEOUT_MS = 10000

--- Connect timeout (ms) - give up on a CONNECT that gets neither CONNECTED nor
--- CONNECTION_FAILED back (a lost message, or the parent restarted mid-connect).
--- The parent reports a failed connect itself: a proxy allows 30s to connect and
--- 30s for GATT discovery, and the coordinator runs up to three such attempts in
--- a row (180s). This outlasts that, so it only catches an answer that never
--- comes.
local CONNECT_TIMEOUT_MS = 200000

--- Setup timeout (ms) - release a link whose notification subscription is never
--- answered. The direct parent can take 20s: up to 10s for the notify
--- confirmation, then up to 10s for the descriptor write.
local SUBSCRIBE_TIMEOUT_MS = 25000

--- Age (s) past which a tapped lock or unlock is dropped rather than run
local COMMAND_MAX_AGE_S = 60

--- Minimum delay between GATT writes (ms) per Yale BLE protocol
local GATT_WRITE_COOLDOWN_MS = 250

--- August Cloud API
local AUGUST_API = {
  BASE_URL = "https://api-production.august.com",
  -- Identifies the vendor's app, the same for everyone; not a secret.
  API_KEY = "7cab4bbd-2693-4fc1-b99b-dec0fb20f9d4",
  HEADERS = {
    ["Content-Type"] = "application/json",
    ["Accept-Version"] = "0.0.1",
    ["User-Agent"] = "August/Luna-3.2.2 (Android; SDK 31; Pixel 5)",
  },
}

--- Persist keys for the kept cloud session
local CLOUD_TOKEN_KEY = "YALE_ACCESS_TOKEN"
local CLOUD_LOCK_ID_KEY = "YALE_LOCK_ID"

--- How often the kept session re-reads the lock's offline key
local KEY_CHECK_INTERVAL_MS = ONE_DAY

--- First check after startup, for a key that changed while the driver was down
local KEY_CHECK_STARTUP_DELAY_MS = 5 * ONE_MINUTE

--- Seconds between checks set off by rejections: a wrong key fails every connect
local KEY_REJECTED_CHECK_SPACING_S = 15 * 60

--- Rejections in a row before Yale Cloud Status reports one: a link lost during
--- the handshake looks the same as a refused key
local KEY_REJECTIONS_TO_REPORT = 5

--- Renew the access token when it expires within this many seconds
local TOKEN_RENEWAL_WINDOW_S = 7 * 24 * 60 * 60

--- Yale Cloud Status texts
local STATUS_SIGN_IN_EXPIRED = "Sign-in expired - run Request Verification Code"
local STATUS_KEY_REJECTED = "Lock rejected the offline key - no newer key in the Yale cloud"
local STATUS_KEY_REJECTED_SIGNED_OUT = "Lock rejected the offline key - fetch keys again"

--------------------------------------------------------------------------------
-- Handshake State
--------------------------------------------------------------------------------

--- @enum HandshakeState
local HANDSHAKE_STATE = {
  IDLE = 0,
  AWAITING_KEY_EXCHANGE_RESPONSE = 1,
  AWAITING_INIT_RESPONSE = 2,
  COMPLETE = 3,
}

--------------------------------------------------------------------------------
-- Connection Mode
--------------------------------------------------------------------------------

--- @enum ConnectionMode
local CONNECTION_MODE = {
  PERSISTENT = "Persistent",
  POLL = "Poll",
}

--- Current connection mode
--- @type string
local connectionMode = CONNECTION_MODE.POLL

--------------------------------------------------------------------------------
-- Global State
--------------------------------------------------------------------------------

--- Connection state
--- @type HandshakeState
local handshakeState = HANDSHAKE_STATE.IDLE
--- @type string|nil 16 random bytes for handshake
local handshakeKeys = nil
--- @type YaleSecureSession|nil
local secureSession = nil
--- @type YaleSession|nil
local session = nil

--- GATT notification subscription tracking
--- @type boolean
local regularReadSubscribed = false

--- Pending command to execute after handshake
--- @type string|nil "lock", "unlock", "status"
local pendingCommand = nil

--- When the lock or unlock in pendingCommand or reconnectCommand was tapped (os.time)
--- @type integer|nil
local commandRequestedAt = nil

--- What command response we're awaiting (nil = none)
--- @type string|nil "lock", "unlock", "status_lock", "status_door", "status_battery"
local awaitingResponse = nil

--- Whether an acked lock or unlock is still turning: until its result frame,
--- the lock answers a status read with the state it had before
--- @type boolean
local awaitingMotor = false

--- GATT write queue for 250ms cooldown enforcement
--- @type table[]
local gattWriteQueue = {}

--- Current lock status for toggle logic
--- @type string|nil "locked", "unlocked", etc.
local currentLockStatus = nil

--- The LOCK_STATUS last told the proxy, or the one it showed at late init
--- @type string|nil
local toldStatus = nil

--- Whether the proxy was last told the lock is online
--- @type boolean|nil
local toldOnline = nil

--- Tell the proxy whether the lock is reachable, once per change
--- @param online boolean
local function tellOnline(online)
  if toldOnline == online then
    return
  end
  toldOnline = online
  SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = online }, "NOTIFY")
end

-- The proxy's LockStatus variable, and the statuses it shows.
local PROXY_STATUS_VARIABLE = 1000
local SHOWN = { locked = true, unlocked = true, fault = true }

--- Whether DoorSense is detected as configured on the lock
--- @type boolean|nil nil = unknown, true = configured, false = not configured
local doorSenseConfigured = nil

--- Reconnect backoff tracking (Persistent mode)
--- @type integer
local reconnectAttempts = 0
local MAX_RECONNECT_ATTEMPTS = 5
local BASE_RECONNECT_MS = 5000

--- Once the reconnects run out, the soonest an advertisement starts a fresh round
local RECONNECT_ROUND_S = 300

--- Time for the link from before a restart to close (ms)
--- @type integer
local OLD_LINK_CLOSE_MS = 3000

--- When the last round of reconnects ran out (os.time)
--- @type number|nil
local gaveUpAt = nil

--- The lock or unlock a scheduled Reconnect will retry
--- @type string|nil
local reconnectCommand = nil

--- Cancel a scheduled Reconnect.
--- @return string|nil command The lock or unlock it would have retried
local function cancelReconnect()
  CancelTimer("Reconnect")
  local command = reconnectCommand
  reconnectCommand = nil
  return command
end

--- Whether initial status query has been triggered (for Poll mode first-advertisement)
--- @type boolean
local initialStatusTriggered = false

--- Whether the next DISCONNECTED from the coordinator is one we asked for.
--- Armed only at the healthy end of a Poll-mode cycle (status chain complete),
--- never on the error paths that also route through the polite disconnect, so
--- a failed handshake can never report Connected; cleared when a new handshake
--- starts, on mode change, and on driver reset.
--- @type boolean
local expectedDisconnect = false

--- Whether a failed attempt released the link and already scheduled recovery.
--- Until the next CONNECTED there is no link to lose, so a DISCONNECTED in
--- between is the parent answering that DISCONNECT (the coordinator always
--- does, the proxy does when it held a connection) and must not schedule
--- recovery a second time.
--- @type boolean
local linkAbandoned = false

--- Whether the link left from before a restart is being closed; a connect waits for that
--- @type boolean
local closingOldLink = false

--- Whether a CONNECT is still waiting on its CONNECTED or CONNECTION_FAILED.
--- @type boolean
local pendingConnect = false

--- The handle whose notification subscription is still waiting on its answer.
--- @type integer|nil
local pendingSubscribe = nil

--- Unvalidated session token from Request Verification Code
--- @type string|nil
local augustSessionToken = nil

--- When the driver last read the lock's key from the cloud (os.time)
--- @type number|nil
local lastKeyCheckAt = nil

--- Yale Cloud Status from before a key rejection, restored when a key works
--- @type string|nil
local statusBeforeRejection = nil

--- Connects in a row the lock turned the key down
--- @type number
local keyRejections = 0

--------------------------------------------------------------------------------
-- Handle Management
--------------------------------------------------------------------------------

--- Get BLE handles from persist
--- @return integer|nil writeHandle
--- @return integer|nil readHandle
--- @return integer|nil secureWriteHandle
--- @return integer|nil secureReadHandle
local function getHandles()
  return tointeger(persist:get("WRITE_HANDLE")),
    tointeger(persist:get("READ_HANDLE")),
    tointeger(persist:get("SECURE_WRITE_HANDLE")),
    tointeger(persist:get("SECURE_READ_HANDLE"))
end

--- Save BLE handles to persist
local function saveHandles(writeHandle, readHandle, secureWriteHandle, secureReadHandle)
  persist:set("WRITE_HANDLE", writeHandle)
  persist:set("READ_HANDLE", readHandle)
  persist:set("SECURE_WRITE_HANDLE", secureWriteHandle)
  persist:set("SECURE_READ_HANDLE", secureReadHandle)
end

--- Reset connection state
--- @param clearHandles boolean|nil If true, also clear persisted BLE handles
local function resetConnectionState(clearHandles)
  log:trace("resetConnectionState(%s)", clearHandles)
  handshakeState = HANDSHAKE_STATE.IDLE
  handshakeKeys = nil
  secureSession = nil
  session = nil
  regularReadSubscribed = false
  pendingCommand = nil
  awaitingResponse = nil
  awaitingMotor = false
  gattWriteQueue = {}
  pendingConnect = false
  pendingSubscribe = nil
  CancelTimer("ConnectionTimeout")
  CancelTimer("SubscribeTimeout")
  CancelTimer("GattWriteDrain")
  CancelTimer("HandshakeTimeout")
  CancelTimer("Keepalive")
  cancelReconnect()
  CancelTimer("ReconnectRound")
  closingOldLink = false
  CancelTimer("OldLinkClosed")
  CancelTimer("PollCycle")
  CancelTimer("JamCheck")
  CancelTimer("CleanDisconnect")
  CancelTimer("DisconnectDelay")
  CancelTimer("StatusPoll")
  CancelTimer("DoorPoll")
  CancelTimer("BatteryPoll")

  if clearHandles then
    saveHandles(nil, nil, nil, nil)
  end
end

local findCharacteristicHandle = UUID.findCharacteristicHandle

--------------------------------------------------------------------------------
-- GATT Write Helpers
--------------------------------------------------------------------------------

--- Send the next queued GATT write and schedule the next drain
local function drainGattWriteQueue()
  if #gattWriteQueue == 0 then
    return
  end

  local entry = table.remove(gattWriteQueue, 1)
  log:info(
    "GATT write: handle=%d, %d bytes, hex=%s (%d queued)",
    entry.handle,
    #entry.data,
    C4:Encode(entry.data, "HEX"),
    #gattWriteQueue
  )
  SendToProxy(ESPHOME_BINDING, "GATT_WRITE", {
    handle = tostring(entry.handle),
    data = C4:Base64Encode(entry.data),
    response = "true",
  }, "NOTIFY")

  if #gattWriteQueue > 0 then
    SetTimer("GattWriteDrain", GATT_WRITE_COOLDOWN_MS, drainGattWriteQueue)
  end
end

--- Queue a GATT write, draining at 250ms intervals
--- @param handle integer GATT handle
--- @param data string Binary data to write
local function gattWrite(handle, data)
  gattWriteQueue[#gattWriteQueue + 1] = { handle = handle, data = data }

  if #gattWriteQueue == 1 then
    drainGattWriteQueue()
  end
end

--------------------------------------------------------------------------------
-- Connection Management
--------------------------------------------------------------------------------

--- Defined with the recovery logic below; abandonAttempt needs it first.
local scheduleRecovery

--- Actually perform the GATT disconnection
local function doDisconnect()
  log:trace("doDisconnect()")
  resetConnectionState()
  SendToProxy(ESPHOME_BINDING, "DISCONNECT", {}, "NOTIFY")
end

--- Give up on a failed attempt: release the link, freeing any half-open slot the
--- parent still holds, and schedule recovery once, retrying the queued command.
--- @param status string Driver status message for scheduleRecovery
local function abandonAttempt(status)
  log:trace("abandonAttempt(%s)", status)
  local savedCommand = pendingCommand
  linkAbandoned = true
  doDisconnect()
  scheduleRecovery(status, savedCommand)
end

--- Request GATT connection from parent driver
local function requestConnection()
  log:trace("requestConnection()")
  SendToProxy(ESPHOME_BINDING, "CONNECT", {}, "NOTIFY")
  pendingConnect = true
  SetTimer("ConnectionTimeout", CONNECT_TIMEOUT_MS, function()
    log:warn("Connection timeout - no answer to CONNECT after %dms", CONNECT_TIMEOUT_MS)
    abandonAttempt("Connection failed: timeout")
  end)
end

--- Send a clean disconnect command via secure session before GATT disconnect
local function sendCleanDisconnect()
  log:trace("sendCleanDisconnect()")

  if not secureSession or handshakeState ~= HANDSHAKE_STATE.COMPLETE then
    doDisconnect()
    return
  end

  local _, _, secureWriteHandle = getHandles()
  if not secureWriteHandle then
    doDisconnect()
    return
  end

  -- Build disconnect command (opcode 0x05, byte 0x11 = 0x00)
  local cmd = yale_protocol.buildSecureCommand(yale_protocol.Opcode.SEC_DISCONNECT, 0x00)

  -- Recompute security checksum
  local cmdBytes = {}
  for i = 1, 18 do
    cmdBytes[i] = string.byte(cmd, i)
  end
  yale_protocol.writeSecurityChecksum(cmdBytes)

  local chars = {}
  for i = 1, 18 do
    chars[i] = string.char(cmdBytes[i])
  end
  local packet = table.concat(chars)

  local encrypted = secureSession:encrypt(packet)
  gattWrite(secureWriteHandle, encrypted)

  -- Disconnect after a short delay regardless of response
  SetTimer("CleanDisconnect", 500, doDisconnect)
end

--- Request GATT disconnection (debounced)
local function requestDisconnect()
  log:debug("requestDisconnect() - will disconnect in %dms", DISCONNECT_DELAY_MS)
  CancelTimer("Keepalive")
  SetTimer("DisconnectDelay", DISCONNECT_DELAY_MS, function()
    log:debug("DisconnectDelay timer fired - sending clean disconnect")
    sendCleanDisconnect()
  end)
end

--- Cancel any pending disconnect
local function cancelPendingDisconnect()
  log:trace("cancelPendingDisconnect()")
  CancelTimer("DisconnectDelay")
end

--- Whether a lock or unlock is queued, awaits its ack or is still turning the
--- motor. Until its own status read the lock answers one with its state from
--- before it. A minute from the tap a lost answer no longer counts.
--- @return boolean
local function commandInFlight()
  local inFlight = pendingCommand == "lock"
    or pendingCommand == "unlock"
    or awaitingResponse == "lock"
    or awaitingResponse == "unlock"
    or awaitingMotor
  return inFlight and commandRequestedAt ~= nil and os.time() - commandRequestedAt <= COMMAND_MAX_AGE_S
end

--------------------------------------------------------------------------------
-- Command Execution
--------------------------------------------------------------------------------

--- Execute the pending command (called after handshake completes)
local function executePendingCommand()
  log:trace("executePendingCommand()")
  if not pendingCommand then
    log:debug("No pending command, requesting status")
    pendingCommand = "status"
  end

  if handshakeState ~= HANDSHAKE_STATE.COMPLETE then
    log:debug("Handshake not complete, deferring command")
    return
  end

  if not session or not session:isReady() then
    log:error("Session not ready for command execution")
    requestDisconnect()
    return
  end

  local writeHandle = getHandles()
  if not writeHandle then
    log:error("Write handle not available")
    requestDisconnect()
    return
  end

  local cmd = pendingCommand
  pendingCommand = nil

  if (cmd == "lock" or cmd == "unlock") and os.time() - commandRequestedAt > COMMAND_MAX_AGE_S then
    log:warn("Dropping %s requested %ds ago", cmd, os.time() - commandRequestedAt)
    -- The lock never saw it, so its status stands.
    updateStatus(cmd == "lock" and "Error: Lock expired" or "Error: Unlock expired", true)
    cmd = "status"
  end

  if cmd == "lock" then
    log:info("Sending LOCK command")
    local packet = yale_protocol.buildCommand(yale_protocol.Opcode.LOCK)
    local encrypted = session:encrypt(packet)
    awaitingResponse = "lock"
    gattWrite(writeHandle, encrypted)
  elseif cmd == "unlock" then
    log:info("Sending UNLOCK command")
    local packet = yale_protocol.buildCommand(yale_protocol.Opcode.UNLOCK)
    local encrypted = session:encrypt(packet)
    awaitingResponse = "unlock"
    gattWrite(writeHandle, encrypted)
  elseif cmd == "status" then
    log:info("Sending GET_STATUS command (lock only)")
    local packet =
      yale_protocol.buildOperationCommand(yale_protocol.Opcode.GET_STATUS, yale_protocol.StatusType.LOCK_ONLY)
    local encrypted = session:encrypt(packet)
    awaitingResponse = "status_lock"
    gattWrite(writeHandle, encrypted)
  elseif cmd == "door" then
    log:info("Sending GET_STATUS command (door only)")
    local packet =
      yale_protocol.buildOperationCommand(yale_protocol.Opcode.GET_STATUS, yale_protocol.StatusType.DOOR_ONLY)
    local encrypted = session:encrypt(packet)
    awaitingResponse = "status_door"
    gattWrite(writeHandle, encrypted)
  elseif cmd == "battery" then
    log:info("Sending battery status command")
    local packet =
      yale_protocol.buildOperationCommand(yale_protocol.Opcode.GET_STATUS, yale_protocol.StatusType.BATTERY)
    local encrypted = session:encrypt(packet)
    awaitingResponse = "status_battery"
    gattWrite(writeHandle, encrypted)
  end
end

--- Initiate a lock/unlock command - connect if needed, then execute
--- @param command string "lock", "unlock", or "status"
local function initiateCommand(command)
  log:info("Initiating command: %s", command)
  cancelPendingDisconnect()
  CancelTimer("PollCycle")
  -- A newer lock or unlock replaces a retry still waiting; a status read takes its command along
  local retrying = cancelReconnect()
  if command == "status" and retrying then
    command = retrying
  end
  -- The link is being set up until its last subscription is answered
  local settingUp = pendingConnect
    or pendingSubscribe ~= nil
    or (handshakeState ~= HANDSHAKE_STATE.IDLE and handshakeState ~= HANDSHAKE_STATE.COMPLETE)
  if settingUp and command == "status" and (pendingCommand == "lock" or pendingCommand == "unlock") then
    -- The queued command reads the status once it is done
    log:info("Status requested with %s queued, keeping it", pendingCommand)
    return
  end
  if closingOldLink then
    log:info("Old link still closing, command queued")
    if pendingCommand == "status" or command ~= "status" then
      pendingCommand = command
    end
    return
  end
  pendingCommand = command

  if handshakeState == HANDSHAKE_STATE.COMPLETE and session and session:isReady() and not pendingSubscribe then
    -- Already connected and authenticated, execute immediately
    executePendingCommand()
  elseif settingUp or handshakeState ~= HANDSHAKE_STATE.IDLE then
    -- A second CONNECT would make the parent fail the one in flight
    log:info("Connect in progress (state=%d), command queued", handshakeState)
  else
    -- Not connected, need to connect first
    requestConnection()
  end
end

--- Close the link from before a restart, then connect. The parent keeps it open,
--- but the lock ignores a new handshake on it and drops it only seconds later.
local function replaceOldLink()
  log:trace("replaceOldLink()")
  linkAbandoned = true
  doDisconnect()
  closingOldLink = true
  pendingCommand = "status"
  SetTimer("OldLinkClosed", OLD_LINK_CLOSE_MS, function()
    closingOldLink = false
    initiateCommand(pendingCommand or "status")
  end)
end

--- Queue a status poll after lock/unlock command
local function queueStatusPoll()
  SetTimer("StatusPoll", STATUS_POLL_DELAY_MS, function()
    if handshakeState == HANDSHAKE_STATE.COMPLETE then
      pendingCommand = "status"
      executePendingCommand()
    end
  end)
end

--- Queue a door status poll after lock status
local function queueDoorPoll()
  SetTimer("DoorPoll", STATUS_POLL_DELAY_MS, function()
    if handshakeState == HANDSHAKE_STATE.COMPLETE then
      pendingCommand = "door"
      executePendingCommand()
    end
  end)
end

--- Queue a battery poll after door status
local function queueBatteryPoll()
  SetTimer("BatteryPoll", STATUS_POLL_DELAY_MS, function()
    if handshakeState == HANDSHAKE_STATE.COMPLETE then
      pendingCommand = "battery"
      executePendingCommand()
    end
  end)
end

--------------------------------------------------------------------------------
-- Keepalive, Polling and Notifications
--------------------------------------------------------------------------------

--- Start keepalive timer for persistent connection.
--- Periodically polls lock status to keep the BLE connection alive
--- and detect state changes from unsolicited notifications.
local function startKeepalive()
  log:info("Persistent connection established - starting keepalive")
  updateStatus("Connected", true)
  CancelTimer("DisconnectDelay")
  SetTimer("Keepalive", KEEPALIVE_INTERVAL_MS, function()
    if commandInFlight() then
      log:debug("Keepalive: a lock or unlock is in flight, its own status read follows")
      return
    end
    if handshakeState == HANDSHAKE_STATE.COMPLETE and session and session:isReady() then
      log:debug("Keepalive: polling lock status")
      pendingCommand = "status"
      executePendingCommand()
    else
      log:warn("Keepalive: session not ready, connection may have dropped")
    end
  end, true) -- repeat=true
end

--- Schedule next poll cycle (Poll mode only).
--- Sets a one-shot timer that connects, queries status, then disconnects.
--- @param connected boolean? Whether the cycle that just ended was healthy;
--- drives the Connected variable across the wait (defaults to false).
local function schedulePoll(connected)
  local interval = tointeger(Properties["Polling Interval"]) or 60
  log:info("Scheduling next poll in %d seconds", interval)
  updateStatus(string.format("Listening (next poll in %ds)", interval), connected == true)
  CancelTimer("PollCycle")
  SetTimer("PollCycle", interval * 1000, function()
    log:info("Poll timer fired - querying status")
    initiateCommand("status")
  end)
end

--- Called when the status chain completes (lock -> door -> battery done).
--- Replaces direct startKeepalive() calls — branches on connection mode.
local function onStatusChainComplete()
  log:debug("onStatusChainComplete() mode=%s", connectionMode)
  if connectionMode == CONNECTION_MODE.PERSISTENT then
    startKeepalive()
  else
    -- Poll mode: disconnect immediately after query. This is the only healthy
    -- terminus, so it alone marks the coming disconnect as expected.
    expectedDisconnect = true
    sendCleanDisconnect()
  end
end

--- Ask for the lock's next advertisement even if it repeats the last one, which
--- the coordinator otherwise holds back. Not REFRESH_STATE: a direct proxy
--- answers that by opening a connection.
local function requestAdvertisement()
  log:trace("requestAdvertisement()")
  SendToProxy(ESPHOME_BINDING, "REFRESH_ADVERTISEMENT", {}, "NOTIFY")
end

--- Transition to a new connection mode. Cancels all timers, disconnects if connected,
--- resets toggle tracking, and sets the new mode.
--- @param newMode string One of CONNECTION_MODE values
local function setConnectionMode(newMode)
  log:info("Setting connection mode: %s -> %s", connectionMode, newMode)

  -- Cancel all mode-related timers
  CancelTimer("Keepalive")
  cancelReconnect()
  CancelTimer("PollCycle")
  CancelTimer("DisconnectDelay")

  -- Disconnect if connected
  if handshakeState ~= HANDSHAKE_STATE.IDLE then
    doDisconnect()
  end

  -- Reset state
  reconnectAttempts = 0
  initialStatusTriggered = false
  expectedDisconnect = false

  -- Set new mode
  connectionMode = newMode

  -- Show/hide Polling Interval property
  if newMode == CONNECTION_MODE.POLL then
    C4:SetPropertyAttribs("Polling Interval", constants.SHOW_PROPERTY)
  else
    C4:SetPropertyAttribs("Polling Interval", constants.HIDE_PROPERTY)
  end

  updateStatus("Listening", false)
  requestAdvertisement()
end

--- Subscribe to GATT notifications on a handle
--- @param handle integer GATT characteristic handle
local function subscribeNotifications(handle)
  log:debug("Subscribing to GATT notifications on handle %s", handle)
  SendToProxy(ESPHOME_BINDING, "GATT_NOTIFY", {
    handle = tostring(handle),
    enable = "true",
  }, "NOTIFY")
end

--- Subscribe under the setup timeout: the connect timeout is cancelled and
--- nothing else is armed until the answer comes.
--- @param handle integer GATT characteristic handle
local function subscribeUnderTimeout(handle)
  subscribeNotifications(handle)
  pendingSubscribe = handle
  SetTimer("SubscribeTimeout", SUBSCRIBE_TIMEOUT_MS, function()
    log:warn("No answer to the subscription on handle %d after %dms", handle, SUBSCRIBE_TIMEOUT_MS)
    abandonAttempt("Error: Notification subscription timeout")
  end)
end

--------------------------------------------------------------------------------
-- Value Helpers
--------------------------------------------------------------------------------

local function updateLastSeen()
  values:update("Last Seen", tostring(os.date("%Y-%m-%d %H:%M:%S")))
end

--- @param rssi string|number RSSI value
local function updateRSSI(rssi)
  local rssiNum = tonumber(rssi) or -999
  if rssiNum > -999 then
    values:update("RSSI", rssiNum, nil, nil, " dBm")
  end
end

--------------------------------------------------------------------------------
-- Offline Key Validation
--------------------------------------------------------------------------------

--- Get the offline key as a 16-byte binary string
--- @return string|nil key 16-byte key or nil if not configured
local function getOfflineKey()
  local hex = Properties["Offline Key"]
  if type(hex) ~= "string" or #hex ~= 32 then
    return nil
  end
  -- Validate hex characters
  if not hex:match("^%x+$") then
    return nil
  end
  return (C4:Decode(hex, "HEX"))
end

--- Get the key slot index
--- @return integer keySlot Key slot (default 1)
local function getKeySlot()
  return tointeger(Properties["Key Slot"]) or 1
end

--- Check if authentication is configured
--- @return boolean configured True if offline key is set
local function isAuthConfigured()
  return getOfflineKey() ~= nil
end

--- Start with a key or slot that was just set: the lock's next advertisement
--- connects, also when polling had stopped for want of a key or the reconnects
--- had run out.
local function onKeySet()
  log:trace("onKeySet()")
  if not isAuthConfigured() then
    return
  end
  local driverStatus = Properties["Driver Status"]
  if driverStatus == "Error: Offline key required" or driverStatus == "Listening (reconnect failed)" then
    initialStatusTriggered = false
    updateStatus("Listening", false)
  end
  requestAdvertisement()
end

--- Schedule reconnect or poll after a connection/handshake failure.
--- Centralizes recovery logic used by DISCONNECTED, CONNECTION_FAILED, the connect timeout, and handshake errors.
--- @param status string Driver status message to display
--- @param savedCommand string|nil Command to retry on reconnect (e.g. "lock", "unlock", "status")
scheduleRecovery = function(status, savedCommand)
  if connectionMode == CONNECTION_MODE.PERSISTENT then
    if not isAuthConfigured() then
      updateStatus("Listening", false)
      return
    end
    reconnectAttempts = reconnectAttempts + 1
    if reconnectAttempts > MAX_RECONNECT_ATTEMPTS then
      log:warn("Max reconnect attempts (%d) reached: %s", MAX_RECONNECT_ATTEMPTS, status)
      updateStatus("Listening (reconnect failed)", false)
      tellOnline(false)
      reconnectAttempts = 0
      gaveUpAt = os.time()
      -- A second over, so the advertisement it brings can't come too soon for the round
      SetTimer("ReconnectRound", (RECONNECT_ROUND_S + 1) * 1000, requestAdvertisement)
      return
    end
    local delay = BASE_RECONNECT_MS * (2 ^ (reconnectAttempts - 1))
    log:info("Retrying in %ds (attempt %d/%d): %s", delay / 1000, reconnectAttempts, MAX_RECONNECT_ATTEMPTS, status)
    updateStatus(string.format("Reconnecting (%d/%d)", reconnectAttempts, MAX_RECONNECT_ATTEMPTS), false)
    local retryCommand = savedCommand or "status"
    reconnectCommand = (retryCommand == "lock" or retryCommand == "unlock") and retryCommand or nil
    SetTimer("Reconnect", delay, function()
      initiateCommand(retryCommand)
    end)
  elseif connectionMode == CONNECTION_MODE.POLL then
    -- Every cycle fails without a key, so polling waits for one to be entered
    if not isAuthConfigured() then
      CancelTimer("PollCycle")
      updateStatus("Error: Offline key required", false)
      return
    end
    -- Only failures land here; healthy cycles bypass this path via
    -- expectedDisconnect in RFP.DISCONNECTED. The failure text is superseded
    -- by the schedule text in the same tick — Connected = false carries the
    -- signal.
    schedulePoll()
  else
    updateStatus(status, false)
  end
end

--------------------------------------------------------------------------------
-- Lock Status Updates
--------------------------------------------------------------------------------

--- Update the lock status and tell the proxy: a status it does not show yet
--- initializes it, which writes no history; after that, only a change is told
--- @param status string C4 lock status ("locked", "unlocked", "fault")
local function updateLockStatus(status)
  currentLockStatus = status
  UpdateProperty("Lock Status", status)
  if toldStatus == nil then
    if SHOWN[status] then
      toldStatus = status
      SendToProxy(PROXY_BINDING, "LOCK_STATUS_INITIALIZE", { LOCK_STATUS = status }, "NOTIFY")
    end
  elseif status ~= toldStatus then
    log:info("Lock status: %s", status)
    toldStatus = status
    SendToProxy(PROXY_BINDING, "LOCK_STATUS_CHANGED", { LOCK_STATUS = status }, "NOTIFY")
  end
end

--- At late init, take what the proxy shows as told. A proxy that shows no status
--- is initialized with the status kept.
local function initLockStatus()
  local ok, shown = pcall(function()
    return C4:GetDeviceVariable(C4:GetProxyDevices(), PROXY_STATUS_VARIABLE)
  end)
  if ok and SHOWN[shown] then
    toldStatus = shown
  elseif SHOWN[currentLockStatus] then
    toldStatus = currentLockStatus
    SendToProxy(PROXY_BINDING, "LOCK_STATUS_INITIALIZE", { LOCK_STATUS = currentLockStatus }, "NOTIFY")
  end
end

local doorTold = StateTell:new("DoorStates")

--- Register a bind-time seeder on the door contact binding that tells a newly
--- bound consumer the last known door status, silently. No-op if the binding is gone.
local function registerDoorContactSeeder()
  local binding = bindings:getDynamicBinding(BINDINGS_NAMESPACE, "door")
  if not binding then
    return
  end
  OBC[binding.bindingId] = function(idBinding, _strClass, bIsBound, _otherDeviceId, _otherBindingId)
    log:trace("OBC[%s](%s, %s)", binding.bindingId, idBinding, bIsBound)
    if not bIsBound then
      return
    end
    local doorStatus = Select(values:getValue("Door Status"), "value")
    if not IsEmpty(doorStatus) then
      SendToProxy(binding.bindingId, "STATE_" .. doorStatus, {}, "NOTIFY")
    end
  end
end

--- Enable or disable DoorSense contact sensor based on detection.
--- When DoorSense is configured on the lock, creates a dynamic CONTACT_SENSOR binding
--- and shows the Door Status property. When not configured, removes the binding and hides it,
--- unless something is connected to the binding: removing it would disconnect that for good.
--- @param configured boolean Whether DoorSense is configured
local function setDoorSenseConfigured(configured)
  if doorSenseConfigured == configured then
    return
  end
  local door = bindings:getDynamicBinding(BINDINGS_NAMESPACE, "door")
  if not configured and door and not IsEmpty(C4:GetBoundConsumerDevices(C4:GetDeviceID(), door.bindingId)) then
    log:debug("DoorSense not reported - keeping the Door connection, which is in use")
    return
  end
  doorSenseConfigured = configured

  if configured then
    log:info("DoorSense detected - creating contact sensor binding")
    bindings:getOrAddDynamicBinding(BINDINGS_NAMESPACE, "door", "PROXY", true, "Door", "CONTACT_SENSOR")
    registerDoorContactSeeder()
    C4:SetPropertyAttribs("Door Status", constants.SHOW_PROPERTY)
  else
    log:info("DoorSense not configured - removing contact sensor binding")
    bindings:deleteBinding(BINDINGS_NAMESPACE, "door")
    -- The binding is gone, so a recreated one starts with nothing told.
    doorTold:reset()
    UpdateProperty("Door Status", "")
    C4:SetPropertyAttribs("Door Status", constants.HIDE_PROPERTY)
  end
end

--- Update the door status and tell the dynamic contact sensor binding.
--- @param doorStatus string "CLOSED" or "OPENED"
local function updateDoorStatus(doorStatus)
  setDoorSenseConfigured(true)

  if Select(values:getValue("Door Status"), "value") ~= doorStatus then
    log:info("Door status: %s", doorStatus)
  end
  values:update("Door Status", doorStatus)

  local binding = bindings:getDynamicBinding(BINDINGS_NAMESPACE, "door")
  if binding then
    doorTold:tell("door", binding.bindingId, doorStatus)
  end
end

--- Update battery percentage
--- @param percentage integer Battery percentage (0-100)
local function updateBattery(percentage)
  log:info("Battery: %d%%", percentage)
  values:update("Battery", percentage, "NUMBER", nil, " %")
end

--------------------------------------------------------------------------------
-- Yale Cloud API Key Fetching
--------------------------------------------------------------------------------

--- Request headers for the August API, signed in with `token` if given.
--- @param token? string Access token
--- @return table<string, string> headers
local function cloudHeaders(token)
  local headers = { ["x-august-api-key"] = AUGUST_API.API_KEY }
  for k, v in pairs(AUGUST_API.HEADERS) do
    headers[k] = v
  end
  headers["x-august-access-token"] = token
  return headers
end

--- The access token a response carries, new or renewed.
--- @param response HTTPResponse
--- @return string|nil token
local function responseToken(response)
  local token = Select(response, "headers", "x-august-access-token")
    or Select(response, "headers", "X-August-Access-Token")
  if IsEmpty(token) then
    return nil
  end
  return token
end

--- A response body as a table.
--- @param response HTTPResponse
--- @return table|nil body
local function responseBody(response)
  local body = Select(response, "body")
  if type(body) == "string" then
    local ok, decoded = pcall(JSON.decode, JSON, body)
    body = ok and decoded or nil
  end
  if type(body) ~= "table" then
    return nil
  end
  return body
end

--- A failed request or a rejection as text.
--- @param err HTTPErrorResponse|string|nil
--- @return string text
local function errorText(err)
  if type(err) == "table" then
    return tostring(err.error or "Request failed")
  end
  return tostring(err)
end

--- When an access token expires, from its JWT "exp" claim.
--- @param token string Access token
--- @return number|nil expiresAt Unix time, or nil if the token does not say
local function tokenExpiry(token)
  local payload = type(token) == "string" and token:match("^[^.]+%.([^.]+)%.") or nil
  if not payload then
    return nil
  end
  payload = payload:gsub("%-", "+"):gsub("_", "/")
  payload = payload .. string.rep("=", (4 - #payload % 4) % 4)
  local ok, claims = pcall(function()
    return JSON:decode(C4:Base64Decode(payload))
  end)
  return ok and type(claims) == "table" and tonumber(claims.exp) or nil
end

--- The kept cloud session's access token.
--- @return string|nil token
local function cloudToken()
  local token = persist:get(CLOUD_TOKEN_KEY, nil, true)
  if IsEmpty(token) then
    return nil
  end
  return token
end

--- Forget the kept cloud session.
local function clearCloudSession()
  persist:delete(CLOUD_TOKEN_KEY)
  persist:delete(CLOUD_LOCK_ID_KEY)
  CancelTimer("KeyCheck")
end

--- This lock's ID: the one whose MAC matches, else the account's only lock.
--- Several locks and no match is an error; another lock's key fails every connect.
--- @param locks table<string, table> The account's locks by ID
--- @return string|nil lockId
--- @return string|nil err
local function matchLock(locks)
  local mac = Properties["MAC Address"]
  local ourMac = nil
  if not IsEmpty(mac) and mac ~= "Unknown" then
    ourMac = mac:upper():gsub("[:-]", "")
  end

  local ids = {}
  for lockId, info in pairs(locks) do
    if type(info) == "table" then
      table.insert(ids, lockId)
      local lockMac = tostring(Select(info, "macAddress") or ""):upper():gsub("[:-]", "")
      if ourMac and lockMac == ourMac then
        return lockId
      end
    end
  end

  if #ids == 1 then
    return ids[1]
  elseif #ids == 0 then
    return nil, "No locks found in account"
  elseif ourMac then
    return nil, "No lock in this account has MAC " .. mac
  end
  return nil, "Several locks in this account - connect to this one once so its MAC is known"
end

--- The offline key loaded on the lock, from the lock's cloud detail.
--- @param lockInfo table|nil The lock's detail
--- @return table|nil keys { offlineKey: string, keySlot: string }
--- @return string|nil err
local function loadedKey(lockInfo)
  if type(lockInfo) ~= "table" then
    return nil, "Invalid lock info response"
  end
  local offlineKeys = Select(lockInfo, "OfflineKeys") or {}
  local loaded = Select(offlineKeys, "loaded", 1)
  if not IsEmpty(Select(loaded, "key")) then
    return { offlineKey = loaded.key, keySlot = tostring(loaded.slot or 1) }
  end
  if type(Select(offlineKeys, "created", 1)) == "table" then
    return nil,
      "Offline key is provisioned but not yet loaded on the lock. Operate the lock once from the Yale app, then retry."
  end
  return nil, "No offline key found for this lock"
end

--- @class YaleKeys
--- @field offlineKey string The offline key, as hex.
--- @field keySlot string The key slot.

--- Set the Offline Key and Key Slot properties.
--- @param keys YaleKeys
--- @return boolean changed Whether either differed from what was set
local function applyKeys(keys)
  local changed = keys.offlineKey:lower() ~= tostring(Properties["Offline Key"] or ""):lower()
    or keys.keySlot ~= tostring(getKeySlot())
  UpdateProperty("Offline Key", keys.offlineKey)
  UpdateProperty("Key Slot", keys.keySlot)
  if changed then
    onKeySet()
  end
  return changed
end

--- Read this lock's offline key from the cloud and set it, renewing the token
--- near expiry. A token the cloud turns down ends the session.
--- @param reason string Why the check runs, for the log
--- @return Deferred<boolean, string> changed Whether the key or slot changed
local function checkCloudKey(reason)
  local token = cloudToken()
  if not token then
    return reject("Not signed in to the Yale cloud")
  end
  log:info("Checking the Yale cloud for the lock's offline key (%s)", reason)
  lastKeyCheckAt = os.time()
  local headers = cloudHeaders(token)

  local function keepToken(response)
    local renewed = responseToken(response)
    if renewed and renewed ~= headers["x-august-access-token"] then
      headers["x-august-access-token"] = renewed
      persist:set(CLOUD_TOKEN_KEY, renewed, true)
      log:debug("Yale cloud session token renewed")
    end
    return response
  end

  local expiresAt = tokenExpiry(token)
  local renewal = resolve()
  if not expiresAt or expiresAt - os.time() < TOKEN_RENEWAL_WINDOW_S then
    renewal = http:get(AUGUST_API.BASE_URL .. "/users/houses/mine", headers):next(keepToken)
  end

  return renewal
    :next(function()
      local lockId = persist:get(CLOUD_LOCK_ID_KEY)
      if not IsEmpty(lockId) then
        return lockId
      end
      return http:get(AUGUST_API.BASE_URL .. "/users/locks/mine", headers):next(function(response)
        keepToken(response)
        local id, err = matchLock(responseBody(response) or {})
        if not id then
          return reject(err)
        end
        persist:set(CLOUD_LOCK_ID_KEY, id)
        return id
      end)
    end)
    :next(function(lockId)
      return http:get(AUGUST_API.BASE_URL .. "/locks/" .. lockId, headers)
    end)
    :next(function(response)
      keepToken(response)
      local keys, err = loadedKey(responseBody(response))
      if not keys then
        return reject(err)
      end
      return applyKeys(keys)
    end)
    :next(nil, function(err)
      local code = tointeger(Select(err, "code"))
      if code == 401 or code == 403 then
        log:warn("The Yale cloud no longer accepts the kept session")
        clearCloudSession()
        return reject(STATUS_SIGN_IN_EXPIRED)
      end
      -- A lock taken out of the account: find it again next time
      if code == 404 then
        persist:delete(CLOUD_LOCK_ID_KEY)
      end
      return reject(errorText(err))
    end)
end

--- Defined below runKeyCheck, which re-arms it.
local scheduleKeyCheck

--- Show that the lock rejects the key, keeping the status it replaces.
--- @param status string
local function showKeyRejected(status)
  if statusBeforeRejection == nil then
    statusBeforeRejection = Properties["Yale Cloud Status"] or ""
  end
  UpdateProperty("Yale Cloud Status", status)
end

--- Check the cloud for the key, show the result and arm the next check. A
--- changed key connects at once rather than at the next poll or retry.
--- @param reason string Why the check runs, for the log
--- @param retryCommand? string A lock or unlock the rejected key held up
--- @return Deferred
local function runKeyCheck(reason, retryCommand)
  return checkCloudKey(reason)
    :next(function(changed)
      if changed then
        log:info("The lock's offline key changed in the Yale cloud - updated")
        statusBeforeRejection = nil
        keyRejections = 0
        UpdateProperty("Yale Cloud Status", "Keys updated " .. os.date("%Y-%m-%d %H:%M"))
        reconnectAttempts = 0
        if handshakeState == HANDSHAKE_STATE.IDLE then
          initiateCommand(retryCommand or "status")
        end
      elseif keyRejections >= KEY_REJECTIONS_TO_REPORT then
        showKeyRejected(STATUS_KEY_REJECTED)
      else
        UpdateProperty("Yale Cloud Status", "Keys checked " .. os.date("%Y-%m-%d %H:%M"))
      end
    end, function(err)
      log:warn("Yale cloud key check failed: %s", err)
      UpdateProperty("Yale Cloud Status", err == STATUS_SIGN_IN_EXPIRED and err or ("Error: " .. tostring(err)))
    end)
    :next(function()
      scheduleKeyCheck()
    end)
end

--- Arm the next key check while a cloud session is kept.
--- @param delayMs? number Delay before the check (default: a day)
scheduleKeyCheck = function(delayMs)
  if not cloudToken() then
    CancelTimer("KeyCheck")
    return
  end
  SetTimer("KeyCheck", delayMs or KEY_CHECK_INTERVAL_MS, function()
    runKeyCheck("daily check")
  end)
end

--- The lock turned the key down: check the cloud now, and once it has happened
--- several times in a row say so.
--- @param command? string The command the rejected connect was for
local function onKeyRejected(command)
  keyRejections = keyRejections + 1
  log:warn("The lock rejected the offline key for slot %d (%d in a row)", getKeySlot(), keyRejections)
  local signedIn = cloudToken() ~= nil
  if signedIn and not (lastKeyCheckAt and os.time() - lastKeyCheckAt < KEY_REJECTED_CHECK_SPACING_S) then
    if command ~= "lock" and command ~= "unlock" then
      command = nil
    end
    runKeyCheck("the lock rejected the key", command)
  elseif keyRejections >= KEY_REJECTIONS_TO_REPORT then
    showKeyRejected(signedIn and STATUS_KEY_REJECTED or STATUS_KEY_REJECTED_SIGNED_OUT)
  end
end

--- The lock took the key: put back the status a rejection replaced.
local function onKeyAccepted()
  keyRejections = 0
  if statusBeforeRejection ~= nil then
    UpdateProperty("Yale Cloud Status", statusBeforeRejection)
    statusBeforeRejection = nil
  end
end

--- Request a verification code from the August API.
--- @return Deferred deferred Resolves on success, rejects with error string on failure
local function requestVerificationCode()
  log:trace("requestVerificationCode()")
  local email = Properties["Yale Email"]
  local password = Properties["Yale Password"]

  if IsEmpty(email) then
    return reject("Email required")
  end
  if IsEmpty(password) then
    return reject("Password required")
  end

  UpdateProperty("Yale Cloud Status", "Creating session...")

  local sessionData = JSON:encode({
    identifier = "email:" .. email,
    installId = "C4-" .. tostring(C4:GetDeviceID()),
    password = password,
  })

  return http
    :post(AUGUST_API.BASE_URL .. "/session", sessionData, cloudHeaders())
    :next(function(response)
      local token = responseToken(response)
      if not token then
        return reject("No access token in session response")
      end
      augustSessionToken = token
      log:info("August session created")

      UpdateProperty("Yale Cloud Status", "Sending verification code...")
      return http:post(AUGUST_API.BASE_URL .. "/validation/email", JSON:encode({ value = email }), cloudHeaders(token))
    end)
    :next(function()
      log:info("Verification code sent to %s", Properties["Yale Email"])
      return true
    end, function(err)
      return reject(errorText(err))
    end)
end

--- Verify the code, fetch the offline key and keep the validated session.
--- @param code string The verification code from the action param
--- @return Deferred deferred Resolves with { offlineKey, keySlot } on success, rejects with error string on failure
local function verifyAndFetchKeys(code)
  log:trace("verifyAndFetchKeys()")
  if IsEmpty(augustSessionToken) then
    return reject("Request verification code first")
  end
  if IsEmpty(code) then
    return reject("Verification code required")
  end

  UpdateProperty("Yale Cloud Status", "Verifying code...")
  local headers = cloudHeaders(augustSessionToken)
  local lockId

  return http
    :post(
      AUGUST_API.BASE_URL .. "/validate/email",
      JSON:encode({ code = code, email = Properties["Yale Email"] }),
      headers
    )
    :next(function(response)
      headers["x-august-access-token"] = responseToken(response) or headers["x-august-access-token"]
      UpdateProperty("Yale Cloud Status", "Fetching locks...")
      return http:get(AUGUST_API.BASE_URL .. "/users/locks/mine", headers)
    end)
    :next(function(response)
      local id, err = matchLock(responseBody(response) or {})
      if not id then
        return reject(err)
      end
      lockId = id
      UpdateProperty("Yale Cloud Status", "Fetching key for lock " .. id .. "...")
      return http:get(AUGUST_API.BASE_URL .. "/locks/" .. id, headers)
    end)
    :next(function(response)
      local keys, err = loadedKey(responseBody(response))
      if not keys then
        return reject(err)
      end
      persist:set(CLOUD_TOKEN_KEY, responseToken(response) or headers["x-august-access-token"], true)
      persist:set(CLOUD_LOCK_ID_KEY, lockId)
      augustSessionToken = nil
      return keys
    end, function(err)
      return reject(errorText(err))
    end)
end

--------------------------------------------------------------------------------
-- Handshake State Machine
--------------------------------------------------------------------------------

--- Generate 16 random bytes
--- @return string randomBytes 16 random bytes
local function generateRandomBytes()
  local bytes = {}
  for i = 1, 16 do
    bytes[i] = string.char(math.random(0, 255))
  end
  return table.concat(bytes)
end

--- Start the Yale BLE handshake
local function startHandshake()
  log:info("Starting Yale BLE handshake")
  expectedDisconnect = false

  local offlineKey = getOfflineKey()
  if not offlineKey then
    log:error("Cannot start handshake: offline key not configured")
    updateStatus("Error: Offline key required", false)
    requestDisconnect()
    return
  end

  -- Initialize sessions
  secureSession = yale_protocol.SecureSession:new(offlineKey)
  session = yale_protocol.Session:new()

  -- Step 1: Generate 16 random bytes
  handshakeKeys = generateRandomBytes()

  -- Step 2: Build SEC_LOCK_TO_MOBILE_KEY_EXCHANGE command
  local cmd = yale_protocol.buildSecureCommand(yale_protocol.Opcode.SEC_LOCK_TO_MOBILE_KEY_EXCHANGE, getKeySlot())

  -- Copy first 8 bytes of handshakeKeys to offset 0x04 (bytes 5-12)
  local cmdBytes = {}
  for i = 1, 18 do
    cmdBytes[i] = string.byte(cmd, i)
  end
  for i = 1, 8 do
    cmdBytes[4 + i] = string.byte(handshakeKeys, i)
  end

  -- Recompute security checksum (LE u32 sum method)
  yale_protocol.writeSecurityChecksum(cmdBytes)

  local chars = {}
  for i = 1, 18 do
    chars[i] = string.char(cmdBytes[i])
  end
  local packet = table.concat(chars)

  -- Encrypt with secure session (ECB). The packet carries half of the session key, so only the
  -- encrypted form is logged.
  local encrypted = secureSession:encrypt(packet)

  log:info("Handshake encrypted: %s", C4:Encode(encrypted, "HEX"))

  -- Send on secure write characteristic
  local _, _, secureWriteHandle = getHandles()
  if not secureWriteHandle then
    log:error("Secure write handle not available")
    requestDisconnect()
    return
  end

  log:info("Sending KEY_EXCHANGE to handle %d (%d bytes)", secureWriteHandle, #encrypted)
  handshakeState = HANDSHAKE_STATE.AWAITING_KEY_EXCHANGE_RESPONSE
  gattWrite(secureWriteHandle, encrypted)

  -- Timeout if lock doesn't respond to handshake
  SetTimer("HandshakeTimeout", HANDSHAKE_TIMEOUT_MS, function()
    if handshakeState ~= HANDSHAKE_STATE.IDLE and handshakeState ~= HANDSHAKE_STATE.COMPLETE then
      log:warn("Handshake timeout - no response after %dms", HANDSHAKE_TIMEOUT_MS)
      abandonAttempt("Error: Handshake timeout")
    end
  end)
end

--- Handle handshake key exchange response
--- @param data string 18-byte response from secure read
local function handleKeyExchangeResponse(data)
  log:info("Received key exchange response")

  if not secureSession or not handshakeKeys then
    log:error("Handshake state lost")
    requestDisconnect()
    return
  end

  -- Decrypt the response
  local decrypted = secureSession:decrypt(data)
  local opcode = string.byte(decrypted, 1)

  if opcode ~= yale_protocol.Opcode.SEC_MOBILE_TO_LOCK_KEY_EXCHANGE_RESP then
    log:error(
      "Unexpected handshake response opcode: 0x%02X (expected 0x%02X)",
      opcode,
      yale_protocol.Opcode.SEC_MOBILE_TO_LOCK_KEY_EXCHANGE_RESP
    )
    local command = pendingCommand
    abandonAttempt("Error: Key rejected")
    onKeyRejected(command)
    return
  end

  -- Extract lock's 8 bytes from offset 0x04 (bytes 5-12)
  local lockBytes = decrypted:sub(5, 12)

  -- Derive session key: handshakeKeys[1:8] || lockBytes[1:8]
  local sessionKey = handshakeKeys:sub(1, 8) .. lockBytes:sub(1, 8)

  -- Re-key both sessions
  secureSession:setKey(sessionKey)
  session:setKey(sessionKey)

  -- Step 6: Send SEC_INITIALIZATION_COMMAND
  local cmd = yale_protocol.buildSecureCommand(yale_protocol.Opcode.SEC_INITIALIZATION_COMMAND, getKeySlot())

  -- Copy handshakeKeys[9:16] to offset 0x04 (bytes 5-12)
  local cmdBytes = {}
  for i = 1, 18 do
    cmdBytes[i] = string.byte(cmd, i)
  end
  for i = 1, 8 do
    cmdBytes[4 + i] = string.byte(handshakeKeys, 8 + i)
  end

  -- Recompute security checksum (LE u32 sum method)
  yale_protocol.writeSecurityChecksum(cmdBytes)

  local chars = {}
  for i = 1, 18 do
    chars[i] = string.char(cmdBytes[i])
  end
  local packet = table.concat(chars)

  -- Encrypt with secure session (now using session key)
  local encrypted = secureSession:encrypt(packet)

  local _, _, secureWriteHandle = getHandles()
  if not secureWriteHandle then
    log:error("Secure write handle not available")
    requestDisconnect()
    return
  end

  handshakeState = HANDSHAKE_STATE.AWAITING_INIT_RESPONSE
  gattWrite(secureWriteHandle, encrypted)
end

--- Handle handshake initialization response
--- @param data string 18-byte response from secure read
local function handleInitResponse(data)
  log:info("Received initialization response")

  if not secureSession then
    log:error("Handshake state lost")
    requestDisconnect()
    return
  end

  local decrypted = secureSession:decrypt(data)
  local opcode = string.byte(decrypted, 1)

  if opcode ~= yale_protocol.Opcode.SEC_INITIALIZATION_RESP then
    log:error(
      "Unexpected init response opcode: 0x%02X (expected 0x%02X)",
      opcode,
      yale_protocol.Opcode.SEC_INITIALIZATION_RESP
    )
    local command = pendingCommand
    abandonAttempt("Error: Key rejected")
    onKeyRejected(command)
    return
  end

  log:info("Handshake complete - session established")
  CancelTimer("HandshakeTimeout")
  handshakeState = HANDSHAKE_STATE.COMPLETE
  reconnectAttempts = 0
  onKeyAccepted()
  updateStatus("Connected", true)
  tellOnline(true)

  -- Per yalexs-ble: subscribe regular read AFTER handshake completes
  local _, readHandle = getHandles()
  if readHandle and not regularReadSubscribed then
    subscribeUnderTimeout(readHandle)
  else
    -- Already subscribed (shouldn't happen in normal flow)
    executePendingCommand()
  end
end

--------------------------------------------------------------------------------
-- Response Handling
--------------------------------------------------------------------------------

--- Handle a command response from the regular read characteristic.
--- This is called for ALL notifications on the regular read handle (not just
--- solicited ones) because we must always decrypt to keep the CBC IV chain in sync.
--- @param data string 18-byte encrypted response
local function handleCommandResponse(data)
  if not session or not session:isReady() then
    log:error("Session not ready for response decryption")
    return
  end

  -- Always decrypt to keep CBC IV chain in sync
  local decrypted = session:decrypt(data)
  log:info("Decrypted response hex: %s", C4:Encode(decrypted, "HEX"))

  -- Validate simple checksum on decrypted response
  local expectedChecksum = yale_protocol.simpleChecksum(decrypted)
  local actualChecksum = string.byte(decrypted, 4)
  if expectedChecksum ~= actualChecksum then
    log:warn("Response checksum mismatch: expected=0x%02X, got=0x%02X", expectedChecksum, actualChecksum)
  end

  local response = yale_protocol.parseResponse(decrypted)

  if not response then
    log:warn("Failed to parse response (decryption kept IV in sync)")
    return
  end

  log:debug("Response: flag=0x%02X, opcode=0x%02X", response.flag, response.opcode)

  -- Determine if this response matches what we're awaiting.
  -- Only consume awaitingResponse when the response type matches,
  -- so unsolicited notifications don't steal the solicited flag.
  local wasSolicited = false
  if awaitingResponse then
    if response.flag == 0xAA and (awaitingResponse == "lock" or awaitingResponse == "unlock") then
      wasSolicited = true
      awaitingResponse = nil
    elseif response.flag == 0xBB and response.opcode == yale_protocol.Opcode.GET_STATUS then
      if awaitingResponse == "status_lock" and response.statusType == yale_protocol.StatusType.LOCK_ONLY then
        wasSolicited = true
        awaitingResponse = nil
      elseif awaitingResponse == "status_door" and response.statusType == yale_protocol.StatusType.DOOR_ONLY then
        wasSolicited = true
        awaitingResponse = nil
      elseif awaitingResponse == "status_battery" and response.statusType == yale_protocol.StatusType.BATTERY then
        wasSolicited = true
        awaitingResponse = nil
      end
    end
  end

  log:debug("Response is %s", wasSolicited and "solicited" or "unsolicited")

  -- Status response
  if response.flag == 0xBB then
    if response.operationResult then
      if response.operationResult ~= 0 then
        log:warn("Lock operation 0x%02X failed with result 0x%02X", response.opcode, response.operationResult)
        updateLockStatus("fault")
      end
      updateLastSeen()
      if awaitingMotor then
        awaitingMotor = false
        queueStatusPoll()
      end
      return
    end

    if response.lockStatus then
      local c4Status = yale_protocol.toC4LockStatus(response.lockStatus)
      local statusStr = yale_protocol.parseLockStatus(response.lockStatus)
      log:info("Lock status: %s (0x%02X) -> C4: %s", statusStr, response.lockStatus, c4Status)
      updateLockStatus(c4Status)
    end

    if response.doorStatus then
      local doorStr = yale_protocol.parseDoorStatus(response.doorStatus)
      if doorStr ~= "UNKNOWN" then
        updateDoorStatus(doorStr)
      else
        setDoorSenseConfigured(false)
      end
    end

    if response.batteryMillivolts then
      local battery = yale_protocol.parseBattery(response.batteryMillivolts)
      if battery > 0 then
        updateBattery(battery)
      end
    end

    updateLastSeen()

    -- Only drive the command state machine for solicited responses
    if wasSolicited then
      if response.opcode == yale_protocol.Opcode.GET_STATUS then
        if response.statusType == yale_protocol.StatusType.LOCK_ONLY then
          queueDoorPoll()
        elseif response.statusType == yale_protocol.StatusType.DOOR_ONLY then
          queueBatteryPoll()
        else
          -- Status chain complete (battery done)
          onStatusChainComplete()
        end
      else
        onStatusChainComplete()
      end
    end
    return
  end

  -- Acknowledgment response (lock/unlock completed)
  if response.flag == 0xAA then
    -- ACK means command succeeded: infer status from opcode
    if response.opcode == yale_protocol.Opcode.LOCK then
      updateLockStatus("locked")
    elseif response.opcode == yale_protocol.Opcode.UNLOCK then
      updateLockStatus("unlocked")
    end
    updateLastSeen()

    -- The result frame queues the status read; the jam check below covers a
    -- lock that sends none
    if wasSolicited then
      awaitingMotor = true
      -- Re-query lock status after 10s to catch late-reported jams
      SetTimer("JamCheck", JAM_CHECK_DELAY_MS, function()
        -- Its own read follows, so a lock that sent no result frame no longer holds the keepalive off
        awaitingMotor = false
        if handshakeState == HANDSHAKE_STATE.COMPLETE then
          log:debug("Jam check: re-querying lock status")
          pendingCommand = "status"
          executePendingCommand()
        elseif connectionMode == CONNECTION_MODE.POLL then
          log:debug("Jam check: connecting to query status")
          initiateCommand("status")
        end
      end)
    end
    return
  end

  -- Unknown response — just log it, don't disconnect
  log:debug("Unknown response flag: 0x%02X (CBC IV chain kept in sync)", response.flag)
end

--------------------------------------------------------------------------------
-- Initialization
--------------------------------------------------------------------------------

function OnDriverInit()
  --#ifdef DRIVERCENTRAL
  drivercentral:startClient()
  --#else
  C4:AllowExecute(true)
  --#endif
  gInitialized = false
  math.randomseed(os.time() + C4:GetDeviceID())
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")

  -- Restore persisted state
  values:restoreValues()
  bindings:restoreBindings()
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end
  local wasConnected = Properties["Driver Status"] == "Connected"

  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true
  updateStatus("Disconnected", false)
  tellOnline(false)

  -- Restore lock status from persisted property
  local savedStatus = Properties["Lock Status"]
  if not IsEmpty(savedStatus) and savedStatus ~= "Unknown" then
    currentLockStatus = savedStatus
  end

  initLockStatus()

  -- Restore DoorSense state from persisted bindings
  local doorBinding = bindings:getDynamicBinding(BINDINGS_NAMESPACE, "door")
  if doorBinding then
    doorSenseConfigured = true
    registerDoorContactSeeder()
    C4:SetPropertyAttribs("Door Status", constants.SHOW_PROPERTY)
  else
    doorSenseConfigured = nil
    C4:SetPropertyAttribs("Door Status", constants.HIDE_PROPERTY)
  end

  scheduleKeyCheck(KEY_CHECK_STARTUP_DELAY_MS)

  requestAdvertisement()
  if wasConnected and isAuthConfigured() then
    replaceOldLink()
  end

  --#ifndef DRIVERCENTRAL
  mainDriverCatchup.schedule()
  --#endif
end

--#ifdef DRIVERCENTRAL
OnDriverLateInit = diagnostics:wrapLateInit(OnDriverLateInit)
--#endif

--------------------------------------------------------------------------------
-- Property Changed Handlers
--------------------------------------------------------------------------------

function OPC.Driver_Status(propertyValue)
  log:trace("OPC.Driver_Status('%s')", propertyValue)
  if not gInitialized then
    UpdateProperty("Driver Status", "Initializing", false)
  end
end

function OPC.Driver_Version(propertyValue)
  log:trace("OPC.Driver_Version('%s')", propertyValue)
  C4:UpdateProperty("Driver Version", C4:GetDriverConfigInfo("version"))
end

--#ifdef DRIVERCENTRAL
function OPC.Automatic_Updates(propertyValue)
  log:trace("OPC.Automatic_Updates('%s')", propertyValue)
  if gInitialized then
    updateSettings:share("Automatic Updates", propertyValue)
  end
end

--- An update setting changed on another item.
function EC.SET_UPDATE_SETTING(params)
  log:trace("EC.SET_UPDATE_SETTING(%s)", params)
  updateSettings:take(params)
end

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

function OPC.Log_Mode(propertyValue)
  log:trace("OPC.Log_Mode('%s')", propertyValue)
  log:setLogMode(propertyValue)
  CancelTimer("LogMode")
  if not log:isEnabled() then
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
end

function OPC.Connection_Mode(propertyValue)
  log:trace("OPC.Connection_Mode('%s')", propertyValue)
  if not gInitialized then
    -- On init, just set the variable without triggering transitions
    connectionMode = propertyValue or CONNECTION_MODE.POLL
    if connectionMode == CONNECTION_MODE.POLL then
      C4:SetPropertyAttribs("Polling Interval", constants.SHOW_PROPERTY)
    else
      C4:SetPropertyAttribs("Polling Interval", constants.HIDE_PROPERTY)
    end
    return
  end
  setConnectionMode(propertyValue or CONNECTION_MODE.POLL)
end

function OPC.Polling_Interval(propertyValue)
  log:trace("OPC.Polling_Interval('%s')", propertyValue)
  if not gInitialized then
    return
  end
  -- Reschedule poll timer if currently in Poll mode and idle, carrying the
  -- current Connected value so an interval edit cannot flap a healthy lock
  if connectionMode == CONNECTION_MODE.POLL and handshakeState == HANDSHAKE_STATE.IDLE then
    schedulePoll(Select(values:getValue("Connected"), "value") == true)
  end
end

OPC.suppressDebug["Offline Key"] = true
function OPC.Offline_Key(propertyValue)
  log:trace("OPC.Offline_Key('%s')", not IsEmpty(propertyValue) and "****" or "")
  keyRejections = 0
  if gInitialized then
    onKeySet()
  end
end

function OPC.Key_Slot(propertyValue)
  log:trace("OPC.Key_Slot('%s')", propertyValue)
  keyRejections = 0
  if gInitialized then
    onKeySet()
  end
end

function OPC.Yale_Email(propertyValue)
  log:trace("OPC.Yale_Email('%s')", propertyValue and "***" or "nil")
  -- The kept session belongs to the account that signed in
  if gInitialized and cloudToken() then
    log:info("Yale Email changed - signing out of the Yale cloud")
    clearCloudSession()
    UpdateProperty("Yale Cloud Status", "")
  end
end

OPC.suppressDebug["Yale Password"] = true
function OPC.Yale_Password(propertyValue)
  log:trace("OPC.Yale_Password('%s')", propertyValue and "***" or "nil")
end

--------------------------------------------------------------------------------
-- RFP Handlers - Lock Proxy (binding 5001)
--------------------------------------------------------------------------------

function RFP.LOCK(idBinding, strCommand)
  log:trace("RFP.LOCK(%s, %s)", idBinding, strCommand)
  if idBinding ~= PROXY_BINDING then
    return
  end
  commandRequestedAt = os.time()
  initiateCommand("lock")
end

function RFP.UNLOCK(idBinding, strCommand)
  log:trace("RFP.UNLOCK(%s, %s)", idBinding, strCommand)
  if idBinding ~= PROXY_BINDING then
    return
  end
  commandRequestedAt = os.time()
  initiateCommand("unlock")
end

function RFP.TOGGLE(idBinding, strCommand)
  log:trace("RFP.TOGGLE(%s, %s)", idBinding, strCommand)
  if idBinding ~= PROXY_BINDING then
    return
  end
  commandRequestedAt = os.time()
  if currentLockStatus == "locked" then
    initiateCommand("unlock")
  else
    initiateCommand("lock")
  end
end

--------------------------------------------------------------------------------
-- RFP Handlers - BLE Connection (binding 5002)
--------------------------------------------------------------------------------

--- Handle active GATT connection from parent driver
function RFP.CONNECTED(idBinding, strCommand, tParams, args)
  log:trace("RFP.CONNECTED(%s, %s, %s, %s)", idBinding, strCommand, tParams, args)
  if idBinding ~= ESPHOME_BINDING then
    return
  end

  local name = Select(tParams, "name")
  local mac = Select(tParams, "mac")
  local services = DeserializeSafe(Select(tParams, "services"))

  log:info("Connected to Yale lock: %s", mac or "unknown")
  CancelTimer("ConnectionTimeout")
  pendingConnect = false
  linkAbandoned = false

  if not IsEmpty(name) then
    values:update("Name", name, "STRING")
  end
  if mac then
    values:update("MAC Address", mac, "STRING")
  end

  if services then
    local writeHandle = findCharacteristicHandle(services, yale_protocol.UUID.SERVICE, yale_protocol.UUID.WRITE)
    local readHandle = findCharacteristicHandle(services, yale_protocol.UUID.SERVICE, yale_protocol.UUID.READ)
    local secureWriteHandle =
      findCharacteristicHandle(services, yale_protocol.UUID.SERVICE, yale_protocol.UUID.SECURE_WRITE)
    local secureReadHandle =
      findCharacteristicHandle(services, yale_protocol.UUID.SERVICE, yale_protocol.UUID.SECURE_READ)

    if writeHandle and readHandle and secureWriteHandle and secureReadHandle then
      log:info(
        "Found Yale handles: W=%d, R=%d, SW=%d, SR=%d",
        writeHandle,
        readHandle,
        secureWriteHandle,
        secureReadHandle
      )
      saveHandles(writeHandle, readHandle, secureWriteHandle, secureReadHandle)

      regularReadSubscribed = false

      -- Subscribe to notifications on secure read first, then regular read
      subscribeUnderTimeout(secureReadHandle)
    else
      log:error("Could not find all Yale GATT characteristics")
      -- Try cached handles
      local cW, cR, cSW, cSR = getHandles()
      if cW and cR and cSW and cSR then
        log:warn("Using cached handles as fallback")
        regularReadSubscribed = false
        subscribeUnderTimeout(cSR)
      else
        abandonAttempt("Error: Missing characteristics")
      end
    end
  else
    log:error("No services provided in CONNECTED message")
    abandonAttempt("Error: Missing services")
  end
end

--- Timestamp of last advertisement processing (for throttling)
--- @type number
local lastAdvProcessedAt = 0

--- Handle incoming BLE advertisement
function RFP.BLE_ADVERTISEMENT(idBinding, strCommand, tParams, args)
  if idBinding ~= ESPHOME_BINDING then
    return
  end

  -- Go online on first advertisement if still disconnected. A bind leaves
  -- "Waiting for data" with no timer armed, and nothing else moves it on if the
  -- parent's own connect to the new child fails.
  local driverStatus = Properties["Driver Status"]
  if driverStatus == "Waiting for data" then
    driverStatus = "Disconnected"
  end
  if driverStatus == "Disconnected" then
    updateStatus("Listening", false)
    tellOnline(true)
  end

  -- Mode-specific connection logic
  if connectionMode == CONNECTION_MODE.PERSISTENT then
    -- A lock heard after the reconnects ran out gets a fresh round, at most every RECONNECT_ROUND_S
    local freshRound = driverStatus == "Listening (reconnect failed)"
      and gaveUpAt ~= nil
      and os.time() - gaveUpAt >= RECONNECT_ROUND_S
    -- Auto-connect when idle and auth is configured
    if
      (driverStatus == "Disconnected" or driverStatus == "Listening" or freshRound)
      and handshakeState == HANDSHAKE_STATE.IDLE
      and not pendingCommand
      and not pendingSubscribe
      and isAuthConfigured()
    then
      log:info("Auto-connecting to Yale lock (Persistent mode)")
      initiateCommand("status")
      return
    end
  elseif connectionMode == CONNECTION_MODE.POLL then
    -- On first advertisement with auth configured, trigger initial status query
    -- which starts the poll scheduling cycle via the disconnect handler
    if
      not initialStatusTriggered
      and (driverStatus == "Disconnected" or driverStatus == "Listening")
      and handshakeState == HANDSHAKE_STATE.IDLE
      and not pendingCommand
      and not pendingSubscribe
      and isAuthConfigured()
    then
      log:info("Initial status query (Poll mode)")
      initialStatusTriggered = true
      initiateCommand("status")
      return
    end
  end

  -- Throttle RSSI/Last Seen updates
  local throttleSeconds = 30
  local now = os.time()
  if now - lastAdvProcessedAt < throttleSeconds then
    return
  end
  lastAdvProcessedAt = now

  -- Deserialize advertisement (if not already done above)
  local advStr = Select(tParams, "advertisement")
  if not advStr or advStr == "" then
    return
  end

  local advertisement = DeserializeSafe(advStr)
  if not advertisement then
    return
  end

  -- Update device info
  local mac = Select(tParams, "mac")
  if mac then
    values:update("MAC Address", mac, "STRING")
  end

  -- Update RSSI
  if advertisement.rssi then
    updateRSSI(advertisement.rssi)
  end

  updateLastSeen()
end

--- Handle disconnection
function RFP.DISCONNECTED(idBinding, strCommand, tParams, args)
  log:trace("RFP.DISCONNECTED(%s, %s, %s, %s)", idBinding, strCommand, tParams, args)
  if idBinding ~= ESPHOME_BINDING then
    return
  end

  local reason = Select(tParams, "reason") or "unknown"
  log:info("Disconnected from Yale lock: %s", reason)

  -- The answer to the DISCONNECT a failed attempt sent: that failure already
  -- scheduled recovery, and resetting here would cancel it.
  if linkAbandoned then
    log:debug("Ignoring DISCONNECTED - recovery already scheduled")
    return
  end

  -- Preserve user-initiated commands (lock/unlock) so they can be retried
  local savedCommand = pendingCommand
  if savedCommand ~= "lock" and savedCommand ~= "unlock" then
    savedCommand = nil
  end

  -- A clean disconnect we asked for is the healthy end of a poll cycle;
  -- route it to the next poll rather than the failure path.
  if expectedDisconnect and connectionMode == CONNECTION_MODE.POLL then
    expectedDisconnect = false
    resetConnectionState()
    schedulePoll(true)
    return
  end
  expectedDisconnect = false

  -- A lock that cannot decrypt the key exchange acks it and drops the link
  local keyRejected = handshakeState == HANDSHAKE_STATE.AWAITING_KEY_EXCHANGE_RESPONSE

  resetConnectionState()
  scheduleRecovery("Disconnected: " .. reason, savedCommand)
  if keyRejected then
    onKeyRejected(savedCommand)
  end
end

--- Retries cannot clear a wedged proxy, so its error replaces the retry and
--- poll schedule text that would otherwise hide it.
--- @param errMsg string
local function showProxyNeedsRestart(errMsg)
  if errMsg == constants.BLUETOOTH_PROXY_NEEDS_RESTART then
    updateStatus(errMsg, false)
  end
end

--- Handle connection failure
function RFP.CONNECTION_FAILED(idBinding, strCommand, tParams, args)
  log:trace("RFP.CONNECTION_FAILED(%s, %s, %s, %s)", idBinding, strCommand, tParams, args)
  if idBinding ~= ESPHOME_BINDING then
    return
  end

  local errMsg = Select(tParams, "error") or "unknown"
  -- The parent replaced this connect with a newer one, which still answers
  if errMsg:find("Superseded", 1, true) then
    log:debug("Ignoring superseded connect: %s", errMsg)
    return
  end
  -- The parent answers a CONNECT the timeout already gave up on, or one sent
  -- before the link that is up now: recovery, if any, is already scheduled.
  if not pendingConnect then
    -- Once the retries have run out, a failed connect the parent made on its
    -- own (on its API reconnect) starts a fresh round.
    if
      Properties["Driver Status"] == "Listening (reconnect failed)"
      and handshakeState == HANDSHAKE_STATE.IDLE
      and not pendingCommand
      and not pendingSubscribe
    then
      log:info("Parent connect failed after retries ran out, retrying: %s", errMsg)
      linkAbandoned = true
      scheduleRecovery("Connection failed: " .. errMsg)
      showProxyNeedsRestart(errMsg)
      return
    end
    log:warn("Ignoring CONNECTION_FAILED with no CONNECT outstanding: %s", errMsg)
    return
  end
  log:error("Connection failed: %s", errMsg)
  local savedCommand = (pendingCommand == "lock" or pendingCommand == "unlock") and pendingCommand or nil
  resetConnectionState()
  -- The parent can close the link after reporting the failure; there is no link
  -- to lose until the next CONNECTED.
  linkAbandoned = true
  scheduleRecovery("Connection failed: " .. errMsg, savedCommand)
  showProxyNeedsRestart(errMsg)
end

--------------------------------------------------------------------------------
-- RFP Handlers - GATT
--------------------------------------------------------------------------------

--- Handle GATT write response
function RFP.GATT_WRITE_RESPONSE(idBinding, strCommand, tParams, args)
  log:trace("RFP.GATT_WRITE_RESPONSE(%s, %s, %s, %s)", idBinding, strCommand, tParams, args)
  if idBinding ~= ESPHOME_BINDING then
    return
  end

  local success = Select(tParams, "success") == "true"
  local errorCode = Select(tParams, "error")

  if success then
    log:debug("Write command successful")
    updateLastSeen()
  elseif errorCode and errorCode:find("Superseded", 1, true) then
    -- The init write goes out before the key exchange's is acked, so the parent
    -- reports the older one superseded; the newer one still answers
    log:debug("Ignoring superseded write")
  else
    log:error("Write command failed: error=%s", errorCode)
    -- IDLE means the attempt is already over; its late write answers are stale
    if handshakeState ~= HANDSHAKE_STATE.IDLE and handshakeState ~= HANDSHAKE_STATE.COMPLETE then
      log:error("Handshake write failed, disconnecting")
      abandonAttempt("Error: Handshake failed")
    end
  end
end

--- Handle GATT notification subscription confirmation
function RFP.GATT_NOTIFY_SUBSCRIBED(idBinding, strCommand, tParams, args)
  log:trace("RFP.GATT_NOTIFY_SUBSCRIBED(%s, %s, %s, %s)", idBinding, strCommand, tParams, args)
  if idBinding ~= ESPHOME_BINDING then
    return
  end

  local handle = tointeger(Select(tParams, "handle"))
  local success = Select(tParams, "success") == "true"

  -- A second CONNECTED re-subscribes, and the proxy supersedes the first
  -- request; the newer one still answers
  if not success and (Select(tParams, "error") or ""):find("Superseded", 1, true) then
    log:debug("Ignoring superseded subscription on handle %s", handle)
    return
  end

  -- An answer for a link already released, or one the timeout gave up on
  if handle == nil or handle ~= pendingSubscribe then
    log:warn("Ignoring subscription answer on handle %s with none outstanding", handle)
    return
  end
  pendingSubscribe = nil
  CancelTimer("SubscribeTimeout")

  if not success then
    log:error("GATT notification subscription failed on handle %s", handle)
    abandonAttempt("Error: Notification subscription failed")
    return
  end

  local _, readHandle, _, secureReadHandle = getHandles()

  if handle == secureReadHandle then
    log:info("Secure read notifications subscribed")
    -- Per yalexs-ble: subscribe secure read, then start handshake immediately
    -- Regular read is subscribed AFTER handshake completes
    if isAuthConfigured() then
      startHandshake()
    else
      log:warn("Authentication not configured")
      updateStatus("Error: Offline key required", false)
      requestDisconnect()
    end
  elseif handle == readHandle then
    log:info("Regular read notifications subscribed")
    regularReadSubscribed = true
    -- Regular read is ready after handshake — execute pending command
    executePendingCommand()
  end
end

--- Handle GATT notification data
function RFP.GATT_NOTIFY_DATA(idBinding, strCommand, tParams, args)
  log:trace("RFP.GATT_NOTIFY_DATA(%s, %s, %s, %s)", idBinding, strCommand, tParams, args)
  if idBinding ~= ESPHOME_BINDING then
    return
  end

  local handle = tointeger(Select(tParams, "handle"))
  local data = Select(tParams, "data")

  if not data then
    log:debug("GATT_NOTIFY with no data")
    return
  end

  local binaryData = C4:Base64Decode(data)
  if not binaryData or #binaryData == 0 then
    log:debug("GATT_NOTIFY with empty data after decode")
    return
  end

  log:debug("GATT_NOTIFY_DATA: handle=%s, %d bytes", handle or "nil", #binaryData)

  local _, readHandle, _, secureReadHandle = getHandles()

  -- Route based on handle and handshake state
  if handle == secureReadHandle then
    -- Secure read notifications are for handshake
    if handshakeState == HANDSHAKE_STATE.AWAITING_KEY_EXCHANGE_RESPONSE then
      handleKeyExchangeResponse(binaryData)
      return
    elseif handshakeState == HANDSHAKE_STATE.AWAITING_INIT_RESPONSE then
      handleInitResponse(binaryData)
      return
    end
  elseif handle == readHandle then
    -- Always decrypt regular read notifications to keep CBC IV chain in sync.
    -- Per yalexs-ble: the lock's CBC encryptor advances on every notification,
    -- so we must decrypt every one, even if we're not awaiting a response.
    if session and session:isReady() then
      handleCommandResponse(binaryData)
    else
      log:debug("Regular read notification but session not ready, ignoring")
    end
    return
  end

  log:debug("Unexpected notification data on handle %s (handshake=%d)", handle or "nil", handshakeState)
end

--------------------------------------------------------------------------------
-- OBC Handlers
--------------------------------------------------------------------------------

OBC[ESPHOME_BINDING] = function(idBinding, strClass, bIsBound, otherDeviceId)
  log:trace("OBC[%s](%s, %s, %s, %s)", ESPHOME_BINDING, idBinding, strClass, bIsBound, otherDeviceId)
  resetConnectionState(true)

  if bIsBound then
    -- A bind starts afresh: if the parent does not connect it, the next
    -- advertisement does
    initialStatusTriggered = false
    updateStatus("Waiting for data", false)
  else
    updateStatus("Disconnected", false)
    tellOnline(false)
  end
end

--------------------------------------------------------------------------------
-- EC Handlers (Actions)
--------------------------------------------------------------------------------

function EC.Request_Verification_Code()
  log:trace("EC.Request_Verification_Code()")
  requestVerificationCode():next(function()
    UpdateProperty("Yale Cloud Status", "Verification code sent - run 'Verify and Fetch Keys' and enter the code")
  end, function(err)
    log:error("Failed to request verification code: %s", err)
    UpdateProperty("Yale Cloud Status", "Error: " .. tostring(err))
  end)
end

function EC.Verify_And_Fetch_Keys(params)
  log:trace("EC.Verify_And_Fetch_Keys(%s)", params)
  verifyAndFetchKeys(Select(params, "Verification Code")):next(function(result)
    applyKeys(result)
    lastKeyCheckAt = os.time()
    statusBeforeRejection = nil
    keyRejections = 0
    UpdateProperty("Yale Cloud Status", "Keys fetched successfully")
    log:info("Successfully fetched offline key (slot %s)", result.keySlot)
    scheduleKeyCheck()
  end, function(err)
    log:error("Failed to fetch keys: %s", err)
    UpdateProperty("Yale Cloud Status", "Error: " .. tostring(err))
  end)
end

function EC.Request_Status()
  log:info("Status refresh requested via programming")
  initiateCommand("status")
end

function EC.Set_Connection_Mode(params)
  local mode = Select(params, "Mode")
  log:info("Connection mode change requested via programming: %s", mode)
  if mode then
    UpdateProperty("Connection Mode", mode, true)
  end
end

function EC.Set_Polling_Interval(params)
  local interval = tointeger(Select(params, "Interval"))
  log:info("Polling interval change requested via programming: %s", interval)
  if interval then
    UpdateProperty("Polling Interval", tostring(interval), true)
  end
end

--- Property values for reset.
--- @type table<string, string>
local RESET_PROPERTY_VALUES = {
  ["Connection Mode"] = "Poll",
  ["Polling Interval"] = "60",
  ["Log Level"] = "3 - Info",
  ["Log Mode"] = "Off",
  --#ifdef DRIVERCENTRAL
  ["Cloud Monitoring"] = "Enabled",
  --#endif
}

function EC.Reset_Driver(params)
  log:trace("EC.Reset_Driver(%s)", params)
  if Select(params, "Are You Sure?") ~= "Yes" then
    return
  end
  log:print("Resetting driver to initial state")

  bindings:reset()
  resetConnectionState(true)
  clearCloudSession()
  augustSessionToken = nil
  lastKeyCheckAt = nil
  statusBeforeRejection = nil
  keyRejections = 0
  initialStatusTriggered = false
  expectedDisconnect = false
  doorSenseConfigured = nil
  doorTold:reset()

  for propName, defaultValue in pairs(GetPropertyResetValues({ "Driver Status", "Driver Version", "Cloud Status" })) do
    UpdateProperty(propName, defaultValue, true)
  end
  for propName, defaultValue in pairs(RESET_PROPERTY_VALUES) do
    UpdateProperty(propName, defaultValue, true)
  end
  C4:SetPropertyAttribs("Door Status", constants.HIDE_PROPERTY)

  updateStatus("Disconnected", false)
  -- Delete the variables after the final status write so Reset Driver does not
  -- immediately recreate the Connected variable it just removed
  values:reset()
end
