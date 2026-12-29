-- Other devices' variables as Director treats them, as measured on a controller (OS 4.3.0), for the tests of what a
-- driver hears. A listener hears the value as it registers, then each change. A variable taken away and added back
-- fires OnVariableAdded while it is still empty, then holds its value; one of a rebuilt proxy already holds its value.
-- Its old listener hears nothing more, and a new one is refused until the old one is let go. A listener for a variable
-- that isn't there is refused.

local Fake = {}

--- Take over C4's variable listeners for the devices ShimSetDevices holds.
--- @param devices table<integer, table> As ShimSetDevices takes them.
function Fake.install(devices)
  ShimSetDevices(devices)
  local held, hears, events = {}, {}, {}

  local function key(deviceId, variableId)
    return deviceId .. ":" .. variableId
  end

  local function variable(deviceId, variableId)
    return ((devices[deviceId] or {}).variables or {})[tostring(variableId)]
  end

  function C4:RegisterSystemEvent(id)
    events[id] = true
  end

  function C4:UnregisterSystemEvent(id)
    events[id] = nil
  end

  function C4:RegisterVariableListener(deviceId, variableId)
    local at = key(deviceId, variableId)
    if held[at] or not variable(deviceId, variableId) then
      return false
    end
    held[at], hears[at] = true, true
    OnWatchedVariableChanged(deviceId, variableId, variable(deviceId, variableId).value)
    return true
  end

  function C4:UnregisterVariableListener(deviceId, variableId)
    held[key(deviceId, variableId)], hears[key(deviceId, variableId)] = nil, nil
  end

  local director = {}

  --- @return boolean listening Whether a change would be heard.
  function director.listening(deviceId, variableId)
    return hears[key(deviceId, variableId)] == true
  end

  function director.set(deviceId, variableId, value)
    local entry = variable(deviceId, variableId)
    if entry.value ~= value then
      entry.value = value
      if hears[key(deviceId, variableId)] then
        OnWatchedVariableChanged(deviceId, variableId, value)
      end
    end
  end

  --- A variable is added, or taken away and added back.
  --- @param value string What it holds as OnVariableAdded fires.
  local function added(deviceId, variableId, value)
    local variables = devices[deviceId].variables
    local old = variables[tostring(variableId)]
    variables[tostring(variableId)] = { name = old and old.name or ("VAR" .. variableId), value = value }
    hears[key(deviceId, variableId)] = nil
    if events[C4SystemEvents.OnVariableAdded] then
      OnSystemEvent(
        string.format(
          '<c4soap async="1" name="OnVariableAdded" result="0"><param name="iddevice" type="ulong">%d</param>'
            .. '<param name="idvariable" type="ulong">%d</param></c4soap>',
          deviceId,
          variableId
        )
      )
    end
  end

  --- A driver adds its own variable, or deletes it and adds it back.
  --- @param value string What it holds once added.
  function director.add(deviceId, variableId, value)
    added(deviceId, variableId, "")
    director.set(deviceId, variableId, value)
  end

  --- Director rebuilds a proxy, and with it the variable.
  --- @param value string What it holds until its driver reports.
  function director.rebuild(deviceId, variableId, value)
    added(deviceId, variableId, value)
  end

  return director
end

return Fake
