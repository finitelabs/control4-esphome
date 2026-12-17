-- lib.embedded's install, and that a host installs the drivers it embeds only through it: test_driver_restores holds
-- each host in the embedded_drivers answer to calling it, and no driver code of the repo calls InstallDrivers itself.
-- The template owns this file.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_embedded_drivers.lua

local T = require("testlib")

require("c4_shim")
require("lib.utils")
local F = require("c4_fixtures")

local root = F.repoRoot()

--- @param text string
--- @return boolean
local function installs(text)
  for line in text:gmatch("[^\n]+") do
    if line:match("InstallDrivers%s*%(") and not line:match("^%s*%-%-") then
      return true
    end
  end
  return false
end

T.section("A call is found, and a comment isn't")
T.eq("a call", installs('local x = 1\nInstallDrivers({ { name = "a.c4z" } })\n'), true)
T.eq("a call in an expression", installs("  return InstallDrivers (packages):next(done)\n"), true)
T.eq("a commented-out call", installs('  -- InstallDrivers({ { name = "a.c4z" } })\n'), false)
T.eq("no call", installs("local companions = require('lib.companions')\n"), false)

local ME = C4:GetDeviceID()

--- What `install` asks InstallDrivers for, in a project of this driver's items with these ids besides its own, and one
--- item of each embedded file named in `used`.
--- @param list string
--- @param others? integer[]
--- @param used? string[]
--- @return table[]
local function asked(list, others, used)
  local devices = { [tostring(ME)] = { deviceName = "Hub", driverFileName = "example.c4z" } }
  for i, file in ipairs(used or { "example.light.c4z", "example_lock.c4z" }) do
    devices[tostring(9000 + i)] = { deviceName = file, driverFileName = file }
  end
  for _, id in ipairs(others or {}) do
    devices[tostring(id)] = { deviceName = "Hub " .. id, driverFileName = "example.c4z" }
  end
  ShimSetDevices(devices)
  local seen, installDrivers = {}, InstallDrivers
  InstallDrivers = function(packages)
    seen[#seen + 1] = packages
    return resolve({})
  end
  F.builtEmbedded(list):install()
  InstallDrivers = installDrivers
  return seen
end

local HUB = '["example.c4z"] = { "example.light.c4z", "example_lock.c4z" },'

T.section("install updates what this host embeds and the project uses, from the item of its file with the lowest id")
T.eq("a host alone in the project installs each file it embeds, with no body", asked(HUB), {
  { { name = "example.light.c4z" }, { name = "example_lock.c4z" } },
})
T.eq("so does the host item with the lowest id", asked(HUB, { ME + 1 }), {
  { { name = "example.light.c4z" }, { name = "example_lock.c4z" } },
})
T.eq("another host item installs nothing", asked(HUB, { ME - 1 }), {})
T.eq("a driver another host's list names, not this one's, installs nothing", asked('["other.c4z"] = { "x.c4z" },'), {})
T.eq("a repo that embeds nothing installs nothing", asked(""), {})
T.eq("a file the project has no item of is left out", asked(HUB, {}, { "example_lock.c4z" }), {
  { { name = "example_lock.c4z" } },
})
T.eq("with none in the project, nothing is asked for", asked(HUB, {}, {}), {})
do
  ShimSetDevices({})
  local installDrivers = InstallDrivers
  InstallDrivers = function()
    error("the store is gone")
  end
  local ok = pcall(function()
    F.builtEmbedded(HUB):install()
  end)
  InstallDrivers = installDrivers
  T.eq("an install that raises is logged, not raised", ok, true)
end
T.eq(
  "a driver owes install in OnDriverLateInit",
  F.builtEmbedded("").RESTORE,
  { method = "install", phase = "OnDriverLateInit" }
)

T.section("The hosts are read from an answer the answers file folded")
T.eq(
  "each host, once, also one only on the folded line",
  F.embeddedHosts("_commit: v1\nembedded_drivers: hub:hub_light hub:hub_lock\n    other_hub:other_light\nfixed: true\n"),
  { "hub", "other_hub" }
)
T.eq("a quoted answer", F.embeddedHosts("embedded_drivers: 'hub:hub_light'\n"), { "hub" })
T.eq("no answer", F.embeddedHosts("_commit: v1\nembedded_drivers: ''\n"), {})

T.section("No driver code installs drivers itself")
local pipe =
  assert(io.popen(string.format("cd '%s' && find drivers src -name '*.lua' -not -path 'src/lib/*' 2>/dev/null", root)))
local installing = {}
for path in pipe:lines() do
  local file = io.open(root .. "/" .. path)
  if file and installs(file:read("*a")) then
    installing[#installing + 1] = path
  end
  if file then
    file:close()
  end
end
pipe:close()
table.sort(installing)
T.eq("only the template's libraries call InstallDrivers", installing, {})

T.finish()
