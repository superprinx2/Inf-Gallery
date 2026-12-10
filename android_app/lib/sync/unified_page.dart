import 'dart:async';
import 'dart:io';

import 'package:aves/sync/gi_filters.dart';
import 'package:aves/sync/gi_fullscreen.dart';
import 'package:aves/sync/google_phone_library.dart';
import 'package:aves/sync/google_photos_page.dart' show GiCloudThumb;
import 'package:aves/sync/google_picker_page.dart' show GiGooglePickerPage, GiPickerDest;
import 'package:aves/sync/pc_photos_page.dart' show GiPcThumb, GiPcViewer, loadPcLibrary;
import 'package:aves/sync/source_switcher.dart' show GiSource;
import 'package:aves/sync/sync_controller.dart';
import 'package:aves/sync/sync_page.dart' show GiColors, GiSyncPage;
import 'package:gi_core/gi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _months = ['Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio', 'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];

/// Una foto o video del almacenamiento interno del celular.
class GiPhoneItem {
  final String? path;
  final String name;
  final DateTime? date;
  final bool isVideo;
  final int size;
  final bool favorite;
  /// Miniatura (la de la galería del celular); si falta se usa el archivo.
  final Widget Function()? thumb;
  const GiPhoneItem({required this.path, required this.name, required this.date, required this.isVideo, this.size = 0, this.thumb, this.favorite = false});
}

/// Qué orígenes eligió ver el usuario (se recuerda).
class GiSourcePrefs {
  static const _key = 'giSources';
  static const askedKey = 'giSourcesAsked';

  static Future<Set<GiSource>> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getStringList(_key);
    final out = <GiSource>{for (final n in raw ?? const ['phone']) ...GiSource.values.where((s) => s.name == n)};
    return out.isEmpty ? {GiSource.phone} : out;
  }

  static Future<void> save(Set<GiSource> sources) async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_key, sources.map((e) => e.name).toList());
    await p.setBool(askedKey, true);
  }

  static Future<bool> wasAsked() async => (await SharedPreferences.getInstance()).getBool(askedKey) ?? false;
}

/// Hoja "¿Dónde quieres ver tus fotos?" con casillas: Celular · Laptop · Google Fotos.
/// Devuelve lo elegido (o null si se cerró).
Future<Set<GiSource>?> showGiSourcePicker(BuildContext context) async {
  final current = await GiSourcePrefs.load();
  if (!context.mounted) return null;
  return showModalBottomSheet<Set<GiSource>>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => _SourcePickerSheet(initial: current),
  );
}

class _SourcePickerSheet extends StatefulWidget {
  final Set<GiSource> initial;
  const _SourcePickerSheet({required this.initial});
  @override
  State<_SourcePickerSheet> createState() => _SourcePickerSheetState();
}

class _SourcePickerSheetState extends State<_SourcePickerSheet> {
  late final Set<GiSource> _sel = {...widget.initial};

  @override
  Widget build(BuildContext context) {
    final paired = SyncController.instance.pairing != null;
    Widget tile(GiSource s, IconData icon, String title, String subtitle) => CheckboxListTile(
          key: Key('pickSource_${s.name}'),
          value: _sel.contains(s),
          onChanged: (v) => setState(() => v == true ? _sel.add(s) : _sel.remove(s)),
          secondary: Icon(icon, color: GiColors.violet),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(subtitle),
        );
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text('¿Dónde quieres ver tus fotos?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Marca uno o varios: si eliges más de uno verás todo junto, ordenado por fecha.'),
          ),
          tile(GiSource.phone, Icons.smartphone_rounded, 'Celular', 'Almacenamiento interno de este celular'),
          tile(GiSource.pc, Icons.laptop_windows_rounded, 'Laptop', paired ? 'Las fotos guardadas en tu laptop (también sin conexión)' : 'Vincula tu laptop para verlas aquí'),
          tile(GiSource.google, Icons.cloud_rounded, 'Google Fotos', paired ? 'Con tu cuenta de Gmail de este celular y también a través de tu laptop' : 'Con tu cuenta de Gmail de este celular'),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FilledButton.icon(
              key: const Key('btnApplySources'),
              onPressed: _sel.isEmpty
                  ? null
                  : () async {
                      await GiSourcePrefs.save(_sel);
                      if (context.mounted) Navigator.pop(context, _sel);
                    },
              style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
              icon: const Icon(Icons.photo_library_rounded),
              label: Text(_sel.isEmpty ? 'Elige al menos uno' : 'Ver fotos'),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Abre la vista que corresponde a lo elegido. Solo "Celular" = la galería normal.
Future<void> openGiSources(BuildContext context, Set<GiSource> sources, {List<GiPhoneItem> Function()? phoneItems}) async {
  if (sources.length == 1 && sources.first == GiSource.phone) return;
  await Navigator.of(context).push(MaterialPageRoute(
    settings: const RouteSettings(name: GiUnifiedPage.routeName),
    builder: (_) => GiUnifiedPage(sources: sources, phoneItems: phoneItems),
  ));
}

/// Un elemento de cualquier origen, para la línea de tiempo combinada.
class _UItem {
  final GiSource source;
  final DateTime date;
  final String key;
  final bool isVideo;
  final GiPhoneItem? phone;
  final LibraryItem? pc;
  final Map<String, Object?>? cloud;
  final GooglePhoneItem? gphone;
  _UItem({required this.source, required this.date, required this.key, required this.isVideo, this.phone, this.pc, this.cloud, this.gphone});
}

/// Todas las fotos de los orígenes elegidos, juntas y ordenadas por fecha.
class GiUnifiedPage extends StatefulWidget {
  static const routeName = '/gi_unified';
  final Set<GiSource> sources;
  final List<GiPhoneItem> Function()? phoneItems;
  final SyncController? controller;
  const GiUnifiedPage({super.key, required this.sources, this.phoneItems, this.controller});

  @override
  State<GiUnifiedPage> createState() => _GiUnifiedPageState();
}

class _GiUnifiedPageState extends State<GiUnifiedPage> {
  SyncController get c => widget.controller ?? SyncController.instance;
  late Set<GiSource> _sources = {...widget.sources};
  List<GiPhoneItem> _phone = [];
  List<LibraryItem> _pc = [];
  bool _pcOnline = false;
  final List<Map<String, Object?>> _cloud = [];
  String? _cloudCursor;
  bool _cloudEnd = false;
  bool _loadingCloud = false;
  bool _loading = true;
  String? _cloudError;
  List<GooglePhoneItem> _gphone = [];
  String _gBase = '';
  GiSource? _only; // filtro rápido dentro de la vista
  GiFilter _filter = GiFilter.none;

  @override
  void initState() {
    super.initState();
    GiPcFavorites.instance.addListener(_onFavs);
    unawaited(GiPcFavorites.instance.load());
    _load();
  }

  @override
  void dispose() {
    GiPcFavorites.instance.removeListener(_onFavs);
    super.dispose();
  }

  void _onFavs() {
    if (mounted) setState(() {});
  }

  bool _isFav(_UItem it) => it.phone?.favorite ?? (it.pc != null && GiPcFavorites.instance.isFavorite(it.pc!.id));

  Future<void> _load() async {
    setState(() => _loading = true);
    if (_sources.contains(GiSource.phone)) _phone = widget.phoneItems?.call() ?? const [];
    // Cada origen carga por su cuenta: uno lento no frena a los demás.
    await Future.wait([
      if (_sources.contains(GiSource.pc))
        loadPcLibrary(c).then((r) {
          _pc = r.$1;
          _pcOnline = r.$2;
          if (mounted) setState(() {});
        }),
      if (_sources.contains(GiSource.google))
        () async {
          _gBase = (await GooglePhoneLibrary.instance.base()).path;
          _gphone = await GooglePhoneLibrary.instance.items();
          if (mounted) setState(() {});
          _cloud.clear();
          _cloudCursor = null;
          _cloudEnd = false;
          await _moreCloud();
        }(),
    ]);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _moreCloud() async {
    final client = c.client;
    if (_loadingCloud || _cloudEnd) return;
    if (client == null) {
      // Sin laptop: se ve lo que trajiste con tu cuenta del celular.
      _cloudEnd = true;
      return;
    }
    _loadingCloud = true;
    try {
      final page = await client.cloudList(cursor: _cloudCursor);
      if (page['error'] != null) throw SyncException(page['error'] as String);
      final items = (page['items'] as List? ?? const []).whereType<Map>().map((e) => e.cast<String, Object?>()).toList();
      _cloud.addAll(items);
      _cloudCursor = page['next'] as String?;
      _cloudEnd = _cloudCursor == null || items.isEmpty;
      _cloudError = null;
    } on SyncException catch (e) {
      _cloudError = e.message;
      _cloudEnd = true;
    } finally {
      _loadingCloud = false;
      if (mounted) setState(() {});
    }
  }

  List<_UItem> get _merged {
    final out = <_UItem>[];
    bool want(GiSource s) => _sources.contains(s) && (_only == null || _only == s);
    if (want(GiSource.phone)) {
      for (final ph in _phone) {
        out.add(_UItem(source: GiSource.phone, date: ph.date ?? DateTime(1970), key: 'ph:${ph.path ?? ph.name}', isVideo: ph.isVideo, phone: ph));
      }
    }
    if (want(GiSource.pc)) {
      for (final it in _pc) {
        out.add(_UItem(source: GiSource.pc, date: it.date, key: 'pc:${it.id}', isVideo: it.kind == MediaKind.video, pc: it));
      }
    }
    if (want(GiSource.google)) {
      for (final g in _gphone) {
        out.add(_UItem(source: GiSource.google, date: g.created ?? DateTime(1970), key: 'gm:${g.id}', isVideo: g.isVideo, gphone: g));
      }
      for (final m in _cloud) {
        final t = m['taken'];
        out.add(_UItem(
          source: GiSource.google,
          date: t is num ? DateTime.fromMillisecondsSinceEpoch(t.toInt()) : DateTime(1970),
          key: 'gp:${m['id']}',
          isVideo: false,
          cloud: m,
        ));
      }
    }
    out.sort((a, b) => b.date.compareTo(a.date));
    if (_filter.isEmpty) return out;
    return out.where((it) => _filter.matches(isVideo: it.isVideo, favorite: _isFav(it), date: it.date.year <= 1970 ? null : it.date)).toList();
  }

  Future<void> _change() async {
    final sel = await showGiSourcePicker(context);
    if (sel == null || !mounted) return;
    if (sel.length == 1 && sel.first == GiSource.phone) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _sources = sel;
      _only = null;
    });
    await _load();
  }

  Future<void> _addFromGoogle() async {
    await Navigator.of(context).push(MaterialPageRoute(
      settings: const RouteSettings(name: GiGooglePickerPage.routeName),
      builder: (_) => GiGooglePickerPage(controller: c, autoStart: GiPickerDest.phone),
    ));
    if (mounted) await _load();
  }

  void _open(List<_UItem> list, _UItem it) {
    switch (it.source) {
      case GiSource.pc:
        final pcs = list.where((e) => e.pc != null).map((e) => e.pc!).toList();
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => GiPcViewer(items: pcs, index: pcs.indexOf(it.pc!), controller: c, online: _pcOnline)));
      case GiSource.phone:
        final path = it.phone!.path;
        if (path == null || it.isVideo) return;
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => GiFullscreenScaffold(
            title: it.phone!.name,
            body: InteractiveViewer(maxScale: 8, child: Center(child: Image.file(File(path), fit: BoxFit.contain))),
          ),
        ));
      case GiSource.google when it.gphone != null:
        final g = it.gphone!;
        final view = File('$_gBase/vista/${GooglePhoneLibrary.safe(g.id)}.jpg');
        final thumb = File('$_gBase/thumbs/${GooglePhoneLibrary.safe(g.id)}.jpg');
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => GiFullscreenScaffold(
            title: g.name,
            body: Stack(children: [
              Positioned.fill(
                child: InteractiveViewer(
                  maxScale: 8,
                  child: Center(child: Image.file(view.existsSync() ? view : thumb, fit: BoxFit.contain, errorBuilder: (_, _, _) => const _Ph(Icons.image_rounded))),
                ),
              ),
              if (g.isVideo)
                Builder(
                  builder: (context) => Positioned(
                    left: 16,
                    right: 16,
                    bottom: GiFullscreen.bottomInset(context),
                    child: const Text('Video: vista previa. El video completo está en tu Google Fotos.', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70)),
                  ),
                ),
            ]),
          ),
        ));
      case GiSource.google:
        final id = it.cloud!['id'] as String;
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => GiFullscreenScaffold(
            title: (it.cloud!['name'] as String?) ?? 'Google Fotos',
            body: InteractiveViewer(maxScale: 6, child: Center(child: AspectRatio(aspectRatio: 1, child: GiCloudThumb(id: id, controller: c)))),
          ),
        ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final merged = _merged;
    final groups = <String, List<_UItem>>{};
    for (final it in merged) {
      final label = it.date.year <= 1970 ? 'Sin fecha' : '${_months[it.date.month - 1]} ${it.date.year}';
      groups.putIfAbsent(label, () => []).add(it);
    }
    int count(GiSource s) => switch (s) { GiSource.phone => _phone.length, GiSource.pc => _pc.length, GiSource.google => _cloud.length + _gphone.length };
    String label(GiSource s) => switch (s) { GiSource.phone => 'Celular', GiSource.pc => 'Laptop', GiSource.google => 'Google Fotos' };
    IconData icon(GiSource s) => switch (s) { GiSource.phone => Icons.smartphone_rounded, GiSource.pc => Icons.laptop_windows_rounded, GiSource.google => Icons.cloud_rounded };
    final ordered = [GiSource.phone, GiSource.pc, GiSource.google].where(_sources.contains).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(_sources.length > 1 ? 'Todas mis fotos' : label(_sources.first)),
        actions: [
          if (_sources.contains(GiSource.google))
            IconButton(key: const Key('btnUniAddGoogle'), tooltip: 'Traer fotos de mi Google Fotos', onPressed: _addFromGoogle, icon: const Icon(Icons.add_photo_alternate_rounded)),
          IconButton(key: const Key('btnUnifiedSources'), tooltip: 'Elegir de dónde ver', onPressed: _change, icon: const Icon(Icons.tune_rounded)),
          IconButton(key: const Key('btnUnifiedRefresh'), tooltip: 'Actualizar', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded)),
        ],
      ),
      body: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.depth == 0 && n.metrics.axis == Axis.vertical && n.metrics.pixels > n.metrics.maxScrollExtent - 600 && _sources.contains(GiSource.google)) _moreCloud();
          return false;
        },
        child: CustomScrollView(slivers: [
          SliverToBoxAdapter(
            child: SizedBox(
              height: 52,
              child: SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(12, 8, 12, 4), child: Row(children: [
                if (ordered.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(key: const Key('uniAll'), label: Text('Todo · ${merged.length}'), selected: _only == null, onSelected: (_) => setState(() => _only = null)),
                  ),
                for (final s in ordered)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      key: Key('uni_${s.name}'),
                      avatar: Icon(icon(s), size: 16),
                      label: Text('${label(s)} · ${count(s)}${s == GiSource.google && !_cloudEnd ? '+' : ''}'),
                      selected: _only == s || ordered.length == 1,
                      onSelected: (_) => setState(() => _only = _only == s ? null : s),
                    ),
                  ),
              ])),
            ),
          ),
          SliverToBoxAdapter(
            child: GiFilterBar(
              value: _filter,
              shown: merged.length,
              dates: [for (final p in _phone) p.date, for (final p in _pc) p.date, for (final g in _gphone) g.created],
              onChanged: (f) => setState(() => _filter = f),
            ),
          ),
          if (_sources.contains(GiSource.pc) && !_pcOnline && _pc.isNotEmpty)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Text('Laptop sin conexión: mostrando lo guardado en este celular.', key: Key('uniPcOffline'), style: TextStyle(color: GiColors.amber)),
              ),
            ),
          if (_cloudError != null && _sources.contains(GiSource.google))
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Row(children: [
                  Expanded(child: Text(_cloudError!, key: const Key('uniCloudError'), style: const TextStyle(color: GiColors.amber))),
                  if (c.pairing == null)
                    TextButton(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(settings: const RouteSettings(name: GiSyncPage.routeName), builder: (_) => GiSyncPage(controller: c))),
                      child: const Text('Vincular'),
                    ),
                ]),
              ),
            ),
          if (_sources.contains(GiSource.google) && _gphone.isEmpty && _cloud.isEmpty && !_loading)
            SliverToBoxAdapter(
              child: Card(
                key: const Key('uniGoogleSignIn'),
                margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    const Row(children: [
                      Icon(Icons.cloud_rounded, color: GiColors.violet),
                      SizedBox(width: 8),
                      Expanded(child: Text('Ve tu Google Fotos aquí', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
                    ]),
                    const SizedBox(height: 6),
                    const Text('Entra con la cuenta de Gmail de este celular y elige qué fotos ver. No necesitas la laptop.'),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      key: const Key('btnUniGoogleSignIn'),
                      onPressed: _addFromGoogle,
                      icon: const Icon(Icons.login_rounded),
                      label: const Text('Entrar con mi cuenta de Google'),
                    ),
                  ]),
                ),
              ),
            ),
          if (_loading && merged.isEmpty) const SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator())),
          if (!_loading && merged.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: Padding(padding: EdgeInsets.all(32), child: Text('No hay fotos para mostrar aquí todavía.', key: Key('uniEmpty'), textAlign: TextAlign.center))),
            ),
          for (final g in groups.entries) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
                child: Text(g.key, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 130, mainAxisSpacing: 3, crossAxisSpacing: 3),
                delegate: SliverChildBuilderDelegate(
                  (context, i) {
                    final it = g.value[i];
                    return GestureDetector(
                      key: Key('uniTile_${it.key}'),
                      onTap: () => _open(merged, it),
                      child: Stack(fit: StackFit.expand, children: [
                        _thumb(it),
                        if (ordered.length > 1)
                          Positioned(
                            left: 4,
                            top: 4,
                            child: Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                              child: Icon(icon(it.source), size: 13, color: Colors.white),
                            ),
                          ),
                      ]),
                    );
                  },
                  childCount: g.value.length,
                ),
              ),
            ),
          ],
          if (_sources.contains(GiSource.google) && _loadingCloud)
            const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))),
          const SliverToBoxAdapter(child: SizedBox(height: 40)),
        ]),
      ),
    );
  }

  Widget _thumb(_UItem it) {
    switch (it.source) {
      case GiSource.phone:
        final ph = it.phone!;
        if (ph.thumb != null) return ph.thumb!();
        if (ph.path != null && !ph.isVideo) return Image.file(File(ph.path!), fit: BoxFit.cover, cacheWidth: 260, errorBuilder: (_, _, _) => const _Ph(Icons.image_rounded));
        return _Ph(ph.isVideo ? Icons.movie_rounded : Icons.image_rounded);
      case GiSource.pc:
        return GiPcThumb(item: it.pc!, controller: c, online: _pcOnline);
      case GiSource.google when it.gphone != null:
        return Stack(fit: StackFit.expand, children: [
          Image.file(File('$_gBase/thumbs/${GooglePhoneLibrary.safe(it.gphone!.id)}.jpg'), fit: BoxFit.cover, cacheWidth: 260, errorBuilder: (_, _, _) => const _Ph(Icons.cloud_rounded)),
          if (it.isVideo) const Positioned(right: 4, bottom: 4, child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 20)),
        ]);
      case GiSource.google:
        return GiCloudThumb(id: it.cloud!['id'] as String, controller: c);
    }
  }
}

class _Ph extends StatelessWidget {
  final IconData icon;
  const _Ph(this.icon);
  @override
  Widget build(BuildContext context) => Container(color: Colors.black12, child: Icon(icon, color: Colors.black38));
}
