# Schlage Account

The SkiAlpine Labs Schlage drivers bring lock and unlock, bolt status, and
battery alerts from Schlage Home into Control4. The account driver connects to
Schlage Home over the internet. The driver supports Schlage Encode and Encode
Plus Wi-Fi deadbolts and requires Control4 OS 3.4.1 or later.

<!-- #ifdef OSS -->

These drivers are free and open source. If they save you time, a coffee is much
appreciated and helps support the work. Thank you!

[![Buy me a coffee](https://img.buymeacoffee.com/button-api/?text=Buy%20me%20a%20coffee&emoji=&slug=Jeff.Heller&button_colour=FFDD00&font_colour=000000&font_family=Cookie&outline_colour=000000&coffee_colour=ffffff)](https://buymeacoffee.com/jeff.heller)

<!-- #endif -->

## Install and sign in

1. Back up the Composer project. Keep any existing lock integration available
   until you have tested the new one.
1. In Composer, use **Driver → Add or Update Driver** to import
   `schlage_account.c4z`. Add **Schlage Account** to the project.
1. In **Properties**, enter the **Schlage Email** and **Schlage Password** you
   use with the Schlage Home app. The entry fields clear after saving. Sign-in
   starts when both values are saved. When changing accounts, enter the new
   email before its password.
1. Wait for **Driver Status** to show `signed_in` and check the **Discovered
   Locks** count. To sign in again with saved credentials, use **Actions → Sign
   In**. If a lock is missing, confirm it appears in the Schlage Home app for
   the same account, then run **Discover Locks**.

## Add locks to the project

Open **Set Up Locks** on the account driver, if available. Choose a room for
each lock you want to add, select **Review selection**, then select **Add
selected locks**. Review leaves the project alone until you confirm. The list
marks locks that are already assigned. Existing drivers stay in their rooms. If
setup asks you to check an existing driver, look in the selected room before
adding another. If the Schlage Lock driver is already there, finish setup in its
**Properties**.

To add a lock manually, add a **Schlage Lock** driver in the desired room. If
Composer doesn't list it, import the standalone `schlage_lock.c4z` through
**Driver → Add or Update Driver**. On the new driver's **Properties** page,
choose **Schlage Account** and then the physical **Lock**. A single available
account is selected automatically. Add one Schlage Lock driver per physical
lock. More than one lock can be assigned to the same room.

### Show the lock in Navigator

1. In the same room, add a generic **Door Lock** from **My Drivers →
   Motorization**.
1. In **Connections**, bind the generic Door Lock's relay input to the Schlage
   Lock's **Lock State** relay output. Give the generic Door Lock the name you
   want to display in Navigator.
1. Run **File → Refresh Navigators**. In the room's **Navigator → Locks &
   Sensors → Modify**, show the generic Door Lock.
1. Test lock and unlock on the intended door. Confirm the physical bolt and the
   Navigator display agree. Also check that a change made in Schlage Home
   appears in Navigator.

Press and hold that Door Lock tile in the Control4 app and choose **Manage
Lock** to see activity or manage keypad users. The Schlage Lock driver's
**Documentation** tab explains which changes are supported.

## Set up low-battery alerts

On **Schlage Account → Properties**, set **Low Battery Push Notifications** to
**On**. The setting applies to all discovered locks on that account, including
locks without a Schlage Lock driver in the project. It defaults to **Off** and
requires working Control4 app notifications.

- **Battery Alert Time** defaults to **09:00** in the controller's local time.
  Use 24-hour time, such as `18:30`.
- **Battery Alert Threshold (%)** defaults to **20**. A lock qualifies if its
  reading is at or below the threshold or Schlage reports a low battery.
- The driver attempts one automatic reminder per qualifying lock per day after
  the chosen time. Offline locks won't trigger a reminder while unavailable.

Run **Actions → Test Battery Alert** to check delivery. The test sends a message
labeled **TEST** without operating the lock or counting toward the daily
reminder. If push notifications are off, this action tests the Composer event
only. Check **Battery Push Status** and the Control4 app for the result.
**Submitted** means Control4 accepted the request. Check the phone to confirm
that the message arrived.

For custom programming, use **Daily Low Battery Alert** and
**BATTERY_ALERT_MESSAGE**. The event also works with automatic push turned off.
If you program a push and enable the built-in push, you can receive two
notifications.

## Update the drivers

**Automatic Updates** defaults to **On**, and **Update Channel** defaults to
**Stable**. Choose **Prerelease** to try a preview build. The account and its
lock drivers share these settings.

1. Back up the project and wait for any lock command in progress to finish.
1. On **Schlage Account**, run **Actions → Check for Updates**. Follow **Update
   Status** and **Last Update Check**.
1. After the drivers reload, verify **Driver Version** on the account and the
   lock drivers. Check that the account is signed in, the correct locks remain
   selected, and the Navigator tiles still work.

If Composer shows old properties or tabs, try **File → Refresh** or restart
Composer and reconnect. If they still look outdated, import the matching driver
files through **Driver → Add or Update Driver**. Let Composer manage its local
Drivers folder.

## Troubleshooting

| What you see                               | What to check                                                                                                                                                                  |
| ------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Driver Status** shows `sign_in_required` | Verify your login in Schlage Home. Complete any account prompts in the app, then enter the current credentials and run **Sign In** in Composer.                                |
| A lock is missing                          | Run **Discover Locks** on the account, then **Refresh Available Locks** on the companion. A lock assigned to another companion is unavailable for a second assignment.         |
| A lock shows offline                       | Check that the lock is reachable in Schlage Home and that the controller has internet access. Use **Last Update** on the companion to check when its status was last received. |
| Navigator has no lock tile                 | Check the generic Door Lock's relay connection and room visibility, then refresh Navigators.                                                                                   |
| **Command Outcome** shows `failed`         | Check the lock in Schlage Home or at the door before trying again. A lock that reports late can still have moved.                                                              |

If sign-in still fails, run **Check Crypto** and note the **Crypto Status**
value when requesting support. Use **Renew Session** to check an existing
sign-in without re-entering the password. **Last Session Renewal** shows when
renewal last succeeded. **Sign Out** clears the saved sign-in.

For support, run **Actions → Diagnostics Snapshot** on both the account and the
affected lock. The report appears locally in the **Lua** tab, even with logging
off. It omits credentials and PINs. Share the report and the issue you observed,
with the Control4 OS and driver versions.
[Project issues](https://github.com/skialpine/control4-schlage/issues)

This is an independent open-source integration. License and attribution notices
are included with the drivers.
