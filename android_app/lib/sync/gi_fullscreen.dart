import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'gi_kit.dart';

/// Visor a pantalla completa: se abre sin barras (ni la de arriba ni los botones
/// de Android); un toque las muestra u oculta. Lo que va abajo (p. ej. "Original")
/// usa [GiFullscreen.bottomInset] para no quedar nunca debajo de los botones.
class GiFullscreenScaffold extends StatefulWidget {
  final String title;
  final List<Widget> actions;
  final Widget body;
  final bool startHidden;

  const GiFullscreenScaffold({super.key, required this.title, this.actions = const [], required this.body, this.startHidden = true});

  @override
  State<GiFullscreenScaffold> createState() => _GiFullscreenScaffoldState();
}

/// Datos que el contenido del visor puede leer.
class GiFullscreen extends InheritedWidget {
  final bool chromeVisible;
  const GiFullscreen({super.key, required this.chromeVisible, required super.child});

  static GiFullscreen? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<GiFullscreen>();

  /// Margen inferior seguro: por encima de los botones de Android aunque aparezcan.
  static double bottomInset(BuildContext context) {
    final mq = MediaQuery.of(context);
    final nav = mq.viewPadding.bottom > mq.padding.bottom ? mq.viewPadding.bottom : mq.padding.bottom;
    return nav + 20;
  }

  @override
  bool updateShouldNotify(GiFullscreen oldWidget) => oldWidget.chromeVisible != chromeVisible;
}

class _GiFullscreenScaffoldState extends State<GiFullscreenScaffold> {
  late bool _visible = !widget.startHidden;

  @override
  void initState() {
    super.initState();
    _apply();
  }

  void _apply() {
    SystemChrome.setEnabledSystemUIMode(_visible ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky);
  }

  void _toggle() {
    setState(() => _visible = !_visible);
    _apply();
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GiPage(child: Scaffold(
      key: const Key('giFullscreen'),
      backgroundColor: Colors.black,
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: AnimatedOpacity(
          opacity: _visible ? 1 : 0,
          duration: const Duration(milliseconds: 180),
          child: IgnorePointer(
            ignoring: !_visible,
            child: AppBar(
              key: const Key('giFullscreenBar'),
              backgroundColor: Colors.transparent,
              flexibleSpace: const DecoratedBox(
                decoration: BoxDecoration(gradient: LinearGradient(colors: [Colors.black87, Colors.transparent], begin: Alignment.topCenter, end: Alignment.bottomCenter)),
              ),
              foregroundColor: Colors.white,
              title: Text(widget.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.white), maxLines: 1, overflow: TextOverflow.ellipsis),
              actions: widget.actions,
            ),
          ),
        ),
      ),
      body: GestureDetector(
        key: const Key('giFullscreenTap'),
        behavior: HitTestBehavior.translucent,
        onTap: _toggle,
        child: GiFullscreen(chromeVisible: _visible, child: widget.body),
      ),
    ));
  }
}
