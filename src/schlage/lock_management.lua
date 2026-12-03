-- Navigator's Manage Lock XML, using only projected fields from the account.
require("drivers-common-public.global.lib")

local LockManagement = {}
LockManagement.__index = LockManagement

local function tag(name, value)
  return "<" .. name .. ">" .. value .. "</" .. name .. ">"
end

local function text(name, value)
  return tag(name, XMLEncode(tostring(value)))
end

function LockManagement.new(read, notify, online, status)
  return setmetatable({
    read = read,
    notify = notify,
    online = online,
    status = status,
    ids = {},
    next_id = 0,
    user_limit = 0,
    write_controls = false,
  }, LockManagement)
end

function LockManagement:identity(id, scope)
  if self.id == id and self.scope == scope then
    return
  end
  self.id, self.scope, self.ids, self.revisions = id, scope, {}, {}
  self.refusal, self.forbidden = nil, nil
  self:users_available(false)
  self.status("Not retrieved")
  return true
end

function LockManagement:users_available(available)
  local limit = available and 250 or 0
  if self.user_limit ~= limit then
    self.user_limit = limit
    self.notify("CAPABILITY_CHANGED", { NAME = "max_users", VALUE = tostring(limit) })
    if self.writable then
      self:can_write(true)
    end
  end
end

function LockManagement:can_write(supported)
  self.writable = supported == true
  local enabled = self.writable and self.user_limit > 0 and not self.forbidden
  if enabled ~= self.write_controls then
    self.write_controls = enabled
    for _, name in ipairs({ "can_add_remove_user", "can_edit_user", "can_edit_user_pin" }) do
      self.notify("CAPABILITY_CHANGED", { NAME = name, VALUE = enabled and "True" or "False" })
    end
  end
end

function LockManagement:user_id(code_id, revision)
  local id = self.ids[code_id]
  if not id or self.revisions[code_id] ~= revision then
    self.next_id = self.next_id + 1
    id = self.next_id
  end
  return id
end

-- Navigator expects a complete schedule shape in both lists and change replies.
local schedule_defaults = {
  { "IS_RESTRICTED_SCHEDULE", "false" },
  { "START_TIME", "0" },
  { "END_TIME", "1439" },
  { "SCHEDULE_TYPE", "daily" },
  { "START_DAY", "1" },
  { "START_MONTH", "1" },
  { "START_YEAR", "0" },
  { "END_DAY", "31" },
  { "END_MONTH", "12" },
  { "END_YEAR", "9999" },
  { "SCHEDULED_DAYS", "true,true,true,true,true,true,true" },
}
local schedule_xml = {}
for index, field in ipairs(schedule_defaults) do
  schedule_xml[index] = text(field[1]:lower(), field[2])
end
schedule_xml = table.concat(schedule_xml)

function LockManagement:users(rows, send)
  local available = rows ~= nil and self.online()
  self:users_available(available)
  local suffix = self.write_controls and "" or " (read only)"
  if not send then
    self.status(available and ("Available" .. suffix) or "Unavailable")
    return
  end
  self.status(rows and string.format("User codes returned (%d)%s", #rows, suffix) or "Unavailable")
  local list, current, revisions = {}, {}, {}
  for _, row in ipairs(rows or {}) do
    local id = self:user_id(row.id, row.revision)
    current[row.id] = id
    revisions[row.id] = row.revision
    list[#list + 1] = tag(
      "user",
      text("user_id", id)
        .. text("user_name", row.name)
        .. text("passcode", row.pin or "")
        .. text("is_active", row.enabled)
        .. schedule_xml
    )
  end
  if rows then
    self.ids, self.revisions = current, revisions
  end
  self.notify("USERS", tag("lock_users", table.concat(list)))
end

function LockManagement:history(rows, err)
  if err then
    rows = { { id = 1, at = os.time(), action = "Schlage history is unavailable", source = "Control4 app" } }
  end
  local list = {}
  local function append(row)
    list[#list + 1] = tag(
      "history_item",
      text("history_id", row.id)
        .. text("date", os.date("%m/%d/%Y", math.floor(row.at)))
        .. text("time", os.date("%I:%M:%S %p", math.floor(row.at)))
        .. text("message", row.action)
        .. text("source", row.source)
    )
  end
  local refusal = self.refusal
  if refusal and os.time() - refusal.at > 86400 then
    refusal = nil
    self.refusal = nil
  end
  for _, row in ipairs(rows or {}) do
    if refusal and refusal.at >= row.at then
      append(refusal)
      refusal = nil
    end
    append(row)
  end
  if refusal then
    append(refusal)
  end
  self.notify("HISTORY", tag("lock_history", table.concat(list)))
end

local actions = { ADD_USER = "add", EDIT_USER = "edit", DELETE_USER = "delete" }
local replies = { add = "USER_ADDED", edit = "USER_CHANGED", delete = "USER_DELETED" }
local reasons = {
  management_unavailable = "Keypad changes are unavailable in Control4",
  keypad_forbidden = "Schlage did not grant permission to change keypad codes",
  keypad_busy = "Another keypad change is in progress",
  keypad_stale = "This user changed in Schlage Home. Reopen Users before editing",
  keypad_not_found = "That user is no longer on this lock. Reopen Users to refresh the list",
  keypad_unconfirmed = "Schlage has not confirmed the change. Check Schlage Home before trying again",
  duplicate_pin = "Another user on this lock already has that PIN",
  invalid_pin = "Enter 4 to 8 digits, using the configured PIN length if your lock requires one",
  invalid_name = "Enter a name for this keypad user",
  settings_unavailable = "Schlage did not return the existing schedule or notification settings",
  codes_unavailable = "Schlage did not return enough PIN information to check for duplicates",
  rate_limited = "Schlage is temporarily limiting requests",
  update_in_progress = "Wait for the driver update to finish before changing keypad codes",
}

function LockManagement:refuse(reason)
  if reason == "keypad_forbidden" then
    self.forbidden = true
    self:can_write(self.writable)
  end
  self.refusal = {
    id = 1000000,
    at = os.time(),
    action = reasons[reason] or "Schlage refused the keypad change",
    source = "Control4 app",
  }
  self:handle("REQUEST_HISTORY")
end

function LockManagement:change(action, params)
  if not self.write_controls then
    return self:refuse("management_unavailable")
  end
  params = type(params) == "table" and params or {}
  local slot = tonumber(params.USER_ID)
  local code_id
  if action ~= "add" then
    for id, number in pairs(self.ids) do
      if number == slot then
        code_id = id
        break
      end
    end
    if not code_id then
      return self:refuse("keypad_not_found")
    end
  end
  local enabled
  if params.IS_ACTIVE ~= nil then
    local state = tostring(params.IS_ACTIVE):lower()
    if state ~= "true" and state ~= "false" and state ~= "1" and state ~= "0" then
      return self:refuse("invalid_change")
    end
    enabled = state == "true" or state == "1"
  end
  local name = type(params.USER_NAME) == "string" and params.USER_NAME:match("^%s*(.-)%s*$") or ""
  if action ~= "delete" and params.PASSCODE ~= nil and type(params.PASSCODE) ~= "string" then
    return self:refuse("invalid_pin")
  end
  local pin = type(params.PASSCODE) == "string" and params.PASSCODE or ""
  self.read("keypad", function(rows, err)
    local row = rows and rows[1]
    if not rows or (action ~= "delete" and not row) then
      return self:refuse(err)
    end
    if action == "delete" then
      self.ids[code_id], self.revisions[code_id] = nil, nil
      self.notify(replies[action], { USER_ID = tostring(slot) })
      return self:handle("REQUEST_USERS")
    end
    local id = self:user_id(row.id, row.revision)
    self.ids[row.id], self.revisions[row.id] = id, row.revision
    local fields = {
      USER_ID = tostring(slot or id),
      USER_NAME = row.name,
      PASSCODE = row.pin or "",
      IS_ACTIVE = tostring(row.enabled),
    }
    for _, field in ipairs(schedule_defaults) do
      fields[field[1]] = field[2]
    end
    self.notify(replies[action], fields)
    self:handle("REQUEST_USERS")
  end, { action = action, id = code_id, name = name, pin = pin, enabled = enabled, revision = self.revisions[code_id] })
end

function LockManagement:handle(command, params)
  if command == "REQUEST_HISTORY" then
    self.read("history", function(rows, err)
      self:history(rows, err)
    end)
  elseif command == "REQUEST_USERS" then
    self.status("Retrieving user codes")
    self.read("users", function(rows)
      self:users(rows, true)
    end)
  elseif actions[command] then
    self:change(actions[command], params)
  elseif command == "REQUEST_SETTINGS" then
    self.notify("SETTINGS", tag("lock_settings", ""))
  elseif command == "REQUEST_CUSTOM_SETTINGS" then
    self.notify("CUSTOM_SETTINGS", tag("lock_custom_settings", ""))
  else
    return false
  end
  return true
end

return LockManagement
