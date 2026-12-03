# Design

## Context

See [proposal.md](proposal.md) for scope. The account driver owns Cognito sessions and asynchronous Schlage requests through `src/schlage/transport.lua`. The companion currently handles bolt commands on proxy binding 5001. `src/schlage/bridge.lua` verifies the companion binding and subscription nonce and resolves the physical lock through the account registry. The updated [Control4-HA Manage Lock implementation](https://github.com/skialpine/Control4-HA/blob/a3537f0a0d4c09f9539e02e86a70505c723f4e40/src/ha/lock-manage.lua) provides the Navigator message and XML reference.

## Goals / Non-Goals

**Goals**

Use the current account and companion pairing to present Schlage history and keypad codes. Make cloud acknowledgement, confirmed changes, and connection failures distinguishable.

**Non-Goals**

Scope is limited to on-demand management. Event streaming, Composer attribution, lock settings, and schedule editing are follow-ups.

## Decisions

1. **Keep cloud requests on the account driver.** Extend the existing authenticated transport with the history and access-code operations demonstrated in the pinned [pyschlage lock](https://github.com/dknowles2/pyschlage/blob/6b31f8bd2cdc15d129855d667b9674ee2ce68120/pyschlage/lock.py) and [access-code](https://github.com/dknowles2/pyschlage/blob/6b31f8bd2cdc15d129855d667b9674ee2ce68120/pyschlage/code.py) references. Resolve the physical lock from the binding and scope outstanding requests to the account generation, subscription nonce, and originating request. Independent authentication in each companion would duplicate credential handling and token renewal.
2. **Read on demand.** Request a bounded batch of recent Schlage activity when Navigator opens History. Preserve individual events and distinguish missing attribution from known sources. Use a keypad code ID or accessor ID to resolve an available name, with the reported action or method as a fallback. Return list responses even on failures to end Navigator's wait and use the proxy's status or message mechanism to distinguish failures from empty results. Polling local bolt transitions would miss events that occur between reads and would lose the source information.
3. **Use Schlage records as the source of truth.** Adapt `REQUEST_USERS`, `USERS`, `REQUEST_HISTORY`, `HISTORY`, and the user mutation handlers from the HA proxy contract. Maintain the in-memory association between Navigator IDs and Schlage code IDs for the current lock. Bind each editable Navigator ID to an opaque, keyed revision of the cloud record. Compare that revision with a fresh record before editing or deleting. Rotate the Navigator ID when the revision changes so an older screen cannot silently apply stale fields. Fetch Users from Schlage on every Navigator request and after a mutation, and reject stale or unmapped IDs. Encode PIN length separately wherever Schlage's format requires it. The HA driver's local slot ledger would hide app-created codes and can assign IDs differently from Schlage.
4. **Apply targeted mutations.** Serialize keypad mutations per lock and load the current code record before changing it. Compare a newly entered PIN with the selected lock's current code records before sending a write, excluding the record being edited. Include inactive or scheduled records in the comparison. Preserve its schedule, including temporary or recurring windows, and its notification preference. Verify the behavior of Schlage's paired use-notification record on rename and delete. If existing values cannot be preserved, reject the edit. Use bounded readback for uncertain writes and avoid blind retries of mutations. Cloud readback confirms the reflected record. Live keypad checks establish whether the lock actually applies each change. Navigator shows a generic failure, so present sanitized refusals as recent local History entries attributed to Control4 app, distinct from Schlage activity.
5. **Limit exposure of credentials and PINs.** Keep raw code records inside the active account-side operation. Forward a cloud-read PIN only in the Users response for the requesting companion and current lock. Capability probes and History attribution use code metadata without PINs. Never cache a PIN or put it in storage, status messages, history, diagnostics, or logs. Navigator reports an add or PIN change as failed unless it sees the PIN it submitted, so verify that PIN on Schlage readback and report the confirmed result. A failed Users read must not return a previously seen PIN.
6. **Gate capabilities on proven support.** Validate read behavior first and verify the Control4 proxy's read-only affordances and dynamic capability refresh with Navigator. Where Navigator cannot express read-only Users, keep that intermediate validation on a controlled build and enable the tab for the supported management experience. Reject unsupported operations in the driver regardless of what Navigator renders. Keep existing lock status and command traffic independent of Manage Lock reads.

## Risks / Trade-offs

- Shared or restricted accounts can have different rights. The release has no verified pre-write permission signal for an account that can read keypad codes but cannot write them. This combination remains an unverified edge case. Schlage enforces write permissions and a denied request disables editing for that binding. Revisit when the combination is reproduced or a permission signal is confirmed.
- Schlage can change the cloud behavior and limit or delay requests. Use bounded requests, honor Retry-After, and report failures without replaying writes.
- Renames, deletes, and outside edits can race with a stale Navigator list. Check record identity against current cloud data and discard responses from invalidated bindings.
- An access-code edit can silently replace scheduling or notification fields. Test preservation with synthetic fixtures and verify using a scheduled temporary code on the live lock.

## Migration Plan

Use the existing account and companion binding configuration on upgrade. The feature needs no migration of installed locks or existing keypad codes. Stage the read-only comparison ahead of temporary-code mutation validation. Publish through the existing prerelease channel and keep the accepted release as Latest until the user confirms live testing. Rolling back the driver removes the new UI, while changes already confirmed in Schlage remain on the lock.
