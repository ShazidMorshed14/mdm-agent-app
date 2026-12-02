import 'package:flutter/services.dart';

/// Android `UserManager` restriction keys used by the agent.
/// (The values are Android's own constant strings.)
abstract final class UserRestriction {
  static const debuggingFeatures =
      'no_debugging_features'; // developer options + USB debugging
  static const installUnknownSources = 'no_install_unknown_sources';
  static const installUnknownSourcesGlobally =
      'no_install_unknown_sources_globally'; // Android 10+
  static const ensureVerifyApps = 'ensure_verify_apps'; // Play Protect on
  static const factoryReset = 'no_factory_reset';
  static const safeBoot = 'no_safe_boot';
  static const addUser = 'no_add_user';
  static const modifyAccounts = 'no_modify_accounts';
  static const usbFileTransfer = 'no_usb_file_transfer';
  static const mountPhysicalMedia = 'no_physical_media';
  static const configBluetooth = 'no_config_bluetooth';
  static const configWifi = 'no_config_wifi';
  static const uninstallApps = 'no_uninstall_apps';
  static const appsControl = 'no_control_apps'; // App info: no uninstall / force stop / clear data / disable
}

/// Dart API of the Manush Shield device-policy plugin.
///
/// Every method throws a [PlatformException] when Android refuses (e.g. the
/// agent is not device owner, or the API needs a newer Android version).
abstract final class ShieldDpc {
  static const _channel = MethodChannel('manush.shield/dpc');

  static Future<T?> _call<T>(String method, [Map<String, Object?>? args]) =>
      _channel.invokeMethod<T>(method, args);

  // ─── Status / info ─────────────────────────────────────

  /// `{isDeviceOwner, isProfileOwner, isAdminActive, packageName, adminComponent, sdkInt,
  ///   lockTaskState (0 none · 1 locked · 2 pinned), agentUpdatedAt (epoch ms)}`
  static Future<Map<String, Object?>> status() async =>
      Map<String, Object?>.from(await _call<Map>('status') ?? const {});

  /// Build.* facts + battery percent.
  static Future<Map<String, Object?>> deviceInfo() async =>
      Map<String, Object?>.from(await _call<Map>('deviceInfo') ?? const {});

  /// Developer options / ADB / location state, active restrictions.
  static Future<Map<String, Object?>> complianceState() async =>
      Map<String, Object?>.from(
        await _call<Map>('complianceState') ?? const {},
      );

  /// Admin extras from QR provisioning: `{enrollment_code, api_base_url}` or null.
  static Future<Map<String, String>?> provisioningExtras() async {
    final raw = await _call<Map>('provisioningExtras');
    return raw == null ? null : Map<String, String>.from(raw);
  }

  static Future<void> clearProvisioningExtras() =>
      _call('clearProvisioningExtras');

  static Future<void> grantSelfPermissions() => _call('grantSelfPermissions');

  // ─── Restrictions ──────────────────────────────────────

  static Future<void> setUserRestriction(String key, bool enabled) =>
      _call('setUserRestriction', {'key': key, 'enabled': enabled});

  static Future<void> setCameraDisabled(bool disabled) =>
      _call('setCameraDisabled', {'disabled': disabled});

  static Future<void> setMicrophoneDisabled(bool disabled) =>
      _call('setMicrophoneDisabled', {'disabled': disabled});

  static Future<void> setScreenCaptureDisabled(bool disabled) =>
      _call('setScreenCaptureDisabled', {'disabled': disabled});

  /// `ENFORCED` | `DISABLED` | `USER_CHOICE`
  static Future<void> setLocationMode(String mode) =>
      _call('setLocationMode', {'mode': mode});

  /// complexity `NONE` | `LOW` | `MEDIUM` | `HIGH`
  static Future<void> setPasswordPolicy(
    String complexity,
    int maxInactivitySeconds,
  ) => _call('setPasswordPolicy', {
    'complexity': complexity,
    'maxInactivitySeconds': maxInactivitySeconds,
  });

  /// True when the current screen lock meets the policy's required strength.
  static Future<bool> isPasswordSufficient() async =>
      await _call<bool>('isPasswordSufficient') ?? true;

  /// Opens Android's "Set screen lock" screen.
  static Future<void> promptSetPassword() => _call('promptSetPassword');

  /// type `DEFAULT` | `AUTOMATIC` | `WINDOWED` | `POSTPONE`
  static Future<void> setSystemUpdatePolicy(
    String type, {
    int startMinutes = 120,
    int endMinutes = 300,
  }) => _call('setSystemUpdatePolicy', {
    'type': type,
    'startMinutes': startMinutes,
    'endMinutes': endMinutes,
  });

  // ─── Permissions ───────────────────────────────────────

  /// Default answer to runtime permission requests: `PROMPT` | `GRANT` | `DENY`.
  static Future<void> setPermissionPolicy(String policy) =>
      _call('setPermissionPolicy', {'policy': policy});

  /// Returns false when Android refused the grant.
  static Future<bool> setPermissionGrant(
    String packageName,
    String permission,
    String policy,
  ) async =>
      await _call<bool>('setPermissionGrant', {
        'packageName': packageName,
        'permission': permission,
        'policy': policy,
      }) ??
      false;

  /// Applies [policy] to every dangerous permission the app requests. Returns the ones that failed.
  static Future<List<String>> setAllPermissions(
    String packageName,
    String policy,
  ) async => List<String>.from(
    await _call<List>('setAllPermissions', {
          'packageName': packageName,
          'policy': policy,
        }) ??
        [],
  );

  // ─── Apps ──────────────────────────────────────────────

  /// `[{packageName, displayName, versionName, versionCode, system, launchable, hidden}]`
  static Future<List<Map<String, Object?>>> installedApps() async {
    final raw = await _call<List>('installedApps') ?? [];
    return raw.map((e) => Map<String, Object?>.from(e as Map)).toList();
  }

  static Future<int?> installedVersionCode(String packageName) =>
      _call<int>('installedVersionCode', {'packageName': packageName});

  /// Returns false when Android refused (e.g. app not installed).
  static Future<bool> setAppHidden(String packageName, bool hidden) async =>
      await _call<bool>('setAppHidden', {
        'packageName': packageName,
        'hidden': hidden,
      }) ??
      false;

  static Future<void> setUninstallBlocked(String packageName, bool blocked) =>
      _call('setUninstallBlocked', {
        'packageName': packageName,
        'blocked': blocked,
      });

  /// Android 11+: user can't force-stop / clear data of these apps.
  static Future<void> setUserControlDisabledPackages(List<String> packages) =>
      _call('setUserControlDisabledPackages', {'packages': packages});

  /// Managed configuration (String / int / bool values).
  static Future<void> setApplicationRestrictions(
    String packageName,
    Map<String, Object?> values,
  ) => _call('setApplicationRestrictions', {
    'packageName': packageName,
    'values': values,
  });

  /// Downloads and silently installs an app in the background. Returns at once;
  /// follow it with [installs].
  static Future<void> enqueueInstall({
    required String packageName,
    required String url,
    required String label,
    required int versionCode,
    required bool isUpdate,
  }) => _call('enqueueInstall', {
    'packageName': packageName,
    'url': url,
    'label': label,
    'versionCode': versionCode,
    'isUpdate': isUpdate,
  });

  /// Cancels waiting / failed installs of every other package.
  static Future<void> keepInstalls(List<String> packages) =>
      _call('keepInstalls', {'packages': packages});

  /// `[{packageName, label, versionCode, isUpdate, phase, percent?, downloadedBytes?,
  /// totalBytes?, message?, at, attempts, retryAt? (FAILED)}]` — phase: DOWNLOADING, INSTALLING, INSTALLED, FAILED.
  static Future<List<Map<String, Object?>>> installs() async {
    final raw = await _call<List>('installs') ?? [];
    return raw.map((e) => Map<String, Object?>.from(e as Map)).toList();
  }

  /// Tries a FAILED install again right away (Retry button). False if there is
  /// no failed job for [packageName].
  static Future<bool> retryInstall(String packageName) async =>
      await _call<bool>('retryInstall', {'packageName': packageName}) ?? false;

  /// Sets the home and/or lock-screen wallpaper from image bytes (JPEG / PNG).
  static Future<void> setWallpaper(
    Uint8List bytes, {
    bool home = true,
    bool lock = true,
  }) => _call('setWallpaper', {'bytes': bytes, 'home': home, 'lock': lock});

  /// Puts the whole phone in dark mode. Returns false when this Android build
  /// doesn't let apps change it (it's reserved for system apps on many phones).
  static Future<bool> enableDarkMode() async =>
      await _call<bool>('enableDarkMode') ?? false;

  // ─── Device commands ───────────────────────────────────

  static Future<void> lockNow() => _call('lockNow');
  static Future<void> reboot() => _call('reboot');

  /// FACTORY RESET. Irreversible.
  static Future<void> wipe({String? reason}) =>
      _call('wipe', {'reason': reason});

  /// Lock-screen text (lost mode). null clears it.
  static Future<void> setLockScreenMessage(String? message) =>
      _call('setLockScreenMessage', {'message': message});

  /// Android 9+.
  static Future<bool> clearAppData(String packageName) async =>
      await _call<bool>('clearAppData', {'packageName': packageName}) ?? false;

  // ─── Quarantine ────────────────────────────────────────

  /// Pins the phone to [kioskPackage] (or to the agent itself). Returns the pinned package.
  static Future<String?> startQuarantine({String? kioskPackage}) =>
      _call<String>('startQuarantine', {'kioskPackage': kioskPackage});

  static Future<void> stopQuarantine() => _call('stopQuarantine');

  // ─── Policy-update notification ───────────────────────

  /// state: `progress` (ongoing, with [text] as the current step) · `done` · `clear`.
  static Future<void> updateNotification(String state, {String text = ''}) =>
      _call('updateNotification', {'state': state, 'text': text});

  // ─── Kiosk ─────────────────────────────────────────────

  /// Kiosk on: agent = home screen, lock-task with [packages]. Off: back to normal.
  static Future<void> setKiosk({
    required bool enabled,
    List<String> packages = const [],
    bool settingsBlocked = true,
    bool statusBarDisabled = true,
    bool powerButtonBlocked = false,
    bool dataPanel = false,
  }) => _call('setKiosk', {
    'enabled': enabled,
    'packages': packages,
    'settingsBlocked': settingsBlocked,
    'statusBarDisabled': statusBarDisabled,
    'powerButtonBlocked': powerButtonBlocked,
    'dataPanel': dataPanel,
  });

  /// Pins the kiosk screen (call while it is in front).
  static Future<void> startKioskLockTask() => _call('startKioskLockTask');

  /// Leaves lock-task / screen pinning for the agent's own screen (must be in front).
  static Future<void> exitLockTask() => _call('exitLockTask');

  /// Leaves the agent for the phone's normal launcher.
  static Future<void> openNormalLauncher() => _call('openNormalLauncher');

  /// Last step of leaving kiosk. May close the agent's own screen: call it when nothing is left to do.
  static Future<void> finishKioskExit() => _call('finishKioskExit');

  /// Opens the phone's home screen.
  static Future<void> goHome() => _call('goHome');

  /// `[{packageName, label, icon (PNG bytes)}]` for the packages that can be opened.
  static Future<List<Map<String, Object?>>> launchableApps(
    List<String> packages,
  ) async {
    final raw =
        await _call<List>('launchableApps', {'packages': packages}) ?? [];
    return raw.map((e) => Map<String, Object?>.from(e as Map)).toList();
  }

  /// Kiosk built-in apps: `{CAMERA: com.oplus.camera, PHONE: …}` for THIS phone.
  static Future<Map<String, String>> resolveBuiltInApps(
    List<String> functions,
  ) async {
    final raw = await _call<Map>('resolveBuiltInApps', {
      'functions': functions,
    });
    return raw == null ? {} : Map<String, String>.from(raw);
  }

  /// State of the kiosk's own quick settings: `{wifi, bluetooth, location, volume, brightness}`.
  static Future<Map<String, Object?>> quickSettings() async =>
      Map<String, Object?>.from(await _call<Map>('quickSettings') ?? const {});

  /// `WIFI|BLUETOOTH|LOCATION {on}` · `VOLUME {stream, level 0–1}` · `BRIGHTNESS {level 0–1, auto}`.
  static Future<void> setQuickSetting(
    String kind,
    Map<String, Object?> value,
  ) => _call('setQuickSetting', {'kind': kind, ...value});

  /// `[{ssid, level 0–3, secured, supported, saved}]`, strongest first.
  static Future<List<Map<String, Object?>>> scanWifi() async {
    final raw = await _call<List>('scanWifi') ?? [];
    return raw.map((e) => Map<String, Object?>.from(e as Map)).toList();
  }

  static Future<void> connectWifi(String ssid, {String? password}) =>
      _call('connectWifi', {'ssid': ssid, 'password': password});

  /// Opens the Settings app (only where the policy allows it): `WIFI` | `INTERNET` | `BLUETOOTH` | `LOCATION` | `VOLUME` | `SETTINGS`.
  static Future<void> openSettingsShortcut(String kind) =>
      _call('openSettingsShortcut', {'kind': kind});

  static Future<void> launchApp(String packageName) =>
      _call('launchApp', {'packageName': packageName});

  // ─── Development ───────────────────────────────────────

  /// Removes device-owner rights. Only call from debug builds.
  static Future<void> clearDeviceOwner() => _call('clearDeviceOwner');
}
