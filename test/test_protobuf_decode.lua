-- What the vendored protobuf decodes from the bytes an ESPHome device writes: NaN and infinity
-- floats, and the missing_state flag on a state with no reading yet.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_protobuf_decode.lua

local T = require("testlib")

require("c4_shim")

--- NaN and infinity must decode as such rather than as a large finite number:
--- ESPHome sends NaN for any float the device has not reported.
do
  local pb = require("protobuf")

  local function decodeFloat(...)
    return (pb.decode_float(string.char(...), 1))
  end

  local function decodeDouble(...)
    return (pb.decode_double(string.char(...), 1))
  end

  T.section("float32 (little-endian)")
  T.check("1.5 still decodes", decodeFloat(0x00, 0x00, 0xC0, 0x3F) == 1.5)
  T.check("zero still decodes", decodeFloat(0x00, 0x00, 0x00, 0x00) == 0)
  T.check("the largest finite float is still finite", decodeFloat(0xFF, 0xFF, 0x7F, 0x7F) < math.huge)
  T.check("positive infinity", decodeFloat(0x00, 0x00, 0x80, 0x7F) == math.huge)
  T.check("negative infinity", decodeFloat(0x00, 0x00, 0x80, 0xFF) == -math.huge)
  local quiet = decodeFloat(0x00, 0x00, 0xC0, 0x7F)
  T.check("a quiet NaN decodes as NaN, not 5.1e38", quiet ~= quiet)
  local signalling = decodeFloat(0x01, 0x00, 0x80, 0x7F)
  T.check("a signalling NaN pattern decodes as NaN", signalling ~= signalling)
  local _, nextPos = pb.decode_float(string.char(0x00, 0x00, 0xC0, 0x7F), 1)
  T.check("the buffer position still advances past a NaN", nextPos == 5)

  T.section("float64 (little-endian)")
  T.check("1.5 still decodes", decodeDouble(0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF8, 0x3F) == 1.5)
  T.check(
    "the largest finite double is still finite",
    decodeDouble(0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xEF, 0x7F) < math.huge
  )
  T.check("positive infinity", decodeDouble(0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF0, 0x7F) == math.huge)
  T.check("negative infinity", decodeDouble(0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF0, 0xFF) == -math.huge)
  local dquiet = decodeDouble(0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF8, 0x7F)
  T.check("a quiet NaN decodes as NaN", dquiet ~= dquiet)

  T.section("round trip")
  T.check("an ordinary float survives encode then decode", pb.decode_float(pb.encode_float(22.5), 1) == 22.5)
end

-- ESPHome 2026.9 and later set missing_state on a switch, climate or water heater state while the entity has no
-- state yet, and the ESPHome driver drops an update that carries it. The flag must decode from the bytes the
-- device writes.
do
  T.section("missing_state decodes from a state with no reading yet")
  local pb = require("protobuf")
  local ESPHomeProtoSchema = require("esphome.proto_schema")

  -- The key, field 1 as a fixed32: 0x12345678, little-endian.
  local KEY = string.char(0x0D, 0x78, 0x56, 0x34, 0x12)

  -- Each state as the device writes it with no state yet: the key, then missing_state as a varint true at the
  -- message's own field number. A false state or zero reading is left out, as protobuf leaves out defaults.
  for _, case in ipairs({
    { "SwitchStateResponse", KEY .. string.char(4 * 8, 1) },
    { "ClimateStateResponse", KEY .. string.char(0x88, 0x01, 1) }, -- field 17
    { "WaterHeaterStateResponse", KEY .. string.char(9 * 8, 1) },
  }) do
    local decoded = pb.decode(ESPHomeProtoSchema, ESPHomeProtoSchema.Message[case[1]], case[2])
    T.eq(case[1] .. " keeps its key", decoded.key, 0x12345678)
    T.eq(case[1] .. " decodes missing_state", decoded.missing_state, true)
  end
end

T.finish()
