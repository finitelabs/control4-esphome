-- An ESPHome cover as a Control4 blind (lib.blind), for one aspect of it: its lift or its tilt. What the
-- aspect has, what a state from the device says of it, and the cover command for each blind command.

require("lib.utils")
local ESPHomeProtoSchema = require("esphome.proto_schema")

local CoverOperation = ESPHomeProtoSchema.Enum.CoverOperation

-- Device classes that move a door, not a blind: these keep only their relays and contacts.
local NOT_BLINDS = { door = true, garage = true, gate = true }

local MOVING = {
  [CoverOperation.COVER_OPERATION_IS_OPENING] = "opening",
  [CoverOperation.COVER_OPERATION_IS_CLOSING] = "closing",
}

--- @alias BlindAspect "lift"|"tilt"

--- What lib.blind's declare takes.
--- @class BlindFeatures
--- @field aspect BlindAspect The aspect of the cover.
--- @field position boolean Whether the cover reports the aspect's level part way.
--- @field go boolean Whether the cover takes a level for the aspect.
--- @field stop boolean Whether the cover takes a stop for the aspect.
--- @field ends boolean Whether the cover takes open and close of their own.
--- @field motion boolean|nil Whether the cover says it is opening or closing only while it moves.

--- What lib.blind's report takes, less its answer flag.
--- @class BlindState
--- @field level number|nil The level, 0 closed to 100 open; nil where the device has reported none.
--- @field moving "opening"|"closing"|"stopped" Where the cover says it is heading.

--- A command lib.blind sends its adapter.
--- @class BlindCommand
--- @field op "open"|"close"|"stop"|"go" The command.
--- @field level number|nil The level for "go", 0 closed to 100 open.
--- @field id integer The command's id.

local M = {}

M.CLASS = "ESPHOME_BLIND"

--- Whether a cover is a blind: anything but a door, garage door or gate.
--- @param entity ProtoListEntitiesCoverResponse The cover.
--- @return boolean blind True unless the cover is a door, garage door or gate.
function M.isBlind(entity)
  return not NOT_BLINDS[string.lower(entity.device_class or "")]
end

--- What an aspect of a cover has. A tilt takes no stop: ESPHome's tilt stop is newer than this API.
--- @param entity ProtoListEntitiesCoverResponse The cover.
--- @param aspect BlindAspect The aspect, lift or tilt.
--- @return BlindFeatures features What the aspect has.
function M.features(entity, aspect)
  if aspect == "tilt" then
    local tilt = toboolean(entity.supports_tilt)
    return { aspect = "tilt", position = tilt, go = tilt, stop = false, ends = false }
  end
  local position = toboolean(entity.supports_position)
  return {
    aspect = "lift",
    position = position,
    go = position,
    stop = toboolean(entity.supports_stop),
    ends = true,
    motion = true,
  }
end

--- Whether a state says the cover is moving.
--- @param state ProtoCoverStateResponse|nil The cover's state.
--- @return boolean moving True while the cover is opening or closing.
function M.isMoving(state)
  return MOVING[tointeger(Select(state, "current_operation")) or 0] ~= nil
end

--- What a state says of an aspect. A 0 is left off the wire; NaN is a level the device has not reported.
--- The cover's operation is its lift's, so a tilt is never told moving by it.
--- @param state ProtoCoverStateResponse The cover's state.
--- @param aspect BlindAspect The aspect, lift or tilt.
--- @return BlindState blindState The aspect's level and movement.
function M.state(state, aspect)
  local raw = state[aspect == "tilt" and "tilt" or "position"]
  local value = tofinite(raw == nil and 0 or raw)
  local moving = aspect == "lift" and MOVING[tointeger(state.current_operation) or 0] or "stopped"
  return { level = value and value * 100, moving = moving }
end

--- The CoverCommandRequest fields for a blind command, key and device_id left to the ESPHome driver.
--- @param command BlindCommand The blind command.
--- @param aspect BlindAspect The aspect, lift or tilt.
--- @return ProtoCoverCommandRequest|nil body Nil for a command the aspect does not take.
function M.body(command, aspect)
  local value
  if command.op == "open" then
    value = 1.0
  elseif command.op == "close" then
    value = 0.0
  elseif command.op == "go" and tonumber(command.level) then
    value = math.max(0, math.min(100, tonumber(command.level))) / 100
  elseif command.op == "stop" and aspect == "lift" then
    return { stop = true }
  else
    return nil
  end
  if aspect == "tilt" then
    return { has_tilt = true, tilt = value }
  end
  return { has_position = true, position = value }
end

return M
