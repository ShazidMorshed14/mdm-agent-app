import 'package:material_ui/material_ui.dart';

/// Same palette as the Manush Shield panel: deep navy + cyan.
abstract final class ShieldColors {
  static const background = Color(0xFF0B1220);
  static const surface = Color(0xFF111A2E);
  static const surfaceHigh = Color(0xFF17223A);
  static const border = Color(0xFF233150);
  static const cyan = Color(0xFF22D3EE);
  static const teal = Color(0xFF2DD4BF);
  static const amber = Color(0xFFFBBF24);
  static const red = Color(0xFFF87171);
  static const muted = Color(0xFF8A9BB8);
}

ThemeData buildShieldTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: ShieldColors.cyan,
    brightness: Brightness.dark,
    surface: ShieldColors.surface,
    primary: ShieldColors.cyan,
    error: ShieldColors.red,
  );
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: ShieldColors.background,
    appBarTheme: const AppBarTheme(
      backgroundColor: ShieldColors.background,
      elevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: ShieldColors.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: ShieldColors.border),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: ShieldColors.surfaceHigh,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: ShieldColors.cyan),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: ShieldColors.cyan,
        foregroundColor: ShieldColors.background,
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
      ),
    ),
  );
}

/// The shield mark used on every screen.
class ShieldMark extends StatelessWidget {
  const ShieldMark({super.key, this.size = 64, this.color = ShieldColors.cyan});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: color.withValues(alpha: 0.12),
      boxShadow: [
        BoxShadow(color: color.withValues(alpha: 0.25), blurRadius: size / 2),
      ],
    ),
    child: Icon(Icons.shield_rounded, size: size * 0.56, color: color),
  );
}
