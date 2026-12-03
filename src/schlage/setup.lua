-- Installer-confirmed commissioning. The template owns adding and binding companions.
local companions = require("lib.companions")
local Page = require("lib.ui.page")
local Registry = require("schlage.registry")

local Setup = {}
Setup.__index = Setup

local REVIEW_REQUIRED = "Review the selected locks again before adding them."
local DISCOVERY_REQUIRED = "Sign in and refresh discovery to see the available locks."
local SETUP_BUSY = "Lock setup is already in progress."

function Setup.new(ready_bridge)
  return setmetatable({ ready_bridge = ready_bridge, revision = 0 }, Setup)
end

function Setup:invalidate()
  self.review = nil
  self.revision = self.revision + 1
end

local function sort_by_name(rows)
  table.sort(rows, function(a, b)
    return a.name == b.name and a.id < b.id or a.name < b.name
  end)
end

function Setup:state()
  local bridge = self.ready_bridge()
  local rows, rooms = JSON:newArray({}), JSON:newArray({})
  local ready = bridge ~= nil and bridge.registry.scope ~= nil
  if ready then
    for id, device in pairs(bridge.registry.devices) do
      local binding = device.supported and bridge.registry:binding(id)
      if binding then
        rows[#rows + 1] = {
          id = binding.bindingId,
          name = Page.cut(device.name ~= "" and device.name or "Unnamed lock", 100),
          assigned = not bridge.catalog:available(nil, id),
        }
      end
    end
  end
  for id, name in pairs(C4:GetDevicesByC4iName("roomdevice.c4i") or {}) do
    id = tonumber(id)
    if id and type(name) == "string" and name ~= "" then
      rooms[#rooms + 1] = { id = id, name = Page.cut(name, 100) }
    end
  end
  sort_by_name(rows)
  sort_by_name(rooms)
  return { locks = rows, rooms = rooms, ready = ready, busy = self.running == true }, bridge
end

function Setup:plan(choices)
  local state, bridge = self:state()
  if not bridge or not bridge.registry.scope then
    return nil, DISCOVERY_REQUIRED
  end
  if type(choices) ~= "table" or #choices == 0 or #choices > #state.locks then
    return nil, "Select at least one available lock and choose its room."
  end
  local locks, rooms, used = {}, {}, {}
  for _, lock in ipairs(state.locks) do
    locks[lock.id] = lock
  end
  for _, room in ipairs(state.rooms) do
    rooms[room.id] = room.name
  end

  local needs, rows = {}, {}
  for _, choice in ipairs(choices) do
    local lock = type(choice) == "table" and locks[choice.id]
    local room = lock and rooms[choice.room]
    if not lock or not room or lock.assigned or used[lock.id] then
      return nil, "A selected lock or room is unavailable. Refresh the list and review again."
    end
    local _, device_id = bridge.registry:device_for_binding(lock.id)
    if not device_id then
      return nil, REVIEW_REQUIRED
    end
    used[lock.id] = true
    needs[#needs + 1] = {
      binding = lock.id,
      room = choice.room,
      name = lock.name,
      file = "schlage_lock.c4z",
      consumer = Registry.INPUT,
      class = Registry.CLASS,
    }
    rows[#rows + 1] = { name = lock.name, room = room, device_id = device_id }
  end
  return { bridge = bridge, scope = bridge.registry.scope, choices = choices, rows = rows, needs = needs }
end

function Setup:preview(choices)
  if self.running then
    return { error = SETUP_BUSY }
  end
  local plan, problem = self:plan(choices)
  self.review = plan
  if not plan then
    return { error = problem }
  end
  plan.token = C4:UUID("RANDOM")
  local items = {}
  for _, row in ipairs(plan.rows) do
    items[#items + 1] = { name = row.name, room = row.room }
  end
  return { token = plan.token, items = items }
end

local function same_target(current, reviewed)
  return current.device_id == reviewed.device_id and current.name == reviewed.name and current.room == reviewed.room
end

function Setup:apply(token, done)
  if self.running then
    return done({ error = SETUP_BUSY })
  end
  local review = self.review
  if not review or review.token ~= token then
    return done({ error = REVIEW_REQUIRED })
  end
  self.review = nil
  local plan, problem = self:plan(review.choices)
  if not plan then
    return done({ error = problem })
  end
  if plan.bridge ~= review.bridge or plan.scope ~= review.scope then
    return done({ error = REVIEW_REQUIRED })
  end
  for index, row in ipairs(plan.rows) do
    if not same_target(row, review.rows[index]) then
      return done({ error = REVIEW_REQUIRED })
    end
  end

  local revision = self.revision
  local result = { added = 0, kept = 0, incomplete = #plan.needs }
  local function finish(interrupted)
    self.running = false
    result.interrupted = interrupted or nil
    done(result)
  end

  self.running = true
  -- A fresh Add must honor the selected room and must not reclaim a previously
  -- detached companion that may have an explicit selection of its own.
  companions:reset()
  local function add_next(index)
    local choice = plan.choices[index]
    if not choice then
      return finish()
    end
    local current = self:plan({ choice })
    if
      revision ~= self.revision
      or not current
      or current.bridge ~= plan.bridge
      or current.scope ~= plan.scope
      or not same_target(current.rows[1], plan.rows[index])
    then
      return finish(true)
    end
    companions:setup(current.needs):next(function(outcome)
      local completed = outcome.added + outcome.kept
      result.added = result.added + outcome.added
      result.kept = result.kept + outcome.kept
      result.incomplete = result.incomplete - completed
      if completed == 0 then
        return finish()
      end
      add_next(index + 1)
    end, function()
      finish()
    end)
  end
  add_next(1)
end

return Setup
