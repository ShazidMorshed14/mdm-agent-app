import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:geolocator/geolocator.dart';
import 'package:shield_dpc/shield_dpc.dart';

import '../agent_store.dart';
import '../api/agent_api.dart';
import '../config.dart';
import '../policy/policy_applier.dart';
import 'command_runner.dart';
import 'sync_progress.dart';

enum SyncOutcome { ok, notEnrolled, busy, removed, failed }

/// One full round with the backend. Runs from the UI (every 30 s while the
/// screen is open, or "Sync now") and from the background worker (every 15 min).
///
///   1. check-in: device info, compliance state, app inventory, last policy result
///   2. GET /agent/policy → apply with DevicePolicyManager
///   3. report the applied version + failures
///   4. run pending commands, report each
///   5. upload a location fix (with the mock flag)
class SyncEngine {
  SyncEngine([AgentStore? store]) : store = store ?? AgentStore();

  final AgentStore store;

  /// [waitIfBusy]: a push arrived while another sync runs — wait for it to
  /// finish and run again, so the change behind the push isn't missed.
  Future<SyncOutcome> run({
    String reason = 'manual',
    bool waitIfBusy = false,
  }) async {
    final creds = await store.credentials();
    if (creds == null) return SyncOutcome.notEnrolled;
    var locked = await store.tryLock(_lockTtl);
    for (var attempt = 0; !locked && waitIfBusy && attempt < 12; attempt++) {
      await Future<void>.delayed(const Duration(seconds: 5));
      locked = await store.tryLock(_lockTtl);
    }
    if (!locked) return SyncOutcome.busy;
    // Short lock, renewed while we live: if Android kills this isolate mid-sync,
    // the next sync waits seconds instead of minutes.
    final heartbeat = Timer.periodic(
      const Duration(seconds: 8),
      (_) => store.renewLock(_lockTtl),
    );

    final api = AgentApi.forDevice(creds);
    final previous = await store.status();
    try {
      final reported = await store.reportedPolicyVersion();
      final firstSync = reported == null;
      if (firstSync) await SyncProgress.begin('Setting up your device');

      // ── 0. organization look: dark mode + the default wallpaper ──
      final darkMode = await _ensureDarkMode();
      await _ensureDefaultWallpaper();

      // ── 1. check-in ──
      final device = await ShieldDpc.deviceInfo();
      final state = await ShieldDpc.complianceState();
      final installs = await ShieldDpc.installs();
      final inventory = await _inventoryIfChanged();
      final pushToken = await store.pushToken();

      final response = await api.checkin({
        'device': {
          ..._clean(device),
          'agentVersionName': AgentConfig.versionName,
          'agentVersionCode': AgentConfig.versionCode,
        },
        'state': {
          ...state,
          'syncReason': reason,
          'darkMode': darkMode,
          'debugBuild': kDebugMode,
          'installs': installs,
        },
        'apps': ?inventory,
        'pushToken': ?pushToken,
      });

      // WIPE first: the server retires the device the moment it hands WIPE out,
      // so any further request (policy, results) would be refused.
      final pending = ((response['commands'] as List?) ?? [])
          .map((e) => Map<String, Object?>.from(e as Map))
          .toList();
      final wipe = pending.where((c) => c['type'] == 'WIPE').toList();
      if (wipe.isNotEmpty) {
        await CommandRunner(api).runAll(wipe);
        return SyncOutcome.ok; // not reached — the phone is resetting
      }

      if (state['isDeviceOwner'] != true &&
          creds.managementMode == 'FULLY_MANAGED') {
        await _quietEvent(api, 'OTHER', {
          'reason': 'Agent is no longer device owner',
        });
      }

      // ── 2–3. policy ──
      final desiredVersion = (response['policyVersion'] as num?)?.toInt() ?? 1;
      // A real policy change (not a routine check-in): show the loader + notification.
      final isUpdate = reported != desiredVersion;
      if (isUpdate && !firstSync) {
        await SyncProgress.begin('Downloading the new policy');
      }
      final policy = await api.policy();
      final failures = await PolicyApplier(store)
          .apply(policy, onStep: isUpdate ? SyncProgress.step : null);
      final failureJson = failures.map((f) => f.toJson()).toList();
      // Applying the policy may have hidden / unhidden / installed apps — send the
      // fresh app list now so the panel shows the result immediately.
      final afterApply = await _inventoryIfChanged();
      if (afterApply != null ||
          reported != desiredVersion ||
          !listEquals(_keys(failureJson), _keys(previous.failures))) {
        await api.checkin({
          'appliedPolicyVersion': desiredVersion,
          'policyFailures': failureJson,
          'apps': ?afterApply,
        });
        await store.saveReportedPolicyVersion(desiredVersion);
      }
      if (isUpdate) await SyncProgress.finish(issues: failures.length);

      // ── 4. commands ──
      final commandLog = await CommandRunner(api).runAll(pending);

      // ── 5. location ──
      if (policy['location'] != 'DISABLED') await _reportLocation(api);

      final quarantine = policy['quarantine'] is Map
          ? Map<String, Object?>.from(policy['quarantine'] as Map)
          : {};
      await store.saveStatus(
        SyncStatus(
          lastSyncAt: DateTime.now(),
          appliedPolicyVersion: desiredVersion,
          failures: failureJson,
          quarantined: quarantine['active'] == true,
          quarantineReason: quarantine['reason'] as String?,
          lastCommands: commandLog.isEmpty ? previous.lastCommands : commandLog,
        ),
      );
      return SyncOutcome.ok;
    } on AgentApiException catch (e) {
      if (e.isUnauthorized) {
        await store.saveStatus(
          SyncStatus(
            lastSyncAt: previous.lastSyncAt,
            lastError:
                'This device was removed from Manush Shield on the server.',
            appliedPolicyVersion: previous.appliedPolicyVersion,
          ),
        );
        return SyncOutcome.removed;
      }
      await _saveError(previous, e.toString());
      return SyncOutcome.failed;
    } catch (e) {
      await _saveError(previous, '$e');
      return SyncOutcome.failed;
    } finally {
      if (SyncProgress.active) await SyncProgress.cancel();
      heartbeat.cancel();
      await store.unlock();
      await _finishKioskExit();
    }
  }

  static const _lockTtl = Duration(seconds: 25);

  /// Kiosk was switched off: now that the sync is over, drop the kiosk home screen.
  Future<void> _finishKioskExit() async {
    try {
      if ((await store.kiosk()).enabled) return;
      // Not enrolled into a policy yet (kiosk prepared by the QR): keep it.
      if (await store.reportedPolicyVersion() == null) return;
      if ((await ShieldDpc.status())['kioskHomeEnabled'] != true) return;
      await ShieldDpc.finishKioskExit();
    } catch (e) {
      debugPrint('Kiosk exit not finished: $e');
    }
  }

  /// Dark mode for the whole phone: "on", or "unsupported" when this Android
  /// build reserves the switch for system apps. Never fails the sync.
  Future<String> _ensureDarkMode() async {
    try {
      return await ShieldDpc.enableDarkMode() ? 'on' : 'unsupported';
    } catch (_) {
      return 'unsupported';
    }
  }

  /// The organization wallpaper built into the agent (assets/wallpaper/enrolled.jpg),
  /// set once per image version on home + lock screen.
  Future<void> _ensureDefaultWallpaper() async {
    final key = 'builtin:${AgentConfig.wallpaperAssetVersion}';
    if (await store.appliedWallpaper() == key) return;
    try {
      final data = await rootBundle.load(AgentConfig.enrolledWallpaperAsset);
      await ShieldDpc.setWallpaper(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      await store.saveAppliedWallpaper(key);
    } catch (e) {
      debugPrint('Wallpaper not set: $e');
    }
  }

  /// Full app list only when it changed (or every 12 h) — keeps check-ins small.
  Future<List<Map<String, Object?>>?> _inventoryIfChanged() async {
    final apps = await ShieldDpc.installedApps();
    final rows =
        apps
            .map(
              (a) => {
                'packageName': a['packageName'],
                'displayName': a['displayName'],
                'versionName': a['versionName'],
                'versionCode': a['versionCode'],
                'system': a['system'],
                'hidden': a['hidden'],
              },
            )
            .toList()
          ..sort(
            (a, b) => '${a['packageName']}'.compareTo('${b['packageName']}'),
          );
    final hash = _fnv1a(
      rows
          .map((r) => '${r['packageName']}:${r['versionCode']}:${r['hidden']}')
          .join('|'),
    );
    final lastHash = await store.inventoryHash();
    final lastAt = await store.inventoryAt();
    final stale =
        lastAt == null ||
        DateTime.now().difference(lastAt) > AgentConfig.inventoryRefresh;
    if (hash == lastHash && !stale) return null;
    await store.saveInventory(hash);
    return rows;
  }

  Future<void> _reportLocation(AgentApi api) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return;
      final permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        await ShieldDpc.grantSelfPermissions();
        return;
      }
      Position? fix;
      try {
        fix = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 20),
          ),
        );
      } catch (_) {
        fix = await Geolocator.getLastKnownPosition();
      }
      if (fix == null) return;
      await api.submitLocations([
        {
          'latitude': fix.latitude,
          'longitude': fix.longitude,
          'accuracy': fix.accuracy,
          if (fix.speed >= 0) 'speed': fix.speed,
          'isMocked': fix.isMocked,
          'recordedAt': fix.timestamp.toUtc().toIso8601String(),
        },
      ]);
    } catch (e) {
      debugPrint('Location report failed: $e');
    }
  }

  Future<void> _quietEvent(
    AgentApi api,
    String type,
    Map<String, Object?> details,
  ) async {
    try {
      await api.securityEvent(type, details);
    } catch (_) {}
  }

  Future<void> _saveError(SyncStatus previous, String error) =>
      store.saveStatus(
        SyncStatus(
          lastSyncAt: previous.lastSyncAt,
          lastError: error,
          appliedPolicyVersion: previous.appliedPolicyVersion,
          failures: previous.failures,
          quarantined: previous.quarantined,
          quarantineReason: previous.quarantineReason,
          lastCommands: previous.lastCommands,
        ),
      );

  /// Stable across runs and isolates (String.hashCode is not guaranteed to be).
  static String _fnv1a(String input) {
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(input)) {
      hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16);
  }

  static List<String> _keys(List<Map<String, String>> failures) =>
      failures.map((f) => f['key'] ?? '').toList()..sort();

  static Map<String, Object?> _clean(Map<String, Object?> m) =>
      Map.fromEntries(m.entries.where((e) => e.value != null));
}
