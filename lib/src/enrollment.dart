import 'package:flutter/foundation.dart';
import 'package:shield_dpc/shield_dpc.dart';

import 'agent_store.dart';
import 'api/agent_api.dart';
import 'config.dart';
import 'sync/background.dart';

/// Enroll with the backend (code → device credentials), and the reverse.
class Enrollment {
  Enrollment([AgentStore? store]) : store = store ?? AgentStore();

  final AgentStore store;

  /// What the agent is on this phone, or null when it can't manage anything yet.
  Future<String?> managementMode() async {
    final status = await ShieldDpc.status();
    if (status['isDeviceOwner'] == true) return 'FULLY_MANAGED';
    if (status['isProfileOwner'] == true) return 'WORK_PROFILE';
    return null;
  }

  /// QR provisioning puts `{enrollment_code, api_base_url}` in the admin extras.
  Future<({String? code, String? serverUrl})> provisioningHint() async {
    final extras = await ShieldDpc.provisioningExtras();
    return (
      code: extras?['enrollment_code'],
      serverUrl: extras?['api_base_url'],
    );
  }

  Future<AgentCredentials> enroll({
    required String serverUrl,
    required String code,
  }) async {
    final mode = await managementMode();
    if (mode == null) {
      throw AgentApiException(
        0,
        'Manush Shield is not the device owner yet. Enroll with the QR on a factory-reset phone, '
        'or run: adb shell dpm set-device-owner com.manush.shield.agent/com.manush.shield.dpc.ShieldAdminReceiver',
      );
    }
    await ShieldDpc.grantSelfPermissions();

    final api = AgentApi(serverUrl);
    final device = await ShieldDpc.deviceInfo();
    final data = await api.enroll(
      enrollmentCode: code.trim(),
      managementMode: mode,
      device: {
        ...Map.fromEntries(device.entries.where((e) => e.value != null)),
        'agentVersionName': AgentConfig.versionName,
        'agentVersionCode': AgentConfig.versionCode,
      },
    );

    final creds = AgentCredentials(
      serverUrl: api.baseUrl,
      deviceUid: '${data['deviceUid']}',
      deviceSecret: '${data['deviceSecret']}',
      organization: '${data['organization'] ?? ''}',
      managementMode: mode,
      label: data['label'] as String?,
      assignedTo: data['assignedTo'] as String?,
    );
    await store.saveCredentials(creds);
    await ShieldDpc.clearProvisioningExtras();
    await BackgroundSync.schedule();
    return creds; // the first sync applies the policy, including its wallpaper
  }

  /// DEBUG BUILDS ONLY: undo everything the agent changed and give up device
  /// owner, so the development phone is back to normal (no factory reset).
  Future<void> releaseForDevelopment() async {
    if (!kDebugMode) {
      throw StateError('Release is only available in debug builds');
    }
    Future<void> quiet(Future<void> Function() f) async {
      try {
        await f();
      } catch (_) {}
    }

    for (final pkg in await store.hiddenByAgent()) {
      await quiet(() => ShieldDpc.setAppHidden(pkg, false));
    }
    for (final pkg in await store.uninstallBlocked()) {
      await quiet(() => ShieldDpc.setUninstallBlocked(pkg, false));
    }
    for (final pkg in await store.configuredPackages()) {
      await quiet(() => ShieldDpc.setApplicationRestrictions(pkg, {}));
    }
    const restrictions = [
      UserRestriction.debuggingFeatures,
      UserRestriction.installUnknownSources,
      UserRestriction.installUnknownSourcesGlobally,
      UserRestriction.ensureVerifyApps,
      UserRestriction.factoryReset,
      UserRestriction.safeBoot,
      UserRestriction.addUser,
      UserRestriction.modifyAccounts,
      UserRestriction.usbFileTransfer,
      UserRestriction.mountPhysicalMedia,
      UserRestriction.configBluetooth,
      UserRestriction.configWifi,
      UserRestriction.appsControl,
      UserRestriction.uninstallApps,
      'no_config_location',
      'no_unmute_microphone',
    ];
    for (final r in restrictions) {
      await quiet(() => ShieldDpc.setUserRestriction(r, false));
    }
    await quiet(() => ShieldDpc.setCameraDisabled(false));
    await quiet(() => ShieldDpc.setScreenCaptureDisabled(false));
    await quiet(() => ShieldDpc.setPermissionPolicy('PROMPT'));
    await quiet(() => ShieldDpc.setPasswordPolicy('NONE', 0));
    await quiet(() => ShieldDpc.setSystemUpdatePolicy('DEFAULT'));
    await quiet(() => ShieldDpc.setUserControlDisabledPackages([]));
    await quiet(() => ShieldDpc.setLockScreenMessage(null));
    await quiet(() => ShieldDpc.stopQuarantine());
    await quiet(() => ShieldDpc.setKiosk(enabled: false));
    await quiet(() => ShieldDpc.finishKioskExit());

    await BackgroundSync.cancel();
    await store.clear();
    await ShieldDpc.clearDeviceOwner();
  }
}
