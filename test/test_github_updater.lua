-- src/lib/github-updater.lua: how it addresses driver directories, which release it picks, the order and pace of
-- its UpdateProjectC4i sends, and how it writes a download.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_github_updater.lua

local T = require("testlib")

require("c4_shim")

-- Tests how src/lib/utils.lua and src/lib/github-updater.lua address driver directories:
-- the running driver's own version reads through the C4Z alias with no unlock, companion
-- drivers unlock C4Z_ROOT first, and the download write unlocks for itself rather than
-- inheriting an unlock from the version loop.
do
  T.section("driver directories: the C4Z alias for the running driver, an unlock for each other")
  -- tools/gen-squishy.lua bundles from package.loaded, so github-updater.lua has to require
  -- lib.utils itself rather than relying on a driver's driver.lua to have required it first.
  -- Deliberately no GetDriverVersion stub; requiring lib.github-updater must be enough.
  T.check(
    "GetDriverVersion is not defined before lib.github-updater is required",
    GetDriverVersion == nil,
    "a stub would void this check"
  )

  -- The modules return already-constructed instances, not the classes.
  local updater = require("lib.github-updater")

  T.check(
    "requiring lib.github-updater loads lib.utils",
    package.loaded["lib.utils"] ~= nil,
    "utils.lua is absent from package.loaded, so gen-squishy would omit it from the .c4z"
  )
  T.check(
    "GetDriverVersion is callable after requiring lib.github-updater",
    type(GetDriverVersion) == "function",
    string.format("GetDriverVersion is %s; the version loop would fail with a nil-call", type(GetDriverVersion))
  )

  -- utils.lua calls Select and FileRead, which drivers-common-public defines as globals.
  require("drivers-common-public.global.lib")

  JSON = require("JSON")
  local deferred = require("deferred")
  local F = require("c4_fixtures")
  local semver = require("version")

  local UNLOCK_KEY = "c29tZXNwZWNpYWxrZXk=++11"
  local RUNNING_DRIVER = C4:GetDriverFileName()
  local COMPANION_DRIVER = "example_companion.c4z"

  --- Records every C4:FileSetDir argument so each scenario can assert the order it unlocked
  --- and addressed the alias in. The shim's latch stays on once set, so ordering is what
  --- distinguishes "unlocked for itself" from "inherited an earlier unlock".
  local dirCalls = {}
  local realFileSetDir = C4.FileSetDir
  function C4:FileSetDir(dir, ...)
    table.insert(dirCalls, dir)
    return realFileSetDir(self, dir, ...)
  end

  local function resetDirCalls()
    dirCalls = {}
  end

  local function indexOf(value)
    for i, dir in ipairs(dirCalls) do
      if dir == value then
        return i
      end
    end
    return nil
  end

  local function dirCallList()
    return table.concat(dirCalls, ", ")
  end

  --- downloadOutdatedDrivers and InstallDrivers reject with either a message or a table of messages indexed by number.
  local function describeError(err)
    if type(err) ~= "table" then
      return tostring(err)
    end
    local parts = {}
    for _, message in pairs(err) do
      table.insert(parts, tostring(message))
    end
    return table.concat(parts, "; ")
  end

  --- driver.xml is not served by the shim, so the parsed version is nil and semver would
  --- reject it. Every scenario here is about which directory was addressed.
  local realGetDriverVersion = GetDriverVersion
  local versionCalls = {}
  local versionError = nil
  function GetDriverVersion(filename)
    table.insert(versionCalls, filename)
    local ok, err = pcall(realGetDriverVersion, filename)
    if not ok then
      versionError = err
      error(err, 0)
    end
    return "1.0.0"
  end

  local http = require("lib.http")

  -- Guards against passing on a no-op shim.
  T.check("C4Z_ROOT is locked before anything runs", not pcall(function()
    C4:FileSetDir("C4Z_ROOT")
  end), "shim accepted C4Z_ROOT with no unlock, so this suite cannot detect the defect")

  ---------------------------------------------------------------------------
  -- The running driver's own version read
  ---------------------------------------------------------------------------

  resetDirCalls()
  pcall(realGetDriverVersion, RUNNING_DRIVER)

  T.check("the running driver reads through C4Z", indexOf("C4Z") ~= nil, "addressed " .. dirCallList())
  T.check(
    "the running driver never unlocks C4Z_ROOT",
    indexOf(UNLOCK_KEY) == nil and indexOf("C4Z_ROOT") == nil,
    "addressed " .. dirCallList()
  )

  ---------------------------------------------------------------------------
  -- The download write, on a project running a single driver from the repo
  ---------------------------------------------------------------------------

  -- Runs before any companion read, so C4Z_ROOT is still locked and an unlock the write
  -- fails to perform surfaces as a real "Invalid alias" rather than a passing assertion.
  function updater:getLatestRelease()
    return deferred.new():resolve({
      version = semver("2.0.0"),
      assets = { { name = RUNNING_DRIVER, browser_download_url = "https://example.invalid/" .. RUNNING_DRIVER } },
    })
  end
  function http:get()
    return deferred.new():resolve({ body = "driver payload" })
  end

  resetDirCalls()
  local downloaded, downloadError
  local tcp = F.captureTcpClient()
  updater
    :downloadOutdatedDrivers("example-org/example", { RUNNING_DRIVER }, false, false)
    :next(InstallDrivers)
    :next(function(names)
      downloaded = names
    end, function(err)
      downloadError = err
    end)
  tcp.restore()

  T.check(
    "the single-driver version loop leaves C4Z_ROOT locked",
    indexOf("C4Z") ~= nil and (indexOf(UNLOCK_KEY) == nil or indexOf(UNLOCK_KEY) > indexOf("C4Z")),
    "addressed " .. dirCallList()
  )
  T.check(
    "the download write unlocks C4Z_ROOT before addressing it",
    indexOf(UNLOCK_KEY) ~= nil and indexOf("C4Z_ROOT") ~= nil and indexOf(UNLOCK_KEY) < indexOf("C4Z_ROOT"),
    "addressed " .. dirCallList()
  )
  T.check(
    "the asset was written",
    type(downloaded) == "table" and downloaded[1] == RUNNING_DRIVER,
    downloadError and describeError(downloadError) or "the download chain did not resolve"
  )

  ---------------------------------------------------------------------------
  -- A companion driver's version read
  ---------------------------------------------------------------------------

  resetDirCalls()
  pcall(realGetDriverVersion, COMPANION_DRIVER)

  T.check(
    "a companion driver unlocks C4Z_ROOT before addressing it",
    indexOf(UNLOCK_KEY) ~= nil and indexOf("C4Z_ROOT") ~= nil and indexOf(UNLOCK_KEY) < indexOf("C4Z_ROOT"),
    "addressed " .. dirCallList()
  )
  T.check("a companion driver does not read through C4Z", indexOf("C4Z") == nil, "addressed " .. dirCallList())

  ---------------------------------------------------------------------------
  -- The version loop still covers every filename
  ---------------------------------------------------------------------------

  function updater:getLatestRelease()
    return deferred.new():resolve({ version = semver("0.0.1"), assets = {} })
  end

  versionCalls = {}
  versionError = nil
  local ok, err = pcall(function()
    updater:getOutdatedDriverAssets("example-org/example", { RUNNING_DRIVER, COMPANION_DRIVER }, false, false)
  end)

  T.check("getOutdatedDriverAssets does not fail on the alias", ok, err)
  T.check("no Invalid alias error was raised", versionError == nil, versionError)
  T.check(
    "every driver filename was resolved",
    #versionCalls == 2,
    string.format("expected 2 GetDriverVersion calls, got %d", #versionCalls)
  )

  ---------------------------------------------------------------------------
  -- Controllers without C4:GetDriverFileName
  ---------------------------------------------------------------------------

  local realGetDriverFileName = C4.GetDriverFileName
  C4.GetDriverFileName = nil

  resetDirCalls()
  pcall(realGetDriverVersion, RUNNING_DRIVER)

  T.check(
    "without C4:GetDriverFileName the running driver falls back to C4Z_ROOT",
    indexOf(UNLOCK_KEY) ~= nil and indexOf("C4Z_ROOT") ~= nil and indexOf(UNLOCK_KEY) < indexOf("C4Z_ROOT"),
    "addressed " .. dirCallList()
  )
  T.check("the fallback does not read through C4Z", indexOf("C4Z") == nil, "addressed " .. dirCallList())

  C4.GetDriverFileName = realGetDriverFileName
end

-- Tests that src/lib/github-updater.lua picks the highest version the channel allows, not the
-- first release the API lists, and that a forced update never installs an older release.
do
  T.unload("^lib%.github%-updater$", "^lib%.http$")
  T.section("the highest release the channel allows, never an older one when forced")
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
end

-- Tests that updateAll sends the running driver's own c4z LAST over the
-- UpdateProjectC4i socket. Updating the running driver reloads it and tears the
-- send loop (and its socket) down, so any companion queued after it would be
-- stranded a version behind.
do
  T.unload("^lib%.github%-updater$", "^lib%.http$")
  T.section("the running driver's own c4z goes last")
  local F = require("c4_fixtures")

  local updater = require("lib.github-updater")
  require("drivers-common-public.global.lib")
  JSON = require("JSON")
  local deferred = require("deferred")
  local semver = require("version")
  local http = require("lib.http")

  local RUNNING = C4:GetDriverFileName()
  local COMPANION_A = "example_companion_a.c4z"
  local COMPANION_B = "example_companion_b.c4z"

  -- Everything in the batch is installed, and every current version is older than
  -- the release so all three are downloaded.
  C4.GetDevicesByC4iName = function()
    return { 1 }
  end
  GetDriverVersion = function()
    return "1.0.0"
  end

  -- The release lists the running driver in the MIDDLE. A naive send order would
  -- reload it before COMPANION_B, stranding COMPANION_B.
  updater.getLatestRelease = function()
    return deferred.new():resolve({
      version = semver("2.0.0"),
      assets = {
        { name = COMPANION_A, browser_download_url = "https://example.invalid/a" },
        { name = RUNNING, browser_download_url = "https://example.invalid/self" },
        { name = COMPANION_B, browser_download_url = "https://example.invalid/b" },
      },
    })
  end
  http.get = function()
    return deferred.new():resolve({ body = "payload" })
  end

  -- Capture the order filenames are handed to UpdateProjectC4i.
  local tcp = F.captureTcpClient()

  updater:updateAll("example-org/example", { COMPANION_A, RUNNING, COMPANION_B }, false, false)

  tcp.restore()

  local sent = {}
  for _, data in ipairs(tcp.writes) do
    local name = data:match("([%w_]+%.c4z)")
    if name then
      table.insert(sent, name)
    end
  end

  T.check("all three drivers were sent", #sent == 3, string.format("sent %d: %s", #sent, table.concat(sent, ", ")))
  T.check("the running driver is sent last", sent[#sent] == RUNNING, "order: " .. table.concat(sent, ", "))

  local runningIndex, companionBIndex
  for i, name in ipairs(sent) do
    if name == RUNNING then
      runningIndex = i
    elseif name == COMPANION_B then
      companionBIndex = i
    end
  end
  T.check(
    "no companion is sent after the running driver",
    runningIndex ~= nil and companionBIndex ~= nil and runningIndex > companionBIndex,
    "order: " .. table.concat(sent, ", ")
  )
end

-- Tests that updateAll sends one UpdateProjectC4i at a time and waits for
-- Director's reply before the next. Director drops commands still queued on a
-- socket that closes, so a burst followed by a close strands every driver after
-- the first.
do
  T.unload("^lib%.github%-updater$", "^lib%.http$")
  local F = require("c4_fixtures")

  local updater = require("lib.github-updater")
  require("drivers-common-public.global.lib")
  JSON = require("JSON")
  local deferred = require("deferred")
  local semver = require("version")
  local http = require("lib.http")

  local RUNNING = C4:GetDriverFileName()
  local COMPANION_A = "example_companion_a.c4z"
  local COMPANION_B = "example_companion_b.c4z"

  C4.GetDevicesByC4iName = function()
    return { 1 }
  end
  GetDriverVersion = function()
    return "1.0.0"
  end
  updater.getLatestRelease = function()
    return deferred.new():resolve({
      version = semver("2.0.0"),
      assets = {
        { name = COMPANION_A, browser_download_url = "https://example.invalid/a" },
        { name = RUNNING, browser_download_url = "https://example.invalid/self" },
        { name = COMPANION_B, browser_download_url = "https://example.invalid/b" },
      },
    })
  end
  http.get = function()
    return deferred.new():resolve({ body = "payload" })
  end

  local function sentNames(tcp)
    local names = {}
    for _, data in ipairs(tcp.writes) do
      table.insert(names, data:match("([%w_]+%.c4z)"))
    end
    return table.concat(names, ", ")
  end

  T.section("each update waits for Director's reply")
  local tcp = F.captureTcpClient({ holdReplies = true })
  local result = {}
  updater:updateAll("example-org/example", { COMPANION_A, RUNNING, COMPANION_B }, false, false):next(function(updated)
    result.updated = updated
  end)
  T.eq("only the first update is sent before a reply", sentNames(tcp), COMPANION_A)
  T.check("updateAll waits while companions are pending", result.updated == nil)
  tcp.reply()
  T.eq("the reply sends the next companion", sentNames(tcp), COMPANION_A .. ", " .. COMPANION_B)
  T.check("updateAll still waits", result.updated == nil)
  tcp.reply()
  T.eq("the running driver goes last", sentNames(tcp), COMPANION_A .. ", " .. COMPANION_B .. ", " .. RUNNING)
  T.check("updateAll resolves once the running driver is sent", result.updated ~= nil)
  tcp.reply()
  T.eq("nothing follows the running driver", #tcp.writes, 3)
  tcp.restore()

  T.section("without the running driver it resolves after the last reply")
  tcp = F.captureTcpClient({ holdReplies = true })
  result = {}
  updater:updateAll("example-org/example", { COMPANION_A, COMPANION_B }, false, false):next(function(updated)
    result.updated = updated
  end)
  tcp.reply()
  T.check("updateAll waits for the last companion", result.updated == nil)
  tcp.reply()
  T.eq("updateAll resolves with both companions", result.updated, { COMPANION_A, COMPANION_B })
  tcp.restore()
end

-- Tests that updateAll writes nothing until every .c4z has downloaded, and reads
-- back each one it writes. The vendored FileWrite returns nothing, so a write that
-- failed was still sent to Director to install. It also deletes the file before it
-- writes, so the old .c4z is kept on disk until something reads back, and a write
-- that raises or comes up short never leaves a damaged file. Also that each
-- download takes the http library's streaming path, since the controller's plain
-- transfer fails on a body past 4 MiB.
do
  T.unload("^lib%.github%-updater$", "^lib%.http$")
  local F = require("c4_fixtures")

  local updater = require("lib.github-updater")
  require("drivers-common-public.global.lib")
  JSON = require("JSON")
  local deferred = require("deferred")
  local semver = require("version")
  local http = require("lib.http")

  local RUNNING = C4:GetDriverFileName()
  local INSTALLED = "installed payload"
  local RELEASE = "release payload"

  C4.GetDevicesByC4iName = function()
    return { 1 }
  end
  GetDriverVersion = function()
    return "1.0.0"
  end
  updater.getLatestRelease = function()
    return deferred.new():resolve({
      version = semver("2.0.0"),
      assets = { { name = RUNNING, browser_download_url = "https://example.invalid/self" } },
    })
  end
  local downloadOptions
  http.get = function(_, _, _, options)
    downloadOptions = options
    return deferred.new():resolve({ body = RELEASE })
  end

  local root = ShimFiles("C4Z_ROOT")
  local BACKUP = RUNNING .. ".bak"
  local realFileOpen = C4.FileOpen
  local realFileWrite = C4.FileWrite
  local openNames = {}
  C4.FileOpen = function(self, name)
    local fh = realFileOpen(self, name)
    openNames[fh] = name
    return fh
  end

  --- Makes C4:FileWrite fail for the files `failures` names, or for some of their contents: "raise" raises before
  --- writing, "partial" writes 3 bytes and then raises, "short" writes 3 bytes and returns.
  --- @param failures table<string, string|table<string, string>>
  local function failWrites(failures)
    C4.FileWrite = function(self, fh, count, data)
      local failure = failures[openNames[fh]]
      if type(failure) == "table" then
        failure = failure[data]
      end
      if failure == "raise" then
        error("write failed")
      elseif failure == "partial" then
        realFileWrite(self, fh, 3, data)
        error("write failed")
      elseif failure == "short" then
        return realFileWrite(self, fh, 3, data)
      end
      return realFileWrite(self, fh, count, data)
    end
  end

  --- Run updateAll over the installed drivers and report what it did.
  --- @param filenames string[]
  --- @param stored? string What the store holds for the running driver first; INSTALLED when nil.
  local function update(filenames, stored)
    root[RUNNING] = stored or INSTALLED
    local tcp = F.captureTcpClient()
    local result = {}
    updater:updateAll("example-org/example", filenames, false, false):next(function(updated)
      result.updated = updated
    end, function(err)
      result.err = err
    end)
    tcp.restore()
    result.sent = #tcp.writes
    return result
  end

  T.section("a write that reads back is sent to Director")
  local result = update({ RUNNING })
  T.eq("updateAll resolves with the driver", result.updated, { RUNNING })
  T.eq("it is sent to Director", result.sent, 1)
  T.eq("the release is on disk", root[RUNNING], RELEASE)
  T.eq("no copy of the old file is left", root[BACKUP], nil)

  T.section("a download takes the streaming path")
  T.truthy(
    "it sets maxBytes, well past the plain transfer's 4 MiB",
    tonumber(Select(downloadOptions, "maxBytes") or 0) >= 16 * 1024 * 1024
  )

  for _, failure in ipairs({ "raise", "partial", "short" }) do
    T.section("a write that fails with '" .. failure .. "' is put back and not sent")
    failWrites({ [RUNNING] = { [RELEASE] = failure } })
    result = update({ RUNNING })
    T.contains("updateAll rejects, saying the old file was put back", tostring(result.err), "the old file was put back")
    T.eq("nothing is sent to Director", result.sent, 0)
    T.eq("the installed file is put back", root[RUNNING], INSTALLED)
    T.eq("no copy is left", root[BACKUP], nil)
  end

  T.section("a failed restoration keeps the copy and names it")
  failWrites({ [RUNNING] = "short" })
  result = update({ RUNNING })
  T.contains("updateAll rejects, naming the copy", tostring(result.err), BACKUP)
  T.eq("nothing is sent to Director", result.sent, 0)
  T.eq("the copy holds the installed file", root[BACKUP], INSTALLED)

  T.section("a later update over the damaged file starts from the copy")
  failWrites({ [RUNNING] = { [RELEASE] = "short" } })
  result = update({ RUNNING }, root[RUNNING])
  T.truthy("updateAll rejects", result.err)
  T.eq("the file from the copy is put back", root[RUNNING], INSTALLED)
  T.eq("the copy is removed once it reads back", root[BACKUP], nil)

  T.section("a later update that reads back removes the copy")
  failWrites({ [RUNNING] = "short" })
  update({ RUNNING })
  failWrites({})
  result = update({ RUNNING }, root[RUNNING])
  T.eq("updateAll resolves with the driver", result.updated, { RUNNING })
  T.eq("the release is on disk", root[RUNNING], RELEASE)
  T.eq("the copy is removed", root[BACKUP], nil)

  T.section("a copy that doesn't read back stops the update before the file is touched")
  failWrites({ [BACKUP] = "short" })
  result = update({ RUNNING })
  T.truthy("updateAll rejects", result.err)
  T.eq("nothing is sent to Director", result.sent, 0)
  T.eq("the installed file is untouched", root[RUNNING], INSTALLED)
  T.eq("no copy is left", root[BACKUP], nil)
  C4.FileWrite = realFileWrite

  T.section("a failed download writes nothing")
  local COMPANION = "example_companion.c4z"
  updater.getLatestRelease = function()
    return deferred.new():resolve({
      version = semver("2.0.0"),
      assets = {
        { name = RUNNING, browser_download_url = "https://example.invalid/self" },
        { name = COMPANION, browser_download_url = "https://example.invalid/companion" },
      },
    })
  end
  http.get = function(_, url)
    if url:find("companion", 1, true) then
      return deferred.new():reject({ error = "timeout" })
    end
    return deferred.new():resolve({ body = RELEASE })
  end
  result = update({ RUNNING, COMPANION })
  T.truthy("updateAll rejects", result.err)
  T.eq("nothing is sent to Director", result.sent, 0)
  T.eq("the driver that did download is not written", root[RUNNING], INSTALLED)
end

T.finish()
