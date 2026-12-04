--- A shade as a panel shows it. What it offers is read from the setup it gives its navigators: whether it can be
--- set to a level, whether it can be stopped, and the levels it calls open and closed.

require("lib.utils")

--- @class ShadeInfo
--- @field hasLevel boolean Can be sent to a level rather than only up and down.
--- @field discrete boolean Can be sent to any level, not only to its named ones.
--- @field canStop boolean
--- @field level number|nil Where it is.
--- @field target number|nil Where it was last sent.
--- @field open boolean Fully open.
--- @field closed boolean Fully closed.
--- @field opening boolean
--- @field closing boolean
--- @field openLevel number
--- @field closedLevel number

local Shades = {}

--- Shade variables whose change means its pages are built again.
Shades.WATCHED = { 1001, 1002, 1003, 1004, 1005, 1008, 1009 }

local VAR = { FULLY_CLOSED = 1001, FULLY_OPEN = 1003, LEVEL = 1004, TARGET = 1005, OPENING = 1008, CLOSING = 1009 }

--- @param shade integer
--- @param id integer
--- @return boolean
local function set(shade, id)
  local value = tostring(C4:GetDeviceVariable(shade, id) or ""):lower()
  return value == "1" or value == "true"
end

--- @param shade integer
--- @return ShadeInfo
function Shades.read(shade)
  local setup = tostring(C4:SendUIRequest(shade, "GET_SETUP", {}) or "")
  local capabilities = tostring(C4:GetDeviceData(shade, "capabilities") or "")
  local function yes(name, default)
    local value = setup:match("<" .. name .. ">([^<]*)</" .. name .. ">")
    if value == nil then
      return default
    end
    return value:lower() == "true"
  end
  --- A named level of the setup, else the capability, else the usual value.
  local function named(name, capability, usual)
    local preset = setup:match('<level name="' .. name .. '"[^>]-%slevel="(%-?[%d%.]+)"')
    return tonumber(preset)
      or tonumber(capabilities:match("<" .. capability .. ">([^<]*)</" .. capability .. ">"))
      or usual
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
--- @param info ShadeInfo
--- @return number|nil
function Shades.target(info)
  if (info.opening or info.closing) and info.target ~= nil and info.target >= 0 then
    return info.target
  end
  return nil
end

--- Where a shade is, in a word.
--- @param info ShadeInfo
--- @return string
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
--- @param info ShadeInfo
--- @param action "open"|"close"|"stop"|"level"
--- @param level? number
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
