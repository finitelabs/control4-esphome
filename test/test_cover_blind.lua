-- esphome.entities.cover: the connections an ESPHome Blind binds to, beside the cover's relays and contacts.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_cover_blind.lua

local T = require("testlib")

require("c4_shim")

-- Tests which covers get a blind connection and a tilt connection, that the relays and contacts keep their names,
-- and what the ESPHome Blind is sent and sends: states with their aspect, disconnects that reach no relay or
-- contact, and commands that go to the cover.
do
  require("lib.utils")

  local deferred = require("deferred")
  local bindings = require("lib.bindings")
  local CoverEntity = require("esphome.entities.cover")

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

  --- Every message the driver sends over a connection, { binding, command, params }.
  local told = {}
  function SendToProxy(idBinding, strCommand, tParams)
    told[#told + 1] = { binding = idBinding, command = strCommand, params = tParams or {} }
  end

  local cover = CoverEntity:new(client)

  local function binding(key)
    return bindings:getDynamicBinding(CoverEntity.TYPE, key)
  end

  local shade = {
    key = 980,
    ref = "980",
    name = "Shade",
    supports_position = true,
    supports_stop = true,
    supports_tilt = true,
  }
  local garage = { key = 981, ref = "981", name = "Garage", device_class = "garage", supports_stop = true }
  local gate = { key = 982, ref = "982", name = "Gate", device_class = "Gate" }
  local curtain = { key = 983, ref = "983", name = "Curtain", device_class = "curtain" }
  for _, entity in ipairs({ shade, garage, gate, curtain }) do
    cover:discovered(entity)
  end

  T.section("a blind cover gets a blind connection, and one with tilt a tilt connection")
  local lift, tilt = binding("blind_980"), binding("blind_tilt_980")
  T.eq("the blind connection's name", lift and lift.displayName, "Shade Blind")
  T.eq("its class", lift and lift.class, "ESPHOME_BLIND")
  T.eq("the tilt connection's name", tilt and tilt.displayName, "Shade Tilt")
  T.eq("its class", tilt and tilt.class, "ESPHOME_BLIND")
  T.eq("a curtain gets a blind connection", Select(binding("blind_983"), "displayName"), "Curtain Blind")
  T.eq("and no tilt connection without tilt", binding("blind_tilt_983"), nil)

  T.section("a garage door or gate keeps only its relays and contacts")
  T.eq("no blind connection for a garage door", binding("blind_981"), nil)
  T.eq("nor for a gate, whatever the class's case", binding("blind_982"), nil)
  T.eq("its Open relay keeps its name", Select(binding("open_cover_981"), "displayName"), "Open Garage")
  T.eq("its Closed contact keeps its name", Select(binding("cover_closed_981"), "displayName"), "Garage Closed")

  T.section("the blind's relays and contacts keep their names and classes")
  for key, want in pairs({
    open_cover_980 = { "Open Shade", "RELAY" },
    close_cover_980 = { "Close Shade", "RELAY" },
    stop_cover_980 = { "Stop Shade", "RELAY" },
    cover_open_980 = { "Shade Open", "CONTACT_SENSOR" },
    cover_closed_980 = { "Shade Closed", "CONTACT_SENSOR" },
  }) do
    local b = binding(key)
    T.eq(key, b and { b.displayName, b.class }, want)
  end

  T.section("a discovery again keeps the blind connection's id")
  local liftId = lift.bindingId
  cover:discovered(shade)
  T.eq("the same id", binding("blind_980").bindingId, liftId)

  T.section("a state reaches each blind connection with its aspect")
  told = {}
  cover:updated(shade, { position = 0.5 })
  local aspects = {}
  for _, message in ipairs(told) do
    if message.command == "UPDATE_STATE" then
      aspects[message.binding] = message.params.aspect
    end
  end
  T.eq("the lift", aspects[lift.bindingId], "lift")
  T.eq("the tilt", aspects[tilt.bindingId], "tilt")

  T.section("a cover changed to a garage door is no longer sent its state")
  told = {}
  cover:updated({ key = 980, ref = "980", name = "Shade", device_class = "garage" }, { position = 0.5 })
  local states = 0
  for _, message in ipairs(told) do
    if message.command == "UPDATE_STATE" then
      states = states + 1
    end
  end
  T.eq("no state to either blind connection", states, 0)
  told = {}
  cover:updated({ key = 980, ref = "980", name = "Shade", supports_position = true }, { position = 0.5 })
  local tiltTold = false
  for _, message in ipairs(told) do
    tiltTold = tiltTold or (message.command == "UPDATE_STATE" and message.binding == tilt.bindingId)
  end
  T.eq("nor to the tilt connection once tilt is gone", tiltTold, false)

  T.section("a disconnect reaches the blind connections only")
  told = {}
  cover:disconnected(true)
  local reached = {}
  for _, message in ipairs(told) do
    if message.command == "UPDATE_DISCONNECT" then
      reached[#reached + 1] = message.binding
    end
  end
  table.sort(reached)
  local blinds = { lift.bindingId, tilt.bindingId, binding("blind_983").bindingId }
  table.sort(blinds)
  T.eq("every blind connection and nothing else", reached, blinds)
  T.eq("marked suspended", told[1] and told[1].params.suspended, true)

  T.section("an ESPHome Blind's command goes to its cover")
  sent = {}
  RFP[lift.bindingId](lift.bindingId, "ENTITY_COMMAND", {
    body = SerializeSafe({ has_position = true, position = 0.3, key = 1 }),
  })
  T.eq("one command", #sent, 1)
  T.eq("for this cover", sent[1] and sent[1].key, 980)
  T.eq("with the position asked for", sent[1] and sent[1].position, 0.3)
end

T.finish()
