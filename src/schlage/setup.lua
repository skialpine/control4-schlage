-- Installer-confirmed commissioning. The template owns adding and binding companions.
local companions = require("lib.companions")
local Page = require("lib.ui.page")
local persist = require("lib.persist")
local Registry = require("schlage.registry")

local Setup = {}
Setup.__index = Setup

local REVIEW_REQUIRED = "Review the selected locks again before adding them."
local DISCOVERY_REQUIRED = "Sign in and refresh discovery to see the available locks."
local SETUP_BUSY = "Lock setup is already in progress."
local ATTENTION_KEY = "SchlageSetupAttention"
local ATTENTION_REQUIRED = "Check the existing driver in Composer before setting up this lock manually."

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

local function distinguish(rows, suffix)
  local counts = {}
  for _, row in ipairs(rows) do
    counts[row.name] = (counts[row.name] or 0) + 1
  end
  for _, row in ipairs(rows) do
    row.label = counts[row.name] > 1 and row.name .. " (" .. suffix(row.id) .. ")" or row.name
  end
end

local function lock_name(device)
  return Page.cut(device.name ~= "" and device.name or "Unnamed lock", 100)
end

local function project_rooms()
  return C4:GetDevicesByC4iName("roomdevice.c4i") or {}
end

local function attention_key(scope, binding)
  return scope .. ":" .. tostring(binding)
end

local function record_attempt(scope, binding, pending)
  local entries = persist:get(ATTENTION_KEY, {}, true)
  entries[attention_key(scope, binding)] = pending and true or nil
  persist:set(ATTENTION_KEY, entries, true)
end

function Setup:state()
  local bridge = self.ready_bridge()
  local rows, rooms = JSON:newArray({}), JSON:newArray({})
  local ready = bridge ~= nil and bridge.registry.scope ~= nil
  if ready then
    local attention = persist:get(ATTENTION_KEY, {}, true)
    for id, device in pairs(bridge.registry.devices) do
      local binding = device.supported and bridge.registry:binding(id)
      if binding then
        local assigned = not bridge.catalog:available(nil, id)
        if assigned and attention[attention_key(bridge.registry.scope, binding.bindingId)] then
          -- A driver holds the lock, so a late or unfinished add needs no inspection any more.
          record_attempt(bridge.registry.scope, binding.bindingId, false)
        end
        rows[#rows + 1] = {
          id = binding.bindingId,
          name = lock_name(device),
          assigned = assigned,
          needs_attention = not assigned and attention[attention_key(bridge.registry.scope, binding.bindingId)] == true,
        }
      end
    end
  end
  for id, name in pairs(project_rooms()) do
    id = tonumber(id)
    if id and type(name) == "string" and name ~= "" then
      rooms[#rooms + 1] = { id = id, name = Page.cut(name, 100) }
    end
  end
  distinguish(rows, function(id)
    local _, cloud_id = bridge.registry:device_for_binding(id)
    local ending = type(cloud_id) == "string" and #cloud_id > 8 and cloud_id:sub(-8)
    return ending and tostring(id) .. ", lock ending " .. ending or "connection " .. id
  end)
  distinguish(rooms, function(id)
    return "room " .. id
  end)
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
    rooms[room.id] = room
  end

  local needs, rows = {}, {}
  for _, choice in ipairs(choices) do
    local lock = type(choice) == "table" and locks[choice.id]
    local room = lock and rooms[choice.room]
    if not lock or not room or lock.assigned or used[lock.id] then
      return nil, "A selected lock or room is unavailable. Refresh the list and review again."
    end
    if lock.needs_attention then
      return nil, ATTENTION_REQUIRED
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
    rows[#rows + 1] = {
      name = lock.name,
      room = room.name,
      lock_label = lock.label,
      room_label = room.label,
      device_id = device_id,
    }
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
    items[#items + 1] = { name = row.lock_label, room = row.room_label }
  end
  return { token = plan.token, items = items }
end

local function same_target(current, reviewed)
  return current.device_id == reviewed.device_id
    and current.name == reviewed.name
    and current.room == reviewed.room
    and current.lock_label == reviewed.lock_label
    and current.room_label == reviewed.room_label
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
  local function session_current()
    return revision == self.revision and self.ready_bridge() == plan.bridge and plan.bridge.registry.scope == plan.scope
  end
  local function add_next(index)
    local need = plan.needs[index]
    if not need then
      return finish()
    end
    if not session_current() then
      return finish(true)
    end

    local device, id = plan.bridge.registry:device_for_binding(need.binding)
    local rooms = project_rooms()
    local room = rooms[need.room] or rooms[tostring(need.room)]
    local reviewed = plan.rows[index]
    if
      not device
      or not device.supported
      or id ~= reviewed.device_id
      or lock_name(device) ~= reviewed.name
      or type(room) ~= "string"
      or Page.cut(room, 100) ~= reviewed.room
      or not plan.bridge.catalog:available(nil, id)
    then
      return finish(true)
    end

    -- Director can complete an Add after the helper times out, or create it
    -- without establishing the binding. Both need inspection before another Add.
    record_attempt(plan.scope, need.binding, true)
    companions:setup({ need }):next(function(outcome)
      local completed = outcome.added + outcome.kept
      local missing = #outcome.missing > 0
      if completed > 0 or missing then
        record_attempt(plan.scope, need.binding, false)
      end
      if not session_current() then
        result.needs_attention = not missing or nil
        return finish(true)
      end
      if completed == 0 then
        result.needs_attention = not missing or nil
        return finish()
      end
      result.added = result.added + outcome.added
      result.kept = result.kept + outcome.kept
      result.incomplete = result.incomplete - completed
      add_next(index + 1)
    end, function()
      result.needs_attention = true
      finish()
    end)
  end
  add_next(1)
end

return Setup
