-- lib/persist.lua: what it reads back after a reload, gives for a key not stored, writes for a migration, traces
-- for an encrypted key, does with a table it can't decode, and defers. Each part starts from a fresh lib.persist,
-- since migrations load once per module, at its first get().
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_persist.lua

local T = require("testlib")

require("c4_shim")

-- A fresh instance has an empty cache, so get() reads storage as it does after a reload.
local function reload()
  ShimPersistLand()
  return getmetatable(require("lib.persist")):new()
end

-- What lib/persist.lua reads back after a reload. A string is stored raw, and
-- every shipped build read one with a space or punctuation, or under four
-- characters, back as the default at a driver update.
do
  T.unload("^lib%.persist$", "^migrations$")
  package.preload["migrations"] = nil
  T.section("a string reads back as itself")
  local p = reload()
  p:set("Room", "Living Room")
  p:set("Short", "Den")
  p:set("Numeric", "12.5")
  p:set("Secret", "Living Room", true)
  local q = reload()
  T.eq("one with a space", q:get("Room", "default"), "Living Room")
  T.eq("one under four characters", q:get("Short", "default"), "Den")
  T.eq("one that looks like a number, as a string", q:get("Numeric", "default"), "12.5")
  T.eq("one set encrypted", q:get("Secret", "default", true), "Living Room")
  T.eq("stored raw, as every shipped build stored it", C4:PersistGetValue("Room"), "Living Room")

  T.section("a number, a boolean and a table read back as themselves")
  p:set("Number", 187723572702975)
  p:set("Boolean", false)
  p:set("Table", { name = "Living Room", ids = { 1, 2 } })
  q = reload()
  T.eq("a number, exactly", q:get("Number"), 187723572702975)
  T.eq("a boolean", q:get("Boolean", true), false)
  T.eq("a table", q:get("Table"), { name = "Living Room", ids = { 1, 2 } })

  T.section("an older build's NaN reads as the default")
  C4:PersistSetValue("NaN", 0 / 0)
  T.eq("not as Director's text for it", reload():get("NaN", "default"), "default")

  T.section('"" or NaN deletes the key')
  p:set("Code", "1234", true)
  p:set("Code", "", true) -- in the call that set it, so the set lands after the delete
  T.eq('an encrypted string set to "" reads as the default', reload():get("Code", "default", true), "default")
  p:set("Reading", 5)
  p:set("Reading", 0 / 0)
  ShimPersistLand()
  T.eq("a NaN is not stored", C4:PersistGetValue("Reading"), nil)

  T.section('a key stored as "" reads as the default')
  -- Persist:set deletes with a "" that 4.3.0 deletes; an OS that stores it must read it as not stored.
  local storedGet = C4.PersistGetValue
  C4.PersistGetValue = function()
    return ""
  end
  T.eq("not as an empty string", reload():get("Kept", "default"), "default")
  C4.PersistGetValue = storedGet

  -- Known limits: telling these from a string would need a new stored form.
  T.section("a string that is base64 of JSON reads as that JSON, as it always did")
  p:set("Lookalike", "MTIz")
  T.eq('"MTIz" reads as 123', reload():get("Lookalike"), 123)

  T.section("a string that is a JSON object or array reads as that JSON, as it always did")
  -- Director reads '{"a":1}' back from storage as a table, and '{":number:":5}' as 5. The shim
  -- keeps the text, so this puts back what Director returns.
  p:set("JsonText", '{"a":1}')
  ShimPersistLand()
  C4:PersistSetValue("JsonText", JSON:decode(C4:PersistGetValue("JsonText")))
  T.eq('{"a":1} reads as a table', reload():get("JsonText"), { a = 1 })
end

-- What lib/persist.lua gives for a key that is not stored. Every shipped build
-- gave one table shared by all such keys, which `persist:get(key) or {}` wrote
-- into, and kept the first default a key was read with as its value.
do
  T.unload("^lib%.persist$", "^migrations$")
  package.preload["migrations"] = nil
  -- Migrations load at the first get() of the process, so these are in place before any.
  local migrated = {}
  local function migration(value)
    migrated[#migrated + 1] = type(value)
    return value
  end
  package.preload["migrations"] = function()
    return {
      Legacy = migration,
      Seeded = migration,
      Stored = migration,
      Emptied = function()
        return nil
      end,
    }
  end

  T.section("a key that is not stored, read with no default, is nil")
  local p = reload()
  T.eq("at the first read", p:get("Missing"), nil)
  T.eq("and at the next", p:get("Missing"), nil)
  local colors = p:get("Colors") or {}
  colors.on = "ff0000"
  T.eq("so a write into `get(key) or {}` reaches no other key", p:get("Presets"), nil)
  T.eq("nor the key itself until it is set", p:get("Colors"), nil)

  T.section("a default is the call's alone")
  T.eq("the default it was read with", p:get("Level", 5), 5)
  T.eq("another default at the next read", p:get("Level", 7), 7)
  T.eq("and nil with none", p:get("Level"), nil)
  ShimPersistLand()
  T.eq("nothing was stored for it", C4:PersistGetValue("Level"), nil)

  T.section("a table default comes back as a copy")
  local defaults = { rate = 250, ramp = { up = 1 } }
  local got = p:get("Rates", defaults)
  T.eq("with the default's contents", got, { rate = 250, ramp = { up = 1 } })
  got.rate = 0
  got.ramp.up = 0
  T.eq("the caller's table is not written through it, at any depth", defaults, { rate = 250, ramp = { up = 1 } })
  T.eq("and the key is still not stored", p:get("Rates"), nil)

  T.section("a deleted key reads as one that was never stored")
  p:set("Room", "Den")
  p:set("Room", nil) -- in the call that set it, so the set lands after the delete
  T.eq("nil with no default", p:get("Room"), nil)
  T.eq("the default with one", p:get("Room", "default"), "default")
  T.eq("and the same after a reload", reload():get("Room"), nil)
  p:set("Room", "Den")
  p:set("Room", "")
  T.eq('one set to "" reads the same', p:get("Room", "default"), "default")
  p:set("Room", "Den")
  p:set("Room", 0 / 0)
  T.eq("and so does one set to a NaN", p:get("Room", "default"), "default")

  T.section("a stored value is not a missing one")
  p:set("Empty", {})
  p:set("Off", false)
  p:set("Zero", 0)
  local q = reload()
  T.eq("an empty table is a table", q:get("Empty", "default"), {})
  T.eq("false is false", q:get("Off", true), false)
  T.eq("0 is 0", q:get("Zero", 5), 0)

  T.section("a stored table comes back as a copy")
  p:set("Scene", { level = 50 })
  p:get("Scene").level = 0
  T.eq("a write into it does not reach the stored value", p:get("Scene"), { level = 50 })

  T.section("a migration is not run for a key that is not stored")
  C4:PersistSetValue("Stored", 1)
  C4:PersistSetValue("Emptied", 1)
  ShimPersistLand()
  p:get("Legacy")
  p:get("Seeded", 5)
  T.eq("with a default or without", migrated, {})
  ShimPersistLand()
  T.eq("so the default is not stored", C4:PersistGetValue("Seeded"), nil)
  T.eq("one for a stored key still runs", { p:get("Stored", 5), migrated[1] }, { 1, "number" })
  T.eq("and one that deletes its key leaves the read its default", p:get("Emptied", "default"), "default")

  T.section("storage is asked once for a key that is not stored")
  local reads = 0
  local read = C4.PersistGetValue
  C4.PersistGetValue = function(...)
    reads = reads + 1
    return read(...)
  end
  q = reload()
  q:get("Missing", 5)
  q:get("Missing")
  q:get("Missing", 7)
  T.eq("three reads, one question", reads, 1)
  reads = 0
  q:set("Room", "Den")
  q:set("Room", nil)
  q:get("Room")
  q:get("Room", "default")
  C4.PersistGetValue = read
  T.eq("and none for a key deleted here", reads, 0)
end

-- What lib/persist.lua writes when a migration in src/migrations.lua runs. A migration
-- runs at every driver start, so one that finds nothing to change must not rewrite its key.
do
  T.unload("^lib%.persist$", "^migrations$")
  package.preload["migrations"] = nil
  package.preload["migrations"] = function()
    return {
      Same = function(value)
        return value
      end,
      Rebuilt = function(value)
        return { level = value.level, ramp = { up = value.ramp.up } }
      end,
      Changed = function(value)
        return { version = 2, items = value }
      end,
      InPlace = function(value)
        value.level = 100
        return value
      end,
      Scalar = function(value)
        return value
      end,
      ToNil = function()
        return nil
      end,
      ToEmpty = function()
        return ""
      end,
      NumberToString = function(value)
        return tostring(value)
      end,
      TableToString = function(value)
        return value.name
      end,
    }
  end

  -- Stored through a persist of its own: the migrations load at the first get() of the process.
  local seed = reload()
  seed:set("Same", { level = 50 })
  seed:set("Rebuilt", { level = 50, ramp = { up = 1 } })
  seed:set("Changed", { "a", "b" })
  seed:set("InPlace", { level = 50 })
  seed:set("Scalar", "Den")
  seed:set("ToNil", { level = 50 })
  seed:set("ToEmpty", "Den")
  seed:set("NumberToString", 5)
  seed:set("TableToString", { name = "Den" })

  local writes = {}
  local set = C4.PersistSetValue
  C4.PersistSetValue = function(self, key, ...)
    writes[key] = (writes[key] or 0) + 1
    return set(self, key, ...)
  end

  local p = reload()

  T.section("a migration that returns its input untouched")
  T.eq("reads the stored value", p:get("Same"), { level = 50 })
  T.eq("and writes nothing", writes.Same, nil)
  T.eq("nor for a string", p:get("Scalar"), "Den")
  T.eq("which stays unwritten", writes.Scalar, nil)

  T.section("a migration that builds an equal table")
  T.eq("reads the same contents", p:get("Rebuilt"), { level = 50, ramp = { up = 1 } })
  T.eq("and writes nothing", writes.Rebuilt, nil)

  T.section("a migration that changes the value")
  T.eq("reads the new value", p:get("Changed"), { version = 2, items = { "a", "b" } })
  T.eq("written once", writes.Changed, 1)
  T.eq("a table changed in place reads its change", p:get("InPlace"), { level = 100 })
  T.eq("and is written once", writes.InPlace, 1)

  T.section("a migration that changes the value's kind")
  T.eq("to nil deletes the key", p:get("ToNil", "default"), "default")
  T.eq('to "" deletes it too', p:get("ToEmpty", "default"), "default")
  T.eq("a number to a string reads the string", p:get("NumberToString"), "5")
  T.eq("and is written once", writes.NumberToString, 1)
  T.eq("a table to a string reads the string", p:get("TableToString"), "Den")
  T.eq("and is written once", writes.TableToString, 1)

  C4.PersistSetValue = set
  local after = reload()
  T.eq("each reads back after a reload", {
    after:get("ToNil", "default"),
    after:get("ToEmpty", "default"),
    after:get("NumberToString"),
    after:get("TableToString"),
  }, { "default", "default", "5", "Den" })
  T.eq("both read back after a reload", { reload():get("Changed"), reload():get("InPlace") }, {
    { version = 2, items = { "a", "b" } },
    { level = 100 },
  })
end

-- What lib/persist.lua traces for an encrypted key. Every shipped build traced
-- the value of each write and the default of each read, so a lock code, token
-- or password stored encrypted was printed in plain text with Log Mode on.
do
  T.unload("^lib%.persist$", "^migrations$")
  package.preload["migrations"] = nil
  local log = require("lib.logging")

  -- Obviously fake secrets: a trace that shows any of these has leaked it.
  local CODE = "FAKE-CODE-0000"
  local TOKEN = "not-a-real-token"

  -- Migrations load at the first get() of the process, so this is in place before any.
  package.preload["migrations"] = function()
    return {
      Migrated = function(value)
        value.token = TOKEN
        return value
      end,
    }
  end

  --- Everything lib.logging prints at trace level while fn runs.
  local function traced(fn)
    log:setLogLevel("5 - Trace")
    log:setLogMode("Print")
    local ok, err, output = T.capture(fn)
    log:setLogMode("")
    T.truthy("runs without error", ok, err)
    return output
  end

  T.section("a write to an encrypted key traces the key, not the value")
  local p = reload()
  local output = traced(function()
    p:set("AdminCode", CODE, true)
    p:set("Users", { [1] = { name = "User 1", code = CODE } }, true)
  end)
  T.contains("the key and that it was written", output, "Persist:set(AdminCode, ***REDACTED***, true)")
  T.contains("a table value the same", output, "Persist:set(Users, ***REDACTED***, true)")
  T.excludes("and never the value", output, CODE)
  T.eq("the value is still stored", reload():get("AdminCode", nil, true), CODE)

  T.section("a read of an encrypted key traces the key, not the default")
  output = traced(function()
    reload():get("Pin", CODE, true)
  end)
  T.contains("in get", output, "Persist:get(Pin, ***REDACTED***, true)")
  T.contains("and in _get", output, "Persist:_get(Pin, ***REDACTED***, true)")
  T.excludes("and never the default", output, CODE)

  T.section("a delete of an encrypted key traces no value")
  output = traced(function()
    p:set("AdminCode", nil, true)
    p:set("Pin", "", true)
    p:delete("Users")
  end)
  T.contains("a set to nil shows nil", output, "Persist:set(AdminCode, nil, true)")
  T.contains("a set to empty shows the delete it is", output, "Persist:set(Pin, , true)")
  T.contains("a delete names the key", output, "Persist:delete(Users)")
  T.excludes("and neither shows the value", output, CODE)

  T.section("an encrypted key's migration and write-behind trace no value")
  C4:PersistSetValue("Migrated", Serialize({ name = "Account" }), true)
  output = traced(function()
    local q = reload()
    q:get("Migrated", nil, true)
    q:setWriteBehind("Session", 1000)
    q:defer(function()
      q:set("Session", TOKEN, true)
    end)
    q:flush()
  end)
  T.contains("the migration's write", output, "Persist:set(Migrated, ***REDACTED***, true)")
  T.contains("the deferred write", output, "Persist:set(Session, ***REDACTED***, true)")
  T.excludes("and neither shows the value", output, TOKEN)
  T.eq("the migrated value is stored", reload():get("Migrated", nil, true), { name = "Account", token = TOKEN })
  T.eq("and the deferred one", reload():get("Session", nil, true), TOKEN)

  T.section("a plain key still traces its value")
  output = traced(function()
    p:set("Room", "Den")
    reload():get("Level", 5)
  end)
  T.contains("in set", output, "Persist:set(Room, Den, nil)")
  T.contains("and the default in get", output, "Persist:get(Level, 5, nil)")
end

-- lib/persist.lua reading a stored table that JSON:decode rejects. JSON:encode
-- copies a string's bytes as they are and JSON:decode rejects bytes that are not
-- UTF-8, so one such string made the whole table read back as its base64 text.
-- lib/values raised on it at every load, and starting over would renumber its
-- variables.
do
  T.unload("^lib%.persist$", "^migrations$")
  package.preload["migrations"] = nil
  local H = require("values_harness")

  local log = require("lib.logging")
  local warnings = {}
  log.warn = function(_, text, ...)
    table.insert(warnings, string.format(text, ...))
  end

  -- The Values a control4-zigbee3 driver stored for an Aqara FP300 (2026-09-24), its two
  -- EUIs made up. A setting's raw bytes, "\0\3\255\255\255", sit in two of its strings.
  local STORED_VALUES = table.concat({
    "eyJDb25maWdEZWZhdWx0cyI6eyJpbmRleCI6MTYsInZhbHVlIjoie1wiYWJzZW5jZV9kZWxheV90aW1lclwiOjEwLFwiYWlfaW50",
    "ZXJmZXJlbmNlX3NvdXJjZV9zZWxmaWRlbnRpZmljYXRpb25cIjowLFwiYWlfc2Vuc2l0aXZpdHlfYWRhcHRpdmVcIjoxLFwiZGV0",
    "ZWN0aW9uX3JhbmdlXCI6XCJcXHUwMDAwXFx1MDAwM////1wiLFwiaHVtaWRpdHlfcmVwb3J0X21vZGVcIjozLFwiaHVtaWRpdHlf",
    "cmVwb3J0aW5nX2ludGVydmFsXCI6MzYwMDAwMCxcImh1bWlkaXR5X3JlcG9ydGluZ190aHJlc2hvbGRcIjoxNTAwLFwibGVkX2Rp",
    "c2FibGVkX25pZ2h0XCI6MCxcImxpZ2h0X3JlcG9ydF9tb2RlXCI6MyxcImxpZ2h0X3JlcG9ydGluZ19pbnRlcnZhbFwiOjM2MDAw",
    "MDAsXCJsaWdodF9yZXBvcnRpbmdfdGhyZXNob2xkXCI6MTUwMCxcImxpZ2h0X3NhbXBsaW5nXCI6MSxcImxpZ2h0X3NhbXBsaW5n",
    "X3BlcmlvZFwiOjEwMDAwLFwibW90aW9uX3NlbnNpdGl2aXR5XCI6MixcInBpcl9kZXRlY3Rpb25faW50ZXJ2YWxcIjozMCxcInBy",
    "ZXNlbmNlX2RldGVjdGlvbl9vcHRpb25zXCI6MCxcInRlbXBfYW5kX2h1bWlkaXR5X3NhbXBsaW5nXCI6MSxcInRlbXBfYW5kX2h1",
    "bWlkaXR5X3NhbXBsaW5nX3BlcmlvZFwiOjYwMDAwMCxcInRlbXBfcmVwb3J0aW5nX2ludGVydmFsXCI6MzYwMDAwMCxcInRlbXBf",
    "cmVwb3J0aW5nX21vZGVcIjozLFwidGVtcF9yZXBvcnRpbmdfdGhyZXNob2xkXCI6MTAwfSIsIndyaXRhYmxlIjpmYWxzZX0sIkRl",
    "dmljZUNvbmZpZyI6eyJpbmRleCI6MTQsInZhbHVlIjoie1wiYWJzZW5jZV9kZWxheV90aW1lclwiOjEwLFwiYWlfaW50ZXJmZXJl",
    "bmNlX3NvdXJjZV9zZWxmaWRlbnRpZmljYXRpb25cIjowLFwiYWlfc2Vuc2l0aXZpdHlfYWRhcHRpdmVcIjoxLFwiZGV0ZWN0aW9u",
    "X3JhbmdlXCI6XCJcXHUwMDAwXFx1MDAwM////1wiLFwiaHVtaWRpdHlfcmVwb3J0X21vZGVcIjozLFwiaHVtaWRpdHlfcmVwb3J0",
    "aW5nX2ludGVydmFsXCI6MzYwMDAwMCxcImh1bWlkaXR5X3JlcG9ydGluZ190aHJlc2hvbGRcIjoxNTAwLFwibGVkX2Rpc2FibGVk",
    "X25pZ2h0XCI6MCxcImxpZ2h0X3JlcG9ydF9tb2RlXCI6MyxcImxpZ2h0X3JlcG9ydGluZ19pbnRlcnZhbFwiOjM2MDAwMDAsXCJs",
    "aWdodF9yZXBvcnRpbmdfdGhyZXNob2xkXCI6MTUwMCxcImxpZ2h0X3NhbXBsaW5nXCI6MSxcImxpZ2h0X3NhbXBsaW5nX3Blcmlv",
    "ZFwiOjEwMDAwLFwibW90aW9uX3NlbnNpdGl2aXR5XCI6MixcInBpcl9kZXRlY3Rpb25faW50ZXJ2YWxcIjozMCxcInByZXNlbmNl",
    "X2RldGVjdGlvbl9vcHRpb25zXCI6MCxcInJlcG9ydDpiYXR0ZXJ5XCI6e1wiY2hhbmdlXCI6MTAsXCJtYXhcIjo2NTAwMCxcIm1p",
    "blwiOjM2MDB9LFwicmVwb3J0Omh1bWlkaXR5XCI6e1wiY2hhbmdlXCI6MTAwLFwibWF4XCI6MzYwMCxcIm1pblwiOjEwfSxcInJl",
    "cG9ydDppbGx1bWluYW5jZVwiOntcImNoYW5nZVwiOjUsXCJtYXhcIjozNjAwLFwibWluXCI6MTB9LFwicmVwb3J0OnRlbXBlcmF0",
    "dXJlXCI6e1wiY2hhbmdlXCI6MTAwLFwibWF4XCI6MzYwMCxcIm1pblwiOjEwfSxcInRlbXBfYW5kX2h1bWlkaXR5X3NhbXBsaW5n",
    "XCI6MSxcInRlbXBfYW5kX2h1bWlkaXR5X3NhbXBsaW5nX3BlcmlvZFwiOjYwMDAwMCxcInRlbXBfcmVwb3J0aW5nX2ludGVydmFs",
    "XCI6MzYwMDAwMCxcInRlbXBfcmVwb3J0aW5nX21vZGVcIjozLFwidGVtcF9yZXBvcnRpbmdfdGhyZXNob2xkXCI6MTAwfSIsIndy",
    "aXRhYmxlIjpmYWxzZX0sIkRldmljZUV1aSI6eyJpbmRleCI6MTcsInZhbHVlIjoiMDIwMDAwMDAwMDAwMDY3NCIsIndyaXRhYmxl",
    "IjpmYWxzZX0sIkh1bWlkaXR5Ijp7ImluZGV4Ijo3LCJzdWZmaXgiOiIgJSIsInZhbHVlIjo0Ni4zLCJ2YXJUeXBlIjoiTlVNQkVS",
    "Iiwid3JpdGFibGUiOmZhbHNlfSwiSWxsdW1pbmFuY2UiOnsiaW5kZXgiOjYsInN1ZmZpeCI6IiBsdXgiLCJ2YWx1ZSI6NjgsInZh",
    "clR5cGUiOiJOVU1CRVIiLCJ3cml0YWJsZSI6ZmFsc2V9LCJJbnZlbnRvcnkiOnsiaW5kZXgiOjEwLCJ2YWx1ZSI6IntcImFwcFZl",
    "cnNpb25cIjo0MixcImNsdXN0ZXJzXCI6e1wiMFwiOntcIjFcIjp0cnVlfSxcIjFcIjp7XCIxXCI6dHJ1ZX0sXCIxMDI0XCI6e1wi",
    "MVwiOnRydWV9LFwiMTAyNlwiOntcIjFcIjp0cnVlfSxcIjEwMjlcIjp7XCIxXCI6dHJ1ZX0sXCIxMDMwXCI6e1wiMVwiOnRydWV9",
    "LFwiMThcIjp7XCIxXCI6dHJ1ZX0sXCIyNVwiOntcIjFcIjp0cnVlfSxcIjNcIjp7XCIxXCI6dHJ1ZX0sXCIzMlwiOntcIjFcIjp0",
    "cnVlfSxcIjM3XCI6e1wiMVwiOnRydWV9LFwiNjQ1MTdcIjp7XCIxXCI6dHJ1ZX0sXCI2NDcwNFwiOntcIjFcIjp0cnVlfX0sXCJw",
    "b3dlclwiOjMsXCJyeE1haW5zXCI6ZmFsc2UsXCJzZXJ2ZXJDbHVzdGVyc1wiOntcIjBcIjp7XCIxXCI6dHJ1ZX0sXCIxXCI6e1wi",
    "MVwiOnRydWV9LFwiMTAyNFwiOntcIjFcIjp0cnVlfSxcIjEwMjZcIjp7XCIxXCI6dHJ1ZX0sXCIxMDI5XCI6e1wiMVwiOnRydWV9",
    "LFwiMThcIjp7XCIxXCI6dHJ1ZX0sXCIzXCI6e1wiMVwiOnRydWV9LFwiNjQ3MDRcIjp7XCIxXCI6dHJ1ZX19LFwic2VydmVyS25v",
    "d25cIjp0cnVlfSIsIndyaXRhYmxlIjpmYWxzZX0sIkxhc3QgU2VlbiI6eyJpbmRleCI6MSwidmFsdWUiOiIyMDI2LTA5LTI0IDEz",
    "OjIxOjI1IiwidmFyVHlwZSI6IlNUUklORyIsIndyaXRhYmxlIjpmYWxzZX0sIlBlbmRpbmdDb25maWciOnsiZGVsZXRlZCI6dHJ1",
    "ZSwiaWQiOjEwMDUsImluZGV4Ijo1LCJ3cml0YWJsZSI6ZmFsc2V9LCJQaXIgZGV0ZWN0aW9uIFN0YXRlIjp7ImluZGV4IjozLCJ2",
    "YWx1ZSI6dHJ1ZSwidmFyVHlwZSI6IkJPT0wiLCJ3cml0YWJsZSI6ZmFsc2V9LCJQcmVzZW5jZSBTdGF0ZSI6eyJpbmRleCI6Miwi",
    "dmFsdWUiOnRydWUsInZhclR5cGUiOiJCT09MIiwid3JpdGFibGUiOmZhbHNlfSwiUmVzb2x2ZWRNYW51ZmFjdHVyZXIiOnsiaW5k",
    "ZXgiOjEyLCJ2YWx1ZSI6IkFxYXJhIiwid3JpdGFibGUiOmZhbHNlfSwiUmVzb2x2ZWRNb2RlbCI6eyJpbmRleCI6MTEsInZhbHVl",
    "IjoibHVtaS5zZW5zb3Jfb2NjdXB5LmFnbDgiLCJ3cml0YWJsZSI6ZmFsc2V9LCJTbmFwc2hvdCI6eyJpbmRleCI6MTUsInZhbHVl",
    "Ijoie1wiY2hhbm5lbHNcIjp7XCJodW1pZGl0eVwiOjQ2LjMsXCJpbGx1bWluYW5jZVwiOjY4LFwidGVtcGVyYXR1cmVcIjoyMS4z",
    "fSxcImNvbnRhY3RzXCI6e1wiY29udGFjdEAxXCI6dHJ1ZSxcIm9jY3VwYW5jeUAxXCI6dHJ1ZX0sXCJsaWdodHNcIjpbXSxcImxv",
    "Y2tzXCI6W10sXCJyZWxheXNcIjpbXX0iLCJ3cml0YWJsZSI6ZmFsc2V9LCJUZW1wZXJhdHVyZSBDIjp7ImlkIjoxMDA4LCJpbmRl",
    "eCI6OCwic3VmZml4IjoiIMKwQyIsInZhbHVlIjoyMS4zLCJ2YXJUeXBlIjoiTlVNQkVSIiwid3JpdGFibGUiOmZhbHNlfSwiVGVt",
    "cGVyYXR1cmUgRiI6eyJpZCI6MTAwOSwiaW5kZXgiOjksInN1ZmZpeCI6IiDCsEYiLCJ2YWx1ZSI6NzAuMywidmFyVHlwZSI6Ik5V",
    "TUJFUiIsIndyaXRhYmxlIjpmYWxzZX0sIlVuc3VwcG9ydGVkQ29uZmlnIjp7ImluZGV4IjoxMywidmFsdWUiOiJ7XCJyZXBvcnQ6",
    "b2NjdXBhbmN5XCI6dHJ1ZX0iLCJ3cml0YWJsZSI6ZmFsc2V9LCJaaWdiZWUgQ29vcmRpbmF0b3IgRVVJIjp7ImlkIjoxMDA0LCJp",
    "bmRleCI6NCwidmFsdWUiOiIwMjAwMDAwMDAwMDAwMDAxIiwidmFyVHlwZSI6IlNUUklORyIsIndyaXRhYmxlIjpmYWxzZX19",
  })

  T.section("the stored Values read back, every record kept")
  C4:PersistSetValue("Values", STORED_VALUES)
  local values = reload():get("Values")
  local count = 0
  for _ in pairs(type(values) == "table" and values or {}) do
    count = count + 1
  end
  T.eq("every record is read", count, 17)
  T.contains(
    "the raw bytes read as Latin-1",
    Select(values, "DeviceConfig", "value"),
    '\\u0003\195\191\195\191\195\191"'
  )
  T.eq("text that is UTF-8 reads as it is", Select(values, "Temperature C", "suffix"), " \194\176C")
  T.eq("one warning is logged", #warnings, 1)

  T.section("lib/values restores them at their recorded ids")
  H.wipe()
  C4:PersistSetValue("Values", STORED_VALUES)
  H.load("restart")
  local visible = H.visible()
  T.eq(
    "each recorded id is kept",
    { visible["Zigbee Coordinator EUI"], visible["Temperature C"], visible["Temperature F"] },
    { 1004, 1008, 1009 }
  )
  warnings = {}
  H.load("update")
  T.eq("once written back, they read with no warning", warnings, {})

  T.section("a table set with text that is not UTF-8 reads back")
  local p = reload()
  -- A name cut mid-character, whole characters of 2 to 4 bytes then a stray byte, and bytes shaped
  -- like UTF-8 whose lead byte JSON:decode refuses
  p:set("Names", {
    cafe = "Caf\195",
    city = "Z\195\188rich \224\164\185\240\159\152\128\195\169\169",
    octets = "\192\128\245\128\128\128",
  })
  T.eq("with each bad byte as its Latin-1 character", reload():get("Names"), {
    cafe = "Caf\195\131",
    city = "Z\195\188rich \224\164\185\240\159\152\128\195\169\194\169",
    octets = "\195\128\194\128\195\181\194\128\194\128\194\128",
  })
  p:set("Name", "IgRqjfg02aoi") -- base64 of a JSON string with bytes that are not UTF-8
  T.eq("a string stored raw still reads as itself", reload():get("Name"), "IgRqjfg02aoi")
end

-- Write-behind in lib/persist.lua and its lib/values.lua hooks: a registered key's
-- sets inside persist:defer() wait for one timed flush; everything else writes at once.
do
  T.unload("^lib%.persist$", "^migrations$")
  package.preload["migrations"] = nil
  require("drivers-common-public.global.lib") -- Serialize

  -- Every storage call, in order, as "set <key>", 'set <key> ""' or "delete <key>",
  -- and the encrypted flag of each key's last write.
  local calls, encryptedFlag = {}, {}
  local realSet, realDelete = C4.PersistSetValue, C4.PersistDeleteValue
  function C4:PersistSetValue(key, value, encrypted)
    table.insert(calls, "set " .. key .. (value == "" and ' ""' or ""))
    encryptedFlag[key] = encrypted
    return realSet(self, key, value, encrypted)
  end
  function C4:PersistDeleteValue(key)
    table.insert(calls, "delete " .. key)
    return realDelete(self, key)
  end

  local timers = {}
  local realSetTimer = C4.SetTimer
  function C4:SetTimer(ms, ...)
    table.insert(timers, ms)
    return realSetTimer(self, ms, ...)
  end

  local function reset()
    calls, timers, encryptedFlag = {}, {}, {}
  end

  local function stored(key)
    ShimPersistLand()
    return Deserialize(C4:PersistGetValue(key))
  end

  -- A fresh instance per section, so no cache, registration or timer carries over.
  local function newPersist()
    ShimFireTimers() -- an earlier instance's timer must not write into this section
    reset()
    return getmetatable(require("lib.persist")):new()
  end

  -- ── Default: write-through, even inside defer ────────────────────────────────

  T.section("a key not registered for write-behind writes every set at once")
  local p = newPersist()
  p:defer(function()
    p:set("Plain", { n = 1 })
    p:set("Plain", { n = 2 })
  end)
  T.eq("each set is its own write", calls, { "set Plain", "set Plain" })
  ShimPersistLand()
  T.eq("the bytes are the value serialized, as before", C4:PersistGetValue("Plain"), Serialize({ n = 2 }))
  T.eq("and no timer is armed", #timers, 0)

  -- ── Deferred writes ──────────────────────────────────────────────────────────

  T.section("inside defer, a registered key reaches storage once per interval")
  p = newPersist()
  p:set("Hot", { n = 0 })
  p:setWriteBehind("Hot", 60000)
  reset()
  p:defer(function()
    for n = 1, 5 do
      p:set("Hot", { n = n })
    end
  end)
  T.eq("five sets write nothing yet", calls, {})
  T.eq("the cache already has the latest", p:get("Hot"), { n = 5 })
  T.eq("storage still has the old value", stored("Hot"), { n = 0 })
  T.eq("one timer, at the interval", timers, { 60000 })
  ShimFireTimers()
  T.eq("the timer writes once", calls, { "set Hot" })
  T.eq("with the latest value", stored("Hot"), { n = 5 })
  reset()
  ShimFireTimers()
  T.eq("nothing is left to write", calls, {})
  p:defer(p.set, p, "Hot", { n = 6 })
  T.eq("the next deferred set arms a new timer", timers, { 60000 })

  T.section("a set outside defer writes at once and takes the pending change with it")
  p = newPersist()
  p:setWriteBehind("Hot", 60000)
  p:defer(p.set, p, "Hot", { n = 1 })
  p:set("Hot", { n = 2 })
  T.eq("one write, at once", calls, { "set Hot" })
  ShimFireTimers()
  T.eq("the timer finds nothing pending", calls, { "set Hot" })

  T.section("flush writes what is pending, once")
  p = newPersist()
  p:setWriteBehind("Hot", 60000)
  p:setWriteBehind("Warm", 60000)
  p:defer(function()
    p:set("Hot", { n = 1 })
    p:set("Warm", { n = 1 })
  end)
  p:flush("Hot")
  T.eq("flush(key) writes that key only", calls, { "set Hot" })
  p:flush()
  T.eq("flush() writes the rest", calls, { "set Hot", "set Warm" })
  p:flush()
  ShimFireTimers()
  T.eq("a second flush and the timer write nothing", #calls, 2)

  p = newPersist()
  p:setWriteBehind("Secret", 60000)
  p:setWriteBehind("Hot", 60000)
  p:defer(function()
    p:set("Secret", { n = 1 }, true)
    p:set("Hot", { n = 1 })
  end)
  p:flush()
  T.eq("each keeps its encrypted flag", encryptedFlag, { Secret = true, Hot = false })

  -- ── Delete and reset with a write pending ────────────────────────────────────

  T.section("a delete is immediate and a pending write does not bring the key back")
  p = newPersist()
  p:setWriteBehind("Hot", 60000)
  p:defer(function()
    p:set("Hot", { n = 1 })
    p:delete("Hot")
  end)
  T.eq("the delete went out inside defer", calls, { "delete Hot", 'set Hot ""' })
  ShimFireTimers()
  p:flush()
  T.eq("neither the timer nor flush writes it again", calls, { "delete Hot", 'set Hot ""' })
  T.eq("storage has no key", C4:PersistGetValue("Hot"), nil)

  p = newPersist()
  p:setWriteBehind("Hot", 60000)
  p:setWriteBehind("Warm", 60000)
  p:defer(function()
    p:set("Hot", { n = 1 })
    p:set("Warm", { n = 1 })
  end)
  p:reset({ "Hot", "Warm" })
  ShimFireTimers()
  T.eq("reset drops every pending write", calls, { "delete Hot", 'set Hot ""', "delete Warm", 'set Warm ""' })

  -- ── The scope ────────────────────────────────────────────────────────────────

  T.section("defer passes results through, nests, and closes on an error")
  p = newPersist()
  p:setWriteBehind("Hot", 60000)
  local a, b = p:defer(function(x, y)
    return y, x
  end, 1, 2)
  T.eq("it returns what fn returns", { a, b }, { 2, 1 })
  p:defer(function()
    p:defer(function() end)
    p:set("Hot", { n = 1 })
  end)
  T.eq("an inner scope ending does not end the outer one", calls, {})
  T.raises("an error in fn is rethrown", function()
    p:defer(error, "boom")
  end, "boom")
  p:set("Hot", { n = 2 })
  T.eq("and the scope is closed after it", calls, { "set Hot" })
  local _, err = pcall(p.defer, p, function()
    p:defer(function()
      error("deep")
    end)
  end)
  T.contains("with the stack where it was raised", err, "deep\nstack traceback:\n")
  T.eq("named once, however many scopes it passes", select(2, tostring(err):gsub("stack traceback:", "")), 1)
  local rejection = { error = "a table" }
  _, err = pcall(p.defer, p, error, rejection)
  T.eq("an error that is not a string is rethrown as it is", err, rejection)

  -- ── lib/values.lua ───────────────────────────────────────────────────────────

  T.section("values: an update waits unless it adds or removes a variable")
  T.unload("^lib%.persist$", "^lib%.values$")
  local persist = require("lib.persist")
  local values = require("lib.values")
  values:update("Setting", "a", "STRING")
  values:update("Json", "{}")
  values:setWriteBehind(60000)
  reset()

  persist:defer(function()
    values:update("Setting", "b", "STRING")
    values:update("Setting", "c", "STRING")
    values:update("Json", '{"x":1}')
    values:update("Json2", "{}")
  end)
  T.eq("updates and a new value with no variable wait", calls, {})
  T.eq("the variable is current", Variables["Setting"], "c")

  persist:defer(values.update, values, "Reading", "1", "NUMBER")
  T.eq("a new variable is written at once", calls, { "set Values" })
  T.eq("with the waiting updates in it", stored("Values").Setting.value, "c")

  persist:defer(values.update, values, "Reading", "1")
  T.eq("so is a variable becoming a plain value", #calls, 2)

  persist:defer(values.update, values, "Setting", "d", "STRING")
  values:update("Json", '{"x":2}')
  T.eq("an update outside defer writes at once", #calls, 3)
  T.eq("and carries the waiting update", stored("Values").Setting.value, "d")

  persist:defer(values.update, values, "Setting", "e", "STRING")
  values:flush()
  T.eq("values:flush writes it", stored("Values").Setting.value, "e")

  reset()
  persist:defer(values.delete, values, "Json")
  T.eq("deleting a value with no variable waits", calls, {})
  persist:defer(values.delete, values, "Setting")
  T.eq("deleting a variable is written at once", calls, { "set Values" })
  persist:defer(values.update, values, "Setting", "f", "STRING")
  T.eq("and so is bringing it back", #calls, 2)

  C4.PersistSetValue, C4.PersistDeleteValue, C4.SetTimer = realSet, realDelete, realSetTimer
end

T.finish()
