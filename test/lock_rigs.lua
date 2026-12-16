-- schlage_lock's rig for the conformance run (test/test_lock_conformance.lua). schlage_lock's transport is the
-- Schlage Account driver on binding 5002: the rig stands in for it, answering the lock's state requests, lock
-- intents and management reads with the snapshots and results the account sends, as it sends them.

local C = require("lock_conformance")
local D = require("lock_drivers")
local F = require("c4_fixtures")
local JSON = require("JSON")
local persist = require("lib.persist")

local DRIVER = D.path(D.root(), "schlage_lock")
local ACCOUNT = 42
local INPUT = 5002
local ID, SCOPE = "rig-lock", "rig-scope"
-- How long the account takes to answer, and the lock to turn.
local ANSWER_MS, TURN_MS = 50, 400

--- @type LockRig
local rig = { name = "schlage_lock", folder = "schlage_lock", settleMs = 1000 }

--- Load the driver afresh, its lock selected, with the account's lock in `state`, and run its init.
--- @param h LockRigHarness
--- @param state LockRigState|nil
--- @return LockRigDevice
function rig.load(h, state)
  persist:set("SchlageSelection", { schema = 1, id = ID, scope = SCOPE, account = ACCOUNT })
  persist:set("SchlageIdentity", { id = ID, scope = SCOPE })
  C4.GetBoundProviderDevice = function()
    return ACCOUNT
  end
  C4.GetDevicesByC4iName = function(_, name)
    return name == "schlage_account.c4z" and { [ACCOUNT] = "Schlage Account" } or {}
  end

  local lock = {
    bolt = state and state.status or "locked",
    online = true,
    sequence = 0,
    outcome = "none",
    intent = "",
    codes = { { id = "code-1", revision = "r1", name = "Front door", enabled = true, pin = "1357" } },
  }

  local function snapshot()
    lock.sequence = lock.sequence + 1
    ExecuteCommand("SCHLAGE_SNAPSHOT", {
      SOURCE = tostring(ACCOUNT),
      NONCE = lock.nonce,
      JSON = JSON:encode({
        sequence = lock.sequence,
        scope = SCOPE,
        id = ID,
        online = lock.online,
        connected = lock.online,
        supported = true,
        keypad = true,
        bolt = lock.bolt,
        name = "Rig Door",
        model = "BE489WB",
        battery = 80,
        low_battery = false,
        updated_at = 1,
        outcome = lock.outcome,
        intent = lock.intent,
        reported = lock.reported,
      }),
    })
  end

  local function later(ms, fn)
    C4:SetTimer(ms, fn)
  end

  local proxySend = C4.SendToProxy
  C4.SendToProxy = function(self, binding, command, params, kind)
    if binding ~= INPUT then
      return proxySend(self, binding, command, params, kind)
    end
    if command == "REFRESH_STATE" then
      lock.nonce = params.NONCE
      later(ANSWER_MS, snapshot)
    elseif command == "LOCK_INTENT" and params.NONCE == lock.nonce and lock.online then
      local to = params.ACTION == "LOCK" and "locked" or "unlocked"
      lock.intent, lock.outcome = to == "locked" and "lock" or "unlock", "pending"
      lock.reported = (lock.reported or 0) + 1
      later(ANSWER_MS, snapshot)
      later(TURN_MS, function()
        lock.bolt, lock.outcome = to, "confirmed"
        lock.reported = lock.reported + 1
        snapshot()
      end)
    elseif command == "MANAGEMENT_READ" and params.NONCE == lock.nonce then
      local rows = {}
      if params.KIND ~= "history" then
        for i, code in ipairs(lock.codes) do
          rows[i] = {
            id = code.id,
            revision = code.revision,
            name = code.name,
            enabled = code.enabled,
            pin = params.KIND == "users" and code.pin or nil,
          }
        end
      end
      later(ANSWER_MS, function()
        ExecuteCommand("SCHLAGE_MANAGEMENT_RESULT", {
          SOURCE = tostring(ACCOUNT),
          NONCE = lock.nonce,
          KIND = params.KIND,
          REQUEST = params.REQUEST,
          JSON = JSON:encode({ rows = rows }),
        })
      end)
    end
  end

  F.dofileBuild(DRIVER, "oss")
  OnDriverInit()
  OnDriverLateInit()
  return {
    state = function()
      return { status = lock.bolt }
    end,
    set = function(change)
      lock.bolt = change.status
      snapshot()
    end,
    drop = function()
      lock.online = false
      snapshot()
    end,
    back = function()
      lock.online = true
      snapshot()
    end,
  }
end

return { version = C.RIG_VERSION, rigs = { schlage_lock = { rig } } }
