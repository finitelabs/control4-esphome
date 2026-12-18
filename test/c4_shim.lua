--- Shim layer to replace Control4-specific functions with native Lua equivalents
--- for debugging and testing outside the Control4 environment.
---
--- When luasocket is available, provides full networking and timer support.
--- Without luasocket, provides stubs sufficient for module loading and static analysis.

-- Try to load luasocket (optional dependency)
local has_socket, socket = pcall(require, "socket")
local json = require("JSON")

local function clock()
  return has_socket and socket.gettime() or 0
end

-- Lua 5.2+ compatibility: loadstring was removed in favor of load
if not loadstring then
  loadstring = load
end

-- The controller's LuaJIT is built without Lua 5.2 compat, so hide what a compat build adds.
if _VERSION == "Lua 5.1" then
  table.unpack = nil
  table.pack = nil
  rawlen = nil
  package.searchers = nil
  debug.getuservalue = nil
  debug.setuservalue = nil
end

-- Minimal lpack-compatible string.pack/string.unpack for the format codes the ZCL
-- codec uses (little-endian by default). '<' and '=' select little-endian and '>' big-endian
-- for the fields after it, ints and floats alike; a marker can change mid-format ("<H>H").
-- Signature AND code semantics match Control4's lpack, verified on a controller
-- (Lua 5.1): b unsigned8, c signed8 (NOT the 5.3 convention where b is signed),
-- h/H signed/unsigned16, i/I signed/unsigned32, l/L signed/unsigned long (4 bytes on
-- the 32-bit Directors; driver code uses i/I so the width is fixed across ILP32/LP64).
-- B is kept as an unsigned8 alias. This must track the controller, not the 5.3 stdlib
-- (which LuaJIT lacks anyway), or a test would agree with a driver bug instead of
-- catching it.
if not string.pack then
  local function packInt(v, size) -- signedness is irrelevant: two's-complement wrap below
    v = (v >= 0) and math.floor(v + 0.5) or math.ceil(v - 0.5) -- round half away from zero
    v = v % (2 ^ (8 * size))
    local out = {}
    for _ = 1, size do
      out[#out + 1] = string.char(v % 256)
      v = math.floor(v / 256)
    end
    return table.concat(out)
  end
  local function unpackInt(data, pos, size, signed)
    local v = 0
    for i = 0, size - 1 do
      v = v + string.byte(data, pos + i) * 2 ^ (8 * i)
    end
    if signed and v >= 2 ^ (8 * size - 1) then
      v = v - 2 ^ (8 * size)
    end
    return pos + size, v
  end
  -- Non-finite values encode as the controller's lpack does (measured on OS 4.3.0). Every NaN is
  -- the one it writes for 0/0: a NaN's sign is the host FPU's, so keeping it would differ by host.
  local function packFloat(x)
    if x ~= x then
      return string.char(0, 0, 0xC0, 0x7F)
    end
    if x == 0 then
      return string.char(0, 0, 0, 0)
    end
    local sign = 0
    if x < 0 then
      sign = 0x80
      x = -x
    end
    if x == math.huge then
      return string.char(0, 0, 0x80, sign + 0x7F)
    end
    local mant, expo = math.frexp(x) -- x = mant * 2^expo, 0.5 <= mant < 1
    expo = expo + 126 -- IEEE754 biased exponent (mant in [0.5,1) => 1.f = 2*mant)
    if expo <= 0 then
      -- Underflow: flush to zero. Denormals are out of scope (ZCL floats do not use
      -- them); unpackFloat still decodes them, so the pair is intentionally asymmetric.
      return string.char(0, 0, 0, sign)
    end
    mant = math.floor((mant * 2 - 1) * 2 ^ 23 + 0.5)
    if mant == 2 ^ 23 then
      -- Rounding carried the mantissa into the next binade (e.g. 255.999999): the
      -- implicit leading 1 must increment the exponent, not be masked off b3.
      mant = 0
      expo = expo + 1
    end
    if expo >= 255 then
      return string.char(0, 0, 0x80, sign + 0x7F)
    end
    local b1 = mant % 256
    local b2 = math.floor(mant / 256) % 256
    local b3 = math.floor(mant / 65536) % 128 + (expo % 2) * 128
    local b4 = math.floor(expo / 2) + sign
    return string.char(b1, b2, b3, b4)
  end
  local function unpackFloat(data, pos)
    local b1, b2, b3, b4 = string.byte(data, pos, pos + 3)
    local sign = (b4 >= 128) and -1 or 1
    local expo = (b4 % 128) * 2 + math.floor(b3 / 128)
    local mant = (b3 % 128) * 65536 + b2 * 256 + b1
    local v
    if expo == 0 then
      v = mant / 2 ^ 23 * 2 ^ -126
    elseif expo == 255 then
      v = (mant == 0) and math.huge or (0 / 0)
    else
      v = (1 + mant / 2 ^ 23) * 2 ^ (expo - 127)
    end
    return pos + 4, sign * v
  end
  -- code -> { size, signed }. b is UNSIGNED (lpack), c is signed8.
  local CODE = {
    b = { 1, false },
    B = { 1, false },
    c = { 1, true },
    h = { 2, true },
    H = { 2, false },
    i = { 4, true },
    I = { 4, false },
    l = { 4, true },
    L = { 4, false },
  }
  function string.pack(fmt, ...)
    local args, i, out, big = { ... }, 0, {}, false
    for c in fmt:gmatch(".") do
      local bytes
      if c == "<" or c == "=" then
        big = false
      elseif c == ">" then
        big = true
      elseif c == "f" then
        i = i + 1
        bytes = packFloat(args[i])
      elseif CODE[c] then
        i = i + 1
        bytes = packInt(args[i], CODE[c][1])
      else
        error("shim string.pack: unsupported code '" .. c .. "'")
      end
      if bytes then
        out[#out + 1] = big and bytes:reverse() or bytes
      end
    end
    return table.concat(out)
  end
  -- Like lpack, it stops at the first value the data is too short for and returns those before it.
  function string.unpack(data, fmt, pos)
    pos = pos or 1
    local out, big = {}, false
    for c in fmt:gmatch(".") do
      local size = c == "f" and 4 or CODE[c] and CODE[c][1]
      if size and pos + size - 1 > #data then
        break
      end
      if c == "<" or c == "=" then
        big = false
      elseif c == ">" then
        big = true
      elseif c == "f" or CODE[c] then
        -- Big-endian fields are reversed, then decoded as little-endian.
        local field = data:sub(pos, pos + size - 1)
        if big then
          field = field:reverse()
        end
        local _, v
        if c == "f" then
          _, v = unpackFloat(field, 1)
        else
          _, v = unpackInt(field, 1, size, CODE[c][2])
        end
        pos = pos + size
        out[#out + 1] = v
      else
        error("shim string.unpack: unsupported code '" .. c .. "'")
      end
    end
    return pos, (table.unpack or unpack)(out)
  end
end

-- Global C4 object shim
C4 = {}
Properties = {}
Variables = {}

-- The controller's Lua global that turns hex text into the bytes it spells: tohex("0A0B") is "\n\v".
-- Measured on a controller: spaces are dropped and an odd trailing digit is dropped. A non-string
-- raises when the controller indexes its str local. Input that is not hex digits is not modeled.
function tohex(s)
  s = s:gsub(" ", "")
  if #s % 2 == 1 then
    s = s:sub(1, -2)
  end
  return (s:gsub("%x%x", function(pair)
    return string.char(tonumber(pair, 16))
  end))
end

-- Stub C4 functions that are called but not needed for testing
function C4:GetDeviceID()
  return 12345
end
-- A fixed address. The controller answers its own, which a test cannot know. Any argument is ignored.
function C4:GetControllerNetworkAddress()
  return "10.0.0.1"
end
function C4:GetDeviceData(deviceId, key)
  if key == "name" then
    return "Test Device"
  end
  return nil
end
function C4:AllowExecute() end
function C4:UpdateProperty() end
function C4:UpdatePropertyList() end
function C4:SetPropertyAttribs() end
-- url.lua parses .version at load time; a non-numeric stub selects the pre-OS-3.0 path.
function C4:GetVersionInfo()
  return { version = "4.2.1.757028-res", builddate = "2026-06-11", buildtime = "23:35:14", buildtype = "" }
end
-- Returns the running driver's filename, extension included.
function C4:GetDriverFileName()
  return "example.c4z"
end

-- A transfer starts and never answers, as to a host that is not there. A test that needs an answer replaces C4.url.
local Transfer = {}
Transfer.__index = Transfer
for _, name in ipairs({
  "SetOption",
  "SetOptions",
  "OnHeaders",
  "OnBodyChunk",
  "OnDone",
  "Get",
  "Post",
  "Put",
  "Delete",
  "Custom",
}) do
  Transfer[name] = function(self)
    return self
  end
end
function Transfer:Cancel() end
function C4:url()
  return setmetatable({}, Transfer)
end
-- The controller checks the type of each argument it is handed, by place, so a nil handed as the 4th or 5th
-- argument is refused even when nothing follows it. The messages are the controller's (4.3.0, 2026-11-10).
function C4:SendToDevice(...)
  local n, _, _, tParams, allowEmptyValues, logCommand = select("#", ...), ...
  if n < 3 then
    error("Error: Not Enough Parameters Passed (expected 3)", 0)
  elseif type(tParams) ~= "table" then
    error("tParams should be a table", 0)
  elseif n >= 4 and type(allowEmptyValues) ~= "boolean" then
    error("Error: 4th parameter must be a boolean value", 0)
  elseif n >= 5 and type(logCommand) ~= "boolean" then
    error("Error: 5th parameter must be a boolean value", 0)
  end
end
function C4:SendToProxy(...)
  local n, _, _, tParams, strMessage, allowEmptyValues = select("#", ...), ...
  if n < 3 then
    error("Error: Not Enough Parameters Passed (expected 3)", 0)
  elseif type(tParams) ~= "table" and type(tParams) ~= "string" then
    error("Error: 3rd parameter must be a string (strValue) or table (tParams)", 0)
  elseif n >= 4 and type(strMessage) ~= "string" then
    error("strCallType should be a string", 0)
  elseif n >= 5 and type(allowEmptyValues) ~= "boolean" then
    error("Error: 5th parameter must be a boolean value", 0)
  end
end

---------------------------------------------------------------------------
-- Network bindings
-- Recorded rather than dropped, so a test can assert what a driver opened and
-- sent without defining these itself. C4:GetBindingAddress is the controller's
-- own accessor for the address; the frame log has no controller equivalent, so
-- ShimSentFrames stands in and is named to be unmistakable.
---------------------------------------------------------------------------

local binding_address = {}
local binding_port = {}
local sent_frames = {}

function C4:CreateNetworkConnection(binding, host, _type)
  binding_address[binding] = host
end

function C4:GetBindingAddress(binding)
  return binding_address[binding] or ""
end

-- Deliberately a no-op: the controller re-resolves the host and re-populates
-- the address, so clearing it here would model a slot being freed that is not.
function C4:SetBindingAddress() end

function C4:NetPortOptions(binding, port, _type, _options)
  binding_port[binding] = port
end

function C4:NetConnect() end
function C4:NetDisconnect() end

function C4:SendToNetwork(binding, port, data)
  sent_frames[#sent_frames + 1] = { binding = binding, port = port, data = data }
end

--- @return table frames Every frame passed to C4:SendToNetwork, in order.
function ShimSentFrames()
  return sent_frames
end

--- @return table addresses, table ports Keyed by binding id.
function ShimNetworkBindings()
  return binding_address, binding_port
end

local function clear(t)
  for k in pairs(t) do
    t[k] = nil
  end
end

--- Clear the recorded bindings, leaving the frame log alone. Separate from
--- ShimResetSentFrames because a test that frees bindings mid-run is usually
--- still counting frames across that point. Cleared in place so a table a test
--- already holds stays the live one.
function ShimResetBindings()
  clear(binding_address)
  clear(binding_port)
end

--- Clear the recorded frames.
function ShimResetSentFrames()
  clear(sent_frames)
end

---------------------------------------------------------------------------
-- A driver's own servers
-- The ports it listens on and what it sends its clients are recorded, as sends to
-- the network are. A port already open is refused with false and a reason, as a
-- controller refuses it.
---------------------------------------------------------------------------

local servers, server_sent = {}, {}

function C4:CreateServer(port, _delimiter, _isUdp)
  if servers[port] then
    return false, "Address already in use"
  end
  servers[port] = true
  return true
end

function C4:DestroyServer(port)
  servers[port] = nil
end

function C4:ServerSend(handle, data)
  server_sent[#server_sent + 1] = { handle = handle, data = data }
end

function C4:ServerCloseClient(handle)
  server_sent[#server_sent + 1] = { handle = handle, closed = true }
end

--- Harness, not a controller API: the ports a driver listens on, and what it sent its clients.
--- @return table<integer, boolean> servers
--- @return table sent
function ShimServers()
  return servers, server_sent
end

--- Close every server and forget what was sent to clients. Cleared in place so a table a test
--- already holds stays the live one.
function ShimResetServers()
  clear(servers)
  clear(server_sent)
end

---------------------------------------------------------------------------
-- Wake-on-LAN
-- Recorded rather than sent, as sends to the network are, so a suite can assert
-- which MACs were woken. Argument checks and the empty return are as measured on
-- a controller: SendWOL(macAddress [, port]).
---------------------------------------------------------------------------

local sent_wol = {}

local function wol_mac_ok(mac)
  return mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") ~= nil or mac:match("^%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil
end

function C4:SendWOL(...)
  local n = select("#", ...)
  if n < 1 then
    error("Not enough arguments passed (expected 1: macAddress)", 0)
  end
  local mac, port = ...
  if mac == nil then
    error("macAddress should be a string", 0)
  end
  -- A number is read as its digits; other non-strings are refused.
  if type(mac) == "number" then
    mac = tostring(mac)
  elseif type(mac) ~= "string" then
    error("macAddress should be a string", 0)
  end
  if mac == "" then
    error("macAddress cannot be empty", 0)
  end
  if not wol_mac_ok(mac) then
    error("macAddress is invalid", 0)
  end
  if n >= 2 and type(port) ~= "number" then
    error("port should be a number", 0)
  end
  sent_wol[#sent_wol + 1] = mac
end

--- @return table macs Every MAC passed to C4:SendWOL, in order.
function ShimSentWOL()
  return sent_wol
end

--- Clear the recorded WOL sends.
function ShimResetSentWOL()
  clear(sent_wol)
end

---------------------------------------------------------------------------
-- Dynamic bindings and the connections between them
-- Shapes and return values were measured on a controller; where the
-- DriverWorks reference disagrees it is noted at the method. CONTROL and PROXY
-- surface as type 1 and 2, and removing a binding also drops its connections.
---------------------------------------------------------------------------

--- @type table<integer, table>
local dynamic_bindings = {}

--- The driver.xml <connections>, which the get methods return alongside the
--- dynamic ones.
--- @type table<integer, table>
local static_bindings = {}

--- The same connections as driver.xml declares them, behind
--- C4:GetDriverConfigInfo. Separate from the live records above because a
--- controller keeps listing a connection here after the live binding is gone.
--- @type table<integer, table>
local static_manifest = {}

--- Other devices' bindings, keyed by device id then binding id, so a driver can read a peer.
--- @type table<integer, table<integer, table>>
local peer_bindings = {}

--- @type { provider: integer, providerBinding: integer, consumer: integer, consumerBinding: integer, class: string }[]
local connections = {}

local BINDING_TYPE_IDS = { CONTROL = 1, PROXY = 2 }

--- A nil name raises, as on 4.3.0.
function C4:AddDynamicBinding(idBinding, strType, bIsProvider, strName, strClass, bHidden, bAutoBind)
  if strName == nil then
    error("strName should be a string", 2)
  end
  dynamic_bindings[idBinding] = {
    id = idBinding,
    type = strType,
    provider = bIsProvider,
    name = strName,
    class = strClass,
    hidden = bHidden or false,
    autoBind = bAutoBind or false,
  }
end

local function resolveDeviceId(deviceId)
  deviceId = tonumber(deviceId)
  if deviceId == 0 then
    return tonumber(C4:GetDeviceID())
  end
  return deviceId
end

local function dropConnections(matches)
  for i = #connections, 1, -1 do
    if matches(connections[i]) then
      table.remove(connections, i)
    end
  end
end

--- A controller removes a static driver.xml connection as readily as a dynamic one.
function C4:RemoveDynamicBinding(idBinding)
  dynamic_bindings[idBinding] = nil
  static_bindings[idBinding] = nil
  local me = tonumber(C4:GetDeviceID())
  dropConnections(function(c)
    return (c.provider == me and c.providerBinding == idBinding)
      or (c.consumer == me and c.consumerBinding == idBinding)
  end)
end

function C4:Bind(idDeviceProvider, idBindingProvider, idDeviceConsumer, idBindingConsumer, strClass)
  local provider, consumer = resolveDeviceId(idDeviceProvider), resolveDeviceId(idDeviceConsumer)
  for _, c in ipairs(connections) do
    if
      c.provider == provider
      and c.providerBinding == idBindingProvider
      and c.consumer == consumer
      and c.consumerBinding == idBindingConsumer
    then
      return
    end
  end
  -- A consumer binding has one provider: Director moves it off any other, as on 4.3.0.
  dropConnections(function(c)
    return c.consumer == consumer and c.consumerBinding == idBindingConsumer
  end)
  connections[#connections + 1] = {
    provider = provider,
    providerBinding = idBindingProvider,
    consumer = consumer,
    consumerBinding = idBindingConsumer,
    class = strClass,
  }
end

function C4:Unbind(idDeviceConsumer, idBindingConsumer)
  local consumer = resolveDeviceId(idDeviceConsumer)
  dropConnections(function(c)
    return c.consumer == consumer and c.consumerBinding == idBindingConsumer
  end)
end

local function boundPeer(deviceId, bindingId, class)
  return {
    bindingid = bindingId,
    deviceid = deviceId,
    name = C4:GetDeviceDisplayName(deviceId) or ("Device " .. tostring(deviceId)),
    boundclasses = { class },
  }
end

local function bindingRecord(deviceId, binding)
  local record = {
    bindingid = binding.id,
    deviceid = deviceId,
    name = binding.name,
    provider = binding.provider == true,
    type = BINDING_TYPE_IDS[binding.type] or binding.type,
    bindingclasses = {
      { class = binding.class, rank = 0, autobind = binding.autoBind == true, excludeids = {} },
    },
    isbound = false,
    flags = 0,
    binding_info = "",
  }
  for _, c in ipairs(connections) do
    if record.provider and c.provider == deviceId and c.providerBinding == binding.id then
      record.isbound = true
      record.boundconsumers = record.boundconsumers or {}
      record.boundconsumers[#record.boundconsumers + 1] = boundPeer(c.consumer, c.consumerBinding, c.class)
    elseif not record.provider and c.consumer == deviceId and c.consumerBinding == binding.id then
      record.isbound = true
      record.boundprovider = { bound = boundPeer(c.provider, c.providerBinding, c.class) }
    end
  end
  return record
end

--- Device 0 is deliberately not resolved: the reference says it means the
--- current device here, a controller returns nothing for it.
function C4:GetBindingsByDevice(deviceId)
  local bindings = {}
  local sources = { peer_bindings[tonumber(deviceId)] }
  if tonumber(deviceId) == tonumber(C4:GetDeviceID()) then
    sources = { static_bindings, dynamic_bindings }
  end
  for _, source in ipairs(sources) do
    for _, binding in pairs(source) do
      bindings[#bindings + 1] = bindingRecord(tonumber(deviceId), binding)
    end
  end
  table.sort(bindings, function(a, b)
    return a.bindingid < b.bindingid
  end)
  return { bindings = bindings }
end

--- @return table|nil devices The bound consumers as { [deviceId] = name }. No
--- value at all, not nil or an empty table, when unbound, as on 4.3.0.
function C4:GetBoundConsumerDevices(deviceId, bindingId)
  deviceId, bindingId = resolveDeviceId(deviceId), tonumber(bindingId)
  local devices, found = {}, false
  for _, c in ipairs(connections) do
    if c.provider == deviceId and c.providerBinding == bindingId then
      devices[c.consumer] = C4:GetDeviceDisplayName(c.consumer) or ("Device " .. tostring(c.consumer))
      found = true
    end
  end
  if found then
    return devices
  end
end

--- @return integer deviceId The providing device, 0 when unbound. A device id,
--- not the id/name table the reference documents. Asked about a bound provider
--- binding, a controller answers with the querying device itself.
function C4:GetBoundProviderDevice(deviceId, bindingId)
  deviceId = resolveDeviceId(deviceId)
  for _, c in ipairs(connections) do
    if c.consumer == deviceId and c.consumerBinding == bindingId then
      return c.provider
    end
    if c.provider == deviceId and c.providerBinding == bindingId then
      return deviceId
    end
  end
  return 0
end

--- @param section string A driver.xml section. Only "connections", "model" and "version" are modeled.
--- @return string|nil xml The section as XML.
function C4:GetDriverConfigInfo(section)
  -- Empty, not nil, so UpdateProperty validates nothing rather than printing an XMLCapture
  -- error. Every repo shares this shim, so a canned config would be the wrong driver.xml.
  if section == "config" then
    return ""
  end
  if section == "model" then
    return "Example Driver"
  end
  if section == "version" then
    return "1"
  end
  if section ~= "connections" then
    return nil
  end
  local ids = {}
  for id in pairs(static_manifest) do
    ids[#ids + 1] = id
  end
  table.sort(ids)
  local out = { "<connections>" }
  for _, id in ipairs(ids) do
    local connection = static_manifest[id]
    out[#out + 1] = string.format(
      "<connection><id>%d</id><facing>6</facing><connectionname>%s</connectionname>"
        .. "<type>%d</type><consumer>%s</consumer>"
        .. "<classes><class><classname>%s</classname></class></classes></connection>",
      id,
      connection.name or "",
      BINDING_TYPE_IDS[connection.type] or 0,
      connection.provider and "False" or "True",
      connection.class or ""
    )
  end
  out[#out + 1] = "</connections>"
  return table.concat(out)
end

--- @return table bindings Every live dynamic binding, keyed by binding id.
function ShimDynamicBindings()
  return dynamic_bindings
end

--- @return table connections Every live connection, in the order Bind made them.
function ShimConnections()
  return connections
end

--- Seed the driver.xml <connections>, as { id, type, provider, name, class } records.
function ShimSetStaticBindings(bindings)
  clear(static_bindings)
  clear(static_manifest)
  for _, binding in pairs(bindings or {}) do
    static_bindings[binding.id] = binding
    static_manifest[binding.id] = binding
  end
end

--- Clear the recorded dynamic bindings and their connections, in place so a
--- table a test already holds stays the live one.
function ShimResetDynamicBindings()
  clear(dynamic_bindings)
  clear(connections)
  clear(peer_bindings)
end

--- Seed another device's bindings, as { id, type, provider, name, class } records.
--- @param deviceId integer
--- @param bindings table[]
function ShimSetDeviceBindings(deviceId, bindings)
  peer_bindings[deviceId] = {}
  for _, binding in pairs(bindings or {}) do
    peer_bindings[deviceId][binding.id] = binding
  end
end

--- @type (fun(id: any, request: string, params: table): string|nil)|nil
local ui_request

--- Harness, not a controller API: answer C4:SendUIRequest with `fn(id, request, params)`, or with ""
--- again when `fn` is nil. The light kit answers a proxy's GET_SETUP through it.
function ShimSetUIRequest(fn)
  ui_request = fn
end

function C4:SendUIRequest(id, request, params)
  if ui_request then
    return ui_request(id, request, params)
  end
  return ""
end
function C4:RegisterVariableListener() end
function C4:UnregisterVariableListener() end
function C4:UnregisterAllVariableListeners() end
function C4:RegisterDeviceEvent() end
function C4:UnregisterDeviceEvent() end
-- Director's system event ids, in the order its C4SystemEvents global numbers them (OnAll is 1).
C4SystemEvents = {}
for id, name in ipairs({
  "OnAll",
  "OnAlive",
  "OnProjectChanged",
  "OnProjectNew",
  "OnProjectLoaded",
  "OnPIP",
  "OnItemAdded",
  "OnItemNameChanged",
  "OnItemDataChanged",
  "OnDeviceDataChanged",
  "OnItemRemoved",
  "OnItemMoved",
  "OnDriverAdded",
  "OnDeviceIdentified",
  "OnBindingAdded",
  "OnBindingRemoved",
  "OnNetworkBindingAdded",
  "OnNetworkBindingRemoved",
  "OnNetworkBindingRegistered",
  "OnNetworkBindingUnregistered",
  "OnCodeItemAdded",
  "OnCodeItemRemoved",
  "OnCodeItemMoved",
  "OnMediaInfoAdded",
  "OnMediaInfoModified",
  "OnMediaRemovedFromDevice",
  "OnMediaDataRemoved",
  "OnSongAddedToPlaylist",
  "OnSongRemovedFromPlaylist",
  "OnPhysicalDeviceAdded",
  "OnPhysicalDeviceRemoved",
  "OnDataToUI",
  "OnAccessModeChanged",
  "OnVariableAdded",
  "OnUserVariableAdded",
  "OnVariableRemoved",
  "OnVariableRenamed",
  "OnVariableChanged",
  "OnVariableBindingAdded",
  "OnVariableBindingRemoved",
  "OnVariableBindingRenamed",
  "OnVariableAddedToBinding",
  "OnVariableRemovedFromBinding",
  "OnMediaDeviceAdded",
  "OnMediaDeviceRemoved",
  "OnProjectLocked",
  "OnProjectLeaveLock",
  "OnDeviceOnline",
  "OnDeviceOffline",
  "OnSearchTypeFound",
  "OnNetworkBindingStatusChanged",
  "OnZipcodeChanged",
  "OnLatitudeChanged",
  "OnLongitudeChanged",
  "OnDeviceAlreadyIdentified",
  "OnControllerDisabled",
  "OnDeviceFirmwareChanged",
  "OnLocaleChanged",
  "OnZigbeeNodesChanged",
  "OnZigbeeZapsChanged",
  "OnZigbeeMeshChanged",
  "OnZigbeeZserverChanged",
  "OnSysmanResponse",
  "OnTimezoneChanged",
  "OnMediaSessionAdded",
  "OnMediaSessionRemoved",
  "OnMediaSessionChanged",
  "OnMediaDeviceChanged",
  "OnProjectEnterLock",
  "OnDeviceIdentifiedNoLicense",
  "OnZigBeeStickPresent",
  "OnZigBeeStickRemoved",
  "OnZigbeeNodeUpdateStatus",
  "OnZigbeeNodeUpdateSucceeded",
  "OnZigbeeNodeUpdateFailed",
  "OnZigbeeNodeOnline",
  "OnZigbeeNodeOffline",
  "OnSDDPDeviceStatus",
  "OnSDDPDeviceDiscover",
  "OnAccountInfoUpdated",
  "OnAccountInfoUpdating",
  "OnBindingEntryAdded",
  "OnBindingEntryRemoved",
  "OnProjectClear",
  "OnSystemShutDown",
  "OnSystemUpdateStarted",
  "OnDevicePreIdentify",
  "OnDeviceIdentifying",
  "OnDeviceCancelIdentify",
  "OnDirectorIPAddressChanged",
  "OnDeviceDiscovered",
  "OnDeviceUserInitiatedRemove",
  "OnDriverDisabled",
  "OnDiscoveredDeviceAdded",
  "OnDiscoveredDeviceRemoved",
  "OnDiscoveredDeviceChanged",
  "OnDeviceIPAddressChanged",
  "OnCIDRRulesChanged",
  "OnBindingEntryRenamed",
  "OnCodeItemEnabled",
  "OnCodeItemCommandUpdated",
  "OnSystemUpdateFinished",
  "OnTimeChanged",
  "OnMediaSessionDiscreteMuteChanged",
  "OnMediaSessionMuteStateChanged",
  "OnMediaSessionDiscreteVolumeChanged",
  "OnMediaSessionVolumeLevelChanged",
  "OnMediaSessionMediaInfoChanged",
  "OnMediaSessionVolumeSliderStateChanged",
  "OnScheduledEvent",
  "OnMediaSessionSliderTargetVolumeReached",
  "OnCodeItemAddedToExpression",
  "OnProjectPropertyChanged",
  "OnEventAdded",
  "OnEventModified",
  "OnEventRemoved",
  "OnZigbeeNetworkHealth",
  "OnZigbeeDuplicateMesh",
  "OnConnectionAuthorized",
  "OnAuthorizedConnectionDisconnected",
  "OnNetworkBindingAddressChanged",
  "OnProjectLoading",
  "OnProjectRestored",
  "OnZigbeeNetworkBusy",
}) do
  C4SystemEvents[name] = id
end
-- A registration is accepted and nothing fires, as with RegisterDeviceEvent.
function C4:RegisterSystemEvent() end
function C4:UnregisterSystemEvent() end

---------------------------------------------------------------------------
-- Files
-- Kept in memory per FileSetDir target, so a driver reads back what it wrote.
-- Opening, positioning and writing follow a controller (OS 4.3.0).
---------------------------------------------------------------------------

-- Mirrors the controller: C4Z_ROOT errors until unlocked with the key below.
local FILE_SET_DIR_UNLOCK_KEY = "c29tZXNwZWNpYWxrZXk=++11"
local c4zRootUnlocked = false
local files = {}
-- A driver starts in its sandbox.
local file_dir = "SANDBOX"
local open_files = {}
local file_handle_count = 0

--- The files in one FileSetDir target, keyed by name. Live, so a test can seed or inspect them.
--- @param dir string "C4Z_ROOT", or "C4Z_ROOT/example" after C4:FileSetDir("C4Z_ROOT", "example").
--- @return table<string, string> files
function ShimFiles(dir)
  files[dir] = files[dir] or {}
  return files[dir]
end

function C4:FileSetDir(dir, subdir)
  if dir == FILE_SET_DIR_UNLOCK_KEY then
    c4zRootUnlocked = true
    return
  elseif dir == "C4Z_ROOT" and not c4zRootUnlocked then
    error("Invalid alias: C4Z_ROOT", 2)
  end
  file_dir = subdir and (dir .. "/" .. subdir) or dir
end

function C4:FileExists(name)
  return ShimFiles(file_dir)[name] ~= nil
end

-- Creates a missing file and never truncates; the position starts at the end.
function C4:FileOpen(name)
  local dir = ShimFiles(file_dir)
  dir[name] = dir[name] or ""
  file_handle_count = file_handle_count + 1
  open_files[file_handle_count] = { dir = dir, name = name, pos = #dir[name] }
  return file_handle_count
end

function C4:FileGetSize(fh)
  local file = open_files[fh]
  return file and #(file.dir[file.name] or "") or -1
end

function C4:FileSetPos(fh, pos)
  local file = open_files[fh]
  if file then
    file.pos = pos
  end
  return file ~= nil
end

function C4:FileRead(fh, count)
  local file = open_files[fh]
  if file == nil then
    return ""
  end
  local data = (file.dir[file.name] or ""):sub(file.pos + 1, file.pos + count)
  file.pos = file.pos + #data
  return data
end

-- Writes at the position, over what is there. A count of 0 returns -1, as on the controller.
function C4:FileWrite(fh, count, data)
  local file = open_files[fh]
  if file == nil or count <= 0 then
    return -1
  end
  local old = file.dir[file.name] or ""
  file.dir[file.name] = old:sub(1, file.pos) .. data:sub(1, count) .. old:sub(file.pos + count + 1)
  file.pos = file.pos + count
  return count
end

function C4:FileClose(fh)
  open_files[fh] = nil
end

function C4:FileDelete(name)
  local dir = ShimFiles(file_dir)
  local existed = dir[name] ~= nil
  dir[name] = nil
  return existed
end

--- Logging functions for C4 compatibility
function C4:ErrorLog(message)
  io.stderr:write(message .. "\n")
  io.stderr:flush()
end

function C4:DebugLog(message)
  print(message)
end

--- Base64 encoding/decoding
local base64_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function base64_encode_impl(data)
  if type(data) ~= "string" then
    return nil
  end
  return (
    (data:gsub(".", function(x)
      local r, b = "", x:byte()
      for i = 8, 1, -1 do
        r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0")
      end
      return r
    end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
      if #x < 6 then
        return ""
      end
      local c = 0
      for i = 1, 6 do
        c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0)
      end
      return base64_chars:sub(c + 1, c + 1)
    end) .. ({ "", "==", "=" })[#data % 3 + 1]
  )
end

local base64_values = { ["="] = 0 }
for i = 1, #base64_chars do
  base64_values[base64_chars:sub(i, i)] = i - 1
end

-- As 4.3.0 decodes one line: cut at its first NUL and trimmed, a trailing partial group dropped,
-- and "" when a whole group holds a character outside the alphabet.
local function base64_decode_impl(data)
  if type(data) ~= "string" then
    error("Invalid base64 data type")
  end
  data = data:match("^[^%z]*"):match("^%s*(.-)%s*$")
  data = data:sub(1, #data - #data % 4)
  if data:find("[^A-Za-z0-9+/=]") then
    return ""
  end
  local out = {}
  for i = 1, #data, 4 do
    local n = 0
    for j = i, i + 3 do
      n = n * 64 + base64_values[data:sub(j, j)]
    end
    out[#out + 1] = string.char(math.floor(n / 65536), math.floor(n / 256) % 256, n % 256)
  end
  return table.concat(out):sub(1, #data / 4 * 3 - math.min(#data:match("=*$"), 2))
end

-- Handle both C4:Base64Encode() and C4.Base64Encode(C4, ...) calling styles
function C4:Base64Encode(data, ...)
  if type(data) == "table" and data == C4 then
    local realData = select(1, ...)
    return base64_encode_impl(realData)
  else
    return base64_encode_impl(data)
  end
end

-- As 4.3.0 takes its argument: a number is read as its digits, and anything else that is not a
-- string raises, C4 itself included.
function C4:Base64Decode(...)
  if select("#", ...) == 0 then
    error("Not enough arguments passed (expected 1: strDecode)", 0)
  end
  local data = ...
  if type(data) == "number" then
    data = tostring(data)
  elseif type(data) ~= "string" then
    error("strDecode should be a string", 0)
  end
  return base64_decode_impl(data)
end

---------------------------------------------------------------------------
-- Encode / Decode
-- As a dev controller answers them: BASE64 is the same text C4:Base64Encode gives, and any
-- other encoding, nil and an unknown name alike, is HEX. HEX is lowercase ("01abff") and Decode
-- reads either case. Malformed hex returns nil and a message instead of raising.
---------------------------------------------------------------------------

function C4:Encode(data, encoding)
  if encoding == "BASE64" then
    return base64_encode_impl(tostring(data))
  end
  return (tostring(data):gsub(".", function(c)
    return string.format("%02x", c:byte())
  end))
end

function C4:Decode(data, encoding)
  data = tostring(data)
  if encoding == "BASE64" then
    return base64_decode_impl(data)
  end
  if #data % 2 ~= 0 or data:find("%X") then
    return nil, 'Failed to decode the data: "Failed to decode"'
  end
  return (data:gsub("%x%x", function(h)
    return string.char(tonumber(h, 16))
  end))
end

---------------------------------------------------------------------------
-- Color conversions
-- As OS 4.3.0 answers them, measured on a dev controller. Unless a gamut is
-- named, RGB and HSV are Rec. 2020 primaries over a D65 white with the sRGB
-- transfer curve. RGB is 0-255 unless a scale is given, HSV is h 0-360 /
-- s 0-100 / v 0-100, and neither is clamped. A kelvin is taken in 10 K steps
-- from 1000 to 20000 K, on Krystek's fit of the Planckian locus, which lies
-- within 0.001 of the controller's. A missing argument raises, and a numeric
-- string passes as its number.
---------------------------------------------------------------------------

local GAMUT_PRIMARIES = {
  rec2020 = { 0.708, 0.292, 0.170, 0.797, 0.131, 0.046 },
  srgb = { 0.64, 0.33, 0.30, 0.60, 0.15, 0.06 },
}
local D65 = { 0.31271, 0.32902 }
-- What a controller answers for black, in every gamut.
local BLACK_XY = { 0.31363058811039002, 0.32889966390724001 }
local STRING_ARGS = { gamut = true, primaries = true, whitepoints = true }

--- Check a conversion's arguments as Director does, and return them as numbers and strings.
--- `names` lists every parameter in order; the first `required` must be passed.
local function color_args(self, names, required, usage, ...)
  if self ~= C4 then
    error("An unknown error occurred", 3)
  end
  local argc = select("#", ...)
  if argc < required then
    error(string.format("Not enough arguments passed (expected %d: %s)", required, usage), 3)
  end
  local args = { ... }
  for i = 1, math.min(argc, #names) do
    local name, v = names[i], args[i]
    if STRING_ARGS[name] then
      if type(v) ~= "string" and type(v) ~= "number" then
        error(name .. " should be a string", 3)
      end
      args[i] = tostring(v)
    else
      args[i] = tonumber(v)
      if args[i] == nil or (type(v) ~= "number" and type(v) ~= "string") then
        error(name .. " should be a number", 3)
      end
    end
  end
  return unpack(args, 1, #names)
end

--- The numbers in a comma-separated list, or nil unless there are `count` of them.
local function number_list(text, count)
  local out = {}
  for item in tostring(text or ""):gmatch("[^,]+") do
    out[#out + 1] = tonumber(item)
    if out[#out] == nil then
      return nil
    end
  end
  return #out == count and out or nil
end

--- The primaries and white point a call names. An unknown name, or custom primaries
--- that are not six numbers, falls back to Rec. 2020, as on a controller.
local function gamut_of(gamut, primaries, whitepoints)
  if gamut == "custom" then
    local custom = number_list(primaries, 6)
    if custom then
      return custom, number_list(whitepoints, 2) or D65
    end
  end
  return GAMUT_PRIMARIES[gamut] or GAMUT_PRIMARIES.rec2020, D65
end

local function det3(a, b, c)
  return a[1] * (b[2] * c[3] - b[3] * c[2]) - b[1] * (a[2] * c[3] - a[3] * c[2]) + c[1] * (a[2] * b[3] - a[3] * b[2])
end

--- The matrix taking linear RGB to XYZ for primaries { xr, yr, xg, yg, xb, yb }.
local function rgb_to_xyz_matrix(p, white)
  local cols = {}
  for i = 0, 2 do
    local x, y = p[2 * i + 1], p[2 * i + 2]
    cols[i + 1] = { x / y, 1, (1 - x - y) / y }
  end
  -- Scale each primary so the three add up to the white, by Cramer's rule.
  local w = { white[1] / white[2], 1, (1 - white[1] - white[2]) / white[2] }
  local d = det3(cols[1], cols[2], cols[3])
  local scale = { det3(w, cols[2], cols[3]) / d, det3(cols[1], w, cols[3]) / d, det3(cols[1], cols[2], w) / d }
  local m = {}
  for r = 1, 3 do
    m[r] = { cols[1][r] * scale[1], cols[2][r] * scale[2], cols[3][r] * scale[3] }
  end
  return m
end

local function invert3(m)
  local a, b, c = m[1][1], m[1][2], m[1][3]
  local d, e, f = m[2][1], m[2][2], m[2][3]
  local g, h, i = m[3][1], m[3][2], m[3][3]
  local A, B, C = e * i - f * h, f * g - d * i, d * h - e * g
  local det = a * A + b * B + c * C
  return {
    { A / det, (c * h - b * i) / det, (b * f - c * e) / det },
    { B / det, (a * i - c * g) / det, (c * d - a * f) / det },
    { C / det, (b * g - a * h) / det, (a * e - b * d) / det },
  }
end

local function srgb_decode(c)
  return c <= 0.04045 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
end

local function srgb_encode(c)
  return c <= 0.0031308 and c * 12.92 or 1.055 * c ^ (1 / 2.4) - 0.055
end

--- RGB on 0-1 to xy.
local function rgb_to_xy(r, g, b, primaries, white)
  local m = rgb_to_xyz_matrix(primaries, white)
  local lr, lg, lb = srgb_decode(r), srgb_decode(g), srgb_decode(b)
  local X = m[1][1] * lr + m[1][2] * lg + m[1][3] * lb
  local Y = m[2][1] * lr + m[2][2] * lg + m[2][3] * lb
  local Z = m[3][1] * lr + m[3][2] * lg + m[3][3] * lb
  local sum = X + Y + Z
  if sum == 0 then
    return BLACK_XY[1], BLACK_XY[2]
  end
  return X / sum, Y / sum
end

--- RGB on 0-1 to HSV, unrounded.
local function rgb_to_hsv(r, g, b)
  local mx = math.max(r, g, b)
  local mn = math.min(r, g, b)
  local d = mx - mn
  local h = 0
  if d > 0 then
    if mx == r then
      h = 60 * (((g - b) / d) % 6)
    elseif mx == g then
      h = 60 * ((b - r) / d + 2)
    else
      h = 60 * ((r - g) / d + 4)
    end
  end
  if h < 0 then
    h = h + 360
  end
  local s = mx > 0 and (d / mx) * 100 or 0
  return h, s, mx * 100
end

--- HSV to RGB on 0-`scale`. A hue outside 0-360 is not wrapped: below 0 or from 360 it
--- falls in the last sector, and fmod keeps its sign, as on 4.3.0.
local function hsv_to_rgb(h, s, v, scale)
  local sf, vf = s / 100, v / 100
  local c = vf * sf
  local hh = h / 60
  local x = c * (1 - math.abs(math.fmod(hh, 2) - 1))
  local m = vf - c
  local r, g, b
  if hh >= 0 and hh < 1 then
    r, g, b = c, x, 0
  elseif hh >= 1 and hh < 2 then
    r, g, b = x, c, 0
  elseif hh >= 2 and hh < 3 then
    r, g, b = 0, c, x
  elseif hh >= 3 and hh < 4 then
    r, g, b = 0, x, c
  elseif hh >= 4 and hh < 5 then
    r, g, b = x, 0, c
  else
    r, g, b = c, 0, x
  end
  return (r + m) * scale, (g + m) * scale, (b + m) * scale
end

local function cross(ax, ay, bx, by, px, py)
  return (bx - ax) * (py - ay) - (by - ay) * (px - ax)
end

--- xy moved onto the gamut's triangle when it lies outside: the nearest point of the nearest edge.
local function clip_to_gamut(x, y, p)
  local d1 = cross(p[1], p[2], p[3], p[4], x, y)
  local d2 = cross(p[3], p[4], p[5], p[6], x, y)
  local d3 = cross(p[5], p[6], p[1], p[2], x, y)
  if (d1 >= 0 and d2 >= 0 and d3 >= 0) or (d1 <= 0 and d2 <= 0 and d3 <= 0) then
    return x, y
  end
  local bestX, bestY, best
  for i = 0, 2 do
    local ax, ay = p[2 * i + 1], p[2 * i + 2]
    local bx, by = p[(2 * i + 2) % 6 + 1], p[(2 * i + 3) % 6 + 1]
    local ex, ey = bx - ax, by - ay
    local t = math.max(0, math.min(1, ((x - ax) * ex + (y - ay) * ey) / (ex * ex + ey * ey)))
    local cx, cy = ax + t * ex, ay + t * ey
    local dist = (cx - x) ^ 2 + (cy - y) ^ 2
    if not best or dist < best then
      bestX, bestY, best = cx, cy, dist
    end
  end
  return bestX, bestY
end

--- xy to HSV in whole numbers, at full value: the color is clipped to the gamut and
--- scaled to its brightest channel first.
local function xy_to_hsv(x, y, primaries, white)
  x, y = clip_to_gamut(x, y, primaries)
  local m = invert3(rgb_to_xyz_matrix(primaries, white))
  local X, Y, Z = x / y, 1, (1 - x - y) / y
  local lin = {}
  for r = 1, 3 do
    lin[r] = math.max(0, m[r][1] * X + m[r][2] * Y + m[r][3] * Z)
  end
  local top = math.max(lin[1], lin[2], lin[3])
  local h, s, v = rgb_to_hsv(srgb_encode(lin[1] / top), srgb_encode(lin[2] / top), srgb_encode(lin[3] / top))
  s = math.floor(s + 0.5)
  -- A white that rounds to no saturation has no hue either.
  return s == 0 and 0 or math.floor(h + 0.5) % 360, s, math.floor(v + 0.5)
end

--- Krystek's rational fit of the Planckian locus in CIE 1960 uv, taken to xy.
local function locus_xy(kelvin)
  local t = kelvin
  local u = (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * t * t) / (1 + 8.42420235e-4 * t + 7.08145163e-7 * t * t)
  local v = (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * t * t) / (1 - 2.89741816e-5 * t + 1.61456053e-7 * t * t)
  local d = 2 * u - 8 * v + 4
  return 3 * u / d, 2 * v / d
end

--- The locus at every 10 K step, built on first use.
local locus_steps

function C4:ColorCCTtoXY(...)
  local kelvin = color_args(self, { "kelvin" }, 1, "kelvin", ...)
  return locus_xy(math.max(1000, math.min(20000, math.floor(kelvin / 10) * 10)))
end

--- The 10 K step nearest the point in xy. A controller answers the same for a point near the
--- locus; for one far off it, such as a saturated color, its kelvin can differ.
function C4:ColorXYtoCCT(...)
  local x, y = color_args(self, { "x", "y" }, 2, "x, y", ...)
  if not locus_steps then
    locus_steps = {}
    for kelvin = 1000, 20000, 10 do
      local lx, ly = locus_xy(kelvin)
      locus_steps[#locus_steps + 1] = { kelvin, lx, ly }
    end
  end
  local nearest, best
  for _, step in ipairs(locus_steps) do
    local dist = (step[2] - x) ^ 2 + (step[3] - y) ^ 2
    if not best or dist < best then
      nearest, best = step[1], dist
    end
  end
  return nearest
end

function C4:ColorHSVtoRGB(...)
  local h, s, v, scale = color_args(self, { "H", "S", "V", "scale" }, 3, "H, S, V[, scale]", ...)
  return hsv_to_rgb(h, s, v, scale or 255)
end

function C4:ColorRGBtoHSV(...)
  local r, g, b, scale = color_args(self, { "R", "G", "B", "scale" }, 3, "R, G, B[, scale]", ...)
  scale = scale or 255
  return rgb_to_hsv(r / scale, g / scale, b / scale)
end

function C4:ColorHSVtoXY(...)
  local h, s, v, gamut, primaries, whitepoints = color_args(
    self,
    { "H", "S", "V", "gamut", "primaries", "whitepoints" },
    3,
    "H, S, V[, gamut, primaries, whitepoints]",
    ...
  )
  local r, g, b = hsv_to_rgb(h, s, v, 1)
  return rgb_to_xy(r, g, b, gamut_of(gamut, primaries, whitepoints))
end

--- Whole numbers, and the value is always 100. A saturation just under a half can round one
--- higher on a controller.
function C4:ColorXYtoHSV(...)
  local x, y, gamut, primaries, whitepoints =
    color_args(self, { "x", "y", "gamut", "primaries", "whitepoints" }, 2, "x, y[, gamut, primaries, whitepoints]", ...)
  return xy_to_hsv(x, y, gamut_of(gamut, primaries, whitepoints))
end

--- RGB at full value, each 0 to 255, through the HSV a controller works in. Not measured on a controller.
function C4:ColorXYtoRGB(...)
  local x, y, gamut, primaries, whitepoints =
    color_args(self, { "x", "y", "gamut", "primaries", "whitepoints" }, 2, "x, y[, gamut, primaries, whitepoints]", ...)
  local h, s = xy_to_hsv(x, y, gamut_of(gamut, primaries, whitepoints))
  return hsv_to_rgb(h, s, 100, 255)
end

--- The xy of an RGB, each channel 0 to scale (default 255). Not measured on a controller.
function C4:ColorRGBtoXY(...)
  local r, g, b, scale = color_args(self, { "R", "G", "B", "scale" }, 3, "R, G, B[, scale]", ...)
  scale = scale or 255
  return rgb_to_xy(r / scale, g / scale, b / scale, gamut_of())
end

--- Minimal XML parser returning what C4:ParseXml returns, measured on a
--- controller: a node with Name, Attributes (name -> value), ChildNodes
--- (ordered) and Value, the node's first non-blank text run or first CDATA
--- section, "" when there is neither. Attribute values are whitespace-normalized
--- and entity-unescaped so nested XML carried in an attribute (preset_fields) is
--- re-parsable. A malformed or unbalanced document yields nil as a whole.
local XML_ENTITIES = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'" }

-- Director's encoder byte for byte: no range or surrogate check, and the lead
-- byte of a 4-byte sequence is truncated to 8 bits, so &#99999999; yields
-- FD 9E 83 BF and &#xD800; yields ED A0 80 exactly as on a controller.
local function utf8_encode(cp)
  if cp < 0x80 then
    return string.char(cp)
  elseif cp < 0x800 then
    return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + (cp % 0x40))
  elseif cp < 0x10000 then
    return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + (math.floor(cp / 0x40) % 0x40), 0x80 + (cp % 0x40))
  else
    return string.char(
      0xF0 + (math.floor(cp / 0x40000) % 16),
      0x80 + (math.floor(cp / 0x1000) % 0x40),
      0x80 + (math.floor(cp / 0x40) % 0x40),
      0x80 + (cp % 0x40)
    )
  end
end

local function xml_unescape(text)
  return (
    text:gsub("&(#?%w+);", function(entity)
      if entity:sub(1, 1) == "#" then
        local numStr = entity:sub(2)
        local isHex = numStr:sub(1, 1) == "x" or numStr:sub(1, 1) == "X"
        local cp = nil
        if isHex then
          cp = tonumber(numStr:sub(2), 16)
        else
          cp = tonumber(numStr, 10)
        end
        if cp == 0 then
          return ""
        elseif cp then
          return utf8_encode(cp)
        end
        return ("&" .. entity .. ";")
      end
      return XML_ENTITIES[entity] or ("&" .. entity .. ";")
    end)
  )
end

-- Literal tab, LF and CR in an attribute value become a space before entity
-- expansion, so a character reference to one of them survives.
local function xml_attribute_value(raw)
  return xml_unescape((raw:gsub("\r\n", "\n"):gsub("[\t\n\r]", " ")))
end

--- Attributes of one tag, last duplicate winning. nil when the tag is malformed
--- (unquoted value, missing whitespace between attributes), which Director
--- rejects along with the whole document.
local function xml_attributes(raw)
  local attrs, pos = {}, 1
  while true do
    local _, e, name, quote = raw:find("^%s*([%w_:%-%.]+)%s*=%s*([\"'])", pos)
    if not e then
      break
    end
    local close = raw:find(quote, e + 1, true)
    if not close then
      return nil
    end
    attrs[name] = xml_attribute_value(raw:sub(e + 1, close - 1))
    pos = close + 1
    if pos <= #raw and not raw:sub(pos, pos):match("%s") then
      return nil
    end
  end
  if not raw:sub(pos):match("^%s*$") then
    return nil
  end
  return attrs
end

--- Bounds of the next markup item: an element tag, or a whole CDATA section.
local function find_next_tag(body, start_pos)
  local tagStart = body:find("<", start_pos)
  if not tagStart then
    return nil
  end
  if body:sub(tagStart, tagStart + 8) == "<![CDATA[" then
    local close = body:find("]]>", tagStart + 9, true)
    if not close then
      return nil
    end
    return tagStart, close + 2
  end
  local i = tagStart + 1
  local len = #body
  while i <= len do
    local ch = body:sub(i, i)
    if ch == ">" then
      return tagStart, i
    elseif ch == '"' or ch == "'" then
      local quote = ch
      i = i + 1
      while i <= len do
        if body:sub(i, i) == quote then
          break
        end
        i = i + 1
      end
    end
    i = i + 1
  end
  return nil
end

--- Splits the text between a tag's angle brackets into (isClosing, name, rest).
--- name is nil for the prolog, DOCTYPE, CDATA and anything else that is not an
--- element tag.
local function xml_tag_parts(tag)
  local isClosing = tag:sub(1, 1) == "/"
  local rest = isClosing and tag:sub(2) or tag
  local name = rest:match("^([%w_:%-%.]+)")
  return isClosing, name, name and rest:sub(#name + 1) or rest
end

--- Bounds of the close tag pairing the open tag of `name` whose content starts
--- at start_pos, tracking every element opened in between. nil when a close tag
--- is missing or mismatched.
local function find_matching_close(body, start_pos, name)
  local stack = { name }
  local pos = start_pos
  while true do
    local tagStart, tagEnd = find_next_tag(body, pos)
    if not tagStart then
      return nil
    end
    local isClosing, tagName, tagRest = xml_tag_parts(body:sub(tagStart + 1, tagEnd - 1))
    if tagName then
      if isClosing then
        if stack[#stack] ~= tagName then
          return nil
        end
        stack[#stack] = nil
        if #stack == 0 then
          return tagStart, tagEnd
        end
      elseif tagRest:sub(-1) ~= "/" then
        stack[#stack + 1] = tagName
      end
    end
    pos = tagEnd + 1
  end
end

--- Element children of body in document order, plus the Value Director gives the
--- enclosing node: its first non-blank text run or first CDATA section, "" when
--- there is neither. Returns nil when body is unbalanced.
local function xml_parse_children(body)
  local nodes, value = {}, nil
  local pos = 1
  local function take_text(stop)
    local text = body:sub(pos, stop - 1)
    if value == nil and not text:match("^%s*$") then
      value = xml_unescape(text)
    end
  end
  while true do
    local openStart, openEnd = find_next_tag(body, pos)
    if not openStart then
      take_text(#body + 1)
      break
    end
    take_text(openStart)
    local tag = body:sub(openStart + 1, openEnd - 1)
    local isClosing, name, tagRest = xml_tag_parts(tag)
    if tag:sub(1, 8) == "![CDATA[" then
      if value == nil then
        value = tag:sub(9, -3)
      end
      pos = openEnd + 1
    elseif not name then
      pos = openEnd + 1
    elseif isClosing then
      return nil
    elseif tagRest:sub(-1) == "/" then
      local attrs = xml_attributes(tagRest:sub(1, -2))
      if not attrs then
        return nil
      end
      nodes[#nodes + 1] = { Name = name, Attributes = attrs, ChildNodes = {}, Value = "" }
      pos = openEnd + 1
    else
      local attrs = xml_attributes(tagRest)
      local closeStart, closeEnd = find_matching_close(body, openEnd + 1, name)
      if not attrs or not closeStart then
        return nil
      end
      local childNodes, childValue = xml_parse_children(body:sub(openEnd + 1, closeStart - 1))
      if not childNodes then
        return nil
      end
      nodes[#nodes + 1] = { Name = name, Attributes = attrs, ChildNodes = childNodes, Value = childValue }
      pos = closeEnd + 1
    end
  end
  return nodes, value or ""
end

-- Argument checks and messages are Director's: a number is accepted as its
-- string form, anything else that is not a string raises.
function C4:ParseXml(xml)
  if self ~= C4 then
    error("LuaC4Object expected, got " .. type(self), 2)
  end
  if type(xml) == "number" then
    xml = tostring(xml)
  end
  if type(xml) ~= "string" then
    error("strXml should be a string", 2)
  end
  if xml == "" then
    return nil
  end
  local body = xml:gsub("<%?.-%?>", ""):gsub("<!%-%-.-%-%->", "")
  local nodes = xml_parse_children(body)
  return nodes and nodes[1] or nil
end

-- Milliseconds in each unit C4:GetTime takes (DriverWorks 34_timer/GetTime; OS 4.0.0 added units).
-- A year is the Gregorian average of 365.2425 days, as measured on a controller.
local time_units = {
  us = 0.001,
  ns = 0.000001,
  s = 1000,
  min = 60000,
  h = 3600000,
  d = 86400000,
  w = 604800000,
  y = 31556952000,
  dec = 315569520000,
}

--- @type (fun(): number)|nil milliseconds since the epoch in place of the wall clock
local clock_ms

--- Harness, not a controller API: read C4:GetTime from `fn` in milliseconds, or from the
--- wall clock again when `fn` is nil. F.virtualClock uses it.
function ShimSetClock(fn)
  clock_ms = fn
end

--- The time since the epoch: milliseconds, or the units named in any case, whole unless
--- `fractional`. Read off the wall clock where luasocket has one, else os.time, which a test may pin.
--- As on Director, a call without the C4 receiver or with a nil argument raises, and an unknown
--- unit is milliseconds.
function C4:GetTime(...)
  if self ~= C4 then
    error("An unknown error occurred", 2)
  end
  local argc, units, fractional = select("#", ...), ...
  if argc > 0 and type(units) ~= "string" and type(units) ~= "number" then
    error("units should be a string", 2)
  end
  if argc > 1 and type(fractional) ~= "boolean" then
    error("fractional should be a boolean", 2)
  end
  local ms = clock_ms and clock_ms() or (has_socket and socket.gettime() * 1000 or os.time() * 1000)
  local v = ms / (time_units[argc > 0 and tostring(units):lower()] or 1)
  return fractional and v or math.floor(v)
end

--- Generate a UUID (simplified version)
local uuid_counter = 0
function C4:UUID(prefix)
  uuid_counter = uuid_counter + 1
  return string.format("%s-%d-%d", prefix or "UUID", os.time(), uuid_counter)
end

---------------------------------------------------------------------------
-- Variables
-- Mirrors the controller rather than accommodating callers: values are always
-- strings, updates are synchronous, and nothing is coerced or auto-created.
-- test/test_c4_shim.lua pins each behavior, measured on a dev controller.
---------------------------------------------------------------------------

-- Accepted on hardware. The controller's error message names only four types.
-- Each maps to the code C4:GetDeviceVariables reports, measured one varType at
-- a time: NUMBER and INT share 2, and nothing observed reports 7.
local var_type_codes = {
  STRING = 1,
  INT = 2,
  NUMBER = 2,
  FLOAT = 3,
  BOOL = 4,
  LEVEL = 5,
  STATE = 6,
  TIME = 8,
  ROOM = 9,
  MEDIA = 10,
  LIST = 11,
  ULONG = 12,
  XML = 13,
  DEVICE = 14,
}

-- A variable added by name takes the first free id at or after a counter that
-- starts at 1001 in each driver load, so a load fills the gaps a delete left.
local next_variable_id = 1001

--- Name and attributes per variable id, behind C4:GetDeviceVariables. The value
--- is read from Variables at call time so a SetVariable needs no bookkeeping here.
--- @type table<integer, { name: string, type: string, readonly: string, hidden: string }>
local variable_meta = {}

-- Strings and numbers only; nil means the controller would reject the value.
local function var_value(value)
  if type(value) == "string" then
    return value
  elseif type(value) == "number" then
    return tostring(value)
  end
end

-- The id a Set or Delete reaches. Director reads a number, or a string that
-- reads as one, as an id rather than a name.
local function var_id(identifier)
  local id = tonumber(identifier)
  if id ~= nil then
    return id
  end
  for candidate, meta in pairs(variable_meta) do
    if meta.name == identifier then
      return candidate
    end
  end
end

-- Checks run in the controller's order: the value, then that varType is a
-- string, then the existing-name return, and only then whether varType names a
-- real type. An existing name returns false without ever validating varType.
function C4:AddVariable(identifier, value, varType, readOnly, hidden)
  local strValue = var_value(value)
  if strValue == nil then
    error("strValue should be a string", 2)
  end
  if type(varType) ~= "string" then
    error("strVarType should be a string", 2)
  end

  -- Added by id, a variable takes exactly that id, named after it, and leaves the counter alone.
  local id = tonumber(identifier)
  if id ~= nil and id < 1 then
    error("id must be greater than zero (unsigned)", 2)
  end
  local name = tostring(id or identifier)

  -- Already present: the controller keeps the existing value and type
  if Variables[name] ~= nil or variable_meta[id] ~= nil then
    return false
  end

  if not var_type_codes[varType] then
    error("Invalid variable type.  Valid types include: BOOL, LEVEL, NUMBER, STRING.", 2)
  end

  if id == nil then
    id = next_variable_id
    while variable_meta[id] ~= nil do
      id = id + 1
    end
    next_variable_id = id + 1
  end
  Variables[name] = strValue
  variable_meta[id] = {
    name = name,
    type = tostring(var_type_codes[varType]),
    readonly = readOnly == true and "True" or "False",
    hidden = hidden == true and "True" or "False",
  }
  return true, id
end

-- The value is checked before the name is looked up, so a bad value raises even
-- on a name that was never added.
function C4:SetVariable(identifier, value)
  local strValue = var_value(value)
  if strValue == nil then
    error("strValue should be a string", 2)
  end
  local meta = variable_meta[var_id(identifier)]

  -- Never added: silently does nothing, and does not create it
  if meta == nil then
    return
  end

  Variables[meta.name] = strValue
end

function C4:DeleteVariable(identifier)
  local id = var_id(identifier)
  if variable_meta[id] ~= nil then
    Variables[variable_meta[id].name] = nil
    variable_meta[id] = nil
  end
end

-- Undocumented. As measured on 4.3.0, it keeps the id, and returns false for a
-- missing id or a name any variable has.
local function set_variable_name(_, id, name)
  local meta = variable_meta[tonumber(id)]
  name = tostring(name)
  if meta == nil or Variables[name] ~= nil then
    return false
  elseif name == "" then
    return true -- but Director keeps the number as the name
  end
  Variables[name] = Variables[meta.name]
  Variables[meta.name] = nil
  meta.name = name
  return true
end
C4.SetVariableName = set_variable_name

--- Harness: whether C4.SetVariableName exists, as it does from OS 4.0.0 (the
--- default). Without it lib/values adds variables by name.
function ShimVariableRename(enabled)
  C4.SetVariableName = enabled and set_variable_name or nil
end

--- Harness: a driver update. Director keeps every variable and every persist write
--- has landed, and the new load's counter starts again at 1001.
function ShimUpdateDriver()
  ShimPersistLand()
  next_variable_id = 1001
end

--- Harness: a Director restart or controller boot. No driver variable survives it,
--- and every persist write has landed.
function ShimRestartDirector()
  ShimPersistLand()
  for _, meta in pairs(variable_meta) do
    Variables[meta.name] = nil
  end
  variable_meta = {}
  next_variable_id = 1001
end

--- Harness: Director's call of OnDriverLateInit. A late init wired through lib.diagnostics'
--- wrapLateInit reports an error and carries on, as a controller needs; a test fails on it
--- instead. Without lib.diagnostics loaded it just calls the late init.
--- @param ... any Passed to OnDriverLateInit.
function ShimLateInit(...)
  local diagnostics = package.loaded["lib.diagnostics"]
  if type(diagnostics) ~= "table" then
    return OnDriverLateInit(...)
  end
  local own, previous = rawget(diagnostics, "captureError"), diagnostics.captureError
  local caught
  diagnostics.captureError = function(self, message, traceback, source)
    caught = caught or string.format("%s: %s\n%s", tostring(source), tostring(message), tostring(traceback or ""))
    return previous(self, message, traceback, source)
  end
  local ok, err = pcall(OnDriverLateInit, ...)
  diagnostics.captureError = own
  if not ok then
    error(err, 0)
  end
  if caught then
    error("the late init failed: " .. caught, 2)
  end
end

-- Keyed by id as a string, with every field a string: `type` is a numeric code,
-- `readonly` and `hidden` are "True"/"False", and `description` is always empty
-- because AddVariable cannot set one. A device with no variables and a device
-- that does not exist both give an empty table, and hidden variables are
-- returned rather than filtered out.
---------------------------------------------------------------------------
-- Project temperature scale
-- The controller answers with the whole word, "CELSIUS" or "FAHRENHEIT", never
-- an initial, so a driver that never normalizes still reads as correct against
-- an initial. Celsius by default because callers idiomatically end `... or "F"`:
-- under a Fahrenheit default that yields "F" whether their normalization works
-- or not, and the test cannot tell the two apart.
---------------------------------------------------------------------------

local DEFAULT_TEMPERATURE_SCALE = "CELSIUS"
local temperature_scale = DEFAULT_TEMPERATURE_SCALE

function C4:GetTemperatureScale()
  return temperature_scale
end

--- Harness, not a controller API: C4 is userdata on a controller, so assigning
--- the scale there raises rather than taking effect. Named to be unmistakable.
function ShimSetTemperatureScale(scale)
  temperature_scale = scale
end

--- Restore the default. A scale a test leaves set carries into every later test
--- in the process, and under Fahrenheit a scale assertion can no longer fail.
function ShimResetTemperatureScale()
  temperature_scale = DEFAULT_TEMPERATURE_SCALE
end

---------------------------------------------------------------------------
-- Project properties
-- A controller answers every name with a string: a keypad LED color as "0000ff",
-- and "" for a name the project doesn't have, never nil. The shim answers "" for
-- every name but TemperatureScale, which reads the scale above. A suite that
-- needs real values, keypad LED colors among them, defines its own.
---------------------------------------------------------------------------

function C4:GetProjectProperty(name)
  if name == "TemperatureScale" then
    return temperature_scale
  end
  return ""
end

-- The project's country as a code and a name, measured on a dev controller.
function C4:GetGeoSettings()
  return "US", "United States"
end

-- Stands in for the controller's JSON codec with the vendored library.
function C4:JsonEncode(t)
  return json:encode(t)
end
function C4:JsonDecode(s)
  return json:decode(s)
end

---------------------------------------------------------------------------
-- Driver events
-- C4:AddEvent declares an event a driver can fire and Programming can bind to.
-- AddEvent declarations and the names passed to C4:FireEvent are recorded;
-- FireEventByID accepts and drops. On a controller AddEvent is unavailable
-- before OnDriverLateInit; the shim does not model that, so a test cannot lean
-- on it to prove ordering.
---------------------------------------------------------------------------

--- @type table<integer, { name: string, description: string }>
local events = {}

function C4:AddEvent(idEvent, strName, strDescription)
  -- Measured on a controller: a nil name or description raises with these
  -- messages, while a number in either position is accepted, so the rule is
  -- "not nil" rather than "string". restoreEvents() replays persisted records,
  -- where a field can go missing, and that raise lands inside OnDriverLateInit.
  if strName == nil then
    error("name should be a string", 2)
  end
  if strDescription == nil then
    error("description should be a string", 2)
  end
  events[idEvent] = { name = strName, description = strDescription }
end

function C4:DeleteEvent(idEvent)
  events[idEvent] = nil
end

function C4:FireEventByID(idEvent) end

--- @type string[]
local fired = {}

function C4:FireEvent(strEvent)
  fired[#fired + 1] = strEvent
end

--- The names passed to C4:FireEvent, in order.
--- @return string[] fired
function ShimFiredEvents()
  return fired
end

--- The events the driver has declared, keyed by event id.
--- @return table<integer, { name: string, description: string }> events
function ShimEvents()
  return events
end

--- Restore the empty registry. Declarations a test leaves behind carry into
--- every later test in the same process.
function ShimResetEvents()
  events = {}
  clear(fired)
end

---------------------------------------------------------------------------
-- Project devices
-- C4:GetDevices / GetDeviceDisplayName / GetDeviceVariables / GetProxyDevices
-- read a registry a test populates with ShimSetDevices. An id absent from it is
-- the nameless, unresolvable case: GetDeviceDisplayName returns no value (arity
-- 0, not nil), which is what the controller does and what a driver must
-- tolerate. A device whose driverFileName is roomdevice.c4i is a room: it has a
-- display name, but C4:GetDevices never lists it.
---------------------------------------------------------------------------

local ROOM_C4I_NAME = "roomdevice.c4i"

--- @type table<number, table>
local shim_devices = {}
--- The adds C4:AddDevice has not answered yet; see ShimAnswerAdds.
--- @type { file: string, room: integer, name: string|nil, callback: function|nil }[]
local shim_adds = {}

--- @param devices table<number, table> id -> { deviceName?, driverFileName?, roomId?, roomName?, protocol?, proxies?, variables?, hidden? }
function ShimSetDevices(devices)
  shim_devices = devices or {}
end

function ShimResetDevices()
  shim_devices = {}
  shim_adds = {}
end

--- Take a device out of every lookup, modeling a transient resolution failure.
function ShimSetDeviceHidden(deviceId, hidden)
  local device = shim_devices[tonumber(deviceId)]
  if device then
    device.hidden = hidden and true or nil
  end
end

-- As on 4.3.0, it lists the DeviceIds asked for, whatever their driver, and every device of a
-- driver in C4iNames: a union, not an intersection. An empty filter lists every device.
function C4:GetDevices(filter)
  filter = filter or {}
  local asked, named = {}, {}
  for deviceId in string.gmatch(filter.DeviceIds or "", "([^,]+)") do
    asked[tonumber(deviceId) or deviceId] = true
  end
  for c4iName in string.gmatch(filter.C4iNames or "", "([^,]+)") do
    named[c4iName:match("^%s*(.-)%s*$")] = true
  end
  local all = filter.DeviceIds == nil and filter.C4iNames == nil
  local devices = {}
  for deviceId, device in pairs(shim_devices) do
    if
      not device.hidden
      and device.driverFileName ~= ROOM_C4I_NAME
      and (all or asked[deviceId] or named[device.driverFileName])
    then
      devices[deviceId] = {
        driverFileName = device.driverFileName,
        deviceName = device.deviceName,
        roomId = device.roomId,
        roomName = device.roomName,
        protocol = device.protocol,
        proxies = device.proxies,
      }
    end
  end
  return devices
end

--- @return integer ... The proxies of a device in the registry, ascending, as separate values. A proxy
--- answers itself, and a device with no proxy, or one the registry lacks, answers no value. Device 0 is
--- this driver, as on 4.3.0.
function C4:GetProxyDevicesById(...)
  local argc, deviceId = select("#", ...), ...
  if argc < 1 then
    error("Not enough arguments passed (expected 1: devId)", 2)
  end
  deviceId = tonumber(deviceId)
  if deviceId == nil then
    error("devId should be a number", 2)
  end
  deviceId = deviceId == 0 and tonumber(C4:GetDeviceID()) or deviceId
  local device = shim_devices[deviceId]
  if device and device.hidden then
    return
  end
  local ids = {}
  for proxyId in pairs(device and device.proxies or {}) do
    ids[#ids + 1] = proxyId
  end
  table.sort(ids)
  if #ids > 0 then
    return unpack(ids)
  end
  if device and device.protocol then
    return deviceId
  end
  for _, other in pairs(shim_devices) do
    if other.proxies and other.proxies[deviceId] then
      return deviceId
    end
  end
end

--- This driver's proxies. Any argument is ignored, as on 4.3.0.
function C4:GetProxyDevices()
  return C4:GetProxyDevicesById(0)
end

function C4:GetDeviceDisplayName(deviceId)
  local device = shim_devices[tonumber(deviceId)]
  if device and not device.hidden and device.deviceName ~= nil then
    return device.deviceName
  end
  -- Absent or nameless: return no value, matching the controller.
end

--- @return table<integer, string>|nil devices Every device of a driver file, rooms included, as { [id] = name }.
function C4:GetDevicesByC4iName(c4iName)
  local found
  for deviceId, device in pairs(shim_devices) do
    if not device.hidden and device.driverFileName == c4iName then
      found = found or {}
      found[deviceId] = device.deviceName
    end
  end
  return found
end

-- C4:GetCapabilityById answers a proxy's static capabilities, each as driver.xml declares it: the element's text, a
-- nested element's inner XML, and "" for one driver.xml lacks. A notify's dynamic capabilities never change it.

--- @type table<string, string>
local shim_capabilities = {}

--- @param capabilities table<string, string>|nil The driver.xml capabilities C4:GetCapabilityById answers, by name.
function ShimSetCapabilities(capabilities)
  shim_capabilities = capabilities or {}
end

--- @return table<string, string>
function ShimCapabilities()
  return shim_capabilities
end

function C4:GetCapabilityById(deviceId, name)
  if deviceId == nil or name == nil then
    error("Not enough arguments passed (expected 2: devId, name)", 2)
  end
  return shim_capabilities[tostring(name)] or ""
end

-- C4:GetCapability answers nil, not "", for a capability driver.xml lacks.
function C4:GetCapability(name)
  return shim_capabilities[tostring(name)]
end

local shim_room = 1
--- The room this driver is in, for C4:RoomGetId.
function ShimSetRoom(roomId)
  shim_room = roomId
end
function C4:RoomGetId()
  return shim_room
end

-- C4:AddDevice and C4:RenameDevice, as measured on a 4.3 controller (2026-11-15). The add answers after the call
-- returns, with the new driver's id and a parsed <devices> node naming it and its proxy; the name given names both,
-- in the room given or the caller's, and the new driver's connections exist when it answers. A file the controller
-- does not have answers 0 and an <error> node, and adds nothing. Renaming a proxy renames its driver too.

--- @type table<string, true>
local shim_driver_files = {}
local shim_next_id = 9000

--- @param files string[] The driver files C4:AddDevice can add, along with any file in ShimFiles("C4Z_ROOT"). Any other
--- file counts as not on the controller.
function ShimSetDriverFiles(files)
  shim_driver_files = {}
  for _, file in ipairs(files or {}) do
    shim_driver_files[file] = true
  end
end

function C4:AddDevice(file, ...)
  local args = { ... }
  local callback = type(args[#args]) == "function" and table.remove(args) or nil
  shim_adds[#shim_adds + 1] =
    { file = file, room = tonumber(args[1]) or shim_room, name = args[2], callback = callback }
end

--- @return integer count The adds waiting for their answer.
function ShimPendingAdds()
  return #shim_adds
end

--- Harness, not a controller API: answers every add made so far, in order. An add left unanswered is one whose
--- answer never came.
function ShimAnswerAdds()
  local adds = shim_adds
  shim_adds = {}
  for _, add in ipairs(adds) do
    local id = 0
    local info = { Name = "error", Value = "Unable to load driver " .. add.file, Attributes = {}, ChildNodes = {} }
    if shim_driver_files[add.file] or ShimFiles("C4Z_ROOT")[add.file] then
      id, shim_next_id = shim_next_id, shim_next_id + 2
      local name = add.name or (add.file:gsub("%.c4z$", ""))
      shim_devices[id] =
        { deviceName = name, driverFileName = add.file, roomId = add.room, proxies = { [id + 1] = true } }
      shim_devices[id + 1] = { deviceName = name, driverFileName = "proxy.c4i", roomId = add.room }
      info = {
        Name = "devices",
        Value = "",
        Attributes = {},
        ChildNodes = {
          { Name = "protocol", Value = tostring(id), Attributes = {}, ChildNodes = {} },
          { Name = "proxy", Value = tostring(id + 1), Attributes = {}, ChildNodes = {} },
        },
      }
    end
    if add.callback then
      add.callback(id, info)
    end
  end
end

function C4:RenameDevice(deviceId, name)
  local device = shim_devices[tonumber(deviceId)]
  if not device then
    return
  end
  device.deviceName = name
  for _, other in pairs(shim_devices) do
    if other.proxies and other.proxies[tonumber(deviceId)] then
      other.deviceName = name
    end
  end
end

function C4:GetDeviceVariables(deviceId)
  local device = shim_devices[tonumber(deviceId)]
  if device and device.variables then
    return device.variables
  end
  -- The running driver's own variables, as created through C4:AddVariable.
  local variables = {}
  if tonumber(deviceId) == tonumber(C4:GetDeviceID()) then
    for id, meta in pairs(variable_meta) do
      variables[tostring(id)] = {
        name = meta.name,
        description = "",
        value = Variables[meta.name],
        type = meta.type,
        readonly = meta.readonly,
        hidden = meta.hidden,
      }
    end
  end
  return variables
end

--- A device's variable by id, as listed by C4:GetDeviceVariables. Nil when it has none by that id.
function C4:GetVariable(deviceId, variableId)
  local variable = (C4:GetDeviceVariables(deviceId) or {})[tostring(variableId)]
  return variable and variable.value or nil
end

-- The C4:Persist* SDK methods, backed by an in-memory store. The bare
-- PersistGetValue/SetValue/DeleteValue globals belong to global/lib.lua, whose
-- wrappers delegate here when C4.PersistSetValue exists; stubbing the globals
-- instead would be paved over the moment any module requires global.lib.
--
-- As on 4.3.0, a write reads back only once it lands, about 50 ms after the call. It
-- lands as the shim moves time on: at ShimFireTimers, by C4:ProcessTimers' clock, at a
-- driver update or Director restart, and at ShimPersistLand.
local persist_store = {} -- the text Director's row holds, one per key whichever flag wrote it
local persist_pending = {} -- writes not landed yet, oldest first; nil while ShimPersistLater(false)
local PERSIST_LANDS_AFTER = 0.05 -- seconds

-- Stands in for Director's cipher, a fixed XOR keystream; flipping each byte's top bit undoes itself.
local function persist_cipher(text)
  return (text:gsub(".", function(c)
    return string.char((c:byte() + 128) % 256)
  end))
end

-- As on 4.3.0: a plain read answers the row's text, so an encrypted value reads as base64, and an
-- encrypted read decrypts whatever the row holds. An absent key, or a row that decrypts to "", answers no value.
function C4:PersistGetValue(key, encrypted)
  local value = persist_store[key]
  if encrypted and type(value) == "string" then
    value = persist_cipher(C4:Base64Decode(value))
  end
  if value ~= nil and value ~= "" then
    return value
  end
end

-- As on 4.3.0: a string is cut at its first NUL and a NaN is stored as Director's text for it.
-- A plain "" deletes the key, whichever flag wrote it, and an encrypted "" is ignored.
local function persist_land(key, value, encrypted)
  if type(value) == "string" then
    value = value:match("^[^%z]*")
  elseif value ~= value then
    value = '{":number:":null}'
  end
  if value ~= "" then
    persist_store[key] = encrypted and type(value) == "string" and C4:Base64Encode(persist_cipher(value)) or value
  elseif not encrypted then
    persist_store[key] = nil
  end
end

--- Land every waiting write due by `now` on the shim's clock, oldest first.
local function persist_land_by(now)
  local waiting = persist_pending
  if not waiting then
    return
  end
  persist_pending = {}
  for _, write in ipairs(waiting) do
    if write.at + PERSIST_LANDS_AFTER <= now then
      persist_land(write.key, write.value, write.encrypted)
    else
      persist_pending[#persist_pending + 1] = write
    end
  end
end

function C4:PersistSetValue(key, value, encrypted)
  if persist_pending then
    persist_pending[#persist_pending + 1] = { key = key, value = value, encrypted = encrypted, at = clock() }
  else
    persist_land(key, value, encrypted)
  end
end

-- A delete reads back at once, and a write still waiting lands after it.
function C4:PersistDeleteValue(key)
  persist_store[key] = nil
end

--- Harness: land every write still waiting, for the time between two calls a test makes
--- into the driver.
function ShimPersistLand()
  persist_land_by(math.huge)
end

--- Harness: whether a write reads back only once it lands, as on 4.3.0 (the default),
--- or at once, for a suite that needs that. Either way it lands what waits.
function ShimPersistLater(enabled)
  ShimPersistLand()
  persist_pending = enabled and {} or nil
end

---------------------------------------------------------------------------
-- Timer handles
-- A controller returns userdata from C4:SetTimer, and global/timer.lua only
-- resolves a handle when `type(timerId) == "userdata"`, so a table handle
-- makes every CancelTimer a silent no-op under test. newproxy(true) is the
-- only way to mint userdata from Lua; LuaJIT keeps it.
---------------------------------------------------------------------------

local timer_handle_count = 0

--- @param cancel fun(): nil Invoked by handle:Cancel().
--- @return userdata handle A stand-in for the controller's C4LuaTimer.
local function new_timer_handle(cancel)
  timer_handle_count = timer_handle_count + 1
  local serial = timer_handle_count
  local handle = newproxy(true)
  local mt = getmetatable(handle)
  mt.__index = {
    Cancel = function()
      cancel()
      -- Returns nil, so global/timer.lua clears its slot on cancel
      return nil
    end,
  }
  -- Distinct per handle, like the controller's address-bearing rendering
  mt.__tostring = function()
    return string.format("C4LuaTimer (shim #%d)", serial)
  end
  return handle
end

---------------------------------------------------------------------------
-- Socket-dependent features (timers, TCP client, event loop)
-- Only available when luasocket is installed.
---------------------------------------------------------------------------

local timers = {}
local timer_id = 0

function C4:SetTimer(delay_ms, callback, repeating)
  -- As Director answers (measured on a controller): no number, or a delay under 1 ms, is refused, and
  -- global/timer.lua prints the refusal and makes no timer.
  delay_ms = tonumber(delay_ms)
  if delay_ms == nil then
    error("milliseconds should be a number", 0)
  elseif delay_ms < 1 then
    error("Invalid argument value", 0)
  end
  timer_id = timer_id + 1
  local id = timer_id

  local handle = new_timer_handle(function()
    if timers[id] then
      timers[id].cancelled = true
      timers[id] = nil
    end
  end)

  timers[id] = {
    id = id,
    delay = delay_ms / 1000,
    callback = callback,
    repeating = repeating or false,
    next_fire = clock() + (delay_ms / 1000),
    cancelled = false,
    handle = handle,
  }
  return handle
end

--- Fire whatever the clock says is due. Without luasocket there is no clock, so
--- nothing is ever due and ShimFireTimers is the only way to drive a timer.
function C4:ProcessTimers()
  if not has_socket then
    return
  end
  local now = socket.gettime()
  persist_land_by(now)
  for id, timer in pairs(timers) do
    if not timer.cancelled and now >= timer.next_fire then
      timer.callback(timer.handle, 0)
      if timer.repeating then
        timer.next_fire = now + timer.delay
      else
        timers[id] = nil
      end
    end
  end
end

--- Harness, not a controller API: fire every pending timer now regardless of its
--- delay, so a test can drive a long timeout without waiting for it. Works on
--- both branches, which is what lets a test avoid defining its own SetTimer.
--- The slot is cleared before the callback runs, so a callback that re-arms the
--- same timer is not immediately fired again. Every persist write made before it
--- lands first; one a callback makes waits for the next.
--- Given SetTimer names, it fires only those, so a test can leave an hour-long
--- window (the Support Code's, a driver's Log Mode) open.
--- @param ... string
function ShimFireTimers(...)
  ShimPersistLand()
  local only
  if select("#", ...) > 0 then
    only = {}
    for i = 1, select("#", ...) do
      local handle = (rawget(_G, "Timer") or {})[(select(i, ...))]
      if handle ~= nil then
        only[handle] = true
      end
    end
  end
  local due = {}
  for id, timer in pairs(timers) do
    if not timer.cancelled and (only == nil or only[timer.handle]) then
      due[id] = timer
    end
  end
  for id, timer in pairs(due) do
    if timers[id] then
      if timer.repeating then
        timer.next_fire = clock() + timer.delay
      else
        timers[id] = nil
      end
      timer.callback(timer.handle, 0)
    end
  end
end

if has_socket then
  --- TCP Client implementation
  local TCPClient = {}
  TCPClient.__index = TCPClient

  local active_clients = {}
  local client_id_counter = 0

  function C4:CreateTCPClient()
    client_id_counter = client_id_counter + 1
    local client = {
      id = client_id_counter,
      socket = nil,
      on_connect = nil,
      on_disconnect = nil,
      on_error = nil,
      on_read = nil,
      connected = false,
    }
    setmetatable(client, TCPClient)
    active_clients[client.id] = client
    return client
  end

  function TCPClient:OnConnect(callback)
    self.on_connect = callback
    return self
  end

  function TCPClient:OnDisconnect(callback)
    self.on_disconnect = callback
    return self
  end

  function TCPClient:OnError(callback)
    self.on_error = callback
    return self
  end

  function TCPClient:OnRead(callback)
    self.on_read = callback
    return self
  end

  function TCPClient:Connect(host, port)
    self.socket = socket.tcp()
    if not self.socket then
      if self.on_error then
        self.on_error(self, -1, "Failed to create socket")
      end
      return nil
    end

    self.socket:settimeout(5)
    local success, err = self.socket:connect(host, port)

    if not success then
      if self.on_error then
        self.on_error(self, -1, err or "Connection failed")
      end
      return nil
    end

    self.socket:settimeout(0)
    self.connected = true

    if self.on_connect then
      C4:SetTimer(10, function()
        if self.on_connect then
          self.on_connect(self)
        end
      end, false)
    end

    return self
  end

  function TCPClient:Close()
    if self.socket then
      self.socket:close()
      self.socket = nil
    end
    self.connected = false
    if self.id then
      active_clients[self.id] = nil
    end
    if self.on_disconnect then
      self.on_disconnect(self)
    end
  end

  function TCPClient:Write(data)
    if not self.socket then
      return false
    end
    local sent, err = self.socket:send(data)
    if not sent then
      if self.on_error then
        self.on_error(self, -1, err or "Write failed")
      end
      return false
    end
    return true
  end

  function TCPClient:ReadUpTo(max_bytes)
    if not self.socket then
      return
    end
    self.want_read = true
    self.max_read_bytes = max_bytes
  end

  function TCPClient:DoRead()
    if not self.socket or not self.want_read then
      return
    end
    local data, err, partial = self.socket:receive(self.max_read_bytes or 4096)
    if data and #data > 0 then
      if self.on_read then
        self.on_read(self, data)
      end
    elseif partial and #partial > 0 then
      if self.on_read then
        self.on_read(self, partial)
      end
    elseif err and err ~= "timeout" and err ~= "wantread" then
      if self.on_error then
        self.on_error(self, -1, err)
      end
      self:Close()
    end
  end

  function ShimSleep(seconds)
    socket.sleep(seconds)
  end

  function ShimProcessEventLoop()
    C4:ProcessTimers()
    for _, client in pairs(active_clients) do
      if client.DoRead then
        client:DoRead()
      end
    end
  end

  --- Run the event loop until os.exit() or signal.
  function ShimRunEventLoop()
    while true do
      ShimProcessEventLoop()
      socket.sleep(0.01)
    end
  end
else
  function C4:CreateTCPClient()
    return setmetatable({}, {
      __index = function()
        return function() end
      end,
    })
  end

  function ShimSleep() end
  function ShimProcessEventLoop() end
  function ShimRunEventLoop() end
end

-- Mirrors the controller rather than accommodating callers. Measured on a dev
-- controller: C4:SetTimer returns userdata carrying :Cancel(), C4:AddTimer
-- returns a number, and C4:KillTimer takes that number. Passing a SetTimer
-- handle raises "idTimer should be a number", so this does too: a shim that
-- accepted it would let a call that fails on hardware pass in tests.
function C4:KillTimer(idTimer)
  if type(idTimer) ~= "number" then
    error("idTimer should be a number", 2)
  end
end

---------------------------------------------------------------------------
-- Crypto (C4:Hash, C4:Encrypt, C4:Decrypt)
-- Backed by CommonCrypto (macOS) or libcrypto (Linux) via LuaJIT FFI.
-- Unavailable under plain Lua (gen-squishy); calls then return nil + error.
---------------------------------------------------------------------------

local has_ffi, ffi = pcall(require, "ffi")
local crypto_backend = nil

if has_ffi then
  if ffi.os == "OSX" then
    local ok = pcall(function()
      ffi.cdef([[
        unsigned char *CC_MD5(const void *data, uint32_t len, unsigned char *md);
        unsigned char *CC_SHA1(const void *data, uint32_t len, unsigned char *md);
        unsigned char *CC_SHA224(const void *data, uint32_t len, unsigned char *md);
        unsigned char *CC_SHA256(const void *data, uint32_t len, unsigned char *md);
        unsigned char *CC_SHA384(const void *data, uint32_t len, unsigned char *md);
        unsigned char *CC_SHA512(const void *data, uint32_t len, unsigned char *md);
        int CCCrypt(uint32_t op, uint32_t alg, uint32_t options,
                    const void *key, size_t keyLength, const void *iv,
                    const void *dataIn, size_t dataInLength,
                    void *dataOut, size_t dataOutAvailable, size_t *dataOutMoved);
      ]])
    end)
    if ok then
      local C = ffi.C
      local digests = {
        MD5 = { fn = C.CC_MD5, len = 16 },
        SHA1 = { fn = C.CC_SHA1, len = 20 },
        SHA224 = { fn = C.CC_SHA224, len = 28 },
        SHA256 = { fn = C.CC_SHA256, len = 32 },
        SHA384 = { fn = C.CC_SHA384, len = 48 },
        SHA512 = { fn = C.CC_SHA512, len = 64 },
      }
      crypto_backend = {
        hash = function(algorithm, data)
          local digest = digests[string.upper(algorithm)]
          if not digest then
            return nil, "unsupported hash: " .. tostring(algorithm)
          end
          local buf = ffi.new("unsigned char[?]", digest.len)
          digest.fn(data, #data, buf)
          return ffi.string(buf, digest.len)
        end,
        -- AES-CBC; kCCAlgorithmAES128 (0) takes 16-, 24- and 32-byte keys, and
        -- kCCOptionPKCS7Padding (1) is the padding.
        aescbc = function(encrypt, key, iv, data, padding)
          local outLen = #data + 16
          local buf = ffi.new("unsigned char[?]", outLen)
          local moved = ffi.new("size_t[1]")
          local status =
            C.CCCrypt(encrypt and 0 or 1, 0, padding and 1 or 0, key, #key, iv, data, #data, buf, outLen, moved)
          if status ~= 0 then
            return nil, "CCCrypt failed: " .. tonumber(status)
          end
          return ffi.string(buf, tonumber(moved[0]))
        end,
      }
    end
  else
    -- ffi.load("crypto") resolves "libcrypto.so", which ships in libssl-dev
    -- rather than the runtime package, so the bare name misses on a stock
    -- host (including the CI runners). Fall back to the versioned sonames,
    -- which are the ones actually installed.
    local libcrypto
    for _, soname in ipairs({ "crypto", "libcrypto.so.3", "libcrypto.so.1.1" }) do
      local loaded, handle = pcall(ffi.load, soname)
      if loaded then
        libcrypto = handle
        break
      end
    end
    if libcrypto then
      local declared = pcall(function()
        ffi.cdef([[
          unsigned char *MD5(const unsigned char *d, size_t n, unsigned char *md);
          unsigned char *SHA1(const unsigned char *d, size_t n, unsigned char *md);
          unsigned char *SHA224(const unsigned char *d, size_t n, unsigned char *md);
          unsigned char *SHA256(const unsigned char *d, size_t n, unsigned char *md);
          unsigned char *SHA384(const unsigned char *d, size_t n, unsigned char *md);
          unsigned char *SHA512(const unsigned char *d, size_t n, unsigned char *md);
          typedef struct evp_cipher_ctx_st EVP_CIPHER_CTX;
          const void *EVP_aes_128_cbc(void);
          const void *EVP_aes_192_cbc(void);
          const void *EVP_aes_256_cbc(void);
          int EVP_CIPHER_CTX_set_padding(EVP_CIPHER_CTX *ctx, int padding);
          EVP_CIPHER_CTX *EVP_CIPHER_CTX_new(void);
          void EVP_CIPHER_CTX_free(EVP_CIPHER_CTX *ctx);
          int EVP_CipherInit_ex(EVP_CIPHER_CTX *ctx, const void *cipher, void *impl,
                                const unsigned char *key, const unsigned char *iv, int enc);
          int EVP_CipherUpdate(EVP_CIPHER_CTX *ctx, unsigned char *out, int *outl,
                               const unsigned char *in, int inl);
          int EVP_CipherFinal_ex(EVP_CIPHER_CTX *ctx, unsigned char *out, int *outl);
        ]])
      end)
      if declared then
        local digests = {
          MD5 = { fn = libcrypto.MD5, len = 16 },
          SHA1 = { fn = libcrypto.SHA1, len = 20 },
          SHA224 = { fn = libcrypto.SHA224, len = 28 },
          SHA256 = { fn = libcrypto.SHA256, len = 32 },
          SHA384 = { fn = libcrypto.SHA384, len = 48 },
          SHA512 = { fn = libcrypto.SHA512, len = 64 },
        }
        crypto_backend = {
          hash = function(algorithm, data)
            local digest = digests[string.upper(algorithm)]
            if not digest then
              return nil, "unsupported hash: " .. tostring(algorithm)
            end
            local buf = ffi.new("unsigned char[?]", digest.len)
            digest.fn(data, #data, buf)
            return ffi.string(buf, digest.len)
          end,
          aescbc = function(encrypt, key, iv, data, padding)
            local ciphers = {
              [16] = libcrypto.EVP_aes_128_cbc,
              [24] = libcrypto.EVP_aes_192_cbc,
              [32] = libcrypto.EVP_aes_256_cbc,
            }
            local ctx = libcrypto.EVP_CIPHER_CTX_new()
            if ctx == nil then
              return nil, "EVP_CIPHER_CTX_new failed"
            end
            local out = ffi.new("unsigned char[?]", #data + 16)
            local outl = ffi.new("int[1]")
            local finl = ffi.new("int[1]")
            local result = nil
            if libcrypto.EVP_CipherInit_ex(ctx, ciphers[#key](), nil, key, iv, encrypt and 1 or 0) == 1 then
              libcrypto.EVP_CIPHER_CTX_set_padding(ctx, padding and 1 or 0)
              if libcrypto.EVP_CipherUpdate(ctx, out, outl, data, #data) == 1 then
                if libcrypto.EVP_CipherFinal_ex(ctx, out + outl[0], finl) == 1 then
                  result = ffi.string(out, outl[0] + finl[0])
                end
              end
            end
            libcrypto.EVP_CIPHER_CTX_free(ctx)
            if not result then
              return nil, "EVP cipher failed"
            end
            return result
          end,
        }
      end
    end
  end
end

--- Whether the FFI crypto backend resolved. False under plain Lua, and on a host
--- with no loadable CommonCrypto/libcrypto.
C4.SHIM_HAS_CRYPTO = crypto_backend ~= nil

-- C4:GetSupportedDigests() on a 4.3.0 controller. Names match in any case.
local CONTROLLER_DIGESTS = {}
for name in
  (
    "BLAKE2b512 BLAKE2s256 MD4 MD5-SHA1 MD5 MDC2 RIPEMD160 SHA1 SHA224 SHA256 SHA3-224 SHA3-256 "
    .. "SHA3-384 SHA3-512 SHA384 SHA512-224 SHA512-256 SHA512 SHAKE128 SHAKE256 SM3 whirlpool"
  ):gmatch("%S+")
do
  CONTROLLER_DIGESTS[name:upper()] = true
end

local function to_hex(s)
  return (s:gsub(".", function(c)
    return string.format("%02x", c:byte())
  end))
end

local function from_hex(s)
  if #s % 2 ~= 0 or s:find("%X") then
    return nil
  end
  return (s:gsub("..", function(b)
    return string.char(tonumber(b, 16))
  end))
end

--- C4:Hash as a 4.3.0 controller answers it: lower-case hex unless return_encoding is NONE or
--- BASE64 (any case; other values give hex), and data_encoding HEX or BASE64 decodes the data.
--- An explicit nil options argument raises there, while an omitted one does not.
function C4:Hash(...)
  local algorithm, data, options = ...
  if algorithm == "" then
    return nil, 'The value of the "digest" parameter is invalid'
  end
  if type(data) == "number" then
    data = tostring(data)
  elseif type(data) ~= "string" then
    error("data should be a string", 2)
  end
  if options == nil and select("#", ...) >= 3 then
    error("An unknown error occurred", 2)
  elseif options ~= nil and type(options) ~= "table" then
    error("options should be a table (or nil)", 2)
  end
  options = options or {}
  local dataEncoding = string.upper(options.data_encoding or "")
  if dataEncoding == "HEX" or dataEncoding == "BASE64" then
    if data == "" then
      return nil, 'Failed to decode the data: "The specified encoded data was empty"'
    end
    if dataEncoding == "HEX" then
      data = from_hex(data)
    else
      data = base64_decode_impl(data)
    end
    -- base64_decode_impl answers "" for bad input, as C4:Base64Decode does; Hash refuses it.
    if data == nil or data == "" then
      return nil, 'Failed to decode the data: "Failed to decode"'
    end
  end
  local name = string.upper(algorithm)
  if not CONTROLLER_DIGESTS[name] then
    return nil, 'Failed to compute the hash: "The digest name argument specified an unknown message digest"'
  end
  if not crypto_backend then
    return nil, "C4 shim: no crypto backend (requires LuaJIT + CommonCrypto/libcrypto)"
  end
  local raw = crypto_backend.hash(name, data)
  if not raw then
    return nil, "C4 shim: " .. algorithm .. " is a controller digest the shim does not compute"
  end
  local returnEncoding = string.upper(options.return_encoding or "")
  if returnEncoding == "NONE" then
    return raw
  elseif returnEncoding == "BASE64" then
    return base64_encode_impl(raw)
  end
  return to_hex(raw)
end

local HMAC_BLOCK_SIZES = { MD5 = 64, SHA1 = 64, SHA224 = 64, SHA256 = 64, SHA384 = 128, SHA512 = 128 }

--- C4:HMAC as a 4.3.0 controller answers it: the result and a nil error, lower-case hex unless
--- return_encoding is NONE or BASE64 (any case). An empty digest, key or data is refused before
--- key_encoding or data_encoding (HEX or BASE64) decodes it; a number key or data is its string.
function C4:HMAC(...)
  local algorithm, key, data, options = ...
  if type(key) == "number" then
    key = tostring(key)
  elseif type(key) ~= "string" then
    error("key should be a string", 2)
  end
  if type(data) == "number" then
    data = tostring(data)
  elseif type(data) ~= "string" then
    error("data should be a string", 2)
  end
  if options == nil and select("#", ...) >= 4 then
    error("An unknown error occurred", 2)
  elseif options ~= nil and type(options) ~= "table" then
    error("options should be a table (or nil)", 2)
  end
  options = options or {}
  if algorithm == "" then
    return nil, 'The value of the "digest" parameter is invalid'
  elseif key == "" then
    return nil, 'The value of the "key" parameter is invalid'
  elseif data == "" then
    return nil, 'The value of the "data" parameter is invalid'
  end
  local decoded = { key = key, data = data }
  for _, name in ipairs({ "key", "data" }) do
    local encoding = string.upper(options[name .. "_encoding"] or "")
    if encoding == "HEX" then
      decoded[name] = from_hex(decoded[name])
    elseif encoding == "BASE64" then
      decoded[name] = base64_decode_impl(decoded[name])
    end
    if decoded[name] == nil or decoded[name] == "" then
      return nil, "Failed to decode the " .. name .. ': "Failed to decode"'
    end
  end
  local name = string.upper(algorithm)
  if not CONTROLLER_DIGESTS[name] then
    return nil, 'Failed to compute the HMAC: "The digest name argument specified an unknown message digest"'
  end
  if not crypto_backend then
    return nil, "C4 shim: no crypto backend (requires LuaJIT + CommonCrypto/libcrypto)"
  end
  local blockSize = HMAC_BLOCK_SIZES[name]
  if not blockSize then
    return nil, "C4 shim: " .. algorithm .. " is a controller digest the shim does not compute"
  end
  local bit = require("bit")
  key = decoded.key
  if #key > blockSize then
    key = crypto_backend.hash(name, key)
  end
  key = key .. string.rep("\0", blockSize - #key)
  local inner, outer = {}, {}
  for i = 1, blockSize do
    inner[i] = string.char(bit.bxor(key:byte(i), 0x36))
    outer[i] = string.char(bit.bxor(key:byte(i), 0x5c))
  end
  local raw =
    crypto_backend.hash(name, table.concat(outer) .. crypto_backend.hash(name, table.concat(inner) .. decoded.data))
  local returnEncoding = string.upper(options.return_encoding or "")
  if returnEncoding == "NONE" then
    return raw, nil
  elseif returnEncoding == "BASE64" then
    return base64_encode_impl(raw), nil
  end
  return to_hex(raw), nil
end

--- Decode an Encrypt/Decrypt argument by its *_encoding option: NONE (or absent)
--- is raw bytes, BASE64 is decoded. Anything else is refused.
local function decode_arg(value, encoding)
  local e = string.upper(encoding or "NONE")
  if e == "NONE" then
    return value
  elseif e == "BASE64" then
    return base64_decode_impl(value)
  end
  return nil, "C4 shim: encoding " .. tostring(encoding) .. " is not modeled (only NONE or BASE64)"
end

--- Run C4:Encrypt / C4:Decrypt. AES-128/192/256-CBC; options carry
--- key_encoding, iv_encoding, data_encoding and return_encoding (NONE or BASE64,
--- raw when absent) and padding (PKCS7, on unless false).
---
--- A nil iv is 16 zero bytes, as on a controller (measured on OS 4.3: a nil iv
--- and an explicit zero iv encrypt identically, and match this shim byte for
--- byte; test_c4_shim.lua pins both vectors).
local function aes(encrypt, cipher, key, iv, data, options)
  if not crypto_backend then
    return nil, "C4 shim: no crypto backend"
  end
  options = type(options) == "table" and options or {}
  local bits = tonumber(string.upper(cipher or ""):match("^AES%-(%d+)%-CBC$"))
  if bits ~= 128 and bits ~= 192 and bits ~= 256 then
    return nil, "C4 shim: only AES-128-CBC, AES-192-CBC and AES-256-CBC are modeled"
  end
  local err
  key, err = decode_arg(key, options.key_encoding)
  if key == nil then
    return nil, err
  end
  if type(key) ~= "string" or #key ~= bits / 8 then
    return nil, "C4 shim: AES-" .. bits .. "-CBC takes a " .. (bits / 8) .. "-byte key"
  end
  if iv == nil then
    iv = string.rep("\0", 16)
  else
    iv, err = decode_arg(iv, options.iv_encoding)
    if iv == nil then
      return nil, err
    end
  end
  if type(iv) ~= "string" or #iv ~= 16 then
    return nil, "C4 shim: the iv must be 16 bytes"
  end
  data, err = decode_arg(data or "", options.data_encoding)
  if data == nil then
    return nil, err
  end
  local result, cipherErr = crypto_backend.aescbc(encrypt, key, iv, data, options.padding ~= false)
  if result == nil then
    return nil, cipherErr
  end
  local returnEncoding = string.upper(options.return_encoding or "NONE")
  if returnEncoding == "BASE64" then
    return base64_encode_impl(result)
  elseif returnEncoding ~= "NONE" then
    return nil, "C4 shim: return_encoding " .. tostring(options.return_encoding) .. " is not modeled"
  end
  return result
end

--- C4:Encrypt(cipher, key, iv, data, options). See aes above.
function C4:Encrypt(cipher, key, iv, data, options)
  return aes(true, cipher, key, iv, data, options)
end

--- C4:Decrypt(cipher, key, iv, data, options). See aes above.
function C4:Decrypt(cipher, key, iv, data, options)
  return aes(false, cipher, key, iv, data, options)
end

print("C4 shim layer loaded" .. (has_socket and " (with luasocket)" or " (stubs only)"))

return C4
