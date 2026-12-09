import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aves/services/common/services.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:aves/sync/sync_page.dart' show GiColors, formatBytes;
import 'package:gi_core/gi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

/// Caché en el celular de las fotos de la laptop: la lista, las miniaturas y las
/// fotos abiertas. Así se pueden seguir viendo aunque la laptop esté apagada.
class PcPhotoCache {
  PcPhotoCache._();
  static final PcPhotoCache instance = PcPhotoCache._();

  /// Para pruebas.
  Future<Directory> Function() baseDirProvider = () async => Directory('${(await getApplicationSupportDirectory()).path}/pc_cache');
  Directory? _base;

  Future<Directory> base() async => _base ??= await baseDirProvider();
  Future<Directory> _sub(String name) async {
    final d = Directory('${(await base()).path}/$name');
    await d.create(recursive: true);
    return d;
  }

  static String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  Future<File> thumbFile(String id) async => File('${(await _sub('thumbs')).path}/${_safe(id)}.jpg');
  Future<File> noThumbMarker(String id) async => File('${(await _sub('thumbs')).path}/${_safe(id)}.none');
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
    return freed;
  }

  /// Mantiene la caché de fotos completas bajo [maxBytes] (borra las más antiguas).
  Future<void> trimFull({int maxBytes = 1024 * 1024 * 1024}) async {
    final d = await _sub('full');
    final files = <File, FileStat>{};
    await for (final e in d.list()) {
      if (e is File) files[e] = await e.stat();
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

/// Descargas con un máximo de solicitudes simultáneas.
class _Downloader {
  static int _active = 0;
  static final _queue = <Completer<void>>[];

  static Future<bool> fetch(SyncClient client, String path, Map<String, String> query, File target) async {
    while (_active >= 6) {
      final c = Completer<void>();
      _queue.add(c);
      await c.future;
    }
    _active++;
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final uri = await client.fileUri(path, query);
      final req = await http.getUrl(uri).timeout(const Duration(seconds: 8));
      client.authHeaders.forEach(req.headers.set);
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode == 404) {
        await res.drain<void>();
        return false;
      }
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      final part = File('${target.path}.part');
      final sink = part.openWrite();
      await sink.addStream(res);
      await sink.close();
      await part.rename(target.path);
      return true;
    } finally {
      http.close(force: true);
      _active--;
      if (_queue.isNotEmpty) _queue.removeAt(0).complete();
    }
  }
}

/// Fotos de la laptop: primero lo guardado en el celular y luego lo de la laptop si responde.
/// Devuelve (fotos, conectado).
Future<(List<LibraryItem>, bool)> loadPcLibrary(SyncController c) async {
  final cached = await PcPhotoCache.instance.loadList();
  final client = c.client;
  if (client == null) return (cached, false);
  try {
    final all = <LibraryItem>[];
    var offset = 0;
    while (true) {
      final r = await client.library(offset: offset, limit: 2000);
      final page = (r['items'] as List? ?? const []).map(LibraryItem.fromJson).whereType<LibraryItem>().toList();
      all.addAll(page);
      offset += page.length;
      final total = (r['total'] as num?)?.toInt() ?? all.length;
      if (page.isEmpty || offset >= total || offset >= 100000) break;
    }
    await PcPhotoCache.instance.saveList(all);
    return (all, true);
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
  bool _online = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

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
        _error = 'Primero vincula tu laptop en "Sincronizar con PC".';
      });
      return;
    }
    try {
      final all = <LibraryItem>[];
      var offset = 0;
      while (true) {
        final r = await client.library(offset: offset, limit: 2000);
        final page = (r['items'] as List? ?? const []).map(LibraryItem.fromJson).whereType<LibraryItem>().toList();
        all.addAll(page);
        offset += page.length;
        final total = (r['total'] as num?)?.toInt() ?? all.length;
        if (page.isEmpty || offset >= total || offset >= 100000) break;
      }
      await PcPhotoCache.instance.saveList(all);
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
    for (final it in _items) {
      out.putIfAbsent('${months[it.date.month - 1]} ${it.date.year}', () => []).add(it);
    }
    return out;
  }

  Future<void> _clearCache() async {
    final size = await PcPhotoCache.instance.sizeBytes();
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Borrar la caché?'),
        content: Text('Se liberarán ${formatBytes(size)} del celular. Tus fotos siguen en la laptop; sin conexión ya no podrás verlas aquí hasta volver a abrirlas.'),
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
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Caché borrada (${formatBytes(freed)} liberados)')));
  }

  @override
  Widget build(BuildContext context) {
    final groups = _byMonth;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Fotos en mi PC'),
        actions: [
          IconButton(key: const Key('btnRefreshPc'), tooltip: 'Actualizar', onPressed: _loading ? null : _refresh, icon: const Icon(Icons.refresh_rounded)),
          IconButton(key: const Key('btnClearCache'), tooltip: 'Borrar caché', onPressed: _clearCache, icon: const Icon(Icons.cleaning_services_rounded)),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(child: _StatusBar(online: _online, loading: _loading, count: _items.length, error: _error, pcName: c.pcName)),
            if (_items.isEmpty && !_loading)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: Text('Aquí verás las fotos guardadas en tu laptop.\nConéctate a la misma red Wi-Fi con el programa abierto.', textAlign: TextAlign.center),
                  ),
                ),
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
                        key: Key('pcThumb_${it.name}'),
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => GiPcViewer(items: _items, index: _items.indexOf(it), controller: c, online: _online),
                        )),
                        child: GiPcThumb(item: it, controller: c, online: _online),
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
    );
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
            : (error ?? 'Sin conexión con la laptop · mostrando lo guardado en este celular');
    return Container(
      key: const Key('pcStatus'),
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: color.withValues(alpha: .12), borderRadius: BorderRadius.circular(14), border: Border.all(color: color.withValues(alpha: .4))),
      child: Row(children: [
        if (loading) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) else Icon(online ? Icons.cloud_done_rounded : Icons.cloud_off_rounded, color: color),
        const SizedBox(width: 10),
        Expanded(child: Text(text, key: const Key('pcStatusText'))),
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
  File? _file;
  bool _none = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant GiPcThumb old) {
    super.didUpdateWidget(old);
    if (old.online != widget.online && _file == null && !_none) _resolve();
  }

  Future<void> _resolve() async {
    final cache = PcPhotoCache.instance;
    final f = await cache.thumbFile(widget.item.id);
    if (await f.exists()) {
      if (mounted) setState(() => _file = f);
      return;
    }
    if (await (await cache.noThumbMarker(widget.item.id)).exists()) {
      if (mounted) setState(() => _none = true);
      return;
    }
    final client = widget.controller.client;
    if (!widget.online || client == null || widget.item.kind != MediaKind.image) {
      if (widget.item.kind != MediaKind.image && mounted) setState(() => _none = true);
      return;
    }
    try {
      final ok = await _Downloader.fetch(client, '/api/thumb', {'id': widget.item.id}, f);
      if (!mounted) return;
      if (ok) {
        setState(() => _file = f);
      } else {
        await (await cache.noThumbMarker(widget.item.id)).writeAsString('');
        setState(() => _none = true);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.item.kind == MediaKind.video;
    return Stack(fit: StackFit.expand, children: [
      if (_file != null)
        Image.file(_file!, fit: BoxFit.cover, cacheWidth: 260, gaplessPlayback: true, errorBuilder: (_, _, _) => const _Placeholder(icon: Icons.broken_image_rounded))
      else
        _Placeholder(icon: video ? Icons.movie_rounded : (_none ? Icons.image_rounded : Icons.downloading_rounded)),
      if (video)
        const Positioned(right: 4, bottom: 4, child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 22, shadows: [Shadow(blurRadius: 6)])),
    ]);
  }
}

class _Placeholder extends StatelessWidget {
  final IconData icon;
  const _Placeholder({required this.icon});
  @override
  Widget build(BuildContext context) => Container(color: Colors.black12, child: Icon(icon, color: Colors.black38));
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
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.items[_index];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black54,
        foregroundColor: Colors.white,
        title: Text(it.name, style: const TextStyle(fontSize: 15)),
        actions: [Center(child: Padding(padding: const EdgeInsets.only(right: 16), child: Text(formatBytes(it.size))))],
      ),
      body: PageView.builder(
        controller: _pc,
        itemCount: widget.items.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (context, i) => _FullItem(item: widget.items[i], controller: widget.controller, online: widget.online),
      ),
    );
  }
}

class _FullItem extends StatefulWidget {
  final LibraryItem item;
  final SyncController controller;
  final bool online;
  const _FullItem({required this.item, required this.controller, required this.online});

  @override
  State<_FullItem> createState() => _FullItemState();
}

class _FullItemState extends State<_FullItem> {
  File? _file;
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    if (widget.item.kind == MediaKind.image) _loadImage();
  }

  Future<void> _loadImage() async {
    final f = await PcPhotoCache.instance.fullFile(widget.item);
    if (await f.exists()) {
      if (mounted) setState(() => _file = f);
      return;
    }
    final client = widget.controller.client;
    if (client == null || !widget.online) {
      // Sin conexión: mostrar al menos la miniatura guardada.
      final t = await PcPhotoCache.instance.thumbFile(widget.item.id);
      if (mounted) {
        setState(() {
          _file = t.existsSync() ? t : null;
          _error = 'Sin conexión con la laptop: esta foto no está guardada en el celular.';
        });
      }
      return;
    }
    setState(() => _loading = true);
    try {
      await _Downloader.fetch(client, '/api/file', {'id': widget.item.id}, f);
      if (mounted) setState(() => _file = f);
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo abrir: $e');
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
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          IconButton(key: const Key('btnPlayPcVideo'), iconSize: 96, color: Colors.white, onPressed: _playVideo, icon: const Icon(Icons.play_circle_fill_rounded)),
          const Text('Reproducir video', style: TextStyle(color: Colors.white)),
          if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!, style: const TextStyle(color: Colors.white70), textAlign: TextAlign.center)),
        ]),
      );
    }
    return Stack(fit: StackFit.expand, children: [
      if (_file != null)
        InteractiveViewer(
          maxScale: 8,
          child: Image.file(_file!, fit: BoxFit.contain, errorBuilder: (_, _, _) => const Center(child: Text('Formato no compatible para vista previa', style: TextStyle(color: Colors.white70)))),
        ),
      if (_loading) const Center(child: CircularProgressIndicator()),
      if (_error != null)
        Positioned(
          left: 16,
          right: 16,
          bottom: 32,
          child: Text(_error!, key: const Key('pcViewerError'), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
        ),
    ]);
  }
}
