-- retireBinding in lib/bindings.lua: a binding removed because its device component changed type, and later added
-- back under the same namespace and key, gets its id and its links back. Runs on the shim's binding model, with
-- the peer devices' bindings seeded so the restore checks can read them.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_bindings_retire.lua

local T = require("testlib")

local persist = require("lib.persist")
local bindings = require("lib.bindings")

-- Declared by global/handlers.lua, which nothing here loads.
_G.RFP = _G.RFP or {}
_G.OBC = _G.OBC or {}

local ME = tonumber(C4:GetDeviceID())
local SENSOR, BUTTONS, OTHER = 700, 710, 720

local function fresh()
  ShimResetDynamicBindings()
  ShimSetStaticBindings({})
  persist:set("ConnectionBindings", nil)
  persist:set("RetiredBindings", nil)
  ShimSetDeviceBindings(SENSOR, {
    { id = 1, type = "CONTROL", provider = false, name = "Input 1", class = "CONTACT_SENSOR" },
    { id = 2, type = "CONTROL", provider = false, name = "Input 2", class = "CONTACT_SENSOR" },
  })
  ShimSetDeviceBindings(BUTTONS, {
    { id = 300, type = "CONTROL", provider = true, name = "Button Link", class = "BUTTON_LINK" },
  })
  ShimSetDeviceBindings(OTHER, {
    { id = 9, type = "CONTROL", provider = true, name = "Other Contact", class = "CONTACT_SENSOR" },
  })
end

local function contact(key, name)
  return bindings:getOrAddDynamicBinding("input", key, "CONTROL", true, name, "CONTACT_SENSOR").bindingId
end

local function live(bindingId)
  return ShimDynamicBindings()[bindingId] ~= nil
end

--------------------------------------------------------------------------------
T.section("an input goes switch, button, switch: its contact comes back with its id and link")
do
  fresh()
  local in1, in2 = contact("in1", "Input 1"), contact("in2", "Input 2")
  C4:Bind(ME, in1, SENSOR, 1, "CONTACT_SENSOR")
  C4:Bind(ME, in2, SENSOR, 2, "CONTACT_SENSOR")

  local ok, err = pcall(bindings.retireBinding, bindings, "input", "in1")
  T.check("retireBinding runs", ok, err)
  bindings:retireBinding("input", "in2")
  T.check("both contacts are removed", not live(in1) and not live(in2))
  T.eq("and unbound", C4:GetBoundProviderDevice(SENSOR, 1), 0)

  -- While they are buttons, new bindings must not take the held ids.
  local b1 = bindings:getOrAddDynamicBinding("button", "in1", "CONTROL", false, "Input 1 Button", "BUTTON_LINK")
  T.check("a binding added meanwhile gets another id", b1.bindingId ~= in1 and b1.bindingId ~= in2, b1.bindingId)
  bindings:deleteBinding("button", "in1")

  T.eq("Input 1 gets its id back", contact("in1", "Input 1"), in1)
  T.eq("Input 2 gets its id back", contact("in2", "Input 2"), in2)
  T.eq("Input 1 is bound again", C4:GetBoundProviderDevice(SENSOR, 1), ME)
  T.eq("Input 2 is bound again", C4:GetBoundProviderDevice(SENSOR, 2), ME)
  T.eq("the held record is gone once used", persist:get("RetiredBindings"), nil)
end

T.section("a retired consumer binding is bound to its provider again")
do
  fresh()
  local id = bindings:getOrAddDynamicBinding("button", "b1", "CONTROL", false, "Button 1", "BUTTON_LINK").bindingId
  C4:Bind(BUTTONS, 300, ME, id, "BUTTON_LINK")
  bindings:retireBinding("button", "b1")
  local again = bindings:getOrAddDynamicBinding("button", "b1", "CONTROL", false, "Button 1", "BUTTON_LINK")
  T.eq("same id", again.bindingId, id)
  T.eq("bound to the provider again", C4:GetBoundProviderDevice(ME, id), BUTTONS)
end

T.section("a peer rewired, removed or changed while retired is left alone")
do
  fresh()
  local in1, in2 = contact("in1", "Input 1"), contact("in2", "Input 2")
  C4:Bind(ME, in1, SENSOR, 1, "CONTACT_SENSOR")
  C4:Bind(ME, in2, SENSOR, 2, "CONTACT_SENSOR")
  bindings:retireBinding("input", "in1")
  bindings:retireBinding("input", "in2")

  -- The installer binds Input 1 to another device meanwhile, and Input 2 changes class.
  C4:Bind(OTHER, 9, SENSOR, 1, "CONTACT_SENSOR")
  ShimSetDeviceBindings(SENSOR, {
    { id = 1, type = "CONTROL", provider = false, name = "Input 1", class = "CONTACT_SENSOR" },
    { id = 2, type = "CONTROL", provider = false, name = "Input 2", class = "RELAY" },
  })
  contact("in1", "Input 1")
  contact("in2", "Input 2")
  T.eq("Input 1 keeps its new provider", C4:GetBoundProviderDevice(SENSOR, 1), OTHER)
  T.eq("Input 2 is not bound across classes", C4:GetBoundProviderDevice(SENSOR, 2), 0)

  bindings:retireBinding("input", "in1")
  ShimSetDeviceBindings(SENSOR, {})
  local ok, err = pcall(contact, "in1", "Input 1")
  T.check("a peer that is gone is skipped", ok, err)
end

T.section("a re-add in another shape does not reuse the id or the links")
do
  fresh()
  local in1 = contact("in1", "Input 1")
  C4:Bind(ME, in1, SENSOR, 1, "CONTACT_SENSOR")
  bindings:retireBinding("input", "in1")
  local relay = bindings:getOrAddDynamicBinding("input", "in1", "CONTROL", true, "Input 1", "RELAY")
  T.check("added", relay ~= nil and live(relay.bindingId))
  T.eq("nothing bound to it", C4:GetBoundConsumerDevices(ME, relay.bindingId), nil)
  T.eq("the held record is dropped", persist:get("RetiredBindings"), nil)
end

T.section("deleteBinding is unchanged")
do
  fresh()
  local in1 = contact("in1", "Input 1")
  C4:Bind(ME, in1, SENSOR, 1, "CONTACT_SENSOR")
  bindings:deleteBinding("input", "in1")
  T.eq("nothing is held", persist:get("RetiredBindings"), nil)
  T.eq("the freed id goes to the next binding", contact("in3", "Input 3"), in1)
  local back = contact("in1", "Input 1")
  T.check("a re-add gets a new id", back ~= in1, back)
  T.eq("and no link", C4:GetBoundProviderDevice(SENSOR, 1), 0)
end

T.section("deleteBinding, deleteAllBindings and reset forget a retired binding")
do
  fresh()
  local in1 = contact("in1", "Input 1")
  bindings:retireBinding("input", "in1")
  bindings:deleteBinding("input", "in1")
  T.eq("deleteBinding forgets it", persist:get("RetiredBindings"), nil)
  T.eq("so its id is free again", contact("in2", "Input 2"), in1)

  contact("in3", "Input 3")
  bindings:retireBinding("input", "in3")
  bindings:deleteAllBindings("input")
  T.eq("deleteAllBindings forgets it", persist:get("RetiredBindings"), nil)

  contact("in4", "Input 4")
  bindings:retireBinding("input", "in4")
  bindings:reset()
  T.eq("reset forgets it", persist:get("RetiredBindings"), nil)
end

T.section("only what a restore needs is stored")
do
  fresh()
  local in1 = contact("in1", "Input 1")
  C4:Bind(ME, in1, SENSOR, 1, "CONTACT_SENSOR")
  bindings:retireBinding("input", "in1")
  T.eq("the held record", persist:get("RetiredBindings"), {
    input = {
      in1 = {
        bindingId = in1,
        type = "CONTROL",
        provider = true,
        class = "CONTACT_SENSOR",
        connections = { { device = SENSOR, binding = 1 } },
      },
    },
  })
end

T.section("a held id is given up only when the range has no other")
do
  fresh()
  local held = contact("in1", "Input 1")
  bindings:retireBinding("input", "in1")
  local fill = {}
  for id = held + 1, 998 do
    fill["fill" .. id] =
      { key = "fill" .. id, bindingId = id, type = "CONTROL", provider = true, displayName = "Fill", class = "RELAY" }
  end
  persist:set("ConnectionBindings", { fill = fill })
  T.eq("every other id is used first", contact("last", "Last"), 999)
  T.eq("the next one takes the held id", contact("over", "Over"), held)
  T.eq("and drops its record", persist:get("RetiredBindings"), nil)
  local back = bindings:getOrAddDynamicBinding("input", "in1", "CONTROL", true, "Input 1", "CONTACT_SENSOR")
  T.eq("so the retired binding can't be added", back, nil)
end

T.finish()
