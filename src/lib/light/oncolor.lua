--- The on's choice, pure: the level an on goes to, the color it comes on in, the Dim-To-Warm color a level
--- carries, and whether a color is the proxy's follow-up of an on. It reads only the plain values Settings
--- and Picks give it, and gives colors in the form the device takes them.

local Color = require("lib.light.color")
local Range = require("lib.light.range")

--- @alias LightColorOnMode "none"|"fade"|"previous"|"preset"

--- What Settings holds that an on reads.
--- @class LightOnSettings
--- @field defaultOn boolean The profile's defaultOn: an On with no on mode goes to the Default On level.
--- @field onModes boolean The profile offers on modes: a Navigator On's follow-up is the Color On Mode's own preset.
--- @field onLo integer Min On Level, 1-100.
--- @field onHi integer Max On Level, 1-100.
--- @field presetLevel integer The Default On level, 1-100.
--- @field onModeLevel integer|nil The brightness on mode's level, 1-100; nil: none.
--- @field colorOnMode LightColorOnMode
--- @field onColor LightColor|nil The On preset's color: a preset mode's, and Dim-To-Warm's On end.
--- @field dimColor LightColor|nil Dim-To-Warm's Dim end.
--- @field onPresetId integer|nil The On preset the mode names.
--- @field onPresetOrigin integer|nil
--- @field previousColor LightColor|nil The color the light last went off in.
--- @field dimToWarm LightColor|false|nil The Dim-To-Warm color the light was last sent or showed; false: it is in another
---   color; nil: it has been sent none yet.

--- A color Control4 chose, with the preset that set it.
--- @class LightPick
--- @field color LightColor
--- @field presetId integer|nil
--- @field presetOrigin integer|nil

--- What Picks holds that an on reads.
--- @class LightOnPicks
--- @field nextOn LightPick|nil A color set while the light was off, or going off: the next on comes on in it.
--- @field picked LightPick|nil The color picked for this on cycle: levels keep it, with no on mode's color, until
---   the light goes off.
--- @field followUp boolean Open while the proxy may follow an on or level that named a brightness preset with its
---   color.

--- A choice with the preset its color is, told with the color.
--- @class LightOnColorChoice : LightOnChoice
--- @field presetId integer|nil
--- @field presetOrigin integer|nil
--- @field dimToWarm boolean|nil The color is Dim-To-Warm's.

local OnColor = {}

--- Whether an intent lights a light the library holds off, or one fading to off.
--- @param intent LightIntent
--- @param now LightNow
--- @return boolean
function OnColor.lights(intent, now)
  if now.on then
    return false
  end
  local kind = intent.kind
  return kind == "on" or kind == "toggle" or (kind == "level" and (intent.level or 0) > 0)
end

--- Whether an intent turns the light off: an off, a toggle while on, or a level of 0.
--- @param intent LightIntent
--- @param now LightNow
--- @return boolean
function OnColor.darkens(intent, now)
  local kind = intent.kind
  return kind == "off" or (kind == "toggle" and now.on == true) or (kind == "level" and (intent.level or 0) <= 0)
end

--- Whether a color intent is the proxy's follow-up of an on or level that named a brightness preset (a Navigator
--- On): a color naming a preset, on a profile with on modes the Color On Mode's own, as any other is a color
--- someone chose; without on modes any preset. Every other color is a choice.
--- @param intent LightIntent
--- @param picks LightOnPicks
--- @param settings LightOnSettings|nil
--- @return boolean
function OnColor.followUp(intent, picks, settings)
  if intent.kind ~= "color" or not picks.followUp or not intent.color then
    return false
  end
  if intent.presetId == nil or intent.presetOrigin == nil then
    return false
  end
  if not (settings and settings.onModes) then
    return true
  end
  return intent.presetId == settings.onPresetId and intent.presetOrigin == settings.onPresetOrigin
end

--- The level an On goes to: the on mode's, else the Default On level where the profile has it, else the
--- level the device kept.
--- @param now LightNow
--- @param settings LightOnSettings
--- @return integer level A C4 level, 1-100.
function OnColor.onLevel(now, settings)
  if settings.onModeLevel then
    return settings.onModeLevel
  end
  if not settings.defaultOn and now.level and now.level > 0 then
    return Range.toLevel(now.level, settings.onLo, settings.onHi)
  end
  return settings.presetLevel
end

--- The Dim-To-Warm color at a level, in the device's form; nil without Dim-To-Warm or one of its ends.
--- @param level integer A C4 level.
--- @param device LightGamut
--- @param settings LightOnSettings
--- @return LightColor|nil
function OnColor.dimToWarm(level, device, settings)
  if settings.colorOnMode ~= "fade" or not settings.onColor or not settings.dimColor then
    return nil
  end
  return Color.forDevice(Color.dimToWarm(settings.dimColor, settings.onColor, level), device)
end

--- The Dim-To-Warm color for a lit light's level, when the light or one of a group's shows it, in any mode; else nil.
--- @param inputs LightOnInputs
--- @return LightColor|nil
function OnColor.showsMix(inputs)
  local now, device, settings = inputs.now, inputs.device, inputs.settings
  local shown = now.color
  if not now.on or not shown or not device then
    return nil
  end
  local mix = OnColor.dimToWarm(Range.toLevel(now.level, settings.onLo, settings.onHi), device, settings)
  if not mix then
    return nil
  end
  if Color.same(mix.x, mix.y, mix.mode, shown.x, shown.y, mix.mode) then
    return mix
  end
  for _, member in ipairs(device.members or {}) do
    local form = Color.forDevice(mix, member)
    if form and Color.same(form.x, form.y, form.mode, shown.x, shown.y, form.mode) then
      return mix
    end
  end
  return nil
end

--- The Dim-To-Warm color a lit light takes with a level, or with an off at level 0: none while it holds a pick or is
--- in another color. One sent no color yet is in Dim-To-Warm if it shows the mix for its level.
--- @param level integer A C4 level.
--- @param inputs LightOnInputs
--- @return LightColor|nil
local function carried(level, inputs)
  local device, settings = inputs.device, inputs.settings
  if inputs.picks.picked or not device or settings.dimToWarm == false then
    return nil
  end
  if settings.dimToWarm == nil and inputs.now.color and not OnColor.showsMix(inputs) then
    return nil
  end
  return OnColor.dimToWarm(level, device, settings)
end

--- The color an on from off comes on in, by the color on mode. Previous On's color is no one's choice now.
--- @param level integer The C4 level it comes on at.
--- @param device LightDevice
--- @param settings LightOnSettings
--- @return LightColor|nil color
--- @return boolean unchosen
local function onModeColor(level, device, settings)
  local kind = settings.colorOnMode
  if kind == "fade" then
    return OnColor.dimToWarm(level, device, settings), false
  elseif kind == "previous" and settings.previousColor then
    return Color.forDevice(settings.previousColor, device), true
  elseif kind == "preset" and settings.onColor then
    return Color.forDevice(settings.onColor, device), false
  end
  return nil, false
end

--- A full color at the white the light shows as a Kelvin is that white, and the on keeps it: a light that shows a
--- white sent as a full color reports the Kelvin, which would tell the color again.
--- @param color LightColor
--- @param now LightNow
--- @return LightColor
local function keptWhite(color, now)
  local shown = now.color
  if
    color.mode == Color.FULL
    and shown
    and shown.mode == Color.CCT
    and Color.same(color.x, color.y, Color.FULL, shown.x, shown.y, Color.FULL)
  then
    return shown
  end
  return color
end

--- The C4 level the light is at now: 0 while off.
--- @param now LightNow
--- @param settings LightOnSettings
--- @return integer
local function levelNow(now, settings)
  if not now.on then
    return 0
  end
  return Range.toLevel(now.level, settings.onLo, settings.onHi)
end

--- The choice for an intent: the level and color an on goes to, the Dim-To-Warm color a level carries, or
--- the proxy's follow-up of an on. Nil for an intent that does none of these.
--- @param intent LightIntent
--- @param inputs LightOnInputs
--- @return LightOnColorChoice|nil
function OnColor.choose(intent, inputs)
  local now, device, settings, picks = inputs.now, inputs.device, inputs.settings, inputs.picks
  if intent.kind == "color" then
    if OnColor.followUp(intent, picks, settings) then
      return { level = levelNow(now, settings), color = now.color, unchosen = false, followUp = true }
    end
    return nil
  end

  local lights = OnColor.lights(intent, now)
  local level
  if intent.kind == "level" and (intent.level or 0) > 0 then
    level = intent.level
  elseif intent.kind == "on" or (lights and intent.kind == "toggle") then
    level = OnColor.onLevel(now, settings)
  elseif OnColor.darkens(intent, now) and now.on then
    -- An off under Dim-To-Warm fades to the Dim color, the formula's color at level 0.
    local dim = carried(0, inputs)
    if not dim then
      return nil
    end
    return { level = 0, color = dim, unchosen = true, followUp = false, dimToWarm = true }
  else
    return nil
  end

  local hasColor = device ~= nil and (device.color or device.cct ~= nil)
  local color, unchosen, presetId, presetOrigin, from, dimToWarm = nil, false, nil, nil, nil, false
  if hasColor then
    if lights and picks.picked then
      color = Color.forDevice(picks.picked.color, device)
      presetId, presetOrigin = picks.picked.presetId, picks.picked.presetOrigin
      from = color
    elseif lights then
      color, unchosen = onModeColor(level, device, settings)
      if color and settings.colorOnMode ~= "fade" then
        color = keptWhite(color, now)
        presetId, presetOrigin = settings.onPresetId, settings.onPresetOrigin
        from = color
      elseif color then
        from, dimToWarm = OnColor.dimToWarm(0, device, settings), true
      end
    else
      -- A level while on carries Dim-To-Warm's color, the light's own choice for no one now.
      color = carried(level, inputs)
      unchosen, dimToWarm = color ~= nil, color ~= nil
    end
  end

  if not lights and intent.kind ~= "on" and color == nil then
    return nil
  end
  return {
    level = level,
    color = color,
    unchosen = unchosen,
    followUp = false,
    presetId = presetId,
    presetOrigin = presetOrigin,
    from = from,
    dimToWarm = dimToWarm,
  }
end

--- The Dim-To-Warm color an intent sends the light: false when it sends another color, nil when it sends none. A
--- group's command or a scene's step in the light's own mix for its level counts as Dim-To-Warm's.
--- @param intent LightIntent
--- @param choice LightOnColorChoice|nil
--- @param inputs LightOnInputs
--- @return LightColor|false|nil
function OnColor.sendsDimToWarm(intent, choice, inputs)
  if choice and choice.followUp then
    return nil
  elseif intent.color then
    local device = inputs.device
    local mix = device and intent.level and OnColor.dimToWarm(intent.level, device, inputs.settings)
    return mix and Color.alike(mix, Color.forDevice(intent.color, device)) and mix or false
  elseif choice and choice.color then
    if choice.level == 0 and inputs.device.colorWhileOff == "hold" then
      -- The light drops the Dim color an off carries, and stays in the one before.
      return nil
    end
    return choice.dimToWarm and choice.color or false
  end
  return nil
end

return OnColor
