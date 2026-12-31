-- A blind driver for the tests of lib.blind: the proxy on binding 5001, and a device on binding 5002
-- that takes the library's commands and pushes its state as UPDATE_STATE. What a real driver adds
-- (its transport, its DriverCentral build) is left out; what the proxy is told is the library's.

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local Blind = require("lib.blind")

local PROXY_BINDING = 5001
local DEVICE_BINDING = 5002

local connected = false

local blind = Blind.new(PROXY_BINDING, {
  send = function(command)
    SendToProxy(DEVICE_BINDING, "ENTITY_COMMAND", { body = SerializeSafe(command) })
  end,
  refresh = function()
    SendToProxy(DEVICE_BINDING, "REFRESH_STATE", {}, "NOTIFY")
  end,
})

function OnDriverInit()
  gInitialized = false
  connected = false
end

function OnDriverLateInit()
  if not CheckMinimumVersion("Driver Status") then
    return
  end
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true
  blind:load()
  UpdateProperty("Driver Status", "Disconnected")
  SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = false }, "NOTIFY")
  SendToProxy(DEVICE_BINDING, "REFRESH_STATE", {}, "NOTIFY")
end

function OPC.Driver_Status()
  if not gInitialized then
    UpdateProperty("Driver Status", "Initializing", false)
  end
end

local DIRECTIONS = { No = "normal", Yes = "reversed", ["Level Only"] = "level" }

function OPC.Reverse_Direction(propertyValue)
  blind:setDirection(DIRECTIONS[propertyValue] or "normal")
end

local function proxyCommand(idBinding, strCommand, tParams)
  if idBinding == PROXY_BINDING then
    blind:command(strCommand, tParams or {})
  end
end

for _, cmd in ipairs({ "SET_LEVEL_TARGET", "STOP", "OPEN", "CLOSE", "UP", "DOWN" }) do
  RFP[cmd] = proxyCommand
end

function RFP.UPDATE_DISCONNECT(idBinding)
  if idBinding ~= DEVICE_BINDING then
    return
  end
  connected = false
  blind:offline()
  UpdateProperty("Driver Status", "Disconnected")
  SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = false }, "NOTIFY")
end

function RFP.UPDATE_STATE(idBinding, _, tParams)
  if idBinding ~= DEVICE_BINDING or not gInitialized then
    return
  end
  local entity = DeserializeSafe(Select(tParams, "entity"))
  local state = DeserializeSafe(Select(tParams, "state"))
  if IsEmpty(entity) or IsEmpty(state) then
    return
  end
  if not connected then
    connected = true
    UpdateProperty("Driver Status", "Connected")
    SendToProxy(PROXY_BINDING, "ONLINE_CHANGED", { STATE = true }, "NOTIFY")
  end
  blind:declare(entity)
  local refused = tointeger(Select(tParams, "refused"))
  if refused then
    local unsupported = Select(tParams, "unsupported")
    blind:refused(refused, unsupported == true or unsupported == "true")
  end
  blind:report({
    level = Select(state, "level"),
    target = Select(state, "target"),
    moving = Select(state, "moving"),
    partWay = Select(state, "partWay"),
    answer = Select(tParams, "change") ~= "report",
  })
end

OBC[DEVICE_BINDING] = function(_, _, bIsBound)
  blind:bound()
  if bIsBound then
    if gInitialized then
      SendToProxy(DEVICE_BINDING, "REFRESH_STATE", {}, "NOTIFY")
    end
    return
  end
  RFP.UPDATE_DISCONNECT(DEVICE_BINDING, "UPDATE_DISCONNECT")
end
