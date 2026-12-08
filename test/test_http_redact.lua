-- Tests for the credential redaction lib.http applies to its log lines (src/lib/redact.lua).
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_http_redact.lua

local T = require("testlib")

-- The shim supplies the C4 surface. lib.redact pulls in global.lib (JSON)
-- through its own require, so nothing is restubbed here.
require("c4_shim")

local R = require("lib.redact")

local redact = R.value
local isSensitiveKey = R.isSensitiveKey

local REDACTED = "***REDACTED***"

--- Encode the way lib.logging does, so assertions look at real log output. An
--- encode failure is surfaced as a failed check rather than swallowed into a
--- string, which negative assertions would otherwise pass against.
local function encoded(value)
  local ok, out = pcall(function()
    return JSON:encode(value)
  end)
  if not ok then
    T.check("<encode threw>", false, out)
    return "\0<encode failed>\0"
  end
  return out
end

--------------------------------------------------------------------------------
T.section("Credential keys are masked")
--------------------------------------------------------------------------------
do
  local out = encoded(redact({
    email = "user@example.com",
    password = "hunter2",
    client_secret = "sh-abc",
    ["X-Api-Key"] = "key-123",
    ["Authorization"] = "Bearer abc.def.ghi",
    ["Set-Cookie"] = "session=xyz",
    access_token = "tok_live_1",
    ["X-HatchBaby-Auth"] = "member-token",
    ["X-Amz-Signature"] = "deadbeef",
  }))
  T.excludes("password masked", out, "hunter2")
  T.excludes("client_secret masked", out, "sh-abc")
  T.excludes("X-Api-Key masked", out, "key-123")
  T.excludes("Authorization masked", out, "Bearer abc")
  T.excludes("Set-Cookie masked", out, "session=xyz")
  T.excludes("access_token masked", out, "tok_live_1")
  T.excludes("X-HatchBaby-Auth masked", out, "member-token")
  T.excludes("X-Amz-Signature masked", out, "deadbeef")
  T.contains("non-secret email preserved", out, "user@example.com")
end

--------------------------------------------------------------------------------
T.section("Generic fragments do not over-match (review item 4)")
--------------------------------------------------------------------------------
do
  T.check("AuthFlow is not sensitive", not isSensitiveKey("AuthFlow"))
  T.check("AuthParameters is not sensitive", not isSensitiveKey("AuthParameters"))
  T.check("author is not sensitive", not isSensitiveKey("author"))
  T.check("tokenizer is not sensitive", not isSensitiveKey("tokenizer"))
  T.check("Authorization IS sensitive", isSensitiveKey("Authorization"))
  T.check("X-HatchBaby-Auth IS sensitive", isSensitiveKey("X-HatchBaby-Auth"))
  T.check("access_token IS sensitive", isSensitiveKey("access_token"))

  -- The real Cognito shape: the diagnostic values stay readable, the secret does not.
  local out = encoded(redact({
    AuthFlow = "USER_PASSWORD_AUTH",
    AuthParameters = { USERNAME = "user@example.com", PASSWORD = "hunter2" },
    ClientId = "abc123",
  }))
  T.contains("AuthFlow value readable", out, "USER_PASSWORD_AUTH")
  T.contains("USERNAME under sensitive parent preserved", out, "user@example.com")
  T.excludes("PASSWORD under sensitive parent masked", out, "hunter2")
  T.contains("ClientId preserved", out, "abc123")
end

--------------------------------------------------------------------------------
T.section("Bare JWTs are caught regardless of key (Cognito Logins map)")
--------------------------------------------------------------------------------
do
  local jwt = "eyJhbGciOiJIUzI1NiJ9." .. string.rep("a", 48) .. ".sig_value_here"
  local out = encoded(redact({ Logins = { ["cognito-identity.amazonaws.com"] = jwt } }))
  T.excludes("JWT under an innocuous key masked", out, jwt)

  local short = "abc.def.ghi"
  T.check("short dotted value left alone", redact(short) == short, redact(short))
end

--------------------------------------------------------------------------------
T.section("Serialized bodies, query strings and URLs")
--------------------------------------------------------------------------------
do
  local body = '{"email":"user@example.com","password":"hunter2"}'
  local out = redact(body)
  T.excludes("JSON body password masked", out, "hunter2")
  T.contains("JSON body email preserved", out, "user@example.com")

  local form = "username=alice&password=hunter2&remember=1"
  out = redact(form)
  T.excludes("form password masked", out, "hunter2")
  T.contains("form username preserved", out, "alice")

  local url = "https://example.com/api?user=alice&access_token=tok_live_1"
  out = redact(url)
  T.excludes("URL query token masked", out, "tok_live_1")
  T.contains("URL path preserved", out, "example.com/api")
end

--------------------------------------------------------------------------------
T.section("Guards fail closed (review items 2 and 3)")
--------------------------------------------------------------------------------
do
  -- Secret buried below the depth cap must not print.
  local deep = { access_token = "tok_live_DEEP", password = "hunter2" }
  for _ = 1, 12 do
    deep = { lvl = deep }
  end
  local out = encoded(redact(deep))
  T.excludes("secret past depth cap not leaked", out, "tok_live_DEEP")
  T.excludes("password past depth cap not leaked", out, "hunter2")
  T.contains("depth cap emits marker", out, REDACTED)

  -- A cyclic table must neither leak nor throw in the encoder.
  local cyclic = { name = "root", password = "hunter2" }
  cyclic.self = cyclic
  local encodedCyclic = encoded(redact(cyclic))
  T.excludes("cyclic table does not throw", encodedCyclic, "encode error")
  T.excludes("cyclic table password masked", encodedCyclic, "hunter2")
end

--------------------------------------------------------------------------------
T.section("Caller's tables are never mutated")
--------------------------------------------------------------------------------
do
  local original = { password = "hunter2", nested = { token = "t1" } }
  redact(original)
  T.check("top-level value untouched", original.password == "hunter2", original.password)
  T.check("nested value untouched", original.nested.token == "t1", original.nested.token)
end

--------------------------------------------------------------------------------
T.section("Non-table, non-string values pass through")
--------------------------------------------------------------------------------
do
  T.check("nil passes through", redact(nil) == nil)
  T.check("number passes through", redact(42) == 42)
  T.check("boolean passes through", redact(true) == true)
end

--------------------------------------------------------------------------------
T.section("A sensitive key masks its whole subtree, never recurses into it")
--------------------------------------------------------------------------------
do
  -- Children whose own key is unrecognized are protected only by the parent key.
  -- Recursing into a matched parent exposed every one of these.
  local out = encoded(redact({
    credentials = { key = "AKIA_LEAK", pass = "p_LEAK" },
    secret = { data = "s_LEAK" },
    auth = { user = "alice", pass = "a_LEAK" },
    cookie = { jar = "c_LEAK" },
    visible = { note = "keep me" },
  }))
  T.excludes("credentials subtree key masked", out, "AKIA_LEAK")
  T.excludes("credentials subtree pass masked", out, "p_LEAK")
  T.excludes("secret subtree masked", out, "s_LEAK")
  T.excludes("auth subtree masked", out, "a_LEAK")
  T.excludes("cookie subtree masked", out, "c_LEAK")
  T.contains("unrelated subtree preserved", out, "keep me")
end

--------------------------------------------------------------------------------
T.section("Generic fragment plus a credential noun (X-Auth-Key and friends)")
--------------------------------------------------------------------------------
do
  T.check("X-Auth-Key IS sensitive", isSensitiveKey("X-Auth-Key"))
  T.check("auth_key IS sensitive", isSensitiveKey("auth_key"))
  T.check("authKey IS sensitive", isSensitiveKey("authKey"))
  T.check("token_secret IS sensitive", isSensitiveKey("token_secret"))
  -- The noun rule must not undo the anchoring.
  T.check("AuthFlow still not sensitive", not isSensitiveKey("AuthFlow"))
  T.check("AuthParameters still not sensitive", not isSensitiveKey("AuthParameters"))
  T.check("author still not sensitive", not isSensitiveKey("author"))
  T.check("primary_key not sensitive on its own", not isSensitiveKey("primary_key"))

  local out = encoded(redact({ ["X-Auth-Key"] = "CF_GLOBAL_KEY_LEAK", ["Content-Type"] = "application/json" }))
  T.excludes("X-Auth-Key value masked", out, "CF_GLOBAL_KEY_LEAK")
  T.contains("Content-Type preserved", out, "application/json")
end

--------------------------------------------------------------------------------
T.section("JSON bodies are decoded, not pattern matched")
--------------------------------------------------------------------------------
do
  -- `[^"]*` stopped at the first escaped quote, leaving the tail of the
  -- credential in the output and producing invalid JSON.
  local body = '{"password":"he said \\"hi\\" ok","next":"visible"}'
  local out = redact(body)
  T.excludes("escaped-quote password fully masked", out, "hi")
  T.contains("sibling still present", out, "visible")
  T.check("output is valid JSON", (pcall(function()
    return JSON:decode(out)
  end)), out)

  -- Numbers must survive encoding: this is what makes the assertions above real.
  local withNumber = encoded(redact({ expires = 3600, password = "hunter2" }))
  T.contains("numeric field encodes", withNumber, "3600")
  T.excludes("password beside a number masked", withNumber, "hunter2")
end

--------------------------------------------------------------------------------
T.section("A session token in a URL path segment is masked")
--------------------------------------------------------------------------------
do
  T.check("stok IS sensitive", isSensitiveKey("stok"))
  -- Last-word matching: each holds the letters, "last_ok" once its "_" is stripped.
  T.check("stoke is not sensitive", not isSensitiveKey("stoke"))
  T.check("last_ok is not sensitive", not isSensitiveKey("last_ok"))
  T.check("isTokenized is not sensitive", not isSensitiveKey("isTokenized"))

  local out = redact("http://192.0.2.1:443/stok=PATH_TOKEN_LEAK/ds")
  T.check("path token masked, the path after it kept", out == "http://192.0.2.1:443/stok=" .. REDACTED .. "/ds", out)

  out = redact("http://192.0.2.1/stok=PATH_TOKEN_LEAK/ds?access_token=QUERY_TOKEN_LEAK&seq=7")
  T.check(
    "pairs after a path token still masked",
    out == "http://192.0.2.1/stok=" .. REDACTED .. "/ds?access_token=" .. REDACTED .. "&seq=7",
    out
  )

  out = redact("http://192.0.2.1/v=1/stok=PATH_TOKEN_LEAK/ds")
  T.check("a readable path pair does not hide the next", out == "http://192.0.2.1/v=1/stok=" .. REDACTED .. "/ds", out)

  out = redact("http://192.0.2.1/app?stok=QUERY_STOK_LEAK&seq=7")
  T.check("stok query parameter masked", out == "http://192.0.2.1/app?stok=" .. REDACTED .. "&seq=7", out)

  out = redact("http://192.0.2.1/stoke=visible/ds?last_ok=1")
  T.check("keys that only contain the letters stay readable", out == "http://192.0.2.1/stoke=visible/ds?last_ok=1", out)

  out = redact('{"error_code":0,"result":{"stok":"BODY_STOK_LEAK","start_seq":7}}')
  T.check("a stok in a JSON answer masked", not out:find("BODY_STOK_LEAK", 1, true), out)

  -- One loop, not a call per segment: a long run of path pairs must neither overflow nor leak.
  out = redact("x" .. string.rep("/a=1", 5000) .. "/stok=LONG_PATH_LEAK/ds")
  T.check("a long run of path pairs still masks the token", not out:find("LONG_PATH_LEAK", 1, true))
  T.check("a long run of path pairs keeps its readable pairs", out:sub(1, 9) == "x/a=1/a=1")
end

--------------------------------------------------------------------------------
T.section("Query and form values keep their exact shape")
--------------------------------------------------------------------------------
do
  local out = redact("username=alice&password=hunter2&remember=1")
  T.check("form pairs", out == "username=alice&password=" .. REDACTED .. "&remember=1", out)

  out = redact("https://example.com/api?user=alice&access_token=tok_live_1")
  T.check("query pairs", out == "https://example.com/api?user=alice&access_token=" .. REDACTED, out)

  -- A query value's "/" is part of it: base64 carries them.
  out = redact("https://example.com/api?signature=ab/SIG_TAIL_LEAK+cd=&x=1")
  T.check(
    "query value masked through its slash",
    out == "https://example.com/api?signature=" .. REDACTED .. "&x=1",
    out
  )

  out = redact("password=ab/PASS_TAIL_LEAK&next=/home")
  T.check("form value masked through its slash", out == "password=" .. REDACTED .. "&next=/home", out)
end

--------------------------------------------------------------------------------
T.section("A URL's login is masked")
--------------------------------------------------------------------------------
do
  local out = redact("rtsp://viewer:CAM_PASS_LEAK@192.0.2.20:554/stream1")
  T.check("user and password masked", out == "rtsp://" .. REDACTED .. "@192.0.2.20:554/stream1", out)

  out = redact("https://USER_LEAK@example.com/api")
  T.check("a bare user masked", out == "https://" .. REDACTED .. "@example.com/api", out)

  out = R.text("rtsp://viewer:CAM_PASS_LEAK@192.0.2.20")
  T.check("masked by redact.text, with no path", out == "rtsp://" .. REDACTED .. "@192.0.2.20", out)

  out = redact("rtsp://viewer:p@ss_LEAK@192.0.2.20/live")
  T.check("a raw @ in the password masked whole", out == "rtsp://" .. REDACTED .. "@192.0.2.20/live", out)

  -- "'" and "," may stand raw in a login, so stopping at either would print this password whole.
  out = redact("rtsp://viewer:it's,ok_LEAK@192.0.2.20/live")
  T.check("a raw ' or , in the password masked whole", out == "rtsp://" .. REDACTED .. "@192.0.2.20/live", out)

  out = redact("rtsp://viewer:CAM_PASS_LEAK@192.0.2.20/live?token=QUERY_TOKEN_LEAK&channel=1")
  T.check(
    "a query token still masked beside the login",
    out == "rtsp://" .. REDACTED .. "@192.0.2.20/live?token=" .. REDACTED .. "&channel=1",
    out
  )

  out = redact('{"name":"Front Camera","stream":"rtsp://viewer:CAM_PASS_LEAK@192.0.2.20/live"}')
  T.excludes("a login in JSON text masked", out, "CAM_PASS_LEAK")
  T.contains("the JSON text's URL keeps its host", out, "rtsp://" .. REDACTED .. "@192.0.2.20/live")
  T.contains("the JSON text's other members kept", out, "Front Camera")

  out = encoded(redact({ name = "Front Camera", streams = { "rtsp://viewer:CAM_PASS_LEAK@192.0.2.20/live" } }))
  T.excludes("a login in a table leaf masked", out, "CAM_PASS_LEAK")
  T.contains("the table leaf keeps its host", out, "rtsp://" .. REDACTED .. "@192.0.2.20/live")
end

--------------------------------------------------------------------------------
T.section("An @ that is not a login stays readable")
--------------------------------------------------------------------------------
do
  for _, text in ipairs({
    "https://example.com?email=user@example.com",
    "https://example.com#user@example.com",
    "https://example.com/users/user@example.com",
    "GET https://example.com for user@example.com",
    '{"url":"https://example.com","email":"user@example.com"}',
  }) do
    local out = R.text(text)
    T.check("left alone: " .. text, out == text, out)
  end
end

--------------------------------------------------------------------------------
T.section("A PIN is masked, and a word that only holds pin is not")
--------------------------------------------------------------------------------
do
  local out = redact({ pin = "031-45-154", PIN = "1234", bridge_pin = "5678", userPin = "2468" })
  for _, key in ipairs({ "pin", "PIN", "bridge_pin", "userPin" }) do
    T.eq("masks " .. key, out[key], REDACTED)
  end
  out = redact('{"pin":"031-45-154","name":"Living Room Bridge"}')
  T.excludes("a JSON body's setup code masked", out, "031-45-154")
  T.contains("its other members kept", out, "Living Room Bridge")
  local readable = { ping = "pong", spinner = "on", pinned = "yes", mapping = "rooms" }
  out = redact(readable)
  for key, value in pairs(readable) do
    T.eq("keeps " .. key, out[key], value)
  end
end

--------------------------------------------------------------------------------
T.section("A compound credential name is masked where it ends the key")
--------------------------------------------------------------------------------
do
  local secret = {
    "setupCode",
    "SetupCode",
    "setup_code",
    "USER_CODES",
    "userCode",
    "PASSCODE",
    "user_passcode",
    "pin_code",
    "PinCode",
    "access_code",
    "lockCode",
    "sessionid",
    "SessionId",
    "TP_SESSIONID",
    "X-Session-Id",
    "encryptionKey",
    "Encryption_Key",
    "ssl_key",
  }
  local body = {}
  for i, key in ipairs(secret) do
    body[key] = "CODE_LEAK_" .. i
  end
  local out = redact(body)
  for _, key in ipairs(secret) do
    T.eq("masks " .. key, out[key], REDACTED)
  end
  local readable = {
    passcode_type = "userpw",
    MaxPINCodeLength = 8,
    error_code = 3,
    code = 200,
    status_code = 404,
    sessionTimeout = 300,
    encryption_type = "AES",
    ssl_cert = "client.pem",
    ssl_verify_peer = true,
  }
  out = redact(readable)
  for key, value in pairs(readable) do
    T.eq("keeps " .. key, out[key], value)
  end
  out = redact("https://example.com/api/thermostats?sessionid=SESSION_LEAK&serialnumber=123456")
  T.excludes("a session id in a query masked", out, "SESSION_LEAK")
  T.contains("the other query values kept", out, "serialnumber=123456")
end

--------------------------------------------------------------------------------
T.section("A log line shows a value as it is at Ultra, and masked below it")
--------------------------------------------------------------------------------
do
  local log = require("lib.logging")
  local body = { pin = "031-45-154", name = "Living Room Bridge" }
  log:setLogLevel(log.LogLevel.TRACE)
  T.eq("masked at Trace", R.forLog(body).pin, REDACTED)
  log:setLogLevel(log.LogLevel.ULTRA)
  T.eq("as it is at Ultra", R.forLog(body).pin, "031-45-154")
  T.eq("while what leaves the controller is still masked", R.value(body).pin, REDACTED)
  log:setLogLevel(log.LogLevel.INFO)
end

T.finish()
