-- esphome.entities.cover: its state from the position, a non-finite position, and a cover without
-- position support.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_cover.lua

local T = require("testlib")

require("c4_shim")

-- A cover reporting a non-finite position must read as closed, not open.
--
-- ESPHome sends NaN for a position the device has not reported, and protobuf
-- v0.6.9 decodes it as a real NaN. `tonumber(x) or 0` does not fall back for a
-- NaN, `nan * 100` is NaN, and `tointeger` then yields nil, so the
-- `position == 0` test failed and the else branch reported the cover open.
--
-- Each case uses its own entity: the state is persisted per entity name, and a
-- shared name would let one case read another's value.
do
  require("lib.utils")

  local values = require("lib.values")
  local ESPHomeProtoSchema = require("esphome.proto_schema")

  local CoverEntity = require("esphome.entities.cover")

  local NAN = 0 / 0
  local IDLE = ESPHomeProtoSchema.Enum.CoverOperation.COVER_OPERATION_IDLE

  -- Resolved from this file rather than the working directory: make test runs from
  -- the driver root, test/run_test.sh does not.
  local root = (debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "./") .. ".."

  local function readFile(path)
    local fh = io.open(path, "r")
    if not fh then
      return nil
    end
    local body = fh:read("*a")
    fh:close()
    return body
  end

  local nextKey = 7300

  --- Drive `updated` on one cover and return the state string it published.
  --- @param item table The CoverEntity (real or mutant).
  --- @param position any The reported position.
  --- @return string|nil stateString
  local function stateFor(item, position)
    nextKey = nextKey + 1
    local entity = {
      key = nextKey,
      ref = tostring(nextKey),
      name = "Garage Door " .. nextKey,
      supports_position = true,
    }
    item:updated(entity, {
      key = entity.key,
      position = position,
      current_operation = IDLE,
    })
    return Select(values:getValue(entity.name .. " State"), "value")
  end

  local cover = CoverEntity:new({})

  --------------------------------------------------------------------------------
  T.section("a non-finite position reads as closed")
  --------------------------------------------------------------------------------

  T.eq("NaN", stateFor(cover, NAN), "closed")
  T.eq("positive infinity", stateFor(cover, math.huge), "closed")
  T.eq("negative infinity", stateFor(cover, -math.huge), "closed")

  --------------------------------------------------------------------------------
  T.section("a finite position still decides open versus closed")
  --------------------------------------------------------------------------------

  -- Without these the fix could read every position as closed and still pass above.
  T.eq("fully closed", stateFor(cover, 0), "closed")
  T.eq("half open", stateFor(cover, 0.5), "open")
  T.eq("fully open", stateFor(cover, 1.0), "open")
  T.eq("a hair off closed", stateFor(cover, 0.01), "open")
  T.eq("an absent position", stateFor(cover, nil), "closed")

  --------------------------------------------------------------------------------
  T.section("reverting the fix puts the NaN case back")
  --------------------------------------------------------------------------------

  -- Reverts `tofinite` to the `tonumber` the fix replaced and runs the resulting
  -- module, so the NaN assertions above are shown to fail against the pre-fix
  -- source rather than passing for some unrelated reason.
  local src = readFile(root .. "/src/esphome/entities/cover.lua")
  T.check("the cover source was read", src ~= nil, "missing")

  local mutatedSrc, swaps = src:gsub("tofinite%(state%.position%)", "tonumber(state.position)")
  T.eq("the revert replaced exactly one call", swaps, 1)

  local chunk, loadErr = loadstring(mutatedSrc, "cover_reverted")
  T.check("the reverted source compiles", chunk ~= nil, loadErr)

  local revertedCover = chunk():new({})
  T.eq("the reverted source reports a NaN position as open", stateFor(revertedCover, NAN), "open")
  T.eq("and still agrees on a finite position", stateFor(revertedCover, 0.5), "open")
  T.eq("and on a closed one", stateFor(revertedCover, 0), "closed")
end

-- Tests a cover without position support against what ESPHome sends and takes: its state comes as a position,
-- 1 open and 0 closed, which a message leaves out when it is 0, and Open and Close go to it as positions 1 and 0.
do
  require("lib.utils")

  local deferred = require("deferred")
  local bindings = require("lib.bindings")
  local values = require("lib.values")
  local CoverEntity = require("esphome.entities.cover")
  local ESPHomeProtoSchema = require("esphome.proto_schema")

  local Operation = ESPHomeProtoSchema.Enum.CoverOperation

  --- Every cover command sent to the device.
  local sent = {}
  local client = {
    callServiceMethod = function(_, method, body)
      if method.method == "cover_command" then
        sent[#sent + 1] = body
      end
      return deferred.new():resolve(nil)
    end,
  }

  C4.SendToProxy = function() end

  local cover = CoverEntity:new(client)
  local entity = { key = 970, ref = "970", name = "Door", supports_position = false, supports_stop = true }
  cover:discovered(entity)

  --- The cover's State, Open and Closed variables after `state` arrives.
  --- @param state table<string, any>
  --- @return string[]
  local function readAfter(state)
    cover:updated(entity, state)
    return {
      Select(values:getValue("Door State"), "value"),
      Select(values:getValue("Door Open"), "value"),
      Select(values:getValue("Door Closed"), "value"),
    }
  end

  T.section("its state comes from the position")
  T.eq("position 1 reads open", readAfter({ position = 1.0 }), { "open", "CLOSED", "OPENED" })
  T.eq("no position reads closed", readAfter({}), { "closed", "OPENED", "CLOSED" })
  T.eq("position 0 reads closed", readAfter({ position = 0.0 }), { "closed", "OPENED", "CLOSED" })
  T.eq(
    "an opening cover reads opening, neither open nor closed",
    readAfter({ position = 0.0, current_operation = Operation.COVER_OPERATION_IS_OPENING }),
    { "opening", "OPENED", "OPENED" }
  )
  T.eq(
    "and a closing one closing",
    readAfter({ position = 1.0, current_operation = Operation.COVER_OPERATION_IS_CLOSING }),
    { "closing", "OPENED", "OPENED" }
  )

  T.section("Open, Close and Stop go to it as positions 1 and 0 and a stop")
  local function relay(name)
    return bindings:getDynamicBinding(CoverEntity.TYPE, name .. entity.ref).bindingId
  end
  for _, case in ipairs({
    { "open_cover_", { has_position = true, position = 1.0 } },
    { "close_cover_", { has_position = true, position = 0.0 } },
    { "stop_cover_", { has_position = false, stop = true } },
  }) do
    sent = {}
    local binding = relay(case[1])
    RFP[binding](binding, "TRIGGER", {})
    T.eq(case[1] .. " sends one command", #sent, 1)
    for field, want in pairs(case[2]) do
      T.eq(case[1] .. " " .. field, sent[1] and sent[1][field], want)
    end
    T.eq(case[1] .. " carries no legacy command", sent[1] and sent[1].has_legacy_command, nil)
  end
end

T.finish()
