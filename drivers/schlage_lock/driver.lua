require("schlage.log_policy")
require("lib.utils")
local persist = require("lib.persist")
local Companion = require("schlage.companion")
local Selection = require("schlage.selection")
local Registry = require("schlage.registry")
local JSON = require("JSON")
local log = require("lib.logging")
local values = require("lib.values")
local Events = require("lib.events")
local Conditionals = require("lib.conditionals")
local Lock = require("lib.lock")
local Updates = require("schlage.updates")
local Diagnostics = require("schlage.diagnostics")
local companion, log_timer, selection, updating_selection, update_settings

local function configure_logging()
  log:setLogLevel(Properties["Log Level"] or "3 - Info")
  log:setLogMode(Properties["Log Mode"] or "Off")
  -- Preserve structured Ultra logging without raw companion message dumps.
  DEBUGPRINT, DEBUG_URL, DEBUG_RFN, DEBUG_WEBSOCKET, DEBUG_TIMER = false, false, false, false, false
  if log_timer then
    log_timer:Cancel()
    log_timer = nil
  end
  if log:isEnabled() then
    log_timer = C4:SetTimer(3 * 60 * 60 * 1000, function()
      log_timer = nil
      log:setLogMode("Off")
      C4:UpdateProperty("Log Mode", "Off")
    end)
  end
end

local function provider()
  return tonumber(C4:GetBoundProviderDevice(C4:GetDeviceID(), Registry.INPUT)) or 0
end

-- What each management error from the account says, as Last Command Result and History show it.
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
  backoff = "Schlage is temporarily limiting requests",
  transient_error = "Schlage did not answer",
  transport_error = "Schlage did not answer",
}

-- A users read that fails for one of these is tried again at the next report; any other error means the lock
-- has no users Control4 can reach.
local retryable = { backoff = true, rate_limited = true, transient_error = true, transport_error = true }

-- The account's command outcomes that end a command unmade.
local failures = {
  expired = "Schlage did not carry it out in time",
  cancelled = "it was cancelled",
  unconfirmed = "Schlage did not confirm it",
  fault = "the lock reported a fault",
  rejected = "Schlage refused it",
  authentication_failed = "the Schlage account needs to sign in again",
}

-- A History message that moved the lock, and the status it left it in.
local moved = { Locked = "locked", Deadlocked = "locked", Unlocked = "unlocked" }

--- @param err string|nil
--- @param default string|nil
--- @return string
local function reason(err, default)
  return reasons[err] or default or "Schlage refused the keypad change"
end

-- schlage_lock's adapter: its transport is the account driver, through the companion subscription.
local Adapter = {}
Adapter.__index = Adapter

--- @type Lock
local lock

--- Put a lock or unlock to the account, which carries it out against Schlage's cloud and reports its outcome.
--- @param cmd LockCommand
function Adapter:send(cmd)
  if not companion then
    return lock:answered(cmd.id, "refused", "the driver is not started")
  end
  local state = companion.state
  -- The account reports only its newest command, so one for the other way hears no more: it ends here if the lock
  -- shows it done, or with the lock's own change.
  local other = cmd.op == "lock" and "unlock" or "lock"
  if self.pending[other] then
    self:answer(other, "accepted")
  end
  -- A command made again before its outcome came shares that outcome.
  local ids = self.pending[cmd.op] and self.pending[cmd.op].ids or {}
  ids[#ids + 1] = cmd.id
  self.pending[cmd.op] = { ids = ids, before = Adapter.said(state) }
  C4:SendToProxy(Registry.INPUT, "LOCK_INTENT", {
    CHILD = tostring(C4:GetDeviceID()),
    NONCE = companion.subscription,
    ACTION = cmd.op == "lock" and "LOCK" or "UNLOCK",
  }, "NOTIFY")
end

function Adapter:refresh()
  if companion then
    companion:refresh()
  end
end

--- What the account last said of a command: its outcome, intent and count of outcomes reported.
--- @param state table
--- @return string
function Adapter.said(state)
  return table.concat({ state.outcome or "", state.intent or "", tostring(state.reported or "") }, "/")
end

--- Answer every command waiting on `intent`.
--- @param intent LockOp
--- @param answer LockAnswer
--- @param why string|nil
function Adapter:answer(intent, answer, why)
  local ids = self.pending[intent].ids
  self.pending[intent] = nil
  for _, id in ipairs(ids) do
    lock:answered(id, answer, why)
  end
end

--- The command's outcome, as the account reported it with `state`.
--- @param state table
function Adapter:outcome(state)
  local pending = self.pending[state.intent]
  if not pending then
    return
  end
  local outcome = state.outcome or "none"
  if Adapter.said(state) == pending.before then
    -- The account has not taken this command yet: the outcome is the last one's.
    return
  end
  pending.before = nil
  if outcome == "confirmed" then
    -- Only now: the library confirms a command for where the lock already shows on "accepted", and one the account
    -- has only queued may still fail. Until then the command stays pending.
    self:answer(state.intent, "accepted")
  elseif failures[outcome] or outcome:match("^rejected: ") then
    self:answer(
      state.intent,
      "refused",
      failures[outcome] or ("Schlage refused it: " .. outcome:gsub("^rejected: ", ""))
    )
  end
end

--- Hand the lock what the account reports.
--- @param state table
function Adapter:report(state)
  local identity = companion and companion.identity or {}
  local changed = self.identity and (self.identity.id ~= identity.id or self.identity.scope ~= identity.scope)
  self.identity = { id = identity.id, scope = identity.scope }
  C4:UpdateProperty("Driver Status", state.online and "Online" or "Offline")
  C4:UpdateProperty("Lock Name", state.name or "")
  C4:UpdateProperty("Lock Model", state.model or "")
  if changed then
    -- Another lock: nothing the last one showed, its users and History included, is this one's.
    lock:rebound()
  end
  if not state.online or state.supported == nil then
    lock:lost()
  end
  if state.online and state.supported ~= nil then
    lock:report({ status = state.bolt or "unknown", battery = state.battery, lowBattery = state.low_battery })
    self:outcome(state)
  else
    self.pending = {}
  end
end

--- A management read through the companion.
--- @param kind string
--- @param callback fun(rows: table[]|nil, err: string|nil)
--- @param change table|nil
local function read_management(kind, callback, change)
  if not companion then
    return callback(nil, "management_unavailable")
  end
  companion:read_management(kind, callback, change)
end

--- The keypad's users, as Manage Lock reads them.
--- @param withPins boolean
--- @param done fun(found: LockUsers|nil, reason: string|nil)
local function read_users(withPins, done)
  read_management(withPins and "users" or "users_probe", function(rows, err)
    if retryable[err] then
      return done(nil, reason(err))
    end
    local state = companion and companion.state or {}
    if not rows or not state.online then
      return done({ available = false, users = {} })
    end
    local users = {}
    for _, row in ipairs(rows) do
      users[#users + 1] =
        { key = row.id, revision = row.revision, name = row.name, active = row.enabled, pin = row.pin }
    end
    done({ available = true, writable = state.keypad == true, users = users })
  end)
end

--- A keypad change: the account makes it and reads the code back.
--- @param change LockUserChange
--- @param done fun(answer: LockChangeAnswer)
local function change_user(change, done)
  if not (companion and companion.state.online) then
    -- The account this driver is now connected to may speak for a lock that was not chosen here.
    return done({ refused = "the lock is offline" })
  end
  local desired, diff = change.desired or {}, change.diff or {}
  local enabled
  if change.action ~= "delete" then
    enabled = desired.active == true
  end
  read_management("keypad", function(rows, err)
    local row = rows and rows[1]
    if not rows or (change.action ~= "delete" and not row) then
      return done({
        refused = reason(err),
        forbidden = err == "keypad_forbidden",
        unsure = err == "keypad_unconfirmed",
      })
    end
    if change.action == "delete" then
      return done({ user = { key = change.key } })
    end
    done({ user = { key = row.id, revision = row.revision, name = row.name, active = row.enabled, pin = row.pin } })
  end, {
    action = change.action,
    id = change.key,
    -- An empty name or PIN keeps what the code has.
    name = change.action == "delete" and "" or desired.name,
    pin = change.action == "delete" and "" or (diff.pin or ""),
    enabled = enabled,
    revision = change.revision,
  })
end

local NO_HISTORY = "Schlage did not return it"

--- The lock's activity, as History reads it.
--- @param since number
--- @param done fun(entries: LockHistoryEntry[]|nil, reason: string|nil)
local function read_history(since, done)
  read_management("history", function(rows, err)
    if not rows then
      return done(nil, err ~= "management_unavailable" and reason(err, NO_HISTORY) or NO_HISTORY)
    end
    local entries = {}
    for _, row in ipairs(rows) do
      if type(row.at) == "number" and row.at >= since then
        entries[#entries + 1] = { at = row.at, message = row.action, source = row.source, status = moved[row.action] }
      end
    end
    done(entries)
  end)
end

lock = Lock.new(
  setmetatable({
    users = { read = read_users, change = change_user },
    history = read_history,
    -- The commands waiting for the account's outcome, by intent.
    pending = {},
  }, Adapter),
  {
    api = 1,
    backend = "Schlage Home",
    -- The account may hold a command 30 s behind Schlage's rate limit, then waits 30 s for the bolt: its own
    -- outcome ends a command sooner.
    windowMs = 70000,
    users = { pin = { min = 4, max = 8 }, nameMax = 64 },
  }
)

--- Programming from before the lock library: its events and conditionals are gone, so Composer doesn't offer
--- ones that never fire. The release notes say what replaces each.
local OLD_VARIABLES =
  { "BOLT_STATE", "BATTERY_KNOWN", "LOW_BATTERY_STATE", "LAST_SUCCESSFUL_UPDATE", "REQUESTED_ACTION" }

local function drop_old_programming()
  -- ONLINE, JAMMED, BATTERY_PERCENT and COMMAND_OUTCOME carry on in the variables they were.
  for _, name in ipairs(OLD_VARIABLES) do
    if Variables and Variables[name] ~= nil then
      C4:DeleteVariable(name)
    end
  end
  for key in pairs(Conditionals:getConditionals().schlage_lock or {}) do
    Conditionals:deleteConditional("schlage_lock", key)
  end
end

--- Runs once the lock has its own events: programming binds to an event's ID, so none of them may take an old one's.
local function drop_old_events()
  for key in pairs(Events:getEvents().schlage_lock or {}) do
    Events:deleteEvent("schlage_lock", key)
  end
end

function OnDriverInit()
  if companion then
    companion:cancel_management()
  end
  update_settings = nil
  if selection then
    selection.alive = false
    selection = nil
  end
  if log_timer then
    log_timer:Cancel()
    log_timer = nil
  end
  log:setLogName("Schlage Lock")
  companion = nil
  -- The lock library's variables keep their ids, and the programming on them, across a Director restart.
  values:restoreValues()
end

function OnDriverLateInit()
  C4:UpdateProperty("Driver Status", "Initializing")
  configure_logging()
  update_settings = Updates.settings()
  update_settings:sync()
  companion = Companion.new({
    persist = persist,
    provider = provider,
    nonce = function()
      return C4:UUID("RANDOM")
    end,
    send = function(nonce)
      C4:SendToProxy(Registry.INPUT, "REFRESH_STATE", { CHILD = tostring(C4:GetDeviceID()), NONCE = nonce }, "NOTIFY")
    end,
    send_management = function(nonce, kind, request, change)
      local params = { CHILD = tostring(C4:GetDeviceID()), NONCE = nonce, KIND = kind, REQUEST = request }
      if change then
        params.JSON = JSON:encode(change)
        SendSecretToDevice(provider(), "SCHLAGE_KEYPAD_CHANGE", params)
      else
        C4:SendToProxy(Registry.INPUT, "MANAGEMENT_READ", params, "NOTIFY")
      end
    end,
    schedule = function(seconds, callback)
      local timer = C4:SetTimer(seconds * 1000, callback)
      return {
        cancel = function()
          timer:Cancel()
        end,
      }
    end,
    on_state = function(state)
      lock.adapter:report(state)
    end,
    accepts = function(data)
      return not selection or (selection.account == provider() and selection:accepts(data))
    end,
    on_identity = function(identity)
      if selection then
        selection:adopt(identity)
      end
    end,
  })
  selection = Selection.new({
    store = persist,
    provider = provider,
    identity = function()
      return companion.identity
    end,
    accounts = function()
      return C4:GetDevicesByC4iName("schlage_account.c4z") or {}
    end,
    nonce = function()
      return C4:UUID("RANDOM")
    end,
    send = function(account, command, params)
      params.CHILD = tostring(C4:GetDeviceID())
      C4:SendToDevice(account, command, params, true, false)
    end,
    detach = function()
      local old = provider()
      if old > 0 and companion.subscription then
        C4:SendToDevice(
          old,
          "SCHLAGE_RELEASE_LOCK",
          { CHILD = tostring(C4:GetDeviceID()), NONCE = companion.subscription },
          true,
          false
        )
      end
      C4:Unbind(C4:GetDeviceID(), Registry.INPUT)
      companion:suspend()
    end,
    on_lists = function(accounts, account, locks, chosen)
      updating_selection = true
      C4:UpdatePropertyList("Schlage Account", table.concat(accounts, ","), account)
      C4:UpdatePropertyList("Lock", table.concat(locks, ","), chosen)
      updating_selection = false
    end,
    on_status = function(value)
      C4:UpdateProperty("Selection Status", value)
    end,
    on_selected = function()
      companion:refresh()
    end,
  })
  selection:refresh()
  C4:UpdateProperty("Driver Version", C4:GetDriverConfigInfo("version"))
  drop_old_programming()
  -- Asks the account for the lock's state, through Adapter:refresh.
  lock:start()
  drop_old_events()
end

function OnBindingChanged(binding)
  if binding == Registry.INPUT and companion then
    if selection then
      selection:binding_changed()
    end
    companion:refresh()
  end
end

function ExecuteCommand(command, params)
  if command == "LUA_ACTION" then
    command = params and params.ACTION
  end
  params = params or {}
  if update_settings and update_settings:execute(command, params) then
    return
  end
  if command == "Diagnostics_Snapshot" then
    local state = companion and companion.state or {}
    print(Diagnostics.render({
      role = "lock",
      version = C4:GetDriverConfigInfo("version"),
      os_version = (C4:GetVersionInfo() or {}).version,
      online = state.online,
      bolt = state.bolt,
      battery_percent = state.battery,
      low_battery = state.low_battery,
      selected = selection and selection.id ~= "" or false,
      outcome = state.outcome,
      log_mode = Properties["Log Mode"],
      log_level = log:getLogLevel(),
      automatic_updates = update_settings and update_settings:get("Automatic Updates"),
      update_channel = update_settings and update_settings:get("Update Channel"),
    }))
    return
  end
  if not companion then
    return
  end
  if command == "LOCK" or command == "UNLOCK" or command == "TOGGLE" then
    lock:command(command:lower())
    return
  end
  if command == "Refresh_State" then
    companion:refresh()
  elseif command == "Refresh_Available_Locks" then
    selection:refresh()
  elseif command == "SCHLAGE_CATALOG_CHANGED" then
    if not selection.account or tonumber(params.SOURCE) == selection.account then
      selection:refresh()
    end
  elseif command == "SCHLAGE_CATALOG" then
    local ok, value = pcall(JSON.decode, JSON, params.JSON or "")
    if ok then
      selection:catalog(tonumber(params.SOURCE), params.NONCE, value)
    end
  elseif command == "SCHLAGE_SELECTED" then
    selection:accepted(tonumber(params.SOURCE), params)
  elseif command == "SCHLAGE_IDENTIFY" then
    local source = tonumber(params.SOURCE)
    -- This is a public identity census, never an authentication exchange.
    if source and type(params.NONCE) == "string" then
      C4:SendToDevice(source, "SCHLAGE_IDENTITY", {
        CHILD = tostring(C4:GetDeviceID()),
        NONCE = params.NONCE,
        SCOPE = companion.identity.scope or "",
        ID = companion.identity.id or "",
      }, true, false)
    end
  elseif command == "SCHLAGE_ACCOUNT_RESET" and tonumber(params.SOURCE) == provider() then
    selection:refresh()
    companion:refresh()
  elseif command == "SCHLAGE_MANAGEMENT_RESULT" then
    local ok, value = pcall(JSON.decode, JSON, params.JSON or "")
    if ok then
      companion:take_management(tonumber(params.SOURCE), params.NONCE, params.KIND, params.REQUEST, value)
    end
  elseif command == "SCHLAGE_SNAPSHOT" then
    local ok, value = pcall(JSON.decode, JSON, params.JSON or "")
    if ok then
      companion:take(tonumber(params.SOURCE), params.NONCE, value)
    end
  end
end

function OnDriverDestroyed()
  -- The lock library tells and fires nothing more, so a driver update leaves the proxy showing the lock's status
  -- rather than a loss that would cost the next load a History entry.
  if lock then
    lock:stop()
  end
  update_settings = nil
  if selection then
    selection.alive = false
    if selection.account and selection.request_nonce then
      C4:SendToDevice(
        selection.account,
        "SCHLAGE_STOP_CATALOG",
        { CHILD = tostring(C4:GetDeviceID()), NONCE = selection.request_nonce },
        true,
        false
      )
    end
    selection = nil
  end
  if log_timer then
    log_timer:Cancel()
    log_timer = nil
  end
  if companion then
    companion:cancel_management()
  end
  companion = nil
end

function OnPropertyChanged(property)
  if update_settings and update_settings:changed(property) then
    return
  end
  if selection and not updating_selection then
    if property == "Schlage Account" then
      selection:choose_account(Properties[property])
      return
    end
    if property == "Lock" then
      selection:choose_lock(Properties[property])
      return
    end
  end
  if companion and (property == "Log Mode" or property == "Log Level") then
    configure_logging()
  end
end
