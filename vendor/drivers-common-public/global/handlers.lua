-- Copyright 2026 Snap One, LLC. All rights reserved.
--
-- LOCAL FORK of Snap One's drivers-common-public handlers module, upstream Handlers 37.
-- Re-vendoring from upstream silently drops everything listed here, in every repo the
-- template renders. Keep this list current.
--
-- Deltas against upstream Handlers 37:
--   1. Metrics are removed.
--   2. Every dispatcher calls its handler through xpcall with debug.traceback and
--      reports a failure to ON_HANDLER_ERROR when a driver sets it, printing it only
--      when none is set. lib/logging.lua sets one in every driver.
--   3. OnPropertyChanged turns each run of non-alphanumerics in the name into one "_"
--      and trims the ends, before the debug line. Upstream only replaces whitespace;
--      handlers such as OPC.Scan_Duration_seconds depend on this.
--   4. OnWatchedVariableChanged returns quietly when no listener is registered, where
--      upstream prints an error for every change; a listener that is not a function
--      reports "Callback failed" rather than "Callback not available".
--   5. OnDeviceEvent and OnWatchedVariableChanged name the device with
--      GetDeviceDisplayNameOrId (lib.lua). C4:GetDeviceDisplayName returns nothing for
--      Director's agents, and concatenating that threw before the handler ran.
--   6. UpdateProperty parses driver.xml's properties into PropertyConfig once per load,
--      where upstream rescans GetDriverConfigInfo("config") on every call.
--   7. UpdateProperty skips DYNAMIC_LIST validation while PropertyLists is unset.
--      Upstream indexes it unguarded, so such an update threw before any
--      UpdatePropertyList call.
--
-- test/test_dispatch.lua covers 2, 3, 5, 6 and 7.

require("drivers-common-public.global.lib")

COMMON_HANDLERS_VER = 37

do -- define globals
  DEBUG_RFN = false
  SSDP = SSDP
  WebSocket = WebSocket

  --- Global error hook called when a handler pcall fails.
  --- Set this to a function(source, error) to capture errors externally.
  --- @type fun(source: string, error: string)|nil
  ON_HANDLER_ERROR = ON_HANDLER_ERROR
end

--[[ Inbound Driver Functions:

		-- ExecuteCommand (strCommand, tParams)
		FinishedWithNotificationAttachment ()
		GetNotificationAttachmentURL ()
		GetNotificationAttachmentFile ()
		GetNotificationAttachmentBytes ()
		GetPrivateKeyPassword (idBinding, nPort)
		ListEvent (strEvent, param1, param2)
		ListMIBReceived (strCommand, nCount, tParams)
		ListNewControl (strContainer, strNavID, idDevice, tParams)
		ListNewList (nListID, nItemCount, strName, nIndex, strContainer, strCategory, strNavID)
		--OnBindingChanged (idBinding, strClass, bIsBound, otherDeviceID, otherBindngID)
		--OnConnectionStatusChanged (idBinding, nPort, strStatus)
		OnDriverDestroyed () -- in MSP
		OnDriverInit ()		 -- in MSP
		OnDriverLateInit ()	 -- in MSP
		OnDriverRemovedFromProject ()
		--OnDeviceEvent (firingDeviceId, eventId)
		OnNetworkBindingChanged (idBinding, bIsBound)
		OnPoll (idBinding, bIsBound)
		-- OnPropertyChanged (strProperty)
		OnReflashLockGranted ()
		OnReflashLockRevoked ()
		OnServerConnectionStatusChanged (nHandle, nPort, strStatus)
		OnServerDataIn (nHandle, strData, strclientAddress, strPort)
		OnServerStatusChanged (nPort, strStatus)
		-- OnSystemEvent (event)
		OnTimerExpired (idTimer)
		-- OnVariableChanged (strVariable)
		-- OnWatchedVariableChanged (idDevice, idVariable, strValue)
		OnZigbeeOnlineStatusChanged (strStatus, strVersion, strSkew)
		OnZigbeePacketIn (strPacket, nProfileID, nClusterID, nGroupID, nSourceEndpoint, nDestinationEndpoint)
		OnZigbeePacketFailed (strPacket, nProfileID, nClusterID, nGroupID, nSourceEndpoint, nDestinationEndpoint)
		OnZigbeePacketSuccess (strPacket, nProfileID, nClusterID, nGroupID, nSourceEndpoint, nDestinationEndpoint)
		-- ReceivedAsync (ticketId, strData, responseCode, tHeaders, strError)
		-- ReceivedFromNetwork (idBinding, nPort, strData)
		-- ReceivedFromProxy (idBinding, strCommand, tParams)
		ReceivedFromSerial (idBinding, strData)
		--TestCondition (strConditionName, tParams)
		--UIRequest (strCommand, tParams)


		DoPersistSave ()
		SetProperty ()
		SetGlobal ()

		OnBindingValidate (idBinding, strClass)

		OnUsbSerialDeviceOnline (idDevice, strManufacturer, strProduct, strSerialNum, strHostname, nFirstPort, nNumPorts)
		OnUsbSerialDeviceOffline ()

		Attach ()
		OnEndDebugSession ()

]]

--[[ C4 System Events (from C4SystemEvents global) - valid values for OSE keys
	1	OnAll
	2	OnAlive
	3	OnProjectChanged
	4	OnProjectNew
	5	OnProjectLoaded
	6	OnPIP
	7	OnItemAdded
	8	OnItemNameChanged
	9	OnItemDataChanged
	10	OnDeviceDataChanged
	11	OnItemRemoved
	12	OnItemMoved
	13	OnDriverAdded
	14	OnDeviceIdentified
	15	OnBindingAdded
	16	OnBindingRemoved
	17	OnNetworkBindingAdded
	18	OnNetworkBindingRemoved
	19	OnNetworkBindingRegistered
	20	OnNetworkBindingUnregistered
	21	OnCodeItemAdded
	22	OnCodeItemRemoved
	23	OnCodeItemMoved
	24	OnMediaInfoAdded
	25	OnMediaInfoModified
	26	OnMediaRemovedFromDevice
	27	OnMediaDataRemoved
	28	OnSongAddedToPlaylist
	29	OnSongRemovedFromPlaylist
	30	OnPhysicalDeviceAdded
	31	OnPhysicalDeviceRemoved
	32	OnDataToUI
	33	OnAccessModeChanged
	34	OnVariableAdded
	35	OnUserVariableAdded
	36	OnVariableRemoved
	37	OnVariableRenamed
	38	OnVariableChanged
	39	OnVariableBindingAdded
	40	OnVariableBindingRemoved
	41	OnVariableBindingRenamed
	42	OnVariableAddedToBinding
	43	OnVariableRemovedFromBinding
	44	OnMediaDeviceAdded
	45	OnMediaDeviceRemoved
	46	OnProjectLocked
	47	OnProjectLeaveLock
	48	OnDeviceOnline
	49	OnDeviceOffline
	50	OnSearchTypeFound
	51	OnNetworkBindingStatusChanged
	52	OnZipcodeChanged
	53	OnLatitudeChanged
	54	OnLongitudeChanged
	55	OnDeviceAlreadyIdentified
	56	OnControllerDisabled
	57	OnDeviceFirmwareChanged
	58	OnLocaleChanged
	59	OnZigbeeNodesChanged
	60	OnZigbeeZapsChanged
	61	OnZigbeeMeshChanged
	62	OnZigbeeZserverChanged
	63	OnSysmanResponse
	64	OnTimezoneChanged
	65	OnMediaSessionAdded
	66	OnMediaSessionRemoved
	67	OnMediaSessionChanged
	68	OnMediaDeviceChanged
	69	OnProjectEnterLock
	70	OnDeviceIdentifiedNoLicense
	71	OnZigBeeStickPresent
	72	OnZigBeeStickRemoved
	73	OnZigbeeNodeUpdateStatus
	74	OnZigbeeNodeUpdateSucceeded
	75	OnZigbeeNodeUpdateFailed
	76	OnZigbeeNodeOnline
	77	OnZigbeeNodeOffline
	78	OnSDDPDeviceStatus
	79	OnSDDPDeviceDiscover
	80	OnAccountInfoUpdated
	81	OnAccountInfoUpdating
	82	OnBindingEntryAdded
	83	OnBindingEntryRemoved
	84	OnProjectClear
	85	OnSystemShutDown
	86	OnSystemUpdateStarted
	87	OnDevicePreIdentify
	88	OnDeviceIdentifying
	89	OnDeviceCancelIdentify
	90	OnDirectorIPAddressChanged
	91	OnDeviceDiscovered
	92	OnDeviceUserInitiatedRemove
	93	OnDriverDisabled
	94	OnDiscoveredDeviceAdded
	95	OnDiscoveredDeviceRemoved
	96	OnDiscoveredDeviceChanged
	97	OnDeviceIPAddressChanged
	98	OnCIDRRulesChanged
	99	OnBindingEntryRenamed
	100	OnCodeItemEnabled
	101	OnCodeItemCommandUpdated
	102	OnSystemUpdateFinished
	103	OnTimeChanged
	104	OnMediaSessionDiscreteMuteChanged
	105	OnMediaSessionMuteStateChanged
	106	OnMediaSessionDiscreteVolumeChanged
	107	OnMediaSessionVolumeLevelChanged
	108	OnMediaSessionMediaInfoChanged
	109	OnMediaSessionVolumeSliderStateChanged
	110	OnScheduledEvent
	111	OnMediaSessionSliderTargetVolumeReached
	112	OnCodeItemAddedToExpression
	113	OnProjectPropertyChanged
	114	OnEventAdded
	115	OnEventModified
	116	OnEventRemoved
	117	OnZigbeeNetworkHealth
	118	OnZigbeeDuplicateMesh
	119	OnConnectionAuthorized
	120	OnAuthorizedConnectionDisconnected
	121	OnNetworkBindingAddressChanged
	122	OnProjectLoading
	123	OnProjectRestored
	124	OnZigbeeNetworkBusy
]]

do --Globals
  EC = EC or { suppressDebug = {} }
  OBC = OBC or { suppressDebug = {} }
  ODE = ODE or { suppressDebug = {} }
  OCS = OCS or { suppressDebug = {} }
  OPC = OPC or { suppressDebug = {} }
  OSE = OSE or { suppressDebug = {} }
  OVC = OVC or { suppressDebug = {} }
  OWVC = OWVC or { suppressDebug = {} }
  RFN = RFN or { suppressDebug = {} }
  RFP = RFP or { suppressDebug = {} }
  TC = TC or { suppressDebug = {} }
  UIR = UIR or { suppressDebug = {} }

  ValidVarTypes = {
    BOOL = true,
    DEVICE = true,
    FLOAT = true,
    INT = true,
    MEDIA = true,
    NUMBER = true,
    ROOM = true,
    STRING = true,
    STATE = true,
    TIME = true,
    ULONG = true,
    XML = true,
    LEVEL = true,
    LIST = true,
  }
end

function HandlerDebug(init, tParams, args)
  if not DEBUGPRINT then
    return
  end

  if type(init) ~= "table" then
    return
  end

  local output = init
  for k, v in pairs(output) do
    output[k] = "  " .. v
  end

  if type(tParams) == "table" and next(tParams) ~= nil then
    table.insert(output, "        ----PARAMS----")
    for k, v in pairs(tParams) do
      local line = string.format("  %-20s = %s", tostring(k), tostring(v))
      table.insert(output, line)
    end
  end

  if type(args) == "table" and next(args) ~= nil then
    table.insert(output, "        ----ARGS----")
    for k, v in pairs(args) do
      local line = string.format("  %-20s = %s", tostring(k), tostring(v))
      table.insert(output, line)
    end
  end

  local t, ms
  if C4.GetTime then
    t = C4:GetTime()
    ms = "." .. tostring(t % 1000)
    t = math.floor(t / 1000)
  else
    t = os.time()
    ms = ""
  end
  local s = string.format("%-21s : ", os.date("%x %X") .. ms)

  table.insert(output, 1, s)
  table.insert(output, 1, "-->")
  table.insert(output, "<--")
  output = table.concat(output, "\r\n")
  print(output)
  C4:DebugLog(output)
end

function ExecuteCommand(strCommand, tParams)
  tParams = tParams or {}

  local suppressDebug = Select(EC, "suppressDebug", strCommand)

  if not suppressDebug then
    local init = {
      "ExecuteCommand: " .. strCommand,
    }
    HandlerDebug(init, tParams)
  end

  if strCommand == "LUA_ACTION" then
    if tParams.ACTION then
      strCommand = tParams.ACTION
      tParams.ACTION = nil
    end
  end

  strCommand = string.gsub(strCommand, "%s+", "_")

  local success, ret

  local ecFunction = Select(EC, strCommand)

  if type(ecFunction) == "function" then
    success, ret = xpcall(function()
      return ecFunction(tParams)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("EC." .. strCommand, ret)
    else
      print("ExecuteCommand error: ", ret, strCommand)
    end
  elseif DEBUGPRINT then
    print("Unhandled ExecuteCommand")
  end
end

function OnBindingChanged(idBinding, strClass, bIsBound, otherDeviceId, otherBindingId)
  local suppressDebug = Select(OBC, "suppressDebug", idBinding)

  if not suppressDebug then
    local init = {
      "OnBindingChanged: " .. idBinding,
    }
    local tParams = {
      strClass = strClass,
      bIsBound = tostring(bIsBound),
      otherDeviceId = otherDeviceId,
      otherBindingId = otherBindingId,
    }
    HandlerDebug(init, tParams)
  end

  local success, ret

  local obcFunction = Select(OBC, idBinding)

  if type(obcFunction) == "function" then
    success, ret = xpcall(function()
      return obcFunction(idBinding, strClass, bIsBound, otherDeviceId, otherBindingId)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("OBC." .. idBinding, ret)
    else
      print("OnBindingChanged error: ", ret, idBinding, strClass, bIsBound, otherDeviceId, otherBindingId)
    end
  elseif DEBUGPRINT then
    print("Unhandled OnBindingChanged")
  end
end

function OnConnectionStatusChanged(idBinding, nPort, strStatus)
  local suppressDebug = Select(OCS, "suppressDebug", idBinding)

  if not suppressDebug then
    local init = {
      "OnConnectionStatusChanged: " .. idBinding,
    }
    local tParams = {
      nPort = nPort,
      strStatus = strStatus,
    }
    HandlerDebug(init, tParams)
  end

  local success, ret

  local ocsFunction = Select(OCS, idBinding)

  if type(ocsFunction) == "function" then
    success, ret = xpcall(function()
      return ocsFunction(idBinding, nPort, strStatus)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("OCS." .. idBinding, ret)
    else
      print("OnConnectionStatusChanged error: ", ret, idBinding, nPort, strStatus)
    end
  elseif DEBUGPRINT then
    print("Unhandled OnConnectionStatusChanged")
  end
end

function RegisterDeviceEvent(firingDeviceId, eventId, callback)
  if type(firingDeviceId) ~= "number" then
    firingDeviceId = tonumber(firingDeviceId)
  end
  if type(eventId) ~= "number" then
    eventId = tonumber(eventId)
  end
  if firingDeviceId == nil or eventId == nil then
    print(
      "RegisterDeviceEvent error (Invalid idDevice / idVariable): ",
      tostring(firingDeviceId),
      tostring(eventId),
      tostring(callback)
    )
    return
  end

  C4:UnregisterDeviceEvent(firingDeviceId, eventId)

  ODE[firingDeviceId] = ODE[firingDeviceId] or {}

  if type(callback) == "function" then
    ODE[firingDeviceId][eventId] = callback
    C4:RegisterDeviceEvent(firingDeviceId, eventId)
  else
    print("RegisterDeviceEvent error (callback not a function): ", firingDeviceId, eventId, callback)
  end
end

function UnregisterDeviceEvent(firingDeviceId, eventId)
  if type(firingDeviceId) ~= "number" then
    firingDeviceId = tonumber(firingDeviceId)
  end
  if type(eventId) ~= "number" then
    eventId = tonumber(eventId)
  end
  if firingDeviceId == nil or eventId == nil then
    print("UnregisterDeviceEvent error (Invalid idDevice / idVariable): ", tostring(firingDeviceId), tostring(eventId))
    return
  end

  C4:UnregisterDeviceEvent(firingDeviceId, eventId)

  if ODE and ODE[firingDeviceId] then
    ODE[firingDeviceId][eventId] = nil
  end

  if ODE[firingDeviceId] and not next(ODE[firingDeviceId]) then
    ODE[firingDeviceId] = nil
  end
end

function OnDeviceEvent(firingDeviceId, eventId)
  local suppressDebug = Select(ODE, "suppressDebug", firingDeviceId, eventId)

  if not suppressDebug then
    local init = {
      "OnDeviceEvent: " .. GetDeviceDisplayNameOrId(firingDeviceId) .. " [" .. firingDeviceId .. "]",
      eventId,
    }
    HandlerDebug(init)
  end

  local success, ret

  local odeFunction = Select(ODE, firingDeviceId, eventId)

  if type(odeFunction) == "function" then
    success, ret = xpcall(function()
      return odeFunction(firingDeviceId, eventId)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("ODE." .. firingDeviceId, ret)
    else
      print("OnDeviceEvent error: ", ret, firingDeviceId, eventId)
    end
  elseif DEBUGPRINT then
    print("Unhandled OnDeviceEvent")
  end
end

function UpdateProperty(strProperty, strValue, notifyChange)
  if type(strProperty) ~= "string" then
    print("UpdateProperty error (strProperty not string): ", tostring(strProperty), tostring(strValue))
    return
  end

  if Properties[strProperty] == nil then
    print(
      "UpdateProperty error (Property not present in Properties table): ",
      tostring(strProperty),
      tostring(strValue)
    )
    return
  end

  if strValue == nil then
    strValue = ""
  elseif type(strValue) ~= "string" then
    strValue = tostring(strValue)
  end

  -- Scanning the config on every call cost about 4 ms on a large driver.xml, which
  -- cannot change during a load, so parse its properties the first time it reads back.
  if PropertyConfig == nil then
    local configXML = C4:GetDriverConfigInfo("config")
    if type(configXML) == "string" then
      PropertyConfig = {}
      for propertyXML in XMLgCapture(configXML, "property") do
        local propertyName = XMLCapture(propertyXML, "name")
        if propertyName and PropertyConfig[propertyName] == nil then
          local propertyInfo = { type = XMLCapture(propertyXML, "type"), items = {} }
          if propertyInfo.type == "LIST" then
            for listItem in XMLgCapture(propertyXML, "item") do
              table.insert(propertyInfo.items, listItem)
            end
          elseif propertyInfo.type == "RANGED_INTEGER" or propertyInfo.type == "RANGED_FLOAT" then
            propertyInfo.minimum = tonumber(XMLCapture(propertyXML, "minimum"))
            propertyInfo.maximum = tonumber(XMLCapture(propertyXML, "maximum"))
          end
          PropertyConfig[propertyName] = propertyInfo
        end
      end
    end
  end

  local propertyInfo = PropertyConfig and PropertyConfig[strProperty]
  if propertyInfo then
    local propertyType = propertyInfo.type
    if propertyType == "LIST" then
      local valueFound = false
      for _, listItem in ipairs(propertyInfo.items) do
        if listItem == strValue then
          valueFound = true
          break
        end
      end
      if not valueFound then
        print("UpdateProperty error (Value not in list): ", tostring(strProperty), tostring(strValue))
        return
      end
    elseif propertyType == "DYNAMIC_LIST" then
      -- PropertyLists stays nil until the first UpdatePropertyList call.
      if PropertyLists and PropertyLists[strProperty] then
        local valueFound = false
        for listItem in string.gmatch(PropertyLists[strProperty] .. ",", "(.-),") do
          if listItem == strValue then
            valueFound = true
            break
          end
        end
        if not valueFound then
          print("UpdateProperty error (Value not in dynamic list): ", tostring(strProperty), tostring(strValue))
          return
        end
      end
    elseif propertyType == "RANGED_INTEGER" then
      local minValue = propertyInfo.minimum
      local maxValue = propertyInfo.maximum
      local numValue = tonumber(strValue)
      if type(numValue) ~= "number" then
        print("UpdateProperty error (Value not a number): ", tostring(strProperty), tostring(strValue))
        return
      end
      if math.floor(numValue) ~= numValue then
        print("UpdateProperty error (Value not an integer): ", tostring(strProperty), tostring(strValue))
        return
      end
      if numValue == nil or numValue < minValue or numValue > maxValue then
        print(
          "UpdateProperty error (Value out of range): ",
          tostring(strProperty),
          tostring(strValue),
          "Range: [" .. tostring(minValue) .. ", " .. tostring(maxValue) .. "]"
        )
        return
      end
    elseif propertyType == "RANGED_FLOAT" then
      local minValue = propertyInfo.minimum
      local maxValue = propertyInfo.maximum
      local numValue = tonumber(strValue)
      if type(numValue) ~= "number" then
        print("UpdateProperty error (Value not a number): ", tostring(strProperty), tostring(strValue))
        return
      end
      if numValue == nil or numValue < minValue or numValue > maxValue then
        print(
          "UpdateProperty error (Value out of range): ",
          tostring(strProperty),
          tostring(strValue),
          "Range: [" .. tostring(minValue) .. ", " .. tostring(maxValue) .. "]"
        )
        return
      end
    elseif propertyType == "COLOR_SELECTOR" then
      local red, green, blue = string.match(strValue, "(%d+),(%d+),(%d+)")
      red = tonumber(red)
      green = tonumber(green)
      blue = tonumber(blue)
      if type(red) ~= "number" or type(green) ~= "number" or type(blue) ~= "number" then
        print("UpdateProperty error (Value not an RGB triplet): ", tostring(strProperty), tostring(strValue))
        return
      end
      if red < 0 or red > 255 or green < 0 or green > 255 or blue < 0 or blue > 255 then
        print("UpdateProperty error (RGB value out of range): ", tostring(strProperty), tostring(strValue))
        return
      end
    end
  end

  if Properties[strProperty] ~= strValue then
    C4:UpdateProperty(strProperty, strValue)
  end
  if notifyChange == true then
    OnPropertyChanged(strProperty)
  end
end

function SetPropertyVisible(property, visible)
  if type(property) ~= "string" then
    print("SetPropertyVisible error (property not string): ", tostring(property), tostring(visible))
    return
  end

  if Properties[property] == nil then
    print(
      "SetPropertyVisible error (Property not present in Properties table): ",
      tostring(property),
      tostring(visible)
    )
    return
  end

  visible = GetTruthy(visible)

  if PropertyVisibility == nil then
    PropertyVisibility = {}
  end

  if PropertyVisibility[property] ~= visible then
    C4:SetPropertyAttribs(property, visible and 0 or 1)
    PropertyVisibility[property] = visible
  end
end

function UpdatePropertyList(strProperty, strValue, notifyChange)
  if type(strProperty) ~= "string" then
    print("UpdatePropertyList error (strProperty not string): ", tostring(strProperty), tostring(strValue))
    return
  end

  if Properties[strProperty] == nil then
    print(
      "UpdatePropertyList error (Property not present in Properties table): ",
      tostring(strProperty),
      tostring(strValue)
    )
    return
  end

  if strValue == nil then
    strValue = ""
  elseif type(strValue) == "table" then
    table.sort(strValue)
    strValue = table.concat(strValue, ",")
  elseif type(strValue) ~= "string" then
    strValue = tostring(strValue)
  end

  if PropertyLists == nil then
    PropertyLists = {}
  end

  if PropertyLists[strProperty] ~= strValue then
    C4:UpdatePropertyList(strProperty, strValue)
    PropertyLists[strProperty] = strValue
  end
  if notifyChange == true then
    OnPropertyChanged(strProperty)
  end
end

function OnPropertyChanged(strProperty)
  local value = Properties[strProperty]
  if type(value) ~= "string" then
    value = ""
  end

  local suppressDebug = Select(OPC, "suppressDebug", strProperty)

  strProperty = string.gsub(strProperty, "%W", "_")
  strProperty = string.gsub(strProperty, "[_]+", "_")
  strProperty = string.gsub(strProperty, "^[_| ]+", "")
  strProperty = string.gsub(strProperty, "[_| ]+$", "")

  if not suppressDebug then
    local init = {
      "OnPropertyChanged: " .. strProperty,
      value,
    }
    HandlerDebug(init)
  end

  local success, ret

  local opcFunction = Select(OPC, strProperty)

  if type(opcFunction) == "function" then
    success, ret = xpcall(function()
      return opcFunction(value)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("OPC." .. strProperty, ret)
    else
      print("OnPropertyChanged error: ", ret, strProperty, value)
    end
  elseif DEBUGPRINT then
    print("Unhandled OnPropertyChanged")
  end
end

function OnSystemEvent(event)
  local eventName = string.match(event, '.-name="(.-)"')

  if eventName == "OnDataToUI" then
    local luaOutputString = "<devicecommand><command>LUA_OUTPUT</command>"
    local isLuaOutput = string.match(event, luaOutputString)
    if isLuaOutput then
      return
    end
  end

  local suppressDebug = Select(OSE, "suppressDebug", eventName)

  if not suppressDebug then
    local init = {
      "OnSystemEvent: " .. eventName,
      event,
    }
    HandlerDebug(init)
  end

  local success, ret

  local safeEventName = string.gsub(eventName, "%s+", "_")
  local oseFunction = Select(OSE, safeEventName)

  if type(oseFunction) == "function" then
    success, ret = xpcall(function()
      return oseFunction(event)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("OSE." .. eventName, ret)
    else
      print("OnSystemEvent error: ", ret, eventName, event)
    end
  elseif DEBUGPRINT then
    print("Unhandled OnSystemEvent")
  end
end

function AddVariable(strVariable, strValue, varType, readOnly, hidden)
  if type(strVariable) ~= "string" then
    print("AddVariable error (Invalid strVariable): ", tostring(strVariable), type(strVariable))
    return
  end

  if type(varType) ~= "string" then
    print("AddVariable error (varType not string): ", tostring(varType), type(varType))
    return
  end

  if not ValidVarTypes[varType] then
    print("AddVariable error (Invalid varType): ", tostring(varType))
    return
  end

  if type(strValue) == "boolean" then
    strValue = (strValue and "1") or "0"
  elseif type(strValue) ~= "string" then
    strValue = tostring(strValue)
  end

  if Variables[strVariable] then
    SetVariable(strVariable, strValue)
    return
  end

  if readOnly ~= true then
    readOnly = false
  end

  if hidden ~= true then
    hidden = false
  end

  C4:AddVariable(strVariable, strValue, varType, readOnly, hidden)
end

function SetVariable(strVariable, strValue, notifyChange)
  if type(strVariable) ~= "string" then
    print("AddVariable error (Invalid strVariable): ", tostring(strVariable), type(strVariable))
    return
  end

  if strValue == nil then
    print("SetVariable error (Invalid strValue): nil")
    return
  end

  if type(strValue) == "boolean" then
    strValue = (strValue and "1") or "0"
  elseif type(strValue) ~= "string" then
    strValue = tostring(strValue)
  end

  if Variables[strVariable] ~= strValue then
    C4:SetVariable(strVariable, strValue)
  end
  if notifyChange == true then
    OnVariableChanged(strVariable)
  end
end

function OnVariableChanged(strVariable, variableId)
  local value = Variables[strVariable]
  if value == nil then
    value = ""
  end

  local suppressDebug = Select(OVC, "suppressDebug", strVariable) or Select(OVC, "suppressDebug", variableId)

  if not suppressDebug then
    local init = {
      "OnVariableChanged: " .. strVariable .. " [" .. tostring(variableId) .. "]",
      value,
    }
    HandlerDebug(init)
  end

  strVariable = string.gsub(strVariable, "%s+", "_")

  local success, ret

  local ovcStrVarFunction = Select(OVC, strVariable)
  local ovcVarIdFunction = Select(OVC, variableId)

  if type(ovcStrVarFunction) == "function" then
    success, ret = xpcall(function()
      return ovcStrVarFunction(value)
    end, debug.traceback)
  elseif type(ovcVarIdFunction) == "function" then
    success, ret = xpcall(function()
      return ovcVarIdFunction(value)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("OVC." .. strVariable, ret)
    else
      print("OnVariableChanged error: ", ret, strVariable, value)
    end
  elseif DEBUGPRINT then
    print("Unhandled OnVariableChanged")
  end
end

function RegisterVariableListener(idDevice, idVariable, callback)
  if idDevice == nil or idVariable == nil then
    print(
      "RegisterVariableListener error (Invalid idDevice / idVariable): ",
      tostring(idDevice),
      tostring(idVariable),
      tostring(callback)
    )
    return
  end

  C4:UnregisterVariableListener(idDevice, idVariable)

  OWVC[idDevice] = OWVC[idDevice] or {}

  if type(callback) == "function" then
    OWVC[idDevice][idVariable] = callback
    C4:RegisterVariableListener(idDevice, idVariable)
  else
    print("RegisterVariableListener error (callback not a function): ", idDevice, idVariable, callback)
  end
end

function UnregisterVariableListener(idDevice, idVariable)
  if idDevice == nil or idVariable == nil then
    print(
      "UnregisterVariableListener error (Invalid idDevice / idVariable): ",
      tostring(idDevice),
      tostring(idVariable)
    )
    return
  end

  C4:UnregisterVariableListener(idDevice, idVariable)

  if OWVC and OWVC[idDevice] then
    OWVC[idDevice][idVariable] = nil
  end

  if OWVC[idDevice] and not next(OWVC[idDevice]) then
    OWVC[idDevice] = nil
  end
end

function OnWatchedVariableChanged(idDevice, idVariable, strValue)
  local suppressDebug = Select(OWVC, "suppressDebug", idDevice, idVariable)

  if not suppressDebug then
    local init = {
      "OnWatchedVariableChanged: " .. GetDeviceDisplayNameOrId(idDevice) .. " [" .. idDevice .. "]",
    }
    local varName = Select(C4:GetDeviceVariables(idDevice), tostring(idVariable), "name") or ""
    varName = varName .. " [" .. idVariable .. "]"

    local tParams = {
      [varName] = strValue,
    }
    HandlerDebug(init, tParams)
  end

  local handler = OWVC and OWVC[idDevice] and OWVC[idDevice][idVariable]
  if not handler then
    return
  end

  local success, ret

  if type(handler) == "function" then
    success, ret = xpcall(function()
      return handler(idDevice, idVariable, strValue)
    end, debug.traceback)
  else
    success = false
    local err = ""
    if type(ret) == "string" then
      err = "; " .. ret
    end
    ret = "Callback failed for registered variable" .. err
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("OWVC." .. idDevice, ret)
    else
      print("OnWatchedVariableChanged error: ", ret, idDevice, idVariable, strValue)
    end
  end
end

function ReceivedFromNetwork(idBinding, nPort, strData)
  local suppressDebug = Select(RFN, "suppressDebug", idBinding)
    or Select(SSDP, "SearchTargets", idBinding)
    or (Select(WebSocket, "Sockets", idBinding) and not DEBUG_WEBSOCKET)

  suppressDebug = suppressDebug and not DEBUG_RFN

  if not suppressDebug then
    local init = {
      "ReceivedFromNetwork: " .. idBinding,
    }
    local tParams = {
      nPort = nPort,
      dataLen = #strData,
      data = (DEBUG_RFN and strData) or nil,
    }
    HandlerDebug(init, tParams)
  end

  local success, ret

  local rfnFunction = Select(RFN, idBinding)

  if type(rfnFunction) == "function" then
    success, ret = xpcall(function()
      return rfnFunction(idBinding, nPort, strData)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("RFN." .. idBinding, ret)
    else
      print("ReceivedFromNetwork error: ", ret, idBinding, nPort, strData)
    end
  elseif DEBUGPRINT then
    print("Unhandled ReceivedFromNetwork")
  end
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
  strCommand = strCommand or ""
  tParams = tParams or {}
  local args = {}
  if tParams.ARGS then
    local parsedArgs = C4:ParseXml(tParams.ARGS)
    for _, v in pairs(parsedArgs.ChildNodes) do
      args[v.Attributes.name] = v.Value
    end
    tParams.ARGS = nil
  end

  local suppressDebug = Select(RFP, "suppressDebug", idBinding, strCommand)

  if not suppressDebug then
    local init = {
      "ReceivedFromProxy: " .. idBinding,
      strCommand,
    }
    HandlerDebug(init, tParams, args)
  end

  local success, ret

  local rfpCommandFunction = Select(RFP, strCommand)
  local rfpBindingFunction = Select(RFP, idBinding)

  if type(rfpCommandFunction) == "function" then
    success, ret = xpcall(function()
      return rfpCommandFunction(idBinding, strCommand, tParams, args)
    end, debug.traceback)
  elseif type(rfpBindingFunction) == "function" then
    success, ret = xpcall(function()
      return rfpBindingFunction(idBinding, strCommand, tParams, args)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("RFP." .. strCommand, ret)
    else
      print("ReceivedFromProxy error: ", ret, idBinding, strCommand)
    end
  elseif DEBUGPRINT then
    print("Unhandled ReceivedFromProxy")
  end
end

function TestCondition(strConditionName, tParams)
  strConditionName = strConditionName or ""
  tParams = tParams or {}

  local suppressDebug = Select(TC, "suppressDebug", strConditionName)

  if not suppressDebug then
    local init = {
      "TestCondition: " .. strConditionName,
    }
    HandlerDebug(init, tParams)
  end

  local success, ret

  local tcFunction = Select(TC, strConditionName)

  if type(tcFunction) == "function" then
    success, ret = xpcall(function()
      return tcFunction(strConditionName, tParams)
    end, debug.traceback)
  end

  if success == true then
    return ret
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("TC." .. strConditionName, ret)
    else
      print("TestCondition error: ", ret, strConditionName)
    end
  elseif DEBUGPRINT then
    print("Unhandled TestCondition")
  end
end

function UIRequest(strCommand, tParams)
  strCommand = strCommand or ""
  tParams = tParams or {}

  local suppressDebug = Select(UIR, "suppressDebug", strCommand)

  if not suppressDebug then
    local init = {
      "UIRequest: " .. strCommand,
    }
    HandlerDebug(init, tParams)
  end

  local success, ret

  local uirFunction = Select(UIR, strCommand)

  if type(uirFunction) == "function" then
    success, ret = xpcall(function()
      return uirFunction(tParams)
    end, debug.traceback)
  end

  if success == true then
    -- The return value from UIRequest has to be valid XML for it not to trigger
    -- a potential automatic fallthrough to ExecuteCommand
    if type(ret) == "string" then
      -- let's hope this this is XML!
      return ret
    else
      return XMLTag("result", "success")
    end
  elseif success == false then
    if ON_HANDLER_ERROR then
      ON_HANDLER_ERROR("UIR." .. strCommand, ret)
    else
      print("UIRequest Lua error: ", strCommand, ret)
    end
  elseif DEBUGPRINT then
    print("Unhandled UIRequest")
  end
end
