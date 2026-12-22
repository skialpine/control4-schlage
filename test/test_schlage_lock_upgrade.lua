-- An update from the driver before the lock library: what its programming was bound to is not taken over.
require("c4_shim")
local T = require("testlib")
local persist = require("lib.persist")
local values = require("lib.values")
local Events = require("lib.events")

function C4:GetDevicesByC4iName(name)
  return name == "schlage_account.c4z" and { [42] = "Schlage Account" } or {}
end
function C4:GetBoundProviderDevice()
  return 42
end

-- What the old driver saved and left in Director.
local OLD =
  { "Online", "Offline", "Locked", "Unlocked", "Jammed", "Low Battery", "Command Confirmed", "Command Failed" }
local old_ids = {}
for _, name in ipairs(OLD) do
  old_ids[Events:getOrAddEvent("schlage_lock", name, name, name).eventId] = name
end
C4:AddVariable("COMMAND_OUTCOME", "none", "STRING", true, false)

local removed = {}
local delete_event = C4.DeleteEvent
function C4:DeleteEvent(id)
  removed[id] = true
  return delete_event(self, id)
end

dofile("drivers/schlage_lock/driver.lua")
OnDriverInit("DIT_UPDATING")
OnDriverLateInit("DIT_UPDATING")

T.section("The lock's events take none of the old events' IDs")
local events, reused = 0, {}
for _, keys in pairs(persist:get("Events", {})) do
  for _, event in pairs(keys) do
    events = events + 1
    reused[#reused + 1] = old_ids[event.eventId] and (old_ids[event.eventId] .. " -> " .. event.name) or nil
  end
end
T.truthy("the lock has its own events", events > 0)
T.eq("no new event answers for an old one", reused, {})
local left = {}
for id, name in pairs(old_ids) do
  left[#left + 1] = not removed[id] and name or nil
end
T.eq("the old events are gone from Composer", left, {})

T.section("A variable the old driver made outlives the next restart")
local record = values:getValue("COMMAND_OUTCOME")
T.falsy("its record is not a deleted one", record.deleted)
T.eq("it holds a value", record.value, "none")
T.finish()
