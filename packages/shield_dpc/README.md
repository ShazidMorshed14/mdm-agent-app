# shield_dpc

Local Flutter plugin: the Manush Shield agent's bridge to Android's device-policy APIs
(`DevicePolicyManager`, `UserManager`, `PackageInstaller`).

- Dart API: `lib/shield_dpc.dart` — the only thing the app imports.
- Kotlin: `android/src/main/kotlin/com/manush/shield/dpc/`
  - `Dpc.kt` — every policy call (restrictions, permissions, apps, commands, quarantine)
  - `ShieldDpcPlugin.kt` — method channel `manush.shield/dpc` → `Dpc`
  - `ShieldAdminReceiver.kt` — the device-admin component (`com.manush.shield.agent/com.manush.shield.dpc.ShieldAdminReceiver`)
  - `ProvisioningActivities.kt` — Android 12+ QR provisioning screens
  - `AppInstaller.kt` — silent APK installs

Adding a feature: a method in `Dpc.kt`, a `"name" ->` line in `ShieldDpcPlugin.kt`, a static method in `shield_dpc.dart`.
