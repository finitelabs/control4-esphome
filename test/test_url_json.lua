-- url.lua decoding a response whose Content-Type says JSON. Snap One's json.lua
-- returned nil for a body it could not parse; the JSON.lua vendored here raises,
-- so ProcessResponse threw before urlDo's callback ran and Http:request never
-- settled. And MakeURL carrying a URL's own query into its args: upstream URL 29
-- raised "table index is nil" on a key whose value was empty and on a key with no "=".
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_url_json.lua

local T = require("testlib")

require("c4_shim")
local http = require("lib.http")

-- urlDo otherwise builds it from driver.xml fields the shim does not model.
USER_AGENT = "test"

--- Answer each C4:url() transfer with one JSON-typed response carrying body. On the
--- controller OnDone runs after Get has returned, so an error in it never reaches the caller.
local function respond(body)
  C4.url = function()
    local transfer = {}
    function transfer:SetOptions() end
    function transfer:OnDone(callback)
      self.onDone = callback
    end
    function transfer:Get()
      local response = { code = 200, headers = { ["Content-Type"] = "application/json" }, body = body }
      pcall(self.onDone, self, { response }, 0, nil)
    end
    return transfer
  end
end

--- GET a response carrying body and report how the request settled.
local function get(body)
  respond(body)
  local result = { settled = false }
  http:get("https://example.invalid/api"):next(function(response)
    result.settled, result.body = true, response.body
  end, function(err)
    result.settled, result.err = true, err
  end)
  return result
end

T.section("a body that is not JSON reaches the callback as { body }")
for _, body in ipairs({ "<html>502 Bad Gateway</html>", '{"a":1' }) do
  local result = get(body)
  T.check("the request settles for " .. body, result.settled)
  T.eq("with the body wrapped for " .. body, result.body, { body })
end

T.section("a JSON body is decoded")
T.eq("an object", get('{"a":1,"b":[true]}').body, { a = 1, b = { true } })
T.eq("false stays false", get("false").body, false)

DEFAULT_URL_ARGS = nil

T.section("A query key with an empty value is kept")
T.eq("a= survives", MakeURL("https://h.example.com/p?a=&b=2"), "https://h.example.com/p?a=&b=2")

T.section("A query key with no = is kept as an empty value")
local ok, url = pcall(MakeURL, "https://h.example.com/p?debug&b=2")
T.check("does not raise", ok, url)
T.eq("written as debug=", url, "https://h.example.com/p?b=2&debug=")

T.section("A value that holds = stays whole")
T.eq("a base64 value", MakeURL("https://h.example.com/p?sig=YWJj=="), "https://h.example.com/p?sig=YWJj%3D%3D")
T.eq("one = in the middle", MakeURL("https://h.example.com/p?q=a=b"), "https://h.example.com/p?q=a%3Db")

T.section("Ordinary pairs are unchanged")
T.eq("k=v pairs, sorted", MakeURL("https://h.example.com/p?z=1&a=2"), "https://h.example.com/p?a=2&z=1")
T.eq(
  "args passed in win over the query's",
  MakeURL("https://h.example.com/p?a=1", { a = "2" }),
  "https://h.example.com/p?a=2"
)

T.finish()
