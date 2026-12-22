require("c4_shim")
local T = require("testlib")
local F = require("c4_fixtures")
local LOCK_PACKAGE = "schlage_lock.c4z"
local properties, requests, lines = {}, {}, {}
local battery_events = {}
local in_init, early_updates, registrations = false, {}, {}
local function record_update(api, name)
  if in_init then
    early_updates[#early_updates + 1] = api .. ":" .. name
  end
end
local native_add_variable, native_set_variable = C4.AddVariable, C4.SetVariable
local native_property_list = C4.UpdatePropertyList
function C4:AddVariable(name, ...)
  registrations[#registrations + 1] = { name = name, in_init = in_init }
  return native_add_variable(self, name, ...)
end
function C4:SetVariable(name, ...)
  record_update("SetVariable", name)
  return native_set_variable(self, name, ...)
end
function C4:UpdatePropertyList(name, ...)
  record_update("UpdatePropertyList", name)
  return native_property_list(self, name, ...)
end
function C4:FireEventByID(id)
  local event = require("lib.events"):getEvents().schlage_account.daily_low_battery
  if id == event.eventId then
    battery_events[#battery_events + 1] = Variables.BATTERY_ALERT_MESSAGE
  end
end
Properties =
  { ["Log Level"] = "6 - Ultra", ["Log Mode"] = "Print and Log", ["Schlage Email"] = "", ["Schlage Password"] = "" }
function C4:UpdateProperty(name, value)
  record_update("UpdateProperty", name)
  Properties[name] = value
  properties[name] = value
end
function C4:GetTime()
  return 1000
end
function C4:GetTickCount()
  return 1000
end
function C4:GetDevicesByC4iName()
  return {}
end
function C4:RoomGetId()
  return 1
end
function C4:DebugLog(line)
  lines[#lines + 1] = tostring(line)
end
local tokens = {
  "SENTINEL-email@example.invalid",
  "SENTINEL-password",
  "SENTINEL-access",
  "SENTINEL-id",
  "SENTINEL-refresh",
  "SENTINEL-CAT",
  "SENTINEL-SAT",
  "SENTINEL-PIN",
  "SENTINEL-SRP-private",
  "SENTINEL-web-identity",
  "006617",
}
local JSON = require("JSON")
local f = assert(io.open("test/fixtures/schlage/cognito-vectors.json"))
local vectors = JSON:decode(f:read("*a"))
f:close()
local function enter(name, value)
  Properties[name] = value
  OnPropertyChanged(name)
end
-- lib.embedded as the build writes it for this package, which embeds the lock driver.
function C4:GetDriverFileName()
  return "schlage_account.c4z"
end
package.loaded["lib.embedded"] = F.builtEmbedded('["schlage_account.c4z"] = { "' .. LOCK_PACKAGE .. '" },')
local ok, err, output = T.capture(function()
  dofile("drivers/schlage_account/driver.lua")
  in_init = true
  OnDriverInit("DIT_ADDING")
  in_init = false
  T.eq("fresh Init publishes no properties, lists, or variable values", early_updates, {})
  T.eq("alert variable is registered during Init", registrations[1], { name = "BATTERY_ALERT_MESSAGE", in_init = true })
  ShimFiles("C4Z/c4z")[LOCK_PACKAGE] = "embedded lock package"
  local install = F.captureTcpClient()
  OnDriverLateInit("DIT_ADDING")
  T.eq(
    "startup leaves the lock archive to Set Up Locks while no lock uses it",
    ShimFiles("C4Z_ROOT")[LOCK_PACKAGE],
    nil
  )
  T.eq("startup asks Director for nothing while no lock uses it", #install.writes, 0)
  install.restore()
  local battery_event_id = require("lib.events"):getEvents().schlage_account.daily_low_battery.eventId
  T.eq(
    "driver installs strict Ultra redaction",
    require("lib.redact").forLog({ pin = "PRIVATE_PIN" }).pin,
    "***REDACTED***"
  )

  local function quiet(label)
    T.falsy(label, DEBUGPRINT or DEBUG_URL or DEBUG_RFN or DEBUG_WEBSOCKET or DEBUG_TIMER)
  end
  quiet("Ultra startup never enables raw protocol or callback dumps")
  for _, mode in ipairs({ "Off", "Print", "Log", "Print and Log" }) do
    enter("Log Mode", mode)
    enter("Log Level", "3 - Info")
    enter("Log Level", "6 - Ultra")
    quiet("Ultra setting changes keep raw dumps off: " .. mode)
  end
  T.eq("structured Ultra logging remains available", require("lib.logging"):getLogLevel(), 6)
  -- Install at the shared URL boundary: no real account or network is used.
  urlDo = function(method, url, data, headers, callback, _, options)
    local request =
      { method = method, url = url, data = data, headers = headers, callback = callback, options = options }
    requests[#requests + 1] = request
    return {
      Cancel = function()
        request.cancelled = true
      end,
    }
  end
  T.eq("no saved credentials initially", properties["Credentials"], "Not configured")
  enter("Schlage Email", tokens[1])
  T.eq("email entry acknowledged", properties["Credentials"], "Email saved; enter password")
  T.eq("a partial credential does not start sign-in", #requests, 0)
  enter("Schlage Password", tokens[2])
  T.eq("saved indicator uses masked account", properties["Credentials"], "Saved for S***@example.invalid")
  T.excludes("indicator omits full email", properties["Credentials"], tokens[1])
  T.eq("email property cleared", properties["Schlage Email"], "")
  T.eq("password property cleared", properties["Schlage Password"], "")
  T.excludes(
    "plain persistence does not contain credentials",
    C4:PersistGetValue("SchlageCredentials", false),
    tokens[2]
  )
  T.eq("saving both credentials starts sign-in", properties["Driver Status"], "signing_in")
  T.eq("one automatic sign-in request", #requests, 1)
  enter("Schlage Password", tokens[2])
  ExecuteCommand("LUA_ACTION", { ACTION = "Sign_In" })
  T.eq("a repeated property callback and manual action share the sign-in", #requests, 1)
  requests[1].callback(
    nil,
    200,
    {},
    { ChallengeName = "PASSWORD_VERIFIER", ChallengeParameters = vectors.vectors[1].challenge }
  )
  T.eq("proof request", #requests, 2)
  requests[2].callback(nil, 200, {}, {
    AuthenticationResult = {
      AccessToken = tokens[3],
      IdToken = tokens[4],
      RefreshToken = tokens[5],
      ExpiresIn = 3600,
    },
  })
  T.eq("automatic read-only discovery after sign-in", requests[3].method, "GET")
  T.eq("login does not masquerade as token renewal", properties["Last Session Renewal"], "Not yet observed")
  requests[3].callback(
    nil,
    200,
    {},
    JSON:newArray({
      {
        deviceId = "synthetic-1",
        devicetypeId = "be499wifi",
        connected = true,
        CAT = tokens[6],
        SAT = tokens[7],
        attributes = {
          PIN = tokens[8],
        },
      },
    })
  )
  T.eq("automatic discovery keeps the property compact", properties["Discovered Locks"], "1 lock found")
  local found_binding = false
  for _, namespace in pairs(require("lib.bindings"):getBindings()) do
    if namespace["synthetic-1"] then
      found_binding = true
    end
  end
  T.truthy("automatic discovery creates a stable connection", found_binding)
  local setup_reply
  local real_send_to_ui = C4.SendDataToUI
  function C4:SendDataToUI(command, params)
    T.eq("setup result uses the template UI transport", command, "SCHLAGE_SETUP_RESULT")
    setup_reply = JSON:decode(params.json)
  end
  local result = UIRequest("SCHLAGE_SETUP", {
    DATA = C4:Base64Encode(JSON:encode({ request = "setup-tab", action = "list" })),
  })
  C4.SendDataToUI = real_send_to_ui
  T.contains("setup is registered in the stock UIRequest handler", result, "success")
  T.eq("the setup reply echoes the request", setup_reply.request, "setup-tab")
  T.eq("the signed-in account lists its one discovered lock", #setup_reply.locks, 1)
  T.eq("opening the setup tab never adds a device", ShimPendingAdds(), 0)

  T.section("Actual account entry point confirms a private keypad change")
  local registry = require("schlage.registry")
  local binding
  for _, namespace in pairs(require("lib.bindings"):getBindings()) do
    if namespace["synthetic-1"] then
      binding = namespace["synthetic-1"].bindingId
    end
  end
  local child = 401
  local original_devices, original_send = C4.GetDevicesByC4iName, C4.SendToDevice
  function C4:GetDevicesByC4iName(filename)
    return filename == registry.DRIVER and { [child] = "Fixture lock" } or {}
  end
  local results = {}
  function C4:SendToDevice(device, command, params, _, log_command)
    if command == "SCHLAGE_MANAGEMENT_RESULT" then
      results[#results + 1] = { device = device, log_command = log_command, data = JSON:decode(params.JSON) }
    end
  end
  C4:Bind(C4:GetDeviceID(), binding, child, registry.INPUT, registry.CLASS)
  local http = F.captureHttpTransfers()
  local function cloud()
    return http.requests[#http.requests]
  end
  local nonce = "native-keypad-fixture"
  ReceivedFromProxy(binding, "REFRESH_STATE", { CHILD = tostring(child), NONCE = nonce })
  local function mutation(request)
    ExecuteCommand("SCHLAGE_KEYPAD_CHANGE", {
      CHILD = tostring(child),
      NONCE = nonce,
      KIND = "keypad",
      REQUEST = request,
      JSON = JSON:encode({ action = "add", name = "Guest", pin = "006617" }),
    })
  end

  local github = require("lib.github-updater")
  local original_update = github.updateAll
  local update_calls = 0
  local update = require("deferred").new()
  function github:updateAll()
    update_calls = update_calls + 1
    return update
  end
  mutation("add")
  T.eq("the keypad request uses a private code-list GET", cloud().method, "GET")
  cloud().reply(nil, 200, {}, "[]")
  T.eq("the account dispatches the keypad command", cloud().method, "POST")
  T.eq("the command preserves leading zeros as a width", JSON:decode(cloud().body).data.accessCodeLength, 6)
  ExecuteCommand("Check_for_Updates")
  T.eq("an in-flight keypad write prevents an update", update_calls, 0)
  cloud().reply(nil, 200, {}, '{"accesscodeId":"created"}')
  T.eq("cloud acknowledgement has not reached the companion yet", #results, 0)
  local record = JSON:decode(http.requests[2].body).data
  record.accesscodeId = "created"
  cloud().reply(nil, 200, {}, JSON:newArray({ record }))
  T.eq("confirmed result reaches only the bound companion", results[1].device, child)
  T.eq("mutation confirmation disables Director command logging", results[1].log_command, false)
  T.eq("only confirmed readback includes the expected PIN", results[1].data.rows[1].pin, "006617")

  ExecuteCommand("Check_for_Updates")
  T.eq("update can start after keypad confirmation", update_calls, 1)
  local before_busy = #http.requests
  mutation("update-running")
  T.eq("an active update blocks a new cloud write", #http.requests, before_busy)
  T.eq("the user sees the update reason", results[2].data.error, "update_in_progress")
  update:resolve({})
  github.updateAll = original_update

  ReceivedFromProxy(binding, "MANAGEMENT_READ", {
    CHILD = tostring(child),
    NONCE = nonce,
    KIND = "users_probe",
    REQUEST = "probe",
  })
  cloud().reply(nil, 200, {}, JSON:newArray({ record }))
  T.eq("background probe excludes a real-shaped PIN", results[3].data.rows[1].pin, nil)
  http.restore()
  C4:Unbind(child, registry.INPUT)
  OnBindingChanged(binding, nil, false)
  C4.GetDevicesByC4iName, C4.SendToDevice = original_devices, original_send

  ExecuteCommand("Discover_Locks")
  local old_discovery = requests[#requests]
  local prior_discovery = properties["Discovered Locks"]
  in_init = true
  OnDriverInit("DIT_UPDATING")
  in_init = false
  T.eq("live reinitialization publishes no early updates, including cleanup callbacks", early_updates, {})
  T.truthy("live reinitialization cancels the pending discovery transfer", old_discovery.cancelled)
  T.eq(
    "Init does not replace the last published discovery presentation",
    properties["Discovered Locks"],
    prior_discovery
  )
  local count_after_init = #requests
  old_discovery.callback(nil, 200, {}, JSON:newArray({ { deviceId = "obsolete", devicetypeId = "be499wifi" } }))
  T.eq("old discovery cannot publish between Init and LateInit", properties["Discovered Locks"], prior_discovery)
  T.eq("old discovery cannot restart requests", #requests, count_after_init)
  ShimFiles("C4Z/c4z")[LOCK_PACKAGE] = "upgraded embedded lock package"
  ShimFiles("C4Z_ROOT/schlage_lock")["driver.xml"] = "<devicedata><version>0</version></devicedata>"
  local getDevices = C4.GetDevicesByC4iName
  function C4:GetDevicesByC4iName(name)
    return name == LOCK_PACKAGE and { [201] = "Existing lock" } or getDevices(self, name)
  end
  install = F.captureTcpClient()
  ShimPersistLand()
  OnDriverLateInit("DIT_UPDATING")
  install.restore()
  C4.GetDevicesByC4iName = getDevices
  T.eq(
    "startup installs the newer companion archive",
    ShimFiles("C4Z_ROOT")[LOCK_PACKAGE],
    "upgraded embedded lock package"
  )
  T.eq("the installer requests exactly one companion update", #install.writes, 1)
  T.contains("Director is told to update the existing companion", install.writes[1], LOCK_PACKAGE)
  T.eq(
    "the battery event keeps its programmed ID across an upgrade",
    ShimEvents()[battery_event_id].name,
    "Daily Low Battery Alert"
  )
  T.eq(
    "LateInit initializes discovery while session refresh is pending",
    properties["Discovered Locks"],
    "Not retrieved"
  )
  T.eq(
    "LateInit initializes polling before starting authentication",
    properties["Polling Status"],
    "Waiting for sign in"
  )
  T.eq("saved session automatically starts refresh in LateInit", #requests, count_after_init + 1)
  T.eq("saved session refresh uses Cognito", requests[#requests].method, "POST")
  requests[#requests].callback(nil, 200, {}, {
    AuthenticationResult = { AccessToken = tokens[3], IdToken = tokens[4], ExpiresIn = 3600 },
  })
  T.eq("restored session starts discovery without credential entry", requests[#requests].method, "GET")
  requests[#requests].callback(
    nil,
    200,
    {},
    JSON:newArray({
      { deviceId = "synthetic-1", devicetypeId = "be499wifi", connected = true, attributes = { lockState = 1 } },
      { deviceId = "synthetic-2", devicetypeId = "be499wifi", connected = true, attributes = { lockState = 0 } },
    })
  )
  T.eq("post-update discovery properties publish in LateInit", properties["Discovered Locks"], "2 locks found")
  T.eq("post-update polling presentation is current", properties["Polling Status"], "Read succeeded")
  T.eq("post-update account remains signed in", properties["Driver Status"], "signed_in")
  T.eq("account restarts with saved credentials", properties["Credentials"], "Saved for S***@example.invalid")
  T.eq("restoring account does not fabricate battery events", #battery_events, 0)
  Properties["Log Mode"] = "Off"
  OnPropertyChanged("Log Mode")
  for _, count in ipairs({ 0, 1, 6 }) do
    local devices = JSON:newArray({})
    for i = 1, count do
      devices[i] = {
        deviceId = "synthetic-" .. i,
        name = "Test lock " .. i,
        devicetypeId = "be499wifi",
        modelName = "BE499WB",
        CAT = tokens[6],
        SAT = tokens[7],
        attributes = { PIN = tokens[8], token = tokens[3] },
      }
    end
    local printed, failure, listing = T.capture(function()
      ExecuteCommand("LUA_ACTION", { ACTION = "Discover_Locks" })
      requests[#requests].callback(nil, 200, {}, devices)
    end)
    T.truthy("manual discovery succeeds with Log Mode Off", printed, failure)
    T.eq(
      "count stays compact",
      properties["Discovered Locks"],
      count .. (count == 1 and " lock found" or " locks found")
    )
    T.contains("Lua output has count", listing, "Schlage discovery: " .. properties["Discovered Locks"])
    for i = 1, count do
      T.contains(
        "each lock has its own Lua row",
        listing,
        i .. ". Test lock " .. i .. " | type=be499wifi | model=BE499WB"
      )
    end
    for _, secret in ipairs(tokens) do
      T.excludes("listing contains no secret", listing, secret)
    end
    T.excludes("listing omits cloud identifiers", listing, "synthetic-")
  end
  T.eq("normal or missing battery data creates no daily events", #battery_events, 0)
  enter("Battery Alert Time", "00:00")
  local function battery_snapshot()
    ExecuteCommand("Discover_Locks")
    requests[#requests].callback(
      nil,
      200,
      {},
      JSON:newArray({
        {
          deviceId = "low-a",
          name = "Patio",
          devicetypeId = "be499wifi",
          connected = true,
          attributes = { lockState = 1, batteryLevel = 20, batteryLowState = 0 },
        },
        {
          deviceId = "low-b",
          name = "Garage",
          devicetypeId = "be499wifi",
          connected = true,
          attributes = { lockState = 0, batteryLevel = 80, batteryLowState = 1 },
        },
        {
          deviceId = "offline",
          name = "Offline",
          devicetypeId = "be499wifi",
          connected = false,
          attributes = { batteryLevel = 1, batteryLowState = 1 },
        },
        {
          deviceId = "unsupported",
          name = "Unsupported",
          devicetypeId = "future-lock",
          connected = true,
          attributes = { batteryLevel = 1, batteryLowState = 1 },
        },
      })
    )
  end
  battery_snapshot()
  T.eq("account emits events for all qualifying locks without companions", #battery_events, 2)
  local emitted = table.concat(battery_events, " ")
  T.contains("daily message names first lock", emitted, "Patio (20%)")
  T.contains("daily message names second lock", emitted, "Garage (80%)")
  T.excludes("no daily message for offline lock", emitted, "Offline")
  T.excludes("no daily message for unsupported lock", emitted, "Unsupported")
  battery_snapshot()
  T.eq("repeat discovery cannot duplicate daily account events", #battery_events, 2)
  ExecuteCommand("Test_Battery_Alert")
  T.eq("account test action emits a separate event", #battery_events, 3)
  T.contains("account test message explicitly labeled", battery_events[3], "TEST:")
  battery_snapshot()
  T.eq("test does not reset the daily allowance", #battery_events, 3)
  Properties["Log Mode"] = "Print and Log"
  OnPropertyChanged("Log Mode")
  local redact = require("schlage.redact")
  local log = require("lib.logging")
  log:trace(
    "Sanitized diagnostic: %s",
    redact.value({
      CAT = tokens[6],
      SAT = tokens[7],
      nested = { a = tokens[9], PIN = tokens[8] },
      body = JSON:encode({ token = tokens[3] }),
      [tokens[10]] = "value",
    })
  )
  T.falsy("ultra never enables raw URL traces", DEBUG_URL)
  T.falsy("ultra never enables handler traces", DEBUGPRINT)
  Properties["Log Mode"] = "Off"
  OnPropertyChanged("Log Mode")
  local renewal_started = os.time()
  local renewed, renewal_error, renewal_output = T.capture(function()
    ExecuteCommand("LUA_ACTION", { ACTION = "Renew_Session" })
    requests[#requests].callback(nil, 200, {}, {
      AuthenticationResult = { AccessToken = tokens[3], IdToken = tokens[4], ExpiresIn = 3600 },
    })
  end)
  local renewal_finished = os.time()
  T.truthy("renewal runs with logging off", renewed, renewal_error)
  T.contains("renewal start always visible", renewal_output, "Schlage session renewal requested.")
  T.contains("renewal completion always visible", renewal_output, "Schlage session renewal succeeded.")
  T.contains(
    "actual logging configuration visible",
    renewal_output,
    "mode=Off; level=6 - Ultra; print=false; log=false"
  )
  for _, secret in ipairs(tokens) do
    T.excludes("renewal action prints no secret", renewal_output, secret)
  end
  Properties["Log Mode"] = "Print and Log"
  OnPropertyChanged("Log Mode")
  local renewal_times = {}
  for epoch = renewal_started, renewal_finished do
    renewal_times[os.date("%Y-%m-%d %H:%M:%S %Z", epoch)] = true
  end
  T.truthy(
    "successful renewal leaves a visible controller-local timestamp",
    renewal_times[properties["Last Session Renewal"]]
  )
  T.eq("renewed session returns to signed in", properties["Driver Status"], "signed_in")
  requests[#requests].callback(nil, 200, {}, JSON:newArray({}))
  local before_renewal = #requests
  ExecuteCommand("LUA_ACTION", { ACTION = "Renew_Session" })
  requests[#requests].callback(
    nil,
    400,
    {},
    JSON:encode({ __type = "NotAuthorizedException", message = table.concat(tokens, " ") })
  )
  T.eq("a revoked refresh signs in with the saved credentials", properties["Driver Status"], "signing_in")
  T.eq("one sign-in request", #requests, before_renewal + 2)
  requests[#requests].callback(
    nil,
    400,
    {},
    JSON:encode({ __type = "NotAuthorizedException", message = table.concat(tokens, " ") })
  )
  T.eq("a refused sign-in requires installer action", properties["Driver Status"], "sign_in_required")
  T.eq("and tries nothing more", #requests, before_renewal + 2)
  ExecuteCommand("LUA_ACTION", { ACTION = "Sign_Out" })
  T.eq("sign-out status", properties["Driver Status"], "signed_out")
  T.eq("sign-out clears credential indicator", properties["Credentials"], "Not configured")
  T.eq("sign-out clears previous account renewal result", properties["Last Session Renewal"], "Not yet observed")
  T.eq("sign-out deletes stored token", C4:PersistGetValue("SchlageSession", true), nil)
  T.eq("sign-out deletes stored credentials", C4:PersistGetValue("SchlageCredentials", true), nil)
  local before_reverse_entry = #requests
  enter("Schlage Password", tokens[2])
  T.eq("password-first entry waits for the email", #requests, before_reverse_entry)
  T.eq("password-first entry acknowledges the missing email", properties["Credentials"], "Password saved; enter email")
  enter("Schlage Email", tokens[1])
  T.eq("entering the email second starts sign-in", #requests, before_reverse_entry + 1)
  T.eq("reverse entry is acknowledged", properties["Driver Status"], "signing_in")
  ExecuteCommand("LUA_ACTION", { ACTION = "Sign_Out" })

  local before_failed_save = #requests
  enter("Schlage Email", tokens[1])
  local native_persist_set = C4.PersistSetValue
  function C4:PersistSetValue(key, value, encrypted)
    if key == "SchlageCredentials" then
      error("synthetic controller write failure")
    end
    return native_persist_set(self, key, value, encrypted)
  end
  enter("Schlage Password", tokens[2])
  C4.PersistSetValue = native_persist_set
  T.eq("failed credential write is reported", properties["Driver Status"], "storage_error")
  T.eq("failed credential entry is cleared", properties["Schlage Password"], "")
  T.eq("failed write does not start sign-in", #requests, before_failed_save)
  ShimPersistLand()
  OnDriverInit("DIT_UPDATING")
  OnDriverLateInit("DIT_UPDATING")
  T.eq("reinit reads the saved email only", properties["Credentials"], "Email saved; enter password")
  ExecuteCommand("LUA_ACTION", { ACTION = "Sign_In" })
  T.eq("reinit cannot sign in with an unsaved password", #requests, before_failed_save)

  local before_pending_entry = #requests
  Properties["Schlage Email"] = tokens[1]
  Properties["Schlage Password"] = tokens[2]
  OnDriverInit("DIT_UPDATING")
  OnDriverLateInit("DIT_UPDATING")
  T.eq("credential entry recovered at startup signs in", #requests, before_pending_entry + 1)
  T.eq("recovered sign-in remains visible", properties["Driver Status"], "signing_in")
  T.eq("recovered password clears before sign-in", properties["Schlage Password"], "")

  -- The reported bug: an update with saved credentials and no session waited for Sign In, and no lock had a state.
  ShimPersistLand()
  local before_update = #requests
  OnDriverInit("DIT_UPDATING")
  ShimPersistLand()
  OnDriverLateInit("DIT_UPDATING")
  T.eq("an update with saved credentials and no session signs in", #requests, before_update + 1)
  T.eq("without Sign In", properties["Driver Status"], "signing_in")
  requests[#requests].callback(
    nil,
    400,
    {},
    JSON:encode({ __type = "NotAuthorizedException", message = "synthetic refusal" })
  )
  T.eq("a refused sign-in asks for Sign In", properties["Driver Status"], "sign_in_required")
  ShimPersistLand()
  local before_refused_update = #requests
  OnDriverInit("DIT_UPDATING")
  ShimPersistLand()
  OnDriverLateInit("DIT_UPDATING")
  T.eq("an update after a refusal sends no sign-in", #requests, before_refused_update)
  T.eq("and still asks for Sign In", properties["Driver Status"], "sign_in_required")

  -- The lock driver is updated even when the account cannot start, and again by a check that finds it current.
  local embedded, installed, prepared = require("lib.embedded"), 0, {}
  local original_install, original_prepare = embedded.install, embedded.prepare
  local github, Account = require("lib.github-updater"), require("schlage.account")
  local original_updates, original_account = github.updateAll, Account.new
  local listed = C4.GetDevicesByC4iName
  function embedded:install()
    installed = installed + 1
  end
  function embedded:prepare(files)
    prepared[#prepared + 1] = files
    return require("deferred").new():resolve({})
  end
  function github:updateAll()
    return require("deferred").new():resolve({})
  end
  ExecuteCommand("Check_for_Updates")
  T.eq("a check installs no lock driver the project does not use", prepared, {})
  function C4:GetDevicesByC4iName(name)
    return name == LOCK_PACKAGE and { [201] = "Existing lock" } or listed(self, name)
  end
  ExecuteCommand("Check_for_Updates")
  T.eq("and tries the one it uses", prepared, { { LOCK_PACKAGE } })
  C4.GetDevicesByC4iName = listed
  Account.new = function()
    error("synthetic storage failure")
  end
  OnDriverInit("DIT_UPDATING")
  OnDriverLateInit("DIT_UPDATING")
  T.eq("the account reports its storage", properties["Driver Status"], "storage_error")
  T.eq("and still updates the lock driver", installed, 1)
  Account.new, github.updateAll = original_account, original_updates
  embedded.install, embedded.prepare = original_install, original_prepare
  OnDriverInit("DIT_UPDATING")
  OnDriverLateInit("DIT_UPDATING")
  ExecuteCommand("LUA_ACTION", { ACTION = "Sign_In" })
  T.eq("the installer's Sign In tries the saved credentials", #requests, before_refused_update + 1)
  OnDriverDestroyed()
end)
T.truthy("driver lifecycle runs", ok, err)
T.contains("renewal failure category visible", output, "Schlage session renewal failed: sign_in_required")
local all = output .. table.concat(lines, "\n")
T.excludes("driver response callbacks run without swallowed errors", all, "Schlage response handling failed")
for _, secret in ipairs(tokens) do
  T.excludes("no sentinel in print or C4 log", all, secret)
end
T.finish()
