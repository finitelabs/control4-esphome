-- Copyright 2026 Snap One, LLC. All rights reserved.
--
-- LOCAL FORK of Snap One's drivers-common-public websocket module, upstream v18.
-- Re-vendoring from upstream silently drops everything listed here, in every repo the
-- template renders. Keep this list current.
--
-- Deltas against upstream v18:
--   1. setupC4Connection reuses one network binding per protocol://host:port
--      rather than allocating a fresh one on every WebSocket:new(), which leaked
--      a slot from the 6100-6199 pool on each reconnect until the pool ran out.
--   2. Send() takes an optional frame opcode (default 0x81, unchanged for every
--      existing caller) so binary-framed protocols such as MQTT-over-WebSocket
--      can be sent at all.
--   3. MakeHeaders omits the default port from the Host header. SigV4 hosts
--      (AWS IoT) sign the host without it and drop the upgrade otherwise.
--   4. delete() takes an optional onComplete, run after the close timer releases the
--      binding; a second delete() chains its callback. home-connect and hatch
--      reconnect from it.
--   5. When it must allocate, setupC4Connection scans on from the last binding it
--      took and asserts once the pool is full. Upstream takes the lowest free slot.
--   6. The close timer skips NetDisconnect and SetBindingAddress without a binding
--      and pcall-wraps them.
--   7. Metrics are removed, and the module prints only when DEBUG_WEBSOCKET is set.
--   8. The class is named WebSocket (upstream: wsObject) and carries LuaDoc; string.unpack
--      is aliased as sunpack for the type checker, and the unused rsv flags are _-prefixed.
--
-- Temporary, until upstream takes them; drop each at the re-vendor that includes it:
--   9. ConnectionChanged resets missedPongs (snap-one/drivers-common-public#12, v19).
--  10. ConnectionChanged clears buf and fragment, so bytes from a dropped connection are
--      not read as part of the next one's handshake (proposed on #12).
--  11. Ping() leaves an unanswered ping's PongResponse deadline in place rather than
--      setting it again, which never let it expire when pongResponseTimeout >= pingInterval.
--
-- test/test_websocket.lua covers 1 to 4 and 9 to 11, and the upstream fixes the fork once
-- carried as its own: the zero-padded 64-bit length (v17), the pong echo and the split
-- frame header (v18, snap-one/drivers-common-public#11).

COMMON_WEBSOCKET_VER = 18

require("drivers-common-public.global.handlers")
require("drivers-common-public.global.timer")

--- @class WebSocket
--- @field url string The WebSocket URL.
--- @field connected boolean Whether the WebSocket is currently connected.
--- @field protocol string The WebSocket protocol (ws or wss).
--- @field host string The host address.
--- @field port number The port number.
--- @field resource string The resource path.
--- @field buf string The receive buffer.
--- @field sendPings boolean Whether the module pings the server.
--- @field pingInterval number Seconds between pings.
--- @field pongResponseTimeout number Seconds to wait for each pong.
--- @field missedPongsTrigger number Missed pongs in a row that close the connection.
--- @field missedPongs number Pongs missed since the last one received.
--- @field additionalHeaders string[] Additional headers to send.
--- @field wssOptions table WSS options.
--- @field netBinding integer? The network binding ID.
--- @field key string The WebSocket key.
--- @field deleteAfterClosing boolean Whether to delete after closing.
--- @field onDeleteComplete fun()|nil Optional callback invoked after deletion completes.
--- @field Sockets table<string|integer, WebSocket?>? Static map of active WebSocket connections.
local WebSocket = {}

do -- define globals
  DEBUG_WEBSOCKET = DEBUG_WEBSOCKET or false
end

--- DriverWorks embeds lpack which adds string.unpack(s, fmt) -> pos, ...
--- @diagnostic disable-next-line: access-invisible
--- @type fun(s: string, fmt: string): integer, ...
local sunpack = string.unpack

local realPrint = print
local function print(...)
  if DEBUG_WEBSOCKET then
    realPrint(...)
  end
end

--- Creates a new WebSocket connection.
--- @param url string The WebSocket URL.
--- @param additionalHeaders? string[] Additional headers.
--- @param wssOptions? table WSS options.
--- @param keepAliveOptions? { sendPings?: boolean, pingInterval?: number, pongResponseTimeout?: number, missedPongsTrigger?: number } Pings default on, every 30 s (at least 15), 10 s to answer (at least 5), closing after 1 miss.
--- @return WebSocket|nil ws The WebSocket instance or nil on error.
--- @return string? error Error message if creation failed.
function WebSocket:new(url, additionalHeaders, wssOptions, keepAliveOptions)
  if type(additionalHeaders) ~= "table" then
    additionalHeaders = nil
  end

  if self.Sockets and self.Sockets[url] then
    local ws = self.Sockets[url]
    ws.additionalHeaders = additionalHeaders
    return ws
  end

  -- important values to be incorporated into our WebSocket object
  local protocol, host, port, resource

  -- temporary values for parsing
  local rest, hostport

  protocol, rest = string.match(url or "", "(wss?)://(.*)")

  hostport, resource = string.match(rest or "", "(.-)(/.*)")
  if not (hostport and resource) then
    hostport = rest
    resource = "/"
  end

  host, port = string.match(hostport or "", "(.-):(.*)")

  if not (host and port) then
    host = hostport
    if protocol == "ws" then
      port = 80
    elseif protocol == "wss" then
      port = 443
    end
  end

  port = tonumber(port)

  if type(wssOptions) ~= "table" then
    wssOptions = {}
  end

  if type(keepAliveOptions) ~= "table" then
    keepAliveOptions = {}
  end

  if type(keepAliveOptions.sendPings) ~= "boolean" then
    keepAliveOptions.sendPings = true
  end

  if type(keepAliveOptions.pingInterval) ~= "number" then
    keepAliveOptions.pingInterval = 30
  elseif keepAliveOptions.pingInterval < 15 then
    keepAliveOptions.pingInterval = 15
  end

  if type(keepAliveOptions.pongResponseTimeout) ~= "number" then
    keepAliveOptions.pongResponseTimeout = 10
  elseif keepAliveOptions.pongResponseTimeout < 5 then
    keepAliveOptions.pongResponseTimeout = 5
  end

  if type(keepAliveOptions.missedPongsTrigger) ~= "number" then
    keepAliveOptions.missedPongsTrigger = 1
  elseif keepAliveOptions.missedPongsTrigger < 1 then
    keepAliveOptions.missedPongsTrigger = 1
  end

  if protocol and host and port and resource then
    local ws = {
      url = url,
      protocol = protocol,
      host = host,
      port = port,
      resource = resource,
      buf = "",
      additionalHeaders = additionalHeaders or {},
      wssOptions = wssOptions,
      sendPings = keepAliveOptions.sendPings,
      pingInterval = keepAliveOptions.pingInterval,
      pongResponseTimeout = keepAliveOptions.pongResponseTimeout,
      missedPongsTrigger = keepAliveOptions.missedPongsTrigger,
      missedPongs = 0,
    }

    ws.timerPrefix = "WS_" .. url .. "_Timer_"

    setmetatable(ws, self)
    self.__index = self

    self.Sockets = self.Sockets or {}
    self.Sockets[url] = ws

    ws:setupC4Connection()

    return ws
  else
    return nil, "invalid WebSocket URL provided:" .. (url or "")
  end
end

--- Deletes the WebSocket connection and cleans up resources.
--- @param onComplete? fun() Optional callback invoked after cleanup completes.
function WebSocket:delete(onComplete)
  if self.deleteAfterClosing then
    -- Already deleting; chain the new callback after the existing one
    if onComplete then
      local existingCb = self.onDeleteComplete
      self.onDeleteComplete = function()
        if existingCb then
          existingCb()
        end
        onComplete()
      end
    end
    return nil
  end
  self.deleteAfterClosing = true
  self.onDeleteComplete = onComplete
  self:Close()

  return nil
end

--- Starts the WebSocket connection.
--- @return WebSocket self
function WebSocket:Start()
  print("Starting Web Socket... Opening net connection to " .. self.url)

  if self.netBinding and self.protocol and self.port then
    C4:NetDisconnect(self.netBinding, self.port)
    C4:NetConnect(self.netBinding, self.port)
  else
    print("C4 network connection not setup")
  end

  return self
end

function WebSocket:Close()
  self.running = false
  if self.connected then
    local pkt = string.char(0x88, 0x82, 0x00, 0x00, 0x00, 0x00, 0x03, 0xE8)
    if DEBUG_WEBSOCKET then
      print("TX CLOSE REQUEST")
    end
    self:sendToNetwork(pkt)
  end

  local _timer = function(timer)
    if self.netBinding then
      pcall(C4.NetDisconnect, C4, self.netBinding, self.port)
    end
    if self.deleteAfterClosing then
      self.deleteAfterClosing = nil

      if self.Sockets then
        if self.url then
          self.Sockets[self.url] = nil
        end
        if self.netBinding then
          OCS[self.netBinding] = nil
          RFN[self.netBinding] = nil
          self.Sockets[self.netBinding] = nil
        end
      end
      if self.netBinding then
        pcall(C4.SetBindingAddress, C4, self.netBinding, "")
      end
    end
    -- cleared before it runs, so a callback that raises does not run again on the next Close
    local onComplete = self.onDeleteComplete
    self.onDeleteComplete = nil
    if onComplete then
      onComplete()
    end
  end

  CancelTimer(self.timerPrefix .. "Ping")
  CancelTimer(self.timerPrefix .. "PongResponse")

  SetTimer(self.timerPrefix .. "Closing", 3 * ONE_SECOND, _timer)

  return self
end

--- Sends data through the WebSocket.
--- @param s string The data to send.
--- @param opcode? number Frame opcode. Default 0x81 (FIN + text). Pass 0x82 for FIN + binary (e.g. MQTT over WebSocket).
function WebSocket:Send(s, opcode)
  opcode = opcode or 0x81
  if self.connected then
    local len = string.len(s)
    local lenstr
    if len <= 125 then
      lenstr = string.char(opcode, bit.bor(len, 0x80))
    elseif len <= 65535 then
      lenstr = string.char(opcode, bit.bor(126, 0x80)) .. tohex(string.format("%04X", len))
    else
      lenstr = string.char(opcode, bit.bor(127, 0x80)) .. tohex(string.format("%016X", len))
    end

    local mask = {
      math.random(0, 255),
      math.random(0, 255),
      math.random(0, 255),
      math.random(0, 255),
    }

    local pkt = {
      lenstr,
      string.char(mask[1]),
      string.char(mask[2]),
      string.char(mask[3]),
      string.char(mask[4]),
    }

    table.insert(pkt, self:Mask(s, mask))

    local pkt = table.concat(pkt)
    if DEBUG_WEBSOCKET then
      local d = { "", "TX" }

      table.insert(d, "")
      table.insert(d, s)
      table.insert(d, "")

      local d = table.concat(d, "\r\n")

      print(d)
    end
    self:sendToNetwork(pkt)
  end

  return self
end

--- Sets the callback for received messages.
--- @param f fun(websocket: WebSocket, data: string) The callback function.
--- @return WebSocket self
function WebSocket:SetProcessMessageFunction(f)
  local _f = function(websocket, data)
    local success, ret = pcall(f, websocket, data)
    if success == false then
      print("Websocket callback ProcessMessage error: ", ret, data)
    end
  end
  self.ProcessMessage = _f

  return self
end

--- Sets the callback for when the remote side closes the connection.
--- @param f fun(websocket: WebSocket) The callback function.
--- @return WebSocket self
function WebSocket:SetClosedByRemoteFunction(f)
  local _f = function(websocket)
    local success, ret = pcall(f, websocket)
    if success == false then
      print("Websocket callback ClosedByRemote error: ", ret)
    end
  end
  self.ClosedByRemote = _f

  return self
end

--- Sets the callback for when the connection is established.
--- @param f fun(websocket: WebSocket) The callback function.
--- @return WebSocket self
function WebSocket:SetEstablishedFunction(f)
  local _f = function(websocket)
    local success, ret = pcall(f, websocket)
    if success == false then
      print("Websocket callback Established error: ", ret)
    end
  end
  self.Established = _f

  return self
end

--- Sets the callback for when the connection goes offline.
--- @param f fun(websocket: WebSocket) The callback function.
--- @return WebSocket self
function WebSocket:SetOfflineFunction(f)
  local _f = function(websocket)
    local success, ret = pcall(f, websocket)
    if success == false then
      print("Websocket callback Offline error: ", ret)
    end
  end
  self.Offline = _f

  return self
end

-- Functions below this line should not be called directly by users of this library

-- Reuse one network binding per endpoint across reconnects. Control4 has no API
-- to destroy a CreateNetworkConnection, and SetBindingAddress("") does not
-- durably release the binding (C4 keeps re-resolving the host and re-populating
-- the binding address), so allocating a fresh binding on every WebSocket:new()
-- permanently burns a slot in the 6100-6199 pool until the controller reboots.
-- A driver that reconnects (e.g. cloud MQTT-over-WS) eventually exhausts the
-- pool and the assert below fires.
--
-- The cache key is protocol://host:port, not host alone: the binding carries the
-- port (NetPortOptions) and owns the OCS/RFN callbacks, so two sockets to
-- different ports on the same host must not share one.
--
-- Each endpoint keeps a LIST of bindings, and a new socket takes the first one
-- no live socket still owns. One binding per endpoint cannot cover both cases:
-- overwriting it re-points a long-lived socket at a transient second socket's
-- binding and orphans the original, while pinning it to the first claimant means
-- every overlapping transient allocates a binding that is never recorded and so
-- can never be reclaimed, leaking a slot per overlap without bound. The list
-- reclaims any binding for the endpoint whose owner is gone, so it grows only to
-- that endpoint's peak concurrency. Drivers that fully delete the old socket
-- before opening its replacement (the documented reconnect pattern) stay at one.
local _netBindingHighWaterMark = 6099
local _netBindingByEndpoint = {}

function WebSocket:setupC4Connection()
  local endpointKey = self.host
    and string.format("%s://%s:%s", tostring(self.protocol), tostring(self.host), tostring(self.port))

  local bindings = endpointKey and _netBindingByEndpoint[endpointKey] or nil
  if bindings then
    for _, binding in ipairs(bindings) do
      if not (self.Sockets and self.Sockets[binding] and self.Sockets[binding] ~= self) then
        self.netBinding = binding
        break
      end
    end
  end

  if not self.netBinding then
    local i = _netBindingHighWaterMark + 1
    while not self.netBinding and i ~= _netBindingHighWaterMark do
      local checkAddress = C4:GetBindingAddress(i)
      if checkAddress == nil or checkAddress == "" then
        self.netBinding = i
        break
      end
      i = i + 1
      if i == 6200 then
        i = 6100
        _netBindingHighWaterMark = _netBindingHighWaterMark + 1
      end
    end
    _netBindingHighWaterMark = assert(self.netBinding)
    -- Record every binding allocated for this endpoint, so a later socket can
    -- reclaim whichever one is free rather than allocating another.
    if endpointKey then
      bindings = bindings or {}
      _netBindingByEndpoint[endpointKey] = bindings
      bindings[#bindings + 1] = self.netBinding
    end
  end

  if self.netBinding and self.protocol then
    self.Sockets = self.Sockets or {}
    self.Sockets[self.netBinding] = self

    if self.protocol == "wss" then
      C4:CreateNetworkConnection(self.netBinding, self.host, "SSL")
      C4:NetPortOptions(self.netBinding, self.port, "SSL", self.wssOptions)
    else
      C4:CreateNetworkConnection(self.netBinding, self.host)
    end

    OCS = OCS or {}
    OCS[self.netBinding] = function(idBinding, nPort, strStatus)
      self:ConnectionChanged(strStatus)
    end

    RFN = RFN or {}
    RFN[self.netBinding] = function(idBinding, nPort, strData)
      self:ParsePacket(strData)
    end
  end
  return self
end

function WebSocket:MakeHeaders()
  self.key = ""
  for i = 1, 16 do
    self.key = self.key .. string.char(math.random(33, 125))
  end
  self.key = C4:Base64Encode(self.key)

  -- Omit the default port from the Host header. SigV4 hosts (AWS IoT) sign the host
  -- WITHOUT the default port, so including :443 (or :80) breaks signature validation and
  -- the server silently drops the upgrade. RFC 7230 says the default port SHOULD be
  -- omitted, so non-default ports are unaffected and still carry ":port".
  local hostHeader = self.host
  if not ((self.protocol == "wss" and self.port == 443) or (self.protocol == "ws" and self.port == 80)) then
    hostHeader = self.host .. ":" .. self.port
  end

  local headers = {
    "GET " .. self.resource .. " HTTP/1.1",
    "Host: " .. hostHeader,
    "Cache-Control: no-cache",
    "Pragma: no-cache",
    "Connection: Upgrade",
    "Upgrade: websocket",
    "Sec-WebSocket-Key: " .. self.key,
    "Sec-WebSocket-Version: 13",
    "User-Agent: C4WebSocket/" .. COMMON_WEBSOCKET_VER,
  }

  for _, header in ipairs(self.additionalHeaders or {}) do
    table.insert(headers, header)
  end

  table.insert(headers, "\r\n")

  local headers = table.concat(headers, "\r\n")

  return headers
end

function WebSocket:ParsePacket(strData)
  self.buf = (self.buf or "") .. strData

  if self.running then
    self:parseWSPacket()
  else
    self:parseHTTPPacket()
  end
end

function WebSocket:parseWSPacket()
  local buflen = string.len(self.buf)
  if buflen < 2 then
    return
  end

  -- lpack returns only the bytes present, so b1 to b8 are nil past the end of the buffer
  local _, h1, h2, b1, b2, b3, b4, b5, b6, b7, b8 = sunpack(self.buf, "bbbbbbbbbb")

  local final = (bit.band(h1, 0x80) == 0x80)
  local _rsv1 = (bit.band(h1, 0x40) == 0x40)
  local _rsv2 = (bit.band(h1, 0x20) == 0x20)
  local _rsv3 = (bit.band(h1, 0x10) == 0x10)
  local opcode = bit.band(h1, 0x0F)

  local masked = (bit.band(h2, 0x80) == 0x80)
  local mask
  local len = bit.band(h2, 0x7F)

  local msglen = 0
  local headerlen = 2
  if len <= 125 then
    msglen = len
  elseif len == 126 then
    if buflen < 4 then
      return
    end
    msglen = msglen + b1
    msglen = msglen * 0x100
    msglen = msglen + b2
    headerlen = 4
  elseif len == 127 then
    if buflen < 10 then
      return
    end
    msglen = msglen + b1
    msglen = msglen * 0x100
    msglen = msglen + b2
    msglen = msglen * 0x100
    msglen = msglen + b3
    msglen = msglen * 0x100
    msglen = msglen + b4
    msglen = msglen * 0x100
    msglen = msglen + b5
    msglen = msglen * 0x100
    msglen = msglen + b6
    msglen = msglen * 0x100
    msglen = msglen + b7
    msglen = msglen * 0x100
    msglen = msglen + b8
    headerlen = 10
  end

  if masked then
    local maskbytes = string.sub(self.buf, headerlen + 1, headerlen + 5)
    mask = {}
    for i = 1, 4 do
      mask[i] = string.byte(string.sub(maskbytes, i, i))
    end
    headerlen = headerlen + 4
  end

  if string.len(self.buf) >= headerlen + msglen then
    local thisFragment = string.sub(self.buf, headerlen + 1, headerlen + msglen)
    if masked then
      if mask then
        thisFragment = self:Mask(thisFragment, mask)
      else
        print("masked bit set but no mask received")
        self.buf = ""
        return
      end
    end
    self.buf = string.sub(self.buf, headerlen + msglen + 1)

    if opcode == 0x08 then
      if DEBUG_WEBSOCKET then
        print("RX CLOSE REQUEST")
      end
      if self.ClosedByRemote then
        self:ClosedByRemote()
      end
    elseif opcode == 0x09 then -- ping control frame
      if DEBUG_WEBSOCKET then
        print("RX PING")
      end
      self:Pong(thisFragment)
    elseif opcode == 0x0A then -- pong control frame
      if DEBUG_WEBSOCKET then
        print("RX PONG")
      end
      self.missedPongs = 0
      CancelTimer(self.timerPrefix .. "PongResponse")
    elseif opcode == 0x00 then -- continuation frame
      if not self.fragment then
        print("error: received continuation frame before start frame")
        self.buf = ""
        return
      end
      self.fragment = self.fragment .. thisFragment
    elseif opcode == 0x01 or opcode == 0x02 then -- non-control frame, beginning of fragment
      self.fragment = thisFragment
    end

    if final and opcode < 0x08 then
      local data = self.fragment
      self.fragment = nil

      if DEBUG_WEBSOCKET then
        local d = { "", "RX" }

        table.insert(d, "")
        table.insert(d, data)
        table.insert(d, "")

        local d = table.concat(d, "\r\n")

        print(d)
      end

      if self.ProcessMessage then
        self:ProcessMessage(data)
      end
    end

    if string.len(self.buf) > 0 then
      self:ParsePacket("")
    end
  end
end

function WebSocket:parseHTTPPacket()
  local headers = {}
  for line in string.gmatch(self.buf, "(.-)\r\n") do
    local k, v = string.match(line, "%s*(.-)%s*[:/*]%s*(.+)")
    if k and v then
      k = string.upper(k)
      headers[k] = v
    end
  end

  local EOH = string.find(self.buf, "\r\n\r\n")

  if EOH and headers["SEC-WEBSOCKET-ACCEPT"] then
    self.buf = string.sub(self.buf, EOH + 4)
    local check = self.key .. "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    local hash = C4:Hash("SHA1", check, { ["return_encoding"] = "BASE64" })

    if
      headers["SEC-WEBSOCKET-ACCEPT"] == hash
      and string.lower(headers["UPGRADE"]) == "websocket"
      and string.lower(headers["CONNECTION"]) == "upgrade"
    then
      print("WS " .. self.url .. " running")

      self.running = true
      if self.Established then
        self:Established()
      end
    end
  end
end

function WebSocket:Ping()
  if self.connected then
    -- MASK of 0x00's
    local pkt = string.char(0x89, 0x80, 0x00, 0x00, 0x00, 0x00)
    if DEBUG_WEBSOCKET then
      print("TX PING")
    end

    local _timer = function(timer)
      self.missedPongs = self.missedPongs + 1
      if self.missedPongs >= self.missedPongsTrigger then
        print(
          "WS "
            .. self.url
            .. " appears disconnected - timed out waiting for PONG ("
            .. tostring(self.missedPongs)
            .. " missed)"
        )
        self:Close()
      end
    end
    -- an unanswered PING keeps its deadline: re-arming it on every PING never lets it
    -- expire when pongResponseTimeout is at least pingInterval
    if Timer[self.timerPrefix .. "PongResponse"] == nil then
      SetTimer(self.timerPrefix .. "PongResponse", self.pongResponseTimeout * ONE_SECOND, _timer)
    end

    self:sendToNetwork(pkt)
  end
end

--- Answer a ping. The pong carries the ping's payload back (RFC 6455 5.5.3).
--- @param data? string The ping's application data (at most 125 bytes).
function WebSocket:Pong(data)
  if self.connected then
    -- RFC 6455 5.5.3: a pong carries the ping's application data
    data = string.sub(data or "", 1, 125)

    local mask = {
      math.random(0, 255),
      math.random(0, 255),
      math.random(0, 255),
      math.random(0, 255),
    }

    local pkt = {
      string.char(0x8A, bit.bor(string.len(data), 0x80)),
      string.char(mask[1], mask[2], mask[3], mask[4]),
      self:Mask(data, mask),
    }

    local pkt = table.concat(pkt)
    if DEBUG_WEBSOCKET then
      print("TX PONG")
    end
    self:sendToNetwork(pkt)
  end
end

function WebSocket:ConnectionChanged(strStatus)
  self.connected = (strStatus == "ONLINE")

  CancelTimer(self.timerPrefix .. "Ping")
  CancelTimer(self.timerPrefix .. "PongResponse")

  -- missed PONGs from a previous connection must not count towards closing this one
  self.missedPongs = 0

  -- bytes left over from a dropped connection are not part of the new one
  self.buf = ""
  self.fragment = nil

  if self.connected then
    local pkt = self:MakeHeaders()
    self:sendToNetwork(pkt)

    if self.sendPings then
      local _timer = function(timer)
        self:Ping()
      end
      SetTimer(self.timerPrefix .. "Ping", self.pingInterval * ONE_SECOND, _timer, true)
    end
    print("WS " .. self.url .. " connected")
  else
    if self.running then
      print("WS " .. self.url .. " disconnected while running")
    else
      print("WS " .. self.url .. " disconnected while not running")
    end
    self.running = false
    if self.Offline then
      self:Offline()
    end
  end
end

function WebSocket:sendToNetwork(packet)
  C4:SendToNetwork(self.netBinding, self.port, packet)
end

function WebSocket:Mask(s, mask)
  if type(mask) == "table" then
  elseif type(mask) == "string" and string.len(mask) >= 4 then
    local m = {}
    for i = 1, string.len(mask) do
      table.insert(m, string.byte(mask[i]))
    end
    mask = m
  end

  local slen = string.len(s)
  local mlen = #mask

  local packet = {}

  for i = 1, slen do
    local pos = i % mlen
    if pos == 0 then
      pos = mlen
    end
    local maskbyte = mask[pos]
    local sbyte = string.sub(s, i, i)
    local byte = string.byte(sbyte)
    local char = string.char(bit.bxor(byte, maskbyte))
    table.insert(packet, char)
  end

  local packet = table.concat(packet)
  return packet
end

return WebSocket
