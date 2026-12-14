--- A shade as a panel shows it. What it offers is read from the setup it gives its navigators: whether it can be
--- set to a level, whether it can be stopped, and the levels it calls open and closed.

require("lib.utils")

--- @class ShadeInfo
--- @field hasLevel boolean Can be sent to a level rather than only up and down.
--- @field discrete boolean Can be sent to any level, not only to its named ones.
--- @field canStop boolean Can be stopped while it moves.
--- @field level number|nil Where it is.
--- @field target number|nil Where it was last sent.
--- @field open boolean Fully open.
--- @field closed boolean Fully closed.
--- @field opening boolean Moving toward open.
--- @field closing boolean Moving toward closed.
--- @field openLevel number The level it calls open.
--- @field closedLevel number The level it calls closed.

local Shades = {}

--- Shade variables whose change means its pages are built again.
Shades.WATCHED = { 1001, 1002, 1003, 1004, 1005, 1008, 1009 }

local VAR = { FULLY_CLOSED = 1001, FULLY_OPEN = 1003, LEVEL = 1004, TARGET = 1005, OPENING = 1008, CLOSING = 1009 }

--- A document's tree.
--- @param xml string The document.
--- @return table<string, any> tree Each element by its name, as ParseXml gives it; empty where it is not one.
local function parse(xml)
  local ok, tree = pcall(ParseXml, xml)
  return ok and type(tree) == "table" and tree or {}
end

--- Whether one of a shade's variables is set.
--- @param shade integer The shade.
--- @param id integer The variable.
--- @return boolean set True where it reads true or 1.
local function set(shade, id)
  return toboolean(C4:GetDeviceVariable(shade, id))
end

--- What a shade offers and where it is, from the setup it gives its navigators and its variables.
--- @param shade integer The shade.
--- @return ShadeInfo info What a panel shows of it.
function Shades.read(shade)
  local _, setup = next(parse(tostring(SendUIRequest(shade, "GET_SETUP", {}) or "")))
  setup = type(setup) == "table" and setup or {}
  local capabilities = GetDeviceData(shade, "capabilities")
  capabilities = type(capabilities) == "table" and capabilities or {}
  local levels = Select(setup, "levels", "level") or {}
  levels = IsList(levels) and levels or { levels }
  --- One of the setup's flags, or its default where the setup does not say.
  local function yes(name, default)
    local value = setup[name]
    if value == nil then
      return default
    end
    return toboolean(value)
  end
  --- A named level of the setup, else the capability, else the usual value.
  local function named(name, capability, usual)
    for _, level in ipairs(levels) do
      local attributes = type(level) == "table" and level._attr or {}
      if attributes.name == name and tonumber(attributes.level) then
        return tonumber(attributes.level)
      end
    end
    return tonumber(capabilities[capability]) or usual
  end
  return {
    hasLevel = yes("has_level", false),
    discrete = yes("level_discrete_control", false),
    -- A shade that does not say can be stopped.
    canStop = yes("can_stop", true),
    level = tonumber(C4:GetDeviceVariable(shade, VAR.LEVEL)),
    target = tonumber(C4:GetDeviceVariable(shade, VAR.TARGET)),
    open = set(shade, VAR.FULLY_OPEN),
    closed = set(shade, VAR.FULLY_CLOSED),
    opening = set(shade, VAR.OPENING),
    closing = set(shade, VAR.CLOSING),
    openLevel = named("Open", "level_open", 100),
    closedLevel = named("Closed", "level_closed", 0),
  }
end

--- Where a moving shade is heading, when it says: the level it was last sent to.
--- @param info ShadeInfo The shade, as Shades.read gives it.
--- @return number|nil level Nil while it stands or does not say.
function Shades.target(info)
  if (info.opening or info.closing) and info.target ~= nil and info.target >= 0 then
    return info.target
  end
  return nil
end

--- Where a shade is, in a word.
--- @param info ShadeInfo The shade, as Shades.read gives it.
--- @return string text Empty where it says nothing.
function Shades.text(info)
  if info.opening then
    return "Opening"
  elseif info.closing then
    return "Closing"
  elseif info.open then
    return "Open"
  elseif info.closed then
    return "Closed"
  elseif info.hasLevel and info.level ~= nil and info.level >= 0 then
    return string.format("%d%%", info.level)
  end
  return ""
end

--- The command that opens, closes or stops a shade, or sends it to a level.
--- @param info ShadeInfo The shade, as Shades.read gives it.
--- @param action "open"|"close"|"stop"|"level" What it is told.
--- @param level? number Where it is sent, for `level`.
--- @return string command, table<string, number> params
function Shades.command(info, action, level)
  if action == "stop" then
    return "STOP", {}
  elseif action == "level" then
    return "SET_LEVEL_TARGET", { LEVEL_TARGET = level }
  elseif info.hasLevel then
    return "SET_LEVEL_TARGET", { LEVEL_TARGET = action == "open" and info.openLevel or info.closedLevel }
  end
  return action == "open" and "UP" or "DOWN", {}
end

return Shades
