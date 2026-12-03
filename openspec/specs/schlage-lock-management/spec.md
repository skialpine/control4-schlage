# schlage-lock-management Specification

## Purpose

Expose recent Schlage activity and named keypad codes through the native Control4 Manage Lock screen for supported Schlage Wi-Fi locks.

## Requirements

### Requirement: Schlage activity history
The driver SHALL show the selected lock's recent Schlage activity in Navigator, newest first, with local date and time, the action, and any available source attribution.

#### Scenario: Activity from outside Control4
- **WHEN** Navigator requests history after a keypad unlock and a manual lock recorded by Schlage
- **THEN** the list shows both events in timestamp order, with the code name if available and the reported manual source

#### Scenario: History cannot be retrieved
- **WHEN** Schlage denies or fails a history request
- **THEN** the screen finishes loading and indicates that history is unavailable, distinct from a successful empty result

### Requirement: Named keypad codes
The driver SHALL list the selected lock's cloud-reported keypad codes by name, enabled status, and current PIN when Schlage supplies it, including existing Schlage Home codes returned by the service.

#### Scenario: A code already exists in Schlage Home
- **WHEN** Navigator opens Users for a lock with a named code created in Schlage Home
- **THEN** the list shows that code's name, enabled status, and the PIN returned by the current Schlage read

### Requirement: Keypad code changes
The driver SHALL support adding, editing, enabling, disabling, and deleting named codes when the current account and lock support the operation. It SHALL preserve the existing PIN when an edit omits a new one and preserve existing schedules and use-notification preferences.

#### Scenario: Rename a scheduled code
- **WHEN** a user changes the name of an existing scheduled code without entering a new PIN
- **THEN** the same Schlage record retains its PIN, schedule, and use-notification preference after the rename

#### Scenario: Leading zeros in a new PIN
- **WHEN** a user adds a PIN with leading zeros and a length valid for the lock
- **THEN** the operation preserves every digit

#### Scenario: Cloud acknowledgement without confirmation
- **WHEN** Schlage accepts a change that cannot be verified within the readback window
- **THEN** the driver reports it as unconfirmed, presents authoritative data when available, and avoids automatically repeating the write

#### Scenario: Another user already has the PIN on this lock
- **WHEN** a user requests an add or PIN change using the same PIN as another code on the selected lock
- **THEN** the driver refuses before sending a write and shows the reason in History as a Control4 app entry without including the PIN
- **AND** the duplicate check applies to the selected lock's codes and excludes the code being edited

### Requirement: Keypad PIN confidentiality
The driver SHALL fetch PINs from Schlage for each Users request and SHALL NOT cache or persist them. Only the Users response and the active mutation confirmation SHALL contain PINs. History, background probes, statuses, logs, and diagnostics SHALL exclude PINs.

#### Scenario: Schlage returns plaintext PINs
- **WHEN** Schlage returns PINs during a Users request
- **THEN** only the current lock's Users response carries them
- **AND** a subsequent failed Users request never returns a previously seen PIN

#### Scenario: Navigator confirms a new PIN
- **WHEN** a fresh Schlage read confirms an add or PIN change
- **THEN** the app sees the submitted PIN in the confirmation and the changed user's PIN in the fresh Users response

### Requirement: Lock identity and capabilities
The driver SHALL enable management features only for supported lock and account combinations. Every request and response SHALL remain scoped to the companion's current physical lock and account.

#### Scenario: Binding changes while a request is pending
- **WHEN** a companion changes its lock or account before a management response arrives
- **THEN** the old result is discarded and no old list, history, or capability is presented for the new binding

#### Scenario: Codes can be listed but editing is unavailable
- **WHEN** the driver can read the lock's keypad code list and cannot support writes
- **THEN** Navigator presents read-only access when its proxy supports it, and mutation requests are rejected without dispatching a cloud write
