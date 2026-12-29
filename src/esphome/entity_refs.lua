--- Keeps an entity on the connections and events it already has when its device reports another key for it, as every
--- device does once it is updated to ESPHome 2026.12.
---
--- Connections and events are saved under their entity's `ref`, which is its key when they were made. A key lasts only as
--- long as the firmware does. What stays is the entity itself: its type, its sub-device and the name its configuration
--- gives it. So the ref each entity has is recorded for it at every connect, and an entity goes by its record. One with
--- no record, as all are the first time this runs, is looked for by its key and its name.

local log = require("lib.logging")
local persist = require("lib.persist")
local bindings = require("lib.bindings")
local events = require("lib.events")

local EntityRefs = {}

--- The ref of each entity, by entity type, then "<sub-device id>:<name>".
local PERSIST_KEY = "EntityRefs"

--- The entity's name within a connection's name, by the connection's entity type and what its key starts with. Any other
--- connection has the entity's name alone.
local NAMES = {
  ["cover:blind_"] = "^(.*) Blind$",
  ["cover:blind_tilt_"] = "^(.*) Tilt$",
  ["cover:close_cover_"] = "^Close (.*)$",
  ["cover:cover_closed_"] = "^(.*) Closed$",
  ["cover:cover_open_"] = "^(.*) Open$",
  ["cover:open_cover_"] = "^Open (.*)$",
  ["cover:stop_cover_"] = "^Stop (.*)$",
  ["switch:light_"] = "^(.*) Light$",
}

--- @param value any
--- @return table
local function asTable(value)
  return type(value) == "table" and value or {}
end

--- @param text string
--- @param suffix string
--- @return string|nil rest The text before the suffix; nil when it doesn't end in it.
local function before(text, suffix)
  return text:sub(-#suffix) == suffix and text:sub(1, -#suffix - 1) or nil
end

--- The refs one type's connections and events are saved under, by the entity's name.
--- @param entityType string
--- @return table<string, table<string, number>> byName Each ref with its highest id. A version before v20260926 saved an
--- unnamed entity under "".
function EntityRefs.savedNames(entityType)
  local byName = {}
  local function add(ref, name, id)
    if ref ~= nil and name ~= nil then
      byName[name] = byName[name] or {}
      byName[name][ref] = math.max(byName[name][ref] or 0, tonumber(id) or 0)
    end
  end
  for key, binding in pairs(asTable(bindings:getDynamicBindings(entityType))) do
    key, binding = tostring(key), asTable(binding)
    local displayName = tostring(binding.displayName or "")
    if entityType == "event" then
      local ref, eventType = key:match("^event_([%d@]+):(.*)$")
      add(ref, ref and before(displayName, " " .. eventType), binding.bindingId)
    else
      local prefix, ref = key:match("^(.-_)([%d@]+)$")
      add(ref, ref and displayName:match(NAMES[entityType .. ":" .. prefix] or "^(.*)$"), binding.bindingId)
    end
  end
  -- Versions before v20260922 gave an event entity no connection.
  for namespace, types in pairs(entityType == "event" and asTable(events:getEvents()) or {}) do
    local ref = tostring(namespace):match("^event_([%d@]+)$")
    for eventType, event in pairs(ref and asTable(types) or {}) do
      event = asTable(event)
      add(ref, before(tostring(event.name or ""), ": " .. tostring(eventType)), event.eventId)
    end
  end
  return byName
end

--- What an entity is recorded as.
--- @param entity table
--- @return string id
local function idOf(entity)
  return (entity.device_id or 0) .. ":" .. (entity.given_name or "")
end

--- The records of every type.
--- @return table<string, table<string, string>>
local function load()
  local records = {}
  for entityType, refs in pairs(asTable(persist:get(PERSIST_KEY))) do
    records[entityType] = {}
    for id, ref in pairs(asTable(refs)) do
      records[entityType][id] = type(ref) == "string" and ref or nil
    end
  end
  return records
end

--- Choose the ref of each of one type's entities.
--- @param entityType string
--- @param entities table[]
--- @param records table<string, string> The type's records.
--- @return table<table, string> refs By entity.
--- @return table<string, string> records The records to keep now.
local function chooseRefs(entityType, entities, records)
  local byName = EntityRefs.savedNames(entityType)
  local refs, taken, ids, seen, unnamed = {}, {}, {}, {}, 0
  for _, entity in ipairs(entities) do
    local id = idOf(entity)
    if not seen[id] then
      seen[id], ids[entity] = true, id
    end
    unnamed = unnamed + (IsEmpty(entity.given_name) and 1 or 0)
  end

  --- Let each entity that has no ref yet have the one `find` gives for it, unless another has it.
  --- @param find fun(entity: table): string|nil
  local function each(find)
    for _, entity in ipairs(entities) do
      local ref = refs[entity] == nil and find(entity) or nil
      if ref ~= nil and not taken[ref] then
        refs[entity], taken[ref] = ref, true
      end
    end
  end

  --- The ref that one of some names is saved under and the entity may have. Of several for one name, the one with the
  --- highest id, most likely made last and so the one in use. When another entity has one of them, the others are its too.
  --- @param entity table
  --- @param names string[]
  --- @return string|nil ref
  local function findByName(entity, names)
    for _, name in ipairs(names) do
      local found, highest, isOthers = nil, -1, false
      for ref, id in pairs(byName[name] or {}) do
        local deviceId = tonumber(ref:match("@(%d+)$")) or entity.device_id or 0
        isOthers = isOthers or taken[ref] == true
        if id > highest and deviceId == (entity.device_id or 0) then
          found, highest = ref, id
        end
      end
      if found ~= nil and not isOthers then
        return found
      end
    end
  end

  each(function(entity)
    return records[ids[entity]]
  end)
  -- Before ESPHome 2026.12 "Door" had the key that "door" has since, so a key is an entity's own only with its name.
  each(function(entity)
    for _, name in ipairs(entity.names or {}) do
      if Select(byName, name, entity.ref) then
        return entity.ref
      end
    end
  end)
  each(function(entity)
    return findByName(entity, { entity.name })
  end)
  -- Another entity having come or gone can have changed the name made up for this one.
  each(function(entity)
    return findByName(entity, entity.names or {})
  end)
  each(function(entity)
    return IsEmpty(entity.given_name) and unnamed == 1 and TableLength(byName[""]) == 1 and next(byName[""]) or nil
  end)
  each(function(entity)
    local ref = entity.ref
    while taken[ref] do
      ref = ref .. "@" .. (entity.device_id or 0)
    end
    return ref
  end)

  local kept = {}
  for id, ref in pairs(records) do
    kept[id] = not taken[ref] and ref or nil
  end
  for entity, id in pairs(ids) do
    kept[id] = refs[entity]
  end
  return refs, kept
end

--- Give each entity the ref its connections and events are saved under, and record it.
--- @param listed table[] The entities listEntities() gave, each with the `ref` its key gives it, which this changes.
function EntityRefs.keep(listed)
  local records, byType = load(), {}
  for _, entity in ipairs(listed) do
    byType[entity.entity_type] = byType[entity.entity_type] or {}
    table.insert(byType[entity.entity_type], entity)
  end
  local changed = false
  for entityType, entities in pairs(byType) do
    local last = records[entityType] or {}
    local refs, after = chooseRefs(entityType, entities, last)
    records[entityType] = after
    changed = changed or TableLength(last) ~= TableLength(after)
    for id, ref in pairs(after) do
      changed = changed or last[id] ~= ref
    end
    for entity, ref in pairs(refs) do
      if entity.ref ~= ref then
        log:debug("%s '%s' keeps the connections saved under %s", entityType, entity.name, ref)
        entity.ref = ref
      end
    end
  end
  if changed then
    persist:set(PERSIST_KEY, records)
  end
end

--- Record the ref an entity is to have from the next keep() on.
--- @param entity table
--- @param ref string
function EntityRefs.record(entity, ref)
  local records = load()
  records[entity.entity_type] = records[entity.entity_type] or {}
  records[entity.entity_type][idOf(entity)] = ref
  persist:set(PERSIST_KEY, records)
end

--- Forget every record (driver reset).
function EntityRefs.reset()
  persist:delete(PERSIST_KEY)
end

return EntityRefs
