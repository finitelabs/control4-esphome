-- esphome.entities.event: the button link an event entity publishes for each event type, and its
-- Programming events across a load and a rename.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_event_entity.lua

local T = require("testlib")

require("c4_shim")

-- Tests the button link an event entity publishes for each of its event types.
--
-- The assertion that matters is DO_PUSH then DO_CLICK and nothing else, the tap
-- test_button_link_protocol.lua holds the other senders to.
do
  require("drivers-common-public.global.lib")

  local bindings = require("lib.bindings")
  local EventEntity = require("esphome.entities.event")

  -- Captured below lib.utils' SendToProxy wrapper rather than in place of it, so
  -- the wrapper stays in the path under test.
  local sent = {}
  local messages = {}
  function C4:SendToProxy(idBinding, strCommand, _, strMessage)
    sent[#sent + 1] = tostring(idBinding) .. ":" .. tostring(strCommand)
    messages[#messages + 1] = tostring(strMessage)
  end

  local entity = { key = 42, ref = "42", name = "Touch", event_types = { "press", "long_press" } }
  local instance = EventEntity:new({})
  instance:discovered(entity)

  T.section("Discovery publishes one keypad binding per declared event type")

  local press = bindings:getDynamicBinding(EventEntity.TYPE, "event_42:press")
  local long = bindings:getDynamicBinding(EventEntity.TYPE, "event_42:long_press")

  T.eq("press binding exists", press ~= nil, true)
  T.eq("long_press binding exists", long ~= nil, true)
  T.eq("distinct binding ids", press.bindingId ~= long.bindingId, true)
  T.eq("class", press.class, "BUTTON_LINK")
  T.eq("type", press.type, "CONTROL")
  -- provider=false is what makes the connection an Input in Composer.
  T.eq("consumer side", press.provider, false)
  T.eq("display name", long.displayName, "Touch long_press")

  -- An event type stays usable from Programming as well as from a connection.
  local declared = {}
  for _, event in pairs(ShimEvents()) do
    declared[event.name] = true
  end
  T.eq("programming event for press", declared["Touch: press"], true)
  T.eq("programming event for long_press", declared["Touch: long_press"], true)

  T.section("An event sends DO_PUSH then DO_CLICK, on its own type's binding")

  sent = {}
  messages = {}
  instance:updated(entity, { event_type = "press" })
  T.eq("press", table.concat(sent, ","), press.bindingId .. ":DO_PUSH," .. press.bindingId .. ":DO_CLICK")
  T.eq("press is sent as COMMAND", table.concat(messages, ","), "COMMAND,COMMAND")

  sent = {}
  instance:updated(entity, { event_type = "long_press" })
  T.eq("long_press", table.concat(sent, ","), long.bindingId .. ":DO_PUSH," .. long.bindingId .. ":DO_CLICK")

  T.section("An undeclared event type sends nothing")

  sent = {}
  instance:updated(entity, { event_type = "triple_press" })
  T.eq("no binding, no send", table.concat(sent, ","), "")

  T.section("Discovery at a reconnect keeps the last event")

  local values = require("lib.values")
  instance:discovered(entity)
  T.eq("Last Event", values:getValue("Touch Last Event").value, "triple_press")

  instance:discovered({ key = 43, ref = "43", name = "Chime", event_types = { "ring" } })
  T.eq("an entity that sent none starts empty", values:getValue("Chime Last Event").value, "")
end

-- Tests the Programming events of an ESPHome event entity: the driver declares
-- them when it loads, and a rename or a reworded description keeps their ids so
-- programming stays attached.
--
-- ESPHome derives the key from the name, so a rename that keeps the key, such as
-- a change of capitals, reaches the driver as the same entity under a new name.
do
  -- A fresh start for the Programming events the button-link cases declared.
  ShimResetEvents()
  require("lib.events"):reset()
  require("lib.utils")

  local events = require("lib.events")
  local EventEntity = require("esphome.entities.event")

  -- Resolved against this file: make test runs from the repo root, run_test.sh from test/.
  local HERE = debug.getinfo(1, "S").source:match("^@(.*)/") or "."
  local DRIVER = HERE .. "/../drivers/esphome/driver.lua"

  -- Stubs the driver's load needs that the shim does not provide.
  Properties["Driver Status"] = ""
  function C4:GetDriverConfigInfo(section)
    return section == "minimum_os_version" and "3.3.0" or ""
  end
  function C4:GetDevicesByC4iName()
    return {}
  end
  function C4:UpdatePropertyList() end

  --- Declared events as id -> name.
  local function declared()
    local names = {}
    for id, event in pairs(ShimEvents()) do
      names[id] = event.name
    end
    return names
  end

  local instance = EventEntity:new({})
  local function discover(name)
    instance:discovered({ key = 42, ref = "42", name = name, event_types = { "press", "double_press" } })
  end

  T.section("A rename on the device renames the events in place")
  discover("Front door bell")
  T.eq("declared", declared(), { [10] = "Front door bell: press", [11] = "Front door bell: double_press" })
  discover("Front Door Bell")
  T.eq("same ids, new names", declared(), { [10] = "Front Door Bell: press", [11] = "Front Door Bell: double_press" })
  T.eq("new description", ShimEvents()[10].description, "NAME Front Door Bell press event")
  T.eq("persisted", events:getEvents().event_42.press.name, "Front Door Bell: press")

  T.section("The driver declares its events when it loads")
  ShimResetEvents()
  dofile(DRIVER)
  ShimLateInit()
  T.eq("declared before the device connects", declared(), {
    [10] = "Front Door Bell: press",
    [11] = "Front Door Bell: double_press",
  })

  T.section("An event declared before its description named the device is reworded in place")
  events:reset()
  events:getOrAddEvent("event_42", "press", "Front Door Bell: press", "Front Door Bell press event")
  local id = events:getEvents().event_42.press.eventId
  discover("Front Door Bell")
  T.eq("same id", events:getEvents().event_42.press.eventId, id)
  T.eq("declared", ShimEvents()[id].description, "NAME Front Door Bell press event")
  T.eq("persisted", events:getEvents().event_42.press.description, "NAME Front Door Bell press event")
end

T.finish()
