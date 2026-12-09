import 'package:flutter/material.dart';

import 'sync_page.dart' show GiColors;

export 'sync_page.dart' show GiColors;

/// Ícono dentro de un cuadrado redondeado de color, como en la pantalla principal.
class GiIconBadge extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final Gradient? gradient;
  final double size;

  const GiIconBadge({super.key, required this.icon, this.color, this.gradient, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final c = color ?? GiColors.violet;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * .3),
        gradient: gradient ??
            LinearGradient(
              colors: [Color.lerp(c, Colors.white, .12)!, c],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
        boxShadow: [BoxShadow(color: c.withValues(alpha: .35), blurRadius: 10, offset: const Offset(0, 3))],
      ),
      child: Icon(icon, size: size * .52, color: Colors.white),
    );
  }
}

/// Color de las tarjetas de Inf Gallery (un poco más claro que el fondo).
Color giCardColor(BuildContext context) {
  final theme = Theme.of(context);
  final dark = theme.brightness == Brightness.dark;
  return Color.alphaBlend(dark ? Colors.white.withValues(alpha: .06) : Colors.black.withValues(alpha: .04), theme.scaffoldBackgroundColor);
}
