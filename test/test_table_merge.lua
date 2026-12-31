-- TableMerge (src/lib/utils.lua): shallow-merge keys onto a new table.
--
-- Run from the driver root:
--   ./test/run_test.sh test_table_merge.lua

local T = require("testlib")

require("c4_shim")
require("lib.utils")

T.section("overlay keys replace base keys")
local base = { a = 1, b = 2, nested = { n = 1 } }
local overlay = { b = 3, c = 4, nested = { n = 9 } }
local merged = TableMerge(base, overlay)

T.eq("merged keys", merged, { a = 1, b = 3, c = 4, nested = { n = 9 } })
T.eq("base is unchanged", base, { a = 1, b = 2, nested = { n = 1 } })
T.eq("overlay is unchanged", overlay, { b = 3, c = 4, nested = { n = 9 } })
T.check("the nested table is the overlay's", merged.nested == overlay.nested)
T.check("the result is a new table", merged ~= base and merged ~= overlay)

T.section("a non-table argument is empty")
local source = { a = 1 }
local copied = TableMerge(source, nil)
T.eq("nil base", TableMerge(nil, { a = 1 }), { a = 1 })
T.eq("nil overlay copies the base", copied, { a = 1 })
T.check("nil overlay still returns a new table", copied ~= source)
T.eq("both nil", TableMerge(nil, nil), {})
T.eq("non-table base", TableMerge("nope", { a = 1 }), { a = 1 })
T.eq("non-table overlay", TableMerge({ a = 1 }, "nope"), { a = 1 })

T.finish()
