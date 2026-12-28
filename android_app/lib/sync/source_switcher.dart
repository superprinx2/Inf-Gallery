import 'package:aves/sync/google_photos_page.dart';
import 'package:aves/sync/pc_photos_page.dart';
import 'package:aves/sync/gi_kit.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:aves/sync/sync_page.dart' show GiColors;
import 'package:aves/sync/unified_page.dart';

export 'package:aves/sync/unified_page.dart' show GiPhoneItem, GiSourcePrefs, GiUnifiedPage, openGiSources, showGiSourcePicker;
import 'package:material_ui/material_ui.dart';

/// Dónde están las fotos que estás viendo.
enum GiSource { phone, google, pc }

/// Filtro por ubicación del contenido: 📱 Celular · ☁️ Google Fotos · 💻 Mi PC.
class GiSourceSwitcher extends StatelessWidget {
  final GiSource current;
  const GiSourceSwitcher({super.key, this.current = GiSource.phone});

  void _go(BuildContext context, GiSource s) {
    if (s == current) return;
    final nav = Navigator.of(context);
    switch (s) {
      case GiSource.google:
        nav.push(MaterialPageRoute(settings: const RouteSettings(name: GiGooglePhotosPage.routeName), builder: (_) => const GiGooglePhotosPage()));
      case GiSource.pc:
        nav.push(MaterialPageRoute(settings: const RouteSettings(name: GiPcPhotosPage.routeName), builder: (_) => const GiPcPhotosPage()));
      case GiSource.phone:
        nav.maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget chip(GiSource s, IconData icon, String label) {
      final sel = s == current;
      return Expanded(
        child: GiPress(
          key: Key('source_${s.name}'),
          onTap: () => _go(context, s),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(vertical: 9),
            decoration: BoxDecoration(
              color: sel ? Colors.white : Colors.transparent,
              borderRadius: BorderRadius.circular(22),
            ),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 18, color: sel ? Colors.black : Colors.white70),
              const SizedBox(width: 6),
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: sel ? Colors.black : Colors.white70, fontWeight: sel ? FontWeight.w600 : FontWeight.w500, fontSize: 13)),
              ),
            ]),
          ),
        ),
      );
    }

    return Material(
      key: const Key('giSourceSwitcher'),
      color: Colors.black.withValues(alpha: .72),
      elevation: 6,
      borderRadius: BorderRadius.circular(26),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(children: [
          chip(GiSource.phone, Icons.smartphone_rounded, 'Celular'),
          chip(GiSource.google, Icons.cloud_rounded, 'Google Fotos'),
          chip(GiSource.pc, Icons.laptop_windows_rounded, 'Mi PC'),
        ]),
      ),
    );
  }
}


/// Botón de la barra superior de "Colección": "¿Dónde quieres ver tus fotos?"
/// Celular · Laptop · Google Fotos, con casillas (uno, varios o los tres).
class GiSourceMenuButton extends StatelessWidget {
  /// Fotos del celular para la vista combinada.
  final List<GiPhoneItem> Function()? phoneItems;
  const GiSourceMenuButton({super.key, this.phoneItems});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: const Key('giSourceMenu'),
      tooltip: '¿Dónde quieres ver tus fotos?',
      icon: const Icon(Icons.cloud_sync_rounded),
      onPressed: () async {
        final sel = await showGiSourcePicker(context);
        if (sel == null || !context.mounted) return;
        await openGiSources(context, sel, phoneItems: phoneItems);
      },
    );
  }
}


/// Título de "Colección" con flecha ▾: al tocarlo eliges de dónde ver tus fotos
/// (Celular · Laptop · Google Fotos). Debajo, en pequeño, lo que tienes elegido.
class GiCollectionTitle extends StatefulWidget {
  final Widget title;
  final List<GiPhoneItem> Function()? phoneItems;

  /// La galería está cargando o catalogando: ella ya muestra su propia línea debajo del título.
  final Listenable? busyChanged;
  final bool Function()? isBusy;
  const GiCollectionTitle({super.key, required this.title, this.phoneItems, this.busyChanged, this.isBusy});

  @override
  State<GiCollectionTitle> createState() => _GiCollectionTitleState();
}

class _GiCollectionTitleState extends State<GiCollectionTitle> {
  Set<GiSource>? _sources;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final s = await GiSourcePrefs.load();
    if (mounted) setState(() => _sources = s);
  }

  static String describe(Set<GiSource> s) => [
        if (s.contains(GiSource.phone)) 'Celular',
        if (s.contains(GiSource.pc)) 'Laptop',
        if (s.contains(GiSource.google)) 'Google Fotos',
      ].join(' · ');

  Future<void> _tap() async {
    final sel = await showGiSourcePicker(context);
    if (sel == null || !mounted) return;
    setState(() => _sources = sel);
    await openGiSources(context, sel, phoneItems: widget.phoneItems);
  }

  @override
  Widget build(BuildContext context) {
    final s = _sources;
    return InkWell(
      key: const Key('giCollectionTitle'),
      borderRadius: BorderRadius.circular(12),
      onTap: _tap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              widget.title,
              if (s != null)
                ListenableBuilder(
                  listenable: Listenable.merge([SyncController.instance, widget.busyChanged]),
                  builder: (context, _) => widget.isBusy?.call() ?? false ? const SizedBox() : Row(mainAxisSize: MainAxisSize.min, children: [
                    // Punto verde: la laptop está conectada ahora mismo.
                    if (SyncController.instance.state == LinkState.connected) ...[
                      Semantics(
                        label: 'Laptop conectada',
                        child: const Icon(Icons.laptop_windows_rounded, key: Key('giPcConnected'), size: 13, color: GiColors.green),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Flexible(child: Text(describe(s), key: const Key('giCollectionSources'), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, letterSpacing: 0, color: Theme.of(context).colorScheme.onSurfaceVariant))),
                  ]),
                ),
            ]),
          ),
          const Icon(Icons.expand_more_rounded, key: Key('giCollectionArrow')),
        ]),
      ),
    );
  }
}
