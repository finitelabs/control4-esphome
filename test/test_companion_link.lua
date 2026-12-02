-- Tests what the device asks of its controller: the states it imports and the actions it calls go to this driver's
-- own providers and to the companion drivers, and the answers go back to the device.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_companion_link.lua

require("drivers-common-public.global.lib")
require("c4_shim")

local T = require("testlib")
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
link:addProvider(function(entityId, attribute)
  if entityId == "control4.button_1" then
    return attribute == "" and "on" or attribute == "name" and "Pendants" or nil
  end
  return nil
end)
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

T.section("An import this driver has is answered here")
fromDevice(Message.SubscribeHomeAssistantStateResponse, { entity_id = "control4.button_1", attribute = "name" })
T.eq("the device gets the state", messages[1].name, "HomeAssistantStateResponse")
T.check(
  "for the entity and attribute it asked",
  T.deepEqual(messages[1].body, { entity_id = "control4.button_1", attribute = "name", state = "Pendants" }),
  T.show(messages[1].body)
)
T.eq("and no companion is asked", lastTold().command, "DEVICE_CONNECTED")
fromDevice(Message.SubscribeHomeAssistantStateResponse, { entity_id = "control4.button_1" })
T.eq("an import with no attribute is the entity's own state, sent with no attribute", messages[2].body.attribute, nil)
T.eq("its value", messages[2].body.state, "on")

T.section("Any other import goes to the companions")
fromDevice(Message.SubscribeHomeAssistantStateResponse, { entity_id = "media_player.room", attribute = "media_title" })
T.eq("they are told", lastTold().command, "IMPORT")
T.eq("the entity", lastTold().params.entity_id, "media_player.room")
T.eq("and the attribute", lastTold().params.attribute, "media_title")
T.eq("nothing goes to the device yet", #messages, 2)
link:received("STATE", { entity_id = "media_player.room", attribute = "media_title", state = "Want 2" })
T.eq("a companion's answer goes to the device", messages[3].body.state, "Want 2")
link:received("STATE", { entity_id = "media_player.room", attribute = "media_title", state = "Want 2" })
T.eq("the same state is not sent again", #messages, 3)
link:received("STATE", { entity_id = "media_player.room", attribute = "media_title", state = "" })
T.eq("an empty state is sent", messages[4].name, "HomeAssistantStateResponse")
T.eq("as no state field: the device misreads one sent empty", messages[4].body.state, nil)
T.eq("for its attribute", messages[4].body.attribute, "media_title")
link:received("STATE", { entity_id = "media_player.room", attribute = "media_artist", state = "BAYNK" })
T.eq("a state the device does not import is dropped", #messages, 4)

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
T.eq("a call that waits for no answer gets none", messages[5], nil)
fromDevice(Message.HomeassistantActionRequest, { service = "esphome.page", is_event = true, call_id = 7 })
T.eq("an event is marked", lastTold().params.is_event, "1")
T.eq("a call that waits gets an answer", messages[5].name, "HomeassistantActionResponse")
T.eq("for its call", messages[5].body.call_id, 7)
T.eq("that it went through", messages[5].body.success, true)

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
    ["control4.button_1/name"] = "IMPORT",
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
link:connected()
fromDevice(
  Message.SubscribeHomeAssistantStateResponse,
  { entity_id = "media_player.room", attribute = "source", once = true }
)
link:received("STATE", { entity_id = "media_player.room", attribute = "source", state = "Apple Music" })
before = #messages
link:received("STATE", { entity_id = "media_player.room", attribute = "source", state = "AirPlay 2" })
T.eq("its change is not sent", #messages, before)

T.finish()
