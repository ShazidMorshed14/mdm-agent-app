import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shield_dpc/shield_dpc.dart';

import '../agent_store.dart';
import '../config.dart';

/// One setting that could not be applied — reported to the backend so the
/// panel shows the device as non-compliant with the reason.
class PolicyFailure {
  const PolicyFailure(this.key, this.error);

  final String key;
  final String error;

  Map<String, String> toJson() => {'key': key, 'error': error};
}

/// Applies the backend's AgentPolicy JSON (GET /agent/policy) with
/// DevicePolicyManager calls. Idempotent: running it twice changes nothing.
///
/// Mirrors manush-mdm-backend/src/modules/policies/agent-policy-compiler.ts.
class PolicyApplier {
  PolicyApplier(this.store);

  final AgentStore store;

  final List<PolicyFailure> _failures = [];

  /// Failure key the home screen looks for to show "Set a screen lock".
  static const screenLockKey = 'password.screenLock';

  /// Restriction name in the policy → Android UserManager key(s).
  static const _restrictions = <String, List<String>>{
    'developerOptionsDisabled': [UserRestriction.debuggingFeatures],
    'untrustedAppsBlocked': [
      UserRestriction.installUnknownSources,
      UserRestriction.installUnknownSourcesGlobally,
    ],
    'playProtectEnforced': [UserRestriction.ensureVerifyApps],
    'factoryResetDisabled': [UserRestriction.factoryReset],
    'safeBootDisabled': [UserRestriction.safeBoot],
    'addUserDisabled': [UserRestriction.addUser],
    'modifyAccountsDisabled': [UserRestriction.modifyAccounts],
    'usbFileTransferDisabled': [UserRestriction.usbFileTransfer],
    'mountPhysicalMediaDisabled': [UserRestriction.mountPhysicalMedia],
    'appsControlDisabled': [
      UserRestriction.appsControl,
      UserRestriction.uninstallApps,
    ],
    'bluetoothConfigDisabled': [UserRestriction.configBluetooth],
    'wifiConfigDisabled': [UserRestriction.configWifi],
  };

  /// [onStep] receives a human-readable step for the "Updating policies" loader.
  Future<List<PolicyFailure>> apply(
    Map<String, Object?> policy, {
    Future<void> Function(String step)? onStep,
  }) async {
    _failures.clear();
    Future<void> step(String text) async => onStep?.call(text);
    final status = await ShieldDpc.status();
    if (status['isDeviceOwner'] != true && status['isProfileOwner'] != true) {
      return [
        const PolicyFailure(
          'agent',
          'Manush Shield is not device owner — nothing can be enforced',
        ),
      ];
    }

    await step('Applying security settings');
    await _applyRestrictions(_map(policy['restrictions']));
    await _step(
      'camera',
      () => ShieldDpc.setCameraDisabled(policy['camera'] == 'DISABLED'),
    );
    await _step(
      'microphone',
      () => ShieldDpc.setMicrophoneDisabled(policy['microphone'] == 'DISABLED'),
    );
    await _step(
      'location',
      () => ShieldDpc.setLocationMode('${policy['location'] ?? 'ENFORCED'}'),
    );
    await _step(
      'defaultPermissionPolicy',
      () => ShieldDpc.setPermissionPolicy(
        '${policy['defaultPermissionPolicy'] ?? 'PROMPT'}',
      ),
    );

    final password = _map(policy['password']);
    await _step(
      'password',
      () => ShieldDpc.setPasswordPolicy(
        '${password['complexity'] ?? 'NONE'}',
        (password['maxInactivitySeconds'] as num?)?.toInt() ?? 0,
      ),
    );

    // Kiosk before anything slow (app downloads), so the user lands in it at once.
    // Ending a quarantine clears lock-task, so that has to come first.
    final quarantine = _map(policy['quarantine']);
    final quarantined = quarantine['active'] == true;
    if (!quarantined) await _applyQuarantine(quarantine);
    await _applyKiosk(policy, quarantined: quarantined);
    await _ensureScreenLock('${password['complexity'] ?? 'NONE'}');

    final update = _map(policy['systemUpdate']);
    await _step(
      'systemUpdate',
      () => ShieldDpc.setSystemUpdatePolicy(
        '${update['type'] ?? 'DEFAULT'}',
        startMinutes: (update['startMinutes'] as num?)?.toInt() ?? 120,
        endMinutes: (update['endMinutes'] as num?)?.toInt() ?? 300,
      ),
    );

    await step('Updating apps and permissions');
    await _applyApps(policy);
    if (quarantined) await _applyQuarantine(quarantine);
    await step('Finishing up');
    return List.unmodifiable(_failures);
  }

  // ─── restrictions ───

  Future<void> _applyRestrictions(Map<String, Object?> restrictions) async {
    for (final entry in _restrictions.entries) {
      final key = 'restrictions.${entry.key}';
      final enabled = restrictions[entry.key] == true;
      if (kDebugMode &&
          enabled &&
          AgentConfig.debugSkippedRestrictions.contains(key)) {
        // Keep USB debugging usable on the development phone.
        _failures.add(
          PolicyFailure(
            key,
            'Skipped in debug build (keeps adb / flutter run working)',
          ),
        );
        for (final r in entry.value) {
          await _quiet(() => ShieldDpc.setUserRestriction(r, false));
        }
        continue;
      }
      await _step(key, () async {
        for (final r in entry.value) {
          await ShieldDpc.setUserRestriction(r, enabled);
        }
      });
    }
    await _step(
      'restrictions.screenCaptureDisabled',
      () => ShieldDpc.setScreenCaptureDisabled(
        restrictions['screenCaptureDisabled'] == true,
      ),
    );
  }

  // ─── apps ───

  Future<void> _applyApps(Map<String, Object?> policy) async {
    final apps = ((policy['apps'] as List?) ?? [])
        .map((e) => Map<String, Object?>.from(e as Map))
        .toList();
    final blocked = <String>{
      ...((policy['blockedPackages'] as List?) ?? []).map((e) => '$e'),
      ...apps
          .where((a) => a['installType'] == 'BLOCKED')
          .map((a) => '${a['packageName']}'),
    };
    final allowed = apps
        .where((a) => a['installType'] != 'BLOCKED')
        .map((a) => '${a['packageName']}')
        .toSet();
    final allowlist = policy['appMode'] == 'ALLOWLIST';
    final self = '${(await ShieldDpc.status())['packageName']}';

    // 1. Install / update apps that have an APK (no managed Google Play here).
    // Runs in the background — the sync only starts it.
    final needed = <String>[];
    for (final app in apps) {
      if (await _ensureInstalled(app)) needed.add('${app['packageName']}');
    }
    await _step('apps.installs', () => ShieldDpc.keepInstalls(needed));
    await _reportFailedInstalls();

    // 2. Hide / unhide.
    final installed = await ShieldDpc.installedApps();
    final hiddenByAgent = await store.hiddenByAgent();
    for (final app in installed) {
      final pkg = '${app['packageName']}';
      if (pkg == self || AgentConfig.protectedPackages.contains(pkg)) continue;
      final isSystem = app['system'] == true;
      final isHidden = app['hidden'] == true;
      final shouldHide =
          blocked.contains(pkg) ||
          (allowlist && !isSystem && !allowed.contains(pkg));

      if (shouldHide && !isHidden) {
        await _step('apps.$pkg.hide', () async {
          if (await ShieldDpc.setAppHidden(pkg, true)) hiddenByAgent.add(pkg);
        });
      } else if (!shouldHide && isHidden && hiddenByAgent.contains(pkg)) {
        await _step('apps.$pkg.unhide', () async {
          if (await ShieldDpc.setAppHidden(pkg, false)) {
            hiddenByAgent.remove(pkg);
          }
        });
      } else if (shouldHide && isHidden) {
        hiddenByAgent.add(pkg);
      }
    }
    await store.saveHiddenByAgent(hiddenByAgent);

    // 3. Per-app controls for apps that are present.
    final present = installed
        .where((a) => a['hidden'] != true)
        .map((a) => '${a['packageName']}')
        .toSet();
    final previouslyBlocked = await store.uninstallBlocked();
    final nowBlocked = <String>{};
    final userControlDisabled = <String>[];
    final previouslyConfigured = await store.configuredPackages();
    final nowConfigured = <String>{};

    for (final app in apps) {
      final pkg = '${app['packageName']}';
      if (app['installType'] == 'BLOCKED' || !present.contains(pkg)) continue;

      final locked =
          app['userControlDisallowed'] == true ||
          app['installType'] == 'FORCE_INSTALLED';
      if (locked) {
        await _step(
          'apps.$pkg.uninstallBlocked',
          () => ShieldDpc.setUninstallBlocked(pkg, true),
        );
        nowBlocked.add(pkg);
      }
      if (app['userControlDisallowed'] == true) userControlDisabled.add(pkg);

      final defaultPolicy = app['defaultPermissionPolicy'];
      if (defaultPolicy is String) {
        await _step('apps.$pkg.permissions', () async {
          final failed = await ShieldDpc.setAllPermissions(pkg, defaultPolicy);
          if (failed.isNotEmpty) {
            throw StateError('Android refused: ${failed.join(', ')}');
          }
        });
      }
      for (final grant in (app['permissionGrants'] as List?) ?? []) {
        final g = Map<String, Object?>.from(grant as Map);
        final permission = '${g['permission']}';
        await _step('apps.$pkg.permission.$permission', () async {
          final ok = await ShieldDpc.setPermissionGrant(
            pkg,
            permission,
            '${g['policy']}',
          );
          if (!ok) throw StateError('Android refused the grant');
        });
      }

      final config = app['managedConfiguration'];
      if (config is Map && config.isNotEmpty) {
        await _step(
          'apps.$pkg.managedConfiguration',
          () => ShieldDpc.setApplicationRestrictions(
            pkg,
            Map<String, Object?>.from(config),
          ),
        );
        nowConfigured.add(pkg);
      }
    }

    for (final pkg in previouslyBlocked.difference(nowBlocked)) {
      await _quiet(() => ShieldDpc.setUninstallBlocked(pkg, false));
    }
    for (final pkg in previouslyConfigured.difference(nowConfigured)) {
      await _quiet(() => ShieldDpc.setApplicationRestrictions(pkg, {}));
    }
    await _step(
      'apps.userControlDisabled',
      () => ShieldDpc.setUserControlDisabledPackages(userControlDisabled),
    );
    await store.saveUninstallBlocked(nowBlocked);
    await store.saveConfiguredPackages(nowConfigured);
  }

  /// Downloads + silently installs an app's APK when it is missing or too old.
  /// True when the app still has to be installed / updated.
  Future<bool> _ensureInstalled(Map<String, Object?> app) async {
    const autoInstall = {
      'FORCE_INSTALLED',
      'PREINSTALLED',
      'REQUIRED_FOR_SETUP',
      'KIOSK',
    };
    final pkg = '${app['packageName']}';
    final url = app['apkUrl'];
    final installed = await ShieldDpc.installedVersionCode(pkg);
    final target = [
      (app['apkVersionCode'] as num?)?.toInt(),
      (app['minimumVersionCode'] as num?)?.toInt(),
    ].whereType<int>().fold<int?>(null, (a, b) => a == null || b > a ? b : a);

    final needsInstall =
        installed == null && autoInstall.contains(app['installType']);
    final needsUpdate =
        installed != null && target != null && installed < target;
    if (!needsInstall && !needsUpdate) return false;

    if (url is! String || url.isEmpty) {
      if (needsInstall) {
        _failures.add(
          PolicyFailure(
            'apps.$pkg.install',
            'Not installed and the app has no APK URL in the catalog',
          ),
        );
      } else {
        _failures.add(
          PolicyFailure(
            'apps.$pkg.update',
            'Version $installed < $target and no APK URL to update from',
          ),
        );
      }
      return false;
    }

    await _step(
      'apps.$pkg.install',
      () => ShieldDpc.enqueueInstall(
        packageName: pkg,
        url: url,
        label: '${app['title'] ?? pkg}',
        versionCode: target ?? 0,
        isUpdate: installed != null,
      ),
    );
    return true;
  }

  /// Background installs that failed → same list the panel shows for settings.
  Future<void> _reportFailedInstalls() async {
    try {
      for (final job in await ShieldDpc.installs()) {
        if (job['phase'] != 'FAILED') continue;
        _failures.add(
          PolicyFailure(
            'apps.${job['packageName']}.install',
            '${job['message'] ?? 'Install failed'}',
          ),
        );
      }
    } catch (_) {
      // the panel still gets the job list with the next check-in
    }
  }

  // ─── screen lock ───

  /// The policy only *requires* a lock — Android doesn't ask the user by itself.
  /// If the current lock is too weak: report it, and open "Set screen lock"
  /// (at most once an hour so the user isn't nagged on every sync).
  Future<void> _ensureScreenLock(String complexity) async {
    if (complexity == 'NONE') return;
    bool ok;
    try {
      ok = await ShieldDpc.isPasswordSufficient();
    } catch (_) {
      return;
    }
    if (ok) return;
    _failures.add(
      PolicyFailure(
        PolicyApplier.screenLockKey,
        'Screen lock not set or too weak — the user is asked to set one',
      ),
    );
    final last = await store.lastPasswordPrompt();
    if (last == null ||
        DateTime.now().difference(last) > const Duration(hours: 1)) {
      await store.saveLastPasswordPrompt(DateTime.now());
      try {
        await ShieldDpc.promptSetPassword();
      } catch (_) {}
    }
  }

  // ─── kiosk ───

  /// Kiosk = the agent is the home screen showing only the policy's allowed apps,
  /// locked with lock-task mode. Quarantine owns lock-task while it is active;
  /// kiosk comes back as soon as the device is released.
  Future<void> _applyKiosk(
    Map<String, Object?> policy, {
    required bool quarantined,
  }) async {
    final kiosk = _map(policy['kiosk']);
    final previous = await store.kiosk();
    if (quarantined) return;
    // Already the home screen (kiosk running, or prepared by the enrollment QR)?
    final dpc = await ShieldDpc.status();
    final isHome = dpc['kioskHomeEnabled'] == true;

    if (kiosk['enabled'] != true) {
      if (!previous.enabled && !isHome) return;
      await _step('kiosk', () async {
        await ShieldDpc.exitLockTask(); // unpin first, or Android falls back to screen pinning
        // Record it first: whatever happens next, the agent must not believe kiosk is on.
        await store.saveKiosk(KioskState.off);
        await ShieldDpc.setKiosk(enabled: false);
        await ShieldDpc.openNormalLauncher();
        // SyncEngine calls finishKioskExit() once this sync is completely done.
      });
      return;
    }

    final blocked = ((policy['blockedPackages'] as List?) ?? [])
        .map((e) => '$e')
        .toSet();
    final excluded = ((kiosk['excludedApps'] as List?) ?? [])
        .map((e) => '$e')
        .toSet();
    final self =
        '${(await ShieldDpc.status())['packageName']}'; // has its own tile
    final packages = ((policy['apps'] as List?) ?? [])
        .map((e) => Map<String, Object?>.from(e as Map))
        .where(
          (a) =>
              a['installType'] != 'BLOCKED' &&
              '${a['packageName']}' != self &&
              !excluded.contains('${a['packageName']}') &&
              !blocked.contains('${a['packageName']}'),
        )
        .map((a) => '${a['packageName']}')
        .toList();

    // Built-in apps by function: each phone finds its own Camera / Phone / … app.
    final functions = ((kiosk['builtInApps'] as List?) ?? [])
        .map((e) => '$e')
        .toList();
    if (functions.isNotEmpty) {
      try {
        final resolved = await ShieldDpc.resolveBuiltInApps(functions);
        for (final pkg in resolved.values) {
          if (!packages.contains(pkg) && !blocked.contains(pkg)) {
            packages.add(pkg);
          }
        }
        final missing = functions
            .where((f) => !resolved.containsKey(f))
            .toList();
        if (missing.isNotEmpty) {
          _failures.add(
            PolicyFailure(
              'kiosk.builtInApps',
              'No app on this phone for: ${missing.join(', ')}',
            ),
          );
        }
      } catch (e) {
        _failures.add(PolicyFailure('kiosk.builtInApps', '$e'));
      }
    }

    await _step('kiosk', () async {
      await ShieldDpc.setKiosk(
        enabled: true,
        packages: packages,
        settingsBlocked: kiosk['settingsBlocked'] != false,
        statusBarDisabled: kiosk['statusBarDisabled'] != false,
        powerButtonBlocked: kiosk['powerButtonBlocked'] == true,
        dataPanel: ((kiosk['quickSettings'] as List?) ?? []).contains(
          'INTERNET',
        ),
      );
      await store.saveKiosk(
        KioskState(
          enabled: true,
          packages: packages,
          settingsAllowed: kiosk['settingsBlocked'] == false,
          quickSettings: ((kiosk['quickSettings'] as List?) ?? [])
              .map((e) => '$e')
              .toList(),
        ),
      );
      // Go by what the phone is really doing, not by what we recorded: 1 = locked in kiosk.
      if (dpc['lockTaskState'] != 1) {
        await ShieldDpc.goHome(); // switch to the kiosk now
      }
    });
  }

  // ─── quarantine ───

  Future<void> _applyQuarantine(Map<String, Object?> quarantine) async {
    final previous = await store.status();
    final active = quarantine['active'] == true;
    if (active) {
      await _step(
        'quarantine',
        () => ShieldDpc.startQuarantine(
          kioskPackage: quarantine['kioskPackage'] as String?,
        ),
      );
    } else if (previous.quarantined) {
      await _step('quarantine', () => ShieldDpc.stopQuarantine());
    }
  }

  // ─── helpers ───

  Future<void> _step(String key, Future<void> Function() action) async {
    try {
      await action();
    } on PlatformException catch (e) {
      _failures.add(PolicyFailure(key, '${e.code}: ${e.message ?? ''}'.trim()));
    } catch (e) {
      _failures.add(PolicyFailure(key, '$e'));
    }
  }

  Future<void> _quiet(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {}
  }

  static Map<String, Object?> _map(Object? v) =>
      v is Map ? Map<String, Object?>.from(v) : const {};
}
