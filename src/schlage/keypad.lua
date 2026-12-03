-- Scoped keypad transactions. Raw records live only until the operation finishes.
local Management = require("schlage.management")
local crypto = require("crypto")
local bytes = require("crypto.utils").bytes
local Keypad = {}
Keypad.__index = Keypad

function Keypad.new(account, transport, schedule, can_request, rate_limit, fences, now)
  return setmetatable({
    account = account,
    transport = transport,
    schedule = schedule,
    now = now,
    can_request = can_request,
    rate_limit = rate_limit,
    jobs = {},
    fences = fences or {},
  }, Keypad)
end

local actions = { add = "addaccesscode", edit = "updateaccesscode", delete = "deleteaccesscode" }
local function valid_string(value, maximum)
  return type(value) == "string" and #value > 0 and #value <= maximum and not value:find("%c")
end

local function find(records, id)
  for _, record in ipairs(records) do
    if record.accesscodeId == id then
      return record
    end
  end
end

local function records_ok(records)
  return type(records) == "table" and tostring(records) == "JSON array" and #records <= 250
end

local function integer(value, low, high)
  return type(value) == "number" and value >= low and value <= high and value % 1 == 0
end

local function schedule_ok(value)
  return type(value) == "table"
    and type(value.daysOfWeek) == "string"
    and integer(tonumber(value.daysOfWeek, 16), 0, 127)
    and integer(value.startHour, 0, 23)
    and integer(value.endHour, 0, 23)
    and integer(value.startMinute, 0, 59)
    and integer(value.endMinute, 0, 59)
end

local function flag(value)
  return value == 0 or value == 1 or type(value) == "boolean"
end

local function payload(target, change, code_length)
  local old_pin = target and Management.reported_pin(target)
  local pin = change.pin ~= "" and change.pin or old_pin
  if
    not valid_string(pin, 8)
    or #pin < 4
    or not pin:match("^[0-9]+$")
    or (code_length and #pin ~= code_length and pin ~= old_pin)
  then
    return nil, "invalid_pin"
  end
  local name = change.name ~= "" and change.name or (target and target.friendlyName)
  if not valid_string(name, 64) or not name:match("%S") then
    return nil, "invalid_name"
  end
  if
    target
    and (
      not integer(target.activationSecs, 0, 0xFFFFFFFF)
      or not integer(target.expirationSecs, target.activationSecs, 0xFFFFFFFF)
      or not schedule_ok(target.schedule1)
      or (target.schedule2 ~= nil and not schedule_ok(target.schedule2))
      or (target.notificationEnabled ~= nil and not flag(target.notificationEnabled))
    )
  then
    return nil, "settings_unavailable"
  end
  local disabled = target and (target.disabled == true or target.disabled == 1) or false
  if change.enabled ~= nil then
    disabled = not change.enabled
  end
  return {
    accesscodeId = target and target.accesscodeId,
    friendlyName = name,
    accessCode = tonumber(pin),
    accessCodeLength = #pin,
    disabled = disabled and 1 or 0,
    notificationEnabled = target and target.notificationEnabled,
    activationSecs = target and target.activationSecs or 0,
    expirationSecs = target and target.expirationSecs or 0xFFFFFFFF,
    schedule1 = target and target.schedule1
      or { daysOfWeek = "7F", startHour = 0, startMinute = 0, endHour = 23, endMinute = 59 },
    schedule2 = target and target.schedule2,
  },
    nil,
    pin,
    old_pin
end

-- An opaque comparison token scoped to this running account driver. The
-- companion can detect a stale form without keeping a PIN or a raw record.
local function schedule_fields(schedule)
  if type(schedule) ~= "table" then
    return false
  end
  return JSON:newArray({
    schedule.daysOfWeek or false,
    schedule.startHour or false,
    schedule.startMinute or false,
    schedule.endHour or false,
    schedule.endMinute or false,
  })
end

function Keypad:revision(id, record)
  if not self.revision_key then
    local ok, key = pcall(crypto.random.bytes, 32)
    if not ok or type(key) ~= "string" or #key ~= 32 then
      return nil
    end
    self.revision_key = key
  end
  local fields = JSON:newArray({
    self.account.generation,
    id,
    record.accesscodeId,
    record.friendlyName,
    Management.reported_pin(record) or false,
    record.disabled == true or record.disabled == 1,
    record.activationSecs or false,
    record.expirationSecs or false,
    schedule_fields(record.schedule1),
    schedule_fields(record.schedule2),
    record.notificationEnabled == true or record.notificationEnabled == 1,
  })
  return bytes.to_hex(crypto.sha256.hmac_sha256(self.revision_key, JSON:encode(fields)))
end

function Keypad:user_result(id, row)
  local rows = Management.users(JSON:newArray({ row }), true)
  rows[1].revision = self:revision(id, row)
  return rows
end

local function same_schedule(expected, actual)
  if expected == nil or actual == nil then
    return expected == actual
  end
  return schedule_ok(actual)
    and tonumber(expected.daysOfWeek, 16) == tonumber(actual.daysOfWeek, 16)
    and expected.startHour == actual.startHour
    and expected.startMinute == actual.startMinute
    and expected.endHour == actual.endHour
    and expected.endMinute == actual.endMinute
end

local function same_record(expected, actual, pin)
  return actual
    and actual.friendlyName == expected.friendlyName
    and Management.reported_pin(actual) == pin
    and (actual.disabled == true or actual.disabled == 1) == (expected.disabled == 1)
    and (actual.notificationEnabled == nil or (actual.notificationEnabled == true or actual.notificationEnabled == 1) == (expected.notificationEnabled == 1))
    and actual.activationSecs == expected.activationSecs
    and actual.expirationSecs == expected.expirationSecs
    and same_schedule(expected.schedule1, actual.schedule1)
    and same_schedule(expected.schedule2, actual.schedule2)
end

function Keypad:change(device, change, current, callback)
  local id = device.id
  if self.jobs[id] or (self.fences[id] or 0) > self.now() then
    return callback(nil, { category = "keypad_busy" })
  end
  if
    type(change) ~= "table"
    or not actions[change.action]
    or (change.action == "add" and (change.id ~= nil or change.name == ""))
    or (change.action ~= "add" and not valid_string(change.id, 128))
    or (change.enabled ~= nil and type(change.enabled) ~= "boolean")
    or type(change.name) ~= "string"
    or #change.name > 64
    or type(change.pin) ~= "string"
    or #change.pin > 8
  then
    return callback(nil, { category = "invalid_change" })
  end
  local job, generation = {}, self.account.generation
  self.jobs[id] = job
  local function finish(rows, category)
    if self.jobs[id] ~= job then
      return
    end
    self.jobs[id] = nil
    if job.wrote and not job.cancelled and category ~= "keypad_unconfirmed" then
      self.fences[id] = nil
    end
    if job.timer then
      job.timer.cancel()
    end
    if job.transfer then
      job.transfer.cancel()
    end
    if job.retry then
      job.retry.cancel()
    end
    if not job.cancelled and current() and generation == self.account.generation then
      callback(rows, category and { category = category })
    end
  end
  job.stop = function()
    job.cancelled = true
    finish(nil, "cancelled")
  end
  local function valid()
    return self.jobs[id] == job and not job.cancelled and current() and generation == self.account.generation
  end
  job.timer = self.schedule(65, function()
    finish(nil, job.wrote and "keypad_unconfirmed" or "transport_error")
  end)
  local function call(operation, data, done)
    if not valid() then
      return finish(nil, "cancelled")
    end
    self.account:ensure(function(session, err)
      if not valid() then
        return finish(nil, "cancelled")
      end
      if err or not session then
        return done(nil, err or { category = "management_unavailable" })
      end
      if not self.can_request() then
        return done(nil, { category = "rate_limited" })
      end
      if operation == actions[change.action] then
        if not current(true) then
          return done(nil, { category = "management_unavailable" })
        end
        job.wrote = true
        self.fences[id] = self.now() + 65
      end
      -- Set the handle only if this call is still active after a synchronous reply.
      local active = {}
      job.active = active
      local handle = self.transport:keypad(session.access_token, id, operation, data, function(raw, failure)
        if not valid() then
          return
        end
        job.transfer = nil
        job.active = nil
        if failure and failure.category == "rate_limited" then
          self.rate_limit(failure)
        elseif failure and failure.code == 403 then
          failure = { category = "keypad_forbidden", code = 403 }
        end
        done(raw, failure)
      end)
      if job.active == active and self.jobs[id] == job then
        job.transfer = handle
      end
    end)
  end
  local function read_codes(done)
    call("users", nil, function(data, err)
      if err or not records_ok(data) or not Management.users(data, false) then
        return done(nil, err or { category = "malformed_response" })
      end
      done(data)
    end)
  end
  local function paired_notification(identity, code_id, done)
    call("notifications", nil, function(data, err)
      if err or not records_ok(data) then
        return done(nil, err or { category = "settings_unavailable" })
      end
      local pair, key = nil, identity .. "_" .. code_id
      for _, row in ipairs(data) do
        if type(row) ~= "table" then
          return done(nil, { category = "settings_unavailable" })
        end
        if row.notificationId == key then
          if
            pair
            or row.userId ~= identity
            or row.deviceId ~= id
            or row.notificationDefinitionId ~= "onunlockstateaction"
            or type(row.active) ~= "boolean"
          then
            return done(nil, { category = "settings_unavailable" })
          end
          pair = row
        end
      end
      done(pair)
    end)
  end
  local function execute(records, target, identity, pair)
    local requested = change.action == "delete" and { name = "", pin = "" } or change
    local body, err, pin, old_pin = payload(target, requested, device.code_length)
    if not body then
      return finish(nil, err)
    end
    if change.action ~= "delete" and pin ~= old_pin then
      for _, row in ipairs(records) do
        if row ~= target then
          local other = Management.reported_pin(row)
          if not other then
            return finish(nil, "codes_unavailable")
          elseif other == pin then
            return finish(nil, "duplicate_pin")
          end
        end
      end
    end
    local renamed = target and target.friendlyName ~= body.friendlyName
    local adjusts_notification = change.action == "delete" or renamed
    local wanted_notification = body.notificationEnabled
    if
      pair
      and wanted_notification ~= nil
      and (wanted_notification == true or wanted_notification == 1) ~= pair.active
    then
      return finish(nil, "settings_unavailable")
    end
    if wanted_notification == nil then
      wanted_notification = pair and pair.active or false
    end
    body.notificationEnabled = (wanted_notification == true or wanted_notification == 1) and 1 or 0
    if
      (body.notificationEnabled == 1 and not pair)
      or (renamed and pair and pair.filterValue ~= target.friendlyName)
    then
      return finish(nil, "settings_unavailable")
    end
    if change.action == "edit" and same_record(body, target, pin) then
      return finish(self:user_result(id, target))
    end

    local target_id = target and target.accesscodeId
    local function confirmed(row)
      local result = row and self:user_result(id, row) or {}
      if not pair then
        return finish(result)
      end
      local filter = renamed and body.friendlyName or pair.filterValue
      local function verify_notification()
        paired_notification(identity, target_id, function(current_pair, failure)
          if
            failure
            or (change.action == "delete" and current_pair ~= nil)
            or (
              change.action ~= "delete"
              and (not current_pair or current_pair.active ~= pair.active or current_pair.filterValue ~= filter)
            )
          then
            return finish(nil, "keypad_unconfirmed")
          end
          finish(result)
        end)
      end
      if not adjusts_notification then
        return verify_notification()
      end
      local notification = {
        notificationId = pair.notificationId,
        devicetypeId = device.device_type,
        notificationDefinitionId = pair.notificationDefinitionId,
        active = pair.active,
        filterValue = filter,
      }
      local operation = change.action == "delete" and "delete_notification" or "rename_notification"
      paired_notification(identity, target_id, function(latest, failure)
        if failure then
          return finish(nil, "keypad_unconfirmed")
        end
        if
          (not latest and change.action == "delete")
          or (renamed and latest and latest.active == pair.active and latest.filterValue == filter)
        then
          return finish(result)
        end
        if not latest or latest.active ~= pair.active or latest.filterValue ~= pair.filterValue then
          return finish(nil, "keypad_unconfirmed")
        end
        call(operation, notification, verify_notification)
      end)
    end
    local function verify(attempt)
      read_codes(function(loaded, failure)
        if loaded then
          if target_id then
            local row = find(loaded, target_id)
            if change.action == "delete" and not row then
              return confirmed()
            elseif change.action ~= "delete" and same_record(body, row, pin) then
              return confirmed(row)
            end
          elseif change.action == "add" then
            local match
            for _, row in ipairs(loaded) do
              if not find(records, row.accesscodeId) and same_record(body, row, pin) then
                if match then
                  return finish(nil, "keypad_unconfirmed")
                end
                match = row
              end
            end
            if match then
              return confirmed(match)
            end
          end
        end
        if attempt >= 3 or (failure and failure.category == "rate_limited") then
          return finish(nil, "keypad_unconfirmed")
        end
        job.retry = self.schedule(attempt, function()
          verify(attempt + 1)
        end)
      end)
    end
    call(actions[change.action], body, function(response, failure)
      if failure and not job.wrote then
        return finish(nil, failure.category)
      end
      if
        failure
        and (
          failure.category == "keypad_forbidden"
          or failure.category == "unauthorized"
          or failure.category == "sign_in_required"
          or failure.category == "rate_limited"
          or (failure.category == "http_error" and failure.code ~= 408)
        )
      then
        return finish(nil, failure.category)
      end
      if
        change.action == "add"
        and response
        and valid_string(response.accesscodeId, 128)
        and not find(records, response.accesscodeId)
      then
        target_id = response.accesscodeId
      end
      verify(1)
    end)
  end
  local function prepare(identity, pair)
    read_codes(function(records, err)
      if err then
        return finish(nil, err.category)
      end
      local target = change.id and find(records, change.id)
      if change.action ~= "add" then
        if not target then
          return finish(nil, "keypad_not_found")
        end
        if type(change.revision) ~= "string" or change.revision ~= self:revision(id, target) then
          return finish(nil, "keypad_stale")
        end
      end
      execute(records, target, identity, pair)
    end)
  end
  if change.action == "add" then
    prepare()
  else
    call("identity", nil, function(identity, failure)
      if failure or type(identity) ~= "table" or not valid_string(identity.identityId, 128) then
        return finish(nil, failure and failure.category or "settings_unavailable")
      end
      paired_notification(identity.identityId, change.id, function(pair, notification_error)
        if notification_error then
          return finish(nil, notification_error.category)
        end
        prepare(identity.identityId, pair)
      end)
    end)
  end
  return {
    cancel = function()
      if self.jobs[id] ~= job then
        return
      end
      if not job.wrote then
        return finish(nil, "cancelled")
      end
      -- A dispatched write may still land. Reserve this lock until the deadline.
      job.cancelled = true
      if job.transfer then
        job.transfer.cancel()
      end
      if job.retry then
        job.retry.cancel()
      end
    end,
  }
end

function Keypad:busy()
  local now = self.now()
  local pending = next(self.jobs) ~= nil
  for id, deadline in pairs(self.fences) do
    if deadline > now then
      pending = true
    else
      self.fences[id] = nil
    end
  end
  return pending
end

function Keypad:destroy()
  for _, job in pairs(self.jobs) do
    job.stop()
  end
end

return Keypad
