-- Tests what the device asks of its controller: the states it imports and the actions it calls go to the companion
-- drivers, and their answers go back to the device.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_companion_link.lua

local T = require("testlib")
require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
local deferred = require("deferred")
local ESPHomeClient = require("esphome.client")
local ESPHomeProtoSchema = require("esphome.proto_schema")
local CompanionLink = require("esphome.companion_link")

local Message = ESPHomeProtoSchema.Message

local told = {}
function C4:SendToProxy(idBinding, strCommand, tParams, strMessage)
  told[#told + 1] = { binding = idBinding, command = strCommand, params = tParams or {}, message = strMessage }
end

local rpc, messages = {}, {}
local connected = true
local client = ESPHomeClient:new()
function client:callServiceMethod(method)
  rpc[#rpc + 1] = method.method
  return deferred.new():resolve()
end
function client:sendMessage(schema, body)
  messages[#messages + 1] = { name = schema.name, body = body }
  return deferred.new():resolve()
end
function client:isConnected()
  return connected
end

--- A message from the device.
local function fromDevice(schema, message)
  client:_invokeCallback(schema.options.id, message, schema)
end

local function lastTold()
  return told[#told]
end

T.section("A connect subscribes to the device's imports and actions")
local link = CompanionLink:new(client)
link:connected()
T.eq("the companions hear of the connect", told[1].command, "DEVICE_CONNECTED")
T.eq("on the Companion Drivers connection", told[1].binding, CompanionLink.BINDING)
T.eq("as a notify", told[1].message, "NOTIFY")
T.check(
  "both subscriptions are sent",
  T.deepEqual(rpc, { "subscribe_home_assistant_states", "subscribe_homeassistant_services" }),
  T.show(rpc)
)
link.client:subscribeImports(function() end)
T.eq("and only once a connection", #rpc, 2)

T.section("An import goes to the companions")
fromDevice(Message.SubscribeHomeAssistantStateResponse, { entity_id = "media_player.room", attribute = "media_title" })
T.eq("they are told", lastTold().command, "IMPORT")
T.eq("the entity", lastTold().params.entity_id, "media_player.room")
T.eq("and the attribute", lastTold().params.attribute, "media_title")
T.eq("nothing goes to the device yet", #messages, 0)
link:received("STATE", { entity_id = "media_player.room", attribute = "media_title", state = "Want 2" })
T.eq("a companion's answer goes to the device", messages[1].name, "HomeAssistantStateResponse")
T.check(
  "for the entity and attribute it asked",
  T.deepEqual(messages[1].body, { entity_id = "media_player.room", attribute = "media_title", state = "Want 2" }),
  T.show(messages[1].body)
)
link:received("STATE", { entity_id = "media_player.room", attribute = "media_title", state = "Want 2" })
T.eq("the same state is not sent again", #messages, 1)
link:received("STATE", { entity_id = "media_player.room", attribute = "media_title", state = "" })
T.eq("an empty state is sent", messages[2].name, "HomeAssistantStateResponse")
T.eq("as no state field: the device misreads one sent empty", messages[2].body.state, nil)
T.eq("for its attribute", messages[2].body.attribute, "media_title")
fromDevice(Message.SubscribeHomeAssistantStateResponse, { entity_id = "control4.button_1" })
T.eq("an import with no attribute is the entity's own state", lastTold().params.attribute, "")
link:received("STATE", { entity_id = "control4.button_1", state = "on" })
T.eq("and its state is sent with no attribute", messages[3].body.attribute, nil)
T.eq("its value", messages[3].body.state, "on")
link:received("STATE", { entity_id = "media_player.room", attribute = "media_artist", state = "BAYNK" })
T.eq("a state the device does not import is dropped", #messages, 3)

T.section("An action goes to the companions")
link.client:subscribeActions(function() end)
fromDevice(Message.HomeassistantActionRequest, {
  service = "media_player.volume_set",
  data = { { key = "entity_id", value = "media_player.room" } },
  data_template = { { key = "volume_level", value = "{{ level }}" } },
  variables = { { key = "level", value = "0.420000" } },
})
T.eq("they are told", lastTold().command, "ACTION")
T.eq("its name", lastTold().params.action, "media_player.volume_set")
T.eq("that it is not an event", lastTold().params.is_event, "0")
local data = DeserializeSafe(lastTold().params.data)
T.eq("its data", data.entity_id, "media_player.room")
T.eq("a template filled in from its variables", data.volume_level, "0.420000")
T.eq("the variables themselves are not data", data.level, nil)
T.eq("a call that waits for no answer gets none", messages[4], nil)
fromDevice(Message.HomeassistantActionRequest, { service = "esphome.page", is_event = true, call_id = 7 })
T.eq("an event is marked", lastTold().params.is_event, "1")
T.eq("a call that waits gets an answer", messages[4].name, "HomeassistantActionResponse")
T.eq("for its call", messages[4].body.call_id, 7)
T.eq("that it went through", messages[4].body.success, true)

T.section("An action's code stays out of the log below Ultra")
local log = require("lib.logging")
local level = log:getLogLevel()
log:setLogLevel(log.LogLevel.DEBUG)
log:setLogMode("Print")
local _, _, output = T.capture(function()
  fromDevice(Message.HomeassistantActionRequest, {
    service = "alarm_control_panel.alarm_disarm",
    data = { { key = "entity_id", value = "alarm_control_panel.house" }, { key = "code", value = "4817" } },
  })
end)
T.contains("the action is logged", output, "alarm_control_panel.alarm_disarm")
T.excludes("without its code", output, "4817")
T.eq("the companions still get the code", DeserializeSafe(lastTold().params.data).code, "4817")
log:setLogLevel(log.LogLevel.ULTRA)
_, _, output = T.capture(function()
  fromDevice(Message.HomeassistantActionRequest, {
    service = "alarm_control_panel.alarm_disarm",
    data = { { key = "code", value = "4817" } },
  })
end)
T.contains("at Ultra the code prints in full", output, "4817")
log:setLogMode("")
log:setLogLevel(level)

T.section("A status refresh keeps what is imported")
told = {}
link:connected()
T.eq("the companions hear of no new connect", #told, 0)
T.eq("no subscription is sent again", #rpc, 2)
link:received("STATE", { entity_id = "media_player.room", attribute = "media_title", state = "Want 3" })
T.eq("a state for an import still goes to the device", messages[5].body.state, "Want 3")

T.section("A companion that binds or loads is told what is imported")
told = {}
link:received("REQUEST_IMPORTS", {})
T.eq("first that the device is connected", told[1].command, "DEVICE_CONNECTED")
local announced = {}
for i = 2, #told do
  announced[told[i].params.entity_id .. "/" .. told[i].params.attribute] = told[i].command
end
T.check(
  "then every import",
  T.deepEqual(announced, {
    ["control4.button_1/"] = "IMPORT",
    ["media_player.room/media_title"] = "IMPORT",
  }),
  T.show(announced)
)

T.section("A disconnect forgets the imports")
connected = false
link:disconnected()
T.eq("the companions hear of it", lastTold().command, "DEVICE_DISCONNECTED")
connected = true
local before = #messages
link:received("STATE", { entity_id = "media_player.room", attribute = "media_title", state = "Later" })
T.eq("nothing is sent for an import of the last connection", #messages, before)

T.section("An import asked once is answered once")
told = {}
link:connected()
T.eq("a connect after a disconnect tells the companions again", told[1].command, "DEVICE_CONNECTED")
fromDevice(
  Message.SubscribeHomeAssistantStateResponse,
  { entity_id = "media_player.room", attribute = "source", once = true }
)
link:received("STATE", { entity_id = "media_player.room", attribute = "source", state = "Apple Music" })
before = #messages
link:received("STATE", { entity_id = "media_player.room", attribute = "source", state = "AirPlay 2" })
T.eq("its change is not sent", #messages, before)

T.finish()
