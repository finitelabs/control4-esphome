-- Tests the order the ESPHome driver makes its connections in, which is the order Composer lists them in for good: a
-- device's entities as the device lists them, and Bluetooth devices by name.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_connection_order.lua

local T = require("testlib")

require("lib.utils")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local F = require("c4_fixtures")
local pb = require("protobuf")
local deferred = require("deferred")
local bindings = require("lib.bindings")
local ESPHomeClient = require("esphome.client")
local ESPHomeProtoSchema = require("esphome.proto_schema")
local BluetoothProxyCapability = require("esphome.capabilities.bluetooth_proxy")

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

local made = {}
local addDynamicBinding = C4.AddDynamicBinding
function C4:AddDynamicBinding(id, kind, provider, name, ...)
  made[#made + 1] = name
  return addDynamicBinding(self, id, kind, provider, name, ...)
end

--- Run a function while pairs() gives every table with text keys in one fixed order, forwards or backwards, so nothing
--- comes out in order by chance.
--- @param backwards boolean
--- @param fn fun()
local function withPairs(backwards, fn)
  local original = pairs
  function pairs(t)
    local keys = {}
    for k in original(t) do
      if type(k) ~= "string" then
        return original(t)
      end
      keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b)
      if backwards then
        return a > b
      end
      return a < b
    end)
    local i = 0
    return function()
      i = i + 1
      if keys[i] ~= nil then
        return keys[i], t[keys[i]]
      end
    end
  end
  local ok, err = pcall(fn)
  pairs = original
  assert(ok, err)
end

--- What the device lists, in its order.
local LISTING = {
  { "ListEntitiesSwitchResponse", { key = 50, name = "Relay 1" } },
  { "ListEntitiesSwitchResponse", { key = 90, name = "Relay 2" } },
  { "ListEntitiesSwitchResponse", { key = 10, name = "Relay 3" } },
  { "ListEntitiesBinarySensorResponse", { key = 70, name = "Input 1" } },
  { "ListEntitiesBinarySensorResponse", { key = 20, name = "Input 2" } },
  { "ListEntitiesSwitchResponse", { key = 60, name = "Relay 4" } },
}
local INORDER = {
  "Relay 1",
  "Relay 1 Light",
  "Relay 2",
  "Relay 2 Light",
  "Relay 3",
  "Relay 3 Light",
  "Input 1",
  "Input 2",
  "Relay 4",
  "Relay 4 Light",
}

function ESPHomeClient:isConnected()
  return true
end
function ESPHomeClient:getDeviceInfo()
  self._deviceInfo = { name = "relay-board" }
  return deferred.new():resolve(self._deviceInfo)
end
function ESPHomeClient:subscribeStates()
  return deferred.new():resolve(nil)
end
function ESPHomeClient:callServiceMethod(method)
  if method == ESPHomeProtoSchema.RPC.APIConnection.list_entities then
    local function receive(name, body)
      local schema = ESPHomeProtoSchema.Message[name]
      self:_processPayload(schema.options.id, pb.encode(ESPHomeProtoSchema, schema, body))
    end
    for _, response in ipairs(LISTING) do
      receive(response[1], response[2])
    end
    receive("ListEntitiesDoneResponse", {})
  end
  return deferred.new():resolve(nil)
end

dofile(F.repoRoot() .. "/drivers/esphome/driver.lua")
local setTimer = SetTimer
function SetTimer(id, delay, fn, ...)
  if id == "RefreshStatus" then
    return fn()
  end
  return setTimer(id, delay, fn, ...)
end

for _, backwards in ipairs({ false, true }) do
  T.section(
    "A device's connections are made in the order it lists its entities"
      .. (backwards and ", with pairs() backwards" or "")
  )
  ShimResetDynamicBindings()
  bindings:reset()
  made = {}
  withPairs(backwards, RefreshStatus)
  T.eq("each entity's", made, INORDER)

  local byId = {}
  for _, namespace in ipairs({ "switch", "binary_sensor" }) do
    for _, binding in pairs(bindings:getDynamicBindings(namespace)) do
      byId[#byId + 1] = binding
    end
  end
  table.sort(byId, function(a, b)
    return a.bindingId < b.bindingId
  end)
  for i, binding in ipairs(byId) do
    byId[i] = binding.displayName
  end
  T.eq("and its id", byId, INORDER)

  made = {}
  withPairs(not backwards, RefreshStatus)
  T.eq("a later listing makes none again", made, {})
end

T.section("Bluetooth devices picked together are added by name, then address")
for _, backwards in ipairs({ false, true }) do
  ShimResetDynamicBindings()
  bindings:reset()
  local proxy = BluetoothProxyCapability:new(ESPHomeClient:new())
  proxy._updateStatusProperty = function() end
  local selected = {}
  for mac, name in pairs({
    ["AA:00:00:00:00:02"] = "Meter",
    ["AA:00:00:00:00:01"] = "Plug",
    ["AA:00:00:00:00:04"] = "Button",
    ["AA:00:00:00:00:03"] = "Meter",
  }) do
    selected[mac] = { mac = mac, name = name, deviceType = "SwitchBot", bindingClass = "ESPHOME_SWITCHBOT" }
  end
  made = {}
  withPairs(backwards, function()
    proxy:setDevices(selected)
  end)
  T.eq("whatever order they were kept in", made, {
    "Button [AA0000000004]",
    "Meter [AA0000000002]",
    "Meter [AA0000000003]",
    "Plug [AA0000000001]",
  })
end

T.finish()
