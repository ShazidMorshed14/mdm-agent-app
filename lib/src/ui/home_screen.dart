import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shield_dpc/shield_dpc.dart';

import '../agent_store.dart';
import '../config.dart';
import '../enrollment.dart';
import '../policy/policy_applier.dart';
import '../sync/sync_engine.dart';
import '../sync/sync_progress.dart';
import 'alerts.dart';
import 'app_installs.dart';
import 'kiosk_screen.dart';
import 'theme.dart';

/// Status screen of an enrolled phone. Syncs every 30 s while it is open.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.onReleased});

  final VoidCallback onReleased;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _store = AgentStore();
  final _engine = SyncEngine();
  AgentCredentials? _creds;
  SyncStatus _status = const SyncStatus();
  KioskState _kiosk = KioskState.off;

  /// Kiosk: the status page is opened by long-pressing the organization name.
  bool _showStatus = false;
  Map<String, Object?> _state = const {};
  Map<String, Object?> _dpc = const {};
  bool _syncing = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Kiosk is applied mid-sync: switch screens under the loader, not after it.
    SyncProgress.state.addListener(_refresh);
    _refresh();
    _sync();
    _timer = Timer.periodic(AgentConfig.foregroundInterval, (_) => _sync());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _sync();
  }

  @override
  void dispose() {
    _timer?.cancel();
    SyncProgress.state.removeListener(_refresh);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _refresh() async {
    final creds = await _store.credentials();
    final status = await _store.status();
    final kiosk = await _store.kiosk();
    final state = await ShieldDpc.complianceState();
    final dpc = await ShieldDpc.status();
    // Kiosk / quarantine just ended but the screen is still pinned (or fell back to
    // Android's "screen pinning") — unpin it.
    if (!kiosk.enabled &&
        !status.quarantined &&
        (dpc['lockTaskState'] as int? ?? 0) != 0) {
      try {
        await ShieldDpc.exitLockTask();
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _dpc = dpc;
      _creds = creds;
      _status = status;
      _kiosk = kiosk;
      if (!kiosk.enabled) _showStatus = false;
      _state = state;
    });
  }

  Future<void> _sync() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    await _engine.run(reason: 'foreground');
    await _refresh();
    if (mounted) setState(() => _syncing = false);
  }

  /// Debug builds only: unpin locally when the server can't be reached.
  /// The next successful sync re-applies whatever the server says.
  Future<void> _debugExitQuarantine() async {
    try {
      await ShieldDpc.stopQuarantine();
    } catch (_) {}
    final s = _status;
    await _store.saveStatus(
      SyncStatus(
        lastSyncAt: s.lastSyncAt,
        lastError: s.lastError,
        appliedPolicyVersion: s.appliedPolicyVersion,
        failures: s.failures,
        quarantined: false,
        lastCommands: s.lastCommands,
      ),
    );
    await _refresh();
  }

  Future<void> _release() async {
    final ok = await showShieldDialog(
      context,
      tone: AlertTone.warning,
      icon: Icons.lock_open_rounded,
      title: 'Release this phone?',
      message:
          'Development only. Removes every restriction, unhides apps and gives up device-owner control. '
          'The device stays in the panel until you remove it there.',
      confirmLabel: 'Release',
    );
    if (!ok) return;
    await Enrollment(_store).releaseForDevelopment();
    widget.onReleased();
  }

  static String _dateTime(Object? epochMs) {
    if (epochMs is! int || epochMs <= 0) return '—';
    final t = DateTime.fromMillisecondsSinceEpoch(epochMs);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.day}/${two(t.month)}/${t.year} ${two(t.hour)}:${two(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final creds = _creds;
    if (_status.quarantined) {
      return _QuarantineView(
        reason: _status.quarantineReason,
        organization: creds?.organization,
        error: _status.lastError,
        syncing: _syncing,
        onSync: _sync,
        onDebugExit: kDebugMode ? _debugExitQuarantine : null,
      );
    }
    if (_kiosk.enabled && !_showStatus) {
      return KioskScreen(
        organization: creds?.organization ?? '',
        packages: _kiosk.packages,
        onOpenStatus: () => setState(() => _showStatus = true),
        settingsAllowed: _kiosk.settingsAllowed,
        quickSettings: _kiosk.quickSettings,
      );
    }
    final compliant = _status.lastError == null && _status.failures.isEmpty;
    return PopScope(
      // In kiosk, Back on the status page returns to the kiosk home.
      canPop: !_kiosk.enabled,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _kiosk.enabled) setState(() => _showStatus = false);
      },
      child: Scaffold(
        appBar: AppBar(
          // In kiosk the status page is a detour — back returns to the kiosk.
          leading: _kiosk.enabled
              ? IconButton(
                  tooltip: 'Back to home',
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: () => setState(() => _showStatus = false),
                )
              : null,
          automaticallyImplyLeading: false,
          title: const Row(
            children: [
              ShieldMark(size: 30),
              SizedBox(width: 10),
              Text(AgentConfig.appName),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'Sync now',
              onPressed: _syncing ? null : _sync,
              icon: _syncing
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync_rounded),
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: _sync,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _HeroCard(
                organization: creds?.organization ?? '—',
                subtitle: [
                  creds?.label,
                  creds?.assignedTo,
                ].whereType<String>().join(' · '),
                ok: compliant,
                lastSync: _status.lastSyncAt,
              ),
              const SizedBox(height: 12),
              if (_status.failures.any(
                (f) => f['key'] == PolicyApplier.screenLockKey,
              )) ...[
                ShieldAlert(
                  tone: AlertTone.warning,
                  icon: Icons.lock_outline_rounded,
                  title: 'Set a screen lock',
                  message:
                      '${creds?.organization ?? 'Your organization'} requires a screen lock (pattern, PIN or password) on this phone.',
                  actionLabel: 'Set screen lock',
                  onAction: () async {
                    await ShieldDpc.promptSetPassword();
                  },
                ),
                const SizedBox(height: 12),
              ],
              if (_status.lastError != null) ...[
                ShieldAlert(
                  tone: AlertTone.danger,
                  icon: Icons.cloud_off_rounded,
                  title: 'Sync failed',
                  message: _status.lastError,
                  actionLabel: 'Try again',
                  onAction: _sync,
                ),
                const SizedBox(height: 12),
              ],
              AppInstallsCard(onRetried: _sync),
              _Section(
                title: 'This phone',
                rows: [
                  (
                    'Mode',
                    creds?.managementMode == 'WORK_PROFILE'
                        ? 'Work profile'
                        : 'Fully managed',
                  ),
                  (
                    'Device owner',
                    _state['isDeviceOwner'] == true ? 'Yes' : 'No',
                  ),
                  ('Policy version', '${_status.appliedPolicyVersion ?? '—'}'),
                  (
                    'Developer options',
                    _state['developerOptionsEnabled'] == true ? 'ON' : 'Off',
                  ),
                  (
                    'Location',
                    _state['locationEnabled'] == true ? 'On' : 'Off',
                  ),
                  (
                    'Camera',
                    _state['cameraDisabled'] == true ? 'Disabled' : 'Allowed',
                  ),
                  (
                    'Agent version',
                    '${AgentConfig.versionName} (${AgentConfig.versionCode})',
                  ),
                  ('Agent updated', _dateTime(_dpc['agentUpdatedAt'])),
                  ('Device ID', creds?.deviceUid ?? '—'),
                ],
              ),
              const SizedBox(height: 12),
              _Section(
                title: _status.failures.isEmpty
                    ? 'Policy applied'
                    : 'Not applied (${_status.failures.length})',
                rows: _status.failures.isEmpty
                    ? [('Everything', '✓')]
                    : _status.failures
                          .map((f) => (f['key'] ?? '', f['error'] ?? ''))
                          .toList(),
                stacked: _status.failures.isNotEmpty,
              ),
              if (_status.lastCommands.isNotEmpty) ...[
                const SizedBox(height: 12),
                _Section(
                  title: 'Last commands',
                  rows: _status.lastCommands.map((c) => (c, '')).toList(),
                ),
              ],
              const SizedBox(height: 24),
              Text(
                'This phone is managed by ${creds?.organization ?? 'your organization'}. '
                'It can control apps, permissions and security settings, and see this phone\'s location.',
                textAlign: TextAlign.center,
                style: text.bodySmall?.copyWith(color: ShieldColors.muted),
              ),
              if (kDebugMode) ...[
                const SizedBox(height: 24),
                OutlinedButton.icon(
                  onPressed: _release,
                  icon: const Icon(
                    Icons.lock_open_rounded,
                    color: ShieldColors.amber,
                  ),
                  label: const Text(
                    'Release phone (debug build only)',
                    style: TextStyle(color: ShieldColors.amber),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Shown (and pinned with lock task) while the device is quarantined from the panel.
class _QuarantineView extends StatelessWidget {
  const _QuarantineView({
    required this.reason,
    required this.organization,
    required this.error,
    required this.syncing,
    required this.onSync,
    this.onDebugExit,
  });

  final String? reason;
  final String? organization;
  final String? error;
  final bool syncing;
  final Future<void> Function() onSync;
  final Future<void> Function()? onDebugExit;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const ShieldMark(size: 96, color: ShieldColors.red),
                const SizedBox(height: 24),
                Text(
                  'Device locked',
                  style: text.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '${organization ?? 'Your organization'} has quarantined this phone. Contact your supervisor.',
                  textAlign: TextAlign.center,
                  style: text.bodyMedium?.copyWith(color: ShieldColors.muted),
                ),
                if (reason != null) ...[
                  const SizedBox(height: 14),
                  Text(
                    reason!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: ShieldColors.red),
                  ),
                ],
                const SizedBox(height: 28),
                OutlinedButton.icon(
                  onPressed: syncing ? null : onSync,
                  icon: syncing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync_rounded),
                  label: Text(syncing ? 'Checking…' : 'Check again'),
                ),
                if (error != null) ...[
                  const SizedBox(height: 18),
                  ShieldAlert(
                    tone: AlertTone.warning,
                    icon: Icons.cloud_off_rounded,
                    title: "Can't reach the server",
                    message: error,
                  ),
                ],
                if (onDebugExit != null) ...[
                  const SizedBox(height: 24),
                  TextButton(
                    onPressed: onDebugExit,
                    child: const Text(
                      'Exit quarantine (debug build only)',
                      style: TextStyle(color: ShieldColors.muted),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.organization,
    required this.subtitle,
    required this.ok,
    required this.lastSync,
  });

  final String organization;
  final String subtitle;
  final bool ok;
  final DateTime? lastSync;

  @override
  Widget build(BuildContext context) {
    final color = ok ? ShieldColors.teal : ShieldColors.amber;
    final text = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Row(
          children: [
            ShieldMark(size: 56, color: color),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    organization,
                    style: text.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      style: text.bodySmall?.copyWith(
                        color: ShieldColors.muted,
                      ),
                    ),
                  const SizedBox(height: 6),
                  Text(
                    ok ? 'Protected' : 'Needs attention',
                    style: TextStyle(color: color, fontWeight: FontWeight.w700),
                  ),
                  Text(
                    lastSync == null
                        ? 'Not synced yet'
                        : 'Last sync ${_ago(lastSync!)}',
                    style: text.bodySmall?.copyWith(color: ShieldColors.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 60) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.rows,
    this.stacked = false,
  });

  final String title;
  final List<(String, String)> rows;
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            for (final (label, value) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: stacked
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Text(
                            value,
                            style: text.bodySmall?.copyWith(
                              color: ShieldColors.muted,
                            ),
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: Text(
                              label,
                              style: text.bodyMedium?.copyWith(
                                color: ShieldColors.muted,
                              ),
                            ),
                          ),
                          Flexible(
                            child: Text(
                              value,
                              textAlign: TextAlign.end,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
          ],
        ),
      ),
    );
  }
}
