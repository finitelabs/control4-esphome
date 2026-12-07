-- A Bluetooth proxy's escalation for a stuck scanner: in-place restarts, the power-cycle report, and
-- pressing the restart button the Restart choice names.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_scanner_recovery.lua

local T = require("testlib")

require("c4_shim")

-- Tests for BLE scanner recovery escalation in
-- src/esphome/capabilities/bluetooth_proxy.lua.
do
  require("lib.utils")
  require("drivers-common-public.global.lib")
  require("drivers-common-public.global.timer")

  local deferred = require("deferred")
  local BluetoothProxyCapability = require("esphome.capabilities.bluetooth_proxy")
  local ESPHomeProtoSchema = require("esphome.proto_schema")

  local ScannerState = ESPHomeProtoSchema.Enum.BluetoothScannerState
  local ScannerMode = ESPHomeProtoSchema.Enum.BluetoothScannerMode

  --- A client stub recording the recovery calls the capability makes.
  --- @return table client
  local function fakeClient()
    local client = {
      calls = {},
      scannerState = {
        state = ScannerState.BLUETOOTH_SCANNER_STATE_RUNNING,
        mode = ScannerMode.BLUETOOTH_SCANNER_MODE_ACTIVE,
        initialized = true,
      },
      connectionState = {
        initialized = true,
        free = 3,
        limit = 3,
      },
    }

    function client:getBluetoothScannerState()
      return self.scannerState
    end

    function client:getBluetoothConnectionState()
      return self.connectionState
    end

    function client:setBluetoothScannerMode(active)
      table.insert(self.calls, active and "mode:active" or "mode:passive")
      local d = deferred.new()
      d:resolve()
      return d
    end

    return client
  end

  --- Bluetooth proxy feature flag for scanner state reporting.
  local SCANNER_STATE_FLAG = 0x40

  --- How many in-place restarts the driver spends before it runs out of options.
  local RESTART_ATTEMPTS = 2

  --- How many consecutive intervals in a state the driver cannot act from are
  --- required before it reports the scanner as stuck there.
  local NO_RECOVERY_INTERVALS = 3

  local statusUpdates = {}
  function C4:UpdateProperty(name, value)
    if name == BluetoothProxyCapability.STATUS_PROPERTY_NAME then
      table.insert(statusUpdates, value)
    end
  end

  --- Drop every status property write recorded so far.
  local function resetStatus()
    for i = #statusUpdates, 1, -1 do
      statusUpdates[i] = nil
    end
  end

  --- The value most recently written to the status property.
  --- @return string status
  local function lastStatus()
    return statusUpdates[#statusUpdates] or ""
  end

  --- Build a capability wired to a stub client, with the watchdog already armed.
  --- @return table capability, table client
  local function capabilityWithWatchdog()
    local client = fakeClient()
    local capability = BluetoothProxyCapability:new(client)
    capability._featureFlags = SCANNER_STATE_FLAG
    capability._scannerWatchdogActive = true
    return capability, client
  end

  T.section("a healthy scanner is left alone")
  do
    local capability, client = capabilityWithWatchdog()
    capability._scannerWatchdogSeen = true
    capability:_onScannerWatchdogFired()

    T.eq("no recovery attempted", #client.calls, 0)
    T.falsy("seen flag reset for the next interval", capability._scannerWatchdogSeen)
  end

  T.section("a stalled scanner is restarted in place")
  do
    local capability, client = capabilityWithWatchdog()
    capability:_onScannerWatchdogFired()

    -- ESPHome ignores a set-mode request for the mode it is already in, so
    -- recovery has to leave the current mode to make the firmware act.
    T.eq("scanner mode flipped away from active", client.calls[1], "mode:passive")
    T.eq("nothing else is touched yet", client.calls[2], nil)

    -- The restore runs on a timer. A silently dead restore would strand the
    -- proxy in passive mode, which is what BTHome devices cannot work with.
    ShimFireTimers()
    T.eq("mode restored after the restart", client.calls[2], "mode:active")
    T.eq("nothing further", client.calls[3], nil)
    T.truthy("watchdog still running", capability._scannerWatchdogActive)
  end

  T.section("recovery is bounded and never reboots the device")
  do
    local capability, client = capabilityWithWatchdog()

    capability:_onScannerWatchdogFired()
    ShimFireTimers()
    capability:_onScannerWatchdogFired()
    ShimFireTimers()
    T.eq("two restarts, each restored", #client.calls, 4)

    -- Past the budget the driver stops acting. ESPHome reboots itself for the
    -- scanner failures it can detect, so there is nothing left to escalate to.
    capability:_onScannerWatchdogFired()
    capability:_onScannerWatchdogFired()
    ShimFireTimers()
    T.eq("no further action past the budget", #client.calls, 4)
    T.truthy("watchdog keeps watching", capability._scannerWatchdogActive)
    T.excludes("only scanner mode is ever touched", table.concat(client.calls, ","), "press")
  end

  T.section("a scanner that is not running is not recovered")
  do
    local capability, client = capabilityWithWatchdog()
    client.scannerState.state = ScannerState.BLUETOOTH_SCANNER_STATE_STOPPED
    capability:_onScannerWatchdogFired()

    T.eq("no recovery for a stopped scanner", #client.calls, 0)
    T.eq("attempt counter untouched", capability._scannerRecoveryAttempts, 0)
  end

  T.section("a scanner still starting is left to finish")
  do
    -- The firmware's stop, which the mode round trip acts through, runs only from
    -- RUNNING. Acting here would spend the whole budget changing nothing.
    local capability, client = capabilityWithWatchdog()
    client.scannerState.state = ScannerState.BLUETOOTH_SCANNER_STATE_STARTING
    capability:_onScannerWatchdogFired()

    T.eq("no recovery while starting", #client.calls, 0)
    T.eq("budget not spent", capability._scannerRecoveryAttempts, 0)
  end

  T.section("returning advertisements reset the escalation")
  do
    local capability, client = capabilityWithWatchdog()
    capability:_onScannerWatchdogFired()
    T.eq("one attempt recorded", capability._scannerRecoveryAttempts, 1)

    capability._scannerWatchdogSeen = true
    capability:_onScannerWatchdogFired()
    T.eq("counter cleared once ads resume", capability._scannerRecoveryAttempts, 0)

    -- A later stall starts the ladder over rather than jumping to a reboot.
    capability:_onScannerWatchdogFired()
    T.eq("next stall restarts in place again", client.calls[2], "mode:passive")
  end

  T.section("a passive scanner is flipped the other way")
  do
    local capability, client = capabilityWithWatchdog()
    client.scannerState.mode = ScannerMode.BLUETOOTH_SCANNER_MODE_PASSIVE
    capability:_onScannerWatchdogFired()

    T.eq("flipped to active from passive", client.calls[1], "mode:active")
  end

  T.section("the watchdog only starts where scanner state is reported")
  do
    -- Without the SCANNER_STATE flag the cached state never leaves its default,
    -- so the watchdog could only ever take its ignore branch.
    local capability = BluetoothProxyCapability:new(fakeClient())
    capability._featureFlags = 0x01 -- passive scan only
    capability:_startScannerWatchdog()
    T.falsy("not started without scanner state support", capability._scannerWatchdogActive)

    capability._featureFlags = 0x01 + SCANNER_STATE_FLAG
    capability:_startScannerWatchdog()
    T.truthy("started once scanner state is reported", capability._scannerWatchdogActive)

    -- Timer keys are global, so a watchdog left running here would cancel the
    -- recovery timers of every later section under the same key.
    capability:_stopScannerWatchdog()
  end

  T.section("a healthy scanner reports nothing extra")
  do
    local capability = capabilityWithWatchdog()
    capability._scannerWatchdogSeen = true
    capability:_onScannerWatchdogFired()
    capability:_updateStatusProperty()

    T.contains("scanner state still reported", lastStatus(), "Scanning (Active)")
    T.excludes("no marker while advertisements arrive", lastStatus(), "Power Cycle")
  end

  T.section("a deaf scanner past its restart budget asks for a power cycle")
  do
    local capability, client = capabilityWithWatchdog()

    for _ = 1, RESTART_ATTEMPTS do
      capability:_onScannerWatchdogFired()
      ShimFireTimers()
    end
    T.eq("budget spent on restarts", #client.calls, RESTART_ATTEMPTS * 2)
    T.falsy("nothing claimed while restarts remain", capability._scannerUnrecoverable)

    resetStatus()
    capability:_onScannerWatchdogFired()

    T.truthy("marker raised once restarts are exhausted", capability._scannerUnrecoverable)
    -- A deaf proxy gets no advertisement or state callbacks, so the watchdog has
    -- to push the property itself or the condition never reaches the installer.
    T.contains("watchdog refreshed the property unprompted", lastStatus(), "Power Cycle Device")
    T.contains("condition named", lastStatus(), "Not Recovering")
    T.contains("scanner state still reported", lastStatus(), "Scanning (Active)")
    T.eq("no further recovery attempted", #client.calls, RESTART_ATTEMPTS * 2)
  end

  T.section("a scanner wedged where the driver cannot act asks for a power cycle")
  do
    -- STARTING never reaches the restart budget, so an exhaustion-keyed marker
    -- would stay silent in exactly the state that most needs surfacing.
    for _, state in ipairs({
      ScannerState.BLUETOOTH_SCANNER_STATE_STARTING,
      ScannerState.BLUETOOTH_SCANNER_STATE_IDLE,
      ScannerState.BLUETOOTH_SCANNER_STATE_STOPPING,
      ScannerState.BLUETOOTH_SCANNER_STATE_STOPPED,
    }) do
      local capability, client = capabilityWithWatchdog()
      client.scannerState.state = state

      for _ = 1, NO_RECOVERY_INTERVALS - 1 do
        capability:_onScannerWatchdogFired()
      end
      T.falsy("nothing claimed before the state persists from " .. tostring(state), capability._scannerUnrecoverable)

      resetStatus()
      capability:_onScannerWatchdogFired()

      T.truthy("marker raised from state " .. tostring(state), capability._scannerUnrecoverable)
      T.contains("power cycle asked for from state " .. tostring(state), lastStatus(), "Power Cycle Device")
      T.eq("budget untouched from state " .. tostring(state), capability._scannerRecoveryAttempts, 0)
      T.eq("nothing acted on from state " .. tostring(state), #client.calls, 0)
    end
  end

  T.section("a healthy proxy passing through a non-actionable state is not reported")
  do
    -- The firmware holds the scan stopped while a client is connecting,
    -- disconnecting or discovered, so a proxy doing what a proxy exists to do sits
    -- in IDLE and STOPPING for a while. Reporting that would cry wolf.
    for _, state in ipairs({
      ScannerState.BLUETOOTH_SCANNER_STATE_IDLE,
      ScannerState.BLUETOOTH_SCANNER_STATE_STOPPING,
    }) do
      local capability, client = capabilityWithWatchdog()
      client.scannerState.state = state

      resetStatus()
      capability:_onScannerWatchdogFired()

      T.falsy("no marker after one interval in " .. tostring(state), capability._scannerUnrecoverable)
      capability:_updateStatusProperty()
      T.contains("a status is rendered to assert against", lastStatus(), "Standalone Mode")
      T.excludes("nothing asked of the installer from " .. tostring(state), lastStatus(), "Power Cycle")

      -- Connection work finished and the scan relaunched.
      client.scannerState.state = ScannerState.BLUETOOTH_SCANNER_STATE_RUNNING
      resetStatus()
      capability:_onScannerWatchdogFired()

      T.falsy("still no marker once running again from " .. tostring(state), capability._scannerUnrecoverable)
      capability:_updateStatusProperty()
      T.contains("a status is rendered to assert against", lastStatus(), "Scanning (Active)")
      T.excludes("the marker was never carried from " .. tostring(state), lastStatus(), "Power Cycle")

      ShimFireTimers()
    end
  end

  T.section("an interval the scanner is not stuck in restarts the count")
  do
    -- Without the reset, stuck intervals separated by minutes of ordinary operation
    -- would accumulate into a power cycle request.
    -- FAILED is ESPHome's own to recover and RUNNING is the arm the restart budget
    -- covers, so neither counts towards being stuck.
    local interruptions = {
      { label = "failed", state = ScannerState.BLUETOOTH_SCANNER_STATE_FAILED },
      { label = "running", state = ScannerState.BLUETOOTH_SCANNER_STATE_RUNNING },
      { label = "advertisements", state = ScannerState.BLUETOOTH_SCANNER_STATE_IDLE, seen = true },
    }

    for _, interruption in ipairs(interruptions) do
      local capability, client = capabilityWithWatchdog()
      client.scannerState.state = ScannerState.BLUETOOTH_SCANNER_STATE_IDLE

      for _ = 1, NO_RECOVERY_INTERVALS - 1 do
        capability:_onScannerWatchdogFired()
      end

      client.scannerState.state = interruption.state
      capability._scannerWatchdogSeen = interruption.seen or false
      capability:_onScannerWatchdogFired()
      ShimFireTimers()

      client.scannerState.state = ScannerState.BLUETOOTH_SCANNER_STATE_IDLE
      resetStatus()
      capability:_onScannerWatchdogFired()

      T.falsy("the run started over after " .. interruption.label, capability._scannerUnrecoverable)
      capability:_updateStatusProperty()
      T.contains("a status is rendered to assert against", lastStatus(), "Standalone Mode")
      T.excludes("nothing asked of the installer after " .. interruption.label, lastStatus(), "Power Cycle")
    end
  end

  T.section("a failed scanner is left to ESPHome")
  do
    -- ESPHome's own failure handler reboots on FAILED, so claiming the driver has
    -- run out of options there would send an installer after a device that recovers.
    local capability, client = capabilityWithWatchdog()
    client.scannerState.state = ScannerState.BLUETOOTH_SCANNER_STATE_FAILED

    -- Long enough that a FAILED counted as stuck would have been reported by now.
    for _ = 1, NO_RECOVERY_INTERVALS do
      capability:_onScannerWatchdogFired()
    end
    capability:_updateStatusProperty()

    T.falsy("no marker for a failed scanner", capability._scannerUnrecoverable)
    T.contains("a status is rendered to assert against", lastStatus(), "Standalone Mode")
    T.excludes("nothing asked of the installer", lastStatus(), "Power Cycle")
    T.eq("nothing acted on", #client.calls, 0)
  end

  T.section("the marker clears when advertisements resume")
  do
    for _, state in ipairs({
      ScannerState.BLUETOOTH_SCANNER_STATE_RUNNING,
      ScannerState.BLUETOOTH_SCANNER_STATE_STARTING,
    }) do
      local capability, client = capabilityWithWatchdog()
      client.scannerState.state = state

      for _ = 1, RESTART_ATTEMPTS + 1 do
        capability:_onScannerWatchdogFired()
        ShimFireTimers()
      end
      T.truthy("marker raised from state " .. tostring(state), capability._scannerUnrecoverable)

      resetStatus()
      capability._scannerWatchdogSeen = true
      capability:_onScannerWatchdogFired()

      T.falsy("marker cleared from state " .. tostring(state), capability._scannerUnrecoverable)
      capability:_updateStatusProperty()
      T.contains("a status is rendered to assert against", lastStatus(), "Standalone Mode")
      T.excludes("status no longer asks for a power cycle", lastStatus(), "Power Cycle")
      T.eq("escalation reset with it", capability._scannerRecoveryAttempts, 0)
    end
  end

  T.section("stopping the watchdog takes the marker down with it")
  do
    local capability, client = capabilityWithWatchdog()

    for _ = 1, RESTART_ATTEMPTS + 1 do
      capability:_onScannerWatchdogFired()
      ShimFireTimers()
    end
    T.truthy("marker raised to take back down", capability._scannerUnrecoverable)
    T.eq("raised without further recovery", #client.calls, RESTART_ATTEMPTS * 2)

    resetStatus()
    capability:_stopScannerWatchdog()

    T.falsy("marker cleared when the watchdog stops", capability._scannerUnrecoverable)
    T.contains("the stop refreshed the property", lastStatus(), "Standalone Mode")
    T.excludes("nothing left asking for a power cycle", lastStatus(), "Power Cycle")
    T.falsy("watchdog stopped", capability._scannerWatchdogActive)
  end

  T.section("starting the watchdog takes the marker down with it")
  do
    local capability = capabilityWithWatchdog()
    capability._scannerWatchdogActive = false
    capability._scannerUnrecoverable = true

    resetStatus()
    capability:_startScannerWatchdog()

    T.falsy("marker cleared when the watchdog starts", capability._scannerUnrecoverable)
    T.contains("the start refreshed the property", lastStatus(), "Standalone Mode")
    T.excludes("nothing carried in from the last run", lastStatus(), "Power Cycle")

    -- Timer keys are global; a watchdog left running here outlives the file.
    capability:_stopScannerWatchdog()
  end
end

--- Tests for restarting a wedged ESP32 Bluetooth proxy: a scanner stuck where
--- the driver cannot act, and a device the proxy holds allocated but whose
--- service discovery never answers.
---
--- Runs the real ESPHome client and the bluetooth_proxy capability with only
--- the wire stubbed: requests are recorded, responses injected, and the
--- client's own discovery timeout is fired through the shim's timers.
do
  require("lib.utils")
  require("drivers-common-public.global.lib")
  require("drivers-common-public.global.timer")

  local deferred = require("deferred")
  local persist = require("lib.persist")
  local constants = require("constants")
  local ESPHomeProtoSchema = require("esphome.proto_schema")
  local ESPHomeClient = require("esphome.client")
  local BluetoothProxyCapability = require("esphome.capabilities.bluetooth_proxy")
  local BLEAddress = require("esphome.ble.address")

  local ScannerState = ESPHomeProtoSchema.Enum.BluetoothScannerState
  local ScannerMode = ESPHomeProtoSchema.Enum.BluetoothScannerMode
  local Message = ESPHomeProtoSchema.Message
  local BUTTON_COMMAND = ESPHomeProtoSchema.RPC.APIConnection.button_command

  local MAC = "AA:BB:CC:DD:EE:FF"
  local ADDRESS = BLEAddress.fromString(MAC)
  local DEVICE_BINDING = 5013
  local SCANNER_STATE_FLAG = 0x40

  --- Mirrors the capability's thresholds; the sections assert both sides of each.
  local NO_RECOVERY_INTERVALS = 3
  local RESTART_INTERVALS = 10
  local STALE_TIMEOUTS = 3
  local RESTART_WINDOW_SECONDS = 6 * 60 * 60

  local RESTART_BUTTON_KEY = "BluetoothProxyRestartButton"
  local LAST_RESTART_KEY = "BluetoothProxyLastAutoRestart"
  local MARKER = "Power Cycle Device"

  local CONFIG = ESPHomeProtoSchema.Enum.EntityCategory.ENTITY_CATEGORY_CONFIG

  local DIAGNOSTIC = ESPHomeProtoSchema.Enum.EntityCategory.ENTITY_CATEGORY_DIAGNOSTIC

  --- A restart-class button as ESPHome lists it.
  local function restartClassButton(name, key, icon, category)
    return {
      entity_type = "button",
      device_class = "restart",
      entity_category = category or CONFIG,
      icon = icon,
      name = name,
      key = key,
      device_id = 0,
    }
  end

  local ENTITIES = {
    restart = restartClassButton("Restart", 101, "mdi:restart"),
    safe = restartClassButton("Safe Mode", 102, "mdi:restart-alert"),
    factory = restartClassButton("Factory Reset", 103, "mdi:restart-alert"),
    doorbell = { entity_type = "button", name = "Doorbell", key = 104, device_id = 0 },
    sensor = { entity_type = "sensor", device_class = "restart", name = "Uptime", key = 105, device_id = 0 },
    reboot = restartClassButton("Reboot", 106, "mdi:power"),
    radarReset = restartClassButton("Radar Factory Reset", 107, "mdi:restart", DIAGNOSTIC),
  }

  local status, restartList, sent, calls

  function C4:UpdateProperty(name, value)
    if name == BluetoothProxyCapability.STATUS_PROPERTY_NAME then
      status = value
    end
  end

  function C4:UpdatePropertyList(name, list, selected)
    if name == BluetoothProxyCapability.RESTART_BUTTON_PROPERTY_NAME then
      restartList = { list = list, selected = selected }
    end
  end

  SendToProxy = function(binding, command, params)
    table.insert(sent, { binding = binding, command = command, params = params or {} })
  end

  --- Button presses sent to the device, as their entity keys.
  --- @return integer[]
  local function presses()
    local keys = {}
    for _, call in ipairs(calls) do
      if call.method == BUTTON_COMMAND then
        table.insert(keys, call.body.key)
      end
    end
    return keys
  end

  --- The CONNECTION_FAILED errors the bound child was sent, in order.
  --- @return string[]
  local function childErrors()
    local errors = {}
    for _, s in ipairs(sent) do
      if s.binding == DEVICE_BINDING and s.command == "CONNECTION_FAILED" then
        table.insert(errors, s.params.error)
      end
    end
    return errors
  end

  --- A connected proxy whose scanner reports `scannerState` and that holds MAC allocated.
  --- @param restartButton string|nil The saved restart button choice
  --- @return table proxy, table client
  local function newProxy(restartButton)
    status, restartList, sent, calls = "", nil, {}, {}
    ShimFireTimers()
    persist:delete(LAST_RESTART_KEY)
    if restartButton then
      persist:set(RESTART_BUTTON_KEY, restartButton)
    else
      persist:delete(RESTART_BUTTON_KEY)
    end

    local client = ESPHomeClient:new()
    client.callServiceMethod = function(_, method, body)
      table.insert(calls, { method = method, body = body })
      return deferred.new():resolve()
    end
    client.isConnected = function()
      return true
    end
    client._btConnections = { free = 2, limit = 3, allocated = { MAC }, initialized = true }
    client._btScannerState = {
      state = ScannerState.BLUETOOTH_SCANNER_STATE_STARTING,
      mode = ScannerMode.BLUETOOTH_SCANNER_MODE_ACTIVE,
      initialized = true,
    }

    local proxy = BluetoothProxyCapability:new(client)
    proxy._featureFlags = SCANNER_STATE_FLAG
    proxy._scannerWatchdogActive = true
    proxy._addedDevices[MAC] = { name = "Front Door", addressType = 0, bindingId = DEVICE_BINDING, passive = false }
    proxy:setRestartButtons(ENTITIES)
    return proxy, client
  end

  --- Fire the watchdog `n` times with no advertisements seen.
  local function stuckFor(proxy, n)
    for _ = 1, n do
      proxy:_onScannerWatchdogFired()
    end
  end

  --- A CONNECT for the allocated device whose service discovery never answers.
  local function unansweredDiscovery(proxy)
    proxy:handleCommand(MAC, DEVICE_BINDING, "CONNECT", {}, {})
    ShimFireTimers()
  end

  T.section("the restart choice offers only the Restart button and defaults to Off")
  do
    newProxy()
    T.eq(
      "Off, then Restart; no Safe Mode, Factory Reset, re-iconed Reboot or diagnostic reset",
      restartList.list,
      "Off,Restart"
    )
    T.eq("nothing is chosen for the installer", restartList.selected, "Off")
  end

  T.section("with the choice Off a stuck scanner is reported and nothing is pressed")
  do
    local proxy = newProxy()
    stuckFor(proxy, NO_RECOVERY_INTERVALS)
    T.contains("the installer is told", status, MARKER)

    stuckFor(proxy, RESTART_INTERVALS * 3)
    T.eq("no button pressed", #presses(), 0)
  end

  T.section("a chosen restart button is pressed once the scanner is stuck long enough")
  do
    local proxy = newProxy("Restart")
    stuckFor(proxy, RESTART_INTERVALS - 1)
    T.contains("reported before the restart", status, MARKER)
    T.eq("not pressed one interval early", #presses(), 0)

    stuckFor(proxy, 1)
    T.eq("pressed once", #presses(), 1)
    T.eq("the chosen button", presses()[1], ENTITIES.restart.key)
  end

  T.section("the restart is not repeated inside its window")
  do
    local proxy = newProxy("Restart")
    stuckFor(proxy, RESTART_INTERVALS)
    T.eq("pressed once", #presses(), 1)

    stuckFor(proxy, RESTART_INTERVALS * 3)
    T.eq("still once while the window runs", #presses(), 1)

    -- The window is persisted, so a reloaded driver honours it too.
    local reloaded = BluetoothProxyCapability:new(proxy._client)
    reloaded._featureFlags = SCANNER_STATE_FLAG
    reloaded._scannerWatchdogActive = true
    reloaded:setRestartButtons(ENTITIES)
    stuckFor(reloaded, RESTART_INTERVALS)
    T.eq("still once after a driver reload", #presses(), 1)
  end

  T.section("a proxy still stuck after the window is restarted again")
  do
    local proxy = newProxy("Restart")
    stuckFor(proxy, RESTART_INTERVALS)
    T.eq("pressed once", #presses(), 1)

    persist:set(LAST_RESTART_KEY, os.time() - RESTART_WINDOW_SECONDS - 1)
    stuckFor(proxy, 1)
    T.eq("pressed again once the window has passed", #presses(), 2)
  end

  T.section("a saved choice that is not offered presses nothing")
  do
    for _, choice in ipairs({ "Safe Mode", "Factory Reset", "Reboot", "Radar Factory Reset", "Gone" }) do
      local proxy = newProxy(choice)
      T.eq("a saved " .. choice .. " shows as Off", restartList.selected, "Off")
      stuckFor(proxy, RESTART_INTERVALS)
      T.eq("and " .. choice .. " is never pressed", #presses(), 0)
    end
  end

  T.section("time with the API down does not count towards a restart")
  do
    local proxy, client = newProxy("Restart")
    stuckFor(proxy, RESTART_INTERVALS - 1)

    -- What the client caches between a disconnect and the next scanner report.
    client._btScannerState = {
      state = ScannerState.BLUETOOTH_SCANNER_STATE_IDLE,
      mode = ScannerMode.BLUETOOTH_SCANNER_MODE_PASSIVE,
      initialized = false,
    }
    stuckFor(proxy, RESTART_INTERVALS)
    T.eq("nothing pressed while disconnected", #presses(), 0)

    client._btScannerState = {
      state = ScannerState.BLUETOOTH_SCANNER_STATE_STARTING,
      mode = ScannerMode.BLUETOOTH_SCANNER_MODE_ACTIVE,
      initialized = true,
    }
    stuckFor(proxy, RESTART_INTERVALS - 1)
    T.eq("the count started over on reconnect", #presses(), 0)
    stuckFor(proxy, 1)
    T.eq("pressed after a full run of its own", #presses(), 1)
  end

  T.section("the startup property pass cannot clear a saved choice")
  do
    local _, client = newProxy("Restart")
    local proxy = BluetoothProxyCapability:new(client)
    proxy:onRestartButtonChanged("Off")
    T.eq("the saved choice survives", persist:get(RESTART_BUTTON_KEY), "Restart")

    proxy:setRestartButtons(ENTITIES)
    T.eq("and is shown once buttons are listed", restartList.selected, "Restart")

    proxy:onRestartButtonChanged("Off")
    T.eq("an installer's Off after that is kept", persist:get(RESTART_BUTTON_KEY), "Off")
  end

  T.section("an allocated device whose discovery never answers is reported as a wedged proxy")
  do
    local proxy, client = newProxy()
    client._btScannerState.state = ScannerState.BLUETOOTH_SCANNER_STATE_RUNNING

    for _ = 1, STALE_TIMEOUTS - 1 do
      unansweredDiscovery(proxy)
    end
    T.eq("the child hears the plain failure first", childErrors()[STALE_TIMEOUTS - 1], "GATT discovery failed")
    T.excludes("nothing asked of the installer yet", status, MARKER)

    unansweredDiscovery(proxy)
    T.eq("then that the proxy needs a restart", childErrors()[STALE_TIMEOUTS], constants.BLUETOOTH_PROXY_NEEDS_RESTART)
    T.contains("and the parent status says so", status, MARKER)
    T.eq("with the choice Off nothing is pressed", #presses(), 0)
  end

  T.section("a wedged allocation presses the chosen restart button")
  do
    local proxy = newProxy("Restart")
    for _ = 1, STALE_TIMEOUTS - 1 do
      unansweredDiscovery(proxy)
    end
    T.eq("not pressed before the count is reached", #presses(), 0)
    unansweredDiscovery(proxy)
    T.eq("pressed once it is", presses()[1], ENTITIES.restart.key)
  end

  T.section("a discovery that answers clears the stale allocation")
  do
    local proxy, client = newProxy()
    client._btScannerState.state = ScannerState.BLUETOOTH_SCANNER_STATE_RUNNING
    for _ = 1, STALE_TIMEOUTS do
      unansweredDiscovery(proxy)
    end
    T.contains("reported", status, MARKER)

    proxy:handleCommand(MAC, DEVICE_BINDING, "CONNECT", {}, {})
    client:_invokeCallback(
      Message.BluetoothGATTGetServicesDoneResponse.id,
      { address = ADDRESS },
      Message.BluetoothGATTGetServicesDoneResponse
    )
    T.excludes("the marker drops once the device answers", status, MARKER)

    proxy._addedDevices[MAC].services = nil
    unansweredDiscovery(proxy)
    T.eq("and a later timeout counts from one", childErrors()[#childErrors()], "GATT discovery failed")
  end

  T.section("only an unanswered discovery of a device still allocated counts")
  do
    local proxy, client = newProxy()
    client._btScannerState.state = ScannerState.BLUETOOTH_SCANNER_STATE_RUNNING

    -- The proxy answering with an error is a proxy that is still talking.
    for _ = 1, STALE_TIMEOUTS do
      proxy:handleCommand(MAC, DEVICE_BINDING, "CONNECT", {}, {})
      client:_invokeCallback(
        Message.BluetoothGATTErrorResponse.id,
        { address = ADDRESS, error = 133 },
        Message.BluetoothGATTErrorResponse
      )
    end
    T.excludes("not after GATT errors", status, MARKER)

    -- A release that took leaves nothing allocated to be stale.
    for _ = 1, STALE_TIMEOUTS do
      proxy:handleCommand(MAC, DEVICE_BINDING, "CONNECT", {}, {})
      client._btConnections.allocated = {}
      ShimFireTimers()
      client._btConnections.allocated = { MAC }
    end
    T.excludes("not after timeouts of a released device", status, MARKER)
    T.eq("the child heard only the plain failure", childErrors()[#childErrors()], "GATT discovery failed")
  end

  --- A CONNECT for the allocated device whose service discovery answers with a GATT error.
  local function erroredDiscovery(proxy, client)
    proxy:handleCommand(MAC, DEVICE_BINDING, "CONNECT", {}, {})
    client:_invokeCallback(
      Message.BluetoothGATTErrorResponse.id,
      { address = ADDRESS, error = 133 },
      Message.BluetoothGATTErrorResponse
    )
  end

  T.section("a GATT error between timeouts starts the count over")
  do
    local proxy, client = newProxy("Restart")
    unansweredDiscovery(proxy)
    erroredDiscovery(proxy, client)
    unansweredDiscovery(proxy)
    unansweredDiscovery(proxy)
    T.eq("timeout, error, timeout, timeout presses nothing", #presses(), 0)
    T.excludes("and reports nothing", status, MARKER)
    unansweredDiscovery(proxy)
    T.eq("a third timeout in a row presses", presses()[1], ENTITIES.restart.key)
  end

  T.section("a released device between timeouts starts the count over")
  do
    local proxy, client = newProxy("Restart")
    unansweredDiscovery(proxy)
    unansweredDiscovery(proxy)
    proxy:handleCommand(MAC, DEVICE_BINDING, "CONNECT", {}, {})
    client._btConnections.allocated = {}
    ShimFireTimers()
    client._btConnections.allocated = { MAC }
    unansweredDiscovery(proxy)
    T.eq("presses nothing", #presses(), 0)
  end

  T.section("a superseded discovery leaves the count as it was")
  do
    local proxy = newProxy("Restart")
    unansweredDiscovery(proxy)
    unansweredDiscovery(proxy)
    proxy:handleCommand(MAC, DEVICE_BINDING, "CONNECT", {}, {})
    unansweredDiscovery(proxy)
    T.eq("the timeout after the supersession is the third", presses()[1], ENTITIES.restart.key)
  end

  T.section("removing the device takes its stale allocation down")
  do
    local proxy, client = newProxy()
    client._btScannerState.state = ScannerState.BLUETOOTH_SCANNER_STATE_RUNNING
    for _ = 1, STALE_TIMEOUTS do
      unansweredDiscovery(proxy)
    end
    T.contains("reported", status, MARKER)

    proxy:removeDevice(MAC)
    T.excludes("the marker drops with the device", status, MARKER)
  end
end

T.finish()
