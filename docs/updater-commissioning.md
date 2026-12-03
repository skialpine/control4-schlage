# Update and test Schlage drivers

## Update in Composer

1. Back up the Composer project. Wait for pending lock commands to finish.
1. On **Schlage Account → Properties**, choose **Stable** for accepted
   releases or **Prerelease** to try a preview build. **Automatic Updates**
   controls scheduled checks. You can run a manual check with it off.
1. Run **Actions → Check for Updates** on the account. Follow **Update Status**
   and **Last Update Check**. The account and lock drivers can take a moment
   to reload.
1. Verify **Driver Version** on the account and every Schlage Lock. Check that
   the account is signed in and that each companion still shows its intended
   **Schlage Account** and **Lock**.
1. Use each generic Door Lock in Navigator to test lock and unlock. Confirm
   that the intended door responds and the tile matches the reported bolt
   position. Check that a change made in Schlage Home also appears in Navigator.

If Composer shows outdated properties or tabs, use **File → Refresh** or
restart Composer and reconnect. If the driver definition is still outdated,
download the matching packages from [GitHub Releases](https://github.com/skialpine/control4-schlage/releases)
and import them through **Driver → Add or Update Driver**. Leave Composer in
charge of its local Drivers folder.

## Check alerts

On **Schlage Account**, enable **Low Battery Push Notifications** and run
**Test Battery Alert**. Verify that the Control4 app receives the **TEST**
notification. The test does not operate a lock or count toward the daily
reminder. If no notification arrives, check **Battery Push Status** and
confirm that Control4 notifications work on the phone.

## Restore the previous lock control

If you retained a previous lock integration, you can return one Navigator
tile to it without resetting or re-enrolling the physical lock.

1. Back up the project. Record the generic Door Lock's current relay
   connection and confirm the previous integration is available and working.
1. Wait for pending lock commands to finish. In **Connections**, move only
   that generic Door Lock's relay input to the working output on the previous
   integration.
1. Test lock and unlock through the tile and verify the physical bolt and
   reported status agree. To return to Schlage, reconnect the recorded
   **Lock State** output and repeat the test.
