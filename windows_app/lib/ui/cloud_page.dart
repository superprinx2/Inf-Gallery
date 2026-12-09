import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:gi_core/gi_core.dart';

import '../google/google_photos_source.dart' show GoogleConnState;
import '../services/app_controller.dart';
import 'gallery_page.dart' show monthLabel;
import 'home_page.dart' show goBackFrom;
import 'theme.dart';

/// "Mis fotos de Google": navegar las fotos guardadas en Google Fotos,
/// ver cuáles ya están en la laptop (✓) y migrar las elegidas o todas.
class GooglePhotosPage extends StatefulWidget {
  final AppController controller;
  /// Dentro de la pestaña "Google Fotos" de la ventana principal.
  final bool embedded;
  const GooglePhotosPage({super.key, required this.controller, this.embedded = false});

  @override
  State<GooglePhotosPage> createState() => _CloudPageState();
}

class _CloudPageState extends State<GooglePhotosPage> {
  final List<Map<String, Object?>> _items = [];
  final Set<String> _selected = {};
  String? _cursor;
  bool _end = false;
  bool _loading = false;
  String? _error;
  final _scroll = ScrollController();

  AppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _loadMore();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 600) _loadMore();
    });
    c.addListener(_onController);
  }

  @override
  void dispose() {
    c.removeListener(_onController);
    _scroll.dispose();
    super.dispose();
  }

  void _onController() {
    if (mounted) setState(() {});
  }

  Future<void> _loadMore() async {
    if (_loading || _end) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await c.cloudList(_cursor);
      if (page['error'] != null) throw StateError(page['error'] as String);
      final items = (page['items'] as List? ?? const []).whereType<Map>().map((e) => e.cast<String, Object?>()).toList();
      if (!mounted) return;
      setState(() {
        _items.addAll(items);
        _cursor = page['next'] as String?;
        _end = _cursor == null || items.isEmpty;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _reload() async {
    setState(() {
      _items.clear();
      _cursor = null;
      _end = false;
    });
    await _loadMore();
  }

  void _snack(String m, {bool error = false}) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m), backgroundColor: error ? GiColors.red : null, behavior: SnackBarBehavior.floating));

  Future<void> _migrateSelected() async {
    final err = await c.migrateSelected(_selected.toList());
    if (!mounted) return;
    if (err != null) {
      _snack(err, error: true);
    } else {
      _snack('Migrando ${_selected.length} foto(s) a la laptop…');
      setState(_selected.clear);
    }
  }

  Future<void> _migrateAll() async {
    final err = await c.startMigration();
    if (!mounted) return;
    if (err != null) {
      _snack(err, error: true);
    } else {
      _snack('Migrando toda tu biblioteca de Google Fotos…');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = c.progress;
    final running = c.isMigrating;
    final done = _items.where((e) => e['done'] == true).length;
    return Scaffold(
      backgroundColor: GiColors.bg,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 20, 8),
            child: Row(children: [
              IconButton(key: const Key('btnCloudBack'), tooltip: 'Volver', onPressed: () => goBackFrom(context), icon: const Icon(Icons.arrow_back_rounded)),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(gradient: GiColors.brandGradient, borderRadius: BorderRadius.circular(12)),
                child: const Icon(Icons.cloud_rounded, color: Colors.white),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Mis fotos de Google', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
                  Text(
                    _items.isEmpty ? (c.googleAccount ?? 'Google Fotos') : '${_items.length} cargadas · $done ya en la laptop ✓${_end ? '' : ' · desplázate para cargar más'}',
                    key: const Key('cloudCount'),
                    style: const TextStyle(color: GiColors.textDim),
                  ),
                ]),
              ),
              if (_selected.isNotEmpty) ...[
                TextButton(key: const Key('btnCloudClearSel'), onPressed: () => setState(_selected.clear), child: const Text('Quitar selección')),
                const SizedBox(width: 8),
                FilledButton.icon(
                  key: const Key('btnMigrateSelected'),
                  onPressed: running ? null : _migrateSelected,
                  style: FilledButton.styleFrom(backgroundColor: GiColors.green),
                  icon: const Icon(Icons.download_rounded),
                  label: Text('Migrar seleccionadas (${_selected.length})'),
                ),
              ] else ...[
                OutlinedButton.icon(
                  key: const Key('btnCloudSelectAll'),
                  onPressed: _items.isEmpty ? null : () => setState(() => _selected.addAll(_items.where((e) => e['done'] != true).map((e) => e['id'] as String))),
                  icon: const Icon(Icons.select_all_rounded),
                  label: const Text('Seleccionar todo lo cargado'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  key: const Key('btnCloudMigrateAll'),
                  onPressed: running ? null : _migrateAll,
                  style: FilledButton.styleFrom(backgroundColor: GiColors.green),
                  icon: const Icon(Icons.cloud_download_rounded),
                  label: const Text('Migrar todo'),
                ),
              ],
              const SizedBox(width: 8),
              IconButton(key: const Key('btnCloudReload'), tooltip: 'Actualizar', onPressed: _loading ? null : _reload, icon: const Icon(Icons.refresh_rounded)),
            ]),
          ),
          if (running || p.state == EngineState.finished && p.message != null)
            Container(
              key: const Key('cloudProgress'),
              margin: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: GiColors.card, borderRadius: BorderRadius.circular(12), border: Border.all(color: GiColors.cyan.withValues(alpha: .4))),
              child: Row(children: [
                Icon(running ? Icons.sync_rounded : Icons.check_circle_rounded, color: running ? GiColors.cyan : GiColors.green),
                const SizedBox(width: 10),
                Expanded(child: Text(running ? '${p.message ?? 'Migrando…'}  ·  ${p.migrated} migradas' : p.message!)),
                if (running) SizedBox(width: 160, child: LinearProgressIndicator(value: p.currentTotal != null && p.currentTotal! > 0 ? (p.currentReceived / p.currentTotal!).clamp(0, 1) : null)),
                if (running) TextButton(key: const Key('btnCloudPause'), onPressed: c.pauseMigration, child: const Text('Pausar')),
              ]),
            ),
          Expanded(child: _body()),
        ]),
      ),
    );
  }

  Widget _body() {
    if (c.googleState != GoogleConnState.loggedIn) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.login_rounded, size: 60, color: GiColors.textDim),
          const SizedBox(height: 12),
          const Text('Conecta Google Fotos e inicia sesión para ver tus fotos.', key: Key('cloudNeedsLogin'), style: TextStyle(color: GiColors.textDim, fontSize: 15)),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const Key('btnCloudConnect'),
            onPressed: () async {
              await c.connectGoogle();
              if (c.googleState == GoogleConnState.loggedIn) await _reload();
            },
            icon: const Icon(Icons.open_in_browser_rounded),
            label: const Text('Conectar Google Fotos'),
          ),
        ]),
      );
    }
    if (_items.isEmpty && _loading) return const Center(child: CircularProgressIndicator());
    if (_items.isEmpty && _error != null) {
      return Center(child: Text('No se pudo cargar Google Fotos: $_error', key: const Key('cloudError'), style: const TextStyle(color: GiColors.red)));
    }
    if (_items.isEmpty) return const Center(child: Text('No hay fotos en Google Fotos.', key: Key('cloudEmpty'), style: TextStyle(color: GiColors.textDim)));
    final groups = <String, List<int>>{};
    for (var i = 0; i < _items.length; i++) {
      final t = (_items[i]['taken'] as num?)?.toInt();
      groups.putIfAbsent(t == null ? 'Sin fecha' : monthLabel(DateTime.fromMillisecondsSinceEpoch(t)), () => []).add(i);
    }
    return Scrollbar(
      controller: _scroll,
      child: CustomScrollView(
        controller: _scroll,
        slivers: [
          for (final g in groups.entries) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                child: Text(g.key, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 170, mainAxisSpacing: 6, crossAxisSpacing: 6),
                delegate: SliverChildBuilderDelegate((context, i) {
                  final it = _items[g.value[i]];
                  final id = it['id'] as String;
                  final done = it['done'] == true;
                  final sel = _selected.contains(id);
                  return _CloudTile(
                    key: Key('cloudTile_$id'),
                    id: id,
                    controller: c,
                    video: it['video'] == true,
                    done: done,
                    selected: sel,
                    onTap: done ? null : () => setState(() => sel ? _selected.remove(id) : _selected.add(id)),
                  );
                }, childCount: g.value.length),
              ),
            ),
          ],
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: _loading
                    ? const CircularProgressIndicator()
                    : _end
                        ? const Text('Fin de tu biblioteca', style: TextStyle(color: GiColors.textDim))
                        : OutlinedButton(key: const Key('btnCloudMore'), onPressed: _loadMore, child: const Text('Cargar más')),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CloudTile extends StatefulWidget {
  final String id;
  final AppController controller;
  final bool video, done, selected;
  final VoidCallback? onTap;
  const _CloudTile({super.key, required this.id, required this.controller, required this.video, required this.done, required this.selected, required this.onTap});
  @override
  State<_CloudTile> createState() => _CloudTileState();
}

class _CloudTileState extends State<_CloudTile> {
  Uint8List? _bytes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    widget.controller.cloudThumb(widget.id).then((b) {
      if (!mounted) return;
      setState(() {
        _bytes = b == null ? null : Uint8List.fromList(b);
        _failed = b == null;
      });
    }).catchError((_) {
      if (mounted) setState(() => _failed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      child: MouseRegion(
        cursor: widget.onTap == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Stack(fit: StackFit.expand, children: [
            if (_bytes != null)
              Image.memory(_bytes!, fit: BoxFit.cover, gaplessPlayback: true)
            else
              Container(color: GiColors.card, child: Icon(widget.video ? Icons.movie_rounded : (_failed ? Icons.image_rounded : Icons.hourglass_top_rounded), color: GiColors.textDim)),
            if (widget.selected) Container(color: GiColors.violet.withValues(alpha: 0.35)),
            if (widget.video) const Positioned(left: 6, bottom: 6, child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 22)),
            Positioned(
              right: 6,
              top: 6,
              child: widget.done
                  ? Container(
                      key: Key('cloudDone_${widget.id}'),
                      padding: const EdgeInsets.all(2),
                      decoration: const BoxDecoration(color: GiColors.green, shape: BoxShape.circle),
                      child: const Icon(Icons.check_rounded, color: Colors.white, size: 16),
                    )
                  : Icon(widget.selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, color: Colors.white, size: 24, shadows: const [Shadow(blurRadius: 6)]),
            ),
          ]),
        ),
      ),
    );
  }
}
