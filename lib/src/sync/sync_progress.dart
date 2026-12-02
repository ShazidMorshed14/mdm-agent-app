import 'package:flutter/foundation.dart';
import 'package:shield_dpc/shield_dpc.dart';

/// What the "Updating device policies" loader shows.
@immutable
class PolicyUpdateState {
  const PolicyUpdateState({
    required this.step,
    this.done = false,
    this.issues = 0,
  });

  final String step;
  final bool done;

  /// Settings that couldn't be applied (shown in the "done" message).
  final int issues;
}

/// Progress of a real policy update (not routine check-ins). Drives:
///  • the full-screen loader in the app (when the agent is on screen), and
///  • the "Updating device policies…" notification (always).
///
/// Each isolate has its own notifier; the background isolate has no UI, so
/// there only the notification is visible.
abstract final class SyncProgress {
  static final ValueNotifier<PolicyUpdateState?> state = ValueNotifier(null);

  static DateTime? _startedAt;

  /// Long enough to read, short enough not to be in the way.
  static const _minVisible = Duration(milliseconds: 1600);
  static const _doneVisible = Duration(milliseconds: 1300);

  static bool get active => state.value != null && !state.value!.done;

  static Future<void> begin(String step) async {
    _startedAt = DateTime.now();
    state.value = PolicyUpdateState(step: step);
    await _notify('progress', step);
  }

  static Future<void> step(String step) async {
    if (!active) return;
    state.value = PolicyUpdateState(step: step);
    await _notify('progress', step);
  }

  static Future<void> finish({int issues = 0}) async {
    if (state.value == null) return;
    final shown = DateTime.now().difference(_startedAt ?? DateTime.now());
    if (shown < _minVisible) await Future<void>.delayed(_minVisible - shown);
    state.value = PolicyUpdateState(step: '', done: true, issues: issues);
    await _notify(
      'done',
      issues == 0
          ? 'Your device is up to date.'
          : '$issues setting${issues == 1 ? '' : 's'} couldn’t be applied — your administrator can see why.',
    );
    await Future<void>.delayed(_doneVisible);
    state.value = null;
  }

  /// Sync failed half-way: hide the loader and the notification.
  static Future<void> cancel() async {
    if (state.value == null) return;
    state.value = null;
    await _notify('clear', '');
  }

  static Future<void> _notify(String what, String text) async {
    try {
      await ShieldDpc.updateNotification(what, text: text);
    } catch (_) {
      // Notifications are a nicety — never fail a sync over them.
    }
  }
}
