import 'dart:async';
import 'dart:math';

import 'package:aves/model/source/collection_source.dart';
import 'package:aves/sync/gi_updates.dart';
import 'package:aves/sync/cleanup_page.dart';
import 'package:aves/sync/google_photos_page.dart';
import 'package:aves/sync/pc_photos_page.dart';
import 'package:aves/sync/scan_page.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:gi_core/gi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class GiColors {
  static const pink = Color(0xFFFF4F9A);
  static const orange = Color(0xFFFF8A3D);
  static const violet = Color(0xFF8A4DFF);
  static const cyan = Color(0xFF22D3EE);
  static const green = Color(0xFF22C55E);
  static const amber = Color(0xFFF59E0B);
  static const red = Color(0xFFEF4444);
  static const blue = Color(0xFF3B82F6);
  static const indigo = Color(0xFF6366F1);
  static const gradient = LinearGradient(
    colors: [pink, orange, violet, cyan],
    stops: [0, .35, .68, 1],
    begin: Alignment.bottomLeft,
    end: Alignment.topRight,
  );
}

/// Confirmación grande y clara de que el celular quedó sincronizado con la PC.
Future<void> showSyncedDialog(BuildContext context, String pcName) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('syncedDialog'),
        icon: Container(
          padding: const EdgeInsets.all(14),
          decoration: const BoxDecoration(color: GiColors.green, shape: BoxShape.circle),
          child: const Icon(Icons.check_rounded, color: Colors.white, size: 44),
        ),
        title: const Text('¡Sincronizado!'),
        content: Text('Tu celular quedó conectado con $pcName.\n\nEn la laptop verás un check verde con la imagen de tu celular. '
            'La conexión sigue activa aunque bloquees el celular.'),
        actions: [FilledButton(key: const Key('btnSyncedOk'), onPressed: () => Navigator.pop(ctx), child: const Text('¡Listo!'))],
      ),
    );

String formatBytes(num b) {
  if (b < 1024) return '${b.toInt()} B';
  const u = ['KB', 'MB', 'GB', 'TB'];
  var v = b / 1024;
  var i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${u[i]}';
}

/// Pantalla "Sincronizar con PC" de Inf Gallery.
class GiSyncPage extends StatefulWidget {
  static const routeName = '/gi_sync';

  /// Permite inyectar un controlador y un lector de QR en las pruebas.
  final SyncController? controller;
  final Future<String?> Function(BuildContext context)? scanOverride;

  const GiSyncPage({super.key, this.controller, this.scanOverride});

  @override
  State<GiSyncPage> createState() => _GiSyncPageState();
}

class _GiSyncPageState extends State<GiSyncPage> {
  SyncController get c => widget.controller ?? SyncController.instance;
  bool _batteryOk = true;
  bool _manageMediaOk = true;
  StreamSubscription<LocalMoveProgress>? _doneSub;

  @override
  void dispose() {
    _doneSub?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    try {
      c.attachSource(context.read<CollectionSource>());
    } catch (_) {}
    unawaited(c.load().then((_) {
      if (c.pairing != null && !c.isActive) c.start();
    }));
    _checkPermissions();
    _doneSub = c.localDone.listen((l) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const Key('localDoneSnack'),
        backgroundColor: l.failed == 0 ? GiColors.green : GiColors.amber,
        content: Text(l.failed == 0
            ? '✓ Sincronizado: ${l.done} foto(s) ya están en tu PC y se liberaron del celular'
            : '${l.done} foto(s) pasadas; ${l.failed} con error (se reintentarán)'),
      ));
    });
  }

  Future<void> _checkPermissions() async {
    final b = await SyncNative.ignoringBattery();
    final m = await SyncNative.canManageMedia();
    if (mounted) setState(() {
      _batteryOk = b;
      _manageMediaOk = m;
    });
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), backgroundColor: error ? GiColors.red : null));
  }

  Future<void> _manual() async {
    final ctrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('manualDialog'),
        title: const Text('Escribir el código'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('En el programa de la laptop, debajo del QR, aparece un "Código manual" que empieza con GI:'),
          const SizedBox(height: 12),
          TextField(
            key: const Key('manualField'),
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(hintText: 'GI:192.168.1.5:47810:…', border: OutlineInputBorder()),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(key: const Key('btnManualOk'), onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Conectar')),
        ],
      ),
    );
    if (raw == null || raw.trim().isEmpty) return;
    await _pair(raw.trim());
  }

  Future<void> _scan() async {
    final raw = widget.scanOverride != null
        ? await widget.scanOverride!(context)
        : await Navigator.of(context).push<String>(MaterialPageRoute(settings: const RouteSettings(name: GiScanPage.routeName), builder: (_) => const GiScanPage()));
    if (raw == null) return;
    await _pair(raw);
  }

  Future<void> _pair(String raw) async {
    final err = await c.pairWith(raw);
    if (err != null) {
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            key: const Key('pairErrorDialog'),
            icon: const Icon(Icons.wifi_off_rounded, size: 40),
            title: const Text('No se pudo conectar'),
            content: Text(err),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Entendido'))],
          ),
        );
      }
    } else {
      await _checkPermissions();
      if (mounted) await showSyncedDialog(context, c.pcName);
    }
  }

  Future<void> _moveLocal() async {
    final source = context.read<CollectionSource?>();
    final entries = source?.visibleEntries.where((e) => !e.trashed && e.path != null).toList() ?? [];
    if (entries.isEmpty) {
      _snack('No hay fotos ni videos en este celular.');
      return;
    }
    final total = entries.fold<int>(0, (s, e) => s + (e.sizeBytes ?? 0));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('confirmMoveDialog'),
        icon: const Icon(Icons.drive_file_move_rounded, size: 40),
        title: Text('¿Mover ${entries.length} archivos a la PC?'),
        content: Text(
          'Se enviarán ${formatBytes(total)} a tu laptop. Cada foto se borrará del celular SOLO cuando la laptop confirme '
          'que la recibió completa e idéntica (misma huella digital).',
        ),
        actions: [
          TextButton(key: const Key('btnCancelMove'), onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(key: const Key('btnConfirmMove'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Mover')),
        ],
      ),
    );
    if (ok != true) return;
    unawaited(c.moveEntries(entries));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(title: const Text('Sincronizar con PC')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              _Hero(controller: c),
              const SizedBox(height: 16),
              if (c.pairing == null) ...[const GiUpdateTile(), const SizedBox(height: 16)],
              if (c.pairing == null) _UnpairedCard(onScan: _scan, onManual: _manual) else ...[
                _LinkCard(controller: c, onScan: _scan),
                if (!_batteryOk) ...[
                  const SizedBox(height: 12),
                  _Banner(
                    key: const Key('batteryBanner'),
                    icon: Icons.battery_alert_rounded,
                    color: GiColors.amber,
                    text: 'Para que siga funcionando con el celular bloqueado, permite que Inf Gallery ignore el ahorro de batería.',
                    action: 'Permitir',
                    onAction: () async {
                      await SyncNative.requestIgnoreBattery();
                      await Future<void>.delayed(const Duration(seconds: 2));
                      await _checkPermissions();
                    },
                  ),
                ],
                const SizedBox(height: 16),
                Card(
                  child: ListTile(
                    key: const Key('btnOpenPcPhotos'),
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(gradient: GiColors.gradient, borderRadius: BorderRadius.circular(12)),
                      child: const Icon(Icons.photo_library_rounded, color: Colors.white),
                    ),
                    title: const Text('Ver las fotos de mi PC', style: TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: const Text('Desde el celular, como una galería. Lo que veas queda guardado para verlo sin conexión.'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      settings: const RouteSettings(name: GiPcPhotosPage.routeName),
                      builder: (_) => GiPcPhotosPage(controller: c),
                    )),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: ListTile(
                    key: const Key('btnOpenGooglePhotos'),
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: GiColors.violet, borderRadius: BorderRadius.circular(12)),
                      child: const Icon(Icons.cloud_rounded, color: Colors.white),
                    ),
                    title: const Text('Mis fotos de Google', style: TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: const Text('Mira tus fotos de Google Fotos, elige cuáles pasar a la laptop o migra todo.'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      settings: const RouteSettings(name: GiGooglePhotosPage.routeName),
                      builder: (_) => GiGooglePhotosPage(controller: c),
                    )),
                  ),
                ),
                const SizedBox(height: 16),
                _CloudCard(controller: c, onError: (m) => _snack(m, error: true)),
                const SizedBox(height: 12),
                Card(
                  child: ListTile(
                    key: const Key('btnOpenCleanup'),
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(color: GiColors.cyan, borderRadius: BorderRadius.circular(12)),
                      child: const Icon(Icons.auto_awesome_rounded, color: Colors.white),
                    ),
                    title: const Text('Asistente de limpieza', style: TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: const Text('Borra de Google Fotos lo que ya está guardado en la laptop y libera espacio.'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      settings: const RouteSettings(name: GiCleanupPage.routeName),
                      builder: (_) => GiCleanupPage(controller: c),
                    )),
                  ),
                ),
                const SizedBox(height: 16),
                _LocalCard(controller: c, onMove: _moveLocal, manageMediaOk: _manageMediaOk, onFixManageMedia: () async {
                  await SyncNative.requestManageMedia();
                  await Future<void>.delayed(const Duration(seconds: 2));
                  await _checkPermissions();
                }),
                const SizedBox(height: 20),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (c.isActive)
                      OutlinedButton.icon(
                        key: const Key('btnStopSync'),
                        onPressed: c.stop,
                        icon: const Icon(Icons.stop_circle_outlined),
                        label: const Text('Detener sincronización'),
                      )
                    else
                      FilledButton.icon(
                        key: const Key('btnStartSync'),
                        onPressed: c.start,
                        icon: const Icon(Icons.sync_rounded),
                        label: const Text('Activar sincronización'),
                      ),
                    TextButton.icon(
                      key: const Key('btnForget'),
                      onPressed: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('¿Olvidar esta PC?'),
                            content: const Text('Tendrás que volver a escanear el código QR para conectarte.'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
                              FilledButton(key: const Key('btnConfirmForget'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Olvidar')),
                            ],
                          ),
                        );
                        if (ok == true) await c.forget();
                      },
                      icon: const Icon(Icons.link_off_rounded),
                      label: const Text('Olvidar esta PC'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const GiUpdateTile(),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _Hero extends StatelessWidget {
  final SyncController controller;
  const _Hero({required this.controller});

  @override
  Widget build(BuildContext context) {
    final connected = controller.state == LinkState.connected;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(gradient: GiColors.gradient, borderRadius: BorderRadius.circular(24)),
      child: Row(
        children: [
          ClipRRect(borderRadius: BorderRadius.circular(14), child: Image.asset('assets/galeria_infinite_logo.png', width: 56, height: 56)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Inf Gallery', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
              Text(
                connected ? 'Tu celular y tu laptop están sincronizados' : 'Pasa tus fotos de Google Fotos y del celular a tu laptop',
                style: const TextStyle(color: Colors.white),
              ),
            ]),
          ),
        ],
      ),
    );
  }
}

class _UnpairedCard extends StatelessWidget {
  final VoidCallback onScan;
  final VoidCallback onManual;
  const _UnpairedCard({required this.onScan, required this.onManual});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(children: [
          const SizedBox(height: 8),
          const _PhoneToLaptop(active: false),
          const SizedBox(height: 18),
          const Text('Conecta con tu laptop', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          const Text(
            '1. Abre el programa Inf Gallery en tu laptop.\n'
            '2. Conecta ambos al mismo Wi-Fi.\n'
            '3. Escanea el código QR que aparece en la pantalla.',
            style: TextStyle(height: 1.5),
          ),
          const SizedBox(height: 18),
          FilledButton.icon(
            key: const Key('btnScan'),
            onPressed: onScan,
            icon: const Icon(Icons.qr_code_scanner_rounded),
            label: const Text('Escanear código QR'),
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16)),
          ),
          const SizedBox(height: 6),
          TextButton.icon(
            key: const Key('btnManual'),
            onPressed: onManual,
            icon: const Icon(Icons.keyboard_rounded),
            label: const Text('¿No funciona la cámara? Escribe el código'),
          ),
        ]),
      ),
    );
  }
}

class _PhoneToLaptop extends StatefulWidget {
  final bool active;
  const _PhoneToLaptop({required this.active});
  @override
  State<_PhoneToLaptop> createState() => _PhoneToLaptopState();
}

class _PhoneToLaptopState extends State<_PhoneToLaptop> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();
  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.active ? GiColors.green : GiColors.violet;
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      Icon(Icons.smartphone_rounded, size: 54, color: color),
      SizedBox(
        width: 90,
        child: AnimatedBuilder(
          animation: _a,
          builder: (context, _) => Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: List.generate(4, (i) {
              final phase = (_a.value * 4 - i) % 4;
              final o = phase < 1 ? 1.0 - phase * .6 : .25;
              return Icon(Icons.circle, size: 9, color: color.withValues(alpha: o.clamp(.15, 1)));
            }),
          ),
        ),
      ),
      Icon(Icons.laptop_windows_rounded, size: 62, color: color),
    ]);
  }
}

class _LinkCard extends StatelessWidget {
  final SyncController controller;
  final VoidCallback onScan;
  const _LinkCard({required this.controller, required this.onScan});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final (title, color, icon) = switch (c.state) {
      LinkState.connected => ('Sincronizado con ${c.pcName}', GiColors.green, Icons.check_circle_rounded),
      LinkState.connecting => ('Conectando…', GiColors.cyan, Icons.sync_rounded),
      LinkState.offline => ('Buscando a ${c.pcName}…', GiColors.amber, Icons.wifi_find_rounded),
      LinkState.unpaired => ('Sin vincular', Colors.grey, Icons.link_off_rounded),
      LinkState.needsRescan => ('El código de la laptop cambió', GiColors.red, Icons.qr_code_2_rounded),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _PhoneToLaptop(active: c.state == LinkState.connected),
          const SizedBox(height: 14),
          Row(children: [
            Icon(icon, color: color, size: 28),
            const SizedBox(width: 10),
            Expanded(child: Text(title, key: const Key('linkTitle'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: color))),
          ]),
          const SizedBox(height: 6),
          Text(
            c.state == LinkState.connected
                ? (c.isActive ? 'Puedes bloquear el celular: la sincronización sigue activa hasta que la detengas.' : 'La sincronización está detenida.')
                : (c.lastError ?? 'Asegúrate de que la laptop tenga el programa abierto y esté en el mismo Wi-Fi.'),
            style: const TextStyle(height: 1.35),
          ),
          if (c.state == LinkState.needsRescan) ...[
            const SizedBox(height: 12),
            const Text('La laptop ya no reconoce este celular (por ejemplo, se reinstaló el programa o se desvinculó). '
                'Escanea otra vez el QR que aparece en el programa y listo.'),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('btnRescanBig'),
              onPressed: onScan,
              style: FilledButton.styleFrom(backgroundColor: GiColors.red, padding: const EdgeInsets.symmetric(vertical: 14)),
              icon: const Icon(Icons.qr_code_scanner_rounded),
              label: const Text('Escanear de nuevo'),
            ),
          ] else if (c.state != LinkState.connected) ...[
            if (c.offlineForAWhile) ...[
              const SizedBox(height: 12),
              Container(
                key: const Key('offlineTips'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: GiColors.amber.withValues(alpha: .1), borderRadius: BorderRadius.circular(12)),
                child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('¿No conecta? Revisa:', style: TextStyle(fontWeight: FontWeight.w800)),
                  SizedBox(height: 6),
                  Text('1. El programa Inf Gallery está abierto en la laptop (o en la bandeja, junto al reloj).'),
                  Text('2. El celular y la laptop están en la MISMA red Wi-Fi (no datos móviles).'),
                  Text('3. En la laptop, si aparece el aviso del Firewall, pulsa "Permitir conexión del celular".'),
                  Text('4. Algunas redes de invitados o de oficina bloquean la conexión entre equipos: prueba con la red de tu casa.'),
                ]),
              ),
            ],
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(key: const Key('btnRescan'), onPressed: onScan, icon: const Icon(Icons.qr_code_scanner_rounded), label: const Text('Volver a escanear')),
            ),
          ],
        ]),
      ),
    );
  }
}

class _CloudCard extends StatelessWidget {
  final SyncController controller;
  final void Function(String) onError;
  const _CloudCard({required this.controller, required this.onError});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final p = c.cloudProgress;
    final connected = c.state == LinkState.connected;
    final running = p.state == EngineState.running || p.state == EngineState.pausing;
    final pending = p.googleTotal > 0 || p.state == EngineState.finished ? p.remaining : max(0, p.found - p.migrated - p.alreadyDone);
    final total = p.migrated + pending;
    final ratio = total == 0 ? (p.state == EngineState.finished ? 1.0 : 0.0) : p.migrated / total;
    final gState = c.googleState;
    final stateText = switch (p.state) {
      EngineState.running => 'Migrando foto por foto…',
      EngineState.pausing => 'Pausando…',
      EngineState.paused => 'En pausa (avance guardado)',
      EngineState.needsLogin => 'Inicia sesión en Google en la laptop',
      EngineState.finished => '¡Migración completa!',
      EngineState.error => p.message ?? 'Detenido',
      EngineState.idle => p.migrated > 0 ? 'Lista para continuar' : 'Lista para empezar',
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(gradient: GiColors.gradient, borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.cloud_download_rounded, color: Colors.white),
            ),
            const SizedBox(width: 12),
            const Expanded(child: Text('Google Fotos → Laptop', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          ]),
          const SizedBox(height: 14),
          Row(children: [
            SizedBox(
              width: 96,
              height: 96,
              child: Stack(fit: StackFit.expand, children: [
                CircularProgressIndicator(value: ratio, strokeWidth: 10, backgroundColor: Colors.white12, color: p.state == EngineState.finished ? GiColors.green : GiColors.violet),
                Center(child: Text('${(ratio * 100).toStringAsFixed(0)}%', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900))),
              ]),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(stateText, key: const Key('cloudState'), style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Text('${p.migrated} fotos migradas · ${formatBytes(p.bytes)}'),
                if (p.found > 0) Text('$pending pendientes'),
                if (p.failed > 0) Text('${p.failed} con error (se reintentarán)', style: const TextStyle(color: GiColors.red)),
                if (running && p.bytesPerSecond > 0) Text('${formatBytes(p.bytesPerSecond)}/s'),
              ]),
            ),
          ]),
          if (running && p.currentName != null) ...[
            const SizedBox(height: 10),
            Text(p.currentName!, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: p.currentTotal != null && p.currentTotal! > 0 ? (p.currentReceived / p.currentTotal!).clamp(0.0, 1.0) : null),
          ],
          const SizedBox(height: 12),
          if (connected && gState != 'loggedIn')
            const _Banner(icon: Icons.login_rounded, color: GiColors.amber, text: 'En la laptop pulsa "Conectar Google Fotos" e inicia sesión con tu cuenta.'),
          if (connected && !c.pcHasDestination)
            const _Banner(icon: Icons.folder_off_rounded, color: GiColors.amber, text: 'En la laptop elige la carpeta donde se guardarán las fotos.'),
          if (connected && gState == 'loggedIn' && c.googleAccount != null)
            Text('Cuenta: ${c.googleAccount}', style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: running
                  ? FilledButton.icon(
                      key: const Key('btnPauseCloud'),
                      onPressed: !connected || p.state == EngineState.pausing
                          ? null
                          : () async {
                              final e = await c.pauseCloud();
                              if (e != null) onError(e);
                            },
                      style: FilledButton.styleFrom(backgroundColor: GiColors.amber),
                      icon: const Icon(Icons.pause_rounded),
                      label: const Text('Pausar'),
                    )
                  : FilledButton.icon(
                      key: const Key('btnStartCloud'),
                      onPressed: !connected
                          ? null
                          : () async {
                              final problem = c.startProblem;
                              if (problem != null) {
                                onError(problem);
                                return;
                              }
                              final e = await c.startCloud();
                              if (e != null) onError(e);
                            },
                      style: FilledButton.styleFrom(backgroundColor: GiColors.green),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(p.migrated > 0 ? 'Continuar migración' : 'Empezar migración'),
                    ),
            ),
          ]),
          const SizedBox(height: 6),
          Text(
            switch (c.deleteMode) {
              'permanent' => 'Modo: borrado permanente tras verificar cada foto',
              'keep' => 'Modo: solo copiar (se conservan en Google Fotos)',
              _ => 'Modo: enviar a la papelera tras verificar cada foto',
            },
            style: const TextStyle(fontSize: 12),
            textAlign: TextAlign.center,
          ),
        ]),
      ),
    );
  }
}

class _LocalCard extends StatelessWidget {
  final SyncController controller;
  final VoidCallback onMove;
  final bool manageMediaOk;
  final VoidCallback onFixManageMedia;
  const _LocalCard({required this.controller, required this.onMove, required this.manageMediaOk, required this.onFixManageMedia});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final l = c.local;
    final connected = c.state == LinkState.connected;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(color: GiColors.cyan, borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.phone_android_rounded, color: Colors.white),
            ),
            const SizedBox(width: 12),
            const Expanded(child: Text('Este celular → Laptop', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          ]),
          const SizedBox(height: 10),
          const Text('Mueve las fotos y videos guardados en el celular para liberar espacio.'),
          if (l.running || l.done > 0 || l.failed > 0) ...[
            const SizedBox(height: 12),
            Text('${l.done} de ${l.total} enviados${l.failed > 0 ? ' · ${l.failed} con error' : ''} · ${formatBytes(l.bytes)}', key: const Key('localProgress')),
            if (l.running) ...[
              const SizedBox(height: 6),
              LinearProgressIndicator(value: l.total == 0 ? null : (l.done + l.currentRatio) / l.total),
              if (l.current != null) Text(l.current!, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis),
            ],
            if (l.lastError != null) Text(l.lastError!, style: const TextStyle(color: GiColors.red, fontSize: 12)),
          ],
          if (!manageMediaOk) ...[
            const SizedBox(height: 10),
            _Banner(
              icon: Icons.admin_panel_settings_rounded,
              color: GiColors.violet,
              text: 'Permite "Administrar multimedia" para borrar sin pedir confirmación por cada foto.',
              action: 'Permitir',
              onAction: onFixManageMedia,
            ),
          ],
          SwitchListTile(
            key: const Key('switchAuto'),
            contentPadding: EdgeInsets.zero,
            value: c.autoMove,
            onChanged: (v) => c.setAutoMove(v),
            title: const Text('Mover automáticamente las fotos nuevas'),
            subtitle: const Text('Cada foto que tomes se pasará a la laptop y se liberará del celular'),
          ),
          const SizedBox(height: 4),
          if (l.running)
            OutlinedButton.icon(key: const Key('btnCancelLocal'), onPressed: c.cancelLocal, icon: const Icon(Icons.stop_rounded), label: const Text('Detener envío'))
          else
            FilledButton.icon(
              key: const Key('btnMoveLocal'),
              onPressed: connected && c.pcHasDestination ? onMove : null,
              icon: const Icon(Icons.drive_file_move_rounded),
              label: const Text('Mover fotos del celular a la PC'),
            ),
        ]),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;
  final String? action;
  final VoidCallback? onAction;
  const _Banner({super.key, required this.icon, required this.color, required this.text, this.action, this.onAction});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: color.withValues(alpha: .12), borderRadius: BorderRadius.circular(14), border: Border.all(color: color.withValues(alpha: .4))),
      child: Row(children: [
        Icon(icon, color: color),
        const SizedBox(width: 10),
        Expanded(child: Text(text)),
        if (action != null) TextButton(onPressed: onAction, child: Text(action!)),
      ]),
    );
  }
}
