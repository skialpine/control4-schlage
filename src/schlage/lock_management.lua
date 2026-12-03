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
  return setmetatable(
    { read = read, notify = notify, online = online, status = status, ids = {}, next_id = 0, user_limit = 0 },
    LockManagement
  )
end

function LockManagement:identity(id, scope)
  if self.id == id and self.scope == scope then
    return
  end
  self.id, self.scope, self.ids, self.refusal = id, scope, {}, nil
  self:users_available(false)
  self.status("Not retrieved")
  return true
end

function LockManagement:users_available(available)
  local limit = available and 250 or 0
  if self.user_limit ~= limit then
    self.user_limit = limit
    self.notify("CAPABILITY_CHANGED", { NAME = "max_users", VALUE = tostring(limit) })
  end
end

function LockManagement:users(rows, send)
  local available = rows ~= nil and self.online()
  self:users_available(available)
  if not send then
    self.status(available and "Available (read only)" or "Unavailable")
    return
  end
  self.status(rows and string.format("User codes returned (%d, read only)", #rows) or "Unavailable")
  local list, current = {}, {}
  for _, row in ipairs(rows or {}) do
    local id = self.ids[row.id]
    if not id then
      self.next_id = self.next_id + 1
      id = self.next_id
    end
    current[row.id] = id
    list[#list + 1] = tag(
      "user",
      text("user_id", id)
        .. text("user_name", row.name)
        .. text("passcode", row.pin or "")
        .. text("is_active", row.enabled)
        -- Match the standard lock proxy's Users XML defaults. Schedule controls are disabled.
        .. "<is_restricted_schedule>false</is_restricted_schedule>"
        .. "<start_time>0</start_time><end_time>1439</end_time><schedule_type>daily</schedule_type>"
        .. "<start_day>1</start_day><start_month>1</start_month><start_year>0</start_year>"
        .. "<end_day>31</end_day><end_month>12</end_month><end_year>9999</end_year>"
        .. "<scheduled_days>true,true,true,true,true,true,true</scheduled_days>"
    )
  end
  if rows then
    self.ids = current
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

function LockManagement:handle(command)
  if command == "REQUEST_HISTORY" then
    self.read("history", function(rows, err)
      self:history(rows, err)
    end)
  elseif command == "REQUEST_USERS" then
    self.status("Retrieving user codes")
    self.read("users", function(rows)
      self:users(rows, true)
    end)
  elseif command == "ADD_USER" or command == "EDIT_USER" or command == "DELETE_USER" then
    self.refusal = {
      id = 1000000,
      at = os.time(),
      action = "Keypad changes are unavailable in Control4",
      source = "Control4 app",
    }
    self:handle("REQUEST_HISTORY")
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
