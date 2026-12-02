import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../config.dart';
import 'theme.dart';

/// Animated splash shown right after Android's static splash (same navy +
/// shield, so the hand-over is seamless) while the agent starts its services.
///
///   • the shield springs in and its glow breathes
///   • radar rings ripple outwards
///   • an orbiting arc "scans" around the shield
///   • the name and tagline slide up, a progress line sweeps underneath
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  late final AnimationController _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..forward();
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..repeat();

  late final Animation<double> _shieldScale = CurvedAnimation(
    parent: _intro,
    curve: const Interval(0.0, 0.55, curve: Curves.elasticOut),
  );
  late final Animation<double> _textIn = CurvedAnimation(
    parent: _intro,
    curve: const Interval(0.35, 0.8, curve: Curves.easeOutCubic),
  );
  late final Animation<double> _barIn = CurvedAnimation(
    parent: _intro,
    curve: const Interval(0.6, 1.0, curve: Curves.easeOut),
  );

  @override
  void dispose() {
    _intro.dispose();
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      backgroundColor: ShieldColors.background,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 220,
              height: 220,
              child: AnimatedBuilder(
                animation: Listenable.merge([_intro, _loop]),
                builder: (context, _) => CustomPaint(
                  painter: _RadarPainter(
                    progress: _loop.value,
                    intro: _intro.value,
                  ),
                  child: Center(
                    child: Transform.scale(
                      scale: 0.4 + 0.6 * _shieldScale.value,
                      child: _GlowingShield(
                        breath: math.sin(_loop.value * 2 * math.pi),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 28),
            FadeTransition(
              opacity: _textIn,
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0, 0.4),
                  end: Offset.zero,
                ).animate(_textIn),
                child: Column(
                  children: [
                    Text(
                      AgentConfig.appName,
                      style: text.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Securing your device',
                      style: text.bodyMedium?.copyWith(
                        color: ShieldColors.muted,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 26),
            FadeTransition(
              opacity: _barIn,
              child: SizedBox(
                width: 140,
                height: 3,
                child: AnimatedBuilder(
                  animation: _loop,
                  builder: (context, _) =>
                      CustomPaint(painter: _SweepBarPainter(_loop.value)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GlowingShield extends StatelessWidget {
  const _GlowingShield({required this.breath});

  /// -1 … 1
  final double breath;

  @override
  Widget build(BuildContext context) {
    final glow = 0.22 + 0.12 * breath;
    return Container(
      width: 104,
      height: 104,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: ShieldColors.cyan.withValues(alpha: 0.12),
        border: Border.all(
          color: ShieldColors.cyan.withValues(alpha: 0.35),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: ShieldColors.cyan.withValues(alpha: glow),
            blurRadius: 48,
            spreadRadius: 4,
          ),
        ],
      ),
      child: const Icon(
        Icons.shield_rounded,
        size: 58,
        color: ShieldColors.cyan,
      ),
    );
  }
}

/// Rippling rings + an orbiting scan arc.
class _RadarPainter extends CustomPainter {
  _RadarPainter({required this.progress, required this.intro});

  final double progress; // 0…1, repeating
  final double intro; // 0…1, once

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final maxR = size.width / 2;

    // Three rings, staggered, growing and fading out.
    for (var i = 0; i < 3; i++) {
      final t = (progress + i / 3) % 1.0;
      final radius = 56 + (maxR - 56) * t;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = ShieldColors.cyan.withValues(alpha: (1 - t) * 0.45 * intro);
      canvas.drawCircle(center, radius, paint);
    }

    // Orbiting arc.
    final orbit = Rect.fromCircle(center: center, radius: 74);
    final start = progress * 2 * math.pi;
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        // Tail fades in towards the bright head; rotated to follow the arc.
        endAngle: math.pi * 0.9,
        colors: [
          ShieldColors.cyan.withValues(alpha: 0),
          ShieldColors.cyan.withValues(alpha: 0.95 * intro),
        ],
        transform: GradientRotation(start),
      ).createShader(orbit);
    canvas.drawArc(orbit, start, math.pi * 0.9, false, arc);
  }

  @override
  bool shouldRepaint(_RadarPainter old) =>
      old.progress != progress || old.intro != intro;
}

/// Thin track with a bright segment sweeping across.
class _SweepBarPainter extends CustomPainter {
  _SweepBarPainter(this.t);

  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, r),
      Paint()..color = ShieldColors.border,
    );
    final segment = size.width * 0.35;
    final x = (size.width + segment) * t - segment;
    final rect = Rect.fromLTWH(
      x,
      0,
      segment,
      size.height,
    ).intersect(Offset.zero & size);
    if (rect.width <= 0) return;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, r),
      Paint()
        ..shader = LinearGradient(
          colors: [
            ShieldColors.cyan.withValues(alpha: 0.2),
            ShieldColors.cyan,
            ShieldColors.teal,
          ],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_SweepBarPainter old) => old.t != t;
}
