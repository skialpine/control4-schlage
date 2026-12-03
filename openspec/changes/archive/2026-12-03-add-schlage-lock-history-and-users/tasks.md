# Tasks

## 1. Cloud reads and safe routing

- [x] 1.1 Add authenticated, cancellable Schlage history and code-list reads, using synthetic transport fixtures for bounded results, malformed responses, permission failures, renewal, and Retry-After.
- [x] 1.2 Add account-side projections for history and named codes. Verify timestamps, source attribution and fallback, enabled status, and PINs in fresh Users replies. Verify PINs stay out of background probes, history, persistence, diagnostics, and Ultra logs using synthetic fixtures.
- [x] 1.3 Route management requests through the current binding and account generation. Extend bridge and companion tests to prove isolated routing for two locks and rejection of stale replies after rebind, sign-out, or removal.

## 2. Navigator History and Users

- [x] 2.1 Implement History replies and capability gating. Verify native proxy payloads for ordering, XML escaping, empty history, errors, and events sharing a timestamp or state.
- [x] 2.2 Implement named-code listing and scoped Navigator IDs. Verify list refresh, app-created codes, unknown IDs, unsupported locks, and restricted accounts with mock proxy requests. Document the Navigator behavior and cloud availability limits in the lock guide.
- [x] 2.3 Compare read-only history and code metadata with Schlage Home on an Encode Plus BE499WB, using keypad and manual events. Use the two-companion routing coverage in 1.3 to verify isolation. Record only sanitized acceptance details.
  Verified on an Encode Plus. The installer confirmed that Control4 and Schlage Home show the same history and that the Users list shows the expected entries, active status, and current PIN in user details. Navigator displayed an Add button despite the driver's read-only capabilities. The routing test verifies that each companion receives only its own lock's reply.

## 3. Keypad code writes

- [x] 3.1 Implement scoped add, edit, enable, disable, and delete operations with model-appropriate PIN validation. Verify leading zeros, per-lock duplicate PIN rejection without a write (including inactive codes and edits that keep their own PIN), targeted record updates, schedule and notification preservation, and rejection when settings cannot be preserved.
- [x] 3.2 Connect Navigator mutation handlers to bounded readback and explicit outcomes. Verify duplicate submissions, outside edits, authorization loss, rate limiting, ambiguous writes, and late responses. Verify sanitized Control4 app refusal entries in History, the confirmation from fresh PIN readback, discarding obsolete results on identity change, and the absence of mutation replay or leakage to logs and persisted state.
- [x] 3.3 Document the supported keypad operations and test them end to end with a temporary code on the BE499WB. Verify that keypad access follows the enabled state, existing settings survive edit, and the temporary code is removed after testing.
  The installer verified adding a temporary user, renaming it with the same PIN, changing the PIN, disabling and re-enabling keypad access, and deleting the user on an Encode Plus. Control4 and Schlage Home agreed. The installer also renamed a scheduled temporary code in Control4 and verified in Schlage Home that the PIN, schedule, and use-notification preference were preserved. The temporary code was removed.

## 4. Integration verification

- [x] 4.1 Run `make check`, `make test`, and `make build`. Inspect both packages and verify upgrade behavior, existing lock controls, and binding retention on the supported Navigator/controller combination.
  The build, tests, and package checks passed. An in-place update retained the account session, lock assignments, and Door Lock bindings. The installer confirmed that lock and unlock still work from the Control4 app and that keypad access still works.
