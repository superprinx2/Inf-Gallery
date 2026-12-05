import 'package:aves/sync/google_photos_page.dart';
import 'package:aves/sync/pc_photos_page.dart';
import 'package:aves/sync/sync_page.dart' show GiColors;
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
        child: InkWell(
          key: Key('source_${s.name}'),
          borderRadius: BorderRadius.circular(22),
          onTap: () => _go(context, s),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(vertical: 9),
            decoration: BoxDecoration(
              gradient: sel ? GiColors.gradient : null,
              borderRadius: BorderRadius.circular(22),
            ),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 18, color: sel ? Colors.white : Colors.white70),
              const SizedBox(width: 6),
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: sel ? Colors.white : Colors.white70, fontWeight: sel ? FontWeight.w800 : FontWeight.w500, fontSize: 13)),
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
