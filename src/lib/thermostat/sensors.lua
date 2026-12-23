--- Sensors: the output bindings that mirror the device's own readings, and the remote temperature sensor.
---
--- The proxy chooses the remote sensor with SET_REMOTE_SENSOR. While it is chosen and its reading is fresh,
--- the room temperature shown is the remote reading, and a device that takes one is sent it.

local log = require("lib.logging")
local persist = require("lib.persist")
local Caps = require("lib.thermostat.caps")
local Scale = require("lib.thermostat.scale")

require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("lib.utils")

--- The persist keys of the remote reading, { celsius, at = os.time() }, and of the proxy's choice.
local KEY_READING, KEY_IN_USE = "RemoteReading", "RemoteSensorInUse"

-- A reading this close to the one in force replaces it only once that one is this old, so a sensor that wavers by a
-- tenth of a degree is told and saved a few times an hour rather than at each report. It keeps the sensor fresh.
local STEADY_C, STEADY_S = 0.25, 300

--- @class ThermostatRemoteReading
--- @field celsius number
--- @field at integer os.time() of the latest reading.
--- @field since integer os.time() this one came into force.

--- @class ThermostatSensors
--- @field profile ThermostatCaps
--- @field inUse boolean The proxy chose the remote sensor.
--- @field reading ThermostatRemoteReading|nil
--- @field delivered ThermostatRemoteCommand|nil What the device was last sent.
--- @field told table<integer, string> Each output's value as last told.
--- @field onChange fun() The remote state changed: the thermostat follows up.
local Sensors = {}
Sensors.__index = Sensors

--- @param profile ThermostatCaps
--- @param onChange fun()
--- @return ThermostatSensors
function Sensors.new(profile, onChange)
  local self = setmetatable({ profile = profile, inUse = false, told = {}, onChange = onChange }, Sensors)
  if profile.remoteSensor then
    self.inUse = persist:get(KEY_IN_USE, false) == true
    local r = persist:get(KEY_READING)
    if type(r) == "table" and Scale.finite(r.celsius) and type(r.at) == "number" then
      self.reading = { celsius = r.celsius, at = r.at, since = r.at }
    end
  end
  return self
end

-----------------------------------------------------------------------------------------------------
-- Outputs
-----------------------------------------------------------------------------------------------------

--- Tell each output its reading, when it changed.
--- @param temperature number|nil Celsius.
--- @param humidity number|nil Percent.
function Sensors:outputs(temperature, humidity)
  local o = self.profile.outputs or {}
  if o.temperature and temperature ~= nil then
    self:_output(o.temperature, temperature, "CELSIUS")
  end
  if o.humidity and humidity ~= nil then
    self:_output(o.humidity, math.floor(humidity + 0.5), "PERCENT")
  end
end

--- @private
--- @param binding integer
--- @param value number
--- @param scale string
--- @param force boolean|nil
function Sensors:_output(binding, value, scale, force)
  local key = Scale.format(value)
  if not force and self.told[binding] == key then
    return
  end
  self.told[binding] = key
  SendToProxy(binding, "VALUE_CHANGED", SensorValueParams(value, scale))
end

--- GET_SENSOR_VALUE on an output: the reading, told again.
--- @param binding integer
--- @param temperature number|nil
--- @param humidity number|nil
function Sensors:asked(binding, temperature, humidity)
  local o = self.profile.outputs or {}
  if binding == o.temperature and temperature ~= nil then
    self:_output(binding, temperature, "CELSIUS", true)
  elseif binding == o.humidity and humidity ~= nil then
    self:_output(binding, math.floor(humidity + 0.5), "PERCENT", true)
  end
end

--- The connection is gone: each output is unavailable until the next reading.
function Sensors:lost()
  local o = self.profile.outputs or {}
  for _, binding in ipairs({ o.temperature, o.humidity }) do
    if binding then
      self.told[binding] = nil
      SendToProxy(binding, "VALUE_UNAVAILABLE", { STATUS = "offline" })
    end
  end
end

-----------------------------------------------------------------------------------------------------
-- The remote sensor
-----------------------------------------------------------------------------------------------------

--- Whether the remote sensor is in use: chosen, and not on a device known to take no reading.
--- @param device ThermostatDevice|nil
--- @return boolean
function Sensors:using(device)
  return self.inUse and (device == nil or device.remote ~= nil)
end

--- Whether the remote reading is the one in force: in use, and no older than the device's timeout.
--- @param device ThermostatDevice|nil
--- @return boolean
function Sensors:active(device)
  if not self.profile.remoteSensor or not self:using(device) or not self.reading then
    return false
  end
  local timeout = device and device.remote and device.remote.timeoutS or Caps.REMOTE_TIMEOUT_S
  return os.time() - self.reading.at < timeout
end

--- The room temperature to show: the remote reading while it is in force, else the device's.
--- @param device ThermostatDevice|nil
--- @param own number|nil
--- @return number|nil
function Sensors:shown(device, own)
  if self:active(device) then
    return self.reading.celsius
  end
  return own
end

--- SET_REMOTE_SENSOR.
--- @param inUse boolean
function Sensors:choose(inUse)
  self.inUse = inUse
  persist:set(KEY_IN_USE, inUse)
  log:info("the remote sensor is %s", inUse and "in use" or "not in use")
end

--- A reading from the remote sensor binding; nil when it is unavailable or unbound.
--- @param celsius number|nil
function Sensors:read(celsius)
  if celsius == nil then
    self.reading = nil
    persist:delete(KEY_READING)
    return
  end
  local now, r = os.time(), self.reading
  if r and math.abs(celsius - r.celsius) < STEADY_C and now - r.since < STEADY_S then
    r.at = now
    return
  end
  self.reading = { celsius = celsius, at = now, since = now }
  persist:set(KEY_READING, { celsius = celsius, at = now })
end

--- The remote command the device should be sent now, or nil when it was sent already. Each connection sends
--- one, so a device left on a reading is handed its own sensor back. A device that takes no reading is sent
--- none.
--- @param device ThermostatDevice|nil
--- @return ThermostatRemoteCommand|nil
function Sensors:due(device)
  if not device or not device.remote then
    return nil
  end
  local want = { inUse = self:active(device) }
  if want.inUse then
    want.celsius = self.reading.celsius
  end
  local sent = self.delivered
  if sent and sent.inUse == want.inUse and sent.celsius == want.celsius then
    return nil
  end
  return want
end

--- A remote command went to the device. While it is in use, it is resent every resendS.
--- @param device ThermostatDevice
--- @param remote ThermostatRemoteCommand
function Sensors:sent(device, remote)
  self.delivered = remote
  CancelTimer("Thermostat.remoteResend")
  local resend = device.remote and device.remote.resendS
  if remote.inUse and resend then
    SetTimer("Thermostat.remoteResend", resend * 1000, function()
      self.delivered = nil
      self.onChange()
    end)
  end
end

--- Arm the timer for the reading in force to go stale.
--- @param device ThermostatDevice|nil
function Sensors:arm(device)
  CancelTimer("Thermostat.remoteStale")
  if not self:active(device) then
    return
  end
  local timeout = device and device.remote and device.remote.timeoutS or Caps.REMOTE_TIMEOUT_S
  SetTimer("Thermostat.remoteStale", (self.reading.at + timeout - os.time()) * 1000, function()
    self.onChange()
  end)
end

--- The connection is gone: the device is sent the reading again at the next one.
function Sensors:reset()
  self.delivered = nil
  CancelTimer("Thermostat.remoteStale")
  CancelTimer("Thermostat.remoteResend")
end

return Sensors
