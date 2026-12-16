# Draft — Schlage Lock on the template's lock library

Rename this file to the release's version when it is tagged.

This release moves Schlage Lock onto the driver template's shared lock library,
the same one other Control4 lock drivers use. Lock and unlock, status, battery,
Navigator's Users and History screens, and the Composer programming now come
from the library. Lock control through Schlage Account works as before, and so
do saved credentials, the selected lock, and Navigator connections.

## Composer programming to redo

Programming that used the old Schlage Lock events, conditions, or variables must
be rebuilt after updating. The old events and conditions are removed, so
Composer no longer lists them.

| Before                                                   | Now                                                                        |
| -------------------------------------------------------- | -------------------------------------------------------------------------- |
| Events Online, Offline, Locked, Unlocked                 | The same names, under the lock's new events                                |
| Event Jammed                                             | **Jammed**                                                                 |
| Event Low Battery                                        | **Low battery**, at most once a day                                        |
| Events Command Confirmed, Command Failed                 | **Command confirmed**, **Command failed**                                  |
| Conditions online, locked, unlocked, jammed, low battery | The same conditions, under the lock's new conditions                       |
| Variable `ONLINE`                                        | `ONLINE`, now a true/false variable                                        |
| Variable `BOLT_STATE`                                    | `LOCK_STATE`                                                               |
| Variable `JAMMED`                                        | `JAMMED`, now a true/false variable                                        |
| Variable `BATTERY_PERCENT`                               | `BATTERY_PERCENT`, now a number                                            |
| Variable `BATTERY_KNOWN`                                 | `BATTERY_PERCENT` is `-1` until Schlage reports a battery                  |
| Variable `LOW_BATTERY_STATE`                             | `LOW_BATTERY`, true or false                                               |
| Variable `COMMAND_OUTCOME`                               | `COMMAND_OUTCOME`: `pending`, `confirmed`, `failed: <reason>` or `expired` |
| Variables `LAST_SUCCESSFUL_UPDATE`, `REQUESTED_ACTION`   | Removed. **Last Update** in Properties shows the last report.              |

The **Bolt State** property is now **Lock State**, and **User Codes Status** is
now **User Codes**. **Last Command Result** shows what the last user change did,
or why it was refused.

The low-battery push notifications from Schlage Account are unchanged.

## Other changes

- A Control4 lock or unlock counts as confirmed only when the lock reports the
  position it asked for within 30 seconds; otherwise it shows **expired**.
- A change made at the door or in Schlage Home is reported to Control4 as made
  by **Schlage Home**.
- After a lock reconnects, it shows its state without reporting a change that
  didn't happen.
- A refused user change explains itself in History for a day, alongside the
  lock's activity.
