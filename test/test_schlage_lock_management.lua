require("c4_shim")
local T = require("testlib")
local LockManagement = require("schlage.lock_management")
local reads, notes, online, status = {}, {}, true, nil
local management = LockManagement.new(function(kind, callback)
  reads[#reads + 1] = { kind = kind, reply = callback }
end, function(command, data)
  notes[#notes + 1] = { command = command, data = data }
end, function()
  return online
end, function(value)
  status = value
end)
local function read()
  return reads[#reads]
end
local function notification()
  return notes[#notes]
end

T.section("History uses native proxy XML and safe failure rows")
management:identity("first", "account")
management:handle("REQUEST_HISTORY")
T.eq("history read is requested", read().kind, "history")
read().reply({
  { id = 2, at = 1767225601, action = "Unlocked", source = "A & B" },
  { id = 1, at = 1767225600, action = "Unlocked", source = "Keypad" },
})
T.eq("uses the History proxy notification", notification().command, "HISTORY")
T.contains("source text is XML escaped", notification().data, "<source>A &amp; B</source>")
T.truthy(
  "two events with the same bolt state are preserved",
  notification().data:find("<history_id>2</history_id>", 1, true)
    < notification().data:find("<history_id>1</history_id>", 1, true)
)
management:handle("REQUEST_HISTORY")
read().reply({})
T.eq("successful empty history completes the app request", notification().data, "<lock_history></lock_history>")
management:handle("REQUEST_HISTORY")
read().reply(nil, "transport_error")
T.contains("failure is distinct from an empty history", notification().data, "Schlage history is unavailable")

T.section("Users are read-only and IDs are scoped")
local row = { id = "synthetic-cloud-id", name = "Guest <AM>", enabled = false, pin = "0042" }
management:handle("REQUEST_USERS")
T.eq("explicit read reports that the app requested the list", status, "Retrieving user codes")
read().reply({ row })
T.eq(
  "users capability is enabled after a successful list",
  notes[#notes - 1].data,
  { NAME = "max_users", VALUE = "250" }
)
T.eq("uses the Users proxy notification", notification().command, "USERS")
T.contains("first local user ID", notification().data, "<user_id>1</user_id>")
T.contains("user name is XML escaped", notification().data, "<user_name>Guest &lt;AM&gt;</user_name>")
T.contains("disabled state is shown", notification().data, "<is_active>false</is_active>")
T.eq("explicit read reports only the number of returned user codes", status, "User codes returned (1) (read only)")
T.contains("uses the native default end time", notification().data, "<end_time>1439</end_time>")
T.contains("supplies the standard schedule type", notification().data, "<schedule_type>daily</schedule_type>")
T.contains(
  "supplies the native scheduled days field",
  notification().data,
  "<scheduled_days>true,true,true,true,true,true,true</scheduled_days>"
)
T.excludes("cloud identifiers stay out of the Users XML", notification().data, row.id)
T.contains("fresh PIN is shown with leading zeros", notification().data, "<passcode>0042</passcode>")
management:handle("REQUEST_USERS")
read().reply({ row })
T.contains("ID remains stable across lists", notification().data, "<user_id>1</user_id>")
T.eq("only the scoped ID is retained locally", management.ids, { [row.id] = 1 })
management:identity("second", "account")
T.eq("changing locks clears read access until a new list succeeds", notification().data.VALUE, "0")
management:handle("REQUEST_USERS")
read().reply({ row })
T.contains("second lock does not reuse the first lock's ID", notification().data, "<user_id>2</user_id>")
online = false
management:users({ row }, false)
T.eq("a late probe cannot advertise Users while offline", notification().data.VALUE, "0")
T.eq("a late probe cannot report Users available while offline", status, "Unavailable")
management:handle("REQUEST_USERS")
read().reply({ row })
T.contains("a completed cloud read still returns its rows if the lock went offline", notification().data, "<user>")
T.eq("the explicit cloud read reports its result", status, "User codes returned (1) (read only)")
T.eq("a successful offline read leaves Users capability disabled", notes[#notes - 1].data.VALUE, "0")
management:handle("REQUEST_USERS")
read().reply(nil, "http_error")
T.eq("restricted Users reply ends the app request", notification().data, "<lock_users></lock_users>")
T.eq("read failure is visible in Composer", status, "Unavailable")

management:handle("ADD_USER")
T.eq("read-only add requests never dispatch a write", read().kind, "history")
read().reply({ { id = 1, at = 1767225600, action = "Unlocked", source = "Keypad" } })
T.contains("local refusal has an explicit source", notification().data, "<source>Control4 app</source>")
T.contains("local refusal preserves Schlage history", notification().data, "<source>Keypad</source>")
T.section("A refreshed list cannot give an old form the new revision")
online = true
management:can_write(true)
local listed = { id = "cloud-code", name = "Guest", enabled = true, pin = "0097", revision = "revision-a" }
management:users({ listed }, true)
local old_id = management.ids[listed.id]
management:users({ listed }, true)
T.eq("an unchanged record keeps its app ID", management.ids[listed.id], old_id)
listed.pin, listed.revision = "0098", "revision-b"
management:users({ listed }, true)
T.neq("an outside change assigns a different app ID", management.ids[listed.id], old_id)
management:handle("EDIT_USER", { USER_ID = tostring(old_id), USER_NAME = "Guest", PASSCODE = "0097" })
T.eq("the older form never requests a keypad write", read().kind, "history")
read().reply({})
T.contains(
  "the history explains why the older form is no longer current",
  notification().data,
  "no longer on this lock"
)
T.excludes("the refusal history contains neither PIN", notification().data, "0097")
T.excludes("only opaque revisions are kept", require("JSON"):encode(management.revisions), "0098")

T.finish()
