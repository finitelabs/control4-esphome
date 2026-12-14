--- The ESPHome driver's Reset Driver returns it to a fresh install, with no companion driver on its Companion Drivers
--- connection.
---
--- Run from the driver root:
---   make test
--- or:
---   ./test/run_test.sh test_esphome_reset.lua

local T = require("testlib")

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

-- Resolved against this file rather than the working directory: run_test.sh cds into test/, make test runs from the
-- repo root, and dofile takes a path rather than going through LUA_PATH.
local HERE = debug.getinfo(1, "S").source:match("^@(.*)/") or "."
local DRIVER = HERE .. "/../drivers/esphome/driver.lua"
local COMPANION_BINDING = 5001
local BRIDGE_BINDING = 4001

local F = require("c4_fixtures")
local file = assert(io.open(F.repoRoot() .. "/drivers/esphome/driver.xml", "r"))
F.seedProperties(file:read("*a"))
file:close()

function C4:GetDriverConfigInfo()
  return ""
end
function C4:GetDevicesByC4iName()
  return {}
end
function C4:UpdatePropertyList() end
function C4:AddDynamicBinding() end
function C4:RemoveDynamicBinding() end

--- The driver's connections as Director lists them: two Navigators on Companion Drivers, and a sub-driver on the
--- bridge connection.
function C4:GetBindingsByDevice()
  return {
    bindings = {
      {
        bindingid = COMPANION_BINDING,
        provider = true,
        name = "Companion Drivers",
        bindingclasses = { { class = "ESPHOME_COMPANION" } },
        boundconsumers = { { deviceid = 2982, bindingid = 5001 }, { deviceid = 3104, bindingid = 5001 } },
      },
      {
        bindingid = BRIDGE_BINDING,
        provider = true,
        name = "ESPHome Bridge",
        bindingclasses = { { class = "ESPHOME_BRIDGE" } },
        boundconsumers = { { deviceid = 700, bindingid = 4001 } },
      },
    },
  }
end

local unbound = {}
function C4:Unbind(device, binding)
  table.insert(unbound, device .. ":" .. binding)
end

dofile(DRIVER)
RefreshStatus = function() end

T.section("Reset Driver, not confirmed")
EC.Reset_Driver({ ["Are You Sure?"] = "No" })
T.eq("unbinds nothing", #unbound, 0)

T.section("Reset Driver")
EC.Reset_Driver({ ["Are You Sure?"] = "Yes" })
table.sort(unbound)
T.eq("disconnects each companion driver from Companion Drivers", table.concat(unbound, ","), "2982:5001,3104:5001")

T.finish()
