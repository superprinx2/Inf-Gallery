import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sync_page.dart' show GiColors;

/// Qué tipo de contenido se quiere ver.
enum GiKind { all, photo, video }

const giMonths = ['Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio', 'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];

/// Filtros básicos de búsqueda: fotos o videos, favoritos y fecha (año o mes).
/// Los mismos en modo laptop y en modo celular.
class GiFilter {
  final GiKind kind;
  final bool favorites;
  final int? year;
  final int? month; // 1..12, solo si hay año

  const GiFilter({this.kind = GiKind.all, this.favorites = false, this.year, this.month});

  static const none = GiFilter();

  bool get isEmpty => kind == GiKind.all && !favorites && year == null;

  GiFilter copyWith({GiKind? kind, bool? favorites, int? Function()? year, int? Function()? month}) => GiFilter(
        kind: kind ?? this.kind,
        favorites: favorites ?? this.favorites,
        year: year != null ? year() : this.year,
        month: month != null ? month() : (year != null ? null : this.month),
      );

  bool matches({required bool isVideo, required bool favorite, DateTime? date}) {
    if (kind == GiKind.photo && isVideo) return false;
    if (kind == GiKind.video && !isVideo) return false;
    if (favorites && !favorite) return false;
    if (year != null) {
      if (date == null || date.year != year) return false;
      if (month != null && date.month != month) return false;
    }
    return true;
  }

  String get dateLabel => year == null ? 'Fecha' : (month == null ? '$year' : '${giMonths[month! - 1]} $year');

  @override
  bool operator ==(Object other) => other is GiFilter && other.kind == kind && other.favorites == favorites && other.year == year && other.month == month;

  @override
  int get hashCode => Object.hash(kind, favorites, year, month);
}

/// Favoritos de las fotos de la laptop (se guardan en el celular).
class GiPcFavorites extends ChangeNotifier {
  GiPcFavorites._();
  static final GiPcFavorites instance = GiPcFavorites._();
  static const _k = 'gi_pc_favorites';

  Set<String> _ids = {};
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    final prefs = await SharedPreferences.getInstance();
    _ids = (prefs.getStringList(_k) ?? const []).toSet();
    _loaded = true;
    notifyListeners();
  }

  bool isFavorite(String id) => _ids.contains(id);

  @visibleForTesting
  Set<String> get debugIds => Set.unmodifiable(_ids);

  Future<void> toggle(String id) async {
    await load();
    if (!_ids.remove(id)) _ids.add(id);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_k, _ids.toList());
  }

  @visibleForTesting
  void resetForTest() {
    _ids = {};
    _loaded = false;
  }
}

/// Fila de filtros: Todo · Fotos · Videos · ★ Favoritos · 📅 Fecha.
class GiFilterBar extends StatelessWidget {
  final GiFilter value;
  final ValueChanged<GiFilter> onChanged;

  /// Fechas de lo que hay (para ofrecer solo años y meses con fotos).
  final Iterable<DateTime?> dates;
  final int? shown;

  const GiFilterBar({super.key, required this.value, required this.onChanged, required this.dates, this.shown});

  @override
  Widget build(BuildContext context) {
    Widget chip(String key, String label, bool selected, VoidCallback onTap, {IconData? icon}) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: FilterChip(
            key: Key(key),
            selected: selected,
            showCheckmark: false,
            avatar: icon == null ? null : Icon(icon, size: 18, color: selected ? Colors.white : null),
            label: Text(label, style: TextStyle(color: selected ? Colors.white : null, fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
            selectedColor: GiColors.violet,
            onSelected: (_) => onTap(),
          ),
        );
    return SizedBox(
      height: 52,
      child: SingleChildScrollView(
        key: const Key('giFilterBar'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(children: [
          chip('filterAll', 'Todo', value.kind == GiKind.all, () => onChanged(value.copyWith(kind: GiKind.all))),
          chip('filterPhotos', 'Fotos', value.kind == GiKind.photo, () => onChanged(value.copyWith(kind: value.kind == GiKind.photo ? GiKind.all : GiKind.photo)), icon: Icons.image_rounded),
          chip('filterVideos', 'Videos', value.kind == GiKind.video, () => onChanged(value.copyWith(kind: value.kind == GiKind.video ? GiKind.all : GiKind.video)),
              icon: Icons.videocam_rounded),
          chip('filterFavorites', 'Favoritos', value.favorites, () => onChanged(value.copyWith(favorites: !value.favorites)), icon: Icons.star_rounded),
          chip('filterDate', value.dateLabel, value.year != null, () async {
            final r = await showGiDatePicker(context, dates: dates, current: value);
            if (r != null) onChanged(r);
          }, icon: Icons.calendar_month_rounded),
          if (!value.isEmpty)
            Center(
              child: TextButton(
                key: const Key('filterClear'),
                onPressed: () => onChanged(GiFilter.none),
                child: Text(shown == null ? 'Quitar filtros' : 'Quitar filtros ($shown)'),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Elegir año o mes (solo los que tienen fotos). Devuelve el filtro nuevo.
Future<GiFilter?> showGiDatePicker(BuildContext context, {required Iterable<DateTime?> dates, required GiFilter current}) {
  final byYear = <int, Set<int>>{};
  for (final d in dates) {
    if (d == null || d.year <= 1970) continue;
    byYear.putIfAbsent(d.year, () => {}).add(d.month);
  }
  final years = byYear.keys.toList()..sort((a, b) => b.compareTo(a));
  return showModalBottomSheet<GiFilter>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .75),
        child: ListView(key: const Key('giDateSheet'), shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
          const Text('Elegir fecha', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          ListTile(
            key: const Key('dateAny'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.all_inclusive_rounded),
            title: const Text('Todas las fechas'),
            selected: current.year == null,
            onTap: () => Navigator.pop(ctx, current.copyWith(year: () => null)),
          ),
          if (years.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('No hay fotos con fecha.')),
          for (final y in years) ...[
            const Divider(height: 18),
            Row(children: [
              Expanded(child: Text('$y', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
              OutlinedButton(
                key: Key('dateYear_$y'),
                onPressed: () => Navigator.pop(ctx, current.copyWith(year: () => y)),
                child: const Text('Todo el año'),
              ),
            ]),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final m in (byYear[y]!.toList()..sort()))
                ChoiceChip(
                  key: Key('dateMonth_${y}_$m'),
                  label: Text(giMonths[m - 1].substring(0, 3)),
                  selected: current.year == y && current.month == m,
                  onSelected: (_) => Navigator.pop(ctx, current.copyWith(year: () => y, month: () => m)),
                ),
            ]),
          ],
        ]),
      ),
    ),
  );
}
