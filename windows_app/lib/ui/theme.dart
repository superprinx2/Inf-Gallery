import 'package:flutter/material.dart';

class GiColors {
  static const pink = Color(0xFFFF4F9A);
  static const orange = Color(0xFFFF8A3D);
  static const violet = Color(0xFF8A4DFF);
  static const cyan = Color(0xFF22D3EE);
  static const green = Color(0xFF22C55E);
  static const red = Color(0xFFEF4444);
  static const amber = Color(0xFFF59E0B);
  static const bg = Color(0xFF0F0B1E);
  static const card = Color(0xFF1A1530);
  static const cardBorder = Color(0xFF2C2550);
  static const textDim = Color(0xFFA59FC6);

  static const brandGradient = LinearGradient(
    colors: [pink, orange, violet, cyan],
    stops: [0, 0.35, 0.68, 1],
    begin: Alignment.bottomLeft,
    end: Alignment.topRight,
  );
}

ThemeData buildTheme() {
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(
        seedColor: GiColors.violet,
        brightness: Brightness.dark,
        surface: GiColors.card),
    scaffoldBackgroundColor: GiColors.bg,
    fontFamily: 'Segoe UI',
  );
  return base.copyWith(
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: const BorderSide(color: GiColors.cardBorder),
      ),
    ),
    tooltipTheme:
        const TooltipThemeData(waitDuration: Duration(milliseconds: 400)),
  );
}

/// Tarjeta con borde suave y título con número de paso.
class StepCard extends StatelessWidget {
  final int? step;
  final String title;
  final IconData icon;
  final Widget child;
  final Widget? trailing;
  final bool done;

  const StepCard(
      {super.key,
      this.step,
      required this.title,
      required this.icon,
      required this.child,
      this.trailing,
      this.done = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: GiColors.card,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
            color: done
                ? GiColors.green.withValues(alpha: 0.5)
                : GiColors.cardBorder),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.25),
              blurRadius: 24,
              offset: const Offset(0, 10))
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    gradient: done ? null : GiColors.brandGradient,
                    color: done ? GiColors.green : null,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(done ? Icons.check_rounded : icon,
                      color: Colors.white, size: 20),
                ),
                const SizedBox(width: 12),
                if (step != null)
                  Text('Paso $step · ',
                      style: const TextStyle(
                          color: GiColors.textDim,
                          fontWeight: FontWeight.w600)),
                Expanded(
                    child: Text(title,
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w700))),
                if (trailing != null) trailing!,
              ],
            ),
            const SizedBox(height: 16),
            child,
          ],
        ),
      ),
    );
  }
}
