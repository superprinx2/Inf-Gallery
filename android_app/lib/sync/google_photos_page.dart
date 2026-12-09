import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:aves/sync/cleanup_page.dart';
import 'package:aves/sync/google_picker_page.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:aves/sync/sync_page.dart' show GiColors, GiSyncPage;
import 'package:url_launcher/url_launcher.dart';
import 'package:gi_core/gi_core.dart';
import 'package:material_ui/material_ui.dart';

const _months = ['Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio', 'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'];

/// "Mis fotos de Google" en el celular: se ven a través de la laptop (que es
/// donde está abierta la sesión de Google y donde se guardan las fotos).
class GiGooglePhotosPage extends StatefulWidget {
  static const routeName = '/gi_google_photos';
  final SyncController? controller;
  const GiGooglePhotosPage({super.key, this.controller});

  @override
  State<GiGooglePhotosPage> createState() => _GiGooglePhotosPageState();
}

class _GiGooglePhotosPageState extends State<GiGooglePhotosPage> {
  SyncController get c => widget.controller ?? SyncController.instance;
  final List<Map<String, Object?>> _items = [];
  final Set<String> _selected = {};
  String? _cursor;
  bool _end = false;
  bool _loading = false;
  String? _error;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 500) _loadMore();
    });
    _loadMore();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadMore() async {
    final client = c.client;
    if (_loading || _end) return;
    if (client == null) {
      setState(() {});
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await client.cloudList(cursor: _cursor);
      if (page['error'] != null) throw SyncException(page['error'] as String);
      final items = (page['items'] as List? ?? const []).whereType<Map>().map((e) => e.cast<String, Object?>()).toList();
      if (!mounted) return;
      setState(() {
        _items.addAll(items);
        _cursor = page['next'] as String?;
        _end = _cursor == null || items.isEmpty;
        _loading = false;
      });
    } on SyncException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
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

  void _snack(String m, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m), backgroundColor: error ? GiColors.red : null));
  }

  Future<void> _migrateSelected() async {
    try {
      await c.client!.migrateSelected(_selected.toList());
      _snack('La laptop está migrando ${_selected.length} foto(s)…');
      setState(_selected.clear);
    } on SyncException catch (e) {
      _snack(e.message, error: true);
    }
  }

  Future<void> _migrateAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('confirmMigrateAll'),
        title: const Text('¿Migrar toda tu biblioteca?'),
        content: Text('La laptop descargará todas tus fotos de Google Fotos, foto por foto. '
            '${c.deleteMode == 'keep' ? 'Se conservarán también en Google Fotos.' : 'Cada una se quitará de Google Fotos solo después de verificar la copia.'}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(key: const Key('btnConfirmMigrateAll'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Migrar todo')),
        ],
      ),
    );
    if (ok != true) return;
    final problem = c.startProblem;
    if (problem != null) {
      _snack(problem, error: true);
      return;
    }
    final err = await c.startCloud();
    if (err != null) {
      _snack(err, error: true);
    } else {
      _snack('La laptop empezó a migrar toda tu biblioteca.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final p = c.cloudProgress;
        final running = p.state == EngineState.running;
        final done = _items.where((e) => e['done'] == true).length;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Mis fotos de Google'),
            actions: [
              IconButton(
                key: const Key('btnGAccount'),
                tooltip: 'Elegir fotos con mi cuenta de Google del celular',
                onPressed: _openAccountPicker,
                icon: const Icon(Icons.account_circle_rounded),
              ),
              IconButton(
                key: const Key('btnGCleanup'),
                tooltip: 'Asistente de limpieza',
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  settings: const RouteSettings(name: GiCleanupPage.routeName),
                  builder: (_) => GiCleanupPage(controller: c),
                )),
                icon: const Icon(Icons.auto_awesome_rounded),
              ),
              IconButton(key: const Key('btnGReload'), tooltip: 'Actualizar', onPressed: _loading ? null : _reload, icon: const Icon(Icons.refresh_rounded)),
            ],
          ),
          bottomNavigationBar: c.pairing == null ? null : SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: _selected.isNotEmpty
                  ? Row(children: [
                      TextButton(key: const Key('btnGClear'), onPressed: () => setState(_selected.clear), child: const Text('Quitar')),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          key: const Key('btnGMigrateSelected'),
                          onPressed: running ? null : _migrateSelected,
                          style: FilledButton.styleFrom(backgroundColor: GiColors.green, padding: const EdgeInsets.symmetric(vertical: 14)),
                          icon: const Icon(Icons.download_rounded),
                          label: Text('Migrar seleccionadas (${_selected.length})'),
                        ),
                      ),
                    ])
                  : Row(children: [
                      Expanded(
                        child: OutlinedButton(
                          key: const Key('btnGSelectAll'),
                          onPressed: _items.isEmpty ? null : () => setState(() => _selected.addAll(_items.where((e) => e['done'] != true).map((e) => e['id'] as String))),
                          child: const Text('Seleccionar cargadas'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton(
                          key: const Key('btnGMigrateAll'),
                          onPressed: running ? null : _migrateAll,
                          style: FilledButton.styleFrom(backgroundColor: GiColors.green),
                          child: const Text('Migrar todo'),
                        ),
                      ),
                    ]),
            ),
          ),
          body: Column(children: [
            Container(
              key: const Key('gStatus'),
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: (running ? GiColors.cyan : GiColors.violet).withValues(alpha: .1), borderRadius: BorderRadius.circular(14)),
              child: Row(children: [
                Icon(running ? Icons.sync_rounded : Icons.cloud_rounded, color: running ? GiColors.cyan : GiColors.violet),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(running
                      ? 'Migrando en la laptop… ${p.migrated} fotos listas'
                      : (_items.isEmpty ? 'Tus fotos de Google, vistas a través de tu laptop' : '${_items.length} cargadas · $done ya en la laptop ✓')),
                ),
              ]),
            ),
            Expanded(child: _body()),
          ]),
        );
      },
    );
  }

  Future<void> _openGooglePhotosApp() async {
    // Abre Google Fotos en el navegador / app de Google: ahí inicias sesión con tu Gmail.
    await launchUrl(Uri.parse('https://photos.google.com/'), mode: LaunchMode.externalApplication);
  }

  void _openAccountPicker() => Navigator.of(context).push(MaterialPageRoute(
        settings: const RouteSettings(name: GiGooglePickerPage.routeName),
        builder: (_) => GiGooglePickerPage(controller: c),
      ));

  Future<void> _pairLaptop() async {
    await Navigator.of(context).push(MaterialPageRoute(settings: const RouteSettings(name: GiSyncPage.routeName), builder: (_) => GiSyncPage(controller: c)));
    if (!mounted) return;
    if (c.pairing != null) await _reload();
  }

  /// Guía cuando el celular aún no está vinculado con la laptop.
  Widget _notPaired() {
    return ListView(
      key: const Key('gNotPaired'),
      padding: const EdgeInsets.all(20),
      children: [
        const SizedBox(height: 12),
        const Icon(Icons.cloud_sync_rounded, size: 64, color: GiColors.violet),
        const SizedBox(height: 14),
        const Text('Ver tus fotos de Google', textAlign: TextAlign.center, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
        const SizedBox(height: 10),
        const Text(
          'Tu cuenta de Gmail se conecta en el programa Inf Gallery de tu laptop (pulsa "Conectar Google Fotos" allí e inicia sesión). '
          'Google no permite iniciar sesión dentro de otras apps del celular, por seguridad. '
          'Cuando tu celular esté vinculado con la laptop, aquí verás toda tu galería de Google Fotos y podrás migrarla.',
          textAlign: TextAlign.center,
          style: TextStyle(height: 1.4),
        ),
        const SizedBox(height: 22),
        FilledButton.icon(
          key: const Key('btnGUseAccount'),
          onPressed: _openAccountPicker,
          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16), backgroundColor: GiColors.green),
          icon: const Icon(Icons.account_circle_rounded),
          label: const Text('Elegir fotos con mi cuenta de Google'),
        ),
        const SizedBox(height: 4),
        const Text('Usa la cuenta de Gmail de este celular y el selector de Google Fotos.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12)),
        const SizedBox(height: 14),
        FilledButton.icon(
          key: const Key('btnGPair'),
          onPressed: _pairLaptop,
          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16), backgroundColor: GiColors.violet),
          icon: const Icon(Icons.qr_code_scanner_rounded),
          label: const Text('Vincular con mi laptop'),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const Key('btnGOpenWeb'),
          onPressed: _openGooglePhotosApp,
          style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
          icon: const Icon(Icons.open_in_new_rounded),
          label: const Text('Abrir Google Fotos en el celular'),
        ),
        const SizedBox(height: 8),
        const Text('Ahí puedes entrar con tu Gmail y ver tus fotos en línea.', textAlign: TextAlign.center, style: TextStyle(fontSize: 12)),
      ],
    );
  }

  Widget _body() {
    if (c.pairing == null) return _notPaired();
    if (_items.isEmpty && _loading) return const Center(child: CircularProgressIndicator());
    if (_items.isEmpty && _error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.cloud_off_rounded, size: 56),
            const SizedBox(height: 12),
            Text(_error!, key: const Key('gError'), textAlign: TextAlign.center),
            const SizedBox(height: 12),
            Wrap(alignment: WrapAlignment.center, spacing: 10, runSpacing: 8, children: [
              OutlinedButton(key: const Key('btnGRetry'), onPressed: _reload, child: const Text('Reintentar')),
              OutlinedButton.icon(
                key: const Key('btnGOpenWeb2'),
                onPressed: _openGooglePhotosApp,
                icon: const Icon(Icons.open_in_new_rounded),
                label: const Text('Abrir Google Fotos'),
              ),
            ]),
          ]),
        ),
      );
    }
    if (_items.isEmpty) return const Center(child: Text('No hay fotos en Google Fotos.'));
    final groups = <String, List<int>>{};
    for (var i = 0; i < _items.length; i++) {
      final t = (_items[i]['taken'] as num?)?.toInt();
      final d = t == null ? null : DateTime.fromMillisecondsSinceEpoch(t);
      groups.putIfAbsent(d == null ? 'Sin fecha' : '${_months[d.month - 1]} ${d.year}', () => []).add(i);
    }
    return RefreshIndicator(
      onRefresh: _reload,
      child: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          for (final g in groups.entries) ...[
            SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 6), child: Text(g.key, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)))),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 125, mainAxisSpacing: 3, crossAxisSpacing: 3),
                delegate: SliverChildBuilderDelegate((context, i) {
                  final it = _items[g.value[i]];
                  final id = it['id'] as String;
                  final done = it['done'] == true;
                  final sel = _selected.contains(id);
                  return GestureDetector(
                    key: Key('gTile_$id'),
                    onTap: done ? null : () => setState(() => sel ? _selected.remove(id) : _selected.add(id)),
                    child: Stack(fit: StackFit.expand, children: [
                      GiCloudThumb(id: id, controller: c),
                      if (sel) Container(color: GiColors.violet.withValues(alpha: .35)),
                      if (it['video'] == true) const Positioned(left: 4, bottom: 4, child: Icon(Icons.play_circle_fill_rounded, color: Colors.white, size: 20)),
                      Positioned(
                        right: 4,
                        top: 4,
                        child: done
                            ? Container(
                                key: Key('gDone_$id'),
                                decoration: const BoxDecoration(color: GiColors.green, shape: BoxShape.circle),
                                child: const Icon(Icons.check_rounded, color: Colors.white, size: 16),
                              )
                            : Icon(sel ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, color: Colors.white, size: 22, shadows: const [Shadow(blurRadius: 6)]),
                      ),
                    ]),
                  );
                }, childCount: g.value.length),
              ),
            ),
          ],
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Center(
                child: _loading
                    ? const CircularProgressIndicator()
                    : _end
                        ? const Text('Fin de tu biblioteca')
                        : OutlinedButton(key: const Key('btnGMore'), onPressed: _loadMore, child: const Text('Cargar más')),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Miniatura pedida a la laptop (que la obtiene de Google con tu sesión).
class GiCloudThumb extends StatefulWidget {
  final String id;
  final SyncController controller;
  const GiCloudThumb({super.key, required this.id, required this.controller});
  @override
  State<GiCloudThumb> createState() => GiCloudThumbState();
}

class GiCloudThumbState extends State<GiCloudThumb> {
  static int _active = 0;
  static final _queue = <Completer<void>>[];
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final client = widget.controller.client;
    if (client == null) return;
    while (_active >= 6) {
      final c = Completer<void>();
      _queue.add(c);
      await c.future;
    }
    _active++;
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await http.getUrl(await client.fileUri('/api/cloud/thumb', {'id': widget.id})).timeout(const Duration(seconds: 10));
      client.authHeaders.forEach(req.headers.set);
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode == 200) {
        final b = await res.fold<List<int>>([], (a, x) => a..addAll(x));
        if (mounted) setState(() => _bytes = Uint8List.fromList(b));
      } else {
        await res.drain<void>();
      }
    } catch (_) {
    } finally {
      http.close(force: true);
      _active--;
      if (_queue.isNotEmpty) _queue.removeAt(0).complete();
    }
  }

  @override
  Widget build(BuildContext context) => _bytes != null
      ? Image.memory(_bytes!, fit: BoxFit.cover, gaplessPlayback: true)
      : Container(color: Colors.black12, child: const Icon(Icons.image_rounded, color: Colors.black38));
}
