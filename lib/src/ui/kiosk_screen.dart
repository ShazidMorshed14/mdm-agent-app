import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:shield_dpc/shield_dpc.dart';

import '../config.dart';
import 'app_installs.dart';
import 'kiosk_quick_settings.dart';
import 'theme.dart';

/// Kiosk home screen: replaces the phone's launcher while the policy's kiosk
/// mode is on. Shows only the policy's allowed apps; the phone is pinned to
/// them with lock-task mode, so there is no way out from the phone itself.
///
/// Tap the organization name to see the agent's status page.
class KioskScreen extends StatefulWidget {
  const KioskScreen({
    super.key,
    required this.organization,
    required this.packages,
    required this.onOpenStatus,
    this.settingsAllowed = false,
    this.quickSettings = const [],
  });

  final String organization;
  final List<String> packages;
  final VoidCallback onOpenStatus;

  /// Policy allows the Settings app → Settings tile.
  final bool settingsAllowed;

  /// Shortcuts to show, independent of the Settings app.
  final List<String> quickSettings;

  @override
  State<KioskScreen> createState() => _KioskScreenState();
}

class _KioskScreenState extends State<KioskScreen> with WidgetsBindingObserver {
  List<Map<String, Object?>> _apps = const [];
  bool _loading = true;
  DateTime _now = DateTime.now();
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _clock = Timer.periodic(const Duration(seconds: 20), (_) {
      setState(() => _now = DateTime.now());
      _loadApps(); // apps still downloading after enrollment appear by themselves
    });
    _loadApps();
    _pin();
  }

  @override
  void didUpdateWidget(KioskScreen old) {
    super.didUpdateWidget(old);
    if (old.packages.join() != widget.packages.join()) _loadApps();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _pin();
      _loadApps(); // apps may have been installed / hidden meanwhile
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Lock-task can only start while this screen is in front.
  void _pin() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await ShieldDpc.startKioskLockTask();
      } catch (_) {}
    });
  }

  Future<void> _loadApps() async {
    try {
      final apps = await ShieldDpc.launchableApps(widget.packages);
      apps.sort(
        (a, b) => '${a['label']}'.toLowerCase().compareTo(
          '${b['label']}'.toLowerCase(),
        ),
      );
      if (mounted) setState(() => _apps = apps);
    } catch (_) {
      // keep the previous list
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _shortcut(String kind) async {
    try {
      await ShieldDpc.openSettingsShortcut(kind);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("This setting can't be opened on this phone"),
        ),
      );
    }
  }

  Future<void> _open(String packageName) async {
    try {
      await ShieldDpc.launchApp(packageName);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("This app can't be opened right now")),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            Image.asset(AgentConfig.enrolledWallpaperAsset, fit: BoxFit.cover),
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    ShieldColors.background.withValues(alpha: 0.55),
                    ShieldColors.background.withValues(alpha: 0.88),
                  ],
                ),
              ),
            ),
            SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 28),
                  Text(
                    _time(_now),
                    textAlign: TextAlign.center,
                    style: text.displayMedium?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w300,
                      letterSpacing: 2,
                    ),
                  ),
                  Text(
                    _date(_now),
                    textAlign: TextAlign.center,
                    style: text.titleSmall?.copyWith(color: ShieldColors.muted),
                  ),
                  const SizedBox(height: 14),
                  Center(
                    child: GestureDetector(
                      onTap: widget.onOpenStatus,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: ShieldColors.surface.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: ShieldColors.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.shield_rounded,
                              size: 16,
                              color: ShieldColors.cyan,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              widget.organization.isEmpty
                                  ? AgentConfig.appName
                                  : widget.organization,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 6),
                            const Icon(
                              Icons.info_outline_rounded,
                              size: 15,
                              color: ShieldColors.muted,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (widget.quickSettings.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    KioskQuickSettings(
                      items: widget.quickSettings,
                      settingsAllowed: widget.settingsAllowed,
                    ),
                  ],
                  const SizedBox(height: 28),
                  Expanded(child: _grid(text)),
                  KioskInstallChip(onTap: widget.onOpenStatus),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Text(
                      'Managed device · ${AgentConfig.appName} ${AgentConfig.versionName}',
                      textAlign: TextAlign.center,
                      style: text.bodySmall?.copyWith(
                        color: ShieldColors.muted,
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

  Widget _grid(TextTheme text) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2.5));
    }
    return GridView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 4,
        mainAxisSpacing: 18,
        crossAxisSpacing: 8,
        childAspectRatio: 0.78,
      ),
      itemCount: _apps.length + (widget.settingsAllowed ? 2 : 1),
      itemBuilder: (context, i) {
        if (widget.settingsAllowed && i == _apps.length + 1) {
          return _tile(
            text,
            label: 'Settings',
            icon: const Icon(
              Icons.settings_rounded,
              color: ShieldColors.muted,
              size: 30,
            ),
            onTap: () => _shortcut('SETTINGS'),
          );
        }
        if (i == _apps.length) {
          // The agent itself: status, last sync, version.
          return _tile(
            text,
            label: AgentConfig.appName,
            icon: const Icon(
              Icons.shield_rounded,
              color: ShieldColors.cyan,
              size: 30,
            ),
            onTap: widget.onOpenStatus,
          );
        }
        final app = _apps[i];
        final icon = app['icon'];
        return _tile(
          text,
          label: '${app['label']}',
          icon: icon is Uint8List
              ? Image.memory(icon, gaplessPlayback: true)
              : const Icon(Icons.apps_rounded, color: ShieldColors.cyan),
          onTap: () => _open('${app['packageName']}'),
        );
      },
    );
  }

  Widget _tile(
    TextTheme text, {
    required String label,
    required Widget icon,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 58,
            height: 58,
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Center(child: icon),
          ),
          const SizedBox(height: 7),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: text.bodySmall?.copyWith(color: Colors.white, height: 1.2),
          ),
        ],
      ),
    );
  }

  static String _time(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h:${t.minute.toString().padLeft(2, '0')}';
  }

  static String _date(DateTime t) {
    const days = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${days[t.weekday - 1]}, ${t.day} ${months[t.month - 1]}';
  }
}
