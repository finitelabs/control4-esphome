-- lib/bindings.lua: a stored binding with no name, the static driver.xml connections beside the dynamic ones,
-- retiring a binding and giving it back, and the rename path.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_bindings.lua

local T = require("testlib")

require("c4_shim")

-- A stored binding with no name in lib/bindings.lua. Older esphome builds saved
-- one for an unnamed entity, and C4:AddDynamicBinding raises on a nil name, so
-- every restoreBindings() stopped there: the bindings after it were not added and
-- the sweep of unknown ones never ran.
do
  local persist = require("lib.persist")
  local bindings = require("lib.bindings")

  -- Declared by global/handlers.lua, which nothing here loads.
  _G.RFP = _G.RFP or {}
  _G.OBC = _G.OBC or {}

  local ME = C4:GetDeviceID()

  local function liveName(bindingId)
    for _, record in ipairs(C4:GetBindingsByDevice(ME).bindings or {}) do
      if record.bindingid == bindingId then
        return record.name
      end
    end
  end

  --------------------------------------------------------------------------------
  T.section("restoring a stored binding with no name")
  do
    ShimResetDynamicBindings()
    ShimSetStaticBindings({})
    persist:set("ConnectionBindings", {
      switch = {
        kitchen = {
          key = "kitchen",
          bindingId = 5012,
          type = "PROXY",
          provider = true,
          displayName = "Kitchen",
          class = "RELAY",
        },
        -- As the esphome build saved it: every field but the name.
        unnamed = { key = "unnamed", bindingId = 5013, type = "PROXY", provider = true, class = "RELAY" },
        porch = {
          key = "porch",
          bindingId = 5014,
          type = "PROXY",
          provider = true,
          displayName = "Porch",
          class = "RELAY",
        },
      },
    })

    local ok, err = pcall(bindings.restoreBindings, bindings)
    T.check("restore does not raise", ok, err)
    T.eq("every named binding is added", { liveName(5012), liveName(5014) }, { "Kitchen", "Porch" })

    local named = bindings:getOrAddDynamicBinding("switch", "unnamed", "PROXY", true, "Hall", "RELAY")
    T.eq("the driver naming it adds it at its id", { named and named.bindingId, liveName(5013) }, { 5013, "Hall" })
  end
end

-- Static driver.xml connections share the dynamic-binding id space with the ones
-- lib/bindings.lua hands out, and are not in its store, so restoreBindings()'s
-- managed-range sweep has to read them out of GetDriverConfigInfo("connections")
-- to leave them alone.
do
  local bindings = require("lib.bindings")

  -- Declared by global/handlers.lua, which nothing here loads.
  _G.RFP = _G.RFP or {}
  _G.OBC = _G.OBC or {}

  local ME = C4:GetDeviceID()

  -- 5012 is PROXY_BINDING_START and 300 is inside CONTROL 10-999. The digit in
  -- "Button Link 12" is what an unscoped scrape of the block reads as an id.
  local STATIC_CONNECTIONS = {
    { id = 5001, type = "PROXY", provider = true, name = "Thermostat", class = "THERMOSTAT" },
    { id = 5012, type = "PROXY", provider = true, name = "Humidity", class = "HUMIDITY" },
    { id = 300, type = "CONTROL", provider = false, name = "Button Link 12", class = "BUTTON_LINK" },
  }

  local function liveBinding(bindingId)
    for _, record in ipairs(C4:GetBindingsByDevice(ME).bindings or {}) do
      if record.bindingid == bindingId then
        return record
      end
    end
  end

  --------------------------------------------------------------------------------
  T.section("restoring over a driver that declares static connections")
  do
    bindings:reset()
    ShimResetDynamicBindings()
    ShimSetStaticBindings(STATIC_CONNECTIONS)

    local stored = bindings:getOrAddDynamicBinding("ns", "relay", "CONTROL", true, "Relay", "RELAY")
    -- Added outside the lib, so they are live but not in its store.
    C4:AddDynamicBinding(12, "CONTROL", true, "Stale", "RELAY")
    C4:AddDynamicBinding(20, "CONTROL", true, "Stale", "RELAY")
    C4:AddDynamicBinding(5500, "PROXY", true, "Stale", "HUMIDITY")

    bindings:restoreBindings()

    T.truthy("the stored binding is restored", liveBinding(stored.bindingId))
    T.truthy("a static connection at the proxy range start survives", liveBinding(5012))
    T.truthy("a static connection inside the control range survives", liveBinding(300))
    T.truthy("a static connection below the proxy range survives", liveBinding(5001))
    T.falsy("an unknown binding inside the proxy range is removed", liveBinding(5500))
    T.falsy("an unknown binding inside the control range is removed", liveBinding(20))
    T.falsy("a digit inside a connection name is not read as a connection id", liveBinding(12))
  end

  --------------------------------------------------------------------------------
  T.section("restoring over a driver that declares none")
  do
    bindings:reset()
    ShimResetDynamicBindings()
    ShimSetStaticBindings({})

    C4:AddDynamicBinding(300, "CONTROL", false, "Button Link 12", "BUTTON_LINK")
    bindings:restoreBindings()

    T.falsy("the id kept above is swept once it is undeclared", liveBinding(300))
  end
end

-- retireBinding in lib/bindings.lua: a binding removed because its device component changed type, and later added
-- back under the same namespace and key, gets its id and its links back. Runs on the shim's binding model, with
-- the peer devices' bindings seeded so the restore checks can read them.
do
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
end

-- Rename path in lib/bindings.lua: getOrAddDynamicBinding re-adds a binding when its
-- name/provider/class/type changes, and must preserve the installer's wiring across a
-- name-only remove/add.
do
  T.section("a rename re-adds the binding and keeps its wiring")
  local persist = require("lib.persist")
  local store = {}
  persist.get = function(_, k, d)
    local v = store[k]
    if v == nil then
      return d
    end
    return v
  end
  persist.set = function(_, k, v)
    store[k] = v
  end
  persist.delete = function(_, k)
    store[k] = nil
  end

  local log = require("lib.logging")
  for _, m in ipairs({ "trace", "debug", "info", "warn", "error" }) do
    if type(log[m]) == "function" then
      log[m] = function() end
    end
  end

  local bindings = require("lib.bindings")

  -- The shim's own binding model, kept for the last section, which needs real connections.
  local shim = {
    GetDeviceBindings = GetDeviceBindings,
    AddDynamicBinding = C4.AddDynamicBinding,
    RemoveDynamicBinding = C4.RemoveDynamicBinding,
    GetBoundConsumerDevices = C4.GetBoundConsumerDevices,
    Bind = C4.Bind,
  }

  _G.RFP = _G.RFP or {}
  _G.OBC = _G.OBC or {}

  local addCalls, removeCalls, bindCalls = {}, {}, {}
  local deviceBindings = {}
  _G.GetDeviceBindings = function()
    return deviceBindings
  end
  function C4:GetDeviceID()
    return 100
  end
  function C4:AddDynamicBinding(id, typ, prov, name, class)
    addCalls[#addCalls + 1] = { id = id, type = typ, provider = prov, name = name, class = class }
  end
  function C4:RemoveDynamicBinding(id)
    removeCalls[#removeCalls + 1] = id
  end
  function C4:GetBoundConsumerDevices() -- empty so Bind() always issues a C4:Bind we can capture
    return {}
  end
  function C4:Bind(dp, bp, dc, bc, class)
    bindCalls[#bindCalls + 1] = { dp = dp, bp = bp, dc = dc, bc = bc, class = class }
  end

  local function clearCalls()
    for _, t in ipairs({ addCalls, removeCalls, bindCalls }) do
      for i = #t, 1, -1 do
        t[i] = nil
      end
    end
  end

  -- 1. rename while WE PROVIDE: the consumer link is re-bound with us as provider.
  store, deviceBindings = {}, {}
  clearCalls()
  bindings:getOrAddDynamicBinding("ns", "k1", "CONTROL", true, "Old", "RELAY")
  local id1 = addCalls[#addCalls].id
  deviceBindings =
    { [id1] = { isbound = true, provider = true, boundconsumers = { { deviceid = 777, bindingid = 5 } } } }
  clearCalls()
  bindings:getOrAddDynamicBinding("ns", "k1", "CONTROL", true, "New", "RELAY")
  T.check("provider rename: removed the old id", removeCalls[1] == id1, removeCalls[1])
  T.check("provider rename: re-added with the new name", addCalls[1] and addCalls[1].name == "New")
  T.check("provider rename: exactly one reconnect", #bindCalls == 1, #bindCalls)
  do
    local b = bindCalls[1]
    T.check(
      "provider rename: re-bound in the original direction (me -> peer)",
      b and b.dp == 100 and b.bp == id1 and b.dc == 777 and b.bc == 5,
      b and (b.dp .. "/" .. b.bp .. " -> " .. b.dc .. "/" .. b.bc)
    )
  end

  -- 2. rename while WE CONSUME: the provider link is re-bound with us as consumer.
  store, deviceBindings = {}, {}
  clearCalls()
  bindings:getOrAddDynamicBinding("ns", "k2", "CONTROL", false, "Old", "RELAY")
  local id2 = addCalls[#addCalls].id
  deviceBindings =
    { [id2] = { isbound = true, provider = false, boundprovider = { bound = { deviceid = 888, bindingid = 3 } } } }
  clearCalls()
  bindings:getOrAddDynamicBinding("ns", "k2", "CONTROL", false, "New", "RELAY")
  T.check("consumer rename: exactly one reconnect", #bindCalls == 1, #bindCalls)
  do
    local c = bindCalls[1]
    T.check(
      "consumer rename: re-bound in the original direction (peer -> me)",
      c and c.dp == 888 and c.bp == 3 and c.dc == 100 and c.bc == id2,
      c and (c.dp .. "/" .. c.bp .. " -> " .. c.dc .. "/" .. c.bc)
    )
  end

  -- 3. provider flip: old links can't be restored inverted, so skip the reconnect.
  store, deviceBindings = {}, {}
  clearCalls()
  bindings:getOrAddDynamicBinding("ns", "k3", "CONTROL", true, "Old", "RELAY")
  local id3 = addCalls[#addCalls].id
  deviceBindings =
    { [id3] = { isbound = true, provider = true, boundconsumers = { { deviceid = 777, bindingid = 5 } } } }
  clearCalls()
  bindings:getOrAddDynamicBinding("ns", "k3", "CONTROL", false, "Old", "RELAY")
  T.check("provider flip: still re-added the binding", #addCalls == 1)
  T.check("provider flip: no reconnect (would invert the link)", #bindCalls == 0, #bindCalls)

  -- 4. type change: re-added under the new type, with an id from its range, and the old one removed.
  store, deviceBindings = {}, {}
  clearCalls()
  bindings:getOrAddDynamicBinding("ns", "k4", "CONTROL", true, "Old", "RELAY")
  local id4 = addCalls[#addCalls].id
  deviceBindings =
    { [id4] = { isbound = true, provider = true, boundconsumers = { { deviceid = 777, bindingid = 5 } } } }
  clearCalls()
  local b4 = bindings:getOrAddDynamicBinding("ns", "k4", "PROXY", true, "Old", "RELAY")
  T.check("type change: removed the old id", removeCalls[1] == id4, removeCalls[1])
  T.check(
    "type change: re-added as PROXY from the proxy range",
    addCalls[1] and addCalls[1].type == "PROXY" and addCalls[1].id >= 5012 and addCalls[1].id <= 5999,
    addCalls[1] and (addCalls[1].type .. " " .. addCalls[1].id)
  )
  T.check("type change: the saved record follows", b4 and b4.type == "PROXY" and b4.bindingId == addCalls[1].id)
  T.check("type change: no reconnect (peer is wired to the old id)", #bindCalls == 0, #bindCalls)
  clearCalls()
  bindings:getOrAddDynamicBinding("ns", "k4", "PROXY", true, "Old", "RELAY")
  T.check("type change: the next call leaves it alone", #addCalls == 0 and #removeCalls == 0, #addCalls)

  -- 5. class change: like a flip, the old peers can't be re-bound in the new shape.
  store, deviceBindings = {}, {}
  clearCalls()
  bindings:getOrAddDynamicBinding("ns", "k5", "CONTROL", true, "Old", "RELAY")
  local id5 = addCalls[#addCalls].id
  deviceBindings =
    { [id5] = { isbound = true, provider = true, boundconsumers = { { deviceid = 777, bindingid = 5 } } } }
  clearCalls()
  bindings:getOrAddDynamicBinding("ns", "k5", "CONTROL", true, "Old", "CONTACT_SENSOR")
  T.check("class change: still re-added the binding", #addCalls == 1)
  T.check("class change: no reconnect (peer is wired on the old class)", #bindCalls == 0, #bindCalls)

  -- 6. shared links, on the shim's own model: a rename keeps a link whose peer link is bound to
  -- another of this device's links too.
  _G.GetDeviceBindings = shim.GetDeviceBindings
  C4.AddDynamicBinding, C4.RemoveDynamicBinding = shim.AddDynamicBinding, shim.RemoveDynamicBinding
  C4.GetBoundConsumerDevices, C4.Bind = shim.GetBoundConsumerDevices, shim.Bind
  store = {}

  T.section("two of our links consume the same provider link")
  do
    local a = bindings:getOrAddDynamicBinding("looks", "a", "CONTROL", false, "Look A", "BUTTON_LINK").bindingId
    local b = bindings:getOrAddDynamicBinding("looks", "b", "CONTROL", false, "Look B", "BUTTON_LINK").bindingId
    C4:Bind(900, 302, 100, a, "BUTTON_LINK")
    C4:Bind(900, 302, 100, b, "BUTTON_LINK")
    bindings:getOrAddDynamicBinding("looks", "a", "CONTROL", false, "Look A, renamed", "BUTTON_LINK")
    T.eq("the renamed link is bound again", C4:GetBoundProviderDevice(100, a), 900)
    T.eq("the other link stays bound", C4:GetBoundProviderDevice(100, b), 900)
  end

  T.section("one device consumes our provider link from two of its links")
  do
    local p = bindings:getOrAddDynamicBinding("relays", "p", "CONTROL", true, "Relay", "RELAY").bindingId
    C4:Bind(100, p, 700, 1, "RELAY")
    C4:Bind(100, p, 700, 2, "RELAY")
    bindings:getOrAddDynamicBinding("relays", "p", "CONTROL", true, "Relay, renamed", "RELAY")
    T.eq("its first link is bound again", C4:GetBoundProviderDevice(700, 1), 100)
    T.eq("and its second", C4:GetBoundProviderDevice(700, 2), 100)
  end

  T.section("a link bound to another of our provider links is bound to the one asked for")
  do
    local p = bindings:getOrAddDynamicBinding("relays", "p2", "CONTROL", true, "Relay 2", "RELAY").bindingId
    local q = bindings:getOrAddDynamicBinding("relays", "q", "CONTROL", true, "Relay 3", "RELAY").bindingId
    C4:Bind(100, p, 710, 1, "RELAY")
    T.eq("Bind binds it", Bind(100, q, 710, 1, "RELAY"), true)
    T.check("so the second link lists the device", Select(C4:GetBoundConsumerDevices(100, q), 710) ~= nil)
  end
end

T.finish()
