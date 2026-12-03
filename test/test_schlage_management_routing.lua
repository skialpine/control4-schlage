require("c4_shim")
require("lib.utils")
local T = require("testlib")
local Bridge = require("schlage.bridge")
local Companion = require("schlage.companion")
local Registry = require("schlage.registry")
local bindings = require("lib.bindings")
local F = require("c4_fixtures")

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
function C4:SendToDevice(id, command, params)
  if command == "SCHLAGE_MANAGEMENT_RESULT" then
    sent[#sent + 1] = { id = id, params = params }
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
T.eq("cloud read derives the lock from the binding", reads[1].id, "first")
T.eq("the second companion hits its own lock", reads[2].id, "second")
reads[2].finish({ { id = 1, at = 1, action = "Unlocked", source = "Keypad" } })
reads[1].finish({ { id = "named", name = "Guest", enabled = true } })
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

T.section("Companions only accept their current matching reply")
local provider, nonce, replies = account_id, 0, {}
local clock = F.virtualClock()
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
  send = function() end,
  send_management = function() end,
})
companion:refresh()
local function receive(rows, err)
  replies[#replies + 1] = { rows = rows, err = err }
end
companion:read_management("history", receive)
companion:read_management("history", function()
  error("unexpected background reply")
end, true)
T.falsy("foreign provider cannot answer", companion:take_management(999, "1", "history", "2", { rows = {} }))
T.falsy("wrong request cannot answer", companion:take_management(account_id, "1", "history", "wrong", { rows = {} }))
T.truthy("matching reply accepted", companion:take_management(account_id, "1", "history", "2", { rows = {} }))
companion:read_management("history", receive)
companion:refresh()
T.falsy("rebind discards the previous reply", companion:take_management(account_id, "1", "history", "3", { rows = {} }))
companion:read_management("users", receive)
provider = 999
T.falsy(
  "changing the binding immediately invalidates the sender",
  companion:take_management(account_id, "4", "users", "5", { rows = {} })
)
T.eq("only the current reply was used", #replies, 1)
clock.run(45000)
T.eq("a request without a valid reply ends on timeout", replies[2].err, "transport_error")
clock.restore()
T.finish()
