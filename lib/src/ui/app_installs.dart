import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:shield_dpc/shield_dpc.dart';

import 'theme.dart';

/// Polls the background install jobs (download → install → done / failed).
/// Fast while something is running, slow otherwise. Never blocks the screen.
mixin _InstallJobs<T extends StatefulWidget> on State<T> {
  List<Map<String, Object?>> jobs = const [];
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  bool get _busy => jobs.any(
    (j) => j['phase'] == 'DOWNLOADING' || j['phase'] == 'INSTALLING',
  );

  Future<void> _load() async {
    _poll?.cancel();
    try {
      final all = await ShieldDpc.installs();
      final now = DateTime.now().millisecondsSinceEpoch;
      // A finished install stays visible for 30 minutes, then disappears.
      final shown = all.where((j) {
        if (j['phase'] != 'INSTALLED') return true;
        return now - ((j['at'] as num?)?.toInt() ?? 0) < 30 * 60 * 1000;
      }).toList();
      if (mounted) setState(() => jobs = shown);
    } catch (_) {
      // keep the last list
    }
    if (!mounted) return;
    _poll = Timer(Duration(seconds: _busy ? 2 : 10), _load);
  }

  Future<void> retry(String packageName) async {
    try {
      await ShieldDpc.retryInstall(packageName);
    } catch (_) {}
    await _load();
  }
}

String _name(Map<String, Object?> j) {
  final label = '${j['label'] ?? ''}';
  return label.isEmpty ? '${j['packageName']}' : label;
}

String _mb(Object? bytes) {
  final mb = ((bytes as num?)?.toDouble() ?? 0) / (1024 * 1024);
  return mb.toStringAsFixed(mb < 10 ? 1 : 0);
}

String _clock(Object? epochMs) {
  if (epochMs is! num) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(epochMs.toInt());
  return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

/// Status page: every app the policy is installing, with progress and Retry.
class AppInstallsCard extends StatefulWidget {
  const AppInstallsCard({super.key, this.onRetried});

  /// Called after Retry, so the page can sync and clear the old failure.
  final VoidCallback? onRetried;

  @override
  State<AppInstallsCard> createState() => _AppInstallsCardState();
}

class _AppInstallsCardState extends State<AppInstallsCard>
    with _InstallJobs<AppInstallsCard> {
  final _retrying = <String>{};

  Future<void> _retry(String pkg) async {
    setState(() => _retrying.add(pkg));
    await retry(pkg);
    if (mounted) setState(() => _retrying.remove(pkg));
    widget.onRetried?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (jobs.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'App installs',
                style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              for (final j in jobs) _row(text, j),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(TextTheme text, Map<String, Object?> j) {
    final pkg = '${j['packageName']}';
    final phase = j['phase'];
    final update = j['isUpdate'] == true;
    final message = j['message'] as String?;
    final percent = (j['percent'] as num?)?.toInt();

    final (IconData icon, Color color, String status) = switch (phase) {
      'DOWNLOADING' => (
        Icons.downloading_rounded,
        ShieldColors.cyan,
        [
          'Downloading',
          if (percent != null) '$percent%',
          if (j['totalBytes'] != null)
            '(${_mb(j['downloadedBytes'])} of ${_mb(j['totalBytes'])} MB)',
        ].join(' '),
      ),
      'INSTALLING' => (
        Icons.install_mobile_rounded,
        ShieldColors.cyan,
        update ? 'Updating…' : 'Installing…',
      ),
      'INSTALLED' => (
        Icons.check_circle_rounded,
        ShieldColors.teal,
        update ? 'Updated' : 'Installed',
      ),
      _ => (
        Icons.error_outline_rounded,
        ShieldColors.amber,
        update ? 'Update failed' : 'Install failed',
      ),
    };

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _name(j),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      status,
                      style: text.bodySmall?.copyWith(color: color),
                    ),
                  ],
                ),
              ),
              if (phase == 'FAILED')
                _retrying.contains(pkg)
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : TextButton.icon(
                        onPressed: () => _retry(pkg),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Retry'),
                      ),
            ],
          ),
          if (phase == 'DOWNLOADING' || phase == 'INSTALLING') ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: phase == 'DOWNLOADING' && percent != null
                  ? percent / 100
                  : null,
              minHeight: 4,
              borderRadius: BorderRadius.circular(2),
            ),
          ],
          if (message != null && phase != 'INSTALLED') ...[
            const SizedBox(height: 6),
            Text(
              message,
              style: text.bodySmall?.copyWith(color: ShieldColors.muted),
            ),
          ],
          if (phase == 'FAILED' && j['retryAt'] != null) ...[
            const SizedBox(height: 4),
            Text(
              'Tries again by itself at ${_clock(j['retryAt'])} · attempt ${j['attempts'] ?? 1}',
              style: text.bodySmall?.copyWith(color: ShieldColors.muted),
            ),
          ],
        ],
      ),
    );
  }
}

/// Kiosk home: one small line while an app downloads / installs or has failed.
/// Tapping it opens the status page (details + Retry).
class KioskInstallChip extends StatefulWidget {
  const KioskInstallChip({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  State<KioskInstallChip> createState() => _KioskInstallChipState();
}

class _KioskInstallChipState extends State<KioskInstallChip>
    with _InstallJobs<KioskInstallChip> {
  @override
  Widget build(BuildContext context) {
    Map<String, Object?>? pick(String phase) {
      for (final j in jobs) {
        if (j['phase'] == phase) return j;
      }
      return null;
    }

    final j = pick('DOWNLOADING') ?? pick('INSTALLING') ?? pick('FAILED');
    if (j == null) return const SizedBox.shrink();
    final phase = j['phase'];
    final percent = (j['percent'] as num?)?.toInt();
    final failed = phase == 'FAILED';
    final label = switch (phase) {
      'DOWNLOADING' =>
        'Downloading ${_name(j)}${percent != null ? ' · $percent%' : ''}',
      'INSTALLING' => 'Installing ${_name(j)}…',
      _ => "${_name(j)} couldn't be installed · tap for details",
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
      child: Center(
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: ShieldColors.surface.withValues(alpha: 0.8),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: failed ? ShieldColors.amber : ShieldColors.border,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (failed)
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: ShieldColors.amber,
                  )
                else
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      value: phase == 'DOWNLOADING' && percent != null
                          ? percent / 100
                          : null,
                    ),
                  ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
