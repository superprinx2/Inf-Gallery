import 'package:aves/locale/aves_locale.dart';
import 'package:aves/model/filters/date.dart';
import 'package:aves/model/filters/favourite.dart';
import 'package:aves/model/filters/filters.dart';
import 'package:aves/model/filters/mime.dart';
import 'package:aves/model/source/collection_lens.dart';
import 'package:material_ui/material_ui.dart';

import 'gi_filters.dart';

/// Los filtros básicos de Inf Gallery aplicados a la galería del celular
/// (por dentro usa los filtros de la galería: tipo, favoritos y fecha).
class GiPhoneFilters {
  static bool isOurs(CollectionFilter f) =>
      f == MimeFilter.image || f == MimeFilter.video || f == FavouriteFilter.instance || (f is DateFilter && (f.level == DateLevel.y || f.level == DateLevel.ym) && f.date != null);

  /// Lo que hay elegido ahora en la galería.
  static GiFilter fromFilters(Iterable<CollectionFilter> filters) {
    var kind = GiKind.all;
    var fav = false;
    int? year, month;
    for (final f in filters) {
      if (f == MimeFilter.image) kind = GiKind.photo;
      if (f == MimeFilter.video) kind = GiKind.video;
      if (f == FavouriteFilter.instance) fav = true;
      if (f is DateFilter && f.date != null && (f.level == DateLevel.y || f.level == DateLevel.ym)) {
        year = f.date!.year;
        month = f.level == DateLevel.ym ? f.date!.month : null;
      }
    }
    return GiFilter(kind: kind, favorites: fav, year: year, month: month);
  }

  /// Los filtros de la galería que equivalen a [f].
  static Set<CollectionFilter> toFilters(GiFilter f) => {
        if (f.kind == GiKind.photo) MimeFilter.image,
        if (f.kind == GiKind.video) MimeFilter.video,
        if (f.favorites) FavouriteFilter.instance,
        if (f.year != null) DateFilter(ACalendar.gregorian, f.month == null ? DateLevel.y : DateLevel.ym, DateTime(f.year!, f.month ?? 1)),
      };

  static void apply(CollectionLens collection, GiFilter f) {
    for (final old in collection.filters.where(isOurs).toList()) {
      collection.removeFilter(old);
    }
    final add = toFilters(f);
    if (add.isNotEmpty) collection.addFilters(add);
  }

  /// Hoja con los filtros (Todo · Fotos · Videos · Favoritos · Fecha).
  static Future<void> show(BuildContext context, CollectionLens collection) async {
    var value = fromFilters(collection.filters);
    final dates = collection.source.visibleEntries.map((e) => e.bestDate).toList();
    final r = await showModalBottomSheet<GiFilter>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('Filtrar', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
              GiFilterBar(value: value, dates: dates, onChanged: (f) => set(() => value = f)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: FilledButton(key: const Key('btnApplyGiFilters'), onPressed: () => Navigator.pop(ctx, value), child: const Text('Aplicar')),
              ),
            ]),
          ),
        ),
      ),
    );
    if (r != null) apply(collection, r);
  }
}
