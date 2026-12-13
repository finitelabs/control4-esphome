-- ESPHome Blind: a Control4 blind for one aspect of an ESPHome cover, its lift or its tilt. The ESPHome driver
-- owns the device and binds to this driver's ESPHome Blind connection; what the blind proxy is told is the shared
-- blind library's (lib.blind), which knows no transport.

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
local values = require("lib.values")
local Blind = require("lib.blind")
local BlindAdapter = require("esphome.blind_adapter")

gInitialized = false

local PROXY_BINDING = 5001
local ESPHOME_BINDING = 5002

-- A stop this soon after a move of ours is sent even before the cover reports moving.
local MOVE_GRACE_MS = 3000
-- A read is answered from the last state, a moment later so it reaches the blind as a report of its own.
local READ_DELAY_MS = 10
-- The Reverse Direction property's values, as lib.blind's directions.
local DIRECTIONS = { No = "normal", Yes = "reversed" }

--- The last state the ESPHome driver sent.
--- @class ESPHomeBlindLast
--- @field entity ProtoListEntitiesCoverResponse The cover.
--- @field state ProtoCoverStateResponse The cover's state.
--- @field aspect BlindAspect The aspect this driver shows.

--- The last state the ESPHome driver sent, nil while the cover can't be reached.
--- @type ESPHomeBlindLast|nil
local gLast = nil
--- Whether the ESPHome driver has sent a state since the last load, bind or loss.
local gConnected = false
--- When the last move was sent, in C4:GetTime milliseconds.
local gMoveSentAt = nil

--- Update the Driver Status property and the Connected variable.
--- @param status string The human-readable connection status.
--- @param connected boolean Whether this status is a live connection.
local function updateStatus(status, connected)
  log:trace("updateStatus(%s, %s)", status, connected)
  UpdateProperty("Driver Status", status)
  values:update("Connected", connected, "BOOL")
end

--- Whether a stop goes to the cover. Some covers take a stop at rest as another command: esphome-somfy sends Somfy's
--- "My", which takes a still motor to its favorite position.
--- @return boolean
local function stopGoes()
  if BlindAdapter.isMoving(Select(gLast, "state")) then
    return true
  end
  return gMoveSentAt ~= nil and C4:GetTime() - gMoveSentAt < MOVE_GRACE_MS
end

local transport = {}

--- @param command BlindCommand
function transport.send(command)
  local aspect = Select(gLast, "aspect") or "lift"
  if command.op == "stop" and not stopGoes() then
    log:info("Not stopping: the cover is still")
    return
  end
  local body = BlindAdapter.body(command, aspect)
  if body == nil then
    log:warn("The cover's %s takes no %s", aspect, command.op)
    return
  end
  gMoveSentAt = nil
  if command.op ~= "stop" then
    local target = (body.position or body.tilt) * 100
    if target ~= BlindAdapter.state(Select(gLast, "state") or {}, aspect).level then
      gMoveSentAt = C4:GetTime()
    end
  end
  SendToProxy(ESPHOME_BINDING, "ENTITY_COMMAND", { body = SerializeSafe(body) })
end

local blind = Blind.new(PROXY_BINDING, transport)

function transport.refresh()
  SetTimer("ReadLast", READ_DELAY_MS, function()
    if gLast == nil then
      return
    end
    local reported = BlindAdapter.state(gLast.state, gLast.aspect)
    blind:report({ level = reported.level, moving = reported.moving, answer = true })
  end)
end

--- The cover can't be reached: the proxy shows it offline, stopped where it was last heard.
local function lost()
  gConnected = false
  gLast = nil
  gMoveSentAt = nil
  CancelTimer("ReadLast")
  blind:offline()
  updateStatus("Disconnected", false)
  SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = false }, "NOTIFY")
end

---------------------------------------------------------------------------
-- Lifecycle
---------------------------------------------------------------------------

function OnDriverInit()
  --#ifdef DRIVERCENTRAL
  drivercentral:startClient()
  --#else
  C4:AllowExecute(true)
  --#endif
  gInitialized = false
  gConnected = false
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")
  values:restoreValues()
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true
  blind:load()
  updateStatus("Disconnected", false)
  SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = false }, "NOTIFY")
  SendToProxy(ESPHOME_BINDING, "REFRESH_STATE", {}, "NOTIFY")

  --#ifndef DRIVERCENTRAL
  mainDriverCatchup.schedule()
  --#endif
end

--#ifdef DRIVERCENTRAL
OnDriverLateInit = diagnostics:wrapLateInit(OnDriverLateInit)
--#endif

---------------------------------------------------------------------------
-- Property handlers
---------------------------------------------------------------------------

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

function OPC.Reverse_Direction(propertyValue)
  log:trace("OPC.Reverse_Direction('%s')", propertyValue)
  blind:setDirection(DIRECTIONS[propertyValue] or "normal")
end

---------------------------------------------------------------------------
-- The blind proxy
---------------------------------------------------------------------------

local function proxyCommand(idBinding, strCommand, tParams)
  log:trace("RFP.%s(%s, %s)", strCommand, idBinding, tParams)
  if idBinding == PROXY_BINDING then
    blind:command(strCommand, tParams or {})
  end
end

for _, cmd in ipairs({ "SET_LEVEL_TARGET", "STOP", "OPEN", "CLOSE", "UP", "DOWN" }) do
  RFP[cmd] = proxyCommand
end

---------------------------------------------------------------------------
-- The ESPHome connection
---------------------------------------------------------------------------

function RFP.UPDATE_STATE(idBinding, strCommand, tParams)
  log:trace("RFP.%s(%s, %s)", strCommand, idBinding, tParams)
  -- Late init asks for the state again once the blind has loaded.
  if not gInitialized or idBinding ~= ESPHOME_BINDING then
    return
  end
  local entity = DeserializeSafe(Select(tParams, "entity"))
  local state = DeserializeSafe(Select(tParams, "state"))
  if type(entity) ~= "table" or type(state) ~= "table" then
    log:error("RFP.%s called with invalid parameters: %s", strCommand, tParams)
    return
  end
  local aspect = Select(tParams, "aspect") == "tilt" and "tilt" or "lift"
  if BlindAdapter.isMoving(Select(gLast, "state")) and not BlindAdapter.isMoving(state) then
    gMoveSentAt = nil
  end
  gLast = { entity = entity, state = state, aspect = aspect }
  if not gConnected then
    gConnected = true
    updateStatus("Connected", true)
    SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = true }, "NOTIFY")
  end
  blind:declare(BlindAdapter.features(entity, aspect))
  local reported = BlindAdapter.state(state, aspect)
  blind:report({ level = reported.level, moving = reported.moving, answer = false })
end

function RFP.UPDATE_DISCONNECT(idBinding, strCommand)
  log:trace("RFP.%s(%s)", strCommand, idBinding)
  if idBinding == ESPHOME_BINDING then
    lost()
  end
end

OBC[ESPHOME_BINDING] = function(_, _, bIsBound)
  log:trace("OBC[ESPHOME_BINDING](%s)", bIsBound)
  -- What the proxy shows was the last cover's: read again at the first state.
  blind:bound()
  if toboolean(bIsBound) then
    -- At a start, late init asks.
    if gInitialized then
      SendToProxy(ESPHOME_BINDING, "REFRESH_STATE", {}, "NOTIFY")
    end
    return
  end
  lost()
end
