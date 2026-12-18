require("c4_shim")
local T = require("testlib")
local Account = require("schlage.account")
local cfg = { pool_id = "synthetic-pool", client_id = "synthetic-client" }
local time, pending, timers, durable, writes = 100, {}, {}, {}, {}
local store = {
  get = function(_, key, default, encrypted)
    T.truthy("encrypted read " .. key, encrypted)
    return durable[key] or default
  end,
  set = function(_, key, value, encrypted)
    T.truthy("encrypted write " .. key, encrypted)
    local copy = {}
    for k, v in pairs(value) do
      copy[k] = v
    end
    durable[key] = copy
    writes[#writes + 1] = key
  end,
  delete = function(_, key)
    durable[key] = nil
  end,
}
local function call(mode, input, callback)
  local p = { mode = mode, input = input, callback = callback }
  pending[#pending + 1] = p
  return {
    cancel = function()
      p.cancelled = true
    end,
  }
end
local cognito = {
  login = function(_, username, password, callback)
    return call("login", { username = username, password = password }, callback)
  end,
  refresh = function(_, session, callback)
    return call("refresh", session, callback)
  end,
}
local function options()
  return {
    config = cfg,
    store = store,
    cognito = cognito,
    now = function()
      return time
    end,
    jitter = function()
      return 0.5
    end,
    schedule = function(seconds, fn)
      local t = { seconds = seconds, fn = fn }
      timers[#timers + 1] = t
      return {
        cancel = function()
          t.cancelled = true
        end,
      }
    end,
  }
end
local function session()
  return {
    username = "canonical",
    access_token = "synthetic-access",
    id_token = "synthetic-id",
    refresh_token = "synthetic-refresh",
    expires_at = time + 3600,
  }
end
T.section("Credential entry invalidates old sessions; clearing is not sign-out")
local a = Account.new(options())
a:start()
a:enter("username", "first@example.invalid")
a:enter("password", "synthetic-password")
a:enter("password", "")
T.eq("clearing retains encrypted password", durable.SchlageCredentials.password, "synthetic-password")
local completions = 0
local function done(value)
  if value then
    completions = completions + 1
  end
end
a:sign_in(done)
a:ensure(done)
a:sign_in(done)
T.eq("single concurrent login", #pending, 1)
pending[1].callback(session())
T.eq("all waiters notified", completions, 3)
T.eq("renew ahead of expiry", timers[#timers].seconds, 3540)
T.section("Concurrent renewal and restart use refresh, not stored password")
time = time + 3550
a:ensure(done)
a:ensure(done)
T.eq("single refresh", #pending, 2)
T.eq("uses refresh", pending[2].mode, "refresh")
pending[2].callback(session())
T.eq("refresh waiters", completions, 5)
a:destroy()
T.truthy("destroy preserves encrypted restart record", durable.SchlageSession)
local b = Account.new(options())
b:start()
T.eq("restart uses refresh", pending[3].mode, "refresh")
pending[3].callback(session())
T.eq("restart signed in", b.status, "signed_in")
T.section("Backoff, revoked tokens, and explicit reauthentication")
b:ensure(done, true)
pending[4].callback(nil, { category = "transient_error" })
T.eq("transient backoff", timers[#timers].seconds, 5)
b:ensure(function(_, err)
  T.eq("request held by cooldown", err.category, "backoff")
end)
T.eq("no extra refresh in cooldown", #pending, 4)
time = time + 5
timers[#timers].fn()
pending[5].callback(nil, { category = "rate_limited", retry_after = 91 })
T.eq("Retry-After respected", timers[#timers].seconds, 91)
time = time + 91
timers[#timers].fn()
local renewed
b:ensure(function(value, err)
  renewed = value or err.category
end, true)
pending[6].callback(nil, { category = "sign_in_required" })
T.eq("a refused renewal signs in with the saved credentials", pending[7].mode, "login")
T.eq(
  "with the saved password",
  pending[7].input,
  { username = "first@example.invalid", password = "synthetic-password" }
)
T.eq("signing in", b.status, "signing_in")
T.eq("revoked stored session deleted", durable.SchlageSession, nil)
pending[7].callback(session())
T.eq("signed in again", b.status, "signed_in")
T.truthy("a request waiting on the renewal gets the new session", type(renewed) == "table")
b:ensure(done, true)
pending[8].callback(nil, { category = "sign_in_required" })
pending[9].callback(nil, { category = "sign_in_required" })
T.eq("a refused sign-in waits for the installer", b.status, "sign_in_required")
b:ensure(function(_, err)
  T.eq("no further password login", err.category, "sign_in_required")
end)
T.eq("stopped automatic auth", #pending, 9)
T.section("A restart with saved credentials and no session signs in")
-- No refusal is kept: b's is covered at the end.
durable.SchlageCredentialsRefused = nil
local c = Account.new(options())
c:start()
T.eq("signs in", pending[10].mode, "login")
pending[10].callback(nil, { category = "sign_in_required" })
T.eq("a refused sign-in at start waits for the installer", c.status, "sign_in_required")
T.eq("and tries nothing more", #pending, 10)
T.section("A transient error in the sign-in after a refused renewal backs off and signs in again")
c:enter("password", "changed-synthetic")
c:sign_in(done)
pending[11].callback(session())
local carried
c:ensure(function(value, err)
  carried = value and "session" or err.category
end, true)
pending[12].callback(nil, { category = "sign_in_required" })
pending[13].callback(nil, { category = "transient_error" })
T.eq("waits to retry", c.status, "retry_wait")
T.eq("the waiting request hears the error", carried, "transient_error")
time = time + timers[#timers].seconds
timers[#timers].fn()
T.eq("retries the sign-in, not the renewal", pending[14].mode, "login")
pending[14].callback(session())
T.eq("signed in", c.status, "signed_in")
T.section("An email entered during the sign-in after a refused renewal cancels it")
c:ensure(done, true)
pending[15].callback(nil, { category = "sign_in_required" })
local fallback = pending[16]
c:enter("username", "other@example.invalid")
T.truthy("the sign-in is cancelled", fallback.cancelled)
fallback.callback(session())
T.eq("its late answer is ignored", c.session, nil)
T.eq("and nothing more is tried", #pending, 16)
c:destroy()
T.section("Account replacement, late callbacks, sign-out, and destruction")
b:sign_in(done)
local old = pending[17]
b:enter("username", "second@example.invalid")
T.truthy("old request cancelled", old.cancelled)
T.eq("changing identity clears old password", durable.SchlageCredentials.password, nil)
old.callback(session())
T.eq("late auth cannot resurrect session", b.session, nil)
b:enter("password", "new-synthetic-password")
b:sign_in(done)
local late = pending[18]
b:sign_out()
late.callback(session())
T.eq("sign-out clears tokens", durable.SchlageSession, nil)
T.eq("sign-out clears credentials", durable.SchlageCredentials, nil)
T.eq("sign-out status", b.status, "signed_out")
b:enter("username", "third@example.invalid")
b:enter("password", "third-synthetic")
b:sign_in(done)
local destroyed = pending[19]
b:destroy()
destroyed.callback(session())
T.eq("destroyed callback cannot revive session", b.session, nil)
T.eq("destroyed credentials released", next(b.credentials), nil)
T.section("A credential that cannot be saved cannot be used for sign-in")
local failing = options()
local fail_session_delete = false
failing.store = {
  get = store.get,
  set = function(self, key, value, encrypted)
    if value.password then
      error("synthetic persistence failure")
    end
    store.set(self, key, value, encrypted)
  end,
  delete = function(self, key)
    if fail_session_delete and key == "SchlageSession" then
      error("synthetic session cleanup failure")
    end
    store.delete(self, key)
  end,
}
local unconfigured = Account.new(failing)
unconfigured:sign_out()
unconfigured:enter("username", "failure@example.invalid")
local saved = pcall(unconfigured.enter, unconfigured, "password", "unsaved-synthetic")
T.falsy("storage failure is reported", saved)
T.falsy("unsaved password does not make credentials complete", unconfigured:has_credentials())
local before_failure = #pending
unconfigured:sign_in()
T.eq("Cognito never receives the unsaved password", #pending, before_failure)
fail_session_delete = true
saved = pcall(unconfigured.enter, unconfigured, "username", "replacement@example.invalid")
T.falsy("session cleanup failure stops the edit", saved)
T.eq(
  "persisted email matches the active email after cleanup fails",
  durable.SchlageCredentials.username,
  unconfigured.credentials.username
)
fail_session_delete = false
T.section("The refusal never interrupts a save or a sign-in, and unsaved credentials keep it")
local marker_fails = true
local guarded = options()
guarded.store = {
  get = store.get,
  set = function(self, key, value, encrypted)
    if marker_fails and key == "SchlageCredentialsRefused" then
      error("synthetic refusal write failure")
    end
    if value.password == "unsaved-again" then
      error("synthetic persistence failure")
    end
    store.set(self, key, value, encrypted)
  end,
  delete = function(self, key)
    if marker_fails and key == "SchlageCredentialsRefused" then
      error("synthetic refusal cleanup failure")
    end
    store.delete(self, key)
  end,
}
local kept = Account.new(guarded)
T.truthy(
  "a refusal that can't be cleared doesn't stop the edit",
  pcall(kept.enter, kept, "username", "kept@example.invalid")
)
T.eq("the saved email and the active one agree", durable.SchlageCredentials.username, kept.credentials.username)
kept:enter("password", "kept-synthetic")
local heard
kept:sign_in(function(_, err)
  heard = err and err.category
end)
pending[#pending].callback(nil, { category = "sign_in_required" })
T.eq("a refusal that can't be kept still ends the sign-in", kept.status, "sign_in_required")
T.eq("and its waiter hears it", heard, "sign_in_required")
local signed
kept:sign_in(function(value)
  signed = value ~= nil
end)
pending[#pending].callback(session())
T.eq("a refusal that can't be cleared still signs in", kept.status, "signed_in")
T.truthy("and its waiter hears it", signed)
T.truthy("sign-out with a refusal that can't be cleared still signs out", pcall(kept.sign_out, kept))
T.eq("signed out", kept.status, "signed_out")
kept:enter("username", "kept@example.invalid")
kept:enter("password", "kept-synthetic")
marker_fails = false
kept:sign_in(done)
pending[#pending].callback(nil, { category = "sign_in_required" })
T.truthy("the refusal is kept", durable.SchlageCredentialsRefused)
T.falsy("a password that can't be saved", pcall(kept.enter, kept, "password", "unsaved-again"))
T.truthy("keeps the refusal of the saved one", durable.SchlageCredentialsRefused)
kept:destroy()
T.section("A password Schlage refused is not tried again at a restart")
for key in pairs(durable) do
  durable[key] = nil
end
local first = Account.new(options())
first:enter("username", "refused@example.invalid")
first:enter("password", "old-synthetic")
first:sign_in(done)
pending[#pending].callback(nil, { category = "sign_in_required" })
T.truthy("the refusal is kept", durable.SchlageCredentialsRefused)
first:destroy()
local tried = #pending
local restarted = Account.new(options())
restarted:start()
T.eq("a restart sends no refused password", #pending, tried)
T.eq("and asks for Sign In", restarted.status, "sign_in_required")
restarted:sign_in(done)
T.eq("the installer's Sign In tries it", pending[#pending].mode, "login")
pending[#pending].callback(session())
T.eq("a sign-in that succeeds clears the refusal", durable.SchlageCredentialsRefused, nil)
restarted:destroy()
durable.SchlageSession = nil
durable.SchlageCredentialsRefused = { refused = true }
local reentered = Account.new(options())
reentered:enter("password", "new-synthetic")
T.eq("new credentials clear the refusal", durable.SchlageCredentialsRefused, nil)
reentered:destroy()
tried = #pending
local fresh = Account.new(options())
fresh:start()
T.eq("so a restart signs in with them", #pending, tried + 1)
T.eq("with the new password", pending[#pending].input.password, "new-synthetic")
durable.SchlageCredentialsRefused = { refused = true }
fresh:sign_out()
T.eq("sign-out clears the refusal", durable.SchlageCredentialsRefused, nil)
T.finish()
