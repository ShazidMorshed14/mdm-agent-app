import 'package:flutter/services.dart';
import 'package:shield_dpc/shield_dpc.dart';

import '../api/agent_api.dart';

/// Runs remote commands from the check-in response and reports each result.
/// Types match the backend's DeviceCommandType enum.
class CommandRunner {
  CommandRunner(this.api);

  final AgentApi api;

  /// Returns a short log line per command (shown on the home screen).
  Future<List<String>> runAll(List<Map<String, Object?>> commands) async {
    final log = <String>[];
    for (final command in commands) {
      log.add(await _run(command));
    }
    return log;
  }

  Future<String> _run(Map<String, Object?> command) async {
    final uid = '${command['uid']}';
    final type = '${command['type']}';
    final payload = command['payload'] is Map
        ? Map<String, Object?>.from(command['payload'] as Map)
        : <String, Object?>{};

    // These never return (or the device can't report afterwards) — report first.
    if (type == 'REBOOT') {
      await _report(uid, true);
      await ShieldDpc.reboot();
      return 'REBOOT';
    }
    if (type == 'WIPE') {
      // The backend already marked this device deleted when it handed out the command.
      try {
        await ShieldDpc.wipe(reason: payload['lostMessage'] as String?);
      } catch (_) {
        // Some Android builds reject the reason text — retry without it.
        await ShieldDpc.wipe();
      }
      return 'WIPE';
    }

    try {
      switch (type) {
        case 'LOCK':
          await ShieldDpc.lockNow();
        case 'START_LOST_MODE':
          final parts = [
            payload['lostMessage'],
            if (payload['lostPhoneNumber'] != null)
              'Call ${payload['lostPhoneNumber']}',
            if (payload['lostEmailAddress'] != null)
              '${payload['lostEmailAddress']}',
          ].whereType<String>().where((s) => s.isNotEmpty);
          await ShieldDpc.setLockScreenMessage(parts.join(' · '));
          await ShieldDpc.lockNow();
        case 'STOP_LOST_MODE':
          await ShieldDpc.setLockScreenMessage(null);
        case 'CLEAR_APP_DATA':
          final failed = <String>[];
          for (final pkg in (payload['packageNames'] as List?) ?? []) {
            if (!await ShieldDpc.clearAppData('$pkg')) failed.add('$pkg');
          }
          if (failed.isNotEmpty) {
            throw StateError('Could not clear: ${failed.join(', ')}');
          }
        default:
          throw UnsupportedError(
            '$type is not supported by this agent version',
          );
      }
      await _report(uid, true);
      return '$type ✓';
    } on PlatformException catch (e) {
      await _report(uid, false, '${e.code}: ${e.message}');
      return '$type ✗ ${e.message}';
    } catch (e) {
      await _report(uid, false, '$e');
      return '$type ✗ $e';
    }
  }

  Future<void> _report(String uid, bool success, [String? error]) async {
    try {
      await api.commandResult(uid, success: success, error: error);
    } catch (_) {
      // The command stays PENDING on the server and is handed out again next check-in.
    }
  }
}
