--- The light's facts: the checks and defaults of the profile and of each device, the profile drawn from
--- driver.xml's static capabilities and held to them, and the dynamic set the proxy is told. Pure.

local Caps = {}

--- The light_v2 proxy binding a profile names by default.
--- @type integer
Caps.PROXY = 5001

--- The longest rate one device command carries (ms), and a fade's maxMs by default.
--- @type integer
Caps.RATE_MAX = 65535
--- The longest rate the proxy may be told: Director writes a rate bound with six significant digits, and Composer
--- can't read one of a million or more.
Caps.RATE_LIMIT = 999999

--- The color temperature range shown before a device names its own (K).
Caps.CCT_MIN, Caps.CCT_MAX = 2000, 6500

--- A device's brightness steps by default.
--- @type integer
Caps.LEVEL_STEPS = 255

--- How long after a landing a report may still predate it, by default (ms).
--- @type integer
Caps.WAIT_MS = 1000

--- The time between a walk's steps by default (ms).
--- @type integer
Caps.STEP_MS = 100

--- One static capability, as driver.xml must declare it.
--- @class LightCapRow
--- @field key string
--- @field value string

--- @alias LightDynamicCaps table<string, boolean|number>

local PROFILE_BOOLEANS = {
  dims = true,
  color = true,
  known = true,
  fades = true,
  defaultOn = true,
  scenes = true,
  onModes = true,
  flash = true,
  extras = true,
  loadGroups = true,
}

local PROFILE_FIELDS = { api = true, proxy = true, links = true, cct = true, maxMs = true }

local DEVICE_FIELDS = {
  dims = true,
  color = true,
  cct = true,
  members = true,
  colorWhileOff = true,
  levelSteps = true,
  extras = true,
  fade = true,
  feedback = true,
}

local FADE_FIELDS =
  { kind = true, curve = true, preOn = true, retimes = true, maxMs = true, minMs = true, own = true, stepMs = true }
local FEEDBACK_FIELDS = { shows = true, waitMs = true, refresh = true }
local FADE_KINDS = { device = true, own = true, walk = true }
local CURVES = { linear = true, smootherstep = true }
local SHOWS = { target = true, position = true }
local COLOR_WHILE_OFF = { send = true, hold = true }
local LINKS = { "top", "toggle", "bottom" }

--- The keys of a table, sorted, so errors come in one order.
--- @param t table<string, any>
--- @return string[]
local function sortedKeys(t)
  local keys = {}
  for k in pairs(t) do
    keys[#keys + 1] = tostring(k)
  end
  table.sort(keys)
  return keys
end

--- @param v any
--- @return boolean
local function whole(v)
  return type(v) == "number" and v == v and v >= 0 and v < math.huge and v == math.floor(v)
end

--- @param errors string[]
--- @param where string
--- @param t table<string, any>
--- @param known table<string, boolean>
local function unknown(errors, where, t, known)
  for _, k in ipairs(sortedKeys(t)) do
    if not known[k] then
      errors[#errors + 1] = string.format("%s%s is not a field this version knows; ignored", where, k)
    end
  end
end

--- A color temperature range checked and rounded, or nil with the reason.
--- @param v any
--- @return LightCctRange|nil
local function cctRange(v)
  if type(v) ~= "table" then
    return nil
  end
  local lo, hi = tonumber(v.minK), tonumber(v.maxK)
  if not (lo and hi and lo > 0 and lo <= hi and hi < math.huge) then
    return nil
  end
  return { minK = math.floor(lo + 0.5), maxK = math.floor(hi + 0.5) }
end

-----------------------------------------------------------------------------------------------------
-- The profile
-----------------------------------------------------------------------------------------------------

--- Check the whole light and fill its defaults: every boolean false, proxy 5001, no links. The api itself is
--- Light.new's to check.
--- @param p table|nil
--- @return LightCaps|nil profile Nil with the errors.
--- @return string[] errors
function Caps.profile(p)
  if type(p) ~= "table" then
    return nil, { "the profile is required: what every device behind this driver can do" }
  end
  local errors = {}
  --- @type LightCaps
  local out = { api = p.api, proxy = Caps.PROXY, maxMs = Caps.RATE_MAX }
  for _, k in ipairs(sortedKeys(p)) do
    local v = p[k]
    if PROFILE_BOOLEANS[k] then
      if type(v) ~= "boolean" then
        errors[#errors + 1] = string.format("profile.%s must be true or false", k)
      end
    elseif not PROFILE_FIELDS[k] then
      errors[#errors + 1] = string.format("profile.%s is not a field this version knows", k)
    end
  end
  for k in pairs(PROFILE_BOOLEANS) do
    out[k] = p[k] == true
  end
  if p.proxy ~= nil then
    if whole(p.proxy) and p.proxy > 0 then
      out.proxy = p.proxy
    else
      errors[#errors + 1] = "profile.proxy must be a binding id"
    end
  end
  if p.maxMs ~= nil then
    if whole(p.maxMs) and p.maxMs > 0 and p.maxMs <= Caps.RATE_LIMIT then
      out.maxMs = p.maxMs
    else
      errors[#errors + 1] = "profile.maxMs must be a whole number of ms from 1 to 999999, the most Composer reads"
    end
  end
  if p.links ~= nil and p.links ~= false then
    if type(p.links) ~= "table" then
      errors[#errors + 1] = "profile.links must be { top, toggle, bottom } binding ids"
    else
      unknown(errors, "profile.links.", p.links, { top = true, toggle = true, bottom = true })
      local links = {}
      for _, name in ipairs(LINKS) do
        local id = p.links[name]
        if whole(id) and id > 0 then
          links[name] = id
        else
          errors[#errors + 1] = string.format("profile.links.%s must be a binding id", name)
        end
      end
      out.links = links
    end
  end
  if p.cct == true then
    out.cct = true
  elseif p.cct ~= nil and p.cct ~= false then
    out.cct = cctRange(p.cct)
    if not out.cct then
      errors[#errors + 1] = "profile.cct must be true or { minK, maxK } in Kelvin, minK no more than maxK"
    end
  end
  if out.known and out.cct == true then
    errors[#errors + 1] = "a known profile with cct names its range: cct = { minK, maxK }"
  end
  if #errors > 0 then
    return nil, errors
  end
  return out, {}
end

-----------------------------------------------------------------------------------------------------
-- driver.xml
-----------------------------------------------------------------------------------------------------

--- The profile fields driver.xml holds, each by the capability that holds it.
local IN_DRIVER_XML = {
  dims = "dimmer",
  fades = "color_rate_behavior",
  defaultOn = "supports_default_on",
  scenes = "advanced_scene_support",
  onModes = "brightness_on_mode_preset or color_on_mode_preset",
  flash = "disable_flash",
  extras = "has_extras",
  loadGroups = "load_group_support",
  maxMs = "brightness_rate_max",
}

--- What a known light's driver.xml holds besides.
local KNOWN_IN_DRIVER_XML = {
  color = "supports_color",
  cct = "supports_color_correlated_temperature, color_correlated_temperature_min and color_correlated_temperature_max",
}

--- Check what a driver gives Light.new. An error is the driver's own, so Light.new raises with it.
--- @param p table
--- @return LightProfile given With the proxy binding's default and the links checked.
--- @return string[] errors
function Caps.given(p)
  local errors = {}
  local rest = {}
  for _, k in ipairs(sortedKeys(p)) do
    if IN_DRIVER_XML[k] then
      errors[#errors + 1] = string.format("profile.%s is driver.xml's: declare %s there", k, IN_DRIVER_XML[k])
    elseif p.known == true and KNOWN_IN_DRIVER_XML[k] then
      errors[#errors + 1] =
        string.format("profile.%s is driver.xml's for a known light: declare %s there", k, KNOWN_IN_DRIVER_XML[k])
    else
      rest[k] = p[k]
    end
  end
  local checked, more = Caps.profile(rest)
  for _, err in ipairs(more) do
    errors[#errors + 1] = err
  end
  local out = {}
  for k, v in pairs(p) do
    out[k] = v
  end
  if checked then
    out.proxy, out.links = checked.proxy, checked.links
  end
  return out, errors
end

--- The whole light Caps.profile checks: the driver's profile, and what driver.xml's capabilities hold.
--- @param given LightProfile What Caps.given returned.
--- @param read fun(key: string): string A capability as driver.xml declares it, "" for one it lacks.
--- @return table profile
--- @return string[] errors
function Caps.fromDriverXml(given, read)
  local errors = {}
  --- @param key string
  --- @return boolean
  local function flag(key)
    local v = read(key)
    if v:lower() == "true" then
      return true
    elseif v:lower() == "false" then
      return false
    end
    errors[#errors + 1] = v == "" and string.format("driver.xml has no %s: it must be True or False", key)
      or string.format("driver.xml's %s is %s: it must be True or False", key, v)
    return false
  end
  local p = {}
  for k, v in pairs(given) do
    p[k] = v
  end
  p.dims = flag("dimmer")
  local behavior = read("color_rate_behavior")
  if behavior ~= "0" and behavior ~= "1" then
    errors[#errors + 1] = string.format("driver.xml's color_rate_behavior is %q: it must be 1 or 0", behavior)
  end
  p.fades = behavior == "1"
  p.defaultOn = flag("supports_default_on")
  p.scenes = flag("advanced_scene_support")
  local brightnessOnModes, colorOnModes = flag("brightness_on_mode_preset"), flag("color_on_mode_preset")
  p.onModes = brightnessOnModes or colorOnModes
  p.flash = not flag("disable_flash")
  p.extras = flag("has_extras")
  p.loadGroups = flag("load_group_support")
  p.maxMs = tonumber(read("brightness_rate_max"))
  if p.maxMs == nil then
    errors[#errors + 1] = "driver.xml's brightness_rate_max must be a whole number of ms"
  end
  if given.known then
    p.color = flag("supports_color")
    if flag("supports_color_correlated_temperature") then
      p.cct = {
        minK = tonumber(read("color_correlated_temperature_min")),
        maxK = tonumber(read("color_correlated_temperature_max")),
      }
    end
  end
  return p, errors
end

--- @param a string What driver.xml declares.
--- @param b string What the light needs.
--- @return boolean
local function same(a, b)
  if a == b then
    return true
  end
  local la, lb = a:lower(), b:lower()
  if (la == "true" or la == "false") and la == lb then
    return true
  end
  local na, nb = tonumber(a), tonumber(b)
  return na ~= nil and nb ~= nil and math.abs(na - nb) < 1e-9
end

--- driver.xml's capabilities, held to every one the light drawn from them needs.
--- @param profile LightCaps A checked light.
--- @param read fun(key: string): string
--- @return string[] errors
function Caps.compare(profile, read)
  local errors = {}
  for _, row in ipairs(Caps.expected(profile)) do
    local actual = read(row.key)
    if not same(actual, row.value) then
      if actual == "" then
        errors[#errors + 1] = string.format("driver.xml has no %s: it must be %s", row.key, row.value)
      else
        errors[#errors + 1] = string.format("driver.xml's %s is %s: it must be %s", row.key, actual, row.value)
      end
    end
  end
  return errors
end

--- The light a driver runs: its profile and what driver.xml's capabilities hold, checked, with every capability
--- held to what that light needs.
--- @param given LightProfile What Caps.given returned.
--- @param read fun(key: string): string
--- @return LightCaps|nil profile Nil when the errors leave no light to run.
--- @return string[] errors
function Caps.load(given, read)
  local drawn, errors = Caps.fromDriverXml(given, read)
  local checked, more = Caps.profile(drawn)
  for _, err in ipairs(more) do
    for field, cap in pairs(IN_DRIVER_XML) do
      err = err:gsub("profile%." .. field .. "%f[^%w]", "driver.xml's " .. cap)
    end
    if given.known then
      for field, cap in pairs(KNOWN_IN_DRIVER_XML) do
        err = err:gsub("profile%." .. field .. "%f[^%w]", "driver.xml's " .. cap)
      end
    end
    errors[#errors + 1] = err
  end
  if checked then
    for _, err in ipairs(Caps.compare(checked, read)) do
      errors[#errors + 1] = err
    end
  end
  return checked, errors
end

-----------------------------------------------------------------------------------------------------
-- The device
-----------------------------------------------------------------------------------------------------

--- @param errors string[]
--- @param d table
--- @param name string
--- @return boolean
local function flag(errors, d, name)
  local v = d[name]
  if v == nil then
    return false
  end
  if type(v) ~= "boolean" then
    errors[#errors + 1] = string.format("%s must be true or false; taken as false", name)
    return false
  end
  return v
end

--- The device's capabilities, held to the profile: beyond it a capability is dropped, and under a known
--- profile the capabilities are the profile's.
--- @param errors string[]
--- @param d table
--- @param profile LightCaps
--- @param out LightDevice
local function capabilities(errors, d, profile, out)
  out.dims = flag(errors, d, "dims")
  out.color = flag(errors, d, "color")
  local given = nil
  if d.cct ~= nil then
    given = cctRange(d.cct)
    if not given then
      errors[#errors + 1] = "cct must be { minK, maxK } in Kelvin, minK no more than maxK; ignored"
    end
  end
  local range = type(profile.cct) == "table" and profile.cct or nil
  if profile.known then
    if d.dims ~= nil and out.dims ~= profile.dims then
      errors[#errors + 1] = "the profile is known, so dims is the profile's"
    end
    if d.color ~= nil and out.color ~= profile.color then
      errors[#errors + 1] = "the profile is known, so color is the profile's"
    end
    if given and not (range and given.minK == range.minK and given.maxK == range.maxK) then
      errors[#errors + 1] = "the profile is known, so cct is the profile's"
    end
    out.dims, out.color = profile.dims, profile.color
    out.cct = range and { minK = range.minK, maxK = range.maxK } or nil
    return
  end
  if out.dims and not profile.dims then
    errors[#errors + 1] = "dims is beyond the profile; dropped"
    out.dims = false
  end
  if out.color and not profile.color then
    errors[#errors + 1] = "color is beyond the profile; dropped"
    out.color = false
  end
  if given and not profile.cct then
    errors[#errors + 1] = "cct is beyond the profile; dropped"
    given = nil
  end
  if range then
    if given and (given.minK < range.minK or given.maxK > range.maxK) then
      errors[#errors + 1] = "cct reaches beyond the profile's range; held to it"
      given = { minK = math.max(given.minK, range.minK), maxK = math.min(given.maxK, range.maxK) }
      if given.minK > given.maxK then
        given = nil
      end
    end
    out.cct = given or { minK = range.minK, maxK = range.maxK }
  else
    out.cct = given
  end
end

--- What each light of a group can show.
--- @param errors string[]
--- @param list table|nil
--- @return LightGamut[]|nil
local function members(errors, list)
  if list == nil then
    return nil
  end
  if type(list) ~= "table" then
    errors[#errors + 1] = "members must be a list; ignored"
    return nil
  end
  local out = {}
  for _, member in ipairs(list) do
    local given = type(member) == "table" and member or {}
    local cct = cctRange(given.cct)
    if type(given.color) == "boolean" and (given.cct == nil or cct) then
      out[#out + 1] = { color = given.color, cct = cct }
    else
      errors[#errors + 1] = "a member must be { color, cct }, its cct { minK, maxK } or nil; ignored"
    end
  end
  return out
end

--- @param errors string[]
--- @param f table|nil
--- @param profile LightCaps
--- @param dims boolean
--- @return LightFade
local function fade(errors, f, profile, dims)
  if f ~= nil and type(f) ~= "table" then
    errors[#errors + 1] = "fade must be a table; ignored"
    f = nil
  end
  if f == nil then
    if not profile.fades then
      return { kind = "own", maxMs = Caps.RATE_MAX, own = { onMs = 0, offMs = 0, changeMs = 0 } }
    end
    return { kind = "device", curve = "linear", preOn = false, retimes = false, maxMs = Caps.RATE_MAX }
  end
  unknown(errors, "fade.", f, FADE_FIELDS)
  local kind = "device"
  if f.kind ~= nil then
    if FADE_KINDS[f.kind] then
      kind = f.kind
    else
      errors[#errors + 1] = string.format("fade.kind %q is not a kind this version runs; ignored", tostring(f.kind))
    end
  end
  if kind ~= "own" and not profile.fades then
    errors[#errors + 1] = string.format('fade.kind "%s" is beyond a profile without fades; taken as "own"', kind)
    kind = "own"
  end
  --- @type LightFade
  local out = { kind = kind, maxMs = Caps.RATE_MAX }
  if f.maxMs ~= nil then
    if whole(f.maxMs) and f.maxMs > 0 then
      out.maxMs = math.min(f.maxMs, Caps.RATE_LIMIT)
      if f.maxMs > Caps.RATE_LIMIT then
        errors[#errors + 1] = "fade.maxMs is past the 999999 ms Composer reads; taken as 999999"
      end
    else
      errors[#errors + 1] = "fade.maxMs must be a whole number of ms above 0; ignored"
    end
  end
  if kind == "device" then
    out.curve, out.preOn, out.retimes = "linear", false, false
    if f.curve ~= nil then
      if CURVES[f.curve] then
        out.curve = f.curve
      else
        errors[#errors + 1] =
          string.format("fade.curve %q is not a curve this version runs; ignored", tostring(f.curve))
      end
    end
    if f.preOn ~= nil then
      if type(f.preOn) ~= "boolean" then
        errors[#errors + 1] = "fade.preOn must be true or false; ignored"
      elseif f.preOn and not dims then
        errors[#errors + 1] = "fade.preOn needs dims; ignored"
      else
        out.preOn = f.preOn
      end
    end
    if f.retimes ~= nil then
      if type(f.retimes) == "boolean" then
        out.retimes = f.retimes
      else
        errors[#errors + 1] = "fade.retimes must be true or false; ignored"
      end
    end
    if f.minMs ~= nil then
      if whole(f.minMs) and f.minMs > 0 and f.minMs <= out.maxMs then
        out.minMs = f.minMs
        if out.preOn then
          out.preOn = false
          errors[#errors + 1] = "fade.preOn needs 0-time commands, which fade.minMs rules out; ignored"
        end
      else
        errors[#errors + 1] = "fade.minMs must be a whole number of ms from 1 to fade.maxMs; ignored"
      end
    end
  else
    if f.curve ~= nil then
      errors[#errors + 1] = 'fade.curve is for a "device" fade; ignored'
    end
    if f.preOn ~= nil then
      errors[#errors + 1] = 'fade.preOn is for a "device" fade; ignored'
    end
    if f.retimes ~= nil then
      errors[#errors + 1] = 'fade.retimes is for a "device" fade; ignored'
    end
    if f.minMs ~= nil then
      errors[#errors + 1] = 'fade.minMs is for a "device" fade; ignored'
    end
  end
  if kind == "own" then
    local own = type(f.own) == "table" and f.own or nil
    if not own then
      errors[#errors + 1] = 'fade.own is required for an "own" fade: { onMs, offMs, changeMs }; taken as 0'
    else
      unknown(errors, "fade.own.", own, { onMs = true, offMs = true, changeMs = true })
    end
    out.own = { onMs = 0, offMs = 0, changeMs = 0 }
    for _, name in ipairs({ "onMs", "offMs", "changeMs" }) do
      local v = own and own[name]
      if whole(v) then
        out.own[name] = v
      elseif own then
        errors[#errors + 1] = string.format("fade.own.%s must be a whole number of ms; taken as 0", name)
      end
    end
    -- changeMs is the proxy's fixed rate and both brightness bounds.
    if out.own.changeMs > Caps.RATE_LIMIT then
      out.own.changeMs = Caps.RATE_LIMIT
      errors[#errors + 1] = "fade.own.changeMs is past the 999999 ms Composer reads; taken as 999999"
    end
  elseif f.own ~= nil then
    errors[#errors + 1] = 'fade.own is for an "own" fade; ignored'
  end
  if kind == "walk" then
    out.stepMs = Caps.STEP_MS
    if f.stepMs ~= nil then
      if whole(f.stepMs) and f.stepMs > 0 then
        out.stepMs = f.stepMs
      else
        errors[#errors + 1] = "fade.stepMs must be a whole number of ms above 0; ignored"
      end
    end
  elseif f.stepMs ~= nil then
    errors[#errors + 1] = 'fade.stepMs is for a "walk" fade; ignored'
  end
  return out
end

--- @param errors string[]
--- @param f table|nil
--- @return LightFeedback
local function feedback(errors, f)
  --- @type LightFeedback
  local out = { shows = "target", waitMs = Caps.WAIT_MS, refresh = false }
  if f == nil then
    return out
  end
  if type(f) ~= "table" then
    errors[#errors + 1] = "feedback must be a table; ignored"
    return out
  end
  unknown(errors, "feedback.", f, FEEDBACK_FIELDS)
  if f.shows ~= nil then
    if SHOWS[f.shows] then
      out.shows = f.shows
    else
      errors[#errors + 1] = string.format('feedback.shows %q is not "target" or "position"; ignored', tostring(f.shows))
    end
  end
  if f.waitMs ~= nil then
    if whole(f.waitMs) then
      out.waitMs = f.waitMs
    else
      errors[#errors + 1] = "feedback.waitMs must be a whole number of ms; ignored"
    end
  end
  if f.refresh ~= nil then
    if type(f.refresh) == "boolean" then
      out.refresh = f.refresh
    else
      errors[#errors + 1] = "feedback.refresh must be true or false; ignored"
    end
  end
  return out
end

--- Check a connection's facts against the profile and fill their defaults. Nothing here refuses the
--- device whole: a field that fails is logged and takes its default, and a capability beyond the profile
--- is dropped.
--- @param d table|nil
--- @param profile LightCaps A checked profile.
--- @return LightDevice|nil device Nil only when d is not a table.
--- @return string[] errors
function Caps.device(d, profile)
  if type(d) ~= "table" then
    return nil, { "the device is not a table" }
  end
  local errors = {}
  unknown(errors, "", d, DEVICE_FIELDS)
  --- @type LightDevice
  local out = {}
  capabilities(errors, d, profile, out)
  out.members = members(errors, d.members)
  out.colorWhileOff = "send"
  if d.colorWhileOff ~= nil then
    if COLOR_WHILE_OFF[d.colorWhileOff] then
      out.colorWhileOff = d.colorWhileOff
    else
      errors[#errors + 1] =
        string.format('colorWhileOff %q is not "send" or "hold"; ignored', tostring(d.colorWhileOff))
    end
  end
  out.levelSteps = Caps.LEVEL_STEPS
  if d.levelSteps ~= nil then
    if whole(d.levelSteps) and d.levelSteps > 0 then
      out.levelSteps = d.levelSteps
    else
      errors[#errors + 1] = "levelSteps must be a whole number of steps above 0; ignored"
    end
  end
  out.extras = profile.extras == true
  if d.extras ~= nil then
    if type(d.extras) ~= "boolean" then
      errors[#errors + 1] = "extras must be true or false; ignored"
    elseif d.extras and not out.extras then
      errors[#errors + 1] = "extras is beyond the profile; dropped"
    else
      out.extras = d.extras
    end
  end
  out.fade = fade(errors, d.fade, profile, out.dims)
  out.feedback = feedback(errors, d.feedback)
  return out, errors
end

--- Whether two checked values are the same, compared all the way down.
--- @param a any
--- @param b any
--- @return boolean
function Caps.same(a, b)
  if a == b then
    return true
  end
  if type(a) ~= "table" or type(b) ~= "table" then
    return false
  end
  for k, v in pairs(a) do
    if not Caps.same(v, b[k]) then
      return false
    end
  end
  for k in pairs(b) do
    if a[k] == nil then
      return false
    end
  end
  return true
end

--- Whether a device's change can be stopped part way: an "own" fade runs its lengths to the end.
--- @param device LightDevice
--- @return boolean
function Caps.stops(device)
  return device.fade.kind ~= "own"
end

-----------------------------------------------------------------------------------------------------
-- What the proxy is told
-----------------------------------------------------------------------------------------------------

--- @param v boolean
--- @return string
local function bool(v)
  return v and "True" or "False"
end

--- Every static capability driver.xml declares for the light, in its order.
--- @param profile LightCaps A checked light.
--- @return LightCapRow[]
function Caps.expected(profile)
  local dims, color, cct = profile.dims, profile.color, profile.cct ~= nil
  local fades = profile.fades
  local links = profile.links ~= nil
  local known = profile.known
  local range = type(profile.cct) == "table" and profile.cct or { minK = Caps.CCT_MIN, maxK = Caps.CCT_MAX }
  --- @param key string
  --- @param value string
  --- @return LightCapRow
  local function row(key, value)
    return { key = key, value = value }
  end
  -- Each key the proxy is told for a device at runtime (Caps.dynamic) corrects these either way.
  return {
    row("dimmer", bool(dims)),
    row("set_level", bool(dims)),
    row("supports_target", bool(dims)),
    -- on_off, ramp_level and supports_default_on are deprecated in OS 3.3.2, but Composer's test panel still
    -- shows the On and Off buttons, the Ramp button and the Default On preset editor by them.
    row("on_off", "True"),
    -- A light that does not fade offers no Ramp: it does nothing with a ramp's rate.
    row("ramp_level", bool(dims and fades)),
    row("supports_default_on", bool(profile.defaultOn)),
    row("supports_brightness_stop", bool(dims and fades)),
    row("click_rates", bool(dims and fades)),
    row("hold_rates", bool(dims and fades)),
    -- Declared rather than left out, as Composer's test panel can treat a missing capability apart from its default.
    row("has_fixed_ramp_rate", "False"),
    row("fixed_ramp_rate", "0"),
    row("brightness_rate_min", "0"),
    row("brightness_rate_max", tostring(profile.maxMs)),
    -- The proxy reads no rate default from either list, so this and color_rate_default are inert.
    row("brightness_rate_default", "0"),
    row("click_rate_min", "0"),
    row("click_rate_max", tostring(Caps.RATE_MAX)),
    row("hold_rate_min", "1000"),
    row("hold_rate_max", "86400000"),
    -- A profile that learns color from its device leaves it off until the device's capabilities turn it on.
    row("supports_color", bool(known and color)),
    row("supports_color_correlated_temperature", bool(known and cct)),
    row("color_correlated_temperature_min", tostring(known and cct and range.minK or Caps.CCT_MIN)),
    row("color_correlated_temperature_max", tostring(known and cct and range.maxK or Caps.CCT_MAX)),
    row("color_trace_tolerance", "2"),
    row("supports_color_stop", bool((dims or color or cct) and fades)),
    row("color_rate_behavior", fades and "1" or "0"),
    row("color_rate_min", "0"),
    row("color_rate_max", tostring(profile.maxMs)),
    row("color_rate_default", "0"),
    row("has_button_events", bool(links)),
    row("has_leds", bool(links)),
    row("advanced_scene_support", bool(profile.scenes)),
    row("reduced_als_support", "False"),
    row("brightness_on_mode_preset", bool(profile.onModes and dims)),
    row("brightness_on_mode_previous", bool(profile.onModes and dims)),
    row("color_on_mode_fade", bool(profile.onModes and (color or cct))),
    row("color_on_mode_preset", bool(profile.onModes and (color or cct))),
    row("color_on_mode_previous", bool(profile.onModes and (color or cct))),
    row("has_extras", bool(profile.extras)),
    row("disable_flash", bool(not profile.flash)),
    row("cold_start", "False"),
    row("hide_proxy_properties", "False"),
    row("hide_proxy_events", "False"),
    row("multi_click", "False"),
    row("supports_broadcast_scenes", "False"),
    row("supports_multichannel_scenes", "False"),
    row("load_group_support", bool(profile.loadGroups)),
  }
end

--- The full dynamic set the proxy is told for a device: every key, every time. The rate bounds go with
--- every send, since bounds of 0 and 0 make the proxy reject its own 750 ms default.
--- @param device LightDevice A checked device.
--- @param profile LightCaps A checked profile.
--- @return LightDynamicCaps
function Caps.dynamic(device, profile)
  local dims, color, cct = device.dims, device.color, device.cct ~= nil
  local stops = Caps.stops(device)
  local own = device.fade.own
  -- An "own" fade that takes time to change has one rate, which the proxy shows as fixed.
  local fixed = own and own.changeMs > 0 and own.changeMs or nil
  local maxMs = device.fade.maxMs
  --- @type LightDynamicCaps
  local caps = {
    dimmer = dims,
    set_level = dims,
    supports_target = dims,
    -- As driver.xml declares it: a profile without fades offers no Ramp.
    ramp_level = dims and profile.fades == true,
    supports_brightness_stop = dims and stops,
    has_fixed_ramp_rate = fixed ~= nil,
    fixed_ramp_rate = fixed or 0,
    brightness_rate_min = fixed or 0,
    brightness_rate_max = fixed or maxMs,
    supports_color = color,
    supports_color_correlated_temperature = cct,
    -- The proxy passes a brightness stop on only to a light that has a color stop, so one that dims has both.
    supports_color_stop = (dims or color or cct) and stops,
    color_rate_behavior = stops and 1 or 0,
    color_rate_min = 0,
    color_rate_max = maxMs,
    has_extras = device.extras,
    cold_start = false,
    color_trace_tolerance = 2,
  }
  if cct then
    caps.color_correlated_temperature_min = device.cct.minK
    caps.color_correlated_temperature_max = device.cct.maxK
  end
  return caps
end

return Caps
