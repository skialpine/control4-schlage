# Changelog

## v2027010101-beta.1 - 2027-01-01

### Fixed

- **Manage Lock** treats the PIN shown when you opened **Users** as unchanged
  when you edit a name or enable or disable a user. After saving, a second edit
  can use the updated record while the list refreshes.
- Long names in lock activity no longer end with a partial UTF-8 character.

### Changed

- When the bolt position becomes known again after an unknown reading, Navigator
  may take up to one second to show the recovered position.
- Updated the shared driver template to v0.10.34 and the lock library to
  revision `59374f3`.

## v2026122201-beta.1 - 2026-12-22

### Changed

- Schlage Lock uses the driver template's shared lock library. Lock control,
  saved credentials, the selected lock and Navigator connections carry over.
- Composer programming that used the old Schlage Lock events, conditions or
  deleted variables must be rebuilt. The
  [release notes](docs/releases/2026122201.md) list each replacement.
- A Control4 lock or unlock counts as confirmed only when the lock reports the
  position it asked for; otherwise **Command Outcome** shows why it failed, or
  **expired** after 70 seconds.
- Toggle acts on the state Navigator shows, so a second tap within a few seconds
  repeats the first rather than reversing it.
- **Set Up Locks** shows a lock it adds in the chosen room's Navigators and no
  longer hides it in every other room.
- Schlage Account no longer copies the Schlage Lock driver onto the controller
  at start when the project has no lock; **Set Up Locks** installs it before
  adding the first one.
- While a lock is offline, `LOCK_STATE` is `unknown` and `JAMMED` is false, and
  reconnecting fires no **Locked**, **Unlocked** or **Fault**.
- Lock and Unlock are refused while the lock's state is unknown, and Toggle on a
  jammed lock sends a lock command.
- History shows the last 7 days, up to Schlage's latest 50 entries.

### Removed

- The variables `BOLT_STATE`, `BATTERY_KNOWN`, `LOW_BATTERY_STATE`,
  `LAST_SUCCESSFUL_UPDATE` and `REQUESTED_ACTION`.

### Fixed

- Choosing a different lock in **Lock** shows none of the last lock's state,
  battery, users or History on the new one.
- A driver update no longer adds a History entry or fires **Offline**.
- A Schlage Lock update that fails is tried again at each update check, and
  **Update Status** says so. Before, the account showed **Up to date**.
- A lock added late by **Set Up Locks** can be set up again after its driver is
  deleted.
- Schlage Account frees the memory of each Schlage cloud request once it is
  done. Before, it kept about 10 KB for every poll until the driver restarted,
  about 54 MB a day at a 15-second polling interval.

## v2026121701-beta.1 - 2026-12-17

### Fixed

- Schlage Account signs in again by itself with its saved email and password
  after a driver update or controller restart, instead of waiting for **Sign
  In**, which left every lock without a state. When Schlage refuses the saved
  credentials it stops and asks for **Sign In**, and a restart doesn't try them
  again; a network error retries later.

## v2026120317-beta.1 - 2026-12-03

### Added

- **Manage Lock** on the Door Lock tile shows the lock's Schlage activity and
  its keypad users. On supported locks you can add, rename, change the PIN of,
  disable, re-enable and delete keypad users. Each change is read back from the
  lock before Control4 confirms it; when one fails, **Manage Lock → History**
  says why. Access schedules and use notifications stay in Schlage Home.

### Changed

- Schlage Account signs in as soon as both the email and the password are saved
  in Properties, in either order. When locks can't be found yet, **Set Up
  Locks** explains how to sign in for the first time.
- Both driver packages and their Composer Documentation tabs use SkiAlpine Labs
  branding.

## v2026120302-beta.1 - 2026-12-03

### Added

- **Set Up Locks** on Schlage Account lets you choose rooms for discovered
  locks, review the placement, and add the lock drivers in one step.

### Changed

- Rewrote the installer guides around installation, Navigator setup, updates,
  battery alerts, and troubleshooting.

## v2026120301-beta.1 - 2026-12-03

### Changed

- Updating Schlage Account also updates its lock companions. The standalone
  Schlage Lock package is available for importing the driver into Composer.

## v2026111601-beta.1 - 2026-11-16

### Fixed

- Improved list formatting in the Composer Documentation tab.

## v2026111401-beta.1 - 2026-11-14

### Fixed

- Existing lock events and conditions recover from incomplete saved settings
  while retaining their Composer programming.
- Improved connection recovery and the order of the Composer lock conditions.

### Changed

- The **Log Level** dropdown includes the available levels. Credentials remain
  masked at Ultra.

## v2026110607-beta.1 - 2026-11-06

### Added

- Control4 app reminders for low Schlage batteries. Choose a time and threshold
  on **Schlage Account**. A restart does not trigger a second reminder that day.
- **Test Battery Alert** checks delivery without operating a lock. **Daily Low
  Battery Alert** and **BATTERY_ALERT_MESSAGE** are available for custom
  programming.

## v2026110606-beta.1 - 2026-11-06

### Fixed

- Improved how Control4 distinguishes its own commands from changes made at the
  lock or through Schlage Home.

## v2026110605-beta.1 - 2026-11-06

### Fixed

- Navigator shows the reported bolt position after a restart or when a different
  lock is selected.
- Lock changes show a readable **Last Action** description in Navigator.

## v2026110604-beta.1 - 2026-11-06

### Changed

- **Last Session Renewal**, **Last Update Check**, and **Last Update** show the
  controller's local time and time zone.

## v2026110603-beta.1 - 2026-11-06

### Fixed

- Control4 picks up the new bolt position sooner after a lock or unlock command.

## v2026110602-beta.1 - 2026-11-06

### Added

- **Automatic Updates**, a choice of **Stable** and **Prerelease** channels, and
  a manual **Check for Updates** action.
- **Diagnostics Snapshot** actions on the account and lock drivers.
- Composer events and conditions for availability, bolt state, low battery, and
  command outcomes.
- Distinct Composer icons for the account and lock.

### Fixed

- A second Navigator tap can reverse a pending lock action. The display still
  shows the last reported bolt state.
