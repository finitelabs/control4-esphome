--- Write a thermostat driver's thermostat capabilities into its build's driver.xml, from the profile its chunk
--- gave Thermostat.new. gen-squishy.lua runs it in the build's driver folder, with the driver loaded, so the
--- source driver.xml carries none of these keys.

local Caps = require("lib.thermostat.caps")

--- So a reader of a thermostat driver's source driver.xml knows the build writes its capabilities.
local COMMENT =
  "<!-- The thermostat's capabilities are the build's, written from the profile the driver gives Thermostat.new. -->"

--- The element for key between from and to, where the capabilities element opens and closes.
--- @param xml string
--- @param key string
--- @param from integer
--- @param to integer
--- @return integer|nil start, integer|nil stop
local function findKey(xml, key, from, to)
  local s, e = xml:find("<" .. key .. "%s*/>", from)
  if not s or e > to then
    s, e = xml:find("<" .. key .. ">[^<]*</" .. key .. ">", from)
  end
  if s and e <= to then
    return s, e
  end
  return nil, nil
end

--- Put element in place of key's, or last in the capabilities element.
--- @param xml string
--- @param key string
--- @param element string
--- @param s integer|nil
--- @param e integer|nil
--- @param close integer
--- @param indent string
--- @return string
local function place(xml, key, element, s, e, close, indent)
  if s then
    return xml:sub(1, s - 1) .. element .. xml:sub(e + 1)
  end
  return xml:sub(1, close - 1):gsub("[ \t]*$", "") .. indent .. "  " .. element .. "\n" .. indent .. xml:sub(close)
end

--- @param thermostat Thermostat The thermostat the driver's chunk made.
--- @param path string The build's driver.xml.
return function(thermostat, path)
  local f = assert(io.open(path, "rb"))
  local xml = f:read("*a")
  f:close()
  local at = xml:find("<capabilities[%s/>]")
  if not at or (xml:sub(1, at - 1):gsub("%s+$", "")):sub(-#COMMENT) ~= COMMENT then
    error(path .. " needs this line just above its <capabilities> element:\n  " .. COMMENT, 0)
  end
  local emptyStart, emptyEnd = xml:find("<capabilities%s*/>")
  if emptyStart then
    local lineIndent = xml:sub(1, emptyStart - 1):match("([ \t]*)$") or ""
    xml = xml:sub(1, emptyStart - 1) .. "<capabilities>\n" .. lineIndent .. "</capabilities>" .. xml:sub(emptyEnd + 1)
  end
  local open = select(2, xml:find("<capabilities>", 1, true))
  local close = xml:find("</capabilities>", 1, true)
  if not open or not close then
    error(path .. " has no <capabilities> element for the thermostat's capabilities")
  end
  local indent = xml:sub(1, close - 1):match("\n([ \t]*)[^\n]*$") or ""
  for _, cap in ipairs(Caps.static(thermostat.profile)) do
    local element = string.format("<%s>%s</%s>", cap.key, cap.value, cap.key)
    local s, e = findKey(xml, cap.key, open, close)
    xml = place(xml, cap.key, element, s, e, close, indent)
    close = xml:find("</capabilities>", 1, true)
  end
  local block = Caps.scheduleDefault(thermostat.profile, indent .. "  ")
  if block then
    local s, e = xml:find("<schedule_default[%s>].-</schedule_default>", open)
    if s and e > close then
      s, e = nil, nil
    end
    xml = place(xml, "schedule_default", block, s, e, close, indent)
  end
  f = assert(io.open(path, "wb"))
  f:write(xml)
  f:close()
end
