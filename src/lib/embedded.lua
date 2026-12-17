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

--- Updates the drivers this host embeds that the project has items of, as InstallDrivers does: each only when those
--- items run an older version than this driver, so updating a host updates them too. A file the project has no item of
--- is left out: lib.companions installs it just before it adds the first. Only the item of this driver's file with the
--- lowest id does this, so a project with many of them checks once. A driver that embeds none does nothing. An error is
--- logged, never raised, so the rest of OnDriverLateInit runs.
function Embedded:install()
  local ok, err = pcall(function()
    local own = C4.GetDriverFileName and C4:GetDriverFileName()
    local files = own and EMBEDDED[own]
    if IsEmpty(files or {}) then
      if not IsEmpty(EMBEDDED) then
        log:info("Embedded: %s is not a driver that embeds others under its build name", tostring(own))
      end
      return
    end
    local me = tointeger(C4:GetDeviceID())
    for id in pairs(C4:GetDevicesByC4iName(own) or {}) do
      if tointeger(id) < me then
        return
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
      return
    end
    InstallDrivers(packages):next(nil, function(reason)
      log:warn("Embedded: could not install the drivers this driver embeds: %s", tostring(reason))
    end)
  end)
  if not ok then
    log:error("Embedded: could not install the drivers this driver embeds: %s", tostring(err))
  end
end

return Embedded:new()
