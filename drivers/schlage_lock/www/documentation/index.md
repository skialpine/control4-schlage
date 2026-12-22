# Schlage Lock

Add one SkiAlpine Labs **Schlage Lock** driver per physical lock. Use the
Schlage Account's **Set Up Locks** tab when available, or add the driver to the
desired room manually. For manual setup, open **Properties**, choose **Schlage
Account**, then choose the physical **Lock**. If there is only one account,
Composer selects it automatically.

You can place several locks in the same room. Each physical lock can be assigned
to one Schlage Lock driver. Check **Selection Status** to confirm the
assignment. Use **Refresh Available Locks** to reload the list, or choose
**Select a lock** to clear the assignment.

## Show the lock in Navigator

1. Add a generic **Door Lock** from **My Drivers → Motorization** to the room.
1. In **Connections**, bind its relay input to the Schlage Lock's **Lock State**
   relay output.
1. Rename the generic Door Lock to the name you want in Navigator.
1. Run **File → Refresh Navigators**. Open the room's **Navigator → Locks &
   Sensors → Modify** and show the generic Door Lock.
1. Test lock and unlock on the intended door. Verify that Navigator reports the
   correct state when the bolt moves and when you operate the lock in Schlage
   Home.

## History and keypad users

In the Control4 app, press and hold the **Door Lock** tile you connected to the
Schlage Lock's **Lock State** output. Choose **Manage Lock → History** to see
recent activity reported by Schlage. History depends on Schlage cloud access.

**Users** shows each code's name, enabled status, and current PIN when Schlage
returns it. Anyone who can open this screen can see its PINs. Reopen **Manage
Lock** to fetch the current list. If the list is missing, check **User Codes**
in the Schlage Lock's **Properties** and run **Actions → Refresh State**.

Use **+** to add a user, or open an existing user to rename it, change its PIN,
turn the code on or off, or delete it. Use four to eight digits, or the
configured length if your lock requires one. A PIN already assigned to another
user on the same lock is rejected, even if that user's code is disabled. An edit
with an empty PIN keeps the current PIN.

Changes require an online lock and an account with permission to manage codes.
If Control4 reports a failure, open **History** or check **Last Command Result**
in **Properties** for the reason. If the change could not be confirmed, check
Schlage Home before trying again.

Use Schlage Home to view or change schedules and use notifications. Navigator
displays **Always** as its default label even for a code with a schedule. The
driver preserves the existing schedule and notification preference during an
edit. Schedule controls in Control4 do not change Schlage's schedule.

## Check status and troubleshoot

**Properties** shows the reported **Lock State**, battery reading, and **Last
Update** in controller local time. **Unknown** means Schlage didn't supply a
reading. **Offline** means the driver can't report current status. A bolt
reported as locked does not tell you whether the door is closed.

| Command Outcome      | What to do                                                                                                                   |
| -------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| **pending**          | Wait for the lock to report its position.                                                                                    |
| **confirmed**        | Schlage reported the requested bolt position.                                                                                |
| **failed:** a reason | Act on the reason: check the lock and door if it jammed, or **Driver Status**, the lock selection and the account's sign-in. |
| **expired**          | The lock didn't get there in 70 seconds. Check the bolt in Schlage Home or at the door before trying again.                  |

If a lock is offline or missing, check it in Schlage Home, run **Discover
Locks** on the account, and use **Refresh Available Locks** on the companion.
Changes made by hand or in Schlage Home can take a polling interval to appear.
Control4 Toggle needs a known bolt position, and acts on the state Navigator
shows: while Schlage catches up after a lock or unlock, a second tap repeats the
first.

## Composer programming

For a lock or unlock, use the Lock's own **Locked** and **Unlocked** events,
with their **Manually** and **Proxy** forms, and for a jam its **Fault** event.
The driver adds **Online**, **Offline**, **Low battery** (at most once a day),
**Command confirmed** and **Command failed** events. **Code used** is listed
too, but Schlage doesn't report code uses, so it never fires. Use the conditions
to check whether the lock is online, locked, unlocked, jammed, or low on
battery. Lock and battery conditions require current online status.

| Variable           | Use                                                   |
| ------------------ | ----------------------------------------------------- |
| `ONLINE`           | Whether the lock is currently available               |
| `LOCK_STATE`       | `locked`, `unlocked`, `jammed`, or `unknown`          |
| `JAMMED`           | Whether the lock is jammed                            |
| `BATTERY_PERCENT`  | Battery percentage, or `-1` until Schlage reports one |
| `LOW_BATTERY`      | Whether the battery is low                            |
| `COMMAND_OUTCOME`  | Where the last lock or unlock from Control4 got to    |
| `LAST_CODE_USER`   | Not reported by Schlage                               |
| `LAST_CODE_ACTION` | Not reported by Schlage                               |

For daily low-battery push notifications, configure **Schlage Account** once for
all its locks. Use its **Test Battery Alert** action to verify delivery.

## Updates and support

Run **Check for Updates** on the Schlage Account. After the update, verify
**Driver Version**, the assigned account and lock, and the Navigator tile. The
account and lock drivers share the **Automatic Updates** and **Update Channel**
settings.

If you need support, run **Actions → Diagnostics Snapshot** on the account and
the affected lock. The local report appears in the **Lua** tab, even with
logging off, and omits credentials and PINs.
[Project issues](https://github.com/skialpine/control4-schlage/issues)

License and attribution notices are included with the drivers.
