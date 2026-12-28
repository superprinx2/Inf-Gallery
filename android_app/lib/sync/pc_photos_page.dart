import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aves/services/common/services.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:aves/sync/gi_filters.dart';
import 'package:aves/sync/gi_fullscreen.dart';
import 'package:aves/sync/gi_kit.dart';
import 'package:aves/sync/sync_page.dart' show GiColors, GiSyncPage, formatBytes;
import 'package:gi_core/gi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

/// Caché en el celular de las fotos de la laptop: la lista, las miniaturas y las
/// fotos abiertas. Así se pueden seguir viendo aunque la laptop esté apagada.
class PcPhotoCache {
  PcPhotoCache._();
  static final PcPhotoCache instance = PcPhotoCache._();

  /// Para pruebas.
  Future<Directory> Function() _baseDirProvider = () async => Directory('${(await getApplicationSupportDirectory()).path}/pc_cache');
  Future<Directory> Function() get baseDirProvider => _baseDirProvider;

  /// Cambiar la carpeta de la caché (también olvida la anterior).
  set baseDirProvider(Future<Directory> Function() f) {
    _baseDirProvider = f;
    _base = null;
  }

  Directory? _base;

  Future<Directory> base() async => _base ??= await _baseDirProvider();
  final Map<String, Directory> _subs = {};
  Future<Directory> _sub(String name) async {
    final known = _subs[name];
    if (known != null && known.existsSync()) return known;
    final d = Directory('${(await base()).path}/$name');
    await d.create(recursive: true);
    return _subs[name] = d;
  }

  static String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  Future<File> thumbFile(String id) async => File('${(await _sub('thumbs')).path}/${_safe(id)}.jpg');
  // ".none2": las marcas antiguas (".none") eran de antes de que la laptop
  // supiera hacer miniaturas de videos y HEIC, así que se ignoran.
  Future<File> noThumbMarker(String id) async => File('${(await _sub('thumbs')).path}/${_safe(id)}.none2');
  /// Vista grande (≈1920 px) para el visor: carga rápido y funciona con HEIC.
  Future<File> previewFile(String id) async => File('${(await _sub('preview')).path}/${_safe(id)}.jpg');

  Future<String?> loadRev() async {
    try {
      final f = File('${(await base()).path}/biblioteca.rev');
      return await f.exists() ? (await f.readAsString()).trim() : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveRev(String? rev) async {
    if (rev == null || rev.isEmpty) return;
    final b = await base();
    await b.create(recursive: true);
    await File('${b.path}/biblioteca.rev').writeAsString(rev);
  }
  Future<File> fullFile(LibraryItem it) async {
    final ext = it.name.contains('.') ? it.name.substring(it.name.lastIndexOf('.')) : '';
    return File('${(await _sub('full')).path}/${_safe(it.id)}$ext');
  }

  Future<List<LibraryItem>> loadList() async {
    try {
      final f = File('${(await base()).path}/biblioteca.json');
      if (!await f.exists()) return [];
      final j = jsonDecode(await f.readAsString());
      return (j as List).map(LibraryItem.fromJson).whereType<LibraryItem>().toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveList(List<LibraryItem> items) async {
    final b = await base();
    await b.create(recursive: true);
    final f = File('${b.path}/biblioteca.json');
    await f.writeAsString(jsonEncode(items.map((e) => e.toJson()).toList()));
  }

  Future<int> sizeBytes() async {
    final b = await base();
    if (!await b.exists()) return 0;
    var total = 0;
    await for (final e in b.list(recursive: true)) {
      if (e is File) total += await e.length();
    }
    return total;
  }

  /// Borra la caché archivo por archivo; si alguno está en uso, lo salta.
  /// Devuelve los bytes liberados.
  Future<int> clear() async {
    final b = await base();
    if (!await b.exists()) return 0;
    var freed = 0;
    await for (final e in b.list(recursive: true)) {
      if (e is! File) continue;
      try {
        final len = await e.length();
        await e.delete();
        freed += len;
      } catch (_) {}
    }
    try {
      await b.delete(recursive: true);
    } catch (_) {}
    _subs.clear();
    return freed;
  }

  /// Mantiene la caché de fotos completas bajo [maxBytes] (borra las más antiguas).
  Future<void> trimFull({int maxBytes = 1024 * 1024 * 1024}) async {
    final files = <File, FileStat>{};
    for (final name in ['full', 'preview']) {
      await for (final e in (await _sub(name)).list()) {
        if (e is File) files[e] = await e.stat();
      }
    }
    var total = files.values.fold<int>(0, (s, st) => s + st.size);
    if (total <= maxBytes) return;
    final sorted = files.entries.toList()..sort((a, b) => a.value.accessed.compareTo(b.value.accessed));
    for (final e in sorted) {
      if (total <= maxBytes) break;
      total -= e.value.size;
      await e.key.delete().catchError((_) => e.key);
    }
  }
}

/// Se cancela cuando la miniatura sale de la pantalla antes de empezar a bajar.
class GiPcCancel {
  bool cancelled = false;
  void Function()? _onCancel;
  void cancel() {
    cancelled = true;
    _onCancel?.call();
  }
}

class GiPcCancelled implements Exception {
  const GiPcCancelled();
}

/// Descargas desde la laptop por la red local:
/// - una sola conexión persistente (keep-alive), sin abrir una nueva por foto;
/// - dos carriles: el visor (prioridad alta) nunca espera a las miniaturas;
/// - lo último pedido (lo que está en pantalla) va primero, y lo que ya se pasó
///   al hacer scroll se descarta.
class GiPcFetch {
  static final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..idleTimeout = const Duration(seconds: 30)
    ..maxConnectionsPerHost = 12;
  static const maxLow = 8, maxHigh = 3;
  static int _low = 0, _high = 0;
  static final List<(Completer<void>, GiPcCancel?)> _lowQ = [], _highQ = [];

  static Future<void> _acquire(bool high, GiPcCancel? cancel) async {
    if (cancel?.cancelled == true) throw const GiPcCancelled();
    if (high ? _high < maxHigh : _low < maxLow) {
      high ? _high++ : _low++;
      return;
    }
    final q = high ? _highQ : _lowQ;
    final job = (Completer<void>(), cancel);
    q.add(job);
    cancel?._onCancel = () {
      if (q.remove(job) && !job.$1.isCompleted) job.$1.completeError(const GiPcCancelled());
    };
    await job.$1.future; // el que libera nos pasa su lugar
  }

  static void _release(bool high) {
    final q = high ? _highQ : _lowQ;
    while (q.isNotEmpty) {
      final j = q.removeLast();
      if (j.$2?.cancelled == true) {
        if (!j.$1.isCompleted) j.$1.completeError(const GiPcCancelled());
        continue;
      }
      j.$1.complete();
      return;
    }
    high ? _high-- : _low--;
  }

  /// true = descargado; false = la laptop no tiene ese recurso (404).
  static Future<bool> fetch(SyncClient client, String path, Map<String, String> query, File target, {bool high = false, GiPcCancel? cancel}) async {
    await _acquire(high, cancel);
    try {
      if (cancel?.cancelled == true) throw const GiPcCancelled();
      final uri = await client.fileUri(path, query);
      final req = await _http.getUrl(uri).timeout(const Duration(seconds: 8));
      client.authHeaders.forEach(req.headers.set);
      final res = await req.close().timeout(const Duration(seconds: 60));
      if (res.statusCode == 404) {
        await res.drain<void>();
        return false;
      }
      if (res.statusCode != 200) {
        await res.drain<void>().catchError((_) {});
        throw HttpException('HTTP ${res.statusCode}');
      }
      final part = File('${target.path}.part');
      final sink = part.openWrite();
      try {
        await sink.addStream(res).timeout(const Duration(minutes: 5));
      } finally {
        await sink.close();
      }
      await part.rename(target.path);
      return true;
    } finally {
      _release(high);
    }
  }
}

/// Baja la lista de la laptop (sin volver a bajarla si no cambió). Devuelve null si no responde.
Future<List<LibraryItem>?> fetchPcLibrary(SyncClient client) async {
  final cache = PcPhotoCache.instance;
  final rev = await cache.loadRev();
  final all = <LibraryItem>[];
  var offset = 0;
  String? newRev;
  while (true) {
    final r = await client.library(offset: offset, limit: 2000, rev: offset == 0 ? rev : null);
    if (r['unchanged'] == true) {
      final cached = await cache.loadList();
      if (cached.isNotEmpty) return cached;
      // La caché se borró: pedir todo de nuevo.
      await cache.saveRev('-');
      return fetchPcLibrary(client);
    }
    newRev ??= r['rev'] as String?;
    final page = (r['items'] as List? ?? const []).map(LibraryItem.fromJson).whereType<LibraryItem>().toList();
    all.addAll(page);
    offset += page.length;
    final total = (r['total'] as num?)?.toInt() ?? all.length;
    if (page.isEmpty || offset >= total || offset >= 200000) break;
  }
  await cache.saveList(all);
  await cache.saveRev(newRev);
  return all;
}

/// Fotos de la laptop: primero lo guardado en el celular y luego lo de la laptop si responde.
/// Devuelve (fotos, conectado).
Future<(List<LibraryItem>, bool)> loadPcLibrary(SyncController c) async {
  final cached = await PcPhotoCache.instance.loadList();
  final client = c.client;
  if (client == null) return (cached, false);
  try {
    final all = await fetchPcLibrary(client);
    return (all ?? cached, true);
  } on SyncException {
    return (cached, false);
  }
}

/// Pantalla "Fotos en mi PC".
class GiPcPhotosPage extends StatefulWidget {
  static const routeName = '/gi_pc_photos';
  final SyncController? controller;
  const GiPcPhotosPage({super.key, this.controller});

  @override
  State<GiPcPhotosPage> createState() => _GiPcPhotosPageState();
}

class _GiPcPhotosPageState extends State<GiPcPhotosPage> {
  SyncController get c => widget.controller ?? SyncController.instance;
  List<LibraryItem> _items = [];
  final ScrollController _scroll = ScrollController();
  bool _online = false;
  bool _loading = true;
  String? _error;
  GiFilter _filter = GiFilter.none;
  final _favs = GiPcFavorites.instance;

  @override
  void initState() {
    super.initState();
    _favs.addListener(_onFavs);
    unawaited(_favs.load());
    c.addListener(_onLink);
    _load();
  }

  @override
  void dispose() {
    _favs.removeListener(_onFavs);
    c.removeListener(_onLink);
    _scroll.dispose();
    super.dispose();
  }

  void _onFavs() {
    if (mounted) setState(() {});
  }

  // Si la laptop se conecta con la página abierta, se actualiza sola.
  void _onLink() {
    if (mounted && !_online && !_loading && c.state == LinkState.connected) unawaited(_refresh());
  }

  List<LibraryItem> get _visible => _filter.isEmpty
      ? _items
      : _items.where((it) => _filter.matches(isVideo: it.kind == MediaKind.video, favorite: _favs.isFavorite(it.id), date: it.date)).toList();

  Future<void> _load() async {
    final cached = await PcPhotoCache.instance.loadList();
    if (mounted) setState(() => _items = cached);
    await _refresh();
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final client = c.client;
    if (client == null) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _online = false;
        _error = 'Sin vincular';
      });
      return;
    }
    try {
      final all = await fetchPcLibrary(client) ?? _items;
      unawaited(PcPhotoCache.instance.trimFull());
      if (!mounted) return;
      setState(() {
        _items = all;
        _online = true;
        _loading = false;
      });
    } on SyncException catch (e) {
      if (!mounted) return;
      setState(() {
        _online = false;
        _loading = false;
        _error = e.statusCode == 409 ? e.message : null;
      });
    }
  }

  Map<String, List<LibraryItem>> get _byMonth {
    const months = ['Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio', 'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];
    final out = <String, List<LibraryItem>>{};
    for (final it in _visible) {
      out.putIfAbsent('${months[it.date.month - 1]} ${it.date.year}', () => []).add(it);
    }
    return out;
  }

  Future<void> _clearCache() async {
    final size = await PcPhotoCache.instance.sizeBytes();
    if (!mounted) return;
    final ok = await giDialog<bool>(
      context,
      (ctx) => AlertDialog(
        title: const Text('¿Borrar la caché?'),
        content: Text('Libera ${formatBytes(size)}. Tus fotos siguen en la laptop.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(key: const Key('btnConfirmClearCache'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Borrar caché')),
        ],
      ),
    );
    if (ok != true) return;
    final freed = await PcPhotoCache.instance.clear();
    if (!mounted) return;
    setState(() => _items = _online ? _items : []);
    giToast(context, 'Caché borrada (${formatBytes(freed)} liberados)', ok: true);
  }

  @override
  Widget build(BuildContext context) {
    final groups = _byMonth;
    final visible = _visible;
    return GiPage(child: Scaffold(
      appBar: AppBar(
        title: const Text('Fotos en mi PC'),
        actions: [
          IconButton(key: const Key('btnRefreshPc'), tooltip: 'Actualizar', onPressed: _loading ? null : _refresh, icon: const Icon(Icons.refresh_rounded)),
          IconButton(key: const Key('btnClearCache'), tooltip: 'Borrar caché', onPressed: _clearCache, icon: const Icon(Icons.cleaning_services_rounded)),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        // Barra para saltar rápido entre miles de fotos.
        child: Scrollbar(
          controller: _scroll,
          interactive: true,
          thickness: 8,
          radius: const Radius.circular(8),
          child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(child: _StatusBar(online: _online, loading: _loading, count: _items.length, error: _error, pcName: c.pcName)),
            if (_items.isNotEmpty)
              SliverToBoxAdapter(
                child: GiFilterBar(value: _filter, shown: visible.length, dates: _items.map((e) => e.date), onChanged: (f) => setState(() => _filter = f)),
              ),
            if (_items.isNotEmpty && visible.isEmpty)
              SliverToBoxAdapter(
                child: GiEmpty(
                  icon: Icons.filter_alt_off_rounded,
                  title: 'Nada con esos filtros',
                  titleKey: const Key('pcNoMatch'),
                  actions: [OutlinedButton(onPressed: () => setState(() => _filter = GiFilter.none), child: const Text('Quitar filtros'))],
                ),
              ),
            if (_items.isEmpty && _loading) const SliverToBoxAdapter(child: GiGridSkeleton()),
            if (_items.isEmpty && !_loading)
              SliverFillRemaining(
                hasScrollBody: false,
                child: GiEmpty(
                  icon: Icons.laptop_windows_rounded,
                  title: c.pairing == null ? 'Vincula tu laptop' : 'Aún no hay fotos de tu laptop',
                  detail: 'Abre el programa en la laptop, en el mismo Wi-Fi.',
                  actions: [
                    if (c.pairing == null)
                      FilledButton(
                        onPressed: () async {
                          await Navigator.of(context).push(MaterialPageRoute(settings: const RouteSettings(name: GiSyncPage.routeName), builder: (_) => GiSyncPage(controller: c)));
                          if (mounted) await _refresh();
                        },
                        child: const Text('Vincular'),
                      )
                    else
                      OutlinedButton(onPressed: _refresh, child: const Text('Reintentar')),
                  ],
                ),
              ),
            for (final g in groups.entries) ...[
              SliverToBoxAdapter(
                child: GiMonth(g.key),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 130, mainAxisSpacing: 3, crossAxisSpacing: 3),
                  delegate: SliverChildBuilderDelegate(
                    (context, i) {
                      final it = g.value[i];
                      return GiPress(
                        key: Key('pcThumb_${it.name}'),
                        onTap: () => Navigator.of(context).push(giPhotoRoute(
                          (_) => GiPcViewer(items: visible, index: visible.indexOf(it), controller: c, online: _online),
                        )),
                        child: Stack(fit: StackFit.expand, children: [
                          Hero(tag: 'pc_${it.id}', child: GiPcThumb(item: it, controller: c, online: _online)),
                          if (_favs.isFavorite(it.id))
                            const Positioned(right: 4, top: 4, child: Icon(Icons.star_rounded, size: 18, color: Colors.amber, shadows: [Shadow(blurRadius: 4)])),
                        ]),
                      );
                    },
                    childCount: g.value.length,
                  ),
                ),
              ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 40)),
          ],
          ),
        ),
      ),
    ));
  }
}

class _StatusBar extends StatelessWidget {
  final bool online, loading;
  final int count;
  final String? error;
  final String pcName;
  const _StatusBar({required this.online, required this.loading, required this.count, required this.error, required this.pcName});

  @override
  Widget build(BuildContext context) {
    final color = online ? GiColors.green : GiColors.amber;
    final text = loading
        ? 'Conectando con $pcName…'
        : online
            ? 'Conectado a $pcName · $count fotos y videos'
            : (error ?? 'Sin conexión · mostrando lo guardado aquí');
    return Padding(
      key: const Key('pcStatus'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Row(children: [
        if (loading)
          const SizedBox(width: 10, height: 10, child: CircularProgressIndicator(strokeWidth: 2))
        else
          Container(width: 10, height: 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 10),
        Expanded(child: Text(text, key: const Key('pcStatusText'), style: giDim(context))),
      ]),
    );
  }
}

class GiPcThumb extends StatefulWidget {
  final LibraryItem item;
  final SyncController controller;
  final bool online;
  const GiPcThumb({super.key, required this.item, required this.controller, required this.online});

  @override
  State<GiPcThumb> createState() => GiPcThumbState();
}

class GiPcThumbState extends State<GiPcThumb> {
  /// Miniaturas ya vistas: el visor arranca con ellas sin esperar al disco.
  static final Map<String, File> known = {};

  File? _file;
  bool _none = false;
  GiPcCancel? _cancel;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant GiPcThumb old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) {
      _cancel?.cancel();
      _file = null;
      _none = false;
      _resolve();
    } else if (old.online != widget.online && _file == null && !_none) {
      _resolve();
    }
  }

  @override
  void dispose() {
    // Ya no está en pantalla: si aún no empezó a bajar, se descarta.
    _cancel?.cancel();
    super.dispose();
  }

  Future<void> _resolve() async {
    final cache = PcPhotoCache.instance;
    final id = widget.item.id;
    final f = await cache.thumbFile(id);
    if (await f.exists()) {
      known[id] = f;
      if (mounted) setState(() => _file = f);
      return;
    }
    if (await (await cache.noThumbMarker(id)).exists()) {
      if (mounted) setState(() => _none = true);
      return;
    }
    final client = widget.controller.client;
    if (!widget.online || client == null || !mounted) return;
    final kind = widget.item.kind;
    if (kind != MediaKind.image && kind != MediaKind.video) {
      setState(() => _none = true);
      return;
    }
    final cancel = _cancel = GiPcCancel();
    try {
      final ok = await GiPcFetch.fetch(client, '/api/thumb', {'id': id}, f, cancel: cancel);
      if (ok) {
        known[id] = f;
        if (mounted && widget.item.id == id) setState(() => _file = f);
      } else {
        await (await cache.noThumbMarker(id)).writeAsString('');
        if (mounted && widget.item.id == id) setState(() => _none = true);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.item.kind == MediaKind.video;
    return Stack(fit: StackFit.expand, children: [
      if (_file != null)
        Image.file(_file!, fit: BoxFit.cover, cacheWidth: 260, gaplessPlayback: true, frameBuilder: giFadeIn, errorBuilder: (_, _, _) => const GiThumbBox(icon: Icons.broken_image_rounded))
      else
        GiThumbBox(icon: video ? Icons.movie_rounded : (_none ? Icons.image_rounded : null)),
      if (video)
        const Positioned(right: 4, bottom: 4, child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 22, shadows: [Shadow(blurRadius: 6)])),
    ]);
  }
}

/// Pide por adelantado la vista grande de una foto (las vecinas en el visor).
Future<void> giPrefetchPreview(SyncController c, LibraryItem it) async {
  final client = c.client;
  if (client == null || it.kind != MediaKind.image) return;
  final f = await PcPhotoCache.instance.previewFile(it.id);
  if (await f.exists()) return;
  try {
    await GiPcFetch.fetch(client, '/api/preview', {'id': it.id}, f);
  } catch (_) {}
}

/// Visor a pantalla completa (deslizar entre fotos, zoom con dos dedos).
class GiPcViewer extends StatefulWidget {
  final List<LibraryItem> items;
  final int index;
  final SyncController controller;
  final bool online;
  const GiPcViewer({super.key, required this.items, required this.index, required this.controller, required this.online});

  @override
  State<GiPcViewer> createState() => _GiPcViewerState();
}

class _GiPcViewerState extends State<GiPcViewer> {
  late final PageController _pc = PageController(initialPage: widget.index);
  late int _index = widget.index;

  @override
  void initState() {
    super.initState();
    _prefetch(widget.index);
  }

  void _prefetch(int i) {
    if (!widget.online) return;
    for (final j in [i + 1, i - 1, i + 2]) {
      if (j >= 0 && j < widget.items.length) unawaited(giPrefetchPreview(widget.controller, widget.items[j]));
    }
  }

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.items[_index];
    final favs = GiPcFavorites.instance;
    return ListenableBuilder(
      listenable: favs,
      builder: (context, _) => GiFullscreenScaffold(
      title: it.name,
      actions: [
        IconButton(
          key: const Key('btnPcFavorite'),
          tooltip: favs.isFavorite(it.id) ? 'Quitar de favoritos' : 'Añadir a favoritos',
          onPressed: () => favs.toggle(it.id),
          icon: Icon(favs.isFavorite(it.id) ? Icons.star_rounded : Icons.star_border_rounded, color: favs.isFavorite(it.id) ? Colors.amber : Colors.white),
        ),
        Center(child: Padding(padding: const EdgeInsets.only(right: 16), child: Text(formatBytes(it.size)))),
      ],
      body: PageView.builder(
        controller: _pc,
        itemCount: widget.items.length,
        onPageChanged: (i) {
          setState(() => _index = i);
          _prefetch(i);
        },
        itemBuilder: (context, i) => HeroMode(enabled: i == _index, child: _FullItem(key: ValueKey(widget.items[i].id), item: widget.items[i], controller: widget.controller, online: widget.online)),
      ),
      ),
    );
  }
}

class _FullItem extends StatefulWidget {
  final LibraryItem item;
  final SyncController controller;
  final bool online;
  const _FullItem({super.key, required this.item, required this.controller, required this.online});

  @override
  State<_FullItem> createState() => _FullItemState();
}

class _FullItemState extends State<_FullItem> {
  File? _file;
  late File? _thumb = GiPcThumbState.known[widget.item.id];
  String? _error;
  bool _loading = false;
  bool _original = false;

  @override
  void initState() {
    super.initState();
    _loadThumb();
    if (widget.item.kind == MediaKind.image) _loadImage();
  }

  Future<void> _loadThumb() async {
    final t = await PcPhotoCache.instance.thumbFile(widget.item.id);
    if (t.existsSync() && mounted) setState(() => _thumb = t);
  }

  Widget _photo(File f, {int? width}) => Image.file(
        f,
        cacheWidth: width,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => const Center(child: Text('Formato no compatible para vista previa', style: TextStyle(color: Colors.white70))),
      );

  Future<void> _loadImage() async {
    final cache = PcPhotoCache.instance;
    final full = await cache.fullFile(widget.item);
    if (await full.exists()) {
      if (mounted) {
        setState(() {
          _file = full;
          _original = true;
        });
      }
      return;
    }
    final preview = await cache.previewFile(widget.item.id);
    if (await preview.exists()) {
      if (mounted) setState(() => _file = preview);
      return;
    }
    final client = widget.controller.client;
    if (client == null || !widget.online) {
      if (mounted) setState(() => _error = 'Sin conexión: esta foto no está guardada en el celular.');
      return;
    }
    setState(() => _loading = true);
    try {
      // Primero la vista grande (rápida); si la laptop no la puede hacer, el original.
      if (await GiPcFetch.fetch(client, '/api/preview', {'id': widget.item.id}, preview, high: true)) {
        if (mounted) setState(() => _file = preview);
      } else {
        await GiPcFetch.fetch(client, '/api/file', {'id': widget.item.id}, full, high: true);
        if (mounted) {
          setState(() {
            _file = full;
            _original = true;
          });
        }
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo abrir: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Baja el archivo original (máxima calidad para hacer zoom).
  Future<void> loadOriginal() async {
    final client = widget.controller.client;
    if (client == null || !widget.online || _original) return;
    final full = await PcPhotoCache.instance.fullFile(widget.item);
    setState(() => _loading = true);
    try {
      if (!await full.exists()) await GiPcFetch.fetch(client, '/api/file', {'id': widget.item.id}, full, high: true);
      if (mounted) {
        setState(() {
          _file = full;
          _original = true;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo bajar el original: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _playVideo() async {
    final client = widget.controller.client;
    final cached = await PcPhotoCache.instance.fullFile(widget.item);
    final mime = widget.item.name.toLowerCase().endsWith('.mov') ? 'video/quicktime' : 'video/*';
    if (await cached.exists()) {
      final uri = await SyncNative.contentUriFor(cached.path);
      if (uri != null) await appService.open(uri, mime, forceChooser: false);
      return;
    }
    if (client == null || !widget.online) {
      setState(() => _error = 'Sin conexión: este video no está guardado en el celular.');
      return;
    }
    // Transmitir desde la laptop con la clave de solo lectura (sin descargar todo).
    final uri = await client.fileUri('/api/file', {'id': widget.item.id, 'k': SyncServer.viewKey(client.pairing.token)});
    final ok = await appService.open(uri.toString(), mime, forceChooser: false);
    if (!ok && mounted) setState(() => _error = 'No hay un reproductor de video que pueda abrirlo.');
  }

  @override
  Widget build(BuildContext context) {
    if (widget.item.kind == MediaKind.video) {
      return Stack(fit: StackFit.expand, children: [
        if (_thumb != null) Opacity(opacity: .55, child: Image.file(_thumb!, fit: BoxFit.contain)),
        Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          IconButton(key: const Key('btnPlayPcVideo'), iconSize: 96, color: Colors.white, onPressed: _playVideo, icon: const Icon(Icons.play_circle_fill_rounded)),
          if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: Colors.white70), textAlign: TextAlign.center)),
        ]),
        ),
      ]);
    }
    return Stack(fit: StackFit.expand, children: [
      // Mientras llega la vista grande se ve la miniatura (nunca pantalla negra).
      InteractiveViewer(
        maxScale: 8,
        scaleEnabled: _file != null,
        panEnabled: _file != null,
        child: Hero(
          tag: 'pc_${widget.item.id}',
          child: Stack(fit: StackFit.expand, children: [
            if (_thumb != null && _file == null) _photo(_thumb!, width: 260),
            if (_file != null) _photo(_file!),
          ]),
        ),
      ),
      if (_loading)
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: LinearProgressIndicator(minHeight: 3, color: Colors.white, backgroundColor: Colors.white.withValues(alpha: .15), borderRadius: BorderRadius.zero),
        ),
      if (_file != null && !_original && widget.online && !_loading)
        Positioned(
          right: 12,
          bottom: GiFullscreen.bottomInset(context),
          child: FilledButton.icon(
            key: const Key('btnPcOriginal'),
            style: FilledButton.styleFrom(backgroundColor: const Color(0xD92A2A2A), padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10)),
            onPressed: loadOriginal,
            icon: const Icon(Icons.hd_rounded),
            label: Text('Original · ${formatBytes(widget.item.size)}'),
          ),
        ),
      if (_error != null)
        Positioned(
          left: 16,
          right: 16,
          bottom: GiFullscreen.bottomInset(context) + 8,
          child: Text(_error!, key: const Key('pcViewerError'), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
        ),
    ]);
  }
}
