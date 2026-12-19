# Draft — Schlage Lock on the template's lock library

Rename this file to the release's version when it is tagged.

This release moves Schlage Lock onto the driver template's shared lock library,
the same one other Control4 lock drivers use. Lock and unlock, status, battery,
Navigator's Users and History screens, and the Composer programming now come
from the library. Lock control through Schlage Account works as before, and so
do saved credentials, the selected lock, and Navigator connections.

## Composer programming to redo

Programming that used the old Schlage Lock events, conditions, or deleted
variables must be rebuilt after updating. The old events, conditions and
variables are removed, so Composer no longer lists them.

| Before                                                   | Now                                                                                   |
| -------------------------------------------------------- | ------------------------------------------------------------------------------------- |
| Events Online, Offline                                   | The same names, under the lock's new events                                           |
| Events Locked, Unlocked                                  | The Lock's own **Locked** and **Unlocked** (or their Manually and Proxy forms)        |
| Event Jammed                                             | The Lock's own **Fault**                                                              |
| Event Low Battery                                        | **Low battery**, at most once a day                                                   |
| Events Command Confirmed, Command Failed                 | **Command confirmed**, **Command failed**                                             |
| Conditions online, locked, unlocked, jammed, low battery | The same conditions, under the lock's new conditions                                  |
| Variable `ONLINE`, `JAMMED`, `BATTERY_PERCENT`           | Unchanged, and programming that uses them keeps working                               |
| Variable `COMMAND_OUTCOME`                               | Unchanged; its values are now `pending`, `confirmed`, `failed: <reason>` or `expired` |
| Variable `BOLT_STATE`                                    | Deleted. Use `LOCK_STATE`                                                             |
| Variable `BATTERY_KNOWN`                                 | Deleted. `BATTERY_PERCENT` is `-1` until Schlage reports a battery                    |
| Variable `LOW_BATTERY_STATE`                             | Deleted. Use `LOW_BATTERY`, true or false                                             |
| Variables `LAST_SUCCESSFUL_UPDATE`, `REQUESTED_ACTION`   | Deleted. **Last Update** in Properties shows the last report                          |

The **Bolt State** property is now **Lock State**, and **User Codes Status** is
now **User Codes**. **Last Command Result** shows what the last user change did,
or why it was refused.

The low-battery push notifications from Schlage Account are unchanged.

## Other changes

- A Control4 lock or unlock counts as confirmed only when the lock reports the
  position it asked for; otherwise it shows why it failed, or **expired** after
  70 seconds.
- Toggle acts on the state Navigator shows. Schlage takes a few seconds to
  report a change, so a second tap in that time repeats the first rather than
  reversing it, as it did before.
- A change made at the door or in Schlage Home is reported to Control4 as made
  by **Schlage Home**.
- After a lock reconnects, it shows its state without reporting a change that
  didn't happen, and a driver update no longer adds a History entry or fires
  **Offline**.
- A refused user change explains itself in History for a day, alongside the
  lock's activity.
- Choosing a different lock in **Lock** shows none of the last lock's state,
  battery, users or History on the new one.
- Deleting a user that changed or went away in **Schlage Home** since **Users**
  was opened is refused, with a note to reopen **Users**.
- **Set Up Locks** shows a lock it adds in the chosen room's Navigators and no
  longer hides it in every other room.
- Schlage Account no longer copies the Schlage Lock driver onto the controller
  at every start when the project has no lock yet. **Set Up Locks** installs it
  before adding the first lock; to add one by hand, import `schlage_lock.c4z` as
  before if Composer doesn't list it.
