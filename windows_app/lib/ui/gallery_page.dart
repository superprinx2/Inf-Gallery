import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;

import '../services/app_controller.dart';
import '../services/system_info.dart';
import 'home_page.dart' show HomeTabs, goBackFrom;
import 'theme.dart';

/// Abre un archivo con el programa predeterminado de Windows.
typedef FileLauncher = Future<void> Function(String path, {bool reveal});

/// Permite reemplazar el lanzador en las pruebas.
FileLauncher? debugGalleryLauncher;

/// Abre el visor de fotos.
void openGallery(BuildContext context, AppController controller) {
  final tabs = HomeTabs.maybeOf(context);
  if (tabs != null) return tabs.go(HomeTabs.gallery);
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => GalleryPage(controller: controller, launcher: debugGalleryLauncher ?? defaultFileLauncher)));
}

Future<void> defaultFileLauncher(String path, {bool reveal = false}) async {
  if (!Platform.isWindows) return;
  if (reveal) {
    await Process.start('explorer.exe', ['/select,', path], mode: ProcessStartMode.detached);
  } else {
    await Process.start('cmd', ['/c', 'start', '', path], mode: ProcessStartMode.detached, runInShell: false);
  }
}

const _months = ['Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio', 'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];

String monthLabel(DateTime d) => '${_months[d.month - 1]} ${d.year}';

/// Visor de fotos de la laptop: línea de tiempo, álbumes y visor a pantalla completa.
class GalleryPage extends StatefulWidget {
  final AppController controller;
  final FileLauncher launcher;
  /// Dentro de la pestaña "Galería" de la ventana principal.
  final bool embedded;
  const GalleryPage({super.key, required this.controller, this.launcher = defaultFileLauncher, this.embedded = false});

  @override
  State<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends State<GalleryPage> {
  List<LibraryItem> _all = [];
  bool _loading = true;
  String _query = '';
  String? _album; // carpeta seleccionada
  int _tab = 0; // 0 fotos, 1 álbumes
  MediaKind? _kind; // null = todo
  String? _camera;
  bool _onlyPlaces = false;

  List<String> get _cameras {
    final count = <String, int>{};
    for (final e in _all) {
      if (e.camera != null) count[e.camera!] = (count[e.camera!] ?? 0) + 1;
    }
    return count.keys.toList()..sort((a, b) => count[b]!.compareTo(count[a]!));
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final lib = widget.controller.library;
    if (lib == null) {
      setState(() => _loading = false);
      return;
    }
    setState(() => _loading = true);
    lib.invalidate();
    final items = await lib.items();
    if (!mounted) return;
    setState(() {
      _all = items;
      _loading = false;
    });
  }

  String _folderOf(LibraryItem it) {
    final d = p.dirname(it.relPath.replaceAll('\\', '/'));
    return d == '.' ? '' : d.replaceAll('\\', '/');
  }

  List<LibraryItem> get _visible {
    var list = _all;
    if (_album != null) list = list.where((e) => _folderOf(e) == _album).toList();
    if (_kind != null) list = list.where((e) => e.kind == _kind).toList();
    if (_camera != null) list = list.where((e) => e.camera == _camera).toList();
    if (_onlyPlaces) list = list.where((e) => e.hasLocation).toList();
    if (_query.trim().isNotEmpty) {
      final q = _query.trim().toLowerCase();
      list = list
          .where((e) =>
              e.name.toLowerCase().contains(q) ||
              _folderOf(e).toLowerCase().contains(q) ||
              (e.camera?.toLowerCase().contains(q) ?? false) ||
              (e.description?.toLowerCase().contains(q) ?? false))
          .toList();
    }
    return list;
  }

  void _open(List<LibraryItem> list, int index) {
    Navigator.of(context).push(PageRouteBuilder(
      transitionDuration: const Duration(milliseconds: 260),
      reverseTransitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (_, __, ___) => PhotoViewerPage(items: list, index: index, controller: widget.controller, launcher: widget.launcher),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: CurvedAnimation(parent: a, curve: Curves.easeOut), child: child),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final root = widget.controller.destinationRoot;
    final visible = _visible;
    return Scaffold(
      backgroundColor: GiColors.bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 20, 8),
              child: Row(children: [
                IconButton(
                  key: const Key('btnGalleryBack'),
                  tooltip: _album != null ? 'Volver a álbumes' : 'Volver',
                  onPressed: () {
                    if (_album != null) {
                      setState(() => _album = null);
                    } else {
                      goBackFrom(context);
                    }
                  },
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(_album == null ? 'Mis fotos' : _album!.replaceAll('/', ' / '),
                        key: const Key('galleryTitle'), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                    Text(
                      root == null ? 'Sin carpeta' : '${visible.length} fotos y videos · ${SystemInfo.formatBytes(visible.fold<int>(0, (s, e) => s + e.size))}',
                      key: const Key('galleryCount'),
                      style: const TextStyle(color: GiColors.textDim),
                    ),
                  ]),
                ),
                if (root != null) ...[
                  SizedBox(
                    width: 280,
                    child: TextField(
                      key: const Key('gallerySearch'),
                      onChanged: (v) => setState(() => _query = v),
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search_rounded),
                        hintText: 'Buscar',
                        filled: true,
                        fillColor: GiColors.card,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (_album == null)
                    Row(key: const Key('galleryTabs'), mainAxisSize: MainAxisSize.min, children: [
                      GiPill(label: 'Fotos', icon: Icons.photo_library_rounded, selected: _tab == 0, onTap: () => setState(() => _tab = 0)),
                      const SizedBox(width: 6),
                      GiPill(label: 'Álbumes', icon: Icons.collections_bookmark_rounded, selected: _tab == 1, onTap: () => setState(() => _tab = 1)),
                    ]),
                  const SizedBox(width: 8),
                  IconButton(key: const Key('btnGalleryRefresh'), tooltip: 'Actualizar', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded)),
                  IconButton(
                    key: const Key('btnGalleryOpenFolder'),
                    tooltip: 'Abrir carpeta en el Explorador',
                    onPressed: () => widget.launcher(_album == null ? root : p.join(root, _album!)),
                    icon: const Icon(Icons.folder_open_rounded),
                  ),
                ],
              ]),
            ),
            if (root != null && _all.isNotEmpty && !(_tab == 1 && _album == null)) _filters(),
            Expanded(child: _body(root, visible)),
          ],
        ),
      ),
    );
  }

  /// Filtros usando los metadatos: tipo, cámara y fotos con ubicación.
  Widget _filters() {
    final cams = _cameras;
    Widget chip(String key, String label, IconData icon, bool sel, VoidCallback onTap) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Center(child: GiPill(key: Key(key), label: label, icon: icon, selected: sel, onTap: onTap)),
        );
    return SizedBox(
      height: 46,
      child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 22), children: [
        chip('filterAll', 'Todo', Icons.apps_rounded, _kind == null, () => setState(() => _kind = null)),
        chip('filterPhotos', 'Fotos', Icons.photo_rounded, _kind == MediaKind.image, () => setState(() => _kind = MediaKind.image)),
        chip('filterVideos', 'Videos', Icons.videocam_rounded, _kind == MediaKind.video, () => setState(() => _kind = MediaKind.video)),
        chip('filterPlaces', 'Con ubicación', Icons.place_rounded, _onlyPlaces, () => setState(() => _onlyPlaces = !_onlyPlaces)),
        if (cams.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: PopupMenuButton<String?>(
              key: const Key('filterCamera'),
              tooltip: 'Filtrar por cámara',
              onSelected: (v) => setState(() => _camera = v == '' ? null : v),
              itemBuilder: (_) => [
                const PopupMenuItem(value: '', child: Text('Todas las cámaras')),
                for (final c in cams) PopupMenuItem(key: Key('camera_$c'), value: c, child: Text(c)),
              ],
              child: Center(child: GiPill(label: _camera ?? 'Cámara', icon: Icons.photo_camera_rounded, selected: _camera != null)),
            ),
          ),
      ]),
    );
  }

  Widget _body(String? root, List<LibraryItem> visible) {
    if (root == null) {
      return GiEmpty(icon: Icons.folder_off_rounded, title: 'Elige la carpeta de tus fotos', titleKey: const Key('galleryEmpty'), action: FilledButton(onPressed: () => goBackFrom(context), child: const Text('Ir a Inicio')));
    }
    if (_loading && _all.isEmpty) return const GiGridSkeleton();
    if (_all.isEmpty) return const GiEmpty(icon: Icons.photo_library_outlined, title: 'Todavía no hay fotos', titleKey: Key('galleryEmpty'), detail: 'Aparecerán aquí al traerlas de Google o del celular.');
    if (_tab == 1 && _album == null && _query.isEmpty) return _albums();
    if (visible.isEmpty) return const GiEmpty(icon: Icons.search_off_rounded, title: 'No hay fotos que coincidan', titleKey: Key('galleryEmpty'));
    return _timeline(visible);
  }

  Widget _timeline(List<LibraryItem> list) {
    final groups = <String, List<int>>{};
    for (var i = 0; i < list.length; i++) {
      groups.putIfAbsent(monthLabel(list[i].date), () => []).add(i);
    }
    return Scrollbar(
      child: CustomScrollView(
        key: const Key('galleryGrid'),
        slivers: [
          for (final g in groups.entries) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 18, 24, 8),
                child: Row(children: [
                  Text(g.key, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  const SizedBox(width: 10),
                  Text('${g.value.length}', style: const TextStyle(color: GiColors.textDim)),
                ]),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 190, mainAxisSpacing: 6, crossAxisSpacing: 6),
                delegate: SliverChildBuilderDelegate(
                  (context, i) {
                    final idx = g.value[i];
                    final it = list[idx];
                    return _Tile(key: Key('galleryTile_${it.name}'), item: it, controller: widget.controller, onTap: () => _open(list, idx));
                  },
                  childCount: g.value.length,
                ),
              ),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 40)),
        ],
      ),
    );
  }

  Widget _albums() {
    final byFolder = <String, List<LibraryItem>>{};
    for (final it in _all) {
      byFolder.putIfAbsent(_folderOf(it), () => []).add(it);
    }
    final folders = byFolder.keys.toList()..sort((a, b) => b.compareTo(a));
    return GridView.builder(
      key: const Key('albumGrid'),
      padding: const EdgeInsets.all(20),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 240, mainAxisSpacing: 16, crossAxisSpacing: 16, childAspectRatio: 0.82),
      itemCount: folders.length,
      itemBuilder: (context, i) {
        final f = folders[i];
        final items = byFolder[f]!;
        final cover = items.firstWhere((e) => e.kind == MediaKind.image, orElse: () => items.first);
        return GiPress(
          key: Key('album_${f.isEmpty ? 'raiz' : f}'),
          hover: 1.02,
          onTap: () => setState(() => _album = f),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: _Thumb(item: cover, controller: widget.controller),
              ),
            ),
            const SizedBox(height: 8),
            Text(f.isEmpty ? 'Carpeta principal' : f.replaceAll('/', ' / '), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
            Text('${items.length} elementos', style: const TextStyle(color: GiColors.textDim, fontSize: 12)),
          ]),
        );
      },
    );
  }
}

class _Tile extends StatelessWidget {
  final LibraryItem item;
  final AppController controller;
  final VoidCallback onTap;
  const _Tile({super.key, required this.item, required this.controller, required this.onTap});

  @override
  Widget build(BuildContext context) => GiPress(
        hover: 1.03,
        onTap: onTap,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Stack(fit: StackFit.expand, children: [
            Hero(tag: 'foto_${item.id}', child: _Thumb(item: item, controller: controller)),
            if (item.kind == MediaKind.video)
              const Positioned(right: 6, bottom: 6, child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 28, shadows: [Shadow(blurRadius: 8)])),
          ]),
        ),
      );
}

/// Miniatura generada (y guardada) por el programa.
class _Thumb extends StatefulWidget {
  final LibraryItem item;
  final AppController controller;
  const _Thumb({required this.item, required this.controller});
  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  /// Miniaturas ya vistas: el visor las muestra mientras carga la foto grande.
  static final Map<String, File> known = {};

  File? _file;
  bool _none = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  Future<void> _resolve() async {
    final src = widget.controller.library?.resolve(widget.item.id);
    if (src == null || widget.item.kind != MediaKind.image) {
      if (mounted) setState(() => _none = true);
      return;
    }
    final t = await widget.controller.thumbnails?.thumbnailFor(src);
    if (t != null) known[widget.item.id] = t;
    if (!mounted) return;
    setState(() {
      _file = t;
      _none = t == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_file != null) {
      return Image.file(_file!, fit: BoxFit.cover, gaplessPlayback: true, frameBuilder: giFadeIn, errorBuilder: (_, __, ___) => _placeholder(Icons.broken_image_rounded));
    }
    if (!_none && widget.item.kind == MediaKind.image) return const ColoredBox(color: GiColors.card);
    return _placeholder(widget.item.kind == MediaKind.video ? Icons.movie_rounded : Icons.image_rounded);
  }

  Widget _placeholder(IconData icon) => Container(
        color: GiColors.card,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, color: GiColors.textDim, size: 34),
          if (_none || widget.item.kind == MediaKind.video)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
              child: Text(widget.item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: GiColors.textDim, fontSize: 11)),
            ),
        ]),
      );
}

/// Visor a pantalla completa: zoom, flechas, información y acciones.
class PhotoViewerPage extends StatefulWidget {
  final List<LibraryItem> items;
  final int index;
  final AppController controller;
  final FileLauncher launcher;
  const PhotoViewerPage({super.key, required this.items, required this.index, required this.controller, required this.launcher});

  @override
  State<PhotoViewerPage> createState() => _PhotoViewerPageState();
}

class _PhotoViewerPageState extends State<PhotoViewerPage> {
  late int _i = widget.index;
  final _focus = FocusNode();
  final _zoom = TransformationController();
  bool _showInfo = true;

  LibraryItem get _it => widget.items[_i];
  File? get _file => widget.controller.library?.resolve(_it.id);

  @override
  void dispose() {
    _focus.dispose();
    _zoom.dispose();
    super.dispose();
  }

  void _go(int delta) {
    final n = (_i + delta).clamp(0, widget.items.length - 1);
    if (n != _i) {
      setState(() {
        _i = n;
        _zoom.value = Matrix4.identity();
      });
    }
  }

  void _zoomBy(double f) {
    final s = (_zoom.value.getMaxScaleOnAxis() * f).clamp(1.0, 8.0);
    setState(() => _zoom.value = Matrix4.identity()..scaleByDouble(s, s, 1, 1));
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
      _go(1);
    } else if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _go(-1);
    } else if (e.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final f = _file;
    final it = _it;
    return Focus(
      autofocus: true,
      focusNode: _focus,
      onKeyEvent: _onKey,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(children: [
          Positioned.fill(
            child: f == null
                ? const Center(child: Text('El archivo ya no está en la carpeta', style: TextStyle(color: Colors.white70)))
                : it.kind == MediaKind.video
                    ? Center(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          IconButton(
                            key: const Key('btnViewerPlay'),
                            iconSize: 110,
                            color: Colors.white,
                            onPressed: () => widget.launcher(f.path),
                            icon: const Icon(Icons.play_circle_fill_rounded),
                          ),
                          const Text('Reproducir', style: TextStyle(color: Colors.white70)),
                        ]),
                      )
                    : InteractiveViewer(
                        key: ValueKey('viewer_${it.id}'),
                        transformationController: _zoom,
                        minScale: 1,
                        maxScale: 8,
                        child: Hero(
                          tag: 'foto_${it.id}',
                          child: Image.file(
                            f,
                            key: const Key('viewerImage'),
                            fit: BoxFit.contain,
                            width: double.infinity,
                            height: double.infinity,
                            frameBuilder: (_, child, frame, sync) => frame != null || sync || _ThumbState.known[it.id] == null
                                ? child
                                : Image.file(_ThumbState.known[it.id]!, fit: BoxFit.contain, width: double.infinity, height: double.infinity),
                            errorBuilder: (_, __, ___) => Column(mainAxisSize: MainAxisSize.min, children: [
                              const Icon(Icons.image_not_supported_rounded, color: Colors.white54, size: 64),
                              const SizedBox(height: 8),
                              const Text('Este formato no se puede mostrar aquí', style: TextStyle(color: Colors.white70)),
                              TextButton(onPressed: () => widget.launcher(f.path), child: const Text('Abrir con otro programa')),
                            ]),
                          ),
                        ),
                      ),
          ),
          // Barra superior
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
              decoration: const BoxDecoration(gradient: LinearGradient(colors: [Colors.black87, Colors.transparent], begin: Alignment.topCenter, end: Alignment.bottomCenter)),
              child: Row(children: [
                IconButton(key: const Key('btnViewerClose'), tooltip: 'Cerrar (Esc)', color: Colors.white, onPressed: () => Navigator.of(context).pop(), icon: const Icon(Icons.close_rounded)),
                const SizedBox(width: 8),
                Expanded(child: Text(it.name, key: const Key('viewerName'), overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700))),
                Text('${_i + 1} / ${widget.items.length}', key: const Key('viewerPos'), style: const TextStyle(color: Colors.white70)),
                const SizedBox(width: 12),
                if (it.kind == MediaKind.image) ...[
                  IconButton(key: const Key('btnZoomOut'), tooltip: 'Alejar', color: Colors.white, onPressed: () => _zoomBy(1 / 1.5), icon: const Icon(Icons.zoom_out_rounded)),
                  IconButton(key: const Key('btnZoomIn'), tooltip: 'Acercar', color: Colors.white, onPressed: () => _zoomBy(1.5), icon: const Icon(Icons.zoom_in_rounded)),
                ],
                IconButton(key: const Key('btnViewerInfo'), tooltip: 'Información', color: _showInfo ? GiColors.cyan : Colors.white, onPressed: () => setState(() => _showInfo = !_showInfo), icon: const Icon(Icons.info_outline_rounded)),
                if (f != null) ...[
                  IconButton(key: const Key('btnViewerOpenWith'), tooltip: 'Abrir con el programa predeterminado', color: Colors.white, onPressed: () => widget.launcher(f.path), icon: const Icon(Icons.open_in_new_rounded)),
                  IconButton(key: const Key('btnViewerReveal'), tooltip: 'Mostrar en la carpeta', color: Colors.white, onPressed: () => widget.launcher(f.path, reveal: true), icon: const Icon(Icons.folder_open_rounded)),
                ],
              ]),
            ),
          ),
          // Flechas
          if (_i > 0)
            Positioned(
              left: 12,
              top: 0,
              bottom: 0,
              child: Center(child: _NavButton(key: const Key('btnViewerPrev'), icon: Icons.chevron_left_rounded, onTap: () => _go(-1))),
            ),
          if (_i < widget.items.length - 1)
            Positioned(
              right: 12,
              top: 0,
              bottom: 0,
              child: Center(child: _NavButton(key: const Key('btnViewerNext'), icon: Icons.chevron_right_rounded, onTap: () => _go(1))),
            ),
          // Información
          if (_showInfo)
            Positioned(
              left: 16,
              bottom: 16,
              child: Container(
                key: const Key('viewerInfo'),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(12)),
                child: DefaultTextStyle.merge(
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${it.date.day} de ${_months[it.date.month - 1]} de ${it.date.year} · ${it.date.hour.toString().padLeft(2, '0')}:${it.date.minute.toString().padLeft(2, '0')}'),
                    Text('${SystemInfo.formatBytes(it.size)} · ${p.dirname(it.relPath) == '.' ? 'Carpeta principal' : p.dirname(it.relPath).replaceAll('\\', ' / ')}'),
                    if (it.width != null && it.height != null) Text('${it.width} × ${it.height} px'),
                    if (it.camera != null) _InfoLine(Icons.photo_camera_rounded, it.camera!, key: const Key('viewerCamera')),
                    if (it.hasLocation) _InfoLine(Icons.place_rounded, '${it.latitude!.toStringAsFixed(5)}, ${it.longitude!.toStringAsFixed(5)}', key: const Key('viewerPlace')),
                    if (it.description != null) Text('“${it.description}”'),
                  ]),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

class _NavButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  const _NavButton({super.key, required this.icon, required this.onTap});
  @override
  Widget build(BuildContext context) => Material(
        color: Colors.black45,
        shape: const CircleBorder(),
        child: InkWell(customBorder: const CircleBorder(), onTap: onTap, child: Padding(padding: const EdgeInsets.all(10), child: Icon(icon, color: Colors.white, size: 40))),
      );
}

class _InfoLine extends StatelessWidget {
  final IconData icon;
  final String text;
  const _InfoLine(this.icon, this.text, {super.key});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [Icon(icon, size: 14, color: Colors.white70), const SizedBox(width: 5), Text(text)]);
}
