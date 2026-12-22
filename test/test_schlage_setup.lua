require("c4_shim")
local T = require("testlib")
local F = require("c4_fixtures")
local Setup = require("schlage.setup")
local Bridge = require("schlage.bridge")
local Registry = require("schlage.registry")
local bindings = require("lib.bindings")

local FRONT, GARAGE = 25, 35
local devices = {
  { id = "entry-device", name = "Entry", supported = true },
  { id = "garage-device", name = "Garage", supported = true },
  { id = "unsupported-device", name = "Unsupported", supported = false },
}
local project = {
  [FRONT] = { deviceName = "Foyer", driverFileName = "roomdevice.c4i" },
  [GARAGE] = { deviceName = "Garage", driverFileName = "roomdevice.c4i" },
  [444] = { deviceName = "Already added", driverFileName = Registry.DRIVER, roomId = GARAGE },
}
ShimSetDevices(project)
ShimSetDriverFiles({ Registry.DRIVER })
local bridge = Bridge.new({
  bindings = bindings,
  nonce = function()
    return "test"
  end,
})
bridge:ingest("account-scope", devices)
local entry = bridge.registry:binding("entry-device").bindingId
local garage = bridge.registry:binding("garage-device").bindingId
C4:Bind(C4:GetDeviceID(), garage, 444, Registry.INPUT, Registry.CLASS)
local ready = true
local setup = Setup.new(function()
  return ready and bridge or nil
end)
local selection = { { id = entry, room = FRONT } }

T.section("Discovery and review leave the project untouched")
local state = setup:state()
T.eq("supported locks only", #state.locks, 2)
T.eq("available and existing companion status", { state.locks[1].assigned, state.locks[2].assigned }, { false, true })
T.eq("project rooms", state.rooms, {
  { id = FRONT, name = "Foyer", label = "Foyer" },
  { id = GARAGE, name = "Garage", label = "Garage" },
})
T.excludes("no raw Schlage IDs or scopes reach the tab", JSON:encode(state), "-device")
T.excludes("no account scope reaches the tab", JSON:encode(state), "account-scope")
T.truthy("an already assigned lock is rejected", setup:preview({ { id = garage, room = FRONT } }).error)
T.truthy("a missing room is rejected", setup:preview({ { id = entry, room = 999 } }).error)
T.truthy("duplicate lock is rejected", setup:preview({ selection[1], selection[1] }).error)
local reviewed = setup:preview(selection)
T.eq("review names the physical lock and room", reviewed.items, { { name = "Entry", room = "Foyer" } })
T.eq("preview has added nothing", ShimPendingAdds(), 0)
local result
local function receive(value)
  result = value
end
setup:apply("another-review", receive)
T.truthy("wrong token cannot add a lock", result.error)
T.eq("wrong token leaves the project alone", ShimPendingAdds(), 0)

T.section("The review is revalidated immediately before setup")
project[FRONT].deviceName = "Vestibule"
setup:apply(reviewed.token, receive)
T.truthy("a renamed room invalidates the review", result.error)
T.eq("stale review has added nothing", ShimPendingAdds(), 0)
reviewed = setup:preview(selection)
ready = false
setup:apply(reviewed.token, receive)
T.truthy("discovery must still be current", result.error)
T.eq("offline confirmation has added nothing", ShimPendingAdds(), 0)
ready = true

T.section("Confirmation uses the actual template helper")
local tcp = F.captureTcpClient()
reviewed = setup:preview(selection)
result = nil
setup:apply(reviewed.token, receive)
T.eq("confirmation sends one add request", ShimPendingAdds(), 1)
T.truthy("additional previews are blocked while adding", setup:preview(selection).error)
for _ = 1, 4 do
  if result then
    break
  end
  ShimAnswerAdds()
  ShimFireTimers()
end
T.eq("template reports one completed add", result, { added = 1, kept = 0, incomplete = 0 })
local child = next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), entry))
T.truthy("the new companion is bound to the correct account output", child)
local added = C4:GetDevices({ DeviceIds = tostring(child) })[child]
T.eq("the companion is in the selected room", added.roomId, FRONT)
T.eq("the existing companion is untouched", C4:GetBoundProviderDevice(444, Registry.INPUT), C4:GetDeviceID())
T.truthy("the new lock is listed as already assigned", setup:state().locks[1].assigned)
setup:apply(reviewed.token, receive)
T.truthy("a replay cannot create a second companion", result.error)
T.eq("replaying the token sends no add requests", ShimPendingAdds(), 0)
T.contains("template refreshes Navigators after binding", tcp.writes[#tcp.writes], "PIP")
T.section("A new Add does not reclaim a detached companion in another room")
C4:Unbind(child, Registry.INPUT)
reviewed = setup:preview({ { id = entry, room = GARAGE } })
result = nil
setup:apply(reviewed.token, receive)
T.eq("the new request creates a companion in the reviewed room", ShimPendingAdds(), 1)
ShimAnswerAdds()
ShimFireTimers()
local replacement = next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), entry))
T.neq("the previous companion is not reused", replacement, child)
T.eq(
  "the new companion is placed in the newly confirmed room",
  C4:GetDevices({ DeviceIds = tostring(replacement) })[replacement].roomId,
  GARAGE
)
T.eq("the previous companion remains detached", C4:GetBoundProviderDevice(child, Registry.INPUT), 0)

T.section("Changing the discovery session stops pending placements")
bridge:ingest("account-scope", {
  { id = "third-device", name = "Third", supported = true },
  { id = "fourth-device", name = "Fourth", supported = true },
})
local third = bridge.registry:binding("third-device").bindingId
local fourth = bridge.registry:binding("fourth-device").bindingId
reviewed = setup:preview({ { id = third, room = FRONT }, { id = fourth, room = GARAGE } })
result = nil
setup:apply(reviewed.token, receive)
T.eq("only the first add starts", ShimPendingAdds(), 1)
ShimAnswerAdds()
setup:invalidate()
-- Even if the same account signs in again before the first placement settles,
-- the rest of the previous review must not run.
ShimFireTimers()
T.eq("no second add after invalidation", ShimPendingAdds(), 0)
T.eq(
  "the partial result tells the installer to review again",
  result,
  { added = 0, kept = 0, incomplete = 2, interrupted = true, needs_attention = true }
)

T.section("An incomplete attempt cannot create a duplicate on retry")
local function plan_device(id, name)
  bridge:ingest("audit-scope", { { id = id, name = name, supported = true } })
  local binding = bridge.registry:binding(id).bindingId
  return binding, setup:preview({ { id = binding, room = FRONT } })
end
local binding, attempt = plan_device("failed-bind", "Test failed bind")
local native_bind = C4.Bind
C4.Bind = function() end
setup:apply(attempt.token, receive)
ShimAnswerAdds()
ShimFireTimers()
C4.Bind = native_bind
T.eq("failed bind requires inspection", result, { added = 0, kept = 0, incomplete = 1, needs_attention = true })
T.truthy(
  "blocked retry is visible after recreating the setup object",
  Setup.new(function()
    return bridge
  end)
    :state().locks[1].needs_attention
)
T.truthy("the same-room retry cannot be previewed", setup:preview({ { id = binding, room = FRONT } }).error)
T.eq("no second add after a bind failure", ShimPendingAdds(), 0)

binding, attempt = plan_device("slow-add", "Test late add")
result = nil
setup:apply(attempt.token, receive)
-- The library numbers each add's timeout timer after the binding: fire only this binding's.
local add_timers = {}
for name in pairs(rawget(_G, "Timer") or {}) do
  if type(name) == "string" and name:find("Companions.Add." .. tostring(binding) .. ".", 1, true) == 1 then
    add_timers[#add_timers + 1] = name
  end
end
T.eq("one add is under way for the slow lock", #add_timers, 1)
ShimFireTimers(unpack(add_timers))
T.eq("timed-out add requires inspection", result, { added = 0, kept = 0, incomplete = 1, needs_attention = true })
T.truthy("a retry in a different room is blocked", setup:preview({ { id = binding, room = GARAGE } }).error)
T.eq("only the original Director request remains", ShimPendingAdds(), 1)
ShimAnswerAdds()
local late_child = next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), binding))
T.eq(
  "only the originally confirmed room gets the late companion",
  C4:GetDevices({ DeviceIds = tostring(late_child) })[late_child].roomId,
  FRONT
)
T.truthy("the lock shows as assigned", setup:state().locks[1].assigned)
C4:Unbind(late_child, 5002)
T.eq(
  "once that companion is gone, the lock can be set up again",
  setup:preview({ { id = binding, room = FRONT } }).error,
  nil
)

T.section("Signing out while the last placement is pending is reported as interrupted")
binding, attempt = plan_device("during-signout", "Test sign-out")
setup:apply(attempt.token, receive)
setup:invalidate()
bridge:invalidate()
ShimAnswerAdds()
ShimFireTimers()
T.eq(
  "last placement cannot be reported as confirmed on an obsolete account",
  result,
  { added = 0, kept = 0, incomplete = 1, interrupted = true, needs_attention = true }
)

local obsolete_child = next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), binding))
C4:Unbind(obsolete_child, Registry.INPUT)
local _, repeat_attempt = plan_device("during-signout", "Test sign-out")
T.truthy("an acknowledged placement does not leave a stale retry block once detached", repeat_attempt.token)

ShimSetDriverFiles({})
binding, attempt = plan_device("missing-during-signout", "Test missing package")
setup:apply(attempt.token, receive)
setup:invalidate()
bridge:invalidate()
ShimAnswerAdds()
T.eq(
  "a missing driver during sign-out is interrupted without requiring inspection",
  result,
  { added = 0, kept = 0, incomplete = 1, interrupted = true }
)
ShimSetDriverFiles({ Registry.DRIVER })
binding, repeat_attempt = plan_device("missing-during-signout", "Test missing package")
T.truthy("explicit rejection allows retry after the file is restored", repeat_attempt.token)

T.section("Duplicate room and lock names are distinguishable in selection and review")
project[GARAGE].deviceName = project[FRONT].deviceName
bridge:ingest("duplicates-scope", {
  { id = "duplicate-lock-alpha", name = "Door", supported = true },
  { id = "duplicate-lock-beta", name = "Door", supported = true },
})
state = setup:state()
T.neq("room labels differ", state.rooms[1].label, state.rooms[2].label)
T.neq("lock labels differ", state.locks[1].label, state.locks[2].label)
reviewed = setup:preview({
  { id = state.locks[1].id, room = state.rooms[1].id },
  { id = state.locks[2].id, room = state.rooms[2].id },
})
T.eq("review preserves both distinguishing labels", reviewed.items, {
  { name = state.locks[1].label, room = state.rooms[1].label },
  { name = state.locks[2].label, room = state.rooms[2].label },
})
setup:apply(reviewed.token, receive)
ShimAnswerAdds()
ShimFireTimers()
T.eq("the second add starts after the first placement settles", ShimPendingAdds(), 1)
ShimAnswerAdds()
ShimFireTimers()
T.eq("both placements are confirmed", result, { added = 2, kept = 0, incomplete = 0 })
for index, lock in ipairs(state.locks) do
  local companion = next(C4:GetBoundConsumerDevices(C4:GetDeviceID(), lock.id))
  local placed = C4:GetDevices({ DeviceIds = tostring(companion) })[companion]
  T.eq("duplicate lock " .. index .. " retains its original name", placed.deviceName, "Door")
  T.eq("duplicate lock " .. index .. " is bound in the selected room", placed.roomId, state.rooms[index].id)
end

tcp.restore()
T.finish()
