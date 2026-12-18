--- What each of the device's entities needs from lib.companions: the companion driver it takes, on its own connection.
---
--- Lights, locks, climates, water heaters, fans, blinds (lift, and tilt when the cover has it) and the Yale locks
--- selected on this item get one. An entity ESPHome marks config, diagnostic or disabled by default gets none, nor
--- does a cover whose open, close or stop relay is bound, a fan with more speeds than a fan driver is built for, or
--- any other kind of entity.

local log = require("lib.logging")
local bindings = require("lib.bindings")
local companions = require("lib.companions")

local CompanionSetup = {}

--- The connection every companion takes its entity on.
local CONSUMER = 5002
--- The most speeds a fan driver is built for: esphome_fan_1_speed to esphome_fan_6_speed.
local MAX_FAN_SPEEDS = 6

--- The companion each kind of entity with one connection takes. A climate's companion goes in the room its name names.
local SIMPLE = {
  light = { file = "esphome_light.c4z", class = "ESPHOME_LIGHT" },
  lock = { file = "esphome_lock.c4z", class = "ESPHOME_LOCK" },
  climate = { file = "esphome_climate.c4z", class = "ESPHOME_CLIMATE", roomByName = true },
  water_heater = { file = "esphome_climate.c4z", class = "ESPHOME_CLIMATE" },
}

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

--- @param namespace string
--- @param key string
--- @param file string
--- @param class string
--- @param name string
--- @param room? integer
--- @return CompanionNeed|nil need Nil when the entity has no such connection.
local function needOf(namespace, key, file, class, name, room)
  local binding = bindings:getDynamicBinding(namespace, key)
  if binding == nil then
    return nil
  end
  return {
    binding = binding.bindingId,
    file = file,
    consumer = CONSUMER,
    class = class,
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

--- The needs of the entities listed, and of the Yale locks selected on this item, by name.
--- @param client ESPHomeClient
--- @param entities table<string, table> The entities as listEntities() gives them.
--- @return CompanionNeed[]
function CompanionSetup.needs(client, entities)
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
      local simple = SIMPLE[kind]
      if simple then
        local room = simple.roomByName and companions.roomNamed(name) or nil
        add(needOf(kind, kind .. "_" .. ref, simple.file, simple.class, name, room))
      elseif kind == "fan" then
        local speeds = tonumber(entity.supported_speed_count) or 0
        speeds = speeds > 0 and speeds or 1
        if speeds > MAX_FAN_SPEEDS then
          log:warn("Fan %s has %d speeds; no fan driver is built for more than %d", name, speeds, MAX_FAN_SPEEDS)
        else
          local reverse = toboolean(entity.supports_direction)
          add(
            needOf(
              "fan",
              "fan_" .. ref,
              string.format("esphome_fan_%d_speed%s.c4z", speeds, reverse and "_reverse" or ""),
              string.format("ESPHOME_FAN_%d_SPEED%s", speeds, reverse and "_REVERSE" or ""),
              name
            )
          )
        end
      elseif kind == "cover" and not relayBound(ref) then
        add(needOf("cover", "blind_" .. ref, "esphome_blind.c4z", "ESPHOME_BLIND", name))
        add(needOf("cover", "blind_tilt_" .. ref, "esphome_blind.c4z", "ESPHOME_BLIND", name .. " Tilt"))
      end
    end
  end
  for key, binding in pairs(bindings:getDynamicBindings("bluetooth_proxy") or {}) do
    if binding.class == "ESPHOME_YALE" then
      local name = (binding.displayName or ""):gsub("%s*%[[^%]]*%]$", "")
      add(needOf("bluetooth_proxy", key, "esphome_yale.c4z", "ESPHOME_YALE", name))
    end
  end
  table.sort(needs, function(a, b)
    return a.name < b.name or (a.name == b.name and a.key < b.key)
  end)
  return needs
end

--- The keys of the Yale locks selected in Select Bluetooth Devices.
--- @return table<string, boolean>
function CompanionSetup.yaleKeys()
  local keys = {}
  for key, binding in pairs(bindings:getDynamicBindings("bluetooth_proxy") or {}) do
    if binding.class == "ESPHOME_YALE" then
      keys["bluetooth_proxy:" .. key] = true
    end
  end
  return keys
end

--- The keys of every connection a companion could take that this item already has, for companions:begin.
--- @return string[]
function CompanionSetup.known()
  local known = {}
  for _, namespace in ipairs({ "light", "lock", "climate", "water_heater", "fan", "cover" }) do
    for key in pairs(bindings:getDynamicBindings(namespace) or {}) do
      key = tostring(key)
      if namespace ~= "cover" or key:sub(1, 6) == "blind_" then
        known[#known + 1] = namespace .. ":" .. key
      end
    end
  end
  for key in pairs(CompanionSetup.yaleKeys()) do
    known[#known + 1] = key
  end
  return known
end

return CompanionSetup
