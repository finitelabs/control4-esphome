-- A switch or cover RELAY connection, and a switch's light connection: what each tells its bound consumer, and
-- the commands it takes from it.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_relay_connections.lua

local T = require("testlib")

require("c4_shim")

-- Tests what switch and cover RELAY connections tell their bound consumers.
--
-- CLOSED/OPENED fire the bound relay driver's programming, and ESPHome re-sends
-- every state at each reconnect, so a switch tells that form only for a change.
-- A first state that matches the one stored before the load, and the state a
-- new consumer is seeded with, go silently as STATE_CLOSED/STATE_OPENED. A
-- cover's trigger relays always read open and are told so once, at bind. Each
-- switch's TRIGGER pulse has its own timer.
do
  require("lib.utils")

  local deferred = require("deferred")
  local bindings = require("lib.bindings")
  local CoverEntity = require("esphome.entities.cover")
  local SwitchEntity = require("esphome.entities.switch")

  --- Every switch command sent to the device, as { key, state }.
  local sent = {}
  local client = {
    callServiceMethod = function(_, method, body)
      if method.method == "switch_command" then
        sent[#sent + 1] = { body.key, body.state }
      end
      return deferred.new():resolve(nil)
    end,
  }

  --- Every message sent to a binding, as { binding, command }.
  local told = {}
  C4.SendToProxy = function(_, idBinding, strCommand)
    told[#told + 1] = { idBinding, strCommand }
  end

  local refreshes = 0
  function RefreshStatus()
    refreshes = refreshes + 1
  end

  --- The messages told to one binding since the last call, dropping the rest.
  local function toldTo(bindingId)
    local got = {}
    for _, message in ipairs(told) do
      if message[1] == bindingId then
        got[#got + 1] = message[2]
      end
    end
    told = {}
    return got
  end

  local switch = SwitchEntity:new(client)

  --- Discover a switch and return its entity and relay binding.
  local function newSwitch(key, name)
    local entity = { key = key, ref = tostring(key), name = name }
    switch:discovered(entity)
    return entity, bindings:getDynamicBinding(SwitchEntity.TYPE, "switch_" .. entity.ref).bindingId
  end

  T.section("A switch's first state this load")
  do
    local fresh, freshRelay = newSwitch(901, "Fresh Relay")
    switch:updated(fresh, { state = true })
    T.eq("nothing stored: told silently", toldTo(freshRelay), { "STATE_CLOSED" })

    SwitchEntity.clearNotifiedState()
    switch:updated(fresh, { state = true })
    T.eq("matches the stored state: told silently", toldTo(freshRelay), { "STATE_CLOSED" })

    SwitchEntity.clearNotifiedState()
    switch:updated(fresh, { state = false })
    T.eq("differs from the stored state: told as a change", toldTo(freshRelay), { "OPENED" })
  end

  T.section("Later states are told only when they change")
  do
    local entity, relay = newSwitch(902, "Porch Relay")
    switch:updated(entity, { state = false })
    toldTo(relay)

    switch:updated(entity, { state = false })
    T.eq("same state again (a reconnect's resend)", toldTo(relay), {})

    switch:updated(entity, { state = true })
    T.eq("on", toldTo(relay), { "CLOSED" })

    switch:updated(entity, { state = true })
    switch:updated(entity, { state = true })
    T.eq("on twice more", toldTo(relay), {})

    switch:updated(entity, { state = false })
    T.eq("off", toldTo(relay), { "OPENED" })
  end

  T.section("A new consumer is seeded silently")
  do
    local entity, relay = newSwitch(903, "Gate Relay")
    local unknown = refreshes
    OBC[relay](relay, "RELAY", true)
    T.eq("bind with nothing stored tells nothing", toldTo(relay), {})
    T.eq("bind still refreshes", refreshes, unknown + 1)

    switch:updated(entity, { state = true })
    toldTo(relay)
    OBC[relay](relay, "RELAY", true)
    T.eq("bind tells the stored state", toldTo(relay), { "STATE_CLOSED" })

    OBC[relay](relay, "RELAY", false)
    T.eq("unbind tells nothing", toldTo(relay), {})
  end

  T.section("Each switch's TRIGGER pulse ends on its own")
  do
    local a, relayA = newSwitch(904, "Pulse A")
    local b, relayB = newSwitch(905, "Pulse B")
    sent = {}
    RFP[relayA](relayA, "TRIGGER", { TIME = "500" })
    RFP[relayB](relayB, "TRIGGER", { TIME = "500" })
    T.eq("both turned on", sent, { { a.key, true }, { b.key, true } })

    sent = {}
    ShimFireTimers()
    local off = {}
    for _, command in ipairs(sent) do
      off[command[1]] = command[2]
    end
    T.eq("both turned off", off, { [a.key] = false, [b.key] = false })
  end

  T.section("A newer command ends a pending pulse, from the relay, the light or the State variable")
  do
    local entity, relay = newSwitch(906, "Pulse C")
    local light = bindings:getDynamicBinding(SwitchEntity.TYPE, "light_" .. entity.ref).bindingId
    local newer = {
      relay = function()
        RFP[relay](relay, "CLOSE", {})
      end,
      light = function()
        RFP[light](light, "ENTITY_COMMAND", { body = SerializeSafe({ state = true }) })
      end,
      variable = function()
        OVC["Pulse_C_State"]("1")
      end,
    }
    SwitchEntity:new(client):updated(entity, { state = false })
    for _, from in ipairs({ "relay", "light", "variable" }) do
      RFP[relay](relay, "TRIGGER", { TIME = "500" })
      sent = {}
      newer[from]()
      T.eq(from .. ": turned on", sent, { { entity.key, true } })
      ShimFireTimers()
      T.eq(from .. ": and left on", sent, { { entity.key, true } })
    end
  end

  T.section("A cover's trigger relays read open, told once at bind")
  do
    local cover = CoverEntity:new(client)
    local entity = { key = 950, ref = "950", name = "Garage", supports_stop = true }
    cover:discovered(entity)
    local trigger = {}
    for _, name in ipairs({ "open_cover_", "close_cover_", "stop_cover_" }) do
      trigger[#trigger + 1] = bindings:getDynamicBinding(CoverEntity.TYPE, name .. entity.ref).bindingId
    end

    told = {}
    for _, position in ipairs({ 1.0, 0.0 }) do
      cover:updated(entity, { position = position })
    end
    local updates = told
    for _, relay in ipairs(trigger) do
      told = updates
      T.eq("updates tell trigger relay " .. relay .. " nothing", toldTo(relay), {})
    end

    for _, relay in ipairs(trigger) do
      OBC[relay](relay, "RELAY", true)
      T.eq("bind tells trigger relay " .. relay .. " it is open", toldTo(relay), { "STATE_OPENED" })
    end
  end

  T.section("A cover's trigger relays bound before it is discovered, as at a controller start, are told once")
  do
    local entity = { key = 951, ref = "951", name = "Gate", supports_stop = true }
    CoverEntity:new(client):discovered(entity)
    local trigger = {}
    for i, name in ipairs({ "open_cover_", "close_cover_", "stop_cover_" }) do
      trigger[i] = bindings:getDynamicBinding(CoverEntity.TYPE, name .. entity.ref).bindingId
      C4:Bind(C4:GetDeviceID(), trigger[i], 9000 + i, 1, "RELAY")
    end

    -- A new load: Director has bound the relays already, and the cover is discovered after
    package.loaded["esphome.entities.cover"] = nil
    local Cover = require("esphome.entities.cover")
    local cover = Cover:new(client)
    told = {}
    cover:discovered(entity)
    local first = told
    for _, relay in ipairs(trigger) do
      told = first
      T.eq("trigger relay " .. relay .. " is told it is open", toldTo(relay), { "STATE_OPENED" })
    end

    told = {}
    cover:discovered(entity)
    local again = told
    for _, relay in ipairs(trigger) do
      told = again
      T.eq("a reconnect tells trigger relay " .. relay .. " nothing", toldTo(relay), {})
    end
    package.loaded["esphome.entities.cover"] = CoverEntity
  end

  T.section("A cover's trigger relay bound after it is discovered is told once at its bind, not again on a reconnect")
  do
    package.loaded["esphome.entities.cover"] = nil
    local Cover = require("esphome.entities.cover")
    local cover = Cover:new(client)
    local entity = { key = 952, ref = "952", name = "Side Gate", supports_stop = true }
    cover:discovered(entity)
    local relay = bindings:getDynamicBinding(Cover.TYPE, "open_cover_" .. entity.ref).bindingId
    told = {}
    C4:Bind(C4:GetDeviceID(), relay, 9010, 1, "RELAY")
    OBC[relay](relay, "RELAY", true)
    T.eq("its bind tells it it is open", toldTo(relay), { "STATE_OPENED" })

    cover:discovered(entity)
    T.eq("a reconnect tells it nothing", toldTo(relay), {})
    package.loaded["esphome.entities.cover"] = CoverEntity
  end
end

-- Tests the commands a switch's RELAY connection accepts from its bound consumer.
--
-- A switch command with no state reads as off on the device, so GET_STATE
-- answers from the last known state and other unknown commands never reach
-- the device.
do
  -- The notify cases above stored a state for a "Porch Relay" of their own.
  require("lib.values"):delete("Porch Relay State")
  require("lib.utils")

  local deferred = require("deferred")
  local bindings = require("lib.bindings")
  local SwitchEntity = require("esphome.entities.switch")

  --- Every switch command sent to the device, as { key, state }.
  local sent = {}
  local client = {
    callServiceMethod = function(_, method, body)
      if method.method == "switch_command" then
        sent[#sent + 1] = { body.key, body.state }
      end
      return deferred.new():resolve(nil)
    end,
  }

  --- Every message sent to a binding, as { binding, command, type }.
  local told = {}
  C4.SendToProxy = function(_, idBinding, strCommand, _tParams, strMessage)
    told[#told + 1] = { idBinding, strCommand, strMessage }
  end

  --- The device commands and binding messages since the last call.
  local function drain()
    local commands, messages = sent, told
    sent, told = {}, {}
    return commands, messages
  end

  local entity = { key = 900, ref = "900", name = "Porch Relay" }
  local switch = SwitchEntity:new(client)
  switch:discovered(entity)
  local relay = bindings:getDynamicBinding(SwitchEntity.TYPE, "switch_" .. entity.ref).bindingId

  --- Send a command to the relay connection as its consumer would.
  local function command(strCommand, tParams)
    RFP[relay](relay, strCommand, tParams or {})
  end

  T.section("GET_STATE before any state from the device")
  do
    command("GET_STATE")
    local commands, messages = drain()
    T.eq("nothing sent to the device", commands, {})
    T.eq("nothing told to the consumer", messages, {})
  end

  T.section("GET_STATE answers with the last known state")
  do
    switch:updated(entity, { state = true })
    drain()
    command("GET_STATE")
    local commands, messages = drain()
    T.eq("on: nothing sent to the device", commands, {})
    T.eq("on: told STATE_CLOSED", messages, { { relay, "STATE_CLOSED", "NOTIFY" } })

    switch:updated(entity, { state = false })
    drain()
    command("GET_STATE")
    commands, messages = drain()
    T.eq("off: nothing sent to the device", commands, {})
    T.eq("off: told STATE_OPENED", messages, { { relay, "STATE_OPENED", "NOTIFY" } })
  end

  T.section("An unknown command leaves the switch alone")
  do
    switch:updated(entity, { state = true })
    drain()
    for _, unknown in ipairs({ "GET_RELAY_STATE", "QUERY", "FOO" }) do
      command(unknown)
    end
    local commands, messages = drain()
    T.eq("nothing sent to the device", commands, {})
    T.eq("nothing told to the consumer", messages, {})
  end

  T.section("The switching commands still switch")
  do
    for _, case in ipairs({
      { "ON", true },
      { "CLOSE", true },
      { "OFF", false },
      { "OPEN", false },
    }) do
      command(case[1])
      T.eq(case[1], (drain()), { { 900, case[2] } })
    end

    switch:updated(entity, { state = true })
    drain()
    command("TOGGLE")
    T.eq("TOGGLE from on", (drain()), { { 900, false } })

    switch:updated(entity, { state = false })
    drain()
    command("TOGGLE")
    T.eq("TOGGLE from off", (drain()), { { 900, true } })

    command("TRIGGER", {})
    T.eq("TRIGGER with no time", (drain()), { { 900, true } })
  end
end

-- Tests a switch's light connection: an ESPHome Light bound to it takes the switch as a light that only turns on
-- and off, told the state the device reports and offline while the device is away.
do
  require("lib.utils")

  local deferred = require("deferred")
  local bindings = require("lib.bindings")
  local ColorMode = require("esphome.proto_schema").Enum.ColorMode
  local LightAdapter = require("esphome.light_adapter")
  local LightEntity = require("esphome.entities.light")
  local SwitchEntity = require("esphome.entities.switch")

  --- Every switch command sent to the device, as { key, device_id, state }, and what the next one fails with.
  local sent, failure = {}, nil
  local client = {
    callServiceMethod = function(_, method, body)
      if method.method == "switch_command" then
        sent[#sent + 1] = { body.key, body.device_id, body.state }
      end
      if failure then
        return deferred.new():reject(failure)
      end
      return deferred.new():resolve(nil)
    end,
  }

  local told = {}
  C4.SendToProxy = function(_, idBinding, strCommand, tParams)
    told[#told + 1] = { id = idBinding, command = strCommand, params = tParams }
  end
  local refreshed = {}
  function RefreshState(idBinding)
    refreshed[#refreshed + 1] = idBinding
  end

  SwitchEntity.clearNotifiedState()
  local entity = { key = 980, device_id = 3, ref = "980", name = "Kitchen" }
  local switch = SwitchEntity:new(client)
  switch:discovered(entity)
  local relay = bindings:getDynamicBinding(SwitchEntity.TYPE, "switch_980")
  local light = bindings:getDynamicBinding(SwitchEntity.TYPE, "light_980")

  --- What the light was told since the last call: each state's on, or the command's name.
  local function lightTold()
    local got = {}
    for _, message in ipairs(told) do
      if message.id == light.bindingId then
        if message.command == "UPDATE_STATE" then
          got[#got + 1] = DeserializeSafe(message.params.state).state
        else
          got[#got + 1] = message.command
        end
      end
    end
    told = {}
    return got
  end
  local function command(body)
    RFP[light.bindingId](light.bindingId, "ENTITY_COMMAND", { body = body })
  end

  T.section("A switch has a light connection beside its relay")
  T.eq("its relay is unchanged", { relay.displayName, relay.class }, { "Kitchen", "RELAY" })
  T.eq("its light", { light.displayName, light.class }, { "Kitchen Light", "ESPHOME_LIGHT" })
  T.eq("which provides", light.provider, true)

  T.section("A light asking before the switch has reported gets the device read")
  told, refreshed = {}, {}
  RFP[light.bindingId](light.bindingId, "REFRESH_STATE", {})
  T.eq("nothing is told", lightTold(), {})
  T.eq("the device is read", refreshed, { light.bindingId })

  T.section("The light follows the switch")
  switch:updated(entity, { state = true })
  local update = told[#told]
  local adapter = LightAdapter.new(5002)
  adapter:learn(DeserializeSafe(update.params.entity))
  local device = adapter:device()
  T.eq("as a light that doesn't dim or color", { device.dims, device.color, device.cct }, { false, false })
  T.eq("its mode", DeserializeSafe(update.params.entity).supported_color_modes, { ColorMode.COLOR_MODE_ON_OFF })
  T.eq("on", lightTold(), { true })
  switch:updated(entity, { state = false })
  T.eq("off", lightTold(), { false })
  refreshed = {}
  RFP[light.bindingId](light.bindingId, "REFRESH_STATE", {})
  T.eq("a light asking is answered", lightTold(), { false })
  T.eq("without reading the device", refreshed, {})

  T.section("The light's commands switch the switch")
  sent = {}
  command(SerializeSafe({ has_state = true, state = true }))
  command(SerializeSafe({ has_state = true, state = false }))
  T.eq("on then off, on its sub-device", sent, { { 980, 3, true }, { 980, 3, false } })
  sent = {}
  command("{")
  command(SerializeSafe({ has_brightness = true, brightness = 0.5 }))
  T.eq("one with no on or off is not sent, as the device would read it as off", sent, {})

  T.section("A command the switch doesn't follow puts the light back")
  told = {}
  command(SerializeSafe({ has_state = true, state = true }))
  T.eq("not at once", lightTold(), {})
  ShimFireTimers("ConfirmLight_980")
  T.eq("but once it has had time to answer", lightTold(), { false })
  failure = "not connected"
  command(SerializeSafe({ has_state = true, state = true }))
  T.eq("at once when it can't be sent", lightTold(), { false })
  failure = nil

  T.section("The light goes offline with the device")
  command(SerializeSafe({ has_state = true, state = true }))
  told = {}
  switch:disconnected()
  local relayTold = 0
  for _, message in ipairs(told) do
    relayTold = relayTold + (message.id == relay.bindingId and 1 or 0)
  end
  T.eq("the relay is told nothing", relayTold, 0)
  T.eq("the light is", lightTold(), { "UPDATE_DISCONNECT" })
  ShimFireTimers("ConfirmLight_980")
  T.eq("and a command still out doesn't bring it back", lightTold(), {})
  switch:disconnected(true)
  local suspended
  for _, message in ipairs(told) do
    if message.id == light.bindingId then
      suspended = message.params.suspended
    end
  end
  T.eq("a driver that dropped the connection itself says so", suspended, true)
  told = {}
  LightEntity:new(client):disconnected()
  T.eq("the device's own lights are told apart", lightTold(), {})
  switch:updated(entity, { state = false })
  T.eq("it is back with the switch's next state", lightTold(), { false })
end

T.finish()
