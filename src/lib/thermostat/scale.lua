--- Temperatures: Celsius and Fahrenheit, the resolutions the proxy is told, rounding to them, the device's
--- step, ranges and the heat/cool deadband. Pure.
---
--- Values are held in Celsius, unrounded. Rounding happens only when the proxy is told a value, in the scale
--- it shows, or when a command is built, to the device's step.

local Scale = {}

--- Within this, two numbers are the same: it absorbs the binary error of a value already on a step.
local EPS = 1e-9

--- The resolutions the proxy takes, per scale.
Scale.RESOLUTIONS_C = { 0.1, 0.5, 1, 2, 5 }
Scale.RESOLUTIONS_F = { 0.2, 0.5, 1, 2, 5 }

--- The largest resolution the proxy shows correctly, per scale. At 1 °C or more it shows 0 after a driver
--- reload, and at 2 °F or more it truncates a value rather than rounding it, so a step at or past these is told
--- as the largest that works.
--- TODO: tell the device's step unchanged once the proxy shows these correctly.
Scale.CAP_C = 0.5
Scale.CAP_F = 1

--- @param c number
--- @return number
function Scale.c2f(c)
  return c * 9 / 5 + 32
end

--- @param f number
--- @return number
function Scale.f2c(f)
  return (f - 32) * 5 / 9
end

--- A Celsius difference as Fahrenheit.
--- @param dc number
--- @return number
function Scale.deltaF(dc)
  return dc * 9 / 5
end

--- @param v any
--- @return boolean
function Scale.finite(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

--- Round half away from zero to a multiple of res.
--- @param v number
--- @param res number
--- @return number
function Scale.roundTo(v, res)
  local n = v / res
  if n >= 0 then
    n = math.floor(n + 0.5 + EPS)
  else
    n = -math.floor(-n + 0.5 + EPS)
  end
  return n * res
end

--- The least multiple of res at or above v.
--- @param v number
--- @param res number
--- @return number
function Scale.ceilTo(v, res)
  return math.ceil(v / res - EPS) * res
end

--- The greatest multiple of res at or below v.
--- @param v number
--- @param res number
--- @return number
function Scale.floorTo(v, res)
  return math.floor(v / res + EPS) * res
end

--- The member of set nearest v; the smaller on a tie.
--- @param v number
--- @param set number[]
--- @return number
local function nearest(v, set)
  local best = set[1]
  for _, r in ipairs(set) do
    if math.abs(v - r) < math.abs(v - best) - EPS then
      best = r
    end
  end
  return best
end

--- The resolutions the proxy is told for a step in Celsius: the nearest it takes in each scale, held to the
--- largest it shows correctly.
--- @param step number
--- @return ThermostatResolution
function Scale.resolution(step)
  local c = nearest(step, Scale.RESOLUTIONS_C)
  local f = nearest(Scale.deltaF(step), Scale.RESOLUTIONS_F)
  return { c = math.min(c, Scale.CAP_C), f = math.min(f, Scale.CAP_F) }
end

--- A Celsius value in a scale, unrounded.
--- @param c number
--- @param scale "C"|"F"
--- @return number
function Scale.toScale(c, scale)
  return scale == "F" and Scale.c2f(c) or c
end

--- A value in a scale, as Celsius.
--- @param v number
--- @param scale "C"|"F"
--- @return number
function Scale.fromScale(v, scale)
  return scale == "F" and Scale.f2c(v) or v
end

--- A Celsius value in a scale, rounded to that scale's resolution.
--- @param c number
--- @param scale "C"|"F"
--- @param res ThermostatResolution
--- @return number
function Scale.shown(c, scale, res)
  return Scale.roundTo(Scale.toScale(c, scale), scale == "F" and res.f or res.c)
end

--- A number as the proxy is told it: at most two decimals, no trailing zeros, never "-0".
--- @param n number
--- @return string
function Scale.format(n)
  local s = string.format("%.2f", n):gsub("0+$", ""):gsub("%.$", "")
  if s == "-0" then
    return "0"
  end
  return s
end

--- "C" or "F" from any form the proxy uses: C, c, CELSIUS, F, f, FAHRENHEIT; nil for anything else.
--- @param s any
--- @return "C"|"F"|nil
function Scale.letter(s)
  if type(s) ~= "string" then
    return nil
  end
  local u = s:upper()
  if u == "C" or u == "CELSIUS" then
    return "C"
  elseif u == "F" or u == "FAHRENHEIT" then
    return "F"
  end
  return nil
end

--- A value on the device's step: nearest, or the next step in the direction given.
--- @param c number
--- @param step number
--- @param dir integer|nil 1 up, -1 down, nil nearest.
--- @return number
function Scale.onStep(c, step, dir)
  if dir == 1 then
    return Scale.ceilTo(c, step)
  elseif dir == -1 then
    return Scale.floorTo(c, step)
  end
  return Scale.roundTo(c, step)
end

--- The range a setpoint may take on the device's step: its ends moved inward onto a step.
--- @param range ThermostatRange
--- @param step number
--- @return number lo
--- @return number hi
function Scale.stepRange(range, step)
  local lo, hi = Scale.ceilTo(range.min, step), Scale.floorTo(range.max, step)
  if lo > hi then
    -- No step lies in the range: its ends are the only values it takes.
    return range.min, range.max
  end
  return lo, hi
end

--- A value held to a range on the device's step.
--- @param c number
--- @param range ThermostatRange
--- @param step number
--- @return number
function Scale.clamp(c, range, step)
  local lo, hi = Scale.stepRange(range, step)
  if c < lo then
    return lo
  elseif c > hi then
    return hi
  end
  return c
end

--- Heat and cool held a deadband apart. The one being set keeps its value where it can: the other moves away
--- from it, held to its own range, and when that range stops it, the one being set gives way.
--- @param heat number
--- @param cool number
--- @param deadband number
--- @param moving "heat"|"cool"
--- @param ranges table<ThermostatSetpointKind, ThermostatRange>
--- @param step number
--- @return number heat
--- @return number cool
function Scale.deadband(heat, cool, deadband, moving, ranges, step)
  if cool - heat >= deadband - EPS then
    return heat, cool
  end
  local gap = Scale.ceilTo(deadband, step)
  if moving == "heat" then
    cool = Scale.clamp(heat + gap, ranges.cool, step)
    if cool - heat < deadband - EPS then
      heat = Scale.clamp(cool - gap, ranges.heat, step)
    end
  else
    heat = Scale.clamp(cool - gap, ranges.heat, step)
    if cool - heat < deadband - EPS then
      cool = Scale.clamp(heat + gap, ranges.cool, step)
    end
  end
  return heat, cool
end

--- Whether two Celsius values show the same in a scale at its resolution.
--- @param a number
--- @param b number
--- @param scale "C"|"F"
--- @param res ThermostatResolution
--- @return boolean
function Scale.sameShown(a, b, scale, res)
  return math.abs(Scale.shown(a, scale, res) - Scale.shown(b, scale, res)) < EPS
end

return Scale
