require("c4_shim")
local T = require("testlib")
local F = require("c4_fixtures")
local Client = require("schlage.client")
local Transport = require("schlage.transport")

local transport = Transport.new({ api_url = "https://test.invalid", timeout = 15, api_key = "synthetic-key" })
local http, clock = F.captureHttpTransfers(), F.virtualClock()
local requests, refreshes = http.requests, 0
local account = { generation = 1 }
function account:ensure(callback, force)
  if force then
    refreshes = refreshes + 1
  end
  self.session = { access_token = "synthetic-token-" .. refreshes }
  callback(self.session)
end
urlDo = function()
  error("Management requests must bypass the shared ETag cache")
end
local client = Client.new(account, transport, function()
  return clock.now() / 1000
end, function(seconds, callback)
  local timer = C4:SetTimer(seconds * 1000, callback)
  return {
    cancel = function()
      timer:Cancel()
    end,
  }
end)
local rows, err
local function receive(value, problem)
  rows, err = value, problem
end
local function request()
  return requests[#requests]
end

T.section("History and Users use authenticated, per-lock reads")
client:read_management("synthetic/id?", "history", receive)
T.eq(
  "history GET path bounds and orders the request",
  request().url,
  "https://test.invalid/devices/synthetic%2Fid%3F/logs?limit=50&sort=desc"
)
T.eq("history method", request().method, "GET")
T.eq("history access token", request().headers.Authorization, "Bearer synthetic-token-0")
local events = JSON:newArray({})
for index = 1, 51 do
  events[index] = { createdAt = "2026-01-01T00:00:00Z" }
end
request().reply(nil, 200, {}, events)
T.eq("history caps even an oversized reply", #rows, 50)
client:read_management("second", "users", receive)
T.eq(
  "code storage is keyed by the selected lock",
  request().url,
  "https://test.invalid/devices/second/storage/accesscode"
)
request().reply(nil, 200, {}, "[]")
T.eq("valid empty users list", rows, {})
T.eq("empty response succeeds", err, nil)
for _, body in ipairs({ "{}", "[false]", "[null]", "[{},null]", "[" .. string.rep("{},", 250) .. "{}]" }) do
  client:read_management("second", "users", receive)
  request().reply(nil, 200, {}, body)
  T.eq("invalid or oversized list never becomes empty success", err.category, "malformed_response")
  T.eq("invalid reply produces no rows", rows, nil)
end

client:read_management("second", "users", receive)
T.eq("requests fresh bytes with no HTTP cache", request().headers["Cache-Control"], "no-cache, no-store")
request().reply(nil, 200, { ETag = "synthetic-tag" }, "[]")
client:read_management("second", "users", receive)
T.eq("no cache validator is sent for the previous response", request().headers["If-None-Match"], nil)
request().reply(nil, 304, { ETag = "synthetic-tag" })
T.eq("an unsolicited 304 fails without replaying the previous body", err.code, 304)
T.eq("no cached rows are returned", rows, nil)
client:read_management("second", "users", receive)
request().reply(nil, 200, {}, string.rep(" ", 1024 * 1024 + 1))
T.eq("the transfer refuses oversized bodies", err.category, "malformed_response")

T.section("Permission errors, renewal, and shared Retry-After")
client:read_management("second", "users", receive)
request().reply(nil, 403, {}, '{"message":"private refusal"}')
T.eq("permission failure preserves its status", err.code, 403)
T.eq("permission denial does not renew", refreshes, 0)
T.eq("failure never returns the raw body", err.body, nil)

client:read_management("second", "users", receive)
local before_retry = #requests
request().reply(nil, 401, {}, "{}")
T.eq("unauthorized retries a read after one renewal", #requests, before_retry + 1)
T.eq("retried read uses the renewed token", request().headers.Authorization, "Bearer synthetic-token-1")
request().reply(nil, 401, {}, "{}")
T.eq("a second unauthorized response stops", err.category, "unauthorized")
T.eq("only one renewal", refreshes, 1)

local cooldown
client.on_management_rate_limit = function(failure)
  cooldown = failure.retry_after
end
client:read_management("second", "history", receive)
request().reply(nil, 429, { ["Retry-After"] = "73" }, "{}")
T.eq("rate limit shares cooldown with polling and writes", cooldown, 73)
T.eq("caller receives Retry-After", err.retry_after, 73)
client.can_request = function()
  return false, 72
end
local before_blocked = #requests
client:read_management("second", "users", receive)
T.eq("an active cooldown prevents a cloud call", #requests, before_blocked)
T.eq("blocked caller sees remaining cooldown", err.retry_after, 72)
client.can_request = nil

T.section("Cancellation and account generation")
local handle = client:read_management("second", "history", receive)
local cancelled = request()
handle.cancel()
T.truthy("cancels the actual transfer", cancelled.cancelled)
cancelled.reply(nil, 200, {}, "[]")
T.eq("late reply cannot revive a cancelled read", err.category, "cancelled")
client:read_management("second", "users", receive)
account.generation = account.generation + 1
request().reply(nil, 200, {}, "[]")
T.eq("obsolete account response is discarded", err.category, "cancelled")
client:read_management("second", "users", receive)
client:cancel()
T.truthy("invalidation cancels outstanding management reads", request().cancelled)
T.eq("invalidation reports cancellation", err.category, "cancelled")
T.section("Staggered authorization errors share a renewed token")
client:read_management("first", "users", receive)
local earlier = request()
client:read_management("second", "users", receive)
local later = request()
local before_renewal = refreshes
earlier.reply(nil, 401, {}, "{}")
request().reply(nil, 200, {}, "[]")
local before_second_retry = #requests
later.reply(nil, 401, {}, "{}")
T.eq("the later 401 still issues its own retry", #requests, before_second_retry + 1)
T.eq("the later 401 reuses the token the first read renewed", refreshes, before_renewal + 1)
T.eq("the retry uses the new bearer", request().headers.Authorization, "Bearer synthetic-token-" .. refreshes)
request().reply(nil, 200, {}, "[]")

T.section("History and Users return public fields only")
client:lock_users("second", false, receive)
request().reply(
  nil,
  200,
  {},
  '[{"accesscodeId":"guest","friendlyName":"Guest","disabled":1,"accessCode":"008421"},'
    .. '{"accesscodeId":"owner","friendlyName":"Owner","disabled":false,"notification":"sentinel-private"}]'
)
T.eq("named users preserve disabled status", rows, {
  { id = "guest", name = "Guest", enabled = false },
  { id = "owner", name = "Owner", enabled = true },
})
T.excludes("background Users replies omit the real-shaped PIN", JSON:encode(rows), "008421")
T.excludes("user replies contain no raw cloud fields", JSON:encode(rows), "sentinel")

client:lock_history("second", receive)
request().reply(
  nil,
  200,
  {},
  '[{"createdAt":"2026-01-01T01:00:00+01:00","message":{"eventCode":4}},'
    .. '{"createdAt":"2026-01-01T00:00:01Z","message":{"eventCode":2,"keypadUuid":"guest","pin":"sentinel-pin"}},'
    .. '{"createdAt":"2026-01-01T00:00:01Z","message":{"eventCode":2,"keypadUuid":"unavailable"}}]'
)
T.eq(
  "history attribution reads users on the same lock",
  request().url,
  "https://test.invalid/devices/second/storage/accesscode"
)
request().reply(nil, 200, {}, '[{"accesscodeId":"guest","friendlyName":"Guest","accessCode":"008421"}]')
T.eq("events preserve equal timestamps and use localizable UTC epoch values", rows, {
  { id = 2, at = 1767225601, action = "Unlocked", source = "Guest" },
  { id = 3, at = 1767225601, action = "Unlocked", source = "Keypad" },
  { id = 1, at = 1767225600, action = "Unlocked", source = "Thumbturn" },
})
T.excludes("history replies contain no raw cloud fields", JSON:encode(rows), "sentinel")

client:lock_history("second", receive)
request().reply(nil, 200, {}, '[{"createdAt":"2026-01-01T00:00:01Z","message":{"eventCode":2,"keypadUuid":"guest"}}]')
request().reply(nil, 403, {}, "{}")
T.eq("restricted user list retains keypad history with source fallback", rows[1].source, "Keypad")
client:lock_history("second", receive)
request().reply(nil, 200, {}, '[{"createdAt":"2026-02-30T00:00:00Z","message":"RESET_LOGS"}]')
T.eq("invalid timestamps are rejected", err.category, "malformed_response")
T.section("History finishes while optional attribution is still waiting")
client:lock_history("second", receive)
request().reply(nil, 200, {}, '[{"createdAt":"2026-01-01T00:00:01Z","message":{"eventCode":2,"keypadUuid":"guest"}}]')
local lookup = request()
clock.run(10000)
T.eq("History falls back to the source from its original event", rows[1].source, "Keypad")
T.truthy("optional attribution is cancelled at the budget", lookup.cancelled)
lookup.reply(nil, 200, {}, '[{"accesscodeId":"guest","friendlyName":"Guest","accessCode":"008421"}]')
T.eq("late attribution cannot overwrite the completed History response", rows[1].source, "Keypad")
client:lock_history("second", receive)
local no_identifier = request()
no_identifier.reply(nil, 200, {}, '[{"createdAt":"2026-01-01T00:00:01Z","message":{"eventCode":2}}]')
T.eq("keypad events without identifiers do not start the extra Users GET", request(), no_identifier)

T.section("Users fetch the current PIN without retaining a previous result")
client:lock_users("second", true, receive)
request().reply(
  nil,
  200,
  {},
  '[{"accesscodeId":"guest","friendlyName":"Guest","accessCode":42,"accessCodeLength":6},'
    .. '{"accesscodeId":"unavailable","friendlyName":"Unavailable","accessCode":"invalid-pin"},'
    .. '{"accesscodeId":"no-width","friendlyName":"No width","accessCode":42},'
    .. '{"accesscodeId":"conflict","friendlyName":"Conflict","accessCode":"0042","accessCodeLength":6}]'
)
T.eq("numeric PIN uses the reported width", rows[1].pin, "000042")
T.eq("malformed PIN is omitted", rows[2].pin, nil)
T.eq("numeric PIN without width is omitted", rows[3].pin, nil)
T.eq("text PIN with inconsistent width is omitted", rows[4].pin, nil)
local first_users = request()
client:lock_users("second", true, receive)
T.neq("each Users request reaches Schlage", request(), first_users)
request().reply(nil, 200, {}, '[{"accesscodeId":"guest","friendlyName":"Guest","accessCode":"0018"}]')
T.eq("new cloud value replaces the previous value", rows[1].pin, "0018")
client:lock_users("second", true, receive)
request().reply(nil, 503, {}, "{}")
T.eq("failed Users read never returns a previously read PIN", rows, nil)
T.eq("failed read remains an error", err.category, "transient_error")

T.section("Management reads stay private even with debug switches on")
local writes = 0
local native_persist = C4.PersistSetValue
function C4:PersistSetValue()
  writes = writes + 1
end
local ok, failure, transcript = T.capture(function()
  DEBUGPRINT, DEBUG_URL, DEBUG_RFN = true, true, true
  client:lock_users("second", true, receive)
  request().reply(
    nil,
    200,
    {},
    '[{"accesscodeId":"guest","friendlyName":"Guest","accessCode":802163,"accessCodeLength":6}]'
  )
end)
C4.PersistSetValue = native_persist
T.truthy("reading users succeeded", ok, failure)
T.eq("authorized Users response received the test PIN", rows[1].pin, "802163")
T.excludes("raw PIN never reaches the captured output", transcript, "802163")
T.falsy("raw debug switches stay disabled", DEBUGPRINT or DEBUG_URL or DEBUG_RFN)
T.eq("user lists are never persisted", writes, 0)
http.restore()
clock.restore()
T.finish()
