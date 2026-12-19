--- The shared conformance cases: what every thermostatV2 driver over lib.thermostat does, proved on the repo's
--- own rigs. Each case is chosen from the profile and device facts of the thermostat the driver made, and
--- judges only what the fake proxy is told and where the rig's device ends.
---
--- test/test_thermostat_conformance.lua runs C.run over every rig test/thermostat_rigs.lua gives: a
--- ThermostatRigFile, as test/thermostat_rig.lua declares it.

local F = require("c4_fixtures")
local P = require("thermostat_proxy_fake")
local Drivers = require("thermostat_drivers")
local Caps = require("lib.thermostat.caps")
local Scale = require("lib.thermostat.scale")
local Thermostat = require("lib.thermostat")
local log = require("lib.logging")
local persist = require("lib.persist")
local Rig = require("thermostat_rig")

local C = {}

--- The rig interface's version (test/thermostat_rig.lua declares the interface).
C.RIG_VERSION = Rig.VERSION

--- The library's persist keys: a fresh load starts without them.
local LIBRARY_KEYS =
  { "thermostat_scale", "Presets", "Schedule", "ScheduledPreset", "Hold", "RemoteReading", "RemoteSensorInUse" }

-- What the cases running installed and have not put back.
local open = {}

--- @param rig ThermostatRig
--- @return integer
local function wait(rig)
  return (rig.settleMs or 12000) + 5000
end

--- A capability as the proxy is told it.
--- @param v any
--- @return string
local function capValue(v)
  if type(v) == "number" then
    return Scale.format(v)
  end
  return tostring(v)
end

--- @class ThermostatLoadOptions
--- @field variables table<integer, string>|nil The proxy's variables, as after a restart.
--- @field keep boolean|nil Keep what the last load persisted, as a restart does.
--- @field unreadableMs integer|nil How long the proxy can't be read from the load.
--- @field project string|nil The project's scale. Default FAHRENHEIT.
--- @field hvacState string|nil The HVAC state the proxy holds from before, as after a driver update.

--- Load the rig's driver afresh on a new clock behind a new fake proxy, and let it settle online.
--- @param rig ThermostatRig
--- @param state ThermostatRigState|nil Where the device starts.
--- @param opts ThermostatLoadOptions|nil
--- @return ThermostatRigHarness
local function fresh(rig, state, opts)
  opts = opts or {}
  if not opts.keep then
    for _, key in ipairs(LIBRARY_KEYS) do
      persist:delete(key)
    end
  end
  local clock = F.virtualClock()
  local proxy = P.install(clock, {
    variables = opts.variables,
    unreadableMs = opts.unreadableMs,
    project = opts.project,
    hvacState = opts.hvacState,
  })
  local errors = {}
  local logError = log.error
  log.error = function(self, fmt, ...)
    errors[#errors + 1] = string.format(tostring(fmt), ...)
    return logError(self, fmt, ...)
  end
  local xml = Drivers.xml(Drivers.root(), rig.folder) or ""
  Drivers.seedProperties(xml)
  local restoreConfig = Drivers.answerConfig(xml)
  local function restore()
    log.error = logError
    restoreConfig()
    proxy:restore()
    clock.restore()
    ShimResetTemperatureScale()
  end
  open[#open + 1] = restore
  local h = { clock = clock, proxy = proxy, errors = errors }
  function h.done()
    for i = #open, 1, -1 do
      if open[i] == restore then
        table.remove(open, i)
        restore()
      end
    end
  end
  local before = #Thermostat.made
  h.device = rig.load(h, state)
  if not h.thermostat and #Thermostat.made > before then
    h.thermostat = Thermostat.made[#Thermostat.made]
  end
  clock.run(wait(rig))
  return h
end

--- A controller restart: Director restarts, the proxy keeps its variables, the device keeps its state, and
--- the driver loads afresh with what it persisted.
--- @param rig ThermostatRig
--- @param h ThermostatRigHarness
--- @param unreadableMs integer|nil
--- @return ThermostatRigHarness
local function restart(rig, h, unreadableMs)
  local state = h.device.state()
  local variables = {}
  for id, v in pairs(h.proxy.vars) do
    variables[tonumber(id)] = v
  end
  h.done()
  ShimRestartDirector()
  return fresh(rig, state, { variables = variables, keep = true, unreadableMs = unreadableMs })
end

--- A driver update: the proxy keeps the state it holds but its variables start over, the device keeps its state, and
--- the driver loads afresh with what it persisted.
--- @param rig ThermostatRig
--- @param h ThermostatRigHarness
--- @return ThermostatRigHarness
local function update(rig, h)
  local state, hvacState = h.device.state(), h.proxy.hvacState
  h.done()
  return fresh(rig, state, { keep = true, hvacState = hvacState })
end

--- Run one case: a raise in it fails by name and the run goes on, with what it installed put back.
--- @param T table testlib
--- @param name string
--- @param fn fun()
function C.case(T, name, fn)
  local mark = #open
  local ok, err = xpcall(fn, debug.traceback)
  for i = #open, mark + 1, -1 do
    table.remove(open, i)()
  end
  if not ok then
    T.check(name .. ": the case runs to its end", false, err)
  end
end

--- A device with reportScale has its setpoints told in that unit, to two decimals: check one against Celsius `c`.
--- @param T table
--- @param label string
--- @param params table<string, string>|nil
--- @param c number|nil
--- @param device ThermostatDevice
local function toldInUnit(T, label, params, c, device)
  T.eq(label .. ", in the device's unit", params and params.SCALE, device.reportScale)
  local told = params and tonumber(params.SETPOINT)
  T.check(
    label .. ", in the device's unit",
    told ~= nil and c ~= nil and math.abs(told - Scale.toScale(c, device.reportScale)) <= 0.005 + 1e-9,
    params
  )
end

--- The setpoint kinds the device has, in a fixed order.
--- @param device ThermostatDevice
--- @return ThermostatSetpointKind[]
local function kinds(device)
  local out = {}
  for _, kind in ipairs({ "heat", "cool", "single" }) do
    if device.ranges[kind] then
      out[#out + 1] = kind
    end
  end
  return out
end

--- A setpoint as the proxy shows it in scale D.
--- @param c number
--- @param D "C"|"F"
--- @param device ThermostatDevice
--- @return number
local function shown(c, D, device)
  return Scale.shown(c, D, Scale.resolution(device.step))
end

--- Whether the device can hold a display-scale value: on a step coarser than a display unit, not every one is.
--- @param v number
--- @param D "C"|"F"
--- @param device ThermostatDevice
--- @return boolean
local function holdable(v, D, device)
  local held = Scale.onStep(Scale.fromScale(v, D), device.step)
  return math.abs(shown(held, D, device) - v) < 1e-6
end

--- The nearest display-scale value the device can hold at least `from` display units from `now`, in `sign`'s
--- direction, or nil when the range ends first.
--- @param now number In scale D.
--- @param sign integer 1 up, -1 down.
--- @param from integer
--- @param kind ThermostatSetpointKind
--- @param D "C"|"F"
--- @param device ThermostatDevice
--- @return number|nil
local function held(now, sign, from, kind, D, device)
  local res = Scale.resolution(device.step)
  local unit = D == "C" and res.c or res.f
  local b = Caps.bounds(device.ranges[kind], res)
  local lo, hi = D == "C" and b.minC or b.minF, D == "C" and b.maxC or b.maxF
  for k = from, 20 do
    local v = now + sign * k * unit
    if v < lo or v > hi then
      return nil
    end
    if holdable(v, D, device) then
      return v
    end
  end
  return nil
end

--- A display-scale value at least two display units from the device's, inside its range, that it can hold.
--- @param c number The device's setpoint, Celsius.
--- @param kind ThermostatSetpointKind
--- @param D "C"|"F"
--- @param device ThermostatDevice
--- @return number
local function another(c, kind, D, device)
  local now = shown(c, D, device)
  local v = held(now, 1, 2, kind, D, device) or held(now, -1, 2, kind, D, device)
  if v == nil then
    error(string.format("no %s setpoint near %s %s that the device can hold", kind, Scale.format(now), D))
  end
  return v
end

--- Prove a driver's thermostat over one rig.
--- @param T table testlib
--- @param rig ThermostatRig
function C.run(T, rig)
  local name = rig.name or rig.folder
  local ms = wait(rig)

  --- @param h ThermostatRigHarness
  local function finish(h)
    T.eq(name .. ": no callback raised", h.clock.errors, {})
    T.eq(name .. ": no error was logged", h.errors, {})
    h.done()
  end

  --- @type { profile: ThermostatCaps, device: ThermostatDevice }|nil
  local probe
  C.case(T, name, function()
    local h = fresh(rig)
    if h.thermostat and h.thermostat.device then
      probe = { profile = h.thermostat.profile, device = h.thermostat.device }
    end
    h.done()
  end)

  T.section(name .. ": the driver makes its thermostat, which connects with its capabilities told once")
  C.case(T, name, function()
    local h = fresh(rig)
    local p = h.proxy
    T.check(name .. ": the driver made a thermostat", h.thermostat ~= nil)
    T.check(name .. ": and declared its device", h.thermostat ~= nil and h.thermostat.device ~= nil)
    T.eq(name .. ": CONNECTION is told as a string", p.connected, true)
    local humidityOnly = probe and probe.profile.humidityOnly
    local updates = p:told("DYNAMIC_CAPABILITIES_CHANGED")
    T.eq(name .. ": the connected capabilities are told once", #updates, humidityOnly and 2 or 1)
    if probe then
      local want = {}
      for k, v in pairs(Caps.dynamic(probe.device, probe.profile)) do
        want[k] = capValue(v)
      end
      T.eq(name .. ": as the device and profile derive them", p.caps, want)
    end
    local caps = p:index("DYNAMIC_CAPABILITIES_CHANGED")
    if humidityOnly then
      caps = p:index("DYNAMIC_CAPABILITIES_CHANGED", caps)
    end
    local holds = p:index("ALLOWED_HOLD_MODES_CHANGED")
    local connected = p:index("CONNECTION", caps)
    local mode = p:index(humidityOnly and "HUMIDITY_MODE_CHANGED" or "HVAC_MODE_CHANGED")
    T.eq(name .. ": only a climate device has hold modes", holds ~= nil, not humidityOnly)
    T.eq(name .. ": the CONNECTION after them is true", connected and p.notes[connected].params.CONNECTED, "true")
    T.check(
      name .. ": CONNECTION true comes after the capabilities and the values",
      caps ~= nil and mode ~= nil and connected ~= nil and caps < connected and mode < connected
    )
    for _, n in ipairs(p.notes) do
      for k, v in pairs(n.params) do
        if type(v) ~= "string" then
          T.check(name .. ": every param is a string", false, n.cmd .. "." .. k .. " is a " .. type(v))
        end
      end
    end
    finish(h)
  end)
  if not probe then
    return
  end
  local device = probe.device
  local setpointKinds = kinds(device)
  if probe.profile.humidityOnly then
    T.section(name .. ": native humidity controls")
    C.case(T, name, function()
      local h = fresh(rig)
      local p = h.proxy
      local kind = Caps.humidityKinds(device)[1]
      local onDial = probe.profile.misreportHumidityAsTemperature
        and device.humidity ~= nil
        and device.humidity.current == true
      T.eq(
        name .. ": a temperature only with its current humidity on the dial (misreportHumidityAsTemperature)",
        p.caps.HAS_TEMPERATURE,
        tostring(onDial)
      )
      T.eq(name .. ": no scale control", p.caps.CAN_CHANGE_SCALE, "false")
      local dial = p:last("TEMPERATURE_CHANGED")
      if not onDial then
        T.eq(name .. ": no temperature told", dial, nil)
      elseif dial then
        T.eq(
          name .. ": the proxy's scale is the one the humidity is told in",
          p:last("SCALE_CHANGED"),
          { SCALE = dial.SCALE }
        )
      end
      local notify, target
      if kind then
        notify = kind:upper() .. "_SETPOINT_CHANGED"
        local initial = h.device.state()[kind]
        -- The library's grid: whole steps from the range's least whole percent.
        local r, step = device.humidityRanges[kind], device.humidity.step
        local lo = math.ceil(r.min)
        local base = lo + math.floor((initial - lo) / step + 0.5) * step
        target = base + step <= math.floor(r.max) and base + step or base - step
        p:send("SET_SETPOINT_" .. kind:upper(), { SETPOINT = tostring(target) })
        h.clock.run(ms)
        T.eq(name .. ": the target reaches the device", h.device.state()[kind], target)
        T.eq(name .. ": the proxy shows the new setpoint", p:last(notify), { SETPOINT = tostring(target) })
      end
      local mode0 = h.device.state().humidityMode
      for _, mode in ipairs(device.humidityModes) do
        if mode ~= mode0 then
          p:send("SET_MODE_HUMIDITY", { MODE = mode })
          h.clock.run(ms)
          T.eq(name .. ": a humidity mode of the device's own reaches it", h.device.state().humidityMode, mode)
          break
        end
      end
      h.device.drop()
      h.clock.run(ms)
      T.eq(name .. ": offline withdraws the humidity reading", p.caps.HAS_HUMIDITY, "false")
      if kind then
        T.eq(name .. ": offline withdraws humidity controls", p.caps["CAN_" .. kind:upper()], "false")
      end
      h.device.back()
      h.clock.run(ms)
      if kind then
        T.eq(name .. ": reconnect restores the target", p:last(notify), { SETPOINT = tostring(target) })
      end
      finish(h)
    end)
    return
  end

  T.section(name .. ": the proxy offers the device's own fan and humidity modes, and none it lacks")
  C.case(T, name, function()
    local h = fresh(rig)
    T.eq(name .. ": its fan modes", h.proxy:shownModes("fan"), device.fanModes)
    T.eq(name .. ": its humidity modes", h.proxy:shownModes("humidity"), device.humidityModes)
    finish(h)
  end)

  T.section(name .. ": every resolution told is one the proxy takes, and no finer than it shows")
  C.case(T, name, function()
    local h = fresh(rig)
    --- @param list number[]
    --- @param v number
    local function inList(list, v)
      for _, x in ipairs(list) do
        if math.abs(x - v) < 1e-9 then
          return true
        end
      end
      return false
    end
    for k, v in pairs(h.proxy.caps) do
      local n = tonumber(v)
      if k:match("RESOLUTION_C$") then
        T.check(name .. ": " .. k, n ~= nil and inList(Scale.RESOLUTIONS_C, n) and n <= Scale.CAP_C, v)
      elseif k:match("RESOLUTION_F$") then
        T.check(name .. ": " .. k, n ~= nil and inList(Scale.RESOLUTIONS_F, n) and n <= Scale.CAP_F, v)
      end
    end
    finish(h)
  end)

  T.section(name .. ": a scale chosen in Navigator survives a restart whose proxy reads late")
  C.case(T, name, function()
    local h = fresh(rig)
    h.proxy:navigatorScale("C")
    h.clock.run(ms)
    T.eq(name .. ": values are told in Celsius", h.proxy:last("SCALE_CHANGED"), { SCALE = "C" })
    h = restart(rig, h, 10000)
    for _, params in ipairs(h.proxy:told("SCALE_CHANGED")) do
      T.eq(name .. ": after the restart, only Celsius is told", params.SCALE, "C")
    end
    T.eq(
      name .. ": and the proxy's variable still holds the choice",
      h.proxy.vars[tostring(P.SCALE_VARIABLE)],
      "CELSIUS"
    )
    for _, kind in ipairs(setpointKinds) do
      local params = h.proxy:last(kind:upper() .. "_SETPOINT_CHANGED")
      if device.reportScale then
        toldInUnit(T, name .. ": the " .. kind .. " setpoint", params, h.device.state()[kind], device)
      else
        T.eq(name .. ": the " .. kind .. " setpoint is told in Celsius", params and params.SCALE, "C")
      end
    end
    finish(h)
  end)

  for _, D in ipairs({ "F", "C" }) do
    T.section(name .. ": in " .. D .. ", each setpoint the proxy sets reaches the device and is shown as set")
    C.case(T, name, function()
      local h = fresh(rig)
      h.proxy:send("SET_SCALE", { SCALE = D == "C" and "CELSIUS" or "FAHRENHEIT" })
      h.clock.run(ms)
      for _, kind in ipairs(setpointKinds) do
        local before = h.device.state()[kind]
        T.check(name .. ": the device reports its " .. kind .. " setpoint", before ~= nil)
        if before ~= nil then
          local value = another(before, kind, D, device)
          h.proxy:setpoint(kind:upper(), value)
          h.clock.run(ms)
          local after = h.device.state()[kind]
          T.eq(name .. ": the device holds " .. Scale.format(value) .. " " .. D, shown(after, D, device), value)
          local params = h.proxy:last(kind:upper() .. "_SETPOINT_CHANGED")
          if device.reportScale then
            toldInUnit(T, name .. ": and the proxy is told it", params, after, device)
          else
            T.eq(name .. ": and the proxy shows it", params, { SETPOINT = Scale.format(value), SCALE = D })
          end
        end
      end
      finish(h)
    end)
  end

  T.section(name .. ": INC and DEC move a setpoint to the next value the device holds, a press each")
  C.case(T, name, function()
    local h = fresh(rig)
    h.proxy:send("SET_SCALE", { SCALE = "FAHRENHEIT" })
    h.clock.run(ms)
    for _, kind in ipairs(setpointKinds) do
      local before = h.device.state()[kind]
      if before ~= nil then
        local start = shown(before, "F", device)
        local up = held(start, 1, 1, kind, "F", device)
        local dir = up and "INC" or "DEC"
        local want = up or held(start, -1, 1, kind, "F", device)
        h.proxy:send(dir .. "_SETPOINT_" .. kind:upper())
        h.clock.run(ms)
        T.eq(
          name .. ": " .. dir .. " " .. kind .. " moves it to the next held value",
          shown(h.device.state()[kind], "F", device),
          want
        )
        h.proxy:send((dir == "INC" and "DEC" or "INC") .. "_SETPOINT_" .. kind:upper())
        h.clock.run(ms)
        T.eq(name .. ": and back", shown(h.device.state()[kind], "F", device), start)
      end
    end
    finish(h)
  end)

  T.section(name .. ": each HVAC mode reaches the device; a mode it lacks is refused")
  C.case(T, name, function()
    local h = fresh(rig)
    for _, mode in ipairs(device.hvacModes) do
      h.proxy:send("SET_MODE_HVAC", { MODE = mode })
      h.clock.run(ms)
      T.eq(name .. ": the device is in " .. mode, h.device.state().hvacMode, mode)
      T.eq(name .. ": and the proxy shows it", h.proxy:last("HVAC_MODE_CHANGED"), { MODE = mode })
    end
    local was = h.device.state().hvacMode
    h.proxy:mark()
    h.proxy:send("SET_MODE_HVAC", { MODE = "Not A Mode" })
    h.clock.run(ms)
    T.eq(name .. ": the device is unchanged", h.device.state().hvacMode, was)
    T.eq(name .. ": the proxy is told its mode", h.proxy:last("HVAC_MODE_CHANGED"), { MODE = was })
    finish(h)
  end)

  if #device.fanModes > 0 then
    T.section(name .. ": each fan mode reaches the device")
    C.case(T, name, function()
      local h = fresh(rig)
      for _, mode in ipairs(device.fanModes) do
        h.proxy:send("SET_MODE_FAN", { MODE = mode })
        h.clock.run(ms)
        T.eq(name .. ": the device's fan is " .. mode, h.device.state().fanMode, mode)
      end
      finish(h)
    end)
  end

  T.section(name .. ": a lost connection is told, a command then is refused, and back it shows the device")
  C.case(T, name, function()
    local h = fresh(rig)
    local p = h.proxy
    h.device.drop()
    h.clock.run(ms)
    T.eq(name .. ": CONNECTION false", p.connected, false)
    local state = h.device.state()
    local kind = setpointKinds[1]
    if kind and state[kind] ~= nil then
      p:setpoint(kind:upper(), another(state[kind], kind, p.scale or "F", device))
      h.clock.run(ms)
      T.eq(name .. ": the device is unchanged", h.device.state()[kind], state[kind])
    end
    h.device.back()
    h.clock.run(ms)
    T.eq(name .. ": CONNECTION true again", p.connected, true)
    if kind and state[kind] ~= nil and device.reportScale then
      local params = p:last(kind:upper() .. "_SETPOINT_CHANGED")
      toldInUnit(T, name .. ": the proxy is told the device's setpoint", params, h.device.state()[kind], device)
    elseif kind and state[kind] ~= nil then
      T.eq(
        name .. ": the proxy shows the device's setpoint",
        p:last(kind:upper() .. "_SETPOINT_CHANGED").SETPOINT,
        Scale.format(shown(h.device.state()[kind], p.scale or "F", device))
      )
    end
    finish(h)
  end)

  T.section(name .. ": another hand's change shows")
  C.case(T, name, function()
    local h = fresh(rig)
    local was = h.device.state().hvacMode
    local other
    for _, mode in ipairs(device.hvacModes) do
      if mode ~= was then
        other = mode
        break
      end
    end
    if other then
      h.device.set({ hvacMode = other })
      h.clock.run(ms)
      T.eq(name .. ": the proxy shows " .. other, h.proxy:last("HVAC_MODE_CHANGED"), { MODE = other })
    end
    local kind = setpointKinds[1]
    local c = kind and h.device.state()[kind]
    if c then
      local D = h.proxy.scale or "F"
      local target = Scale.fromScale(another(c, kind, D, device), D)
      h.device.set({ [kind] = target })
      h.clock.run(ms)
      local params = h.proxy:last(kind:upper() .. "_SETPOINT_CHANGED")
      if device.reportScale then
        toldInUnit(
          T,
          name .. ": the proxy is told the device's " .. kind .. " setpoint",
          params,
          h.device.state()[kind],
          device
        )
      else
        T.eq(
          name .. ": the proxy shows the device's " .. kind .. " setpoint",
          params.SETPOINT,
          Scale.format(shown(h.device.state()[kind], D, device))
        )
      end
    end
    finish(h)
  end)

  T.section(name .. ": a controller restart connects once, and tells the device's values")
  C.case(T, name, function()
    local h = fresh(rig)
    h = restart(rig, h)
    local trues = 0
    for _, params in ipairs(h.proxy:told("CONNECTION")) do
      if params.CONNECTED == "true" then
        trues = trues + 1
      end
    end
    T.eq(name .. ": CONNECTION true once", trues, 1)
    T.eq(name .. ": the proxy shows the device's mode", h.proxy:last("HVAC_MODE_CHANGED"), {
      MODE = h.device.state().hvacMode,
    })
    finish(h)
  end)

  T.section(name .. ": a driver update leaves the HVAC_STATE variable on the device's state")
  C.case(T, name, function()
    local h = fresh(rig)
    local was = h.proxy.hvacState
    h = update(rig, h)
    T.eq(name .. ": the state", h.proxy.vars[tostring(P.HVAC_STATE_VARIABLE)], was)
    for _, params in ipairs(h.proxy:told("HVAC_STATE_CHANGED")) do
      T.eq(name .. ": told only the state it holds, so no event fires", params.STATE, was)
    end
    finish(h)
  end)
end

return C
