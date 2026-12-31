-- Tests for the local fork deltas in vendor/drivers-common-public/module/websocket.lua:
--   1. per-endpoint network binding reuse
--   2. delete(onComplete), with a second delete() chaining its callback
--   7. connectAddress: the connection opens to that address, and the Host header
--      stays the URL host
--
-- And for upstream fixes the fork carried before upstream took them: the zero-padded
-- 64-bit length (v17), the pong echo and the split frame header (v18), the missed-pong
-- reset, the dropped leftover bytes and the pong wait under the ping interval (v19, v20),
-- and a frame that arrives with the upgrade response. It also checks v16's keepAliveOptions
-- and each place the Ping and PongResponse timers stop.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_websocket.lua

local T = require("testlib")
local F = require("c4_fixtures")

--------------------------------------------------------------------------------
-- C4 surface
--
-- Every call this file needs is DriverWorks, so it comes from the shim instead
-- of being redeclared here. Redeclaring is how the two copies of C4:KillTimer
-- drifted: one gained an error level and the other kept the old one.
--------------------------------------------------------------------------------
require("c4_shim")

local bindingAddress, bindingPort = ShimNetworkBindings()
local sentFrames = ShimSentFrames()

-- websocket.lua logs on every frame, which would bury the results.
function C4:DebugLog() end

--- Fire every pending timer, which is what makes the 3-second close timer run.
--- ShimFireTimers ignores the clock, so this works with or without luasocket.
local fireTimers = ShimFireTimers

ONE_SECOND = 1000
OCS, RFN = {}, {}

local WebSocket = require("drivers-common-public.module.websocket")

--- Close a socket the way the module does, without driving the timer. Used by
--- the cases that only care about the registry state; the reuse cases below go
--- through the real delete() path instead.
local function simulateClose(ws)
  if WebSocket.Sockets then
    WebSocket.Sockets[ws.socketKey or ws.url] = nil
    WebSocket.Sockets[ws.netBinding] = nil
  end
  ws.connected = false
end

local function bindingsInUse()
  local n = 0
  for _ in pairs(bindingAddress) do
    n = n + 1
  end
  return n
end

local function resetBindings()
  ShimResetBindings()
end

--------------------------------------------------------------------------------
T.section("Send() default opcode unchanged (0x81 text frame)")
--------------------------------------------------------------------------------
do
  local ws = WebSocket:new("wss://text.example.com/ws")
  ws.connected = true
  ShimResetSentFrames()
  ws:Send("hello")
  local first = sentFrames[1] and sentFrames[1].data:byte(1)
  T.check("legacy Send(s) still emits 0x81", first == 0x81, string.format("got 0x%02X", first or 0))

  ShimResetSentFrames()
  ws:Send("hello", 0x82)
  first = sentFrames[1] and sentFrames[1].data:byte(1)
  T.check("Send(s, 0x82) emits binary frame", first == 0x82, string.format("got 0x%02X", first or 0))

  ShimResetSentFrames()
  ws:Send(string.rep("x", 300)) -- 126 extended-length branch
  first = sentFrames[1] and sentFrames[1].data:byte(1)
  T.check("126-branch keeps 0x81 default", first == 0x81, string.format("got 0x%02X", first or 0))
  simulateClose(ws)
end

--------------------------------------------------------------------------------
T.section("64-bit extended-length field is exactly 8 bytes (v17)")
--------------------------------------------------------------------------------
do
  local ws = WebSocket:new("wss://big.example.com/ws")
  ws.connected = true

  local payload = string.rep("y", 70000) -- > 65535, so the 127 branch
  ShimResetSentFrames()
  ws:Send(payload)
  local data = sentFrames[1] and sentFrames[1].data or ""

  -- opcode(1) + 0xFF(1) + length(8) + mask(4) = 14 bytes of header
  T.check("header is 14 bytes", #data - #payload == 14, string.format("%d bytes", #data - #payload))
  T.check("length marker is 127", data:byte(2) == bit.bor(127, 0x80), string.format("0x%02X", data:byte(2) or 0))

  local decoded = 0
  for i = 3, 10 do
    decoded = decoded * 256 + (data:byte(i) or 0)
  end
  T.check("length field decodes to payload size", decoded == 70000, decoded)
  T.check("no space padding in length field", not data:sub(3, 10):find(" ", 1, true), "contains 0x20")
  simulateClose(ws)
end

--------------------------------------------------------------------------------
T.section("Binding reuse across reconnects, through the REAL delete() path")
--------------------------------------------------------------------------------
do
  resetBindings()
  -- The load-bearing detail lives in Close(): its 3-second timer clears
  -- Sockets[netBinding] BEFORE invoking onDeleteComplete. That ordering is the
  -- only reason the liveness guard lets a reconnect reuse the slot, so this case
  -- drives delete() for real instead of clearing the registry by hand. Both
  -- consumers reconnect from inside the delete callback.
  local first, last
  local ws = WebSocket:new("wss://iot.example.com/mqtt?sig=0")
  first = ws.netBinding

  for i = 1, 5 do
    local current = ws
    current.connected = false
    current:delete(function()
      ws = WebSocket:new("wss://iot.example.com/mqtt?sig=" .. i) -- presigned: url differs each time
      last = ws.netBinding
    end)
    fireTimers()
  end

  T.check(
    "reconnect from inside delete() reuses one binding",
    first == last,
    tostring(first) .. " vs " .. tostring(last)
  )
  T.check("pool holds exactly 1 slot across 5 reconnects", bindingsInUse() == 1, bindingsInUse() .. " slots")
  simulateClose(ws)
end

--------------------------------------------------------------------------------
T.section("Reconnecting BEFORE the close timer fires still allocates (documented)")
--------------------------------------------------------------------------------
do
  resetBindings()
  -- Not a regression: this is the pre-fix behavior, preserved. A consumer that
  -- opens the replacement without waiting for delete() to complete cannot reuse
  -- the slot, because the old socket still owns it. Pinned here so the ordering
  -- inside Close() cannot be changed without a test noticing.
  local ws = WebSocket:new("wss://eager.example.com/ws?sig=0")
  ws.connected = false
  ws:delete() -- close timer NOT fired
  local replacement = WebSocket:new("wss://eager.example.com/ws?sig=1")
  T.check("live owner is not evicted", replacement.netBinding ~= ws.netBinding, replacement.netBinding)
  fireTimers()
  simulateClose(replacement)
end

--------------------------------------------------------------------------------
T.section("Same host, DIFFERENT ports, both live")
--------------------------------------------------------------------------------
do
  resetBindings()
  local a = WebSocket:new("ws://multi.example.com:9001/ws?a=1")
  local b = WebSocket:new("ws://multi.example.com:9002/ws?b=1")
  T.check("distinct ports get distinct bindings", a.netBinding ~= b.netBinding, a.netBinding .. " vs " .. b.netBinding)
  T.check(
    "each socket owns its own callbacks",
    WebSocket.Sockets[a.netBinding] == a and WebSocket.Sockets[b.netBinding] == b
  )
  simulateClose(a)
  simulateClose(b)
end

--------------------------------------------------------------------------------
T.section("Concurrent socket to the same endpoint does not steal the cache slot")
--------------------------------------------------------------------------------
do
  resetBindings()
  -- A transient second connection to the same endpoint must not re-point that
  -- endpoint at its own binding, which would orphan the long-lived socket's
  -- slot for the controller's lifetime.
  local main = WebSocket:new("wss://same.example.com/ws?main=1")
  local transient = WebSocket:new("wss://same.example.com/ws?transient=1")
  T.check("concurrent sockets are not merged", main.netBinding ~= transient.netBinding, main.netBinding)
  T.check("first socket keeps its callbacks", WebSocket.Sockets[main.netBinding] == main)

  simulateClose(transient)
  simulateClose(main)

  local reconnect = WebSocket:new("wss://same.example.com/ws?main=2")
  T.check(
    "reconnect returns to the ORIGINAL slot, not the transient one",
    reconnect.netBinding == main.netBinding,
    string.format("got %s, wanted %s", tostring(reconnect.netBinding), tostring(main.netBinding))
  )
  T.check("only 2 slots consumed total", bindingsInUse() == 2, bindingsInUse() .. " slots")
  simulateClose(reconnect)
end

--------------------------------------------------------------------------------
T.section("Sequential transients reclaim a binding instead of leaking one each")
--------------------------------------------------------------------------------
do
  resetBindings()
  -- One transient cannot tell a single cached binding apart from a list, because
  -- either way it allocates one. The SECOND transient is what separates them: a
  -- single binding pinned to the first claimant never records the transient's
  -- binding, so every later transient allocates another and the pool bleeds one
  -- slot per overlap. The list reclaims the freed transient binding.
  local main = WebSocket:new("wss://busy.example.com/ws?main=1")
  for i = 1, 6 do
    local transient = WebSocket:new("wss://busy.example.com/ws?transient=" .. i)
    simulateClose(transient) -- each finishes before the next begins
  end
  T.check("long-lived socket keeps its own binding", WebSocket.Sockets[main.netBinding] == main, main.netBinding)
  T.check(
    "6 sequential transients consume 1 slot between them",
    bindingsInUse() == 2,
    bindingsInUse() .. " slots (pinned-single would be 7)"
  )
  simulateClose(main)
end

--------------------------------------------------------------------------------
T.section("Host header: default port omitted, others preserved")
--------------------------------------------------------------------------------
do
  local function hostHeaderOf(url)
    local ws = WebSocket:new(url)
    local h = ws:MakeHeaders()
    if type(h) == "table" then
      h = table.concat(h, "\r\n")
    end
    simulateClose(ws)
    return tostring(h):match("Host: ([^\r\n]+)")
  end
  T.check("wss default 443 omits port", hostHeaderOf("wss://a.example.com/ws") == "a.example.com")
  T.check("ws default 80 omits port", hostHeaderOf("ws://b.example.com/ws") == "b.example.com")
  T.check("wss non-default keeps port", hostHeaderOf("wss://c.example.com:8443/ws") == "c.example.com:8443")
  T.check("ws non-default keeps port", hostHeaderOf("ws://d.example.com:8081/ws") == "d.example.com:8081")
end

--------------------------------------------------------------------------------
T.section("connectAddress opens the connection there; the Host header stays the URL host")
--------------------------------------------------------------------------------
do
  resetBindings()
  -- The URL names the server. connectAddress is only where the socket opens.
  local url = "wss://name.example:8443/ws"
  local ws = WebSocket:new(url, nil, nil, nil, "192.0.2.10")
  local headers = ws:MakeHeaders()
  if type(headers) == "table" then
    headers = table.concat(headers, "\r\n")
  end
  T.check(
    "binding opens to connectAddress",
    bindingAddress[ws.netBinding] == "192.0.2.10",
    tostring(bindingAddress[ws.netBinding])
  )
  T.check("port still comes from the URL", bindingPort[ws.netBinding] == 8443, tostring(bindingPort[ws.netBinding]))
  T.check(
    "Host header stays the URL host",
    tostring(headers):match("Host: ([^\r\n]+)") == "name.example:8443",
    tostring(headers):match("Host: ([^\r\n]+)")
  )

  local again = WebSocket:new(url, { "X-Test: 1" }, nil, nil, "192.0.2.10")
  T.check("same URL and connectAddress returns the same socket", again == ws)
  T.check("and refreshes additional headers", again.additionalHeaders[1] == "X-Test: 1")

  local other = WebSocket:new(url, nil, nil, nil, "192.0.2.11")
  T.check("a different connectAddress is a different socket", other ~= ws)
  T.check(
    "and opens its own binding to that address",
    other.netBinding ~= ws.netBinding and bindingAddress[other.netBinding] == "192.0.2.11",
    tostring(other.netBinding) .. " -> " .. tostring(bindingAddress[other.netBinding])
  )

  local named = WebSocket:new(url)
  T.check(
    "no connectAddress still opens to the URL host",
    named ~= ws and bindingAddress[named.netBinding] == "name.example",
    tostring(bindingAddress[named.netBinding])
  )

  local plain = WebSocket:new("wss://plain.example/ws")
  local plainAgain = WebSocket:new("wss://plain.example/ws", nil, nil, nil, "plain.example")
  T.check("connectAddress equal to the URL host is that same socket", plainAgain == plain)
  T.check("and that socket opened to the URL host", bindingAddress[plain.netBinding] == "plain.example")

  local ignored = WebSocket:new("wss://ignored.example/ws", nil, nil, nil, 15)
  local blank = WebSocket:new("wss://blank.example/ws", nil, nil, nil, "")
  T.check("a non-string connectAddress is ignored", bindingAddress[ignored.netBinding] == "ignored.example")
  T.check("an empty connectAddress is ignored", bindingAddress[blank.netBinding] == "blank.example")

  simulateClose(ws)
  simulateClose(other)
  simulateClose(named)
  simulateClose(plain)
  simulateClose(ignored)
  simulateClose(blank)
end

--------------------------------------------------------------------------------
T.section("A connectAddress reuses its own binding across delete()")
--------------------------------------------------------------------------------
do
  resetBindings()
  -- Same shape as the reconnect case above: the close timer releases the binding
  -- before the callback opens the replacement. A second address must not take it.
  local url = "wss://addressed.example/ws"
  local first = WebSocket:new(url, nil, nil, nil, "192.0.2.20")
  local binding = first.netBinding
  local reused, taken
  first.connected = false
  first:delete(function()
    local second = WebSocket:new(url, nil, nil, nil, "192.0.2.20")
    reused = second.netBinding
    local third = WebSocket:new(url, nil, nil, nil, "192.0.2.21")
    taken = third.netBinding
    simulateClose(second)
    simulateClose(third)
  end)
  fireTimers()
  T.check(
    "reconnect to the same connectAddress reuses the binding",
    reused == binding,
    tostring(reused) .. " vs " .. tostring(binding)
  )
  T.check("a different connectAddress does not take it", taken ~= binding, tostring(taken))
end

--------------------------------------------------------------------------------
T.section("A second delete() runs its callback after the first's")
--------------------------------------------------------------------------------
do
  resetBindings()
  local order = {}
  local ws = WebSocket:new("wss://chain.example.com/ws")
  ws:delete(function()
    table.insert(order, "first")
  end)
  ws:delete(function()
    table.insert(order, "second")
  end)
  fireTimers()
  T.check("both run, in order", table.concat(order, ",") == "first,second", table.concat(order, ","))
end

T.section("A delete() callback that raises does not run again on the next Close")
do
  resetBindings()
  local runs = 0
  local ws = WebSocket:new("wss://raising.example.com/ws")
  ws:delete(function()
    runs = runs + 1
    error("callback failed")
  end)
  T.capture(fireTimers)
  ws:Close()
  T.capture(fireTimers)
  T.check("runs once", runs == 1, runs)
end

--------------------------------------------------------------------------------
T.section("The Ping and PongResponse timers stop where they should")
--------------------------------------------------------------------------------
do
  resetBindings()
  -- Every site names these timers from timerPrefix. A site left on the v14 handle
  -- misses the timer: a PongResponse left running closes a healthy socket.
  local url = "wss://timers.example.com/ws"
  local ws = WebSocket:new(url)
  local function running(name)
    return Timer[ws.timerPrefix .. name] ~= nil
  end
  local function timersFor()
    local n = 0
    for name in pairs(Timer) do
      if type(name) == "string" and name:find(url, 1, true) then
        n = n + 1
      end
    end
    return n
  end

  ws:ConnectionChanged("ONLINE")
  ws.running = true
  ws:Ping()
  T.check("going ONLINE and pinging starts both", running("Ping") and running("PongResponse"), timersFor())
  ws:ParsePacket(string.char(0x8A, 0x00))
  T.check("a PONG stops the PongResponse timer", running("Ping") and not running("PongResponse"))
  ws:Ping()
  ws:ConnectionChanged("OFFLINE")
  T.check("going OFFLINE stops both", timersFor() == 0, timersFor())

  ws:ConnectionChanged("ONLINE")
  ws:Ping()
  ws:delete()
  T.check("delete() leaves only the close timer", timersFor() == 1 and running("Closing"), timersFor())
  fireTimers()
  T.check("and none once it has run", timersFor() == 0, timersFor())
end

--------------------------------------------------------------------------------
T.section("A pong echoes the ping's payload (v18)")
--------------------------------------------------------------------------------
do
  resetBindings()
  local ws = WebSocket:new("wss://pong.example.com:8002/ws")
  ws:ConnectionChanged("ONLINE")
  ws.running = true
  local delivered = {}
  function ws:ProcessMessage(data)
    table.insert(delivered, data)
  end

  local seen = #sentFrames
  --- The frames sent since the last call, as { opcode, masked, len, payload } with the payload unmasked.
  local function sent()
    local out = {}
    for i = seen + 1, #sentFrames do
      local f = sentFrames[i].data
      local key = { f:byte(3, 6) }
      local payload = f:sub(7):gsub("()(.)", function(n, c)
        return string.char(bit.bxor(c:byte(), key[(n - 1) % 4 + 1]))
      end)
      table.insert(out, { opcode = f:byte(1), masked = f:byte(2) >= 0x80, len = f:byte(2) % 0x80, payload = payload })
    end
    seen = #sentFrames
    return out
  end

  ws:ParsePacket(string.char(0x89, 0x01, 0x41))
  local out = sent()
  T.check(
    "a 1-byte ping gets one masked pong carrying the same byte",
    #out == 1 and out[1].opcode == 0x8A and out[1].masked and out[1].len == 1 and out[1].payload == "A",
    #out
  )

  ws:ParsePacket(string.char(0x89, 0x00))
  out = sent()
  T.check("an empty ping gets an empty pong", #out == 1 and out[1].opcode == 0x8A and out[1].payload == "", #out)

  ws:ParsePacket(string.char(0x89, 0x03, 0x61))
  T.check("a ping cut short waits for the rest", #sent() == 0)
  ws:ParsePacket("bc")
  out = sent()
  T.check("and is answered once it arrives", #out == 1 and out[1].payload == "abc", #out)

  ws:ParsePacket(string.char(0x01, 0x03) .. "hel" .. string.char(0x89, 0x02) .. "pi" .. string.char(0x80, 0x02) .. "lo")
  out = sent()
  T.check("a ping between fragments is answered", #out == 1 and out[1].payload == "pi", #out)
  T.check("and the message around it arrives whole", #delivered == 1 and delivered[1] == "hello", delivered[1])

  local long = string.rep("x", 130)
  ws:ParsePacket(string.char(0x89, 0x7E, 0x00, #long) .. long)
  out = sent()
  T.check(
    "a ping over the 125-byte limit gets a pong cut to 125",
    #out == 1 and out[1].len == 125 and out[1].payload == long:sub(1, 125),
    out[1] and out[1].len
  )
  simulateClose(ws)
end

--------------------------------------------------------------------------------
T.section("A frame header split across reads waits for the rest (v18)")
--------------------------------------------------------------------------------
do
  resetBindings()
  local ws = WebSocket:new("wss://split.example.com/ws")
  ws:ConnectionChanged("ONLINE")
  ws.running = true
  local delivered = {}
  function ws:ProcessMessage(data)
    table.insert(delivered, data)
  end

  for _, size in ipairs({ 5, 300, 70000 }) do
    local payload = string.rep("z", size)
    local header
    if size <= 125 then
      header = string.char(0x81, size)
    elseif size <= 65535 then
      header = string.char(0x81, 126, math.floor(size / 256), size % 256)
    else
      header = string.char(0x81, 127, 0, 0, 0, 0, 0, math.floor(size / 65536), math.floor(size / 256) % 256, size % 256)
    end
    local frame = header .. payload
    for cut = 1, #header do
      delivered = {}
      local ok, err = pcall(function()
        ws:ParsePacket(frame:sub(1, cut))
        ws:ParsePacket(frame:sub(cut + 1))
      end)
      T.check(
        string.format("a %d-byte frame cut after header byte %d arrives whole", size, cut),
        ok and #delivered == 1 and delivered[1] == payload,
        ok and #delivered or err
      )
    end
  end
  simulateClose(ws)
end

--------------------------------------------------------------------------------
T.section("keepAliveOptions (v16)")
--------------------------------------------------------------------------------
do
  resetBindings()
  local ws = WebSocket:new("wss://keepalive-default.example.com/ws")
  T.check(
    "defaults ping every 30 s, wait 10 s, close on the first miss",
    ws.sendPings and ws.pingInterval == 30 and ws.pongResponseTimeout == 10 and ws.missedPongsTrigger == 1
  )
  simulateClose(ws)

  ws = WebSocket:new(
    "wss://keepalive-floor.example.com/ws",
    nil,
    nil,
    { pingInterval = 1, pongResponseTimeout = 1, missedPongsTrigger = 0 }
  )
  T.check(
    "values under the floor are raised to 15 s, 5 s and 1",
    ws.pingInterval == 15 and ws.pongResponseTimeout == 5 and ws.missedPongsTrigger == 1
  )
  simulateClose(ws)

  ws = WebSocket:new("wss://keepalive-off.example.com/ws", nil, nil, { sendPings = false })
  ws:ConnectionChanged("ONLINE")
  T.check("sendPings = false starts no Ping timer", Timer[ws.timerPrefix .. "Ping"] == nil)
  ws:ConnectionChanged("OFFLINE")
  simulateClose(ws)

  -- No Ping timer, so fireTimers runs only the PongResponse timer each Ping() sets.
  ws = WebSocket:new("wss://keepalive-two.example.com/ws", nil, nil, { sendPings = false, missedPongsTrigger = 2 })
  ws:ConnectionChanged("ONLINE")
  ws.running = true
  local closes = 0
  function ws:Close()
    closes = closes + 1
  end
  ws:Ping()
  fireTimers()
  T.check("one missed pong of two leaves it open", closes == 0 and ws.missedPongs == 1, ws.missedPongs)
  ws:Ping()
  fireTimers()
  T.check("the second closes it", closes == 1, closes)
  ws:Ping()
  ws:ParsePacket(string.char(0x8A, 0x00))
  T.check("a pong resets the count", ws.missedPongs == 0, ws.missedPongs)
  ws:ConnectionChanged("OFFLINE")
  simulateClose(ws)
end

--------------------------------------------------------------------------------
T.section("A reconnect starts the missed-pong count over")
--------------------------------------------------------------------------------
do
  resetBindings()
  local clock = F.virtualClock()
  local ws = WebSocket:new("wss://keepalive-reconnect.example.com/ws", nil, nil, { missedPongsTrigger = 2 })
  local closes = 0
  function ws:Close()
    closes = closes + 1
  end
  ws:ConnectionChanged("ONLINE")
  ws.running = true
  clock.run(40 * ONE_SECOND)
  T.check("the first connection misses one pong of two", ws.missedPongs == 1 and closes == 0, ws.missedPongs)

  ws:ConnectionChanged("OFFLINE")
  ws:ConnectionChanged("ONLINE")
  ws.running = true
  clock.run(40 * ONE_SECOND)
  T.check("the next connection's first miss leaves it open", closes == 0 and ws.missedPongs == 1, ws.missedPongs)

  ws:ConnectionChanged("OFFLINE")
  clock.restore()
  simulateClose(ws)
end

--------------------------------------------------------------------------------
T.section("A pong wait at or past the ping interval is held under it (v20)")
--------------------------------------------------------------------------------
do
  resetBindings()
  local clock = F.virtualClock()
  local start = clock.now()
  local ws =
    WebSocket:new("wss://keepalive-long-wait.example.com/ws", nil, nil, { pingInterval = 15, pongResponseTimeout = 20 })
  T.check("the wait is cut to a second under the interval", ws.pongResponseTimeout == 14, ws.pongResponseTimeout)
  local closedAt
  function ws:Close()
    closedAt = closedAt or (clock.now() - start) / ONE_SECOND
  end
  ws:ConnectionChanged("ONLINE")
  ws.running = true
  clock.run(120 * ONE_SECOND)
  T.check("a silent connection closes 14 s after the first ping", closedAt == 29, closedAt)
  ws:ConnectionChanged("OFFLINE")
  clock.restore()
  simulateClose(ws)
end

--------------------------------------------------------------------------------
T.section("A reconnect drops bytes left from the old connection")
--------------------------------------------------------------------------------
do
  resetBindings()
  local ws = WebSocket:new("wss://keepalive-leftover.example.com/ws", nil, nil, { sendPings = false })
  local function handshake()
    local accept = C4:Hash("SHA1", ws.key .. "258EAFA5-E914-47DA-95CA-C5AB0DC85B11", { return_encoding = "BASE64" })
    return "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
      .. "Sec-WebSocket-Accept: "
      .. accept
      .. "\r\n\r\n"
  end
  local got
  ws:SetProcessMessageFunction(function(_, data)
    got = data
  end)
  ws:ConnectionChanged("ONLINE")
  ws:ParsePacket(handshake())
  -- A 32-byte text frame cut off after 7 bytes that hold a blank line.
  ws:ParsePacket(string.char(0x81, 0x20) .. "a\r\n\r\nb")
  ws:ConnectionChanged("OFFLINE")
  ws:ConnectionChanged("ONLINE")
  ws:ParsePacket(handshake())
  ws:ParsePacket(string.char(0x81, 0x02) .. "hi")
  T.check("the new connection's first message arrives whole", ws.running and got == "hi", got)
  ws:ConnectionChanged("OFFLINE")
  simulateClose(ws)
end

--------------------------------------------------------------------------------
T.section("A frame that arrives with the upgrade response is read at once")
--------------------------------------------------------------------------------
do
  resetBindings()
  local ws = WebSocket:new("ws://upgrade-frame.example.com/ws", nil, nil, { sendPings = false })
  local function handshake()
    local accept = C4:Hash("SHA1", ws.key .. "258EAFA5-E914-47DA-95CA-C5AB0DC85B11", { return_encoding = "BASE64" })
    return "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
      .. "Sec-WebSocket-Accept: "
      .. accept
      .. "\r\n\r\n"
  end
  local got = {}
  ws:SetProcessMessageFunction(function(_, data)
    table.insert(got, data)
  end)
  ws:ConnectionChanged("ONLINE")
  ws:ParsePacket(handshake() .. string.char(0x81, 0x02) .. "hi" .. string.char(0x81, 0x03) .. "two")
  T.check("both frames in the 101's read arrive", ws.running and #got == 2 and got[1] == "hi" and got[2] == "two", #got)
  T.check("and leave nothing buffered", ws.buf == "", #ws.buf)
  ws:ConnectionChanged("OFFLINE")

  got = {}
  function ws:Established()
    self:Close()
  end
  ws:ConnectionChanged("ONLINE")
  ws:ParsePacket(handshake() .. string.char(0x81, 0x02) .. "hi")
  T.check("a socket closed from Established reads nothing more", #got == 0, #got)
  ws:ConnectionChanged("OFFLINE")
  simulateClose(ws)
end

T.finish()
