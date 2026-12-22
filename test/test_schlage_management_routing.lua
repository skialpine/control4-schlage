require("c4_shim")
require("lib.utils")
local T = require("testlib")
local Bridge = require("schlage.bridge")
local Companion = require("schlage.companion")
local Registry = require("schlage.registry")
local bindings = require("lib.bindings")
local F = require("c4_fixtures")
local log = require("lib.logging")

bindings:reset()
local account_id, left, right = C4:GetDeviceID(), 201, 202
function C4:GetDevicesByC4iName(name)
  return name == Registry.DRIVER and { [left] = "First lock", [right] = "Second lock" } or {}
end

local bridge = Bridge.new({ bindings = bindings })
local function lock(id)
  return { id = id, name = id, supported = true, connected = true }
end
bridge:ingest("account-first", { lock("first"), lock("second") })
local a = bridge.registry:binding("first").bindingId
local b = bridge.registry:binding("second").bindingId
C4:Bind(account_id, a, left, Registry.INPUT, Registry.CLASS)
C4:Bind(account_id, b, right, Registry.INPUT, Registry.CLASS)

local reads, sent = {}, {}
bridge.on_management_read = function(id, kind, finish)
  local read = { id = id, kind = kind, finish = finish }
  reads[#reads + 1] = read
  return {
    cancel = function()
      read.cancelled = true
    end,
  }
end
function C4:SendToDevice(id, command, params, _, log_command)
  if command == "SCHLAGE_MANAGEMENT_RESULT" then
    sent[#sent + 1] = { id = id, params = params, log_command = log_command }
  end
end
local function subscribe(binding, child, nonce)
  bridge:request(binding, "REFRESH_STATE", { CHILD = tostring(child), NONCE = nonce })
end
local function read(binding, child, nonce, kind, request)
  bridge:request(binding, "MANAGEMENT_READ", { CHILD = tostring(child), NONCE = nonce, KIND = kind, REQUEST = request })
end
subscribe(a, left, "left")
subscribe(b, right, "right")

T.section("Management reads are isolated on the selected connection")
read(a, right, "right", "users", "foreign")
read(a, left, "wrong", "users", "wrong")
T.eq("unbound and stale nonce requests do not reach the cloud", #reads, 0)
read(a, left, "left", "users", "users-1")
read(b, right, "right", "history", "history-2")
read(a, left, "left", "users_probe", "late-probe")
T.eq("a delayed probe cannot replace the explicit read at the bridge", #reads, 2)
T.eq("cloud read derives the lock from the binding", reads[1].id, "first")
T.eq("the second companion hits its own lock", reads[2].id, "second")
reads[2].finish({ { id = 1, at = 1, action = "Unlocked", source = "Keypad" } })
log:setLogLevel("6 - Ultra")
log:setLogMode("Print")
local ok, failure, output = T.capture(function()
  reads[1].finish({ { id = "named", name = "Guest", enabled = true, pin = "803672" } })
end)
log:setLogMode("Off")
T.truthy("the explicit Users response is delivered", ok, failure)
T.contains("the intended companion receives the PIN", sent[2].params.JSON, "803672")
T.eq("Director command logging is explicitly disabled", sent[2].log_command, false)
T.excludes("Ultra trace omits the PIN", output, "803672")
T.eq("only the requesting companion receives its history", sent[1].id, right)
T.eq("only the requesting companion receives its users", sent[2].id, left)
T.eq(
  "the reply echoes the request and nonce",
  { sent[1].params.REQUEST, sent[1].params.NONCE },
  { "history-2", "right" }
)

read(a, left, "left", "users", "older")
read(a, left, "left", "users", "newer")
T.truthy("repeated reads cancel their predecessor", reads[3].cancelled)
reads[3].finish({})
subscribe(a, left, "rebound")
reads[4].finish({})
T.eq("obsolete requests and subscriptions produce no replies", #sent, 2)
read(b, right, "right", "history", "before-removal")
bridge:ingest("account-first", { lock("first") })
T.truthy("removal cancels the old cloud request", reads[5].cancelled)
bridge:ingest("account-first", { lock("first"), lock("second") })
reads[5].finish({})
T.eq("a removed lock's result is discarded", #sent, 2)
read(a, left, "rebound", "users", "before-signout")
bridge:invalidate()
reads[6].finish({})
T.eq("a signed-out account's result is discarded", #sent, 2)
local unsupported = lock("first")
unsupported.supported = false
bridge:ingest("account-first", { unsupported })
read(a, left, "rebound", "users", "unsupported")
T.eq("unsupported locks get an immediate reply", JSON:decode(sent[3].params.JSON).error, "management_unavailable")

T.section("Keypad mutations derive the current target from the binding")
bridge:ingest("account-first", { lock("first"), lock("second") })
subscribe(a, left, "keypad-left")
local started, complete = 0, nil
bridge.on_keypad_change = function(device, request, current, callback)
  started = started + 1
  T.eq("mutation resolves the left physical lock", device.id, "first")
  T.eq("only the scoped mutation receives the submitted PIN", request.pin, "0084")
  T.truthy("the routed request is current", current())
  complete = callback
  return { cancel = function() end }
end
local function mutate(binding, child, nonce, request)
  bridge:request(binding, "MANAGEMENT_READ", {
    CHILD = tostring(child),
    NONCE = nonce,
    KIND = "keypad",
    REQUEST = request,
    JSON = '{"action":"add","name":"Guest","pin":"0084"}',
  })
end
mutate(a, right, "keypad-left", "wrong")
T.eq("a different child cannot mutate the lock", started, 0)
mutate(a, left, "keypad-left", "valid")
mutate(a, left, "keypad-left", "duplicate")
T.eq("only one mutation reaches the backend", started, 1)
T.eq("duplicate submission is refused", JSON:decode(sent[#sent].params.JSON).error, "keypad_busy")
subscribe(a, left, "rotated")
local before = #sent
complete({ { pin = "0084" } })
T.eq("late mutation results cannot publish PINs after rebinding", #sent, before)

T.section("Companions only accept their current matching reply")
local provider, nonce, replies, outgoing = account_id, 0, {}, {}
local clock = F.virtualClock()
local registered
local companion = Companion.new({
  nonce = function()
    nonce = nonce + 1
    return tostring(nonce)
  end,
  provider = function()
    return provider
  end,
  persist = {
    get = function()
      return {}
    end,
  },
  schedule = function(seconds, callback)
    local timer = C4:SetTimer(seconds * 1000, callback)
    return {
      cancel = function()
        timer:Cancel()
      end,
    }
  end,
  on_state = function() end,
  send = function(subscription)
    registered = subscription
  end,
  send_management = function(subscription, kind, request)
    outgoing[#outgoing + 1] = { subscription = subscription, kind = kind, request = request }
  end,
})
companion:refresh()
local function receive(rows, err)
  replies[#replies + 1] = { rows = rows, err = err }
end
companion:read_management("history", receive)
T.falsy("foreign provider cannot answer", companion:take_management(999, "1", "history", "2", { rows = {} }))
T.falsy("wrong request cannot answer", companion:take_management(account_id, "1", "history", "wrong", { rows = {} }))
T.truthy("matching reply accepted", companion:take_management(account_id, "1", "history", "2", { rows = {} }))
companion:read_management("history", receive)
companion:refresh()
T.eq("refresh completes the interrupted History request", replies[2].err, "management_unavailable")
T.falsy(
  "refresh discards the previous reply",
  companion:take_management(account_id, "1", "history", "3", { rows = {} })
)
companion:read_management("users", receive)
provider = 999
T.falsy(
  "changing the binding immediately invalidates the sender",
  companion:take_management(account_id, "4", "users", "5", { rows = {} })
)
T.eq("the stale replies did not complete a request", #replies, 2)
clock.run(45000)
T.eq("a request without a valid reply ends on timeout", replies[3].err, "transport_error")
T.eq("the aborted History timer did not fire a second callback", #replies, 3)
provider = account_id
companion:refresh()
companion:read_management("users", receive)
local user_request = outgoing[#outgoing]
local probed
companion:read_management("users_probe", function(rows)
  probed = rows and #rows
end)
T.eq("users probe leaves the explicit PIN request in flight", outgoing[#outgoing], user_request)
T.falsy(
  "a probe result cannot satisfy a PIN request",
  companion:take_management(account_id, user_request.subscription, "users_probe", user_request.request, { rows = {} })
)
T.truthy(
  "matching explicit Users request accepts its reply",
  companion:take_management(
    account_id,
    user_request.subscription,
    "users",
    user_request.request,
    { rows = { { id = "sample", pin = "0042" } } }
  )
)
T.eq("the probe is answered by the same reply, not left waiting", probed, 1)
T.eq("PIN is forwarded only in the matching reply", replies[4].rows[1].pin, "0042")
T.eq("completed requests retain no PIN rows", next(companion.management), nil)
companion:read_management("users", receive)
companion:refresh()
T.eq("refresh completes the interrupted Users request", replies[5].err, "management_unavailable")
local joined_err
companion:read_management("users", function() end)
companion:read_management("users_probe", function(_, err)
  joined_err = err
end)
clock.run(45000)
T.eq("a probe that joined a read hears its timeout", joined_err, "transport_error")
local probe_err
companion:read_management("users_probe", function(_, err)
  probe_err = err
end)
companion:refresh()
T.eq("refresh answers a background probe too, so it is not left waiting", probe_err, "management_unavailable")
companion:read_management("history", receive)
companion:suspend()
T.eq("suspending a lock answers its outstanding request", replies[6].err, "management_unavailable")
clock.run(45000)
T.eq("once", #replies, 6)
companion:refresh()
local change_err
companion:read_management("keypad", function(_, err)
  change_err = err
end)
companion:suspend()
T.eq("a keypad change under way may have happened", change_err, "keypad_unconfirmed")
companion:refresh()
companion:read_management("keypad", function(_, err)
  T.eq("interrupted keypad operation needs readback in Schlage Home", err, "keypad_unconfirmed")
  companion:read_management("history", function() end)
  T.eq(
    "the account receives the new subscription before the follow-up History read",
    outgoing[#outgoing].subscription,
    registered
  )
end)
companion:refresh()
clock.restore()
T.finish()
