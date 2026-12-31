require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
--#ifndef DRIVERCENTRAL
local mainDriverCatchup = require("esphome.main_driver_catchup")
--#endif

JSON = require("JSON")

local constants = require("constants")
local log = require("lib.logging")
local redact = require("lib.redact")
local persist = require("lib.persist")
--#ifdef DRIVERCENTRAL
local updateSettings = require("lib.update-settings")
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local diagnostics = require("lib.diagnostics")
--#endif
local Navigator = require("esphome.navigator")
local RoomMedia = require("esphome.navigator.room_media")
local Weather = require("esphome.navigator.weather")

---------------------------------------------------------------------------
-- Bindings
---------------------------------------------------------------------------

local ESPHOME_BINDING = 5001

---------------------------------------------------------------------------
-- Persistence
---------------------------------------------------------------------------

--- Where the settings chosen on the panel are kept.
local SETTINGS_PERSIST_KEY = "NavigatorSettings"

---------------------------------------------------------------------------
-- The room
---------------------------------------------------------------------------

local DEFAULT_NAME = "room"

--- The name the panel asks for, as an entity id allows it.
--- @return string
local function panelName()
  local name = tostring(Properties["Panel Name"] or ""):lower():gsub("[^a-z0-9_]+", "_"):gsub("^_+", ""):gsub("_+$", "")
  return name ~= "" and name or DEFAULT_NAME
end

--- The entity the panel imports its pages from, and calls its `navigator` actions on.
--- @return string
local function navigatorEntity()
  return "navigator." .. panelName()
end

--- The entity the room is as a Home Assistant media player, for firmware that asks for one.
--- @return string
local function mediaEntity()
  return "media_player." .. panelName()
end

--- A room the panel was moved to from its title, until the Room property is changed, it is locked or Return to Room
--- takes it back.
--- @type integer|nil
local movedTo = nil

--- The panel's own room: the Room property's, else the driver's own.
--- @return integer|nil room
local function ownRoomId()
  local chosen = tointeger(Properties["Room"])
  if chosen ~= nil and chosen > 0 then
    return chosen
  end
  return tointeger(C4:RoomGetId())
end

--- The room shown: one the panel was moved to, else its own.
--- @return integer|nil room
local function roomId()
  return movedTo or ownRoomId()
end

--- Give the device an entity's state through the ESPHome driver. A page can hold artwork addresses with logins in
--- them, so the trace names the command only.
--- @param entity string
--- @param attribute string
--- @param state string
local function publish(entity, attribute, state)
  SendSecretToProxy(
    ESPHOME_BINDING,
    "STATE",
    { entity_id = entity, attribute = attribute, state = state },
    "COMMAND",
    true
  )
end

local roomMedia = RoomMedia:new(function(attribute, state)
  publish(mediaEntity(), attribute, state)
end)

local navigator = Navigator:new(function(attribute, state)
  publish(navigatorEntity(), attribute, state)
end, roomMedia)

local weather = Weather:new(function()
  navigator:later()
end, function(text)
  UpdateProperty("Weather Status", text)
end)
navigator:useWeather(weather)

--- The theme the panel draws in until one is chosen on it: X4 on a controller running OS 4 or later, else OS 3.
--- @return string
local function defaultTheme()
  local major = tonumber(tostring(Select(C4:GetVersionInfo(), "version") or ""):match("^(%d+)"))
  return (major or 0) >= 4 and "X4" or "OS 3"
end

--- Show the weather settings that apply to the provider chosen, and ask it for the weather while the panel's screen
--- saver shows it.
local function setWeather()
  local provider = Properties["Weather Provider"] or Weather.NWS
  local used = provider ~= Weather.NONE
  local function show(name, visible)
    C4:SetPropertyAttribs(name, visible and constants.SHOW_PROPERTY or constants.HIDE_PROPERTY)
  end
  show("Weather Station", provider == Weather.STATION)
  show("Weather API Key", Weather.NEEDS_KEY[provider] == true)
  show("Weather Location", used and provider ~= Weather.STATION)
  show("Weather Status", used)
  if not gInitialized then
    return
  end
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    weather:stop(drivercentral.UNLICENSED_STATUS)
    return
  end
  --#endif
  navigator:useWeather(used and weather or nil)
  if not used then
    weather:stop()
    return
  end
  if not navigator:wantsWeather() then
    weather:stop("Off on the panel")
    return
  end
  weather:configure({
    provider = provider,
    key = tostring(Properties["Weather API Key"] or ""),
    location = tostring(Properties["Weather Location"] or ""),
    station = tointeger(Properties["Weather Station"]),
  })
end

--- Show the room chosen, in both.
local function watchRoom()
  roomMedia:watch(roomId())
  navigator:watch(roomId())
end

local function updateStatus(status)
  log:trace("updateStatus(%s)", status)
  UpdateProperty("Driver Status", status)
end

--- Whether the ESPHome driver's device is connected.
local linked = false

--- Show whether the device is connected, or that there is no license.
local function showLink()
  --#ifdef DRIVERCENTRAL
  if not drivercentral:licensed() then
    updateStatus(drivercentral.UNLICENSED_STATUS)
    return
  end
  --#endif
  updateStatus(linked and "Connected" or "Disconnected")
end

--- Ask the ESPHome driver what the device imports, so it is answered again.
local function requestImports()
  roomMedia:forget()
  navigator:forget()
  SendToProxy(ESPHOME_BINDING, "REQUEST_IMPORTS", {}, "COMMAND")
end

--- Tell the panel how long it may be left untouched before it asks to go back to its own room: not at all while it
--- shows its own, or while its Return to Room setting is Never. The panel times it as it does its screen saver.
local function updateReturn()
  local moved = movedTo ~= nil and movedTo ~= ownRoomId()
  local wait = navigator:returnWait()
  navigator:setReturnAfter(moved and wait > 0 and wait or nil)
end

navigator:onMove(function(room)
  movedTo = room ~= ownRoomId() and room or nil
  watchRoom()
  requestImports()
  updateReturn()
end)

navigator:onReturn(function()
  if movedTo ~= nil then
    log:info("Going back to the panel's own room: left untouched in room %s", movedTo)
    movedTo = nil
    watchRoom()
    requestImports()
  end
  updateReturn()
end)

navigator:onSettings(function(settings, name)
  persist:set(SETTINGS_PERSIST_KEY, settings)
  if name == "saver" then
    setWeather()
  elseif name == "returnAfter" then
    updateReturn()
  end
end)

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
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end
  navigator:restore(persist:get(SETTINGS_PERSIST_KEY, {}), defaultTheme())
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true
  showLink()
  setWeather()
  watchRoom()
  requestImports()
  navigator:begin()
  --#ifdef DRIVERCENTRAL
  drivercentral:startGate(diagnostics:wrap(function()
    showLink()
    setWeather()
  end, "LicenseGate"))
  --#endif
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
    return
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

function OPC.Panel_Name(propertyValue)
  log:trace("OPC.Panel_Name('%s')", propertyValue)
  if gInitialized then
    requestImports()
  end
end

function OPC.Room(propertyValue)
  log:trace("OPC.Room('%s')", propertyValue)
  movedTo = nil
  if gInitialized then
    watchRoom()
    requestImports()
  end
  updateReturn()
end

function OPC.Lock_to_Room(propertyValue)
  log:trace("OPC.Lock_to_Room('%s')", propertyValue)
  local locked = propertyValue == "Yes"
  navigator:lock(locked)
  -- A locked panel goes back to its own room.
  if locked and movedTo ~= nil and gInitialized then
    movedTo = nil
    watchRoom()
    requestImports()
    updateReturn()
  end
end

function OPC.Weather_Provider(propertyValue)
  log:trace("OPC.Weather_Provider('%s')", propertyValue)
  setWeather()
end

function OPC.Weather_Station(propertyValue)
  log:trace("OPC.Weather_Station('%s')", propertyValue)
  setWeather()
end

--- Not logged: the value is the key.
OPC.suppressDebug["Weather API Key"] = true
function OPC.Weather_API_Key()
  setWeather()
end

function OPC.Weather_Location(propertyValue)
  log:trace("OPC.Weather_Location('%s')", propertyValue)
  setWeather()
end

---------------------------------------------------------------------------
-- The ESPHome connection
---------------------------------------------------------------------------

function RFP.DEVICE_CONNECTED(idBinding, _strCommand, _tParams, _args)
  log:trace("RFP.DEVICE_CONNECTED(%s)", idBinding)
  roomMedia:forget()
  navigator:forget()
  linked = true
  showLink()
end

function RFP.DEVICE_DISCONNECTED(idBinding, _strCommand, _tParams, _args)
  log:trace("RFP.DEVICE_DISCONNECTED(%s)", idBinding)
  navigator:forget()
  linked = false
  showLink()
end

--- The device imports a state: answer it when it is the navigator's page or the media player's.
function RFP.IMPORT(idBinding, strCommand, tParams, _args)
  log:trace("RFP.IMPORT(%s, %s, %s)", idBinding, strCommand, tParams)
  if not gInitialized then
    return
  end
  local entity, attribute = Select(tParams, "entity_id"), tostring(Select(tParams, "attribute") or "")
  if entity == navigatorEntity() and attribute == Navigator.ATTRIBUTE then
    navigator:imported()
  elseif entity == navigatorEntity() and attribute == Navigator.CUE then
    navigator:cueImported()
  elseif entity == mediaEntity() then
    roomMedia:imported(attribute)
  end
end

--- Programming's Go Home: the panel wakes on the room's home page.
function EC.Go_Home()
  log:trace("EC.Go_Home()")
  navigator:goTo()
end

--- Programming's Open Page: the panel wakes on one of the room's pages.
--- @param params table<string, string>
function EC.Open_Page(params)
  log:trace("EC.Open_Page(%s)", params)
  local page = tostring(Select(params, "Page") or "")
  local id = Navigator.PAGES[page]
  if id == nil then
    log:warn("No page named '%s'", page)
    return
  end
  navigator:goTo(id)
end

--- Programming's Show Screen Saver.
function EC.Show_Screen_Saver()
  log:trace("EC.Show_Screen_Saver()")
  navigator:cue("saver")
end

--- Programming's Wake Screen: the panel leaves its screen saver and lights its screen.
function EC.Wake_Screen()
  log:trace("EC.Wake_Screen()")
  navigator:cue("wake")
end

--- The device called an action: carry it out when it is for the navigator or the media player. It can carry a code
--- typed on the panel, so the handler's own debug output is turned off for it, and only the navigator's and the media
--- player's are traced: any other action the device calls can carry a code under a key the redaction does not know.
RFP.suppressDebug[ESPHOME_BINDING] = { ACTION = true }
function RFP.ACTION(idBinding, strCommand, tParams, _args)
  if not gInitialized then
    return
  end
  local action = tostring(Select(tParams, "action") or "")
  local data = DeserializeSafe(Select(tParams, "data")) or {}
  local domain, name = action:match("^([%w_]+)%.([%w_]+)$")
  local forNavigator = domain == "navigator" and data.entity_id == navigatorEntity()
  local forMedia = domain == "media_player" and data.entity_id == mediaEntity()
  if not forNavigator and not forMedia then
    return
  end
  log:trace("RFP.ACTION(%s, %s, %s, %s)", idBinding, strCommand, action, redact.forLog(data))
  if forNavigator then
    navigator:action(name, data)
  else
    roomMedia:command(name, data)
  end
end

--- What a media service sent its navigators. It can hold addresses with credentials in them, so the handler's own
--- debug output is turned off for it.
OSE.suppressDebug.OnDataToUI = true
function OSE.OnDataToUI(event)
  navigator:systemEvent(event)
end

OBC[ESPHOME_BINDING] = function(_idBinding, _strClass, isBound)
  if isBound then
    requestImports()
  else
    navigator:forget()
    linked = false
    showLink()
  end
end
