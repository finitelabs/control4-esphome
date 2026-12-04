--- Hold modes: their names and the forms the proxy sends them in. Pure.
---
--- "Off" follows the schedule. "Until Next" holds until the schedule's next event, and "Next Event" is taken
--- as it. "Permanent" holds until released. Any other mode a device offers is its own, taken as it is named.

local Holds = {}

Holds.OFF = "Off"
Holds.NEXT = "Until Next"
Holds.PERMANENT = "Permanent"

--- The names the proxy may send for a mode, mapped to the library's.
local ALIASES = {
  ["off"] = Holds.OFF,
  ["until next"] = Holds.NEXT,
  ["next event"] = Holds.NEXT,
  ["permanent"] = Holds.PERMANENT,
}

--- A hold mode as the library names it, from one the proxy sent; nil for an empty or non-string mode.
--- @param mode any
--- @return string|nil
function Holds.name(mode)
  if type(mode) ~= "string" or mode == "" then
    return nil
  end
  return ALIASES[mode:lower()] or mode
end

--- The hold modes a schedule run by the library offers: holds need events to hold against.
--- @param hasEvents boolean
--- @return string[]
function Holds.libraryModes(hasEvents)
  if hasEvents then
    return { Holds.OFF, Holds.NEXT, Holds.PERMANENT }
  end
  return { Holds.OFF }
end

return Holds
