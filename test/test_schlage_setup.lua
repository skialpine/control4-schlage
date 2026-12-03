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
T.eq("project rooms", state.rooms, { { id = FRONT, name = "Foyer" }, { id = GARAGE, name = "Garage" } })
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
  { added = 1, kept = 0, incomplete = 1, interrupted = true }
)

tcp.restore()
T.finish()
