-- Public fields from Schlage's activity log and keypad code storage.
local Page = require("lib.ui.page")

local Management = {}

local events = {
  [1] = { "Locked", "Keypad", true },
  [2] = { "Unlocked", "Keypad", true },
  [3] = { "Locked", "Thumbturn" },
  [4] = { "Unlocked", "Thumbturn" },
  [5] = { "Locked", "One-touch locking" },
  [6] = { "Locked", "Mobile device" },
  [7] = { "Unlocked", "Mobile device" },
  [8] = { "Locked", "Timer" },
  [9] = { "Unlocked", "Timer" },
  [10] = { "Lock jammed" },
  [11] = { "Keypad disabled after invalid code", "Keypad" },
  [12] = { "Forced entry detected" },
  [14] = { "Access code added" },
  [15] = { "Access code deleted" },
  [20] = { "Firmware updated" },
  [21] = { "Low battery" },
  [22] = { "Batteries replaced" },
  [24] = { "History cleared" },
  [25] = { "Locked", "Remote" },
  [26] = { "Unlocked", "Remote" },
  [47] = { "Locked", "Schedule" },
  [48] = { "Unlocked", "Inside button" },
  [49] = { "Locked", "Inside button" },
  [52] = { "Unlocked", "Apple key" },
  [53] = { "Locked", "Apple key" },
  [64] = { "Deadlocked", "Keypad", true },
  [65] = { "Deadlocked", "Mobile device" },
  [76] = { "Unlocked", "Mechanical key" },
  [81] = { "Locked", "Linked lock" },
  [82] = { "Unlocked", "Linked lock" },
  [83] = { "Deadlocked", "Linked lock" },
  [255] = { "History cleared" },
}
local unknown_event = { "Unknown lock activity" }

local function leaps(year)
  return math.floor(year / 4) - math.floor(year / 100) + math.floor(year / 400)
end

-- Interpret Schlage's ISO 8601 timestamps without the controller's local offset.
local function epoch(value)
  if type(value) ~= "string" then
    return nil
  end
  local y, m, d, h, min, sec, tail = value:match("^(%d%d%d%d)-(%d%d)-(%d%d)T(%d%d):(%d%d):(%d%d)(.*)$")
  if not y then
    return nil
  end
  y, m, d, h, min, sec = tonumber(y), tonumber(m), tonumber(d), tonumber(h), tonumber(min), tonumber(sec)
  local leap = leaps(y) ~= leaps(y - 1)
  local month_days = { 31, leap and 29 or 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
  if y < 1970 or not month_days[m] or d < 1 or d > month_days[m] or h > 23 or min > 59 or sec > 59 then
    return nil
  end
  local fraction, zone = tail:match("^(%.%d+)(.*)$")
  zone = zone or tail
  local offset = 0
  if zone ~= "Z" then
    local sign, hours, minutes = zone:match("^([+-])(%d%d):(%d%d)$")
    hours, minutes = tonumber(hours), tonumber(minutes)
    if not hours or hours > 23 or minutes > 59 then
      return nil
    end
    offset = (sign == "-" and -1 or 1) * (hours * 3600 + minutes * 60)
  end
  local days = 365 * (y - 1970) + leaps(y - 1) - leaps(1969) + d - 1
  for month = 1, m - 1 do
    days = days + month_days[month]
  end
  return days * 86400 + h * 3600 + min * 60 + sec + (tonumber(fraction) or 0) - offset
end

function Management.reported_pin(record)
  local code, length = record.accessCode, record.accessCodeLength
  if type(code) == "number" then
    if code < 0 or code > 99999999 or code % 1 ~= 0 then
      return nil
    end
    code = string.format("%d", code)
  end
  if type(code) ~= "string" or not code:match("^[0-9]+$") then
    return nil
  end
  if length == nil then
    if type(record.accessCode) == "string" and #code >= 4 and #code <= 8 then
      return code
    end
    return nil
  end
  if type(record.accessCode) == "string" and #code ~= length then
    return nil
  end
  if type(length) ~= "number" or length < 4 or length > 8 or length % 1 ~= 0 or #code > length then
    return nil
  end
  return string.rep("0", length - #code) .. code
end

function Management.users(records, show_pins)
  local users, seen = {}, {}
  for _, record in ipairs(records) do
    if type(record) ~= "table" then
      return nil, { category = "malformed_response" }
    end
    local id, name, disabled = record.accesscodeId, record.friendlyName, record.disabled
    if
      type(id) ~= "string"
      or id == ""
      or seen[id]
      or type(name) ~= "string"
      or (disabled ~= nil and disabled ~= false and disabled ~= true and disabled ~= 0 and disabled ~= 1)
    then
      return nil, { category = "malformed_response" }
    end
    name = Page.cut(name:gsub("%c", " "), 100)
    seen[id] = true
    users[#users + 1] = {
      id = id,
      name = name,
      enabled = disabled ~= true and disabled ~= 1,
      pin = show_pins and Management.reported_pin(record) or nil,
    }
  end
  return users
end

function Management.needs_attribution(records)
  for _, record in ipairs(records) do
    local message = record.message
    local event = type(message) == "table" and events[message.eventCode]
    if event and event[3] then
      for _, id in ipairs({ message.keypadUuid or false, message.accessorUuid or false }) do
        if type(id) == "string" and id ~= "" then
          return true
        end
      end
    end
  end
  return false
end

function Management.history(records, users)
  local names = {}
  for _, user in ipairs(users or {}) do
    if user.name ~= "" then
      names[user.id] = user.name
    end
  end
  local rows = {}
  for index, record in ipairs(records) do
    local at = epoch(record.createdAt)
    if not at then
      return nil, { category = "malformed_response" }
    end
    local message = record.message
    local event
    if type(message) == "table" then
      event = events[message.eventCode] or unknown_event
    else
      event = message == "RESET_LOGS" and events[24] or unknown_event
    end
    local source = event[2] or "Schlage"
    if event[3] then
      source = names[message.keypadUuid] or names[message.accessorUuid] or source
    end
    rows[index] = { id = index, at = at, action = event[1], source = source }
  end
  table.sort(rows, function(a, b)
    if a.at == b.at then
      return a.id < b.id
    end
    return a.at > b.at
  end)
  return rows
end

return Management
