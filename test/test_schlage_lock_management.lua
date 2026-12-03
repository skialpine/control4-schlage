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
T.eq("successful read status", status, "Available (read only)")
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
management:handle("REQUEST_USERS")
read().reply(nil, "http_error")
T.eq("restricted Users reply ends the app request", notification().data, "<lock_users></lock_users>")
T.eq("read failure is visible in Composer", status, "Unavailable")

management:handle("ADD_USER")
T.eq("read-only add requests never dispatch a write", read().kind, "history")
read().reply({ { id = 1, at = 1767225600, action = "Unlocked", source = "Keypad" } })
T.contains("local refusal has an explicit source", notification().data, "<source>Control4 app</source>")
T.contains("local refusal preserves Schlage history", notification().data, "<source>Keypad</source>")
T.finish()
