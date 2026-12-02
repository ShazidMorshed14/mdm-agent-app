# Manush Shield — device agent

Flutter app that makes a phone a **Manush Shield managed device without Google's Android Management API**.
It becomes the phone's *device owner* and applies the policies, app rules and commands you set in the panel.

```
Panel ──▶ Backend (provider = AGENT) ◀──check-in every 15 min / 30 s while open── Manush Shield agent
                                                                                    └─ shield_dpc plugin (Kotlin)
                                                                                        └─ Android DevicePolicyManager
```

The Google (AMAPI) path still exists. Each device is either `AMAPI` or `AGENT`, chosen when you create its enrollment in the panel.

## Look & feel

- **Splash:** Android's static navy splash, then an animated one (`lib/src/ui/splash_screen.dart`) while services start.
- **Wallpaper:** every enrolled phone gets `assets/wallpaper/enrolled.jpg` on home + lock screen at its first sync.
  To change it: replace the file, bump `AgentConfig.wallpaperAssetVersion`, release a new agent version.
- **Dark mode:** the agent switches the phone to dark mode where Android allows it (many builds reserve it for
  system apps); the panel shows "On" or "Not allowed by this phone" on the device page.

## Kiosk mode

Policy → Settings → **Kiosk mode → Kiosk launcher**. The agent becomes the home screen (`ui/kiosk_screen.dart`)
showing only the apps on the policy's **Apps** tab (installed + openable), and Android lock-task mode keeps the
user inside them — also after a reboot. Switches: block Settings, hide status bar, block power menu.
Long-press the organization name for the agent's status page. Turning kiosk off returns the normal launcher.
Quarantine takes priority while active. Native side: `Dpc.setKiosk` + the disabled `.KioskHome` activity-alias.

## Folder map

```
lib/
  main.dart                     app start: background scheduler + enroll/home screen
  src/config.dart               constants (intervals, protected packages, debug skips)
  src/agent_store.dart          credentials + what the agent changed (to undo it exactly)
  src/api/agent_api.dart        HTTP client for /agent/* and /mobile/device/locations
  src/enrollment.dart           code → credentials; debug "release" (undo everything)
  src/policy/policy_applier.dart  policy JSON → DevicePolicyManager calls
  src/sync/sync_engine.dart     one check-in round (state → policy → commands → location)
  src/sync/command_runner.dart  LOCK, REBOOT, LOST MODE, CLEAR APP DATA, WIPE
  src/sync/background.dart      WorkManager periodic check-in (15 min)
  src/ui/                       enroll screen, home/status screen, quarantine screen
packages/shield_dpc/            local plugin — the only Kotlin (see its README)
tool/apk_checksum.sh            signature checksum for the provisioning QR
```

You work in Dart. Kotlin only changes when you add a new kind of device control
(one method in `Dpc.kt`, one line in `ShieldDpcPlugin.kt`, one method in `shield_dpc.dart`).

## Run it on a development phone (no factory reset)

Prerequisites: backend running on your Mac (`npm run dev` in `manush-mdm-backend`), phone connected with USB debugging.

1. **Remove every account on the phone** — Settings → Accounts / Users & accounts: Google, realme/HeyTap, Xiaomi, etc.
   Android refuses to set a device owner while any account exists. (You can add them back after.)
2. **Install and start the agent**
   ```bash
   cd manush-mdm-agent-app
   flutter run            # first build takes a few minutes
   ```
3. **Make it device owner**
   ```bash
   adb shell dpm set-device-owner com.manush.shield.agent/com.manush.shield.dpc.ShieldAdminReceiver
   ```
   Expect `Success: Device owner set to package …`. Errors:
   - `already several accounts on the device` → step 1 isn't done (some phones hide accounts under *Passwords & accounts*).
   - `already several users` → remove guest/second users or "App clone"/"Dual apps" spaces.
4. **Let the phone reach the backend over USB**
   ```bash
   adb reverse tcp:3340 tcp:3340
   ```
   The phone's `http://localhost:3340` now hits your Mac. (Re-run after every reconnect. Or use your ngrok https URL instead.)
5. **Create the enrollment** — Panel → Enrollment → New enrollment → *Manush Shield agent* → copy the code (`XXXX-XXXX-XXXX`).
6. **Enroll** — reopen the agent (the banner turns green), server `http://localhost:3340/api/v1`, paste the code → *Enroll this phone*.
7. The device appears **Active** in the panel with *Managed by: Agent*. The agent's screen syncs every 30 s while open, every 15 min in the background.

### Debug-build safety

- `Developer options disabled` and `Play Protect enforced` are **skipped in debug builds** (they would kill USB debugging / block `flutter run`). The panel shows them as "not applied — skipped in debug build". Release builds apply everything.
- The home screen has **Release phone (debug build only)**: unhides apps, clears every restriction, removes device owner. Use it before handing your test phone back to normal use, then delete the device in the panel.
- Without it, removing a device owner needs a factory reset.

## Try the controls

| In the panel | What happens on the phone (next sync) |
|---|---|
| Policy → Restrictions → camera *Disabled* | Camera app says "disabled by admin" |
| Policy → app mode *Allowlist* | Every user-installed app not in the policy is hidden |
| Policy → blocked packages (e.g. a fake-GPS app) | That app disappears |
| Policy → app → permission *Grant* `ACCESS_FINE_LOCATION` | Granted, user can't revoke |
| Device → Command → Lock | Screen locks |
| Device → Command → Lost mode | Lock-screen message + lock |
| Device → Quarantine | Phone pinned to the field app (or the agent's lock screen) |
| Device → Wipe | Factory reset |

Changes reach the phone **within seconds** through Firebase Cloud Messaging (the backend pushes "check in now";
`android/app/google-services.json` is required for the build). Without push (no Google services, Firebase down)
the agent still checks in every 30 s while open and every 15 min in the background. Panel → device → **Sync now** forces a check-in.

## Enroll a factory-reset phone with the QR (production flow)

1. **Release build, signed with your own key** (see below) and upload it where phones can download it:
   `manush-mdm-backend/public/agent/manush-shield-agent.apk` → served at `https://<backend>/downloads/agent/manush-shield-agent.apk`.
2. **Backend env**
   ```env
   AGENT_API_BASE_URL=https://<backend>/api/v1
   AGENT_APK_URL=https://<backend>/downloads/agent/manush-shield-agent.apk
   AGENT_APK_SIGNATURE_CHECKSUM=<output of ./tool/apk_checksum.sh>
   ```
   Restart the backend. New agent enrollments now include a QR.
3. On the phone: factory reset → tap the welcome screen **6 times** → Wi-Fi → scan → Android downloads the agent, makes it device owner,
   and the agent enrolls itself with the code inside the QR.

## Release build

```bash
# once — keep this file and its passwords safe; losing it means re-enrolling every phone
"/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/keytool" -genkey -v \
  -keystore ~/manush-shield-release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias shield
```
`android/key.properties` (gitignored):
```properties
storeFile=/Users/<you>/manush-shield-release.jks
storePassword=…
keyAlias=shield
keyPassword=…
```
```bash
flutter build apk --release
./tool/apk_checksum.sh build/app/outputs/flutter-apk/app-release.apk   # → AGENT_APK_SIGNATURE_CHECKSUM
```
Bump `version:` in `pubspec.yaml` **and** `AgentConfig.versionName/versionCode` for every release.

### Updating the agent on enrolled phones (no USB, no re-enroll)

1. Build the new release (higher versionCode) and copy it to `manush-mdm-backend/public/agent/manush-shield-agent.apk`.
2. Panel → Apps → add `com.manush.shield.agent` ("Manush Shield agent") with **APK URL** = the download URL and **version code** = the new versionCode.
3. Add it to the policy as **Force installed**. Phones with an older agent download and install it silently at the next sync.
   Next releases: just update the version code in the catalog.

## Android versions

| Android | Status |
|---|---|
| 11+ | Full (location can be forced on) |
| 9–10 | Full, except location can't be switched on remotely — it is locked and reported |
| 8 | Works; kiosk options are basic |
| 7 | Basic (apps, permissions, restrictions, lock/wipe) |
| ≤ 6 | Not supported (`minSdk 24`) |

Android Go phones (e.g. realme C11 2021) support device owner but **not work profiles**.

## Not done yet (next milestones)

- Work-profile mode (agent as profile owner on personal phones)
- Duty-hours schedule for kiosk mode
- Reset-password command, Play Integrity in the agent
