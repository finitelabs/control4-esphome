-- Tests that src/lib/github-updater.lua picks the highest version the channel allows, not the
-- first release the API lists, and that a forced update never installs an older release.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_github_updater_release_order.lua

local T = require("testlib")

local updater = require("lib.github-updater")
require("drivers-common-public.global.lib")
JSON = require("JSON")
local deferred = require("deferred")
local http = require("lib.http")

local DRIVER = C4:GetDriverFileName()
local COMPANION = "example_companion.c4z"

local function release(tag, prerelease, draft)
  return {
    name = tag,
    tag_name = tag,
    prerelease = prerelease,
    draft = draft or false,
    assets = {
      { name = DRIVER, browser_download_url = "https://example.invalid/" .. tag },
      { name = COMPANION, browser_download_url = "https://example.invalid/companion-" .. tag },
    },
  }
end

-- Creation order, as the API lists it: the stable was cut after betas that carry later versions.
local RELEASES = {
  release("v2026120406-beta.1", true, true),
  release("v2026120402", false),
  release("v2026120405-beta.1", true),
  release("not-a-version", false),
  release("v2026120404-beta.1", true),
  release("v2026120401", false),
}
http.get = function()
  return deferred.new():resolve({ body = RELEASES })
end

local function latestTag(includePrereleases)
  local tag, failure
  updater:getLatestRelease("example-org/example", includePrereleases):next(function(latest)
    tag = latest.tag_name
  end, function(err)
    failure = err
  end)
  return tag, failure
end

local productionTag, productionErr = latestTag(false)
T.check(
  "Production picks the highest stable release",
  productionTag == "v2026120402",
  string.format("got %s (%s)", tostring(productionTag), tostring(productionErr))
)

local prereleaseTag, prereleaseErr = latestTag(true)
T.check(
  "Prerelease picks the highest release, beta included, over an older stable listed first",
  prereleaseTag == "v2026120405-beta.1",
  string.format("got %s (%s)", tostring(prereleaseTag), tostring(prereleaseErr))
)

--- installed is one version for both drivers, or a table of version by filename.
local function outdatedAssets(installed, includePrereleases, forceUpdate)
  GetDriverVersion = function(filename)
    return type(installed) == "table" and installed[filename] or installed
  end
  local names, failure
  updater
    :getOutdatedDriverAssets("example-org/example", { DRIVER, COMPANION }, includePrereleases, forceUpdate)
    :next(function(assets)
      names = {}
      for _, asset in ipairs(assets) do
        table.insert(names, asset.name)
      end
    end, function(err)
      failure = err
    end)
  return names, failure
end

local function checkAssets(name, expected, names, failure)
  local got = names and table.concat(names, ", ") or ("error: " .. tostring(failure))
  T.check(name, got == table.concat(expected, ", "), "got " .. got)
end

checkAssets(
  "a forced update on Production from a newer beta does not downgrade",
  {},
  outdatedAssets("2026120405-beta.1", false, true)
)
checkAssets(
  "a forced update reinstalls the same version",
  { DRIVER, COMPANION },
  outdatedAssets("2026120402", false, true)
)
checkAssets("an unforced update skips the same version", {}, outdatedAssets("2026120402", false, false))
checkAssets(
  "an unforced update installs a newer release",
  { DRIVER, COMPANION },
  outdatedAssets("2026120401", false, false)
)
checkAssets(
  "Prerelease moves a stable install up to the newer beta",
  { DRIVER, COMPANION },
  outdatedAssets("2026120402", true, false)
)

checkAssets(
  "an update skips a driver already newer than the release and updates the rest",
  { DRIVER },
  outdatedAssets({ [DRIVER] = "2026120401", [COMPANION] = "2026120405-beta.1" }, false, false)
)
checkAssets(
  "a forced update also leaves the newer driver where it is",
  { DRIVER },
  outdatedAssets({ [DRIVER] = "2026120401", [COMPANION] = "2026120405-beta.1" }, false, true)
)

T.finish()
