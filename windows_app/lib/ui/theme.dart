import 'package:flutter/material.dart';

class GiColors {
  static const pink = Color(0xFFFF4F9A);
  static const orange = Color(0xFFFF8A3D);
  static const violet = Color(0xFF8A4DFF);
  static const cyan = Color(0xFF22D3EE);
  static const green = Color(0xFF22C55E);
  static const red = Color(0xFFEF4444);
  static const amber = Color(0xFFF59E0B);
  static const bg = Color(0xFF121214);
  static const card = Color(0xFF1C1C20);
  static const tile = Color(0xFF29292E);
  static const cardBorder = Color(0xFF34343A);
  static const textDim = Color(0xFFA9A9B2);

  static const brandGradient = LinearGradient(
    colors: [pink, orange, violet, cyan],
    stops: [0, 0.35, 0.68, 1],
    begin: Alignment.bottomLeft,
    end: Alignment.topRight,
  );
}

ThemeData buildTheme() {
  const font = 'Figtree';
  const label = TextStyle(fontFamily: font, fontSize: 14.5, fontWeight: FontWeight.w600);
  const pad = EdgeInsets.symmetric(horizontal: 20, vertical: 16);
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(seedColor: GiColors.violet, brightness: Brightness.dark, surface: GiColors.card, primary: GiColors.violet, onPrimary: Colors.white),
    scaffoldBackgroundColor: GiColors.bg,
    fontFamily: font,
    fontFamilyFallback: const ['Segoe UI', 'Segoe UI Emoji'],
  );
  return base.copyWith(
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(padding: pad, shape: const StadiumBorder(), textStyle: label, foregroundColor: Colors.white)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(padding: pad, shape: const StadiumBorder(), textStyle: label, foregroundColor: Colors.white, side: const BorderSide(color: Color(0xFF55555E)))),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(textStyle: label, foregroundColor: Colors.white, shape: const StadiumBorder())),
    dialogTheme: DialogThemeData(
      backgroundColor: GiColors.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      titleTextStyle: const TextStyle(fontFamily: font, fontSize: 20, fontWeight: FontWeight.w700, color: Colors.white),
      contentTextStyle: const TextStyle(fontFamily: font, fontSize: 14.5, height: 1.45, color: Color(0xFFD5D5DB)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: const Color(0xFF242428),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      labelTextStyle: const WidgetStatePropertyAll(TextStyle(fontFamily: font, fontSize: 14.5, color: Colors.white)),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: GiColors.violet, linearTrackColor: Color(0x1AFFFFFF), linearMinHeight: 6, borderRadius: BorderRadius.all(Radius.circular(6))),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      width: 480,
      backgroundColor: Colors.white,
      contentTextStyle: const TextStyle(fontFamily: font, fontSize: 14.5, fontWeight: FontWeight.w500, color: Colors.black),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 400),
      decoration: BoxDecoration(color: const Color(0xFF34343A), borderRadius: BorderRadius.circular(8)),
      textStyle: const TextStyle(fontFamily: font, fontSize: 12.5, color: Colors.white),
    ),
  );
}

/// Aviso corto (blanco, con un ícono).
void giToast(BuildContext context, String text, {bool error = false, bool ok = false}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      duration: Duration(milliseconds: text.length > 60 ? 5200 : 3400),
      content: Row(children: [
        if (error || ok) ...[
          Icon(error ? Icons.error_rounded : Icons.check_circle_rounded, color: error ? GiColors.red : GiColors.green, size: 22),
          const SizedBox(width: 10),
        ],
        Expanded(child: Text(text)),
      ]),
    ));
}

bool _still(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

/// Se aclara un poco con el ratón encima y se hunde al pulsar.
class GiPress extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double scale, hover;
  const GiPress({super.key, required this.child, this.onTap, this.scale = .96, this.hover = 1});
  @override
  State<GiPress> createState() => _GiPressState();
}

class _GiPressState extends State<GiPress> {
  bool _down = false, _over = false;

  @override
  Widget build(BuildContext context) => Semantics(
        button: widget.onTap != null,
        child: MouseRegion(
          cursor: widget.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
          onEnter: (_) => setState(() => _over = true),
          onExit: (_) => setState(() => _over = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onTapDown: widget.onTap == null ? null : (_) => setState(() => _down = true),
            onTapUp: (_) => setState(() => _down = false),
            onTapCancel: () => setState(() => _down = false),
            child: AnimatedScale(
              scale: _down ? widget.scale : (_over && widget.onTap != null ? widget.hover : 1),
              duration: _still(context) ? Duration.zero : Duration(milliseconds: _down ? 80 : 200),
              curve: Curves.easeOut,
              child: widget.child,
            ),
          ),
        ),
      );
}

/// Filtro: gris cuando está apagado, blanco al elegirlo.
class GiPill extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback? onTap;
  const GiPill({super.key, required this.label, this.icon, required this.selected, this.onTap});

  @override
  Widget build(BuildContext context) {
    final fg = selected ? Colors.black : Colors.white;
    final body = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 15),
      decoration: BoxDecoration(color: selected ? Colors.white : GiColors.tile, borderRadius: BorderRadius.circular(18)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 17, color: fg), const SizedBox(width: 7)],
        Text(label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: fg)),
      ]),
    );
    return Semantics(selected: selected, child: onTap == null ? body : GiPress(onTap: onTap, child: body));
  }
}

/// Siluetas de la cuadrícula con un brillo que las recorre mientras carga.
class GiGridSkeleton extends StatefulWidget {
  final double side;
  const GiGridSkeleton({super.key, this.side = 190});
  @override
  State<GiGridSkeleton> createState() => _GiGridSkeletonState();
}

class _GiGridSkeletonState extends State<GiGridSkeleton> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still(context) ? _a.stop() : _a.repeat();
  }

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _a,
        builder: (context, child) => ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (r) => LinearGradient(
            colors: const [Color(0x12FFFFFF), Color(0x26FFFFFF), Color(0x12FFFFFF)],
            begin: Alignment(-3 + 4 * _a.value, -.3),
            end: Alignment(-1 + 4 * _a.value, .3),
          ).createShader(r),
          child: child,
        ),
        child: GridView.extent(
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 48, 20, 0),
          maxCrossAxisExtent: widget.side,
          mainAxisSpacing: 6,
          crossAxisSpacing: 6,
          children: [for (var i = 0; i < 32; i++) DecoratedBox(decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10)))],
        ),
      );
}

/// Las fotos aparecen con un fundido corto cuando terminan de cargar.
Widget giFadeIn(BuildContext context, Widget child, int? frame, bool sync) =>
    sync ? child : AnimatedOpacity(opacity: frame == null ? 0 : 1, duration: const Duration(milliseconds: 220), child: child);

/// Pantalla vacía: un ícono, una línea y qué hacer.
class GiEmpty extends StatelessWidget {
  final IconData icon;
  final String title;
  final Key? titleKey;
  final String? detail;
  final Widget? action;
  const GiEmpty({super.key, required this.icon, required this.title, this.titleKey, this.detail, this.action});
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 92, height: 92, decoration: const BoxDecoration(color: GiColors.card, shape: BoxShape.circle), child: Icon(icon, size: 40, color: GiColors.textDim)),
            const SizedBox(height: 18),
            Text(title, key: titleKey, textAlign: TextAlign.center, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600)),
            if (detail != null) ...[const SizedBox(height: 6), Text(detail!, textAlign: TextAlign.center, style: const TextStyle(color: GiColors.textDim, fontSize: 14.5))],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ]),
        ),
      );
}

/// Un dato: número grande y su nombre debajo.
class GiStat extends StatelessWidget {
  final String label, value;
  final Color? color;
  const GiStat({super.key, required this.label, required this.value, this.color});
  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minWidth: 112),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(color: GiColors.tile, borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: color)),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(color: GiColors.textDim, fontSize: 12.5)),
        ]),
      );
}

/// Tarjeta con título e ícono.
class StepCard extends StatelessWidget {
  final int? step;
  final String title;
  final IconData icon;
  final Widget child;
  final Widget? trailing;
  final bool done;

  const StepCard({super.key, this.step, required this.title, required this.icon, required this.child, this.trailing, this.done = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(color: GiColors.card, borderRadius: BorderRadius.circular(20)),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(color: done ? GiColors.green : GiColors.tile, borderRadius: BorderRadius.circular(10)),
                  child: Icon(done ? Icons.check_rounded : icon, color: Colors.white, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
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
