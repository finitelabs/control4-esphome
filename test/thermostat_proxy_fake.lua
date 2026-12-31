--- A fake thermostatV2 proxy for tests of a thermostat driver. It records every notify to the proxy, and models
--- what the proxy does with them:
--- - CONNECTION sets the proxy's connected state only when CONNECTED is a string; a boolean leaves it unset.
--- - Its SCALE variable (1100) holds the bare letter "F" until a scale is told or chosen, then the whole word.
---   SCALE_CHANGED rewrites it, and a listener on it hears the rewrite.
--- - During a load the proxy's device is not yet bound and its variables can't be read, for `unreadableMs`.
--- - A Navigator scale change rewrites 1100 and sends no command.
--- - In a Fahrenheit display a setpoint command carries FAHRENHEIT as set, CELSIUS rounded to a whole degree, and
---   KELVIN.
--- - Each CONNECTION true is answered with SET_PRESETS (the presets it holds) and an empty SET_EVENTS.
--- - It takes no hold mode beyond Off until ALLOWED_HOLD_MODES_CHANGED.
--- - Its fan and humidity mode lists are driver.xml's fan_modes and humidity_modes until a non-empty
---   ALLOWED_FAN_MODES_CHANGED or ALLOWED_HUMIDITY_MODES_CHANGED replaces them. An empty one changes nothing.
--- - A driver update blanks its variables, HVAC_STATE (1107) among them, but not the state it holds: an
---   HVAC_STATE_CHANGED that repeats that state changes nothing, and FORCE_INFO writes the variable from it.
---
--- It is the driver's library-independent view of the proxy: it knows no lib.thermostat internals.

local P = {}

P.PROXY = 5001
--- The proxy's own device id.
P.PROXY_DEVICE = 7101
--- The proxy's SCALE variable.
P.SCALE_VARIABLE = 1100
--- The proxy's HVAC_STATE variable.
P.HVAC_STATE_VARIABLE = 1107

--- @class ThermostatFakeProxy
--- @field clock table
--- @field notes { cmd: string, params: table<string, any> }[] Every notify, in order.
--- @field vars table<string, string> The proxy's variables.
--- @field connected boolean|nil
--- @field hvacState string|nil The HVAC state it holds.
--- @field scale "C"|"F"|nil The scale last told.
--- @field caps table<string, string> The dynamic capabilities, merged.
--- @field holdModes string[]|nil
--- @field modes table<"fan"|"humidity", string[]> The fan and humidity mode lists told, once told.
--- @field presets string What SET_PRESETS carries at each connection.
--- @field unreadableUntil integer|nil
--- @field prior { send: function, bound: function, variable: function } The C4 methods it replaced.
local Proxy = {}
Proxy.__index = Proxy

--- Install the fake. opts.variables seeds the proxy's variables, as after a restart; opts.project is the
--- project's scale; opts.unreadableMs is how long the proxy can't be read from now; opts.hvacState is the HVAC state
--- it holds from before, as after a driver update.
--- @param clock table
--- @param opts { variables: table<integer, string>|nil, project: string|nil, unreadableMs: integer|nil, presets: string|nil, hvacState: string|nil }|nil
--- @return ThermostatFakeProxy
function P.install(clock, opts)
  opts = opts or {}
  local p =
    setmetatable({ clock = clock, notes = {}, vars = {}, caps = {}, modes = {}, presets = opts.presets or "" }, Proxy)
  p.hvacState = opts.hvacState
  for id, value in pairs(opts.variables or {}) do
    p.vars[tostring(id)] = value
  end
  p.vars[tostring(P.SCALE_VARIABLE)] = p.vars[tostring(P.SCALE_VARIABLE)] or "F"
  if opts.unreadableMs then
    p.unreadableUntil = clock.now() + opts.unreadableMs
  end
  ShimSetTemperatureScale(opts.project or "FAHRENHEIT")
  p.prior = {
    send = C4.SendToProxy,
    bound = C4.GetBoundConsumerDevices,
    variable = C4.GetDeviceVariable,
  }
  C4.SendToProxy = function(self, id, cmd, params, ...)
    if tonumber(id) == P.PROXY then
      p:_heard(cmd, params)
    end
    return p.prior.send(self, id, cmd, params, ...)
  end
  C4.GetBoundConsumerDevices = function(self, deviceId, binding)
    if tonumber(binding) == P.PROXY then
      if p:_unreadable() then
        return nil
      end
      return { [P.PROXY_DEVICE] = "Thermostat" }
    end
    return p.prior.bound(self, deviceId, binding)
  end
  C4.GetDeviceVariable = function(self, deviceId, variable)
    if tonumber(deviceId) == P.PROXY_DEVICE then
      if p:_unreadable() then
        error("the proxy's variables can't be read yet")
      end
      return p.vars[tostring(variable)]
    end
    return p.prior.variable(self, deviceId, variable)
  end
  return p
end

--- Put the prior C4 methods back.
function Proxy:restore()
  C4.SendToProxy = self.prior.send
  C4.GetBoundConsumerDevices = self.prior.bound
  C4.GetDeviceVariable = self.prior.variable
end

--- @private
--- @return boolean
function Proxy:_unreadable()
  return self.unreadableUntil ~= nil and self.clock.now() < self.unreadableUntil
end

--- @private
--- @param id integer
--- @param value string
function Proxy:_setVar(id, value)
  if self.vars[tostring(id)] == value then
    return
  end
  self.vars[tostring(id)] = value
  self.clock.at(1, function()
    OnWatchedVariableChanged(P.PROXY_DEVICE, id, value)
  end)
end

--- @param csv string|nil
--- @return string[]
local function split(csv)
  local out = {}
  for item in tostring(csv or ""):gmatch("[^,]+") do
    out[#out + 1] = item
  end
  return out
end

--- The fan or humidity modes the proxy offers.
--- @param kind "fan"|"humidity"
--- @return string[]
function Proxy:shownModes(kind)
  return self.modes[kind] or split(C4:GetCapabilityById(P.PROXY_DEVICE, kind .. "_modes"))
end

--- @private
--- @param cmd string
--- @param params any
function Proxy:_heard(cmd, params)
  local copy = {}
  for k, v in pairs(type(params) == "table" and params or {}) do
    copy[k] = v
  end
  self.notes[#self.notes + 1] = { cmd = cmd, params = copy }
  if cmd == "CONNECTION" then
    if type(copy.CONNECTED) == "string" then
      local was = self.connected
      self.connected = copy.CONNECTED == "true"
      if self.connected and not was then
        self.clock.at(1, function()
          ReceivedFromProxy(P.PROXY, "SET_PRESETS", { XML = self.presets })
          ReceivedFromProxy(P.PROXY, "SET_EVENTS", { XML = "<events/>" })
        end)
      end
    end
  elseif cmd == "SCALE_CHANGED" then
    self.scale = copy.SCALE
    self:_setVar(P.SCALE_VARIABLE, copy.SCALE == "C" and "CELSIUS" or "FAHRENHEIT")
  elseif cmd == "HVAC_STATE_CHANGED" then
    if copy.STATE ~= self.hvacState then
      self.hvacState = copy.STATE
      self.vars[tostring(P.HVAC_STATE_VARIABLE)] = copy.STATE
    end
  elseif cmd == "FORCE_INFO" then
    self.vars[tostring(P.HVAC_STATE_VARIABLE)] = self.hvacState
  elseif cmd == "DYNAMIC_CAPABILITIES_CHANGED" then
    for k, v in pairs(copy) do
      self.caps[k] = v
    end
  elseif cmd == "ALLOWED_HOLD_MODES_CHANGED" then
    self.holdModes = split(copy.MODES)
  elseif cmd == "ALLOWED_FAN_MODES_CHANGED" or cmd == "ALLOWED_HUMIDITY_MODES_CHANGED" then
    local list = split(copy.MODES)
    if #list > 0 then
      self.modes[cmd == "ALLOWED_FAN_MODES_CHANGED" and "fan" or "humidity"] = list
    end
  end
end

--- A command from the proxy, as Director delivers it.
--- @param cmd string
--- @param params table<string, string>|nil
function Proxy:send(cmd, params)
  ReceivedFromProxy(P.PROXY, cmd, params or {})
end

--- A setpoint command as the proxy sends one, for a value in the display scale.
--- @param kind "HEAT"|"COOL"|"SINGLE"
--- @param value number In the scale last told.
function Proxy:setpoint(kind, value)
  local c
  local params = {}
  if self.scale == "C" then
    c = value
    params.CELSIUS = tostring(value)
    params.FAHRENHEIT = tostring(math.floor(value * 9 / 5 + 32 + 0.5))
  else
    c = (value - 32) * 5 / 9
    params.FAHRENHEIT = tostring(value)
    params.CELSIUS = tostring(math.floor(c + 0.5))
  end
  params.KELVIN = tostring(math.floor((c + 273.15) * 10 + 0.5))
  self:send("SET_SETPOINT_" .. kind, params)
end

--- A Navigator scale change: the variable is rewritten and no command is sent.
--- @param letter "C"|"F"
function Proxy:navigatorScale(letter)
  self.scale = letter
  self:_setVar(P.SCALE_VARIABLE, letter == "C" and "CELSIUS" or "FAHRENHEIT")
end

--- Forget the notifies heard so far.
function Proxy:mark()
  self.notes = {}
end

--- Every params told for a notify, in order.
--- @param cmd string
--- @return table[]
function Proxy:told(cmd)
  local out = {}
  for _, n in ipairs(self.notes) do
    if n.cmd == cmd then
      out[#out + 1] = n.params
    end
  end
  return out
end

--- @param cmd string
--- @return table|nil
function Proxy:last(cmd)
  local all = self:told(cmd)
  return all[#all]
end

--- @param cmd string
--- @return integer
function Proxy:count(cmd)
  return #self:told(cmd)
end

--- The index of a notify's first telling after `from`, or nil.
--- @param cmd string
--- @param from integer|nil
--- @return integer|nil
function Proxy:index(cmd, from)
  for i = (from or 0) + 1, #self.notes do
    if self.notes[i].cmd == cmd then
      return i
    end
  end
  return nil
end

return P
