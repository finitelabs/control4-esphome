--- Embedded drivers: the drivers a host driver embeds in its own package, from the `embedded_drivers` answer. A host
--- calls `install` at every start, which updates those the project uses, and makes no install of its own.

require("lib.utils")
local log = require("lib.logging")

--- @class Embedded
local Embedded = {}
Embedded.__index = Embedded

--- A driver that loads this module calls `install` from OnDriverLateInit.
--- @type LibraryRestore
Embedded.RESTORE = { method = "install", phase = "OnDriverLateInit" }

-- The drivers each host embeds, by the host's `.c4z` name. `tools/preprocess.py` writes the list in, under the names
-- the build packages them as, so no driver types it.
local EMBEDDED = {
  -- #embedded-drivers
}

--- @return Embedded
function Embedded:new()
  return setmetatable({}, self)
end

-- Older systems have no GetDriverFileName. Find the host by its own item in the project.
local function host()
  local own = C4.GetDriverFileName and C4:GetDriverFileName()
  if own then
    return own
  end
  local me = tointeger(C4:GetDeviceID())
  for file in pairs(EMBEDDED) do
    for id in pairs(C4:GetDevicesByC4iName(file) or {}) do
      if tointeger(id) == me then
        return file
      end
    end
  end
end

--- Updates the drivers this host embeds that the project has items of, as InstallDrivers does: each only when those
--- items run an older version than this driver, so updating a host updates them too. A file the project has no item of
--- is left out: lib.companions installs it just before it adds the first. Only the item of this driver's file with the
--- lowest id does this, so a project with many of them checks once. A driver that embeds none does nothing. An error is
--- logged, never raised, so the rest of OnDriverLateInit runs. A host that shows its update status, or checks for
--- updates itself, can say from the result that an install failed, and call this again: one whose write or update was
--- lost is asked for again.
--- @return Deferred<string[], string> installed As InstallDrivers; resolves with none when there is nothing to
---   install, or when another item of this driver does it.
function Embedded:install()
  local ok, installed = pcall(function()
    local own = host()
    local files = own and EMBEDDED[own]
    if IsEmpty(files or {}) then
      if not IsEmpty(EMBEDDED) then
        log:info("Embedded: %s is not a driver that embeds others under its build name", tostring(own))
      end
      return nil
    end
    local me = tointeger(C4:GetDeviceID())
    for id in pairs(C4:GetDevicesByC4iName(own) or {}) do
      if tointeger(id) < me then
        return nil
      end
    end
    local packages = {}
    for _, file in ipairs(files) do
      if not IsEmpty(C4:GetDevicesByC4iName(file) or {}) then
        packages[#packages + 1] = { name = file }
      end
    end
    log:info("Embedded: checking %d of %d embedded drivers the project uses", #packages, #files)
    if #packages == 0 then
      return nil
    end
    local result = InstallDrivers(packages)
    result:next(nil, function(reason)
      log:warn("Embedded: could not install the drivers this driver embeds: %s", tostring(reason))
    end)
    return result
  end)
  if not ok then
    log:error("Embedded: could not install the drivers this driver embeds: %s", tostring(installed))
    return reject(tostring(installed))
  end
  return installed or resolve({})
end

--- Prepare selected packages before an explicit add outside lib.companions. No devices are added or bound.
--- @param files string[]
--- @return Deferred<string[], string> Files written. Rejects if a requested package is unavailable.
function Embedded:prepare(files)
  local allowed, packages = {}, {}
  for _, file in ipairs(EMBEDDED[host()] or {}) do
    allowed[file] = true
  end
  for _, file in ipairs(files) do
    if allowed[file] then
      packages[#packages + 1] = { name = file, firstUse = IsEmpty(C4:GetDevicesByC4iName(file) or {}) }
    else
      log:warn("Embedded: skipping %s because this driver does not embed it", tostring(file))
    end
  end
  return InstallDrivers(packages):next(function(written)
    UnlockC4ZRoot()
    local store = C4:FileSetDir("C4Z_ROOT") ~= false
    for _, file in ipairs(files) do
      if not allowed[file] or not store or not C4:FileExists(file) then
        return reject("Embedded: unavailable package " .. tostring(file))
      end
    end
    return written
  end)
end

return Embedded:new()
