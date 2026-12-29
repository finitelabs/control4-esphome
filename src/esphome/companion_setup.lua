--- What each of the device's entities needs from lib.companions: the companion driver it takes, on its own connection.
---
--- A connection's class names its companion: ESPHOME_LIGHT takes esphome_light.c4z. Each entity and each Bluetooth
--- device selected on this item whose connection has an ESPHOME_ class gets one, so a new companion driver needs
--- nothing here when its file is named after its class and its own connection is CONSUMER. An entity ESPHome marks
--- config, diagnostic or disabled by default gets none, nor does a cover whose open, close or stop relay is bound, a
--- fan with more speeds than a fan driver is built for, or a switch: its light connection is for a light it may not have.
---
--- A Navigator panel also gets the ESPHome Navigator driver, bound to the Companion Drivers connection.

local log = require("lib.logging")
local bindings = require("lib.bindings")
local companions = require("lib.companions")
local CompanionLink = require("esphome.companion_link")

local CompanionSetup = {}

--- The key of a panel's Navigator.
--- @type string
CompanionSetup.NAVIGATOR = "companion:navigator"

--- The connection a companion takes its entity on, and the classes whose companion has another.
local CONSUMER = 5002
local CONSUMERS = { ESPHOME_BTHOME = 5001, ESPHOME_GOVEE = 5001, ESPHOME_SWITCHBOT = 5001 }
--- The most speeds a fan driver is built for: esphome_fan_1_speed to esphome_fan_6_speed.
local MAX_FAN_SPEEDS = 6
--- The namespace of the selected Bluetooth devices' connections.
local BLUETOOTH = "bluetooth_proxy"
--- A cover's relays: one bound means the cover is wired as a door, so it gets no blind.
local RELAY_PREFIXES = { "open_cover_", "close_cover_", "stop_cover_" }

--- A new companion's name: the entity's, after its device's unless the entity's already starts with it.
--- @param client ESPHomeClient
--- @param entity table<string, any>
--- @return string
local function nameOf(client, entity)
  local device = client:getDeviceName(entity.device_id)
  local name = entity.name or ""
  if IsEmpty(device) or name:sub(1, #device) == device then
    return name
  end
  return device .. " " .. name
end

--- Whether a connection is one a companion takes.
--- @param binding Binding|nil
--- @return boolean
local function takesCompanion(binding)
  return binding ~= nil and binding.provider == true and (binding.class or ""):find("^ESPHOME_") ~= nil
end

--- @param namespace string
--- @param key string
--- @param name string
--- @param room? integer
--- @return CompanionNeed|nil need Nil when there is no such connection, or no companion takes it.
local function needOf(namespace, key, name, room)
  local binding = bindings:getDynamicBinding(namespace, key)
  if not takesCompanion(binding) then
    return nil
  end
  --- @cast binding -nil
  local speeds = tonumber(binding.class:match("^ESPHOME_FAN_(%d+)_SPEED"))
  if speeds and speeds > MAX_FAN_SPEEDS then
    log:warn("Fan %s has %d speeds; no fan driver is built for more than %d", name, speeds, MAX_FAN_SPEEDS)
    return nil
  end
  return {
    binding = binding.bindingId,
    file = binding.class:lower() .. ".c4z",
    consumer = CONSUMERS[binding.class] or CONSUMER,
    class = binding.class,
    name = name,
    room = room,
    key = namespace .. ":" .. key,
  }
end

--- @param entity table<string, any>
--- @return boolean
local function shown(entity)
  return (tonumber(entity.entity_category) or 0) == 0 and not toboolean(entity.disabled_by_default)
end

--- @param ref string
--- @return boolean
local function relayBound(ref)
  for _, prefix in ipairs(RELAY_PREFIXES) do
    local binding = bindings:getDynamicBinding("cover", prefix .. ref)
    if binding and not IsEmpty(C4:GetBoundConsumerDevices(C4:GetDeviceID(), binding.bindingId)) then
      return true
    end
  end
  return false
end

--- The needs of the entities listed, and of the Bluetooth devices selected on this item, by name. A climate's companion
--- goes in the room its name names.
--- @param client ESPHomeClient
--- @param entities table<string, table> The entities as listEntities() gives them.
--- @param navigator? boolean Whether the device is a Navigator panel.
--- @return CompanionNeed[]
function CompanionSetup.needs(client, entities, navigator)
  local needs = {}
  local function add(need)
    if need then
      needs[#needs + 1] = need
    end
  end
  for _, entity in pairs(entities or {}) do
    local kind, ref = entity.entity_type, entity.ref
    if shown(entity) and ref ~= nil then
      local name = nameOf(client, entity)
      if kind ~= "cover" then
        add(needOf(kind, kind .. "_" .. ref, name, kind == "climate" and companions.roomNamed(name) or nil))
      elseif not relayBound(ref) then
        add(needOf(kind, "blind_" .. ref, name))
        add(needOf(kind, "blind_tilt_" .. ref, name .. " Tilt"))
      end
    end
  end
  for key, binding in pairs(bindings:getDynamicBindings(BLUETOOTH)) do
    -- Its connection's name ends in its address.
    add(needOf(BLUETOOTH, key, ((binding.displayName or ""):gsub("%s*%[[^%]]*%]$", ""))))
  end
  if navigator then
    add({
      binding = CompanionLink.BINDING,
      file = "esphome_navigator.c4z",
      consumer = 5001,
      class = "ESPHOME_COMPANION",
      name = nameOf(client, { name = "Navigator" }),
      key = CompanionSetup.NAVIGATOR,
    })
  end
  table.sort(needs, function(a, b)
    return a.name < b.name or (a.name == b.name and a.key < b.key)
  end)
  return needs
end

--- The keys of the Bluetooth devices selected in Select Bluetooth Devices that take a companion.
--- @return table<string, boolean>
function CompanionSetup.bluetoothKeys()
  local keys = {}
  for key, binding in pairs(bindings:getDynamicBindings(BLUETOOTH)) do
    if takesCompanion(binding) then
      keys[BLUETOOTH .. ":" .. key] = true
    end
  end
  return keys
end

--- The keys of every connection a companion could take that this item already has, for companions:begin.
--- @return string[]
function CompanionSetup.known()
  local known = {}
  for namespace, named in pairs(bindings:getBindings()) do
    for key, binding in pairs(named) do
      if takesCompanion(binding) then
        known[#known + 1] = namespace .. ":" .. tostring(key)
      end
      -- Versions before the ESPHome Blind driver gave a cover its contacts and relays but no blind connection.
      local cover = namespace == "cover" and tostring(key):match("^cover_closed_(.+)$")
      if cover then
        known[#known + 1] = "cover:blind_" .. cover
        known[#known + 1] = "cover:blind_tilt_" .. cover
      end
    end
  end
  return known
end

return CompanionSetup
