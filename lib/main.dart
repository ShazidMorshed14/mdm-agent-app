import 'package:material_ui/material_ui.dart';

import 'src/agent_store.dart';
import 'src/config.dart';
import 'src/sync/background.dart';
import 'src/sync/push.dart';
import 'src/ui/enroll_screen.dart';
import 'src/ui/home_screen.dart';
import 'src/ui/policy_update_overlay.dart';
import 'src/ui/splash_screen.dart';
import 'src/ui/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Start drawing immediately: the animated splash plays while services start.
  runApp(const ShieldAgentApp());
}

/// Starts background check-ins and push, and decides the first screen.
Future<bool> _startServices() async {
  await BackgroundSync.initialize();
  await PushSync.initialize(); // instant "check in now" from the backend (Firebase)
  final enrolled = await AgentStore().credentials() != null;
  // Re-register on every start (keeps the existing schedule) — survives app updates.
  if (enrolled) await BackgroundSync.schedule();
  return enrolled;
}

class ShieldAgentApp extends StatefulWidget {
  const ShieldAgentApp({super.key});

  @override
  State<ShieldAgentApp> createState() => _ShieldAgentAppState();
}

class _ShieldAgentAppState extends State<ShieldAgentApp> {
  /// null while the splash is showing.
  bool? _enrolled;

  /// The splash stays at least this long so its animation can play.
  static const _minSplash = Duration(milliseconds: 2200);

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    final results = await Future.wait<Object?>([
      _startServices(),
      Future<void>.delayed(_minSplash),
    ]);
    if (mounted) setState(() => _enrolled = results.first as bool);
  }

  @override
  Widget build(BuildContext context) {
    final Widget screen = switch (_enrolled) {
      null => const SplashScreen(key: ValueKey('splash')),
      true => HomeScreen(
        key: const ValueKey('home'),
        onReleased: () => setState(() => _enrolled = false),
      ),
      false => EnrollScreen(
        key: const ValueKey('enroll'),
        onEnrolled: () => setState(() => _enrolled = true),
      ),
    };
    return MaterialApp(
      title: AgentConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: buildShieldTheme(),
      // "Updating device policies" loader over every screen of the agent
      builder: (context, child) =>
          Stack(children: [?child, const PolicyUpdateOverlay()]),
      home: AnimatedSwitcher(
        duration: const Duration(milliseconds: 500),
        switchInCurve: Curves.easeOutCubic,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween(begin: 0.98, end: 1.0).animate(animation),
            child: child,
          ),
        ),
        child: screen,
      ),
    );
  }
}
