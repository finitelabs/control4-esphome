-- The thermostat conformance run over every thermostatV2 driver in this repo. The template owns this file: a new
-- case reaches every thermostat repo at its next copier update.
--
-- For each driver whose driver.xml names the thermostatV2 proxy, its chunk makes one thermostat at its top level,
-- its driver.xml's capabilities pass the library's checks, and it sets no command-keyed RFP for a command the
-- library handles. Then every rig test/thermostat_rigs.lua
-- gives for it runs the cases in test/thermostat_conformance.lua.
--
-- test/thermostat_rigs.lua is the repo's own: { version = C.RIG_VERSION, rigs = { [folder] = { ThermostatRig, ... } } },
-- each rig loading its driver as it ships and faking only its transport.

local T = require("testlib")

require("c4_shim")

local C = require("thermostat_conformance")
local D = require("thermostat_drivers")
local Thermostat = require("lib.thermostat")

-- The commands lib.thermostat handles on the proxy and link bindings, as its handlers list them.
local LIBRARY_COMMANDS = require("lib.thermostat.handlers").COMMANDS

local root = D.root()
local thermostats = D.thermostats(root)
local rigsFile = io.open(root .. "/test/thermostat_rigs.lua")
local hasRigs = rigsFile ~= nil
if rigsFile then
  rigsFile:close()
end

-- A repo with no thermostat driver yet has nothing to prove, unless it gives rigs.
if #thermostats == 0 and not hasRigs then
  print("No thermostatV2 driver under drivers/ and no test/thermostat_rigs.lua: nothing to prove.")
  T.finish()
  return
end

for _, folder in ipairs(thermostats) do
  T.section(folder .. ": its chunk makes one thermostat at its top level, and takes no library command itself")
  for _, cmd in ipairs(LIBRARY_COMMANDS) do
    RFP[cmd] = nil
  end
  local xml = D.xml(root, folder) or ""
  D.seedProperties(xml)
  local restoreConfig = D.answerConfig(xml)
  local thermostat, err = D.load(root, folder)
  T.check(folder .. ": driver.lua loads and makes its thermostat", thermostat ~= nil, err)
  if thermostat then
    T.eq(folder .. ": at the API this library is", thermostat.given.api, Thermostat.API)
    thermostat:_load()
    T.eq(folder .. ": driver.xml's capabilities pass the library's checks", thermostat.capErrors, {})
  end
  restoreConfig()
  local taken = {}
  for _, cmd in ipairs(LIBRARY_COMMANDS) do
    if RFP[cmd] ~= nil then
      taken[#taken + 1] = cmd
    end
  end
  T.eq(folder .. ": no command-keyed RFP names a command the library handles", taken, {})
end

local ok, rigsOrErr = pcall(require, "thermostat_rigs")
T.section("test/thermostat_rigs.lua")
T.check("test/thermostat_rigs.lua loads", ok, not ok and tostring(rigsOrErr) or nil)
if not ok then
  T.finish()
  return
end
local file = rigsOrErr
T.eq(
  "it is written for the rig interface these cases take",
  type(file) == "table" and file.version or nil,
  C.RIG_VERSION
)
local rigs = type(file) == "table" and type(file.rigs) == "table" and file.rigs or {}

local isThermostat = {}
for _, folder in ipairs(thermostats) do
  isThermostat[folder] = true
  local list = rigs[folder]
  T.check(
    folder .. ": has at least one rig",
    type(list) == "table" and #list > 0,
    "test/thermostat_rigs.lua gives none"
  )
end
for folder in pairs(rigs) do
  T.check(
    folder .. ": a rig is for a thermostatV2 driver",
    isThermostat[folder] == true,
    "drivers/" .. folder .. " is not one"
  )
end

if file.version == C.RIG_VERSION then
  for _, folder in ipairs(thermostats) do
    for index, rig in ipairs(rigs[folder] or {}) do
      rig.folder = folder
      rig.name = rig.name or string.format("%s rig %d", folder, index)
      C.run(T, rig)
    end
  end
end

T.finish()
