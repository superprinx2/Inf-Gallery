import 'package:aves/sync/gi_style.dart';
import 'package:material_ui/material_ui.dart';

/// Piezas de interfaz comunes de Inf Gallery: la misma letra, botones, hojas,
/// siluetas de carga, avisos y pantallas vacías en todas las pantallas.

const giSheetColor = Color(0xFF1F1F1F);

/// Tema de las pantallas de Inf Gallery sobre el tema elegido por la persona.
ThemeData giTheme(BuildContext context) => giThemeFrom(Theme.of(context), card: giCardColor(context));

ThemeData giThemeFrom(ThemeData base, {Color? card}) {
  const font = 'Figtree';
  final on = base.colorScheme.onSurface;
  final text = base.textTheme.apply(fontFamily: font);
  const label = TextStyle(fontFamily: font, fontSize: 15, fontWeight: FontWeight.w600);
  const shape = StadiumBorder();
  const pad = EdgeInsets.symmetric(horizontal: 22, vertical: 13);
  return base.copyWith(
    textTheme: text,
    primaryTextTheme: base.primaryTextTheme.apply(fontFamily: font),
    appBarTheme: base.appBarTheme.copyWith(
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      backgroundColor: base.appBarTheme.backgroundColor ?? base.scaffoldBackgroundColor,
      titleTextStyle: TextStyle(fontFamily: font, fontSize: 20, fontWeight: FontWeight.w700, color: on),
    ),
    cardTheme: CardThemeData(elevation: 0, margin: EdgeInsets.zero, color: card, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(padding: pad, shape: shape, textStyle: label, backgroundColor: GiColors.violet, foregroundColor: Colors.white)),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(padding: pad, shape: shape, textStyle: label, foregroundColor: on, side: BorderSide(color: on.withValues(alpha: .3)))),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(shape: shape, textStyle: label, foregroundColor: on)),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: GiColors.violet, linearTrackColor: on.withValues(alpha: .1), linearMinHeight: 6, borderRadius: BorderRadius.circular(6)),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: Colors.white,
      contentTextStyle: label.copyWith(color: Colors.black, fontWeight: FontWeight.w500),
      actionTextColor: GiColors.violet,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    dialogTheme: base.dialogTheme.copyWith(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      titleTextStyle: TextStyle(fontFamily: font, fontSize: 20, fontWeight: FontWeight.w700, color: on),
      contentTextStyle: TextStyle(fontFamily: font, fontSize: 15, height: 1.4, color: on.withValues(alpha: .8)),
    ),
  );
}

/// Envuelve una pantalla con el estilo de Inf Gallery.
class GiPage extends StatelessWidget {
  final Widget child;
  const GiPage({super.key, required this.child});
  @override
  Widget build(BuildContext context) => Theme(data: giTheme(context), child: child);
}

/// Diálogo con el estilo de Inf Gallery.
Future<T?> giDialog<T>(BuildContext context, WidgetBuilder builder, {bool barrierDismissible = true}) =>
    showDialog<T>(context: context, barrierDismissible: barrierDismissible, builder: (ctx) => GiPage(child: Builder(builder: builder)));

/// Texto secundario.
TextStyle giDim(BuildContext context, [double size = 13.5]) => TextStyle(fontSize: size, height: 1.35, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .62));

bool _still(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

/// Al apoyar el dedo se hunde un poco y al soltar vuelve.
class GiPress extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double scale;
  const GiPress({super.key, required this.child, this.onTap, this.scale = .96});
  @override
  State<GiPress> createState() => _GiPressState();
}

class _GiPressState extends State<GiPress> {
  bool _down = false;

  void _set(bool v) {
    if (mounted && widget.onTap != null && _down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) => Semantics(
        button: widget.onTap != null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onTapDown: (_) => _set(true),
          onTapUp: (_) => _set(false),
          onTapCancel: () => _set(false),
          child: AnimatedScale(
            scale: _down ? widget.scale : 1,
            duration: _still(context) ? Duration.zero : Duration(milliseconds: _down ? 80 : 260),
            curve: _down ? Curves.easeOut : Curves.easeOutBack,
            child: widget.child,
          ),
        ),
      );
}

/// Siluetas con un brillo que las recorre, en vez de un círculo dando vueltas.
class GiSkeleton extends StatefulWidget {
  final Widget child;
  const GiSkeleton({super.key, required this.child});
  @override
  State<GiSkeleton> createState() => _GiSkeletonState();
}

class _GiSkeletonState extends State<GiSkeleton> with SingleTickerProviderStateMixin {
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
  Widget build(BuildContext context) {
    final on = Theme.of(context).colorScheme.onSurface;
    final low = on.withValues(alpha: .07), high = on.withValues(alpha: .15);
    return AnimatedBuilder(
      animation: _a,
      child: widget.child,
      builder: (context, child) => ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (r) => LinearGradient(
          colors: [low, high, low],
          begin: Alignment(-3 + 4 * _a.value, -.3),
          end: Alignment(-1 + 4 * _a.value, .3),
        ).createShader(r),
        child: child,
      ),
    );
  }
}

/// Un bloque de silueta.
class GiBone extends StatelessWidget {
  final double? width, height;
  final double radius;
  const GiBone({super.key, this.width, this.height, this.radius = 4});
  @override
  Widget build(BuildContext context) => Container(width: width, height: height, decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(radius)));
}

/// La cuadrícula de fotos mientras carga.
class GiGridSkeleton extends StatelessWidget {
  const GiGridSkeleton({super.key});
  @override
  Widget build(BuildContext context) => GiSkeleton(
        child: LayoutBuilder(builder: (context, box) {
          final cols = (box.maxWidth / 130).ceil().clamp(1, 12);
          final side = (box.maxWidth - 8 - 3 * (cols - 1)) / cols;
          Widget row() => Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(children: [
                  for (var i = 0; i < cols; i++) ...[if (i > 0) const SizedBox(width: 3), GiBone(width: side, height: side)],
                ]),
              );
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final rows in const [2, 3]) ...[
                const Padding(padding: EdgeInsets.fromLTRB(12, 20, 0, 12), child: GiBone(width: 120, height: 15)),
                for (var i = 0; i < rows; i++) row(),
              ],
            ]),
          );
        }),
      );
}

/// Pantalla vacía: un ícono, una línea y qué hacer.
class GiEmpty extends StatelessWidget {
  final IconData icon;
  final String title;
  final Key? titleKey;
  final String? detail;
  final List<Widget> actions;
  const GiEmpty({super.key, required this.icon, required this.title, this.titleKey, this.detail, this.actions = const []});

  @override
  Widget build(BuildContext context) {
    final on = Theme.of(context).colorScheme.onSurface;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(color: on.withValues(alpha: .07), shape: BoxShape.circle),
            child: Icon(icon, size: 36, color: on.withValues(alpha: .6)),
          ),
          const SizedBox(height: 18),
          Text(title, key: titleKey, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          if (detail != null) ...[const SizedBox(height: 6), Text(detail!, textAlign: TextAlign.center, style: giDim(context, 14))],
          for (final (i, a) in actions.indexed) Padding(padding: EdgeInsets.only(top: i == 0 ? 20 : 8), child: a),
        ]),
      ),
    );
  }
}

/// Aviso corto (blanco, con un ícono y un botón si hace falta).
void giToast(BuildContext context, String text, {bool error = false, bool ok = false, Key? key, String? action, VoidCallback? onAction}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      key: key,
      behavior: SnackBarBehavior.floating,
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      duration: Duration(milliseconds: text.length > 60 || action != null ? 5200 : 3400),
      content: Row(children: [
        if (error || ok) ...[
          Icon(error ? Icons.error_rounded : Icons.check_circle_rounded, color: error ? GiColors.red : GiColors.green, size: 22),
          const SizedBox(width: 10),
        ],
        Expanded(child: Text(text, style: const TextStyle(fontFamily: 'Figtree', fontSize: 14.5, fontWeight: FontWeight.w500, color: Colors.black))),
      ]),
      action: action == null ? null : SnackBarAction(label: action, textColor: GiColors.violet, onPressed: onAction ?? () {}),
    ));
}

/// Hoja oscura que sube desde abajo (siempre oscura, como en el visor).
Future<T?> giSheet<T>(BuildContext context, {Key? key, required String title, Widget? leading, required List<Widget> Function(BuildContext) children}) {
  final dark = giThemeFrom(ThemeData(brightness: Brightness.dark, colorScheme: ColorScheme.fromSeed(seedColor: GiColors.violet, brightness: Brightness.dark, surface: giSheetColor)), card: const Color(0xFF2A2A2A));
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: giSheetColor,
    barrierColor: Colors.black.withValues(alpha: .6),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (_) => Theme(
      data: dark,
      child: Material(
        type: MaterialType.transparency,
        child: Builder(
          builder: (ctx) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .8),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Center(
                  child: Container(margin: const EdgeInsets.only(top: 10, bottom: 14), width: 38, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                  child: Row(children: [
                    if (leading != null) ...[leading, const SizedBox(width: 12)],
                    Expanded(child: Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: Colors.white))),
                  ]),
                ),
                Flexible(child: ListView(key: key, shrinkWrap: true, padding: const EdgeInsets.only(bottom: 14), children: children(ctx))),
              ]),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Una fila con ícono y título (menús y listas).
class GiRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Color? color;
  final Widget? trailing;
  final VoidCallback? onTap;
  const GiRow({super.key, required this.icon, required this.title, this.subtitle, this.color, this.trailing, this.onTap});

  @override
  Widget build(BuildContext context) {
    final on = Theme.of(context).colorScheme.onSurface;
    return GiPress(
      scale: .985,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(children: [
          Icon(icon, size: 24, color: color ?? on.withValues(alpha: .8)),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500, color: color ?? on)),
              if (subtitle != null) Text(subtitle!, style: giDim(context, 13)),
            ]),
          ),
          if (trailing != null) trailing!,
        ]),
      ),
    );
  }
}

/// Filtro: gris cuando está apagado, blanco (o negro, en tema claro) al elegirlo.
class GiPill extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback onTap;
  const GiPill({super.key, required this.label, this.icon, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final dark = c.brightness == Brightness.dark;
    final fg = selected ? (dark ? Colors.black : Colors.white) : c.onSurface;
    return Semantics(
      selected: selected,
      child: GiPress(
        onTap: onTap,
        scale: .93,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          margin: const EdgeInsets.only(right: 8),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          height: 36,
          decoration: BoxDecoration(color: selected ? (dark ? Colors.white : Colors.black) : c.onSurface.withValues(alpha: .09), borderRadius: BorderRadius.circular(18)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[Icon(icon, size: 17, color: fg), const SizedBox(width: 6)],
            Text(label, style: TextStyle(fontFamily: 'Figtree', fontSize: 14, fontWeight: FontWeight.w500, color: fg)),
          ]),
        ),
      ),
    );
  }
}

/// Título de mes en las cuadrículas.
class GiMonth extends StatelessWidget {
  final String text;
  const GiMonth(this.text, {super.key});
  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.fromLTRB(16, 20, 16, 10), child: Text(text, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17)));
}

/// Abre una foto con un fundido corto (la miniatura crece hasta la pantalla).
Route<T> giPhotoRoute<T>(WidgetBuilder builder) => PageRouteBuilder<T>(
      transitionDuration: const Duration(milliseconds: 280),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (context, _, _) => builder(context),
      transitionsBuilder: (context, a, _, child) => FadeTransition(opacity: CurvedAnimation(parent: a, curve: Curves.easeOut), child: child),
    );

/// Lugar de una foto que todavía no tiene miniatura.
class GiThumbBox extends StatelessWidget {
  final IconData? icon;
  const GiThumbBox({super.key, this.icon});
  @override
  Widget build(BuildContext context) {
    final on = Theme.of(context).colorScheme.onSurface;
    return ColoredBox(color: on.withValues(alpha: .08), child: icon == null ? null : Center(child: Icon(icon, color: on.withValues(alpha: .35))));
  }
}

/// Las fotos aparecen con un fundido corto cuando terminan de cargar.
Widget giFadeIn(BuildContext context, Widget child, int? frame, bool sync) =>
    sync ? child : AnimatedOpacity(opacity: frame == null ? 0 : 1, duration: const Duration(milliseconds: 220), child: child);
