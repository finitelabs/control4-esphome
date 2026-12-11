-- lib.diagnostics: when Cloud Monitoring reports and what it posts, and what an error report keeps and removes.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_diagnostics.lua

local T = require("testlib")

require("c4_shim")

-- lib.diagnostics: when Cloud Monitoring reports, what it posts and where, and the driver's own points; and that
-- every driver reports, its late init going through wrapLateInit.
do
  local deferred = require("deferred")
  local http = require("lib.http")
  local Diagnostics = getmetatable(require("lib.diagnostics"))
  local log = require("lib.logging")

  --- The hooks lib.logging sets, which Cloud Monitoring wraps while enabled.
  local LOGGED = { handler = ON_HANDLER_ERROR, timer = ON_TIMER_ERROR, rejection = ON_UNHANDLED_REJECTION }

  local SERVER = {
    url = "https://influx.example.test",
    token = "test-token-not-real",
    metricsDb = "test_metrics",
    logsDb = "test_logs",
  }

  function C4:GetUniqueMAC()
    return "02:00:00:00:00:01"
  end

  local posts = {}
  --- What the next posts get back, oldest first; a post with none queued gets a 204.
  local answers = {}
  function http:post(url, body, headers, options)
    table.insert(posts, { url = url, body = body, headers = headers, options = options })
    local d = deferred.new()
    local answer = table.remove(answers, 1) or { code = 204 }
    if answer.code and answer.code >= 200 and answer.code < 300 then
      d:resolve(answer)
    else
      d:reject(answer)
    end
    return d
  end

  --- The posts made while `fn` runs.
  local function posted(fn)
    posts = {}
    fn()
    return posts
  end

  --- A diagnostics instance whose census is one small table, so a report is quick to read.
  local function fresh(server)
    local diag = Diagnostics:new(server)
    diag._tableCensus = function()
      return { ["_G.example"] = { count = 3, bytes = 12 } }
    end
    return diag
  end

  T.section("A build without the whole server never reports")
  for _, missing in ipairs({ "url", "token", "metricsDb", "logsDb" }) do
    local server = {}
    for k, v in pairs(SERVER) do
      server[k] = v
    end
    server[missing] = ""
    local diag = fresh(server)
    diag:setEnabled(true)
    T.falsy("without " .. missing .. ", enabling leaves it off", diag:isEnabled())
    T.eq("and the hook is still lib.logging's", ON_HANDLER_ERROR, LOGGED.handler)
  end
  T.falsy(
    "nor with a placeholder the build left in place",
    fresh({
      url = "__INFLUXDB_URL" .. "__",
      token = SERVER.token,
      metricsDb = SERVER.metricsDb,
      logsDb = SERVER.logsDb,
    })._available
  )
  T.falsy("and the module's own copy, unbuilt, has none", require("lib.diagnostics")._available)

  T.section("Disabling first leaves lib.logging's hooks in place")
  local disabledFirst = fresh(SERVER)
  disabledFirst:setEnabled(false)
  T.eq("the handler hook is lib.logging's", ON_HANDLER_ERROR, LOGGED.handler)
  T.eq("the timer hook too", ON_TIMER_ERROR, LOGGED.timer)
  T.eq("and the rejection hook", ON_UNHANDLED_REJECTION, LOGGED.rejection)
  local unbuilt = fresh({ url = "", token = "", metricsDb = "", logsDb = "" })
  unbuilt:setEnabled(true)
  unbuilt:setEnabled(false)
  T.eq("nor does a build without the server clear them", ON_HANDLER_ERROR, LOGGED.handler)

  T.section("Enabling sets the hooks and waits for the first report")
  local diag = fresh(SERVER)
  local sent = posted(function()
    diag:setEnabled(true)
  end)
  T.truthy("enabled", diag:isEnabled())
  T.eq("nothing is sent at once", #sent, 0)
  T.truthy("the handler hook is set", type(ON_HANDLER_ERROR) == "function")
  T.truthy("the timer hook is set", type(ON_TIMER_ERROR) == "function")
  T.truthy("the rejection hook is set", type(ON_UNHANDLED_REJECTION) == "function")
  T.eq(
    "the first report waits 30 s plus a spread by device ID",
    diag:_firstReportDelay(),
    (30 + 12345 * 7919 % 270) * 1000
  )
  diag._deviceId = 12346
  T.neq(
    "so the next device's first report comes at another time",
    diag:_firstReportDelay(),
    (30 + 12345 * 7919 % 270) * 1000
  )
  diag._deviceId = 12345

  T.section("The report goes to the metrics database")
  sent = posted(ShimFireTimers)
  T.eq("one post", #sent, 1)
  local post = sent[1]
  T.eq("to the v2 write endpoint", post.url, "https://influx.example.test/api/v2/write?bucket=test_metrics&precision=s")
  T.eq("with the token as a bearer", post.headers.Authorization, "Bearer test-token-not-real")
  T.eq("as plain text", post.headers["Content-Type"], "text/plain; charset=utf-8")
  T.eq("with a timeout a busy controller can meet", post.options.timeout, 10)
  T.truthy(
    "a diagnostics point",
    post.body:find("^diagnostics,mac=02:00:00:00:00:01,device_id=12345,driver=example.c4z,") ~= nil
  )
  T.contains("a census point", post.body, "\ncensus,")
  T.contains("with its path", post.body, ",path=_G.example size=3i,bytes=12i,rank=1i ")
  T.excludes("and no c4_ prefix", post.body, "c4_")
  sent = posted(ShimFireTimers)
  T.eq("then the repeating report", #sent, 1)

  T.section("The report carries the memory still live beside the memory the collector holds")
  collectgarbage("stop")
  for i = 1, 50000 do
    local _ = { i }
  end
  sent = posted(ShimFireTimers)
  collectgarbage("restart")
  local memoryKB = tonumber(sent[1].body:match("memory_kb=([%d.]+)"))
  local liveKB = tonumber(sent[1].body:match("live_kb=([%d.]+)"))
  T.truthy("both are reported", memoryKB and liveKB)
  T.check(
    "the live memory leaves out the garbage a full collect frees",
    memoryKB and liveKB and liveKB < memoryKB - 1000,
    string.format("memory_kb %s, live_kb %s", tostring(memoryKB), tostring(liveKB))
  )

  T.section("A controller whose locale writes a decimal comma still sends numbers with a point")
  do
    -- The controller's C library writes floats with its locale's decimal point; this one's is a comma.
    local format, tostr, native = string.format, tostring, tostring_native
    local function comma(text)
      return (text:gsub("%.", ","))
    end
    string.format = function(pattern, ...)
      local text = format(pattern, ...)
      return pattern:find("%%[%d.]*[fg]") and comma(text) or text
    end
    tostring = function(v)
      return type(v) == "number" and comma(tostr(v)) or tostr(v)
    end
    tostring_native = tostring
    diag:onReport(function()
      return { { measurement = "example_device", fields = { latency_ms = 12.5 } } }
    end)
    sent = posted(ShimFireTimers)
    string.format, tostring, tostring_native = format, tostr, native
    diag:onReport(nil)
    local line = sent[1].body:match("^[^\n]*")
    T.truthy("memory_kb has a point", line:find(" memory_kb=[%d.]+,live_kb=") ~= nil, line)
    T.truthy("and so does live_kb", line:find(",live_kb=[%d.]+,global_count=") ~= nil, line)
    T.contains("and a driver's own field", sent[1].body, " latency_ms=12.5 ")
  end

  T.section("The census never walks package, which holds every module loaded")
  _G.CensusProbe = { 1, 2, 3 }
  local census = Diagnostics:new(SERVER):_tableCensus()
  local inPackage = {}
  for path in pairs(census) do
    if path:find("^_G%.package") then
      table.insert(inPackage, path)
    end
  end
  T.eq("no path under package", inPackage, {})
  T.truthy("while a global table is counted", census["_G.CensusProbe"] ~= nil)
  _G.CensusProbe = nil

  T.section("An error goes to the logs database, scrubbed, and to the driver's log as before")
  log:setLogMode("Print")
  log:setLogLevel("1 - Error")
  local _, _, logged = T.capture(function()
    sent = posted(function()
      ON_HANDLER_ERROR(
        "OPC.Example",
        'lib/example.lua:9: login failed: {"password":"hunter2"} from 10.0.0.23\nstack traceback:\n\t[C]: in function \'error\''
      )
    end)
  end)
  log:setLogMode("")
  T.contains("logged", logged, "[ERROR]: OPC.Example Lua error:")
  T.eq("one post", #sent, 1)
  post = sent[1]
  T.eq("to the logs database", post.url, "https://influx.example.test/api/v2/write?bucket=test_logs&precision=s")
  T.truthy("an error_log point", post.body:find("^error_log,mac=") ~= nil)
  T.contains("from its source", post.body, ",source=OPC.Example ")
  T.excludes("without the password", post.body, "hunter2")
  T.excludes("or the address", post.body, "10.0.0.23")
  T.contains("with its traceback", post.body, "traceback=\"\\t[C]: in function 'error'\"")

  T.section("A timer's and a rejection's errors are reported too")
  sent = posted(function()
    ON_TIMER_ERROR("Poll", "lib/example.lua:3: boom")
    ON_TIMER_ERROR({}, "lib/example.lua:3: boom")
    ON_UNHANDLED_REJECTION({ error = "HTTP GET request to https://api.example.com/x failed", code = 500 })
  end)
  T.contains("a named timer", sent[1].body, ",source=Timer.Poll ")
  T.contains("a timer with a handle for an ID", sent[2].body, ",source=Timer ")
  T.contains("a rejection, by its error", sent[3].body, 'message="HTTP GET request to <url> failed"')

  T.section("Errors past 10 a minute are counted, not sent")
  diag._errorWindowStart = os.time()
  diag._errorWriteCount = 0
  diag._intervalErrorsReported = 0
  sent = posted(function()
    for i = 1, 15 do
      diag:captureError("error " .. i, "", "test")
    end
  end)
  T.eq("10 sent", #sent, 10)
  sent = posted(ShimFireTimers)
  T.contains("the report counts them", sent[1].body, "errors_reported=10i,errors_dropped=5i")

  T.section("Line protocol escaping")
  sent = posted(function()
    diag._errorWindowStart = os.time()
    diag._errorWriteCount = 0
    diag:captureError('ends in a backslash \\ and a "quote"', "", "test")
  end)
  T.contains("backslashes and quotes are escaped", sent[1].body, 'message="ends in a backslash \\\\ and a \\"quote\\""')

  T.section("A message that holds its own traceback is split")
  sent = posted(function()
    diag._errorWindowStart = os.time()
    diag._errorWriteCount = 0
    diag:captureError("lib/example.lua:9: boom\nstack traceback:\n\t[C]: in function 'error'", nil, "test")
    diag:captureError("lib/example.lua:9: boom\nstack traceback:\n\t[C]: in function 'error'", "", "test")
    diag:captureError("lib/example.lua:9: boom", "\tgiven", "test")
  end)
  T.contains("its message alone", sent[1].body, 'message="lib/example.lua:9: boom"')
  T.contains("its traceback in its own field", sent[1].body, "traceback=\"\\t[C]: in function 'error'\"")
  T.contains("an empty traceback the same", sent[2].body, "traceback=\"\\t[C]: in function 'error'\"")
  T.contains("a traceback given is kept", sent[3].body, 'traceback="\\tgiven"')

  T.section("Disabling puts back lib.logging's hooks and clears the timers")
  diag:setEnabled(false)
  T.eq("the handler hook is lib.logging's again", ON_HANDLER_ERROR, LOGGED.handler)
  T.eq("the timer hook too", ON_TIMER_ERROR, LOGGED.timer)
  T.eq("and the rejection hook", ON_UNHANDLED_REJECTION, LOGGED.rejection)
  sent = posted(ShimFireTimers)
  T.eq("no report follows", #sent, 0)
  sent = posted(function()
    diag:captureError("ignored", "", "test")
  end)
  T.eq("and no error is sent", #sent, 0)

  T.section("A post with no answer, or a server error, is sent once more")
  -- Enabled without its report timers, so ShimFireTimers fires only the resend.
  local resend = Diagnostics:new(SERVER)
  resend._enabled = true
  --- The posts while `body` is posted with these answers, and every timer then fired.
  local function retried(queue, body, before)
    answers = queue
    return posted(function()
      resend:_post(body, "test_metrics")
      if before then
        before()
      end
      ShimFireTimers()
      ShimFireTimers()
    end)
  end
  sent = retried({ { error = "timed out" } }, "a v=1i 1")
  T.eq("no answer: sent again", #sent, 2)
  T.eq("the same body", sent[2].body, "a v=1i 1")
  T.eq("to the same database", sent[2].url, sent[1].url)
  T.eq("only once", #retried({ { error = "timed out" }, { error = "timed out" } }, "a v=2i 2"), 2)
  T.eq("a server error: sent again", #retried({ { code = 503 } }, "a v=3i 3"), 2)
  T.eq("too many requests: sent again", #retried({ { code = 429 } }, "a v=4i 4"), 2)
  T.eq("a refused token: not sent again", #retried({ { code = 401 } }, "a v=5i 5"), 1)
  T.eq("a refused line: not sent again", #retried({ { code = 400 } }, "a v=6i 6"), 1)
  local turnedOff = retried({ { error = "timed out" } }, "a v=7i 7", function()
    resend._enabled = false
  end)
  T.eq("turned off before the resend: not sent again", #turnedOff, 1)
  answers = {}

  T.section("A report a person asks for goes to the logs database, enabled or not")
  --- What sendReport settled with: the report ID, or why it was not sent.
  local function settled(promise)
    local got = {}
    promise:next(function(id)
      got.id = id
    end, function(reason)
      got.reason = reason
    end)
    return got
  end
  local reporter = fresh(SERVER)
  local result
  sent = posted(function()
    result = settled(
      reporter:sendReport(
        "zigbee_device",
        "Model: _TZE2841000000_r3szw0xr\nfrom 10.0.0.23\ntoken 4f9a2c7e1b8d3a6f5e0c9b2a"
      )
    )
  end)
  T.eq("one post while disabled", #sent, 1)
  T.eq("to the logs database", sent[1].url, "https://influx.example.test/api/v2/write?bucket=test_logs&precision=s")
  T.truthy("a device_report point", sent[1].body:find("^device_report,mac=") ~= nil)
  T.contains("tagged with its kind", sent[1].body, ",kind=zigbee_device,")
  T.truthy("an ID of six characters", result.id and result.id:match("^[0-9A-Z]+$") and #result.id == 6, result.id)
  T.contains("tagged with that ID and its place", sent[1].body, ",report=" .. tostring(result.id) .. ",part=1,parts=1 ")
  T.contains("its lines kept, model name and all", sent[1].body, 'text="Model: _TZE2841000000_r3szw0xr\\n')
  T.excludes("without the address", sent[1].body, "10.0.0.23")
  T.excludes("or the token", sent[1].body, "4f9a2c7e1b8d3a6f5e0c9b2a")
  T.falsy("monitoring stays off", reporter:isEnabled())

  T.section("A long report goes in parts, each cut after a line")
  local split = Diagnostics._splitReport("aaaa\nbbbb\ncc", 10)
  T.eq("lines kept whole, each part but the last ending in its newline", split, { "aaaa\nbbbb\n", "cc" })
  T.eq("a part never goes over", Diagnostics._splitReport("aaaa\nbbbb\ncc", 9), { "aaaa\n", "bbbb\ncc" })
  T.eq("an empty report is one empty part", Diagnostics._splitReport("", 10), { "" })
  T.eq(
    "a report ending in a newline adds no empty part",
    Diagnostics._splitReport("aaaa\nbbbb\n", 5),
    { "aaaa\n", "bbbb\n" }
  )
  local long = {}
  for i = 1, 3000 do
    long[i] = string.format("line %04d of the report, padded out to a fair length", i)
  end
  local parts = Diagnostics._splitReport(table.concat(long, "\n"), 32 * 1024)
  T.truthy("several parts", #parts > 1, #parts)
  T.eq("joined with nothing between them, the parts are the report", table.concat(parts), table.concat(long, "\n"))
  for _, part in ipairs(parts) do
    T.truthy("no part over the size", #part <= 32 * 1024, #part)
  end
  sent = posted(function()
    result = settled(reporter:sendReport("zigbee_device", table.concat(long, "\n")))
  end)
  local partCount = select(2, sent[1].body:gsub("\n", "")) + 1
  T.eq("in one post", #sent, 1)
  T.truthy("as several parts", partCount > 1, partCount)
  T.contains("each knowing how many", sent[1].body, ",part=" .. partCount .. ",parts=" .. partCount .. " ")
  for line in sent[1].body:gmatch("[^\n]+") do
    T.truthy("no part over 32 KB", #line < 33 * 1024, #line)
  end
  sent = posted(function()
    settled(reporter:sendReport("zigbee_device", "head\n" .. string.rep("v", 40000) .. " tail\nnext"))
  end)
  T.contains(
    "an oversized line is capped, and the next line stays its own",
    sent[1].body,
    ',parts=1 text="head\\n' .. string.rep("v", 4093) .. '...\\nnext"'
  )

  T.section("A report that does not land says why")
  answers = { { code = 401 } }
  sent = posted(function()
    result = settled(reporter:sendReport("zigbee_device", "x"))
  end)
  T.eq("a refused token: not sent again", #sent, 1)
  T.eq("and says so", result.reason, "the server answered 401")
  answers = { { error = "timed out" }, { error = "timed out" } }
  sent = posted(function()
    result = settled(reporter:sendReport("zigbee_device", "x"))
    ShimFireTimers()
    ShimFireTimers()
  end)
  T.eq("no answer: sent once more, though monitoring is off", #sent, 2)
  T.eq("then given up", result.reason, "no answer")
  answers = {}
  T.eq("a kind that is not a name is refused", settled(reporter:sendReport("bad kind", "x")).reason ~= nil, true)

  T.section("A build without the server prints the report instead")
  local printed
  sent = posted(function()
    local _, _, out = T.capture(function()
      result = settled(
        fresh({ url = "", token = "", metricsDb = "", logsDb = "" }):sendReport("zigbee_device", "Model: Thing")
      )
    end)
    printed = out
  end)
  T.eq("sends nothing", #sent, 0)
  T.contains("prints it", printed, "Model: Thing")
  T.eq("with no ID", result.id, nil)
  T.eq("and no failure", result.reason, nil)

  T.section("Diagnostics Snapshot sends only while enabled")
  local _, _, output
  sent = posted(function()
    _, _, output = T.capture(function()
      diag:dumpSnapshot()
    end)
  end)
  T.contains("disabled, it prints", output, "Diagnostics Snapshot")
  T.eq("and sends nothing", #sent, 0)
  diag:setEnabled(true)
  sent = posted(function()
    T.capture(function()
      diag:dumpSnapshot()
    end)
  end)
  T.eq("enabled, it sends", #sent, 1)
  diag:setEnabled(false)

  T.section("wrap keeps every argument and result, and reports a raise")
  diag:setEnabled(true)
  local wrapped = diag:wrap(function(a, b, c)
    return c, b, a
  end, "test")
  local r1, r2, r3 = wrapped(1, nil, 3)
  T.eq("results in order, a nil included", { r1, r2, r3 }, { 3, nil, 1 })
  diag._errorWindowStart = os.time()
  diag._errorWriteCount = 0
  sent = posted(function()
    T.capture(function()
      T.eq("a raise returns nothing", select("#", diag:wrap(error, "wrapped")("boom")), 0)
    end)
  end)
  T.contains("and is reported", sent[1].body, ",source=wrapped ")
  diag:setEnabled(false)

  T.section("A driver adds its own points to each report")
  diag:setEnabled(true)
  diag:onReport(function()
    return {
      {
        measurement = "example_device",
        tags = { model = "EX-100", brand = "Example Co" },
        fields = { online = true, rssi = -61 },
      },
      { measurement = "census", fields = { value = 1 } },
      { measurement = "example_device", tags = { mac = "spoofed" }, fields = { online = false } },
      { measurement = "example_device", fields = { reading = 0 / 0 } },
      { measurement = "example_device", tags = { model = "EX-200" } },
    }
  end)
  sent = posted(function()
    T.capture(ShimFireTimers)
  end)
  local body = sent[1].body
  T.contains(
    "with the tags every point carries, then its own",
    body,
    "\nexample_device,mac=02:00:00:00:00:01,device_id=12345,"
  )
  T.contains("its own tags", body, ",brand=Example\\ Co,model=EX-100 ")
  T.contains("its fields", body, " online=true,rssi=-61 ")
  T.excludes("not a point named like Cloud Monitoring's own", body, " value=1 ")
  T.excludes("not one that sets a tag every point carries", body, "spoofed")
  T.excludes("not a non-finite number", body, "reading=")
  T.excludes("not one with no field", body, "EX-200")
  diag:onReport(function()
    error("driver bug")
  end)
  sent = posted(function()
    T.capture(ShimFireTimers)
  end)
  T.eq("a callback that raises costs only its own points", #sent, 1)
  diag:onReport(function()
    return { { measurement = "example_device", fields = { online = true } } }
  end)
  diag:setEnabled(false)
  sent = posted(function()
    _, _, output = T.capture(function()
      diag:dumpSnapshot()
    end)
  end)
  T.contains("a snapshot prints them while disabled", output, "example_device,mac=")
  T.eq("and sends nothing", #sent, 0)

  T.section("Asking again for what was last asked changes nothing")
  local log = require("lib.logging")
  local logged = {}
  local info, warn = log.info, log.warn
  function log:info(text)
    table.insert(logged, text)
  end
  function log:warn(text)
    table.insert(logged, text)
  end
  local again = fresh(SERVER)
  local starts = 0
  local startFirstReport = again._startFirstReport
  function again:_startFirstReport()
    starts = starts + 1
    startFirstReport(self)
  end
  again:setEnabled(true)
  again:setEnabled(true)
  T.eq("enabled twice, the first report is scheduled once", starts, 1)
  T.eq("and logged once", logged, { "[DIAG] Cloud Monitoring enabled (interval=%dm, gc=%s)" })
  logged = {}
  again:setEnabled(false)
  again:setEnabled(false)
  T.eq("disabled twice, it is logged once", logged, { "[DIAG] Cloud Monitoring disabled" })
  logged = {}
  local unavailable = fresh({ url = "", token = "", metricsDb = "", logsDb = "" })
  unavailable:setEnabled(true)
  unavailable:setEnabled(true)
  T.eq("a build without the server says so once", logged, { "[DIAG] Cloud Monitoring is not available in this build" })
  log.info, log.warn = info, warn

  T.section("A late init through wrapLateInit reports from its first line")
  Properties["Cloud Monitoring"] = "Enabled"
  local late = fresh(SERVER)
  sent = posted(function()
    T.capture(function()
      late:wrapLateInit(function()
        error("early boom")
      end)()
    end)
  end)
  T.eq("one post", #sent, 1)
  T.contains("from the late init", sent[1].body, ",source=OnDriverLateInit ")
  T.contains("with its message", sent[1].body, "early boom")
  local args = { n = -1 }
  late:wrapLateInit(function(...)
    args = { n = select("#", ...), ... }
    late:setEnabled(Properties["Cloud Monitoring"] == "Enabled")
  end)("type")
  T.eq("it passes Director's argument on", args, { n = 1, "type" })
  T.truthy("and the property loop's own call leaves it on", late:isEnabled())
  Properties["Cloud Monitoring"] = "Disabled"
  sent = posted(function()
    T.capture(function()
      late:wrapLateInit(error)("boom")
    end)
  end)
  T.falsy("with the property Disabled it turns off", late:isEnabled())
  T.eq("and sends nothing", #sent, 0)
  Properties["Cloud Monitoring"] = nil

  T.section("Each driver reports, and wraps its late init with wrapLateInit")
  local drivers = (debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "./") .. "../drivers/"
  local pipe = assert(io.popen(string.format("ls %q 2>/dev/null", drivers)))
  for name in pipe:lines() do
    local fh = io.open(drivers .. name .. "/driver.lua", "r")
    local src = fh and fh:read("*a") or ""
    if fh then
      fh:close()
    end
    if fh then
      -- Each open #ifdef/#ifndef: true inside DRIVERCENTRAL, false in its other branch, nil for another symbol.
      local open, defined, wrapped = {}, false, false
      for line in (src .. "\n"):gmatch("([^\n]*)\n") do
        local directive, symbol = line:match("^%s*%-%-%s*#(%a+)%s*(%w*)%s*$")
        if directive == "ifdef" or directive == "ifndef" then
          local dc = nil
          if symbol == "DRIVERCENTRAL" then
            dc = directive == "ifdef"
          end
          table.insert(open, { dc = dc })
        elseif directive == "else" and open[#open] and open[#open].dc ~= nil then
          open[#open].dc = not open[#open].dc
        elseif directive == "endif" then
          table.remove(open)
        elseif line:find("^function OnDriverLateInit%(") then
          defined, wrapped = true, false
        elseif defined and line:find("^OnDriverLateInit = .+:wrapLateInit%(OnDriverLateInit%)%s*$") then
          local inDc = false
          for _, level in ipairs(open) do
            if level.dc == false then
              inDc = false
              break
            end
            inDc = inDc or level.dc == true
          end
          wrapped = inDc
        end
      end
      T.truthy(name .. " reports, wrapping its late init in DriverCentral builds only", wrapped)
    end
  end
  pipe:close()
end

-- lib.diagnostics: what an error report keeps of a message, a traceback, a census path and a source, and what it
-- removes before anything leaves the controller.
do
  local Diagnostics = getmetatable(require("lib.diagnostics"))

  local scrub = Diagnostics._scrub
  local splitError = Diagnostics._splitError
  local pathKey = Diagnostics._pathKey
  local sourceTag = Diagnostics._sourceTag

  local TOKEN = "k7Qz2mXp9VwL4tRb8NcY3hJd6FsG1aE5"

  T.section("A Lua runtime error is kept whole")
  local runtime = "lib/example.lua:42: attempt to index field 'state' (a nil value)"
  T.eq("names and types only, so nothing is removed", scrub(runtime, 200), runtime)
  local call = "drivers-common-public/global/handlers.lua:344: attempt to call method 'getCapabilities' (a nil value)"
  T.eq("nor from a path through the vendored modules", scrub(call, 200), call)

  T.section("JSON.lua's decode errors lose the text they quote")
  T.eq(
    "a token response that failed to decode",
    scrub('expected comma or \'}\' at byte 41 of: {"access_token":"' .. TOKEN .. '" "expires_in":3600}', 200),
    "expected comma or '}' at byte 41"
  )
  T.eq(
    "an HTML page passed to decode",
    scrub("HTML passed to JSON:decode(): <html><body>Sign in as owner@example.com</body></html>", 200),
    "HTML passed to JSON:decode()"
  )
  T.eq(
    "text that is not UTF-8",
    scrub('lib/example.lua:5: JSON package groks only UTF-8, sorry: \0{"pin":"1234"}', 200),
    "lib/example.lua:5: JSON package groks only UTF-8, sorry"
  )
  T.eq("text that ends too soon", scrub("unexpected end of string: " .. TOKEN, 200), "unexpected end of string")

  T.section("Credentials, addresses and IDs are removed")
  local cases = {
    { "a credential pair", "login failed: password=hunter2&user=installer", "hunter2" },
    { "a JSON credential member", 'refresh rejected {"refresh_token":"short","scope":"read"}', "short" },
    { "a bearer token", "upstream said: Bearer " .. TOKEN, TOKEN },
    {
      "a URL, query and all",
      "HTTP GET request to https://api.example.com/v1/items?key=abc failed",
      "api.example.com",
    },
    { "a local URL", "HTTP POST request to http://192.168.1.50/rpc failed", "192.168.1.50" },
    { "an IPv4 address", "no answer from 10.0.0.23 after 3 tries", "10.0.0.23" },
    { "an IPv6 address", "connect to fe80::1c2b:3cff:fe4d:5e6f failed", "fe80::1c2b" },
    { "an email address", "account owner@example.com is locked", "owner@example.com" },
    { "a MAC address", "device 02:00:00:aa:bb:cc went offline", "02:00:00:aa:bb:cc" },
    { "an EUI-64 with separators", "unbound 00-11-22-ff-fe-33-44-55", "00-11-22-ff-fe-33-44-55" },
    { "an EUI-64 without", "unbound 0x00112233ffee4455", "00112233ffee4455" },
    { "an appliance ID", "appliance EXAMPLE-OV1234567-0123456789AB is busy", "0123456789AB" },
    { "a long token", "token " .. TOKEN .. " expired", TOKEN },
    {
      "a JWT",
      "id eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
      "eyJ",
    },
  }
  for _, case in ipairs(cases) do
    T.excludes(case[1], scrub(case[2], 200), case[3])
  end
  T.eq("what was removed is marked", scrub("no answer from 10.0.0.23", 200), "no answer from <ip>")
  T.eq("a version number is not an address", scrub("needs 4.3.0.12345 or later", 200), "needs 4.3.0.12345 or later")
  T.eq("a full IPv6 address", scrub("to 2001:0db8:85a3:0000:0000:8a2e:0370:7334 failed", 200), "to <ip> failed")
  T.eq("a compressed IPv6 address", scrub("to 2001:db8::8a2e:370:7334 failed", 200), "to <ip> failed")
  T.eq("an address before a colon", scrub("2001:db8::8a2e:370:7334: refused", 200), "<ip>: refused")
  T.eq("a full one", scrub("peer 2001:0db8:85a3:0000:0000:8a2e:0370:7334: timeout", 200), "peer <ip>: timeout")
  T.eq("an address after a colon", scrub("host:2001:db8::8a2e:370:7334", 200), "host:<ip>")
  T.eq("a short one", scrub("connect to fe80::1:2: timeout", 200), "connect to <ip>: timeout")
  T.eq("a MAC address is an ID", scrub("device 02:00:00:aa:bb:cc went offline", 200), "device <id> went offline")
  T.eq(
    "a setting key is not an address",
    scrub("report:FCC0:0142:115F=300 report:FCC0:014D:115F=60", 200, true),
    "report:FCC0:0142:115F=300 report:FCC0:014D:115F=60"
  )
  T.eq("nor is a run with a long group", scrub("at 1:2:3:4:5:6:7:12345", 200), "at 1:2:3:4:5:6:7:12345")

  T.section("A report keeps model names but still drops addresses and IDs")
  local model = "Model: _TZE2841000000_r3szw0xr from 10.0.0.23, device 0x00112233ffee4455"
  T.eq("an error loses the name", scrub(model, 200), "Model: <redacted> from <ip>, device <id>")
  T.eq("a report keeps it", scrub(model, 200, true), "Model: _TZE2841000000_r3szw0xr from <ip>, device <id>")
  T.excludes("and its credentials", scrub("password=hunter2 Bearer " .. TOKEN, 200, true), "hunter2")
  T.excludes("and its bearer tokens", scrub("Bearer " .. TOKEN, 200, true), TOKEN)
  T.excludes("in any case", scrub("Authorization: BEARER " .. TOKEN, 200, true), TOKEN)
  T.eq("but not the word after Bearer in a message", scrub("missing Bearer token", 200), "missing Bearer token")

  T.section("Each part is capped")
  local long = string.rep("x", 500)
  T.eq("a message at 200 bytes", #scrub(long, 200), 200)
  T.truthy("ending in an ellipsis", scrub(long, 200):sub(-3) == "...")
  local accented = string.rep("é", 150)
  local cut = scrub(accented, 200)
  T.truthy("never inside a UTF-8 character", cut:sub(1, -4):find("^[\128-\255]*$") and #cut:sub(1, -4) % 2 == 0)

  T.section("A traceback is split off at Lua's marker, not the first newline")
  local multi = "decode failed: line one\nline two holds " .. TOKEN .. "\nstack traceback:\n\t[C]: in function 'error'"
  local message, traceback = splitError(multi)
  T.eq("the message is everything before the marker", message, "decode failed: line one\nline two holds " .. TOKEN)
  T.eq("the traceback is the frames", traceback, "\t[C]: in function 'error'")
  T.excludes("so the message's second line is scrubbed with it", scrub(message, 200), TOKEN)
  T.eq("an error with no traceback", select(2, splitError("plain")), "")

  T.section("A rejection from lib.http sends its redacted error, not table: 0x")
  local rejected = { error = "HTTP GET request to https://api.example.com/x failed with status code 401", code = 401 }
  T.eq("the error string", (splitError(rejected)), rejected.error)
  T.eq("another table says only that", (splitError({ 1, 2 })), "a table")

  T.section("Census paths keep code names and drop data keys")
  T.eq("a field", pathKey("devices"), ".devices")
  T.eq("an integer", pathKey(5001), "[5001]")
  T.eq("a dotted key is data", pathKey("kitchen.local"), "[?]")
  for _, key in ipairs({
    "00:11:22:ff:fe:33:44:55",
    "0x00112233ffee4455",
    "10.0.0.23",
    "Living Room",
    "owner@example.com",
    TOKEN,
  }) do
    T.eq("a data key: " .. key, pathKey(key), "[?]")
  end
  T.eq("a fractional number", pathKey(1.5), "[?]")

  T.section("Sources keep the dispatcher and a name a driver defines")
  T.eq("an action", sourceTag("EC.Diagnostics Snapshot"), "EC.Diagnostics Snapshot")
  T.eq("a binding", sourceTag("OBC.5001"), "OBC.5001")
  T.eq("a timer named with an address", sourceTag("Timer.Poll 10.0.0.23"), "Timer.?")
  T.eq("a timer named with an EUI", sourceTag("Timer.Poll_00112233ffee4455"), "Timer.?")
  T.eq("a bare source", sourceTag("UnhandledRejection"), "UnhandledRejection")
end

T.finish()
