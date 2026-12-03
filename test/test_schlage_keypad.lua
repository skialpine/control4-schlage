require("c4_shim")
local T = require("testlib")
local F = require("c4_fixtures")
local Keypad = require("schlage.keypad")
local JSON = require("JSON"):new({ strictTypes = true })
_G.JSON = JSON

local clock = F.virtualClock()
local requests, results = {}, {}
local account = { generation = 1 }
function account:ensure(callback)
  callback({ access_token = "synthetic-bearer" })
end
local transport = {}
function transport:keypad(_, id, operation, body, callback)
  local request = { id = id, operation = operation, body = body, reply = callback }
  requests[#requests + 1] = request
  return {
    cancel = function()
      request.cancelled = true
    end,
  }
end
local allowed, limited, connected = true, 0, true
local keypad = Keypad.new(
  account,
  transport,
  function(seconds, callback)
    local timer = C4:SetTimer(seconds * 1000, callback)
    return {
      cancel = function()
        timer:Cancel()
      end,
    }
  end,
  function()
    return allowed
  end,
  function()
    limited = limited + 1
  end,
  nil,
  function()
    return C4:GetTime() / 1000
  end
)
keypad.revision_key = string.rep("k", 32)
local first = { id = "first", code_length = 4, device_type = "be499wifi" }
local second = { id = "second", code_length = 4, device_type = "be499wifi" }
local function change(device, action, id, name, pin, enabled, listed)
  return keypad:change(device, {
    action = action,
    id = id,
    name = name or "",
    pin = pin or "",
    enabled = enabled,
    revision = listed and keypad:revision(device.id, listed),
  }, function(require_online)
    return not require_online or connected
  end, function(rows, err)
    results[#results + 1] = { rows = rows, error = err and err.category }
  end)
end
local function last(operation)
  local request = requests[#requests]
  T.eq("cloud operation", request.operation, operation)
  return request
end
local function result()
  return results[#results]
end
local function array(...)
  return JSON:newArray({ ... })
end
local function code(id, name, pin, disabled)
  return {
    accesscodeId = id,
    friendlyName = name,
    accessCode = pin,
    accessCodeLength = 4,
    disabled = disabled or 0,
    notificationEnabled = 0,
    activationSecs = 0,
    expirationSecs = 0xFFFFFFFF,
    schedule1 = { daysOfWeek = "7F", startHour = 0, startMinute = 0, endHour = 23, endMinute = 59 },
  }
end
local function paired(id, name)
  return {
    notificationId = "owner_" .. id,
    userId = "owner",
    deviceId = "first",
    notificationDefinitionId = "onunlockstateaction",
    active = true,
    filterValue = name,
  }
end
local function prepare(pair)
  last("identity").reply({ identityId = "owner" })
  last("notifications").reply(pair and array(pair) or array())
end

T.section("PIN length and duplicates apply to the selected lock")
change(first, "add", nil, "Guest", "024", true)
last("users").reply(array())
T.eq("configured length enforced", result().error, "invalid_pin")
change(first, "add", nil, "Guest", "0042", true)
local read = last("users")
change(first, "add", nil, "Repeated", "0060", true)
T.eq("a second change on this lock is refused before dispatch", result().error, "keypad_busy")
read.reply(array(code("inactive", "Inactive", 42, 1)))
T.eq("disabled duplicate is refused", result().error, "duplicate_pin")
T.eq("no duplicate write was sent", requests[#requests], read)
change(first, "add", nil, "Guest", "0042", true)
last("users").reply(array(false))
T.eq("a malformed list settles immediately and is never used for a write", result().error, "malformed_response")
change(second, "add", nil, "Guest", "0042", true)
T.eq("preflight uses the requested lock", last("users").id, second.id)
last("users").reply(array())
local write = last("addaccesscode")
T.eq("PIN and width preserve leading zeros", { write.body.accessCode, write.body.accessCodeLength }, { 42, 4 })
local count = #results
write.reply({ accesscodeId = "created" })
T.eq("backend acknowledgement alone cannot confirm the add", #results, count)
last("users").reply(array(code("created", "Guest", 42)))
T.eq("only authoritative readback carries the PIN", result().rows[1].pin, "0042")

T.section("Flexible access codes on locks without a configured length")
local flexible = { id = "flexible", device_type = "be499wifi" }
change(flexible, "add", nil, "Guest", "001234", true)
last("users").reply(array())
local flexible_write = last("addaccesscode")
T.eq("a six-digit PIN works without a reported fixed length", flexible_write.body.accessCodeLength, 6)
flexible_write.reply({ accesscodeId = "flexible-code" })
local flexible_code = code("flexible-code", "Guest", 1234)
flexible_code.accessCodeLength = 6
last("users").reply(array(flexible_code))
T.eq("the returned PIN retains its width", result().rows[1].pin, "001234")

T.section("Edits preserve schedules, preferences and current PIN")
local existing = code("record", "Old", 7)
existing.activationSecs, existing.expirationSecs = 100, 900
existing.schedule2 = { daysOfWeek = "1", startHour = 9, startMinute = 0, endHour = 15, endMinute = 0 }
existing.notificationEnabled = 1
change(first, "edit", "record", "New", nil, false, existing)
prepare(paired("record", "Old"))
last("users").reply(array(existing))
write = last("updateaccesscode")
T.eq("the write targets the existing record", write.body.accesscodeId, "record")
T.eq("rename preserves PIN width and both schedule fields", {
  write.body.accessCode,
  write.body.accessCodeLength,
  write.body.activationSecs,
  write.body.expirationSecs,
  write.body.schedule1,
  write.body.schedule2,
  write.body.notificationEnabled,
  write.body.disabled,
}, { 7, 4, 100, 900, existing.schedule1, existing.schedule2, 1, 1 })
write.reply({})
local cloud_edit = {}
for key, value in pairs(write.body) do
  if key ~= "notificationEnabled" then
    cloud_edit[key] = value
  end
end
last("users").reply(array(cloud_edit))
last("notifications").reply(array(paired("record", "Old")))
local notification = last("rename_notification")
T.eq("rename updates only the paired notification and preserves its active preference", {
  notification.body.notificationId,
  notification.body.filterValue,
  notification.body.active,
}, { "owner_record", "New", true })
notification.reply({})
last("notifications").reply(array(paired("record", "New")))
T.eq("verified edit confirms the same PIN", result().rows[1].pin, "0007")

local edited = write.body
change(first, "edit", "record", "", "0007", false, edited)
prepare(paired("record", "New"))
last("users").reply(array(edited))
T.eq("unchanged PIN and enable state are a no-op", result().rows[1].pin, "0007")
change(first, "edit", "record", "Stale rename", "0007", false, edited)
prepare(paired("record", "New"))
last("users").reply(array(code("record", "Changed elsewhere", 84)))
T.eq("an external PIN or name change invalidates a saved form", result().error, "keypad_stale")

change(first, "edit", "record", "", "0008", true, edited)
prepare(paired("record", "New"))
last("users").reply(array(edited))
write = last("updateaccesscode")
write.reply({})
last("users").reply(array(write.body))
last("notifications").reply(array())
T.eq("losing a paired notification leaves even a PIN-only change unconfirmed", result().error, "keypad_unconfirmed")
clock.run(65000)

change(first, "edit", "gone", "New", "0071", true)
prepare()
last("users").reply(array())
T.eq("removed record cannot be edited", result().error, "keypad_not_found")
change(first, "edit", "record", "Again", "", nil, edited)
prepare()
last("users").reply(array(edited))
T.eq("refuse rename if the active notification cannot be preserved", result().error, "settings_unavailable")
change(first, "edit", "record", "Again", "", nil, edited)
local inactive_pair = paired("record", "New")
inactive_pair.active = false
prepare(inactive_pair)
last("users").reply(array(edited))
T.eq("conflicting notification settings cannot be edited safely", result().error, "settings_unavailable")
change(first, "edit", "record", "", "0008", true, edited)
prepare()
last("users").reply(array(edited))
T.eq(
  "PIN-only edit cannot lose an enabled notification with an unavailable pair",
  result().error,
  "settings_unavailable"
)

T.section("A concurrent notification edit is never overwritten")
change(first, "edit", "record", "Later", "", nil, edited)
prepare(paired("record", "New"))
last("users").reply(array(edited))
write = last("updateaccesscode")
write.reply({})
last("users").reply(array(write.body))
local latest_notification = paired("record", "New")
latest_notification.active = false
local notification_read = last("notifications")
notification_read.reply(array(latest_notification))
T.eq("the driver leaves the concurrently edited preference alone", requests[#requests], notification_read)
T.eq("a rename with changed notification settings is unconfirmed", result().error, "keypad_unconfirmed")
clock.run(65000)
change(first, "edit", "record", "Synced", "", nil, edited)
prepare(paired("record", "New"))
last("users").reply(array(edited))
write = last("updateaccesscode")
write.reply({})
last("users").reply(array(write.body))
local synced = last("notifications")
synced.reply(array(paired("record", "Synced")))
T.eq("already synced notification is not rewritten", requests[#requests], synced)
T.eq("already synced notification confirms the rename", result().rows[1].name, "Synced")

T.section("Offline before dispatch is an unavailable operation")
change(first, "add", nil, "Guest", "0082", true)
local pending_preflight = last("users")
connected = false
pending_preflight.reply(array())
T.eq("the request reports that no change could start", result().error, "management_unavailable")
T.eq("a blocked write starts no readback", requests[#requests], pending_preflight)
connected = true

T.section("Delete and ambiguous acknowledgements require authoritative readback")
change(first, "delete", "record", nil, nil, nil, edited)
prepare(paired("record", "New"))
last("users").reply(array(edited))
last("deleteaccesscode").reply(nil, { category = "transport_error" })
last("users").reply(array())
last("notifications").reply(array(paired("record", "New")))
last("delete_notification").reply({})
last("notifications").reply(array())
T.eq("presence is disproved before deletion is confirmed", result().rows, {})

change(first, "add", nil, "Later", "0071", true)
last("users").reply(array())
last("addaccesscode").reply({})
last("users").reply(array())
clock.run(1000)
last("users").reply(array())
clock.run(2000)
last("users").reply(array())
T.eq("bounded readback reports uncertainty", result().error, "keypad_unconfirmed")
local writes = 0
for _, request in ipairs(requests) do
  if request.operation == "addaccesscode" and request.body.accessCode == 71 then
    writes = writes + 1
  end
end
T.eq("ambiguous writes are never replayed", writes, 1)
T.truthy("uncertain writes keep the updater guard active", keypad:busy())
clock.run(65000)
T.falsy("the updater can run after the uncertainty deadline", keypad:busy())

change(first, "add", nil, "Later", "0071", true)
last("users").reply(array())
last("addaccesscode").reply(nil, { category = "http_error", code = 403 })
T.eq("a permission refusal is distinguished from a timeout", result().error, "keypad_forbidden")
change(first, "add", nil, "Later", "0071", true)
last("users").reply(nil, { category = "rate_limited" })
T.eq("rate limits inform the shared cooldown", limited, 1)
allowed = false
change(first, "add", nil, "Later", "0071", true)
T.eq("existing cooldown prevents calls", result().error, "rate_limited")
allowed = true

local handle = change(first, "add", nil, "Later", "0071", true)
last("users").reply(array())
write = last("addaccesscode")
handle.cancel()
T.truthy("rebind cancels the active request", write.cancelled)
count = #results
write.reply({})
T.eq("late result cannot resume this operation", #results, count)
change(first, "add", nil, "Later", "0071", true)
T.eq("uncertain dispatched work holds the slot until its deadline", result().error, "keypad_busy")
clock.run(65000)
change(first, "add", nil, "Later", "0071", true)
read = last("users")
account.generation = account.generation + 1
read.reply(array())
T.eq("obsolete authorization cannot send a write", requests[#requests], read)
clock.restore()
T.finish()
