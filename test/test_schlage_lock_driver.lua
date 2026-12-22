require("c4_shim")
local T = require("testlib")
local messages, properties, variables, added, provider = {}, {}, {}, {}, 42
local in_init, early_updates = false, {}
-- Restoring saved values may set variables in Init; nothing else is published there.
local function record_update(api, name)
  if in_init and api ~= "SetVariable" then
    early_updates[#early_updates + 1] = api .. ":" .. name
  end
end
local native_property_list = C4.UpdatePropertyList
function C4:UpdatePropertyList(name, ...)
  record_update("UpdatePropertyList", name)
  return native_property_list(self, name, ...)
end
function C4:GetDevicesByC4iName(name)
  return name == "schlage_account.c4z" and { [42] = "Schlage Account" } or {}
end
function C4:GetBoundProviderDevice()
  return provider
end
function C4:UpdateProperty(name, value)
  record_update("UpdateProperty", name)
  properties[name] = value
end
function C4:AddVariable(name, value, kind, readonly)
  added[#added + 1] = { name = name, kind = kind, readonly = readonly, in_init = in_init }
  variables[name] = value
  Variables[name] = value
  return true
end
local deleted = {}
function C4:DeleteVariable(name)
  deleted[#deleted + 1] = name
  Variables[name] = nil
end
-- What the driver before the lock library left in Director.
Variables.BOLT_STATE, Variables.REQUESTED_ACTION = "locked", "unlock"
function C4:SetVariable(name, value)
  record_update("SetVariable", name)
  variables[name] = value
end
function C4:SendToProxy(binding, command, params, kind)
  messages[#messages + 1] = { binding = binding, command = command, params = params, kind = kind }
end
local originalSendToDevice = C4.SendToDevice
function C4:SendToDevice(device, command, params, allow_empty, log_command)
  if command == "SCHLAGE_KEYPAD_CHANGE" then
    messages[#messages + 1] = { device = device, command = command, params = params, log_command = log_command }
    return true
  end
  return originalSendToDevice(self, device, command, params, allow_empty, log_command)
end
local function last(command)
  for i = #messages, 1, -1 do
    if messages[i].command == command then
      return messages[i]
    end
  end
end
local function count(command)
  local n = 0
  for _, m in ipairs(messages) do
    if m.command == command then
      n = n + 1
    end
  end
  return n
end
local values = require("lib.values")
-- A lock variable's value, as lib.values holds it.
local function var(name)
  local record = values:getValue(name)
  return record and record.value
end
dofile("drivers/schlage_lock/driver.lua")
in_init = true
OnDriverInit("DIT_ADDING")
in_init = false
T.eq("companion Init publishes no properties", early_updates, {})
T.eq("a new driver has no variables to restore in Init", #added, 0)
T.eq("no network or proxy operation during Init", #messages, 0)
OnDriverLateInit("DIT_ADDING")
table.sort(deleted)
T.eq("the old driver's removed variables are deleted", deleted, { "BOLT_STATE", "REQUESTED_ACTION" })
T.eq("the lock library's variables are registered", #added, 8)
T.truthy("programming state is read-only", added[1].readonly)
T.eq(
  "driver installs strict Ultra redaction",
  require("lib.redact").forLog({ pin = "PRIVATE_PIN" }).pin,
  "***REDACTED***"
)

Properties["Log Mode"], Properties["Log Level"] = "Print and Log", "6 - Ultra"
OnPropertyChanged("Log Mode")
local function quiet(label)
  T.falsy(label, DEBUGPRINT or DEBUG_URL or DEBUG_RFN or DEBUG_WEBSOCKET or DEBUG_TIMER)
end
quiet("Ultra never enables raw companion tracing")
for _, mode in ipairs({ "Off", "Print", "Log", "Print and Log" }) do
  Properties["Log Mode"] = mode
  OnPropertyChanged("Log Mode")
  Properties["Log Level"] = "3 - Info"
  OnPropertyChanged("Log Level")
  Properties["Log Level"] = "6 - Ultra"
  OnPropertyChanged("Log Level")
  quiet("Ultra setting changes keep raw companion dumps off: " .. mode)
end
T.eq("structured companion Ultra logging remains available", require("lib.logging"):getLogLevel(), 6)
T.eq("startup offline", var("ONLINE"), false)
T.eq("startup asks its account for public state", last("REFRESH_STATE").binding, 5002)
local nonce = last("REFRESH_STATE").params.NONCE
local JSON = require("JSON")
local sequence = 0
local reported = 0
-- Ends the lock library's hold on a change nothing names (it waits briefly for a code use reported just after).
local function held()
  for name in pairs(rawget(_G, "Timer") or {}) do
    if tostring(name):match("^Lock%.ledger%.%d+%.hold$") then
      ShimFireTimers(name)
    end
  end
end
local function handoff(bolt, connected, battery, low, outcome, intent)
  sequence = sequence + 1
  if outcome then
    reported = reported + 1
  end
  ExecuteCommand("SCHLAGE_SNAPSHOT", {
    SOURCE = "42",
    NONCE = nonce,
    JSON = JSON:encode({
      sequence = sequence,
      scope = "synthetic-scope",
      id = "synthetic-id",
      online = connected,
      connected = connected,
      supported = true,
      keypad = true,
      bolt = bolt,
      name = "Test Door",
      model = "BE499WB",
      battery = battery,
      low_battery = low,
      updated_at = 1,
      outcome = outcome or "none",
      reported = reported,
      intent = intent or "",
      CAT = "sentinel-CAT",
      PIN = "sentinel-PIN",
    }),
  })
end
T.section("Proxy dispatch uses its account binding and no optimistic state")
handoff("locked", true, 88, false)
T.eq(
  "first observed lock state initializes the native proxy",
  last("LOCK_STATUS_INITIALIZE").params.LOCK_STATUS,
  "locked"
)
T.eq("initial synchronization creates no native movement event", count("LOCK_STATUS_CHANGED"), 0)
T.eq("initialization is not labeled as an external movement", last("LOCK_STATUS_INITIALIZE").params.MANUAL, nil)
T.eq("online variable independent", var("ONLINE"), true)
T.eq("valid battery", var("BATTERY_PERCENT"), 88)
T.eq("normal coarse battery", var("LOW_BATTERY"), false)
handoff("locked", true, 87, false)
T.eq("telemetry-only snapshots do not emit lock movement", count("LOCK_STATUS_CHANGED"), 0)
T.eq("telemetry still updates independently", var("BATTERY_PERCENT"), 87)
ReceivedFromProxy(5001, "UNLOCK")
T.eq("unlock goes through account binding", last("LOCK_INTENT").binding, 5002)
T.eq("explicit unlock intent", last("LOCK_INTENT").params.ACTION, "UNLOCK")
T.eq("command is scoped to current subscription", last("LOCK_INTENT").params.NONCE, nonce)
T.eq("request does not change reported state", var("LOCK_STATE"), "locked")
T.eq("request alone does not notify a successful movement", count("LOCK_STATUS_CHANGED"), 0)
T.eq("the command waits", var("COMMAND_OUTCOME"), "pending")
handoff("locked", true, 87, false, "pending", "unlock")
handoff("unlocked", true, 87, false, "pending", "unlock")
T.eq("reported unlock emits a live native state change", last("LOCK_STATUS_CHANGED").params.LOCK_STATUS, "unlocked")
T.eq("the change is Control4's", last("LOCK_STATUS_CHANGED").params.SOURCE, "Control4")
T.eq(
  "matching Control4 command uses the commanded notification path",
  last("LOCK_STATUS_CHANGED").params.MANUAL,
  "false"
)
T.eq("the command is confirmed", var("COMMAND_OUTCOME"), "confirmed")
T.eq(
  "native update targets the lock proxy as a notification",
  { last("LOCK_STATUS_CHANGED").binding, last("LOCK_STATUS_CHANGED").kind },
  { 5001, "NOTIFY" }
)
local before = count("LOCK_STATUS_CHANGED")
handoff("unlocked", true, 87, false, "confirmed", "unlock")
T.eq("duplicate observed position produces no duplicate movement", count("LOCK_STATUS_CHANGED"), before)
handoff("locked", true, 87, false, "confirmed", "unlock")
held()
T.eq(
  "subsequent reported lock also emits a live native change",
  last("LOCK_STATUS_CHANGED").params.LOCK_STATUS,
  "locked"
)
T.eq(
  "outside change is not attributed to the previous confirmed command",
  last("LOCK_STATUS_CHANGED").params.MANUAL,
  "true"
)
T.eq("an outside change is Schlage Home's", last("LOCK_STATUS_CHANGED").params.SOURCE, "Schlage Home")
handoff("unlocked", true, 87, false)
T.eq(
  "outside change with no pending action uses the external notification path",
  last("LOCK_STATUS_CHANGED").params.MANUAL,
  "true"
)
ReceivedFromProxy(5001, "LOCK")
handoff("unlocked", true, 87, false, "pending", "lock")
handoff("locked", true, 87, false, "pending", "lock")
T.eq("a later matching Control4 lock uses the commanded path", last("LOCK_STATUS_CHANGED").params.MANUAL, "false")
ReceivedFromProxy(5001, "UNLOCK")
handoff("locked", true, 87, false, "unconfirmed", "unlock")
T.eq("an unconfirmed command fails", var("COMMAND_OUTCOME"), "failed: Schlage did not confirm it")
handoff("unlocked", true, 87, false, "unconfirmed", "unlock")
held()
T.eq("a failed command cannot own a later observed change", last("LOCK_STATUS_CHANGED").params.MANUAL, "true")
before = count("LOCK_INTENT")
ReceivedFromProxy(5002, "LOCK")
T.eq("wrong proxy binding is ignored", count("LOCK_INTENT"), before)
ReceivedFromProxy(5001, "LOCK")
T.eq("lock accepted", last("LOCK_INTENT").params.ACTION, "LOCK")
handoff("locked", true, 87, false, "confirmed", "lock")
ReceivedFromProxy(5001, "TOGGLE")
T.eq("a toggle of a locked lock asks the account to unlock", last("LOCK_INTENT").params.ACTION, "UNLOCK")
ReceivedFromProxy(5001, "TOGGLE")
T.eq(
  "a second tap before the lock moves repeats it, as Navigator still shows locked",
  last("LOCK_INTENT").params.ACTION,
  "UNLOCK"
)
handoff("locked", true, 87, false, "confirmed", "lock")
ReceivedFromProxy(5001, "UNLOCK")
handoff("locked", true, 87, false, "rejected: offline", "unlock")
T.eq("a rejection fails the command", var("COMMAND_OUTCOME"), "failed: Schlage refused it: offline")
ReceivedFromProxy(5001, "UNLOCK")
handoff("locked", true, 87, false, "rejected: offline", "unlock")
T.eq("the same rejection again fails it again", var("COMMAND_OUTCOME"), "failed: Schlage refused it: offline")
ReceivedFromProxy(5001, "UNLOCK")
handoff("locked", true, 87, false, "pending", "unlock")
handoff("unlocked", true, 87, false, "confirmed", "unlock")

T.section("A command for where the lock already shows is confirmed only once Schlage confirms it")
ReceivedFromProxy(5001, "UNLOCK")
handoff("unlocked", true, 87, false, "queued", "unlock")
T.eq("queued is not confirmed", var("COMMAND_OUTCOME"), "pending")
handoff("unlocked", true, 87, false, "pending", "unlock")
T.eq("nor is sent", var("COMMAND_OUTCOME"), "pending")
handoff("unlocked", true, 87, false, "unconfirmed", "unlock")
T.eq("a later failure shows", var("COMMAND_OUTCOME"), "failed: Schlage did not confirm it")
ReceivedFromProxy(5001, "UNLOCK")
handoff("unlocked", true, 87, false, "queued", "unlock")
handoff("unlocked", true, 87, false, "confirmed", "unlock")
T.eq("and a confirmation confirms it", var("COMMAND_OUTCOME"), "confirmed")
ReceivedFromProxy(5001, "UNLOCK")
reported = reported - 1
handoff("unlocked", true, 87, false, "confirmed", "unlock")
T.eq("the last command's outcome told again settles nothing", var("COMMAND_OUTCOME"), "pending")
handoff("unlocked", true, 87, false, "confirmed", "unlock")
T.eq("its own does", var("COMMAND_OUTCOME"), "confirmed")
-- Commands made before the last one's outcome: each is answered, so none runs out and fires Command failed.
ReceivedFromProxy(5001, "UNLOCK")
ReceivedFromProxy(5001, "UNLOCK")
handoff("unlocked", true, 87, false, "confirmed", "unlock")
local Lock = require("lib.lock")
T.eq("a repeated command leaves none open", #Lock.made[#Lock.made].ledger.requests, 0)
ReceivedFromProxy(5001, "UNLOCK")
ReceivedFromProxy(5001, "LOCK")
handoff("locked", true, 87, false, "confirmed", "lock")
T.eq("nor does its opposite, which the account reports nothing more of", #Lock.made[#Lock.made].ledger.requests, 0)
ReceivedFromProxy(5001, "UNLOCK")
handoff("unlocked", true, 87, false, "confirmed", "unlock")

T.section("The real lock driver sends PINs only through the secret Users notification")
ReceivedFromProxy(5001, "REQUEST_USERS")
local users_request = last("MANAGEMENT_READ").params
T.eq("explicit Navigator Users request goes to the account", users_request.KIND, "users")
local ok, failure, trace = T.capture(function()
  ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
    SOURCE = "42",
    NONCE = users_request.NONCE,
    KIND = users_request.KIND,
    REQUEST = users_request.REQUEST,
    JSON = JSON:encode({
      rows = {
        {
          id = "synthetic-code",
          name = "Guest",
          enabled = true,
          pin = "067842",
          revision = "synthetic-revision",
        },
      },
    }),
  })
end)
T.truthy("driver forwards the Users response", ok, failure)
local keypad_caps = {}
for _, message in ipairs(messages) do
  if message.command == "CAPABILITY_CHANGED" then
    keypad_caps[message.params.NAME] = message.params.VALUE
  end
end
T.eq("successful Users read enables the native Users list", keypad_caps.max_users, "250")
T.eq("the connected keypad enables native editing", keypad_caps.can_edit_user_pin, "True")
T.contains("the PIN reaches the native Users proxy", last("USERS").params, "<passcode>067842</passcode>")
T.excludes("the driver trace does not contain the PIN", trace, "067842")
T.excludes(
  "the PIN is not published as a project property or variable",
  JSON:encode({ properties, variables }),
  "067842"
)

T.section("Native edit confirms only the fresh cloud result")
local incoming = { USER_ID = "1", USER_NAME = "Updated Guest", PASSCODE = "009741", IS_ACTIVE = "false" }
local dispatched = T.capture(function()
  ReceivedFromProxy(5001, "EDIT_USER", incoming)
end)
T.truthy("native edit dispatches", dispatched)
-- The edit reads the user as Schlage has them now, to send only what changed.
local fresh_read = last("MANAGEMENT_READ").params
T.eq("the edit reads the users first", fresh_read.KIND, "users")
ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
  SOURCE = "42",
  NONCE = fresh_read.NONCE,
  KIND = fresh_read.KIND,
  REQUEST = fresh_read.REQUEST,
  JSON = JSON:encode({
    rows = {
      { id = "synthetic-code", name = "Guest", enabled = true, pin = "067842", revision = "synthetic-revision" },
    },
  }),
})
local routed = last("SCHLAGE_KEYPAD_CHANGE")
T.eq("the PIN command targets only the bound account", routed.device, 42)
T.eq("the PIN command disables Director command logging", routed.log_command, false)
local change_request = routed.params
T.eq("edit uses the identity-scoped keypad slot", change_request.KIND, "keypad")
T.eq("the mutation names the mapped cloud record", JSON:decode(change_request.JSON), {
  action = "edit",
  revision = "synthetic-revision",
  id = "synthetic-code",
  name = "Updated Guest",
  pin = "009741",
  enabled = false,
})
T.eq("no success before readback", count("USER_CHANGED"), 0)
ReceivedFromProxy(5001, "REQUEST_USERS")
local pre_edit_list = last("MANAGEMENT_READ").params
local acknowledged, reason, output = T.capture(function()
  ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
    SOURCE = "42",
    NONCE = change_request.NONCE,
    KIND = change_request.KIND,
    REQUEST = change_request.REQUEST,
    JSON = JSON:encode({
      rows = { { id = "synthetic-code", name = "Updated Guest", enabled = false, pin = "009741" } },
    }),
  })
end)
T.truthy("driver delivers authoritative mutation confirmation", acknowledged, reason)
T.eq("the app receives the required confirmed PIN for this user", last("USER_CHANGED").params.PASSCODE, "009741")
T.eq("the app sees the disabled state", last("USER_CHANGED").params.IS_ACTIVE, "false")
T.excludes("the confirmation never traces the PIN", output, "009741")
local refreshed_list = last("MANAGEMENT_READ").params
T.neq("confirmation supersedes a Users request started before the edit", refreshed_list.REQUEST, pre_edit_list.REQUEST)
local before_list = count("USERS")
ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
  SOURCE = "42",
  NONCE = pre_edit_list.NONCE,
  KIND = "users",
  REQUEST = pre_edit_list.REQUEST,
  JSON = JSON:encode({ rows = { { id = "synthetic-code", name = "Guest", enabled = true, pin = "067842" } } }),
})
T.eq("a stale Users reply cannot replace the updated PIN", count("USERS"), before_list)

T.section("Native delete goes through when the user is as Users listed them")
-- The replies come from the account's own client, so what a read with and without PINs carries is the real thing.
local records
local strict = JSON:new({ strictTypes = true })
local users_client = require("schlage.client").new({
  generation = 1,
  ensure = function(_, callback)
    callback({ access_token = "synthetic-token" })
  end,
}, {
  management = function(_, _, _, _, callback)
    callback(strict:decode(records))
  end,
})
local revisions = { account = { generation = 1 }, revision_key = string.rep("k", 32) }
local function answer_users()
  local read = last("MANAGEMENT_READ").params
  users_client:lock_users("synthetic-lock", read.KIND == "users", function(rows)
    ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
      SOURCE = "42",
      NONCE = read.NONCE,
      KIND = read.KIND,
      REQUEST = read.REQUEST,
      JSON = JSON:encode({ rows = rows }),
    })
  end, function(record)
    return require("schlage.keypad").revision(revisions, "synthetic-lock", record)
  end)
  return read.KIND
end
local function delete_listed()
  records = '[{"accesscodeId":"synthetic-code","friendlyName":"Guest","accessCode":"067842"}]'
  ReceivedFromProxy(5001, "REQUEST_USERS")
  answer_users()
  ReceivedFromProxy(5001, "DELETE_USER", { USER_ID = last("USERS").params:match("<user_id>(%d+)</user_id>") })
end
delete_listed()
local before_delete = count("SCHLAGE_KEYPAD_CHANGE")
T.eq("the delete reads the users first, without PINs", answer_users(), "users_probe")
T.eq("the delete reaches the account", count("SCHLAGE_KEYPAD_CHANGE"), before_delete + 1)
local delete_request = last("SCHLAGE_KEYPAD_CHANGE").params
local delete_change = JSON:decode(delete_request.JSON)
T.eq("it names the listed code", { delete_change.action, delete_change.id }, { "delete", "synthetic-code" })
T.eq("it carries the revision the account checks", #(delete_change.revision or ""), 64)
ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
  SOURCE = "42",
  NONCE = delete_request.NONCE,
  KIND = delete_request.KIND,
  REQUEST = delete_request.REQUEST,
  JSON = JSON:encode({ rows = {} }),
})
delete_listed()
before_delete = count("SCHLAGE_KEYPAD_CHANGE")
records = '[{"accesscodeId":"synthetic-code","friendlyName":"Guest","accessCode":"111222"}]'
answer_users()
T.eq("a user changed elsewhere since is not deleted", count("SCHLAGE_KEYPAD_CHANGE"), before_delete)

-- A second delete before the first one's read is answered, with nothing else asking for the users.
delete_listed()
before_delete = count("SCHLAGE_KEYPAD_CHANGE")
local held_read = last("MANAGEMENT_READ").params.REQUEST
ReceivedFromProxy(5001, "DELETE_USER", { USER_ID = last("USERS").params:match("<user_id>(%d+)</user_id>") })
T.neq("a delete during another read without PINs reads again", last("MANAGEMENT_READ").params.REQUEST, held_read)
answer_users()
T.eq("the delete is sent at once, not held for a later read", count("SCHLAGE_KEYPAD_CHANGE"), before_delete + 1)

T.section("Native add sends the name and PIN, and shows the user Schlage made")
-- The last delete is answered first: one keypad change runs at a time.
delete_request = last("SCHLAGE_KEYPAD_CHANGE").params
ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
  SOURCE = "42",
  NONCE = delete_request.NONCE,
  KIND = delete_request.KIND,
  REQUEST = delete_request.REQUEST,
  JSON = JSON:encode({ rows = {} }),
})
records = "[]"
ReceivedFromProxy(5001, "REQUEST_USERS")
answer_users()
ReceivedFromProxy(5001, "ADD_USER", { USER_NAME = "Tom & Ann", PASSCODE = "024680", IS_ACTIVE = "true" })
local add_request = last("SCHLAGE_KEYPAD_CHANGE").params
T.eq("the add names no code", JSON:decode(add_request.JSON), {
  action = "add",
  name = "Tom & Ann",
  pin = "024680",
  enabled = true,
})
ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
  SOURCE = "42",
  NONCE = add_request.NONCE,
  KIND = add_request.KIND,
  REQUEST = add_request.REQUEST,
  JSON = JSON:encode({
    rows = { { id = "new-code", name = "Tom & Ann", enabled = true, pin = "024680", revision = "r1" } },
  }),
})
T.eq("Navigator hears of the user", last("USER_ADDED").params.PASSCODE, "024680")
records = '[{"accesscodeId":"new-code","friendlyName":"Tom & Ann","accessCode":"024680"}]'
answer_users()
T.contains("a name with & leaves Users well formed", last("USERS").params, "<user_name>Tom &amp; Ann</user_name>")

T.section("A History read that fails says so in History's words")
for _, failure_name in ipairs({ "management_unavailable", "malformed_response" }) do
  ReceivedFromProxy(5001, "REQUEST_HISTORY")
  local history_request = last("MANAGEMENT_READ").params
  ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
    SOURCE = "42",
    NONCE = history_request.NONCE,
    KIND = history_request.KIND,
    REQUEST = history_request.REQUEST,
    JSON = JSON:encode({ error = failure_name }),
  })
  T.contains(failure_name, last("HISTORY").params, "history: Schlage did not return it")
end

T.section("A change Schlage has not confirmed does not read as failed")
Properties["Last Command Result"] = ""
ReceivedFromProxy(5001, "ADD_USER", { USER_NAME = "Visitor", PASSCODE = "135790", IS_ACTIVE = "true" })
local unsure_request = last("SCHLAGE_KEYPAD_CHANGE").params
ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
  SOURCE = "42",
  NONCE = unsure_request.NONCE,
  KIND = unsure_request.KIND,
  REQUEST = unsure_request.REQUEST,
  JSON = JSON:encode({ error = "keypad_unconfirmed" }),
})
T.contains("it says so", properties["Last Command Result"], "Adding Visitor not confirmed: ")

T.section("Nothing changes a user while the lock is offline")
handoff("unlocked", false, 87, false)
local changes_sent = count("SCHLAGE_KEYPAD_CHANGE")
Properties["Last Command Result"] = ""
ReceivedFromProxy(5001, "ADD_USER", { USER_NAME = "Visitor", PASSCODE = "135790", IS_ACTIVE = "true" })
T.eq("the add goes nowhere", count("SCHLAGE_KEYPAD_CHANGE"), changes_sent)
T.eq("and says why", properties["Last Command Result"], "Adding Visitor failed: the lock is offline")
handoff("unlocked", true, 87, false)

T.section("Telemetry, disconnect, unknown and jam do not fabricate success")
handoff("locked", true, 0, true)
T.eq("zero battery remains known", var("BATTERY_PERCENT"), 0)
T.eq("and low", var("LOW_BATTERY"), true)
held()
local movement_count = count("LOCK_STATUS_CHANGED")
handoff("locked", false, 0, true)
T.eq("disconnect creates no movement event", count("LOCK_STATUS_CHANGED"), movement_count)
T.eq("disconnection is reported", last("ONLINE_CHANGED").params.STATE, "false")
T.eq("a disconnected lock's state is unknown", last("LOCK_STATUS_INITIALIZE").params.LOCK_STATUS, "unknown")
T.eq("ONLINE false", var("ONLINE"), false)
before = count("LOCK_INTENT")
ReceivedFromProxy(5001, "UNLOCK")
T.eq("offline command does not leave driver", count("LOCK_INTENT"), before)
T.eq("offline outcome visible", var("COMMAND_OUTCOME"), "failed: the lock is offline")
handoff("unknown", true)
T.eq("a report without battery keeps the last reading", var("BATTERY_PERCENT"), 0)
T.eq("unknown bolt reports unknown proxy status", last("LOCK_STATUS_INITIALIZE").params.LOCK_STATUS, "unknown")
before = count("LOCK_INTENT")
ReceivedFromProxy(5001, "TOGGLE")
T.eq("unknown-state toggle rejected", count("LOCK_INTENT"), before)
handoff("jammed", true)
T.eq("jam uses standard fault proxy status", last("LOCK_STATUS_CHANGED").params.LOCK_STATUS, "fault")
T.eq("fault is not labeled as an external locked/unlocked movement", last("LOCK_STATUS_CHANGED").params.MANUAL, nil)
T.eq("jam available for programming", var("JAMMED"), true)
T.excludes("raw cloud secrets never enter programming state", JSON:encode(values:getValues()), "sentinel")
provider = 0
OnBindingChanged(5002)
T.eq("unbinding immediately offline", var("ONLINE"), false)
OnDriverDestroyed()
T.section("Properties dropdown selects and safely changes the physical lock")
C4:PersistDeleteValue("SchlageIdentity")
C4:PersistDeleteValue("SchlageSelection")
provider = 0
local direct, menus = {}, {}
function C4:SendToDevice(id, command, params)
  direct[#direct + 1] = { id = id, command = command, params = params }
end
function C4:UpdatePropertyList(name, choices, value)
  record_update("UpdatePropertyList", name)
  menus[name] = { choices = choices, value = value }
  Properties[name] = value
  OnPropertyChanged(name) -- exercise protection against property-update callbacks
end
local native_unbind = C4.Unbind
function C4:Unbind(...)
  provider = 0
  return native_unbind(self, ...)
end
local function sent(command)
  for i = #direct, 1, -1 do
    if direct[i].command == command then
      return direct[i].params
    end
  end
end
local function catalog_reply()
  ExecuteCommand("SCHLAGE_CATALOG", {
    SOURCE = "42",
    NONCE = sent("SCHLAGE_CATALOG_REQUEST").NONCE,
    JSON = JSON:encode({
      ready = true,
      scope = "menu-scope",
      devices = {
        { id = "front", name = "Front Door", available = true },
        { id = "garage", name = "Garage Door", available = true },
      },
    }),
  })
end
in_init = true
OnDriverInit("DIT_STARTUP")
in_init = false
T.eq("startup Init publishes no properties or lists", early_updates, {})
OnDriverLateInit("DIT_STARTUP")
catalog_reply()
T.contains("available locks are actual Properties dropdown options", menus.Lock.choices, "Front Door,Garage Door")
T.eq("single account displayed automatically", menus["Schlage Account"].value, "42: Schlage Account")
Properties.Lock = "Front Door"
OnPropertyChanged("Lock")
catalog_reply()
local selected = sent("SCHLAGE_SELECT_LOCK")
T.eq("dropdown sends exact front-door selection", selected.ID, "front")
provider = 42
ExecuteCommand(
  "SCHLAGE_SELECTED",
  { SOURCE = "42", NONCE = selected.NONCE, ID = "front", SCOPE = "menu-scope", SUCCESS = "true" }
)
local function menu_snapshot(id)
  ExecuteCommand("SCHLAGE_SNAPSHOT", {
    SOURCE = "42",
    NONCE = last("REFRESH_STATE").params.NONCE,
    JSON = JSON:encode({
      id = id,
      scope = "menu-scope",
      sequence = 1,
      supported = true,
      connected = true,
      online = true,
      bolt = "locked",
    }),
  })
end
menu_snapshot("front")
T.eq("selected physical lock becomes online", var("ONLINE"), true)
T.eq(
  "restart initializes the native proxy instead of replaying movement",
  last("LOCK_STATUS_INITIALIZE").params.LOCK_STATUS,
  "locked"
)
movement_count = count("LOCK_STATUS_CHANGED")
Properties.Lock = "Garage Door"
OnPropertyChanged("Lock")
T.truthy("changing selection releases old pending work", sent("SCHLAGE_RELEASE_LOCK"))
T.eq("changing selection immediately offline", var("ONLINE"), false)
catalog_reply()
T.eq("new dropdown choice targets garage", sent("SCHLAGE_SELECT_LOCK").ID, "garage")
provider = 42
OnBindingChanged(5002)
menu_snapshot("front")
T.eq("old lock cannot reactivate companion after reselection", var("ONLINE"), false)
menu_snapshot("garage")
T.eq("only selected new lock can restore online", var("ONLINE"), true)
T.eq(
  "physical lock reassignment initializes its reported state",
  last("LOCK_STATUS_INITIALIZE").params.LOCK_STATUS,
  "locked"
)
T.eq("physical lock reassignment creates no movement event", count("LOCK_STATUS_CHANGED"), movement_count)
T.eq("nothing of the last lock stays: its battery is unknown", var("BATTERY_PERCENT"), -1)
local old_nonce = last("REFRESH_STATE").params.NONCE
local old_message_count = #messages
in_init = true
OnDriverInit("DIT_UPDATING")
in_init = false
T.eq("live companion Init publishes no properties or lists", early_updates, {})
T.eq("live companion Init sends no proxy messages", #messages, old_message_count)
OnDriverLateInit("DIT_UPDATING")
local capabilities = {}
for index = old_message_count + 1, #messages do
  local message = messages[index]
  if message.binding == 5001 and message.command == "CAPABILITY_CHANGED" then
    capabilities[message.params.NAME] = message.params.VALUE
  end
end
T.eq("upgrade resets persisted History and Users capabilities on the native lock proxy", capabilities, {
  has_internal_history = "True",
  max_users = "0",
  can_add_remove_user = "False",
  can_edit_user = "False",
  can_edit_user_pin = "False",
})
T.eq("LateInit publishes companion offline until a fresh snapshot", var("ONLINE"), false)
ExecuteCommand("SCHLAGE_SNAPSHOT", {
  SOURCE = "42",
  NONCE = old_nonce,
  JSON = JSON:encode({
    id = "garage",
    scope = "menu-scope",
    sequence = 2,
    online = true,
    supported = true,
    bolt = "unlocked",
  }),
})
T.eq("pre-update companion snapshot cannot reactivate a new instance", var("ONLINE"), false)
T.eq("reinitialization does not replay movement events", count("LOCK_STATUS_CHANGED"), movement_count)
OnDriverDestroyed()
T.finish()
