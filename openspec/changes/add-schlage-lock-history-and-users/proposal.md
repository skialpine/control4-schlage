# Proposal

## Why

The native Schlage lock can control the bolt and report status, while activity details and keypad code management still require the Schlage Home app. Control4's Manage Lock screen can bring those features together using the Schlage cloud session already owned by the account driver.

## What Changes

- Show recent Schlage activity in Navigator's History tab, including timestamps, actions, and available source attribution.
- Show the lock's named keypad codes and their current PINs in Navigator's Users tab, fetched directly from Schlage each time.
- Allow adding, editing, disabling, re-enabling, and deleting keypad codes where the lock and account support those operations. Preserve schedules and notification preferences during edits. Confirm an add or PIN change with fresh Schlage readback so Navigator sees the PIN it submitted.
- Validate history and the read-only user list on an Encode Plus BE499WB before validating writes with a temporary code. Schedule editing, Schlage account sharing, and lock settings are follow-up work.

## Capabilities

### New Capabilities

- `schlage-lock-management` covers Schlage-sourced activity history and keypad code management through the native Control4 lock proxy.

### Modified Capabilities

## Impact

- The Schlage Account driver owns authenticated history and keypad code operations. The Schlage Lock companion presents the results through Navigator.
- The canonical Schlage lock-control spec permits advertising these capabilities once implemented and supported. Its current implementation defers both features.
- The design uses the existing Schlage cloud session and requires no additional runtime service.
