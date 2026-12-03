--- The thermostatV2 drivers of a repo, each loaded as its OSS build compiles it, for the conformance run:
--- which drivers are thermostats, and the one thermostat each one's chunk makes.

local F = require("c4_fixtures")
local Thermostat = require("lib.thermostat")

local D = {}

--- @param path string
--- @return string|nil
local function read(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local text = f:read("*a")
  f:close()
  return text
end

D.root = F.repoRoot

--- Every driver folder under drivers/ whose driver.xml names the thermostatV2 proxy, sorted.
--- @param root string
--- @return string[] folders
function D.thermostats(root)
  local folders = {}
  local pipe = assert(io.popen(string.format("cd %q && ls -d drivers/*/ 2>/dev/null", root)))
  for line in pipe:lines() do
    local folder = line:match("^drivers/([^/]+)/$")
    local xml = folder and read(string.format("%s/drivers/%s/driver.xml", root, folder))
    if xml and xml:match("<proxy[^>]*>%s*thermostatV2%s*</proxy>") then
      folders[#folders + 1] = folder
    end
  end
  pipe:close()
  table.sort(folders)
  return folders
end

--- The driver's driver.xml.
--- @param root string
--- @param folder string
--- @return string|nil
function D.xml(root, folder)
  return read(string.format("%s/drivers/%s/driver.xml", root, folder))
end

--- The driver's driver.lua path.
--- @param root string
--- @param folder string
--- @return string
function D.path(root, folder)
  return string.format("%s/drivers/%s/driver.lua", root, folder)
end

--- Load a driver's chunk as its OSS build compiles it, and the one thermostat it made there.
--- @param root string
--- @param folder string
--- @return Thermostat|nil thermostat
--- @return string|nil err Why there is none: the chunk raised, made no thermostat, or made more than one.
function D.load(root, folder)
  local before = #Thermostat.made
  local ok, err = pcall(F.dofileBuild, D.path(root, folder), "oss")
  if not ok then
    return nil, tostring(err)
  end
  local made = #Thermostat.made - before
  if made == 0 then
    return nil, "driver.lua makes no thermostat in its main chunk: call Thermostat.new at the top level"
  elseif made > 1 then
    return nil, string.format("driver.lua makes %d thermostats: one thermostat per driver", made)
  end
  return Thermostat.made[#Thermostat.made], nil
end

D.answerConfig = F.answerConfig
D.seedProperties = F.seedProperties

return D
