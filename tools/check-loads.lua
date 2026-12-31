#!/usr/bin/env lua
--- Loads a packaged driver with nothing but the modules it bundles, as a controller does, and fails when one of its
--- requires finds no module that the build has. Its start-up runs too, for the requires made there. A module the build
--- doesn't have either, as an optional one a driver tries with pcall or one the controller provides, is not counted.
---
--- Usage: from the driver's build directory, as gen-squishy is run:
---   cd build/oss/drivers/<name>
---   luajit ../../../../tools/check-loads.lua ../../../../dist/oss/source/<name>.lua

local packaged = assert(arg[1], "usage: check-loads.lua <packaged driver.lua>")

package.path = table.concat({
  "../../src/?.lua",
  "../../src/?/init.lua",
  "../../vendor/?.lua",
  "../../vendor/?/init.lua",
  "./?.lua",
  "./?/init.lua",
}, ";")

local before_shim = {}
for k in pairs(package.loaded) do
  before_shim[k] = true
end
dofile("../../../../test/c4_shim.lua")
package.loaded["c4_shim"] = true
do
  local fixtures = dofile("../../../../test/c4_fixtures.lua")
  local f = assert(io.open("driver.xml"))
  local xml = f:read("*a")
  f:close()
  fixtures.answerConfig(xml)
  fixtures.seedProperties(xml)
end

-- Only the package's own preloads are left to find a module in.
for k in pairs(package.loaded) do
  if not before_shim[k] and k ~= "c4_shim" then
    package.loaded[k] = nil
  end
end
local build_path = package.path
package.path, package.cpath = "", ""

local missing = {}
local require_ = require
require = function(name)
  local ok, loaded = pcall(require_, name)
  if not ok then
    if
      tostring(loaded):find("module '" .. tostring(name) .. "' not found", 1, true)
      and package.searchpath(name, build_path)
    then
      missing[name] = true
    end
    error(loaded, 2)
  end
  return loaded
end

local chunk = assert(loadfile(packaged))
pcall(chunk)
if OnDriverInit then
  pcall(OnDriverInit)
end
if OnDriverLateInit then
  pcall(OnDriverLateInit)
end

local names = {}
for name in pairs(missing) do
  names[#names + 1] = name
end
table.sort(names)
if #names > 0 then
  io.stderr:write(string.format("%s requires modules it doesn't bundle: %s\n", packaged, table.concat(names, ", ")))
  os.exit(1)
end
