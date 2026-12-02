import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../sync/sync_progress.dart';
import 'theme.dart';

/// Full-screen "Updating device policies" loader, shown over whatever agent
/// screen is visible (kiosk home, status page) while a new policy is applied.
/// Ends with a short "All set" before fading away.
class PolicyUpdateOverlay extends StatelessWidget {
  const PolicyUpdateOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PolicyUpdateState?>(
      valueListenable: SyncProgress.state,
      builder: (context, state, _) => AnimatedSwitcher(
        duration: const Duration(milliseconds: 350),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: state == null
            ? const SizedBox.shrink()
            : _Panel(key: const ValueKey('panel'), state: state),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({super.key, required this.state});

  final PolicyUpdateState state;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final done = state.done;
    final ok = state.issues == 0;
    return SizedBox.expand(
      child: AbsorbPointer(
        // Blocks taps while settings change underneath.
        child: Material(
          color: ShieldColors.background.withValues(alpha: 0.97),
          child: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 36),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 150,
                      height: 150,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 300),
                        child: done
                            ? _DoneBadge(key: const ValueKey('done'), ok: ok)
                            : const _Spinner(key: ValueKey('spin')),
                      ),
                    ),
                    const SizedBox(height: 26),
                    Text(
                      done
                          ? (ok ? 'All set' : 'Updated with issues')
                          : 'Updating device policies',
                      textAlign: TextAlign.center,
                      style: text.titleLarge?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      child: Text(
                        done
                            ? (ok
                                  ? 'Your device is up to date with your organization’s settings.'
                                  : '${state.issues} setting${state.issues == 1 ? '' : 's'} couldn’t be applied. Your administrator can see why.')
                            : '${state.step}…',
                        key: ValueKey(done ? 'done' : state.step),
                        textAlign: TextAlign.center,
                        style: text.bodyMedium?.copyWith(
                          color: ShieldColors.muted,
                          height: 1.4,
                        ),
                      ),
                    ),
                    const SizedBox(height: 26),
                    if (!done)
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: const SizedBox(
                          width: 180,
                          child: LinearProgressIndicator(
                            minHeight: 3,
                            backgroundColor: ShieldColors.border,
                            color: ShieldColors.cyan,
                          ),
                        ),
                      ),
                    if (!done) ...[
                      const SizedBox(height: 14),
                      Text(
                        'Please keep the phone on',
                        style: text.bodySmall?.copyWith(
                          color: ShieldColors.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shield with a rotating scan arc and a pulsing glow.
class _Spinner extends StatefulWidget {
  const _Spinner({super.key});

  @override
  State<_Spinner> createState() => _SpinnerState();
}

class _SpinnerState extends State<_Spinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, _) {
      final pulse = 0.5 + 0.5 * math.sin(_c.value * 2 * math.pi);
      return CustomPaint(
        painter: _ArcPainter(_c.value),
        child: Center(
          child: Container(
            width: 92,
            height: 92,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: ShieldColors.cyan.withValues(alpha: 0.12),
              border: Border.all(
                color: ShieldColors.cyan.withValues(alpha: 0.35),
                width: 1.5,
              ),
              boxShadow: [
                BoxShadow(
                  color: ShieldColors.cyan.withValues(
                    alpha: 0.18 + 0.14 * pulse,
                  ),
                  blurRadius: 40,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: const Icon(
              Icons.shield_rounded,
              size: 50,
              color: ShieldColors.cyan,
            ),
          ),
        ),
      );
    },
  );
}

class _ArcPainter extends CustomPainter {
  _ArcPainter(this.t);

  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: size.width / 2 - 6,
    );
    canvas.drawCircle(
      rect.center,
      rect.width / 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = ShieldColors.border,
    );
    final start = t * 2 * math.pi;
    canvas.drawArc(
      rect,
      start,
      math.pi * 0.75,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          endAngle: math.pi * 0.75,
          colors: [ShieldColors.cyan.withValues(alpha: 0), ShieldColors.cyan],
          transform: GradientRotation(start),
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_ArcPainter old) => old.t != t;
}

class _DoneBadge extends StatelessWidget {
  const _DoneBadge({super.key, required this.ok});

  final bool ok;

  @override
  Widget build(BuildContext context) {
    final color = ok ? ShieldColors.teal : ShieldColors.amber;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.6, end: 1),
      duration: const Duration(milliseconds: 450),
      curve: Curves.elasticOut,
      builder: (context, scale, child) =>
          Transform.scale(scale: scale, child: child),
      child: Center(
        child: Container(
          width: 104,
          height: 104,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color.withValues(alpha: 0.14),
            border: Border.all(color: color.withValues(alpha: 0.5), width: 1.5),
            boxShadow: [
              BoxShadow(color: color.withValues(alpha: 0.3), blurRadius: 40),
            ],
          ),
          child: Icon(
            ok ? Icons.check_rounded : Icons.priority_high_rounded,
            size: 56,
            color: color,
          ),
        ),
      ),
    );
  }
}
