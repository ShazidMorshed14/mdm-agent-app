import 'package:flutter/foundation.dart';

/// App-wide constants.
abstract final class AgentConfig {
  static const appName = 'Manush Shield';

  /// Must match pubspec.yaml `version: x.y.z+N` (sent to the backend at check-in).
  static const versionName = '1.18.0';
  static const versionCode = 19;

  /// Server prefilled on the enrollment screen.
  /// In development: `adb reverse tcp:3340 tcp:3340` makes the phone's localhost
  /// reach the backend on your Mac over USB.
  static const defaultServerUrl = kDebugMode
      ? 'http://localhost:3340/api/v1'
      : '';

  /// Organization wallpaper for every enrolled phone (home + lock screen), set at the first sync.
  static const enrolledWallpaperAsset = 'assets/wallpaper/enrolled.jpg';

  /// Bump when you replace the built-in image, so enrolled phones re-apply it.
  static const wallpaperAssetVersion = 2;

  /// Background check-in (Android's minimum for periodic work is 15 minutes).
  static const backgroundInterval = Duration(minutes: 15);

  /// Check-in while the agent's screen is open.
  static const foregroundInterval = Duration(seconds: 30);

  static const httpTimeout = Duration(seconds: 25);

  /// Send the full installed-app list at least this often even if it didn't change.
  static const inventoryRefresh = Duration(hours: 12);

  /// Never hidden, whatever the policy says — hiding them breaks the phone.
  static const protectedPackages = <String>{
    'android',
    'com.android.systemui',
    'com.android.settings',
    'com.android.phone',
    'com.android.providers.settings',
    'com.android.providers.telephony',
    'com.google.android.gms',
    'com.google.android.gsf',
    'com.android.shell',
  };

  /// Restrictions skipped in debug builds so `flutter run` / adb keep working
  /// on the development phone. Release builds apply everything.
  static const debugSkippedRestrictions = <String>{
    'restrictions.developerOptionsDisabled',
    'restrictions.playProtectEnforced',
  };
}
