require("schlage.log_policy")
require("lib.utils")
local log = require("lib.logging")
local persist = require("lib.persist")
local Config = require("schlage.config")
local Transport = require("schlage.transport")
local Cognito = require("schlage.cognito")
local Account = require("schlage.account")
local Client = require("schlage.client")
local redact = require("schlage.redact")
local SRP = require("schlage.cognito_srp")
local bindings = require("lib.bindings")
local Bridge = require("schlage.bridge")
local Poller = require("schlage.poller")
local Keypad = require("schlage.keypad")
local Commands = require("schlage.commands")
local Updates = require("schlage.updates")
local Diagnostics = require("schlage.diagnostics")
local BatteryAlert = require("schlage.battery_alert")
local Events = require("lib.events")
local companions = require("lib.companions")
local embedded = require("lib.embedded")
local Setup = require("schlage.setup")
local SetupPage = require("lib.ui.page")
local setupParams = require("lib.ui.page-params")
local LockName = require("schlage.lock_name")
local PushNotifications = require("schlage.push_notifications")
local crypto = require("crypto")
local bytes = require("crypto.utils").bytes
local account, client, log_timer, bridge, poller, commands, updater, update_settings, keypad
local keypad_fences = {}
local battery_alert, battery_push, latest_battery_alert
local presentation_ready = false
local setup = Setup.new(function()
  if presentation_ready and account and account.session and poller and poller:fresh() then
    return bridge
  end
end)

UIR.suppressDebug.SCHLAGE_SETUP = true
function UIR.SCHLAGE_SETUP(raw)
  local params = setupParams(raw or {})
  if type(params.request) ~= "string" or #params.request > 100 then
    return
  end
  local function reply(result)
    result.request = params.request
    SetupPage.send("SCHLAGE_SETUP_RESULT", result)
  end
  if params.action == "list" then
    local state = setup:state()
    state.sign_in_status = redact.category(Properties["Driver Status"])
    reply(state)
  elseif params.action == "preview" then
    reply(setup:preview(params.choices))
  elseif params.action == "apply" then
    if updater and updater.active then
      reply({ error = "Wait for the driver update check to finish, then try again." })
      return
    end
    setup:apply(params.token, reply)
  else
    reply({ error = "Unknown setup action." })
  end
end
local function monotonic()
  return C4:GetTickCount() / 1000
end
local function configure_battery_alert()
  if battery_push then
    battery_push:cancel()
    battery_push:configure(Properties["Low Battery Push Notifications"] == "On")
  end
  if battery_alert then
    battery_alert:configure({
      enabled = true,
      push_enabled = Properties["Low Battery Push Notifications"] == "On",
      at = Properties["Battery Alert Time"] or "09:00",
      threshold = Properties["Battery Alert Threshold (%)"] or "20",
    })
  end
end

local function check_batteries_impl()
  if
    not battery_alert
    or not bridge
    or not bridge.registry.scope
    or not account
    or not account.session
    or not poller
    or not poller:fresh()
  then
    if battery_alert then
      battery_alert:update({ online = false }, {})
    end
    return
  end
  local low = 0
  for id, device in pairs(client.devices) do
    battery_alert:update({
      name = device.name,
      online = device.connected,
      supported = device.supported,
      battery = device.battery,
      low_battery = device.low_battery,
      updated_at = client.observed_epoch[id],
    }, { scope = bridge.registry.scope, id = id })
    local observed = client.observed_at[id]
    if
      battery_alert.valid
      and device.supported
      and device.connected
      and observed
      and monotonic() >= observed
      and monotonic() - observed < 120
      and (device.low_battery == true or (device.battery ~= nil and device.battery <= battery_alert.threshold))
    then
      low = low + 1
    end
  end
  if battery_alert.valid then
    C4:UpdateProperty(
      "Battery Alert Status",
      string.format(
        "%d low-battery lock%s; daily after %s local; automatic push %s",
        low,
        low == 1 and "" or "s",
        Properties["Battery Alert Time"] or "09:00",
        Properties["Low Battery Push Notifications"] == "On" and "On" or "Off"
      )
    )
  end
end

local function check_batteries()
  -- Notification problems must not interrupt cloud polling or lock commands.
  local ok = pcall(check_batteries_impl)
  if not ok then
    C4:UpdateProperty("Battery Alert Status", "Battery alert check failed")
  end
end
local function schedule(seconds, callback)
  local timer = C4:SetTimer(math.max(1, math.floor(seconds * 1000)), callback)
  return {
    cancel = function()
      timer:Cancel()
    end,
  }
end

local function status(category)
  category = redact.category(category)
  C4:UpdateProperty("Driver Status", category)
  C4:UpdateProperty("Credentials", account and account:credential_status() or "Unavailable")
  log:info("Schlage account status: %s", category)
end

local function empty_discovery()
  setup:invalidate()
  if battery_push then
    battery_push:cancel()
  end
  if commands then
    commands:cancel()
  end
  if poller then
    poller:stop()
  end
  if bridge then
    bridge:invalidate()
  end
  if client then
    client:cancel()
  end
  -- Reinitialization still cancels old work above, but Director does not allow
  -- property or variable publication until OnDriverLateInit.
  if not presentation_ready then
    return
  end
  C4:UpdateProperty("Discovered Locks", "Not retrieved")
  C4:UpdateProperty("Last Session Renewal", "Not yet observed")
  C4:UpdateProperty("Polling Status", "Waiting for sign in")
  if battery_alert then
    battery_alert:update({ online = false }, {})
  end
  C4:SetVariable("BATTERY_ALERT_MESSAGE", "")
end

local function discovery_text(value, fallback)
  if value == "" then
    return fallback
  end
  -- Print only public fields, on one line per lock. Never print a response table.
  return value:gsub("[%z\1-\31\127]", " "):sub(1, 120)
end

local function report_discovery(devices, err, show_details)
  if err then
    if err.category ~= "cancelled" then
      C4:UpdateProperty("Discovered Locks", "Retrieval failed: " .. redact.category(err.category))
      if show_details then
        print("Schlage discovery failed: " .. redact.category(err.category))
      end
    end
    return
  end
  local summary = #devices .. (#devices == 1 and " lock found" or " locks found")
  C4:UpdateProperty("Discovered Locks", summary)
  log:info("Schlage discovery returned %d devices", #devices)
  if show_details then
    -- An explicit installer action prints even when diagnostic Log Mode is Off.
    local listing = { "Schlage discovery: " .. summary }
    for i, device in ipairs(devices) do
      listing[#listing + 1] = string.format(
        "  %d. %s | type=%s | model=%s%s",
        i,
        discovery_text(device.name, "Unnamed lock"),
        discovery_text(device.device_type, "Unknown"),
        discovery_text(device.model, "Not provided"),
        device.supported and "" or " | unsupported"
      )
    end
    -- One output call keeps the heading and rows together in Composer.
    print(table.concat(listing, "\n"))
  end
end

local function discover(show_details)
  if poller then
    poller:refresh(show_details and function(devices, err)
      report_discovery(devices, err, true)
    end or nil)
  end
end

local function configure_logging()
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  -- The shared logger enables raw dumps at Ultra/Print; Schlage secrets must
  -- remain protected even at that level. Apply this policy after its setters.
  Transport.quiet()
  if log_timer then
    log_timer:Cancel()
    log_timer = nil
  end
  if log:isEnabled() then
    log_timer = C4:SetTimer(3 * 60 * 60 * 1000, function()
      log_timer = nil
      log:setLogMode("Off")
      C4:UpdateProperty("Log Mode", "Off")
      Transport.quiet()
    end)
  end
end

function OnDriverInit()
  presentation_ready = false
  setup:invalidate()
  if battery_push then
    battery_push:stop()
  end
  battery_push = nil
  if battery_alert then
    battery_alert:stop()
  end
  battery_alert = nil
  latest_battery_alert = 0
  if updater then
    updater:stop()
  end
  updater, update_settings = nil, nil
  if keypad then
    keypad:destroy()
    keypad = nil
  end
  if bridge then
    bridge.children = {}
  end
  if commands then
    commands:cancel()
    commands = nil
  end
  if poller then
    poller:stop()
  end
  if bridge then
    bridge:destroy(true)
    bridge = nil
  end
  if account then
    account:destroy()
  end
  if client then
    client:cancel()
  end
  if log_timer then
    log_timer:Cancel()
    log_timer = nil
  end
  account, client = nil, nil
  poller, bridge = nil, nil
  Transport.quiet()
  log:setLogName("Schlage Account")
  C4:AddVariable("BATTERY_ALERT_MESSAGE", "", "STRING", true, false)
  bindings:restoreBindings()
end

local function save_credential(property, field)
  local value = Properties[property]
  if not account or type(value) ~= "string" or value == "" then
    return false
  end
  local ok, changed = pcall(account.enter, account, field, value)
  C4:UpdateProperty(property, "")
  if not ok then
    status("storage_error")
    return nil
  end
  return changed
end

local function save_pending_credentials()
  local email_changed = save_credential("Schlage Email", "username")
  if email_changed == nil then
    C4:UpdateProperty("Schlage Password", "")
    return nil
  end
  local password_changed = save_credential("Schlage Password", "password")
  if password_changed == nil then
    return nil
  end
  return email_changed or password_changed
end

function OnDriverLateInit()
  -- Set Up Locks adds only the locks the installer picks, with setup rather than setupNew, so no lock is recorded at
  -- start: begin is owed only so the record exists.
  companions:begin()
  presentation_ready = true
  C4:UpdateProperty("Driver Status", "initializing")
  C4:UpdateProperty("Credentials", "Loading")
  C4:UpdateProperty("Last Session Renewal", "Not yet observed")
  C4:UpdateProperty("Last Battery Alert", "Never")
  C4:UpdateProperty("Discovered Locks", "Not retrieved")
  C4:UpdateProperty("Polling Status", "Waiting for sign in")
  C4:SetVariable("BATTERY_ALERT_MESSAGE", "")
  configure_logging()
  if battery_push then
    battery_push:stop()
  end
  battery_push = PushNotifications.new({
    owner = C4:GetDeviceID(),
    now = monotonic,
    schedule = schedule,
    token = function(identity)
      return bytes.to_hex(crypto.sha256.sha256((identity.scope or "") .. "\0" .. (identity.id or ""))):sub(1, 24)
    end,
    valid = function(identity, test)
      if test then
        return true
      end
      if
        not battery_alert
        or not battery_alert.valid
        or not account
        or not account.session
        or not bridge
        or identity.scope ~= bridge.registry.scope
        or not poller
        or not poller:fresh()
      then
        return false
      end
      local device = client.devices[identity.id]
      local observed = client.observed_at[identity.id]
      local threshold = tonumber(Properties["Battery Alert Threshold (%)"]) or 20
      return device
        and device.supported
        and device.connected
        and observed
        and monotonic() - observed < 120
        and (device.low_battery == true or (device.battery ~= nil and device.battery <= threshold))
    end,
    status = function(value)
      C4:UpdateProperty("Battery Push Status", value)
    end,
  })
  if battery_alert then
    battery_alert:stop()
  end
  Events:getOrAddEvent(
    "schlage_account",
    "daily_low_battery",
    "Daily Low Battery Alert",
    "NAME Daily Low Battery Alert"
  )
  Events:restoreEvents()
  battery_alert = BatteryAlert.new({
    persist = persist,
    push_ready = function()
      return battery_push:ready()
    end,
    push = function(identity, message, test)
      return battery_push:submit(identity, message, test)
    end,
    fire = function()
      Events:fire("schlage_account", "daily_low_battery")
    end,
    message = function(message)
      C4:SetVariable("BATTERY_ALERT_MESSAGE", message)
    end,
    status = function(value)
      C4:UpdateProperty("Battery Alert Status", value)
    end,
    last = function(value, epoch)
      if epoch and epoch >= (latest_battery_alert or 0) then
        latest_battery_alert = epoch
        C4:UpdateProperty("Last Battery Alert", value)
      end
    end,
    name = function(identity, fallback)
      if not bridge or identity.scope ~= bridge.registry.scope then
        return fallback
      end
      local binding = bridge.registry:binding(identity.id)
      return LockName.resolve(C4:GetDeviceID(), binding and binding.bindingId, fallback)
    end,
  })
  configure_battery_alert()
  if updater then
    updater:stop()
  end
  update_settings = Updates.settings()
  updater = Updates.new({
    schedule = schedule,
    setting = function(name)
      return update_settings:get(name)
    end,
    busy = function()
      if setup.running or (keypad and keypad:busy()) then
        return true
      end
      if battery_push and (battery_push.active or #battery_push.jobs > 0) then
        return true
      end
      for _, slot in pairs(commands and commands.slots or {}) do
        if slot.active or slot.queue or slot.preparing then
          return true
        end
      end
      return false
    end,
    status = function(value)
      C4:UpdateProperty("Update Status", value)
    end,
    checked = function(epoch)
      C4:UpdateProperty("Last Update Check", os.date("%Y-%m-%d %H:%M:%S %Z", epoch))
    end,
    announce = function(value)
      print("Schlage updates: " .. value)
    end,
    install_lock = function()
      -- Only a lock driver the project uses: Set Up Locks installs it before the first one.
      if next(C4:GetDevicesByC4iName("schlage_lock.c4z") or {}) ~= nil then
        return embedded:prepare({ "schlage_lock.c4z" })
      end
    end,
  })
  update_settings:sync()
  updater:start()
  if commands then
    commands:cancel()
    commands = nil
  end
  if poller then
    poller:stop()
  end
  if bridge then
    bridge:destroy()
  end
  if account then
    account:destroy()
  end
  bridge = Bridge.new({
    bindings = bindings,
    schedule = schedule,
    nonce = function()
      return C4:UUID("RANDOM")
    end,
    read_time = function(id)
      return client and client.observed_epoch[id]
    end,
  })
  local transport = Transport.new(Config)
  local cognito = Cognito.new({
    config = Config,
    transport = transport,
    metric = function(name, elapsed)
      -- Fixed metric names, numeric durations only. No protocol values are logged.
      C4:UpdateProperty(name == "srp_public_ms" and "SRP Public Time (ms)" or "SRP Proof Time (ms)", tostring(elapsed))
    end,
  })
  local ok, value = pcall(Account.new, {
    config = Config,
    -- Read the controller again on driver reinitialization. The shared persist
    -- helper caches values before writing them, even when the write throws.
    store = getmetatable(persist):new(),
    cognito = cognito,
    schedule = schedule,
    on_status = status,
    on_refreshed = function(epoch)
      C4:UpdateProperty("Last Session Renewal", os.date("%Y-%m-%d %H:%M:%S %Z", epoch))
    end,
    on_ready = function()
      if poller then
        poller:start()
      end
    end,
    on_invalidate = empty_discovery,
  })
  if not ok then
    status("storage_error")
    embedded:install()
    return
  end
  account = value
  client = Client.new(account, transport, monotonic, schedule)
  poller = Poller.new({
    now = monotonic,
    client = client,
    schedule = schedule,
    on_result = function(devices, err)
      report_discovery(devices, err, false)
      C4:UpdateProperty(
        "Polling Status",
        devices and "Read succeeded" or ("Read failed: " .. redact.category(err and err.category))
      )
      if devices and account.session then
        local scope = bytes.to_hex(crypto.sha256.sha256(Config.pool_id .. "\0" .. account.session.username))
        bridge:ingest(scope, devices)
        check_batteries()
        if commands then
          commands:sync()
        end
      end
    end,
    on_stale = function()
      bridge:stale()
      if commands then
        commands:sync()
      end
      C4:UpdateProperty("Polling Status", "Stale: locks offline")
      if battery_alert then
        battery_alert:update({ online = false }, {})
      end
      if battery_push then
        battery_push:cancel()
      end
    end,
  })
  client.can_request = function()
    return poller:can_request(), math.max(0, poller.blocked_until - monotonic())
  end
  client.on_management_rate_limit = function(err)
    poller:cooldown(err)
  end
  commands = Commands.new({
    now = monotonic,
    account = account,
    client = client,
    transport = transport,
    registry = bridge.registry,
    poller = poller,
    schedule = schedule,
    on_outcome = function(id, outcome, intent)
      bridge:outcome(id, outcome, intent)
    end,
    on_trace = function(sequence, action, phase, elapsed, detail)
      log:info("Schlage command %d %s: %s at %d ms %s", sequence, action, phase, elapsed, detail)
    end,
  })
  keypad = Keypad.new(account, transport, schedule, function()
    return poller:can_request()
  end, function(failure)
    poller:cooldown(failure)
  end, keypad_fences, monotonic)
  bridge.on_keypad_change = function(device, change, current, callback)
    if updater and updater.active then
      return callback(nil, { category = "update_in_progress" })
    end
    return keypad:change(device, change, current, callback)
  end
  bridge.on_management_read = function(id, kind, callback)
    if kind == "history" then
      return client:lock_history(id, callback)
    end
    return client:lock_users(id, kind == "users", callback, function(record)
      return keypad:revision(id, record)
    end)
  end
  bridge.on_command = function(id, action)
    commands:request(id, action)
  end
  bridge.on_unbind = function(id)
    commands:cancel_device(id)
  end
  client.on_device = function(device)
    bridge:update(device)
  end
  poller:set_interval(Properties["Polling Interval (seconds)"])
  bridge:reset_children()
  C4:UpdateProperty("Driver Version", C4:GetDriverConfigInfo("version"))
  -- Plaintext Composer values left by an interrupted entry are moved into
  -- protected persistence before being cleared, without generic handler logging.
  local credentials_changed = save_pending_credentials()
  if credentials_changed and account:has_credentials() then
    ExecuteCommand("Sign_In")
  elseif credentials_changed ~= nil then
    account:start()
  end
  -- Updates the Schlage Lock driver the project uses to the one this package embeds. Set Up Locks installs it before
  -- adding the first lock.
  embedded:install()
end

function OnPropertyChanged(property)
  Transport.quiet()
  if
    property == "Low Battery Push Notifications"
    or property == "Battery Alert Time"
    or property == "Battery Alert Threshold (%)"
  then
    configure_battery_alert()
    check_batteries()
    return
  end
  if update_settings and update_settings:changed(property) then
    if updater then
      updater:configure()
    end
    return
  end
  if property == "Polling Interval (seconds)" and poller then
    poller:set_interval(Properties[property])
    C4:UpdateProperty(property, tostring(poller.interval))
    return
  end
  if property == "Log Level" or property == "Log Mode" then
    if account then
      configure_logging()
    end
    return
  end
  local field = property == "Schlage Email" and "username" or property == "Schlage Password" and "password"
  if field and save_credential(property, field) and account:has_credentials() then
    ExecuteCommand("Sign_In")
  end
end

function ExecuteCommand(command, params)
  Transport.quiet()
  if command == "LUA_ACTION" then
    command = params and params.ACTION
  end
  if command == "SCHLAGE_KEYPAD_CHANGE" then
    local child = params and tonumber(params.CHILD)
    local subscription = bridge and child and bridge.children[child]
    if subscription and params.KIND == "keypad" then
      bridge:request(subscription.binding, "MANAGEMENT_READ", params)
    end
    return
  end
  if update_settings and update_settings:execute(command, params) then
    if command == "SET_UPDATE_SETTING" and updater then
      updater:configure()
    end
    return
  end
  if command == "Check_for_Updates" and updater then
    updater:check(true)
    return
  end
  if command == "Test_Battery_Alert" and battery_alert then
    battery_alert:check(true)
    return
  end
  if command == "Diagnostics_Snapshot" then
    local active, queued, count = 0, 0, 0
    for _, slot in pairs(commands and commands.slots or {}) do
      active = active + (slot.active and 1 or 0)
      queued = queued + (slot.queue and 1 or 0)
    end
    for _ in pairs(bridge and bridge.registry.devices or {}) do
      count = count + 1
    end
    print(Diagnostics.render({
      role = "account",
      version = C4:GetDriverConfigInfo("version"),
      os_version = (C4:GetVersionInfo() or {}).version,
      signed_in = account and account.session ~= nil or false,
      lock_count = count,
      active_commands = active,
      queued_commands = queued,
      polling_interval = poller and poller.interval,
      polling_fresh = poller and poller:fresh() or false,
      srp_public_ms = Properties["SRP Public Time (ms)"],
      srp_proof_ms = Properties["SRP Proof Time (ms)"],
      automatic_updates = update_settings and update_settings:get("Automatic Updates"),
      update_channel = update_settings and update_settings:get("Update Channel"),
      log_mode = Properties["Log Mode"],
      log_level = log:getLogLevel(),
    }))
    return
  end
  if bridge and bridge:execute(command, params) then
    return
  end
  if not account then
    return
  end
  local ok = pcall(function()
    if command == "Sign_In" then
      if save_pending_credentials() ~= nil then
        account:sign_in()
      end
    elseif command == "Sign_Out" then
      account:sign_out()
    elseif command == "Discover_Locks" then
      discover(true)
    elseif command == "Renew_Session" then
      print("Schlage session renewal requested.")
      local modes = { Off = true, Print = true, Log = true, ["Print and Log"] = true }
      local mode = Properties["Log Mode"]
      print(
        string.format(
          "Schlage logging: mode=%s; level=%s; print=%s; log=%s",
          modes[mode] and mode or "Unknown",
          log.LevelToName[log:getLogLevel()] or "Unknown",
          tostring(log:isPrintEnabled()),
          tostring(log:isC4LogEnabled())
        )
      )
      account:ensure(function(_, err)
        if err then
          print("Schlage session renewal failed: " .. redact.category(err.category))
        else
          print("Schlage session renewal succeeded.")
        end
      end, true)
    elseif command == "Check_Crypto" then
      local ready, reason = SRP.ready()
      C4:UpdateProperty("Crypto Status", ready and "Native acceleration and secure randomness available" or reason)
    end
  end)
  if not ok then
    status("unknown_error")
  end
end

function OnDriverDestroyed()
  presentation_ready = false
  setup:invalidate()
  if battery_push then
    battery_push:stop()
  end
  battery_push = nil
  if battery_alert then
    battery_alert:stop()
  end
  battery_alert = nil
  if updater then
    updater:stop()
  end
  updater, update_settings = nil, nil
  if commands then
    commands:cancel()
    commands = nil
  end
  if poller then
    poller:stop()
  end
  if keypad then
    keypad:destroy()
    keypad = nil
  end
  if bridge then
    bridge:destroy()
  end
  if account then
    account:destroy()
  end
  if client then
    client:cancel()
  end
  if log_timer then
    log_timer:Cancel()
    log_timer = nil
  end
  account, client = nil, nil
  poller, bridge = nil, nil
  Transport.quiet()
end

function ReceivedFromProxy(binding, command, params)
  if bridge then
    bridge:request(binding, command, params)
  end
end

function OnBindingChanged(binding, _, bound)
  if bridge and not bound then
    bridge.catalog:publish()
    local _, id = bridge.registry:device_for_binding(binding)
    if commands then
      commands:cancel_device(id)
    end
    for child, subscription in pairs(bridge.children) do
      if subscription.binding == binding and not bridge:is_bound(binding, child) then
        bridge:drop_child(child)
      end
    end
  end
end
