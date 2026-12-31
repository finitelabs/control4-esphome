--- Utility module for managing devices, their bindings, properties, data, and general device-related operations in a Control4-driven environment.

-- On a controller with no room left for compiled code, LuaJIT's compiler retries and fails in every hot
-- loop, hundreds of times slower than its interpreter.
if jit then
  jit.off()
end

local deferred = require("deferred")

local log = require("lib.logging")
local LRUCache = require("lib.lru")

local constants = require("constants")

require("drivers-common-public.global.lib")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.timer")

--- @alias DeviceId integer|string

--- The init a library's restore belongs in.
--- @alias RestorePhase "OnDriverInit"|"OnDriverLateInit"

--- What a library that keeps saved state asks of a driver that loads it: this method, called in this init.
--- test/test_driver_restores.lua holds every driver to it.
--- @class LibraryRestore
--- @field method string
--- @field phase RestorePhase

do
  --- @type table<string, fun(paramName: string): string[]>
  --- Global table mapping command names to functions.
  --- Each function takes a parameter name and returns a list of parameter values.
  GCPL = GCPL or {}
end

--- Retrieves a list of command parameters for a given command name.
--- @param commandName string The name of the command to retrieve parameters for.
--- @param paramName string The specific parameter to retrieve associated with the command.
--- @return any|nil parameters Returns the list of parameters if successful; nil otherwise.
function GetCommandParamList(commandName, paramName)
  commandName = string.gsub(commandName, "%W", "_")
  commandName = string.gsub(commandName, "[_]+", "_")
  commandName = string.gsub(commandName, "^[_| ]+", "")
  commandName = string.gsub(commandName, "[_| ]+$", "")

  local init = {
    "GetCommandParamList: " .. commandName,
    paramName,
  }
  HandlerDebug(init)

  local success, ret

  if GCPL and GCPL[commandName] and type(GCPL[commandName]) == "function" then
    success, ret = xpcall(function()
      return GCPL[commandName](paramName)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("GCPL." .. commandName, ret)
    else
      print("GetCommandParamList error: ", ret, commandName, paramName)
    end
  end
end

--- Checks if the current OS version meets the minimum required version as defined in the driver configuration.
--- @param statusProperty string The property to update with the status message if the version check fails.
--- @return boolean meetsMinVersion True if the version check passes, false otherwise.
function CheckMinimumVersion(statusProperty)
  if not C4.GetDriverConfigInfo or not (VersionCheck(C4:GetDriverConfigInfo("minimum_os_version"))) then
    --- @cast C4.GetDriverConfigInfo -nil
    C4:UpdateProperty(
      statusProperty,
      table.concat({
        "DRIVER DISABLED - ",
        C4:GetDriverConfigInfo("model"),
        "driver",
        C4:GetDriverConfigInfo("version"),
        "requires at least C4 OS",
        C4:GetDriverConfigInfo("minimum_os_version"),
        ": current C4 OS is",
        C4:GetVersionInfo().version,
      }, " ")
    )
    for p, _ in pairs(Properties) do
      C4:SetPropertyAttribs(p, constants.HIDE_PROPERTY)
    end
    C4:SetPropertyAttribs(statusProperty, constants.SHOW_PROPERTY)
    return false
  end
  return true
end

--- Undocumented hook: C4:FileSetDir rejects the C4Z_ROOT alias until this key is passed.
--- Not every controller OS accepts the key, so it is pcall'd; a rejection then fails on the
--- alias itself, as it did before this unlock, instead of erroring out of the caller.
local C4Z_ROOT_UNLOCK_KEY = "c29tZXNwZWNpYWxrZXk=++11"

--- Unlocks the C4Z_ROOT alias. Required before C4:FileSetDir can address any driver
--- directory other than the running driver's own.
function UnlockC4ZRoot()
  pcall(function()
    C4:FileSetDir(C4Z_ROOT_UNLOCK_KEY)
  end)
end

--- Gets the version of a driver from its driver.xml file.
--- @param filename string The filename of the driver.
--- @return string|nil version The version of the driver, or nil if not found.
function GetDriverVersion(filename)
  local basename, _ = filename:match("(.*)%.(.*)")
  --- C4:GetDriverFileName is absent on some controller OS versions; without it every
  --- filename takes the C4Z_ROOT path, which is what this function did previously.
  local runningFilename = C4.GetDriverFileName and C4:GetDriverFileName()
  local runningBasename = runningFilename and (runningFilename:match("(.*)%.(.*)") or runningFilename)
  if basename ~= nil and basename == runningBasename then
    --- The C4Z alias resolves to the running driver's own directory and needs no unlock.
    C4:FileSetDir("C4Z")
  else
    UnlockC4ZRoot()
    C4:FileSetDir("C4Z_ROOT", basename)
  end
  return Select(ParseXml(FileRead("driver.xml")) or {}, "devicedata", "version") or nil
end

--- Writes a file in the current FileSetDir folder and reports whether it reads back. The vendored FileWrite returns
--- nothing, and C4:FileWrite can raise after the file is already gone, so both are contained here.
--- @param filename string
--- @param contents string
--- @return boolean written
local function writeAndCheck(filename, contents)
  local ok, written = pcall(function()
    FileWrite(filename, contents, true)
    return FileRead(filename) == contents
  end)
  return ok and written == true
end

--- Replaces a file in the current FileSetDir folder, or raises if it doesn't end up holding `contents`. The vendored
--- FileWrite deletes the file before it writes, so the old contents are first copied to `<filename>.bak` and read
--- back. The copy is removed once the new contents, or the old ones put back after a failed write, read back. When
--- neither does, the copy stays and the error names it.
--- @param filename string
--- @param contents string
local function replaceFile(filename, contents)
  local backup = filename .. ".bak"
  local previous = nil
  if C4:FileExists(backup) then
    -- An earlier restoration failed, so the copy holds the last contents that read back.
    previous = FileRead(backup)
  elseif C4:FileExists(filename) then
    previous = FileRead(filename)
    if not writeAndCheck(backup, previous) then
      pcall(C4.FileDelete, C4, backup)
      error(string.format("failed to write %s: couldn't save a copy of the old file first", filename), 0)
    end
  end
  if writeAndCheck(filename, contents) then
    if previous ~= nil then
      pcall(C4.FileDelete, C4, backup)
    end
    return
  end
  if previous == nil then
    pcall(C4.FileDelete, C4, filename)
    error(string.format("failed to write %s", filename), 0)
  end
  if writeAndCheck(filename, previous) then
    pcall(C4.FileDelete, C4, backup)
    error(string.format("failed to write %s; the old file was put back", filename), 0)
  end
  error(
    string.format(
      "failed to write %s or put the old file back; the old file is saved as %s in the controller's driver store",
      filename,
      backup
    ),
    0
  )
end

--- The request that asks Director to update every driver of a file in the project to the copy in the driver store.
--- @param filename string
--- @return string c4soap
local function updateProjectC4iRequest(filename)
  return XMLTag(
    "c4soap",
    XMLTag("param", filename, nil, nil, {
      name = "name",
      type = "string",
    }),
    false,
    false,
    {
      name = "UpdateProjectC4i",
      session = "0",
      operation = "RWX",
      category = "composer",
      async = "0",
    }
  ) .. "\0"
end

--- @class DriverPackage
--- @field name string The driver's file name, such as `example_light.c4z`.
--- @field firstUse? boolean Allow an unused store copy with no readable version to be refreshed before the first add.
--- @field body? string The .c4z file's contents. When nil, the copy this driver embeds in its package is used.

-- The folder in a host's package where `make package` puts the drivers it embeds.
local EMBEDDED_DIR = "c4z"

--- Returns a driver version as a number. Versions are build dates, such as 20261125.
--- @param version string|nil
--- @return number|nil
local function versionNumber(version)
  return tonumber(string.match(tostring(version or ""), "^%d+$") or "")
end

--- Returns the contents to install for a package, or nil when there is nothing to install. A store copy with no readable
--- version is left alone unless preparing for first use.
--- @param package DriverPackage
--- @return string|nil body
local function bodyToInstall(package)
  if package.body ~= nil then
    return package.body
  end
  local unpacked = versionNumber(GetDriverVersion(package.name))
  local embedded = versionNumber(C4:GetDriverConfigInfo("version"))
  UnlockC4ZRoot()
  C4:FileSetDir("C4Z_ROOT")
  if
    C4:FileExists(package.name)
    and (embedded == nil or (unpacked == nil and not package.firstUse) or (unpacked ~= nil and unpacked >= embedded))
  then
    return nil
  end
  C4:FileSetDir("C4Z", EMBEDDED_DIR)
  local body = FileRead(package.name)
  return not IsEmpty(body) and body or nil
end

--- Writes each package that needs installing to the controller's driver store, and returns the file names written.
--- @param packages DriverPackage[]
--- @return string[] written
local function writePackages(packages)
  local written = {}
  for _, package in ipairs(packages) do
    local body = bodyToInstall(package)
    if body ~= nil then
      UnlockC4ZRoot()
      C4:FileSetDir("C4Z_ROOT")
      -- The file can already match if an earlier install wrote it but Director's update was lost.
      if FileRead(package.name) ~= body then
        replaceFile(package.name, body)
        log:info("Put %s in the controller's driver store", package.name)
      end
      table.insert(written, package.name)
    end
  end
  return written
end

--- Installs drivers the same way an update in Composer does. Each package is written to the controller's driver store,
--- then Director is asked (on port 5020) to update the project's devices that use each file. A package with no body is
--- the embedded copy. Install it when missing, when older, or on first use if the store version is unknown
--- and the embedded version is known. A file being replaced is first copied to `<name>.bak` in
--- the store. If the new file doesn't read back, the old contents are put back and nothing is sent to Director; the
--- copy is kept, and the error names it, only when the old contents don't read back either. Director is
--- asked about one file at a time, because it drops requests still queued on a closed socket. An update that fails
--- stops the rest, and a later run asks about them again: GetDriverVersion keeps reporting the old version until
--- Director updates the project. This driver's own file goes last, because updating it reloads this driver. Leaves the
--- current folder set to the driver store, as GetDriverVersion does.
--- @param packages DriverPackage[]
--- @return Deferred<string[], string> installed Resolves with the files written, after Director answers each update or
--- after this driver's own update is sent.
function InstallDrivers(packages)
  local ok, written = pcall(writePackages, packages)
  if not ok then
    log:error("Couldn't install drivers: %s", written)
    return reject(written)
  end

  local ownFilename = C4.GetDriverFileName and C4:GetDriverFileName()
  local order, own = {}, nil
  for _, filename in ipairs(written) do
    if filename == ownFilename then
      own = filename
    elseif not IsEmpty(C4:GetDevicesByC4iName(filename) or {}) then
      table.insert(order, filename)
    end
  end
  if own ~= nil then
    table.insert(order, own)
  end

  --- @type Deferred<string[], string>
  local d = deferred.new()
  local function send(index)
    local filename = order[index]
    if filename == nil then
      return d:resolve(written)
    end
    log:info("Updating the project's %s", filename)
    C4:CreateTCPClient()
      :OnConnect(function(client)
        client:Write(updateProjectC4iRequest(filename))
        client:ReadUntil("\0")
        if filename == own then
          -- Updating this driver reloads it, usually before Director replies.
          d:resolve(written)
        end
      end)
      :OnRead(function(client)
        client:Close()
        if filename ~= own then
          send(index + 1)
        end
      end)
      :OnError(function(client, errCode, errMsg)
        client:Close()
        d:reject("Error " .. errCode .. ": " .. errMsg)
      end)
      :Connect("127.0.0.1", 5020)
  end
  send(1)
  return d
end

--- What a send's trace shows in place of parameters that hold a secret.
local REDACTED = "***REDACTED***"

--- Logs and invokes a C4 method, trimming trailing nil arguments. The argument at place `secret` is traced as
--- REDACTED. A nil before the last argument given is refused with an error, as the controller refuses it.
--- @param methodName string The C4 method name
--- @param secret integer|nil The place of an argument that holds a secret
--- @param ... any Arguments to pass
--- @return any
local function C4CallHiding(methodName, secret, ...)
  local numArgs = select("#", ...)
  local args = { ... }

  -- Single pass: build format string, the arguments as traced, and find last non-nil
  local lastNonNil = 0
  local fmtParts, shown = {}, {}
  for i = 1, numArgs do
    if args[i] ~= nil then
      lastNonNil = i
    end
    fmtParts[i] = "%s"
    shown[i] = (i == secret and args[i] ~= nil) and REDACTED or args[i]
  end

  log:trace("C4:" .. methodName .. "(" .. table.concat(fmtParts, ", ") .. ")", unpack(shown, 1, numArgs))
  for i = 1, lastNonNil do
    if args[i] == nil then
      error(string.format("C4:%s refused: argument %d is nil before argument %d", methodName, i, lastNonNil), 0)
    end
  end
  return C4[methodName](C4, unpack(args, 1, lastNonNil))
end

--- Logs and invokes a C4 method, trimming trailing nil arguments.
--- @param methodName string The C4 method name
--- @param ... any Arguments to pass
--- @return any
local function C4Call(methodName, ...)
  return C4CallHiding(methodName, nil, ...)
end

--- Sends a Control4 CommandMessage to a specified Control4 device driver.
--- @param deviceId DeviceId The ID of the driver to send the command to.
--- @param strCommand string The command to send.
--- @param tParams table A table containing parameters for the command.
--- @param allowEmptyValues? boolean Allows empty strings as parameter values (optional). Defaults to false.
--- @param logCommand? boolean If false, prevents logging of the command's content (optional). Defaults to true.
function SendToDevice(deviceId, strCommand, tParams, allowEmptyValues, logCommand)
  if allowEmptyValues ~= nil or logCommand ~= nil then
    allowEmptyValues = allowEmptyValues == true
  end
  if logCommand ~= nil then
    logCommand = logCommand == true
  end
  return C4Call("SendToDevice", deviceId, strCommand, tParams, allowEmptyValues, logCommand)
end

--- Sends a Control4 BindMessage to a proxy with the specified binding ID.
--- @param idBinding number The proxy binding to send the message to.
--- @param strCommand string The command to send.
--- @param tParams table A table containing parameters for the command.
--- @param strMessage? string Overrides message type ("COMMAND" or "NOTIFY") (optional). Defaults to "COMMAND".
--- @param allowEmptyValues? boolean Allows empty values in message parameters (optional).
function SendToProxy(idBinding, strCommand, tParams, strMessage, allowEmptyValues)
  if allowEmptyValues ~= nil then
    strMessage = strMessage or "COMMAND"
    allowEmptyValues = allowEmptyValues == true
  end
  return C4Call("SendToProxy", idBinding, strCommand, tParams, strMessage, allowEmptyValues)
end

--- SendToDevice for a command whose parameters hold a secret, such as a user code or a password: its trace
--- names the device and the command, never the parameters, and C4 does not log its content unless asked to.
--- @param deviceId DeviceId The ID of the driver to send the command to.
--- @param strCommand string The command to send.
--- @param tParams table A table containing parameters for the command.
--- @param allowEmptyValues? boolean Allows empty strings as parameter values (optional). Defaults to false.
--- @param logCommand? boolean If true, lets C4 log the command's content (optional). Defaults to false.
function SendSecretToDevice(deviceId, strCommand, tParams, allowEmptyValues, logCommand)
  return C4CallHiding("SendToDevice", 3, deviceId, strCommand, tParams, allowEmptyValues == true, logCommand == true)
end

--- SendToProxy for a message whose parameters hold a secret, such as a user code: its trace names the binding
--- and the command, never the parameters.
--- @param idBinding number The proxy binding to send the message to.
--- @param strCommand string The command to send.
--- @param tParams table|string The message's parameters.
--- @param strMessage? string Overrides message type ("COMMAND" or "NOTIFY") (optional). Defaults to "COMMAND".
--- @param allowEmptyValues? boolean Allows empty values in message parameters (optional).
function SendSecretToProxy(idBinding, strCommand, tParams, strMessage, allowEmptyValues)
  if allowEmptyValues ~= nil then
    strMessage = strMessage or "COMMAND"
    allowEmptyValues = allowEmptyValues == true
  end
  return C4CallHiding("SendToProxy", 3, idBinding, strCommand, tParams, strMessage, allowEmptyValues)
end

--- Sends an HTTP request to a network binding.
--- @param idBinding number The ID of the network binding to send to.
--- @param nPort number The port to use for the request.
--- @param strData string The data to send with the HTTP request.
function SendToNetwork(idBinding, nPort, strData)
  return C4Call("SendToNetwork", idBinding, nPort, strData)
end

--- Sends a UI Request to another driver.
--- @param id DeviceId The ID of the driver receiving the request.
--- @param request string The request to send.
--- @param tParams table A table of parameters to send with the request. Use `{}` if no parameters.
--- @return string response The response to the request in XML format.
function SendUIRequest(id, request, tParams)
  return C4Call("SendUIRequest", id, request, tParams)
end

local ROOM_C4I_NAME = "roomdevice.c4i"

-- A room's own connections for its thermostat, and the thermostat proxy's end of both.
local ROOM_THERMOSTAT_BINDINGS = {
  { id = 12, class = "TEMPERATURE", name = "Temperature" },
  { id = 13, class = "TEMPERATURE_CONTROL", name = "Temperature Control" },
}
local THERMOSTAT_ROOM_BINDING = 7000

--- @return integer[] roomIds Every room in the project.
local function allRooms()
  local ids = {}
  for key in pairs(C4:GetDevicesByC4iName(ROOM_C4I_NAME) or {}) do
    ids[#ids + 1] = tointeger(key)
  end
  return ids
end

--- Shows a proxy in the Navigators of one room and hides it in every other. Use KeepOnlyInRoom instead: this tells
--- every room, and a room that is told stores for every light in the project whether it shows there, so each of those
--- lights is hidden in a room it is moved to later.
--- @param proxyId integer The proxy to show.
--- @param roomId integer The room to show it in.
function ShowOnlyInRoom(proxyId, roomId)
  for _, id in ipairs(allRooms()) do
    SendToDevice(id, "SET_DEVICE_HIDDEN_STATE", { PROXY_GROUP = "ALL", DEVICE_ID = proxyId, IS_HIDDEN = id ~= roomId })
  end
end

-- The lists a room's Navigators show devices in, as the room answers GET_<list>_DEVICES: what it hides is left out.
local ROOM_LISTS = { "LIGHT", "BLIND", "COMFORT", "SECURITY", "WATCH", "LISTEN", "CAMERA", "POOL" }

--- @param proxyId integer
--- @param roomId integer
--- @return boolean shown Whether one of the room's lists has the proxy.
local function isShownIn(proxyId, roomId)
  local entry = string.format("<id>%d</id>", proxyId)
  for _, list in ipairs(ROOM_LISTS) do
    if tostring(SendUIRequest(roomId, "GET_" .. list .. "_DEVICES", {})):find(entry, 1, true) then
      return true
    end
  end
  return false
end

--- Shows a proxy in a room's Navigators when none of the room's lists has it, as for a button tile, which shows in no
--- room by itself. No other room is told anything, so a thermostat still shows in every room. A room that is told also
--- stores every light's state, as ShowOnlyInRoom says, so one that already shows the proxy is not told.
--- @param proxyId integer The proxy to show.
--- @param roomId integer The room to show it in.
function ShowInRoom(proxyId, roomId)
  if not isShownIn(proxyId, roomId) then
    SendToDevice(roomId, "SET_DEVICE_HIDDEN_STATE", { PROXY_GROUP = "ALL", DEVICE_ID = proxyId, IS_HIDDEN = false })
  end
end

--- Keeps a proxy to one room: shown in its Navigators and in no other room's, and connected to no other room, so every
--- other room's Temperature and Temperature Control connection bound to it is freed. One bound to another thermostat is
--- left alone, as are the given room's own. Only a room that shows it wrongly is told, as a room keeps what it is told
--- when the item is moved, and then also stores every light's state, as ShowOnlyInRoom says.
--- @param proxyId integer The proxy to keep to the room.
--- @param roomId integer The room to keep it to.
function KeepOnlyInRoom(proxyId, roomId)
  for _, id in ipairs(allRooms()) do
    local hidden = id ~= roomId
    if isShownIn(proxyId, id) == hidden then
      SendToDevice(id, "SET_DEVICE_HIDDEN_STATE", { PROXY_GROUP = "ALL", DEVICE_ID = proxyId, IS_HIDDEN = hidden })
    end
    for _, binding in ipairs(ROOM_THERMOSTAT_BINDINGS) do
      if hidden and tointeger(C4:GetBoundProviderDevice(id, binding.id)) == proxyId then
        log:debug("Freeing room %s's %s connection from %s", id, binding.class, proxyId)
        C4:Unbind(id, binding.id)
      end
    end
  end
end

--- Keeps this driver's thermostat proxy, the first if it has several, only in the room the item is in now, as
--- KeepOnlyInRoom does, connects it to that room where the room has no thermostat, and refreshes Navigators, which show
--- a room change only then. It prints what it did, and what keeps the room from using the thermostat: another one it
--- has, or no room connection on this driver, as on a floor thermostat, which it then doesn't try to connect. A driver
--- with no proxy or no room changes nothing and prints that. For the thermostat's action "Show Only in This Room",
--- which the integrator runs.
function KeepOnlyInThisRoom()
  local proxyId, roomId = tointeger((C4:GetProxyDevices())), tointeger(C4:RoomGetId())
  local missing = (proxyId or 0) == 0 and "proxy" or (roomId or 0) == 0 and "room"
  if missing then
    log:print("No room was changed: this driver has no %s", missing)
    return
  end
  KeepOnlyInRoom(proxyId, roomId)
  if GetDeviceBindings(proxyId)[THERMOSTAT_ROOM_BINDING] == nil then
    RefreshNavs()
    log:print(
      "%s now shows only in %s; it has no connection for a room, so no room uses it as its thermostat",
      C4:GetDeviceDisplayName(proxyId),
      C4:GetDeviceDisplayName(roomId)
    )
    return
  end
  local others, unconnected = {}, false
  for _, binding in ipairs(ROOM_THERMOSTAT_BINDINGS) do
    if tointeger(C4:GetBoundProviderDevice(roomId, binding.id)) == 0 then
      C4:Bind(proxyId, THERMOSTAT_ROOM_BINDING, roomId, binding.id, binding.class)
    end
    local bound = tointeger(C4:GetBoundProviderDevice(roomId, binding.id))
    if bound == 0 then
      unconnected = true
    elseif bound ~= proxyId then
      others[#others + 1] = binding.name
    end
  end
  RefreshNavs()
  local but = ""
  if unconnected then
    but = "; the room couldn't be connected to it"
  elseif #others > 0 then
    but = string.format(
      "; another thermostat has this room's %s, so change it in Composer if this one should",
      table.concat(others, " and ")
    )
  end
  log:print(
    "%s now shows only in %s and is connected to no other room%s",
    C4:GetDeviceDisplayName(proxyId),
    C4:GetDeviceDisplayName(roomId),
    but
  )
end

--- @type LRUCache<string,table<string,ExtendedDeviceDefinition>>
local devicesCache = LRUCache:new(1000, 180)

--- @type LRUCache<string,table|nil>
local devicesDataCache = LRUCache:new(1000, 180)

--- @type LRUCache<string,integer|nil>
local agentIdCache = LRUCache:new(1000, 180)

--- Clears the specific device ID from the cache.
--- @param deviceId DeviceId The ID of the device to clear from the cache.
function DeviceUpdated(deviceId)
  log:trace("DeviceUpdated(%s)", deviceId)
  devicesCache:remove(tostring(tointeger(deviceId)))
  devicesDataCache:remove(tostring(deviceId))
end

--- @class ExtendedDeviceDefinition
--- @field driverFileName string
--- @field deviceName string
--- @field roomId string
--- @field roomName string
--- @field protocol? table<number, ProtocolDefinition>
--- @field deviceId DeviceId
--- @field displayName string
--- @field ignoreRoomName? boolean Whether to ignore the room name prefix for this device.

--- Normalizes a C4i name filter so the same set of names is one string, whatever its order or form.
--- @param c4iNames? string[]|string
--- @return string filter The names trimmed, de-duplicated, sorted and joined by commas; "" for none.
--- @return table<string, true> names The same names as a set.
local function normalizeC4iNames(c4iNames)
  local names, sorted = {}, {}
  for _, entry in ipairs(type(c4iNames) == "table" and c4iNames or { c4iNames }) do
    for name in string.gmatch(tostring(entry), "[^,]+") do
      name = name:match("^%s*(.-)%s*$")
      if name ~= "" and not names[name] then
        names[name] = true
        table.insert(sorted, name)
      end
    end
  end
  table.sort(sorted)
  return table.concat(sorted, ","), names
end

--- Asks the controller for a device under one filter.
--- @param deviceIdInt integer
--- @param filter string A filter from normalizeC4iNames.
--- @param names table<string, true> The filter's names.
--- @return ExtendedDeviceDefinition|nil
local function lookupDevice(deviceIdInt, filter, names)
  local device = C4:GetDevices({ DeviceIds = tostring(deviceIdInt) })[deviceIdInt]
  if device == nil then
    -- Make a synthetic device for a room, which C4:GetDevices never lists
    local deviceName = C4:GetDeviceDisplayName(deviceIdInt)
    if not IsEmpty(deviceName) then
      --- @type ExtendedDeviceDefinition
      device = {
        roomId = tostring(deviceIdInt),
        roomName = deviceName,
        deviceName = deviceName,
        driverFileName = ROOM_C4I_NAME,
      }
    else
      log:warn("GetDevice -> Unknown device %s", deviceIdInt)
      return nil
    end
  end
  if filter ~= "" then
    -- C4:GetDevices does not narrow DeviceIds by C4iNames but adds every device of those drivers, so the filter is
    -- checked here against the device's own driver or, for a proxy, its protocol's
    local named = names[device.driverFileName] == true
    for _, protocol in pairs(device.protocol or {}) do
      named = named or names[protocol.driverFileName] == true
    end
    if not named then
      log:warn("GetDevice -> Device %s is not one of %s", deviceIdInt, filter)
      return nil
    end
  end
  local displayName = device.deviceName
  if not IsEmpty(device.roomName) and device.driverFileName ~= ROOM_C4I_NAME then
    displayName = string.format("%s > %s", device.roomName, device.deviceName)
  end
  --- @type ExtendedDeviceDefinition
  return {
    driverFileName = device.driverFileName,
    deviceName = device.deviceName,
    roomId = device.roomId,
    roomName = device.roomName,
    protocol = device.protocol,
    -- Extended fields
    deviceId = deviceIdInt,
    displayName = displayName,
  }
end

--- Retrieves an extended device definition by device ID.
--- A room, which C4:GetDevices never lists but C4:GetDeviceDisplayName names, is returned as a `roomdevice.c4i`
--- device. With `c4iNames`, a device is found when its driver, or a proxy's protocol driver, is one of the names, and
--- a room only when they include `roomdevice.c4i`. The names are checked here: C4:GetDevices lists the IDs it is asked
--- for whatever their driver, together with every device of the drivers it is given.
--- @param deviceId DeviceId|nil The ID of the device.
--- @param c4iNames? string[]|string List of C4i names to filter results.
--- @return ExtendedDeviceDefinition|nil device The device definition if found; else nil.
function GetDevice(deviceId, c4iNames)
  log:trace("GetDevice(%s, %s)", deviceId, c4iNames)
  local deviceIdInt = tointeger(deviceId)
  if deviceIdInt == nil or deviceIdInt < 1 then
    return nil
  end
  local filter, names = normalizeC4iNames(c4iNames)
  -- One entry per device, holding each filter's answer, so DeviceUpdated forgets them all.
  local byFilter = devicesCache:getOrSet(tostring(deviceIdInt), function()
    return {}
  end)
  if byFilter[filter] == nil then
    byFilter[filter] = lookupDevice(deviceIdInt, filter, names)
    -- Whatever a filter finds is what the unfiltered lookup would find
    byFilter[""] = byFilter[""] or byFilter[filter]
  end
  return byFilter[filter]
end

--- Retrieves device data for a given device ID and specified properties.
--- @param deviceId DeviceId The ID of the device to retrieve data for.
--- @param ... string? Nested keys to retrieve specific properties from the device data.
--- @return table data
function GetDeviceData(deviceId, ...)
  log:trace("GetDeviceData(%s, %s)", deviceId, table.concat({ ... }, ","))
  local deviceIdInt = tointeger(deviceId)
  if deviceIdInt == nil then
    return {}
  end
  return Select(
    devicesDataCache:getOrSet(tostring(deviceId), function()
      return ParseXml(C4:GetDeviceData(deviceIdInt))
    end),
    unpack({ ... })
  )
end

--- Retrieves the bindings for a given device, optionally filtered by type, provider, display name, and class.
--- @param deviceId integer The ID of the device to retrieve bindings for.
--- @param typeFilter string|nil Optional filter for the binding type.
--- @param providerFilter boolean|nil Optional filter for the binding provider.
--- @param displayNameFilter string|nil Optional filter for the binding display name.
--- @param classFilter string|nil Optional filter for the binding class.
--- @return table<integer, DeviceBinding> bindings A table of matched bindings, where the keys are binding IDs and the values are binding details.
function GetDeviceBindings(deviceId, typeFilter, providerFilter, displayNameFilter, classFilter)
  log:trace(
    "GetDeviceBindings(%s, %s, %s, %s, %s)",
    deviceId,
    typeFilter,
    providerFilter,
    displayNameFilter,
    classFilter
  )
  --- @type DeviceBinding[]
  local deviceBindings = Select(C4:GetBindingsByDevice(deviceId), "bindings") or {}
  --- @type table<integer, DeviceBinding>
  local matchedBindings = {}
  for _, binding in pairs(deviceBindings) do
    if
      (providerFilter == nil or Select(binding, "provider") == providerFilter)
      and (typeFilter == nil or Select(binding, "type") == typeFilter)
      and (displayNameFilter == nil or Select(binding, "name") == displayNameFilter)
    then
      for _, bindingClass in pairs(Select(binding, "bindingclasses") or {}) do
        local bindingId = tointeger(Select(binding, "bindingid"))
        if bindingId ~= nil and (classFilter == nil or Select(bindingClass, "class") == classFilter) then
          matchedBindings[bindingId] = binding
        end
      end
    end
  end
  return matchedBindings
end

--- Retrieves the agent ID for a given C4i name.
--- @param c4iName string The C4i name to look up.
--- @return integer|nil agentId The ID of the agent if found, otherwise nil.
function GetAgentId(c4iName)
  log:trace("GetAgentId(%s)", c4iName)
  return agentIdCache:getOrSet(c4iName, function()
    local agents = Select(ParseXml(C4:GetProjectItems("AGENTS")), "systemitems", "item") or {}
    if not IsList(agents) then
      agents = { agents }
    end
    for _, agent in pairs(agents) do
      if not IsEmpty(agent) and agent.c4i == c4iName and not IsEmpty(agent.id) then
        return tointeger(agent.id)
      end
    end
    return nil
  end)
end

--- Retrieves device properties for a given device ID.
--- @param deviceId integer The ID of the device to retrieve properties for.
--- @return table<string, string> properties A table mapping property names to their values.
function GetDeviceProperties(deviceId)
  log:trace("GetDeviceProperties(%s)", deviceId)
  local strValues = SendUIRequest(deviceId, "GET_PROPERTIES_SYNC", {})
  if IsEmpty(strValues) then
    strValues = SendUIRequest(deviceId, "GET_PROPERTIES", {})
  end
  local propertiesList = Select(ParseXml(strValues), "properties", "property")
  local propertiesMap = {}
  for _, property in pairs(propertiesList or {}) do
    propertiesMap[property.name] = property.value
  end
  return propertiesMap
end

--- Sets device properties for a given device ID.
--- @param deviceId integer The ID of the device to set properties on.
--- @param properties table<string, string> A table mapping property names to their values.
--- @param onlyIfChanged? boolean If true, only update properties that have changed.
function SetDeviceProperties(deviceId, properties, onlyIfChanged)
  log:trace("SetDeviceProperties(%s, %s, %s)", deviceId, properties, onlyIfChanged)
  local currentProps = onlyIfChanged and GetDeviceProperties(deviceId) or {}
  for name, value in pairs(properties) do
    if not onlyIfChanged or currentProps[name] ~= value then
      SendToDevice(deviceId, "UPDATE_PROPERTY", { Name = name, Value = value })
    end
  end
end

--- @alias GenericCallback fun(deviceId: DeviceId, device: table, index: number): any

--- Removes device IDs that do not resolve under the property's items and optionally processes the rest with a callback.
--- This function iterates through device IDs parsed from the `propertyStr` and processes each using the optional callback.
--- If `deleteUnknownDeviceIds` is `true`, an ID that is unknown, or whose driver the property's items do not name, is
--- removed from the property list. That runs before the callback, so an ID whose callback raises stays in the property.
--- @generic T
--- @param propertyStr string The name of the property that stores the device IDs to parse.
--- @param callback? fun(deviceId: DeviceId, device: table, index: integer): T Optional callback function that processes each valid device.
--- @param deleteUnknownDeviceIds? boolean When set to `true`, deletes those device IDs from the property list.
--- @return table<DeviceId, T>|nil devices Returns a table of processed device data or `nil` if parsing fails.
--- @return table<DeviceId, true>|nil failed The IDs whose callback raised, as `ParseDeviceIdList` returns them.
function ParseDeviceIdPropertyList(propertyStr, callback, deleteUnknownDeviceIds)
  if deleteUnknownDeviceIds == nil then
    deleteUnknownDeviceIds = true
  end
  log:trace("ParseDeviceIdPropertyList(%s, <callback>, %s)", propertyStr, deleteUnknownDeviceIds)
  local properties = Select(ParseXml(C4:GetDeviceData(C4:GetDeviceID(), "properties")), "property")
  if not IsList(properties) then
    properties = { properties }
  end
  for _, property in pairs(properties) do
    if not IsEmpty(property) and property.name == propertyStr then
      if property.type ~= "DEVICE_SELECTOR" then
        log:error("Failed to parse '%s'; only DEVICE_SELECTOR properties can be parsed", propertyStr)
        return nil
      end
      local c4iNames = {}
      if not IsEmpty(property.items) and not IsEmpty(property.items.item) then
        local items = property.items.item
        if type(items) == "string" then
          items = { items }
        end
        for _, item in pairs(items) do
          if not IsEmpty(item) then
            table.insert(c4iNames, item)
          end
        end
      end
      if IsEmpty(c4iNames) then
        log:error("Failed to parse '%s'; no c4i name items were found", propertyStr)
        return nil
      end

      -- Remove any invalid devices from the property
      local currentPropertyValue = Properties[propertyStr] or ""
      if deleteUnknownDeviceIds then
        local currentPropertyValueLength = string.len(currentPropertyValue)
        local validDeviceIds = TableKeys(ParseDeviceIdList(currentPropertyValue, c4iNames))
        table.sort(validDeviceIds)
        local newPropertyValue = table.concat(validDeviceIds, ",")
        local newPropertyValueLength = string.len(newPropertyValue)
        if currentPropertyValueLength ~= newPropertyValueLength then
          UpdateProperty(propertyStr, newPropertyValue)
          currentPropertyValue = newPropertyValue
        end
      end

      return ParseDeviceIdList(currentPropertyValue, c4iNames, callback)
    end
  end
  log:error("Failed to parse '%s'; property was not found", propertyStr)
  return nil
end

--- Parses a comma-separated list of device IDs and processes them.
--- Each device ID in the list is retrieved, checked for validity, and optionally passed to a callback function for processing.
--- The `index` given to the callback is the entry's 1-based position among the non-empty entries of `deviceIdListStr`,
--- counted whether or not the entry resolves: an unresolvable ID leaves a gap rather than shifting the entries behind
--- it. The position is stable only while the list is unchanged, since removing or inserting an entry renumbers every
--- entry after it.
--- The second table holds the IDs whose callback raised. An ID in neither table did not resolve or its callback
--- returned nil, and an ID listed twice can be in both.
--- @param deviceIdListStr string The string of comma-separated device IDs.
--- @param c4iNames? string[] Optional list of C4i names to filter devices.
--- @param callback? fun(deviceId: DeviceId, device: table, index: integer): any Optional callback to process each device.
--- @return table<DeviceId, any> devices Returns a table of processed devices, keyed by device ID.
--- @return table<DeviceId, true> failed The IDs whose callback raised.
function ParseDeviceIdList(deviceIdListStr, c4iNames, callback)
  log:trace("ParseDeviceIdList(%s, %s, <callback>)", deviceIdListStr, c4iNames)
  local devices = {}
  local failed = {}
  local i = 0
  for deviceIdStr in string.gmatch(deviceIdListStr or "", "([^,]+)") do
    -- Count every entry, resolvable or not; skipping would renumber the entries behind it.
    i = i + 1
    local device = GetDevice(deviceIdStr, c4iNames)
    if device ~= nil then
      if type(callback) == "function" then
        local success, result = pcall(callback, device.deviceId, device, i)
        if success then
          devices[device.deviceId] = result
        else
          failed[device.deviceId] = true
          log:error("Error parsing ids '%s'; %s", deviceIdListStr, result)
        end
      else
        devices[device.deviceId] = device
      end
    else
      log:warn("Unknown device with id '%s'", deviceIdStr)
    end
  end
  return devices, failed
end

local xml2lua = require("xml.xml2lua")
local handler = require("xml.xmlhandler.tree")

--- Parses an XML string and converts it into a Lua table.
--- Makes use of an external XML parser library.
--- @param xmlStr string|nil The XML string to parse.
--- @return table xml A Lua table representation of the XML structure.
function ParseXml(xmlStr)
  if IsEmpty(xmlStr) then
    return {}
  end
  local h = handler:new()
  local parser = xml2lua.parser(h)
  parser:parse(xmlStr)
  return h.root
end

--- Removes unnecessary whitespace and newlines from an XML string.
--- Minifies the XML for more compact storage or processing.
--- @param s string|nil The XML string to minify.
--- @return string xml The minified XML string.
function MinifyXml(s)
  s = string.gsub(s or "", "\r?\n[ ]*", "")
  s = string.gsub(s, "^[ ]*", "")
  return s
end

--- Gets default values for all read-only properties from driver config XML.
--- Parses the driver's config XML and returns a table mapping property names
--- to their default values for all read-only, non-label properties.
--- Use this for resetting driver state without hardcoding property lists.
--- @param exclude? string[] Optional list of property names to exclude (e.g., user input fields)
--- @return table<string, string> defaults Map of property name to default value
function GetPropertyResetValues(exclude)
  local configXML = C4:GetDriverConfigInfo("config")
  if IsEmpty(configXML) then
    return {}
  end

  -- Parse the config XML
  local parsed = ParseXml("<root>" .. configXML .. "</root>")
  local propsArray = Select(parsed, "root", "properties", "property") or {}

  -- Ensure it's a list (xml2lua returns single element if only one)
  if not IsList(propsArray) then
    propsArray = { propsArray }
  end

  -- Build exclusion set for fast lookup
  local excludeSet = {}
  for _, name in ipairs(exclude or {}) do
    excludeSet[name] = true
  end

  -- Helper to get string value (handles empty table from xml parser)
  local function getString(val)
    if val == nil then
      return nil
    end
    if type(val) == "table" then
      return ""
    end
    return tostring(val)
  end

  -- Parse properties and collect read-only defaults
  local defaults = {}
  for _, prop in ipairs(propsArray) do
    local name = getString(Select(prop, "name"))
    if name and name ~= "" then
      local propType = getString(Select(prop, "type")) or ""
      local readonly = getString(Select(prop, "readonly")) == "true"
      local password = getString(Select(prop, "password")) == "true"

      -- Include only read-only, non-label, non-password, non-excluded properties
      if readonly and propType ~= "LABEL" and not password and not excludeSet[name] then
        defaults[name] = getString(Select(prop, "default")) or ""
      end
    end
  end

  return defaults
end

--- Clamps a numeric value within a specified range.
--- Adjusts numbers below `min` up to the minimum or above `max` down to the maximum.
--- @param n number|nil The number to clamp.
--- @param min? number The lower bound (optional).
--- @param max? number The upper bound (optional).
--- @return number|nil value The clamped value.
--- @overload fun(n: number, min?: number, max?: number): number
--- @overload fun(n: number, min: number, max?: number): number
--- @overload fun(n: number, min?: number, max: number): number
--- @overload fun(n: number, min: number, max: number): number
function InRange(n, min, max)
  if n == nil then
    return nil
  end
  if min ~= nil then
    n = math.max(min, n)
  end
  if max ~= nil then
    n = math.min(max, n)
  end
  return n
end

--- Rounds a number to a specified number of decimal places.
--- @param num number The number to round.
--- @param numDecimalPlaces? number The number of decimal places to retain (optional). Defaults to 0.
--- @return number value The rounded number.
function round(num, numDecimalPlaces)
  local mult = 10 ^ (numDecimalPlaces or 0)
  return math.floor(num * mult + 0.5) / mult
end

--- Rounds a number to the nearest half (0.5).
--- @param num number The number to round.
--- @return number value The number rounded to the nearest half.
function roundNearestHalf(num)
  return round(round(num * 2) / 2, 1)
end

--- Computes the number of elements in a table.
--- Works for any table type, not just array-like tables.
--- @param t table The table to measure.
--- @return integer length The number of elements in the table.
function TableLength(t)
  if type(t) ~= "table" then
    return 0
  end
  local n = 0
  for _ in pairs(t) do
    n = n + 1
  end
  return n
end

--- Retrieves all keys from a table as an array.
--- @param t table The table to extract keys from.
--- @return table keys A list of all keys in the table.
function TableKeys(t)
  if type(t) ~= "table" then
    return {}
  end
  local keys = {}
  for key, _ in pairs(t) do
    table.insert(keys, key)
  end
  return keys
end

--- Retrieves all values from a table as an array.
--- @param t table The table to extract values from.
--- @return table values A list of all values in the table.
function TableValues(t)
  if type(t) ~= "table" then
    return {}
  end
  local values = {}
  for _, value in pairs(t) do
    table.insert(values, value)
  end
  return values
end

--- Maps a function over each key-value pair in a table.
--- The function can modify both the keys and values.
--- @generic K,V,K_NEW,V_NEW
--- @param t table<K,V> The table to map over.
--- @param func fun(value: V, key?: K): V_NEW, K_NEW? Function to apply to each pair. Returns (new_value, new_key?).
--- @return table<K_NEW, V_NEW> mappedTable A new table containing the transformed pairs.
function TableMap(t, func)
  if IsEmpty(t) then
    return {}
  end
  local retValue = {}
  for k, v in pairs(t) do
    local new_v, new_k = func(v, k)
    if new_v ~= nil then
      retValue[new_k or k] = new_v
    end
  end
  return retValue
end

local comp_func_default = function(a, b)
  return a < b
end

--- Binary insert a value into a sorted table.
--- @param t table The sorted table to insert into
--- @param value any The value to insert
--- @param comp_func? (fun(a: any, b: any):boolean) Optional comparison function (optional).
--- @return number insertedIndex The index where the value was inserted
function bininsert(t, value, comp_func)
  comp_func = comp_func or comp_func_default
  local iStart, iEnd, iMid, iState = 1, #t, 1, 0
  while iStart <= iEnd do
    iMid = math.floor((iStart + iEnd) / 2)
    if comp_func(value, t[iMid]) then
      iEnd, iState = iMid - 1, 0
    else
      iStart, iState = iMid + 1, 1
    end
  end
  table.insert(t, (iMid + iState), value)
  return (iMid + iState)
end

--- Reverses the keys and values in a table.
--- Produces a new table with values as keys and keys as values.
--- @param t table The table to reverse.
--- @return table reversedTable A new table with keys and values swapped.
function TableReverse(t)
  local r = {}
  for k, v in pairs(t) do
    r[v] = k
  end
  return r
end

--- Deep copies a table, capturing nested tables and ensuring circular references are handled.
--- @generic T: table
--- @param t T|nil The table to be deep-copied.
--- @param seen? table Tracks tables already copied (internal use).
--- @return T|nil copiedTable A deep-copied version of the input table.
--- @overload fun(t: T, seen?: table): T
--- @overload fun(t: T): T
function TableDeepCopy(t, seen)
  seen = seen or {}
  if t == nil then
    return nil
  end
  if seen[t] then
    return seen[t]
  end

  local copy
  if type(t) == "table" then
    copy = {}
    seen[t] = copy

    for k, v in next, t, nil do
      copy[TableDeepCopy(k, seen)] = TableDeepCopy(v, seen)
    end
    setmetatable(copy, TableDeepCopy(getmetatable(t), seen))
  else -- number, string, boolean, etc
    copy = t
  end
  return copy
end

--- Shallow-merges keys from `overlay` onto a copy of `base`.
--- Neither input is modified. Nested tables are assigned by reference.
--- A non-table argument is treated as empty. Keys in `overlay` replace keys in `base`.
--- @param base? table Table whose keys are copied first.
--- @param overlay? table Table whose keys replace those from `base`.
--- @return table merged A new table containing the merged keys.
function TableMerge(base, overlay)
  local merged = {}
  if type(base) == "table" then
    for k, v in pairs(base) do
      merged[k] = v
    end
  end
  if type(overlay) == "table" then
    for k, v in pairs(overlay) do
      merged[k] = v
    end
  end
  return merged
end

--- Produces a list containing only unique values from the input table.
--- Removes duplicate values while maintaining the original order.
--- @param t table Array-like table to process
--- @param mapper? fun(value: any): any Optional function to map values before checking for uniqueness.
--- @return table uniqueList New table containing unique values
function UniqueList(t, mapper)
  if type(t) ~= "table" then
    return {}
  end
  if type(mapper) ~= "function" then
    mapper = function(v)
      return v
    end
  end

  local seen = {}
  local list = {}

  for _, v in ipairs(t) do
    local key = mapper(v)
    if not seen[key] then
      table.insert(list, v)
      seen[key] = true
    end
  end
  return list
end

--- Concatenates multiple lists (tables) into one.
--- The provided tables are appended sequentially.
--- @param ... table Tables to concatenate
--- @return table combinedList Combined table containing all elements
function ConcatLists(...)
  local c = {}
  for _, t in pairs({ ... }) do
    if type(t) == "table" then
      for _, v in ipairs(t) do
        table.insert(c, v)
      end
    end
  end
  return c
end

--- Sort a list in place.
--- @param t table Array-like table to sort
--- @return table sortedList The sorted table
function SortList(t)
  table.sort(t)
  return t
end

--- Checks if a given table behaves as a list (sequential integer keys).
--- Ensures there are no gaps in the indexing of the table keys.
--- @param t any Value to check
--- @return boolean isList True if the value is an array-like table
function IsList(t)
  if type(t) ~= "table" then
    return false
  end
  local i = 0
  for _ in pairs(t) do
    i = i + 1
    if t[i] == nil then
      return false
    end
  end
  return true
end

--- Checks if a given value is empty.
--- Supports strings, tables, numbers, booleans, and `nil` values.
--- @param value any The value to check.
--- @return boolean isEmpty Returns true if the value is considered empty; otherwise false.
function IsEmpty(value)
  if value == nil then
    return true
  end
  if type(value) == "string" then
    return value == ""
  end
  if type(value) == "table" then
    return next(value) == nil
  end
  if type(value) == "number" then
    return value == 0
  end
  if type(value) == "boolean" then
    return not value
  end
  return false
end

--- Finds the value in a list closest to a given number.
--- @param table table<number, number> A list of numbers to search through.
--- @param number number The target number to find the closest match for.
--- @return number|nil nearestValueIndex The index of the closest match, or `nil` if the table is empty.
--- @return number|nil nearestValue The value of the closest match, or `nil` if the table is empty.
function NearestValue(table, number)
  local smallestSoFar, smallestIndex
  for i, y in ipairs(table) do
    if not smallestSoFar or (math.abs(number - y) < smallestSoFar) then
      smallestSoFar = math.abs(number - y)
      smallestIndex = i
    end
  end
  if smallestIndex == nil then
    return nil, nil
  end
  return smallestIndex, table[smallestIndex]
end

--- Converts a value to a boolean, interpreting common truthy/falsy strings and numbers.
--- Recognizes `"true"`, `"yes"`, `"1"`, and `"on"` as truthy values.
--- @param val any The value to convert.
--- @return boolean `true` or `false` based on the input value.
function toboolean(val)
  if
    type(val) == "string"
    and (string.lower(val) == "true" or string.lower(val) == "yes" or val == "1" or string.lower(val) == "on")
  then
    return true
  elseif type(val) == "number" and val ~= 0 then
    return true
  elseif type(val) == "boolean" then
    return val
  end

  return false
end

--- Converts a value to a finite number.
--- `tonumber` passes NaN and infinity straight through, so a caller's `or`
--- fallback never fires for them.
--- @param value any The value to convert. Can be a number or a string that represents a number.
--- @return number|nil number The number when it is finite, or `nil` otherwise.
function tofinite(value)
  value = tonumber(value)
  if value == nil or value ~= value or value == math.huge or value == -math.huge then
    return nil
  end
  return value
end

--- Converts a value to a valid integer.
--- Rounds fractional numbers and validates string representations.
--- @param value any The value to convert to an integer. Can be a number or a string that represents a number.
--- @return integer|nil int Returns the rounded integer if the conversion is successful, or `nil` if the value cannot be converted.
--- @overload fun(value: number): integer
function tointeger(value)
  value = tofinite(value)
  if value == nil then
    return nil
  end
  return (value >= 0) and math.floor(value + 0.5) or math.ceil(value - 0.5)
end

--- Asserts that a value is an integer, narrowing the type from DeviceId.
--- @param value DeviceId The value to narrow.
--- @return integer int The integer value.
function assertInt(value)
  local int = tointeger(value)
  assert(int ~= nil, "expected integer, got: " .. tostring(value))
  return int
end

function tonumber_locale(str, base)
  local s
  local num
  if type(str) == "string" then
    s = str:gsub(",", ".")
    num = tonumber(s, base)
    if num == nil then
      s = str:gsub("%.", ",")
      num = tonumber(s, base)
    end
  else
    num = tonumber(str, base)
  end
  return num
end

--- Converts a value to a valid network port number.
--- Ensures the resulting number is within the range (1-65535).
--- @param value any The value to convert to a port number.
--- @return number|nil Returns the port number if valid (1-65535), or `nil` if the value is invalid.
function toport(value)
  value = tointeger(value)
  if value == nil or value <= 0 or value > 65535 then
    return nil
  else
    return value
  end
end

--- Creates a delay for a specified number of milliseconds.
--- Uses deferred objects to resolve after the delay.
--- @param ms number The duration of the delay in milliseconds.
--- @return Deferred<nil, nil> A deferred object that resolves after the delay.
function delay(ms)
  --- @type Deferred<nil, nil>
  local d = deferred.new()
  if IsEmpty(ms) or ms <= 0 then
    return d:resolve(nil)
  end

  SetTimer(C4:UUID("Random"), ms, function()
    d:resolve(nil)
  end)
  return d
end

--- Creates a deferred object that is immediately rejected with an error.
--- @generic F
--- @param err F The error to reject the deferred object with.
--- @return Deferred<any,F> rejected The rejected deferred object.
function reject(err)
  return deferred.new():reject(err)
end

--- Creates a deferred object that is immediately resolved with a value.
--- @generic T
--- @param value T|nil The value to resolve the deferred object with.
--- @return Deferred<T|nil,any> resolved The resolved deferred object.
--- @overload fun(value: T): Deferred<T, any>
function resolve(value)
  return deferred.new():resolve(value)
end

--- Escapes special characters in a string for safe use in regular expressions.
--- Handles meta-characters like `*`, `.`, `+`, and others.
--- @param x string The string to escape.
--- @return string An escaped version of the input string.
function RegexEscape(x)
  if type(x) ~= "string" or IsEmpty(x) then
    return ""
  end
  return (
    x:gsub("%%", "%%%%")
      :gsub("^%^", "%%^")
      :gsub("%$$", "%%$")
      :gsub("%(", "%%(")
      :gsub("%)", "%%)")
      :gsub("%.", "%%.")
      :gsub("%[", "%%[")
      :gsub("%]", "%%]")
      :gsub("%*", "%%*")
      :gsub("%+", "%%+")
      :gsub("%-", "%%-")
      :gsub("%?", "%%?")
  )
end

--- Convert string to hex representation for debugging
--- @param str string The string to convert
--- @return string hex The hex representation
function to_hex(str)
  if str == nil then
    return "nil"
  end
  return (str:gsub(".", function(c)
    return string.format("%02X ", string.byte(c))
  end))
end

--- Convert Fahrenheit to Celsius, rounded to 1 decimal place
--- Overrides the vendor lib function which rounds to nearest 0.5
--- @param f number Temperature in Fahrenheit
--- @return number|nil Temperature in Celsius, or nil if input is not a number
function f2c(f)
  if type(f) ~= "number" then
    return nil
  end
  local c = (f - 32) * (5 / 9)
  return round(c, 1)
end

--- Convert Celsius to Fahrenheit, rounded to 1 decimal place
--- Overrides the vendor lib function which rounds to nearest integer
--- @param c number Temperature in Celsius
--- @return number|nil Temperature in Fahrenheit, or nil if input is not a number
function c2f(c)
  if type(c) ~= "number" then
    return nil
  end
  local f = (c * (9 / 5)) + 32
  return round(f, 1)
end

--- Temperature scale spellings seen on VALUE_CHANGED and on the thermostat
--- proxy, reduced to a letter. The proxy sends "C"/"F", sensor bindings send
--- the whole word, and C4:GetTemperatureScale() returns the whole word.
--- @type table<string, string>
local TEMPERATURE_SCALES = {
  C = "C",
  CELSIUS = "C",
  F = "F",
  FAHRENHEIT = "F",
  K = "K",
  KELVIN = "K",
}

--- Reduce a scale to "C", "F" or "K", or nil when it does not name a
--- temperature (e.g. "PERCENT").
--- @param scale string|nil The scale as it appears on the wire.
--- @return string|nil letter
function TemperatureScaleLetter(scale)
  if type(scale) ~= "string" then
    return nil
  end
  return TEMPERATURE_SCALES[scale:upper()]
end

--- Convert a temperature to Celsius from the scale it was reported in.
--- @param value number The temperature.
--- @param scale string|nil The scale of `value`; not a temperature scale yields nil.
--- @return number|nil celsius
function ToCelsius(value, scale)
  if type(value) ~= "number" then
    return nil
  end
  local letter = TemperatureScaleLetter(scale)
  -- The conversions can overflow a finite input to infinity.
  if letter == "C" then
    return tofinite(value)
  elseif letter == "F" then
    return tofinite(f2c(value))
  elseif letter == "K" then
    return tofinite(round(value - 273.15, 1))
  end
  return nil
end

--- Build the VALUE_CHANGED params for a sensor binding.
---
--- A thermostat reads a bound sensor from CELSIUS, needs TIMESTAMP, and drops
--- readings older than 15 minutes; VALUE/SCALE consumers read the rest. VALUE
--- stays in the measured scale so existing consumers are unaffected.
--- A non-finite value is dropped, as a nil one is.
--- @param value number The measured value.
--- @param scale string|nil The scale of `value` (e.g. "CELSIUS", "PERCENT").
--- @return table params
function SensorValueParams(value, scale)
  if type(value) == "number" and tofinite(value) == nil then
    value = nil
  end
  local params = {
    VALUE = value,
    SCALE = scale,
    TIMESTAMP = os.time(),
  }
  local celsius = ToCelsius(value, scale)
  if celsius ~= nil then
    params.CELSIUS = celsius
    params.FAHRENHEIT = tofinite(c2f(celsius))
  end
  return params
end

--- Read a Celsius temperature out of VALUE_CHANGED params, accepting every key
--- convention in use: CELSIUS, FAHRENHEIT, or VALUE carrying a SCALE.
--- @param tParams table|nil The params as received.
--- @param defaultScale string The scale to read VALUE in when SCALE is absent
--- or blank. A thermostat proxy setpoint carries CELSIUS, FAHRENHEIT and KELVIN
--- together, so only a bare VALUE, as a sensor binding sends, reaches it.
--- @return number|nil celsius
function CelsiusFromParams(tParams, defaultScale)
  -- tonumber parses "nan" and "1e999" as non-finite numbers, not nil.
  local celsius = tofinite(tonumber_expect_period(Select(tParams, "CELSIUS")))
  if celsius ~= nil then
    return celsius
  end
  local fahrenheit = tofinite(tonumber_expect_period(Select(tParams, "FAHRENHEIT")))
  if fahrenheit ~= nil then
    return ToCelsius(fahrenheit, "F")
  end
  local value = tofinite(tonumber_expect_period(Select(tParams, "VALUE")))
  if value == nil then
    return nil
  end
  -- Select yields the empty string, not nil, for a SCALE key sent blank, and ""
  -- is truthy; `or` alone would read VALUE in a scale that names nothing.
  local scale = Select(tParams, "SCALE")
  if IsEmpty(scale) then
    scale = defaultScale
  end
  return ToCelsius(value, scale)
end

--------------------------------------------------------------------------------
-- Binary-safe serialization
--------------------------------------------------------------------------------

--- Marker key for base64-encoded binary strings.
--- Using an unlikely key to avoid collisions with real data.
local BINARY_MARKER = "__b64"

--- Sentinel value for nil (since Lua tables can't store nil values).
local NIL_SENTINEL = "__null__"

--- JSON has no NaN or infinity literal. JSON.lua emits `null` for a NaN, which
--- decodes to a Lua `nil` indistinguishable from a key that was never set, and
--- `1e+9999` for the infinities, which is out of range for a double and so is
--- parser-dependent on the far side of a driver-to-driver hop. They travel as
--- sentinels instead, like NIL_SENTINEL.
local NAN_SENTINEL = "__nan__"
local POS_INF_SENTINEL = "__inf__"
local NEG_INF_SENTINEL = "__-inf__"

--- Check if a byte is binary (unsafe for transport).
--- Safe: 0x09 (tab), 0x0A (LF), 0x0D (CR), 0x20-0x7E (printable ASCII)
--- @param b number The byte value
--- @return boolean isBinary True if the byte is binary/unsafe
local function isBinaryByte(b)
  if b <= 8 then
    return true
  end -- 0x00-0x08
  if b == 11 or b == 12 then
    return true
  end -- 0x0B, 0x0C
  if b >= 14 and b <= 31 then
    return true
  end -- 0x0E-0x1F
  if b >= 127 then
    return true
  end -- 0x7F-0xFF
  return false
end

--- Check if a string contains binary data that needs encoding.
--- Catches null bytes (truncated by C4 proxy), control chars, and high bytes.
--- @param s string The string to check
--- @return boolean needsEncoding True if the string contains binary data
local function needsBase64(s)
  for i = 1, #s do
    if isBinaryByte(string.byte(s, i)) then
      return true
    end
  end
  return false
end

--- Recursively encode binary strings in a table for safe JSON serialization.
--- Strings containing binary data are wrapped as {__b64 = "base64data"}.
--- nil values are converted to a sentinel string.
--- @param value any The value to process
--- @return any encoded The processed value with binary strings wrapped
local function encodeBinaryStrings(value)
  if value == nil then
    return NIL_SENTINEL
  end
  local t = type(value)
  if t == "number" then
    if value ~= value then
      return NAN_SENTINEL
    elseif value == math.huge then
      return POS_INF_SENTINEL
    elseif value == -math.huge then
      return NEG_INF_SENTINEL
    end
  end
  if t == "string" then
    -- Encode if binary OR if it equals a sentinel (to avoid collision)
    if
      needsBase64(value)
      or value == NIL_SENTINEL
      or value == NAN_SENTINEL
      or value == POS_INF_SENTINEL
      or value == NEG_INF_SENTINEL
    then
      return { [BINARY_MARKER] = C4:Base64Encode(value) }
    end
    return value
  elseif t == "table" then
    local result = {}
    for k, v in pairs(value) do
      result[k] = encodeBinaryStrings(v)
    end
    return result
  else
    return value
  end
end

--- Recursively decode binary strings in a table after JSON deserialization.
--- Unwraps {__b64 = "base64data"} back to original binary strings.
--- Converts sentinel values back to nil.
--- @param value any The value to process
--- @return any decoded The processed value with binary strings unwrapped
local function decodeBinaryStrings(value)
  if value == NIL_SENTINEL then
    return nil
  end
  if value == NAN_SENTINEL then
    return 0 / 0
  end
  if value == POS_INF_SENTINEL then
    return math.huge
  end
  if value == NEG_INF_SENTINEL then
    return -math.huge
  end
  if type(value) ~= "table" then
    return value
  end
  -- Check if this is a binary marker wrapper
  local b64 = value[BINARY_MARKER]
  if b64 ~= nil and type(b64) == "string" then
    -- This is a wrapped binary string, decode it
    return C4:Base64Decode(b64)
  end
  -- Regular table, recurse into children
  local result = {}
  for k, v in pairs(value) do
    result[k] = decodeBinaryStrings(v)
  end
  return result
end

--- Wrapper key for serialized values.
--- Using a short key to minimize overhead.
local WRAPPER_KEY = "__v"

--- Binary-safe serialization for any value.
--- Wraps the value in a container, encodes binary strings, then JSON + base64 encodes.
--- Handles tables, strings (binary or plain), numbers, booleans, and nil uniformly.
--- Use DeserializeSafe to decode.
--- @param value any The value to serialize
--- @return string serialized The serialized string
function SerializeSafe(value)
  local wrapped = { [WRAPPER_KEY] = encodeBinaryStrings(value) }
  return C4:Base64Encode(JSON:encode(wrapped))
end

--- Binary-safe deserialization that reverses SerializeSafe.
--- Detects and decodes values serialized by SerializeSafe.
--- Returns the original value if it wasn't serialized by SerializeSafe.
--- @param serialized any The serialized string from SerializeSafe
--- @return any value The deserialized value with binary strings restored
function DeserializeSafe(serialized)
  if type(serialized) ~= "string" then
    return serialized
  end
  local decoded = C4:Base64Decode(serialized)
  if decoded == "" then
    return serialized -- invalid base64, not ours
  end
  local success, wrapped = pcall(JSON.decode, JSON, decoded)
  if not success or type(wrapped) ~= "table" or wrapped[WRAPPER_KEY] == nil then
    return serialized -- not ours
  end
  return decodeBinaryStrings(wrapped[WRAPPER_KEY])
end
