import 'dart:io';

import 'package:aves/sync/gi_filters.dart';
import 'package:aves/sync/gi_phone_filters.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:aves/sync/sync_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gi_core/gi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// PC falsa (servidor real en la red local de la prueba).
class FakePc implements SyncHost {
  @override
  final String token = PairingInfo.generateToken();
  @override
  String get pcName => 'Laptop de prueba';
  DeviceInfo? paired;
  int starts = 0, pauses = 0;
  String engineState = 'idle';
  bool hasDest = true;
  String googleState = 'loggedIn';
  @override
  late DestinationLayout destination;
  @override
  Ledger? ledger;
  @override
  LibraryIndex? library;
  @override
  ThumbnailService? thumbnails;


  @override
  Future<String?> cleanupScan() async {
    cleanupCalls.add('scan');
    if (cleanupError == null) {
      cleanup = const CleanupProgress(state: CleanupState.ready, scanned: 10, matched: 3, matchedBytes: 3 << 20, total: 12, onLaptop: 5, trashMatched: 2, trashBytes: 2 << 20, missing: 7, message: '3 fotos ya están en la laptop').toJson();
    }
    return cleanupError;
  }
  @override
  Future<String?> cleanupClean({String? mode}) async {
    cleanupCalls.add('clean:$mode');
    if (cleanupError == null) {
      cleanup = const CleanupProgress(state: CleanupState.done, scanned: 10, matched: 3, matchedBytes: 3 << 20, deleted: 3, message: 'Listo: 3 fotos liberadas').toJson();
    }
    return cleanupError;
  }
  Map<String, Object?> cleanup = const CleanupProgress().toJson();
  final List<String> cleanupCalls = [];
  String? cleanupError;

  @override
  Future<Map<String, Object?>> cloudList(String? cursor) async => cloudPages[cursor] ?? {'items': [], 'next': null, 'state': googleState};
  @override
  Future<List<int>?> cloudThumb(String id) async => cloudThumbs[id];
  @override
  Future<String?> migrateSelected(List<String> ids) async {
    migratedIds.addAll(ids);
    return null;
  }
  final Map<String?, Map<String, Object?>> cloudPages = {};
  final Map<String, List<int>> cloudThumbs = {};
  final List<String> migratedIds = [];

  @override
  void onDevicePaired(DeviceInfo d) => paired = d;
  @override
  void onDeviceSeen() {}
  @override
  void onLocalFileReceived(String n, int s) {}
  @override
  Future<void> startCloudMigration() async {
    starts++;
    engineState = 'running';
  }

  @override
  Future<void> pauseCloudMigration() async {
    pauses++;
    engineState = 'paused';
  }

  @override
  Map<String, Object?> statusJson() => {
        'pcName': pcName,
        'hasDestination': hasDest,
        'deleteMode': 'trash',
        'google': {'state': googleState, 'account': 'yo@gmail.com'},
        'startProblem': hasDest && googleState == 'loggedIn' ? null : 'Falta configurar la laptop',
        'cleanup': cleanup,
        'progress': {'state': engineState, 'found': 10, 'migrated': engineState == 'idle' ? 0 : 4, 'alreadyDone': 0, 'failed': 0, 'bytes': 4096},
      };
}

void main() {
  late FakePc pc;
  late SyncServer server;
  late Directory dir;
  late int port;
  String? nextScan;

  Future<void> real(WidgetTester t, Future<void> Function() f) async => t.runAsync(f);

  Future<void> waitUntil(WidgetTester t, bool Function() cond, {int max = 300}) async {
    for (var i = 0; i < max && !cond(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 30));
    }
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  /// La lista solo construye lo visible: desplazarse hasta encontrar el botón.
  Future<void> reveal(WidgetTester t, String key) async {
    final f = find.byKey(Key(key));
    for (var i = 0; i < 12 && f.evaluate().isEmpty; i++) {
      await t.drag(find.byType(ListView).first, const Offset(0, -300));
      await t.pump(const Duration(milliseconds: 200));
    }
    for (var i = 0; i < 12 && f.evaluate().isEmpty; i++) {
      await t.drag(find.byType(ListView).first, const Offset(0, 300));
      await t.pump(const Duration(milliseconds: 200));
    }
    await t.ensureVisible(f);
    await t.pump(const Duration(milliseconds: 200));
  }

  /// Cierra la confirmación "¡Sincronizado!" si está abierta.
  Future<void> dismissSynced(WidgetTester t) async {
    await waitUntil(t, () => find.byKey(const Key('syncedDialog')).evaluate().isNotEmpty, max: 100);
    if (find.byKey(const Key('btnSyncedOk')).evaluate().isNotEmpty) {
      expect(find.text('¡Sincronizado!'), findsOneWidget);
      await t.tap(find.byKey(const Key('btnSyncedOk')));
      await waitUntil(t, () => false, max: 5);
    }
  }

  Future<void> boot(WidgetTester t) async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    await t.runAsync(() => SyncController.instance.forget());
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 2.5;
    addTearDown(t.view.resetPhysicalSize);
    await real(t, () async {
      dir = await Directory.systemTemp.createTemp('gi_android');
      pc = FakePc()..destination = DestinationLayout(dir.path, FolderLayout.yearMonth);
      pc.ledger = await Ledger.open(dir.path);
      server = SyncServer(pc);
      port = await server.start(port: 0, discovery: false);
    });
    await t.pumpWidget(MaterialApp(
      home: GiSyncPage(controller: SyncController.instance, scanOverride: (_) async => nextScan),
    ));
    await waitUntil(t, () => false, max: 5);
  }

  Future<void> shutdown(WidgetTester t) async {
    var done = false;
    SyncController.instance.forget().whenComplete(() => done = true);
    await waitUntil(t, () => done);
    await t.pumpWidget(const SizedBox());
    await real(t, () async {
      await server.stop();
      await pc.ledger?.close();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
  }

  String qr() => PairingInfo(pcName: pc.pcName, hosts: ['127.0.0.1'], port: port, token: pc.token).encode();

  testWidgets('sin vincular: muestra instrucciones y botón de escanear', (t) async {
    await boot(t);
    expect(find.text('Conecta con tu laptop'), findsOneWidget);
    expect(find.byKey(const Key('btnScan')), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('escanear: cancelar no hace nada', (t) async {
    await boot(t);
    nextScan = null;
    await t.tap(find.byKey(const Key('btnScan')));
    await waitUntil(t, () => false, max: 5);
    expect(find.byKey(const Key('btnScan')), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('escanear un QR que no es nuestro → mensaje claro', (t) async {
    await boot(t);
    nextScan = 'https://www.google.com';
    await t.tap(find.byKey(const Key('btnScan')));
    await waitUntil(t, () => find.byKey(const Key('pairErrorDialog')).evaluate().isNotEmpty);
    expect(find.textContaining('no es de Inf Gallery'), findsOneWidget);
    await t.tap(find.text('Entendido'));
    await waitUntil(t, () => false, max: 5);
    expect(SyncController.instance.pairing, isNull);
    await shutdown(t);
  });

  testWidgets('QR de una PC apagada → no se cuelga y explica', (t) async {
    await boot(t);
    nextScan = PairingInfo(pcName: 'x', hosts: ['127.0.0.1'], port: 1, token: PairingInfo.generateToken()).encode();
    await t.tap(find.byKey(const Key('btnScan')));
    await waitUntil(t, () => find.byKey(const Key('pairErrorDialog')).evaluate().isNotEmpty, max: 600);
    expect(find.textContaining('mismo Wi-Fi'), findsWidgets);
    await t.tap(find.text('Entendido'));
    await shutdown(t);
  });

  testWidgets('flujo completo: vincular, iniciar, pausar, detener, activar, olvidar', (t) async {
    await boot(t);
    nextScan = qr();
    await t.tap(find.byKey(const Key('btnScan')));
    await waitUntil(t, () => SyncController.instance.state == LinkState.connected && SyncController.instance.pcStatus.isNotEmpty);
    await dismissSynced(t);
    expect(pc.paired, isNotNull);
    expect(find.text('Sincronizado con Laptop de prueba'), findsOneWidget);
    expect(find.byKey(const Key('btnShareApp')), findsOneWidget);
    expect(find.text('Lista para empezar'), findsOneWidget);

    // Iniciar migración desde el celular
    await reveal(t, 'btnStartCloud');
    await t.tap(find.byKey(const Key('btnStartCloud')));
    await waitUntil(t, () => pc.starts == 1 && find.byKey(const Key('btnPauseCloud')).evaluate().isNotEmpty);
    expect(find.text('Migrando foto por foto…'), findsOneWidget);

    // Pausar
    await t.tap(find.byKey(const Key('btnPauseCloud')));
    await waitUntil(t, () => pc.pauses == 1 && find.text('En pausa (avance guardado)').evaluate().isNotEmpty);
    expect(find.text('Continuar migración'), findsOneWidget);

    // Interruptor de movimiento automático
    await reveal(t, 'switchAuto');
    await t.tap(find.byKey(const Key('switchAuto')));
    await waitUntil(t, () => SyncController.instance.autoMove);
    await t.tap(find.byKey(const Key('switchAuto')));
    await waitUntil(t, () => !SyncController.instance.autoMove);

    // Mover del celular sin galería cargada → aviso, sin errores
    await reveal(t, 'btnMoveLocal');
    await t.tap(find.byKey(const Key('btnMoveLocal')));
    await waitUntil(t, () => find.text('No hay fotos ni videos en este celular.').evaluate().isNotEmpty);

    // Detener / activar
    await reveal(t, 'btnStopSync');
    await t.tap(find.byKey(const Key('btnStopSync')));
    await waitUntil(t, () => !SyncController.instance.isActive);
    await reveal(t, 'btnStartSync');
    expect(find.byKey(const Key('btnStartSync')), findsOneWidget);
    await t.tap(find.byKey(const Key('btnStartSync')));
    await waitUntil(t, () => SyncController.instance.isActive);

    // Olvidar PC (esperar a que se oculten los avisos emergentes)
    await t.pump(const Duration(seconds: 6));
    await t.pump(const Duration(seconds: 1));
    await reveal(t, 'btnForget');
    await t.tap(find.byKey(const Key('btnForget')));
    await waitUntil(t, () => find.byKey(const Key('btnConfirmForget')).evaluate().isNotEmpty);
    await t.tap(find.byKey(const Key('btnConfirmForget')));
    await waitUntil(t, () => SyncController.instance.pairing == null);
    expect(find.byKey(const Key('btnScan')), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('laptop sin configurar: avisa qué falta y no inicia', (t) async {
    await boot(t);
    pc.hasDest = false;
    pc.googleState = 'browserOpen';
    nextScan = qr();
    await t.tap(find.byKey(const Key('btnScan')));
    await waitUntil(t, () => SyncController.instance.pcStatus.isNotEmpty);
    await dismissSynced(t);
    expect(find.textContaining('elige la carpeta'), findsOneWidget);
    expect(find.textContaining('Conectar Google Fotos'), findsOneWidget);
    await reveal(t, 'btnStartCloud');
    await t.tap(find.byKey(const Key('btnStartCloud')));
    await waitUntil(t, () => find.text('Falta configurar la laptop').evaluate().isNotEmpty);
    expect(pc.starts, 0);
    await shutdown(t);
  });

  testWidgets('al abrir la app (o volver a ella) se conecta sola con la laptop vinculada', (t) async {
    await boot(t);
    final c = SyncController.instance;
    // Vinculada antes, pero sin la sincronización activa (app recién abierta).
    c.pairing = PairingInfo.tryDecode(qr());
    await real(t, () => c.stop());
    expect(c.isActive, isFalse);
    await real(t, () => c.autoConnect());
    expect(c.isActive, isTrue, reason: 'no hace falta entrar en "Sincronizar con PC"');
    await waitUntil(t, () => c.state == LinkState.connected);
    expect(c.state, LinkState.connected);
    // Volver a la app con todo activo: solo revisa enseguida (no duplica nada).
    await real(t, () => c.autoConnect());
    expect(c.isActive, isTrue);
    // Sin vincular: no hace nada.
    await real(t, () => c.forget());
    await real(t, () => c.autoConnect());
    expect(c.isActive, isFalse);
    await shutdown(t);
  });

  test('filtros del modo celular: se convierten en los filtros de la galería y vuelven igual', () {
    for (final f in const [
      GiFilter(kind: GiKind.photo),
      GiFilter(kind: GiKind.video, favorites: true),
      GiFilter(year: 2023),
      GiFilter(kind: GiKind.photo, favorites: true, year: 2021, month: 6),
      GiFilter.none,
    ]) {
      final filters = GiPhoneFilters.toFilters(f);
      expect(filters.every(GiPhoneFilters.isOurs), isTrue);
      expect(GiPhoneFilters.fromFilters(filters), f);
    }
    expect(GiPhoneFilters.toFilters(GiFilter.none), isEmpty);
  });

  testWidgets('la laptop se apaga: pasa a "Buscando…" sin cerrarse', (t) async {
    await boot(t);
    nextScan = qr();
    await t.tap(find.byKey(const Key('btnScan')));
    await waitUntil(t, () => SyncController.instance.state == LinkState.connected);
    await dismissSynced(t);
    await real(t, () => server.stop());
    for (var i = 0; i < 20; i++) {
      await waitUntil(t, () => SyncController.instance.state == LinkState.offline, max: 75);
      if (SyncController.instance.state == LinkState.offline) break;
    }
    expect(find.textContaining('Buscando a Laptop de prueba'), findsOneWidget);
    expect(find.byKey(const Key('btnRescan')), findsOneWidget);
    // vuelve a encender
    await real(t, () async {
      server = SyncServer(pc);
      await server.start(port: port, discovery: false);
    });
    await waitUntil(t, () => SyncController.instance.state == LinkState.connected, max: 1500);
    expect(find.text('Sincronizado con Laptop de prueba'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('asistente de limpieza desde el celular: analizar, cancelar y liberar', (t) async {
    await boot(t);
    nextScan = qr();
    await t.tap(find.byKey(const Key('btnScan')));
    await waitUntil(t, () => SyncController.instance.state == LinkState.connected && SyncController.instance.pcStatus.isNotEmpty);
    await dismissSynced(t);
    await reveal(t, 'btnOpenCleanup');
    await t.tap(find.byKey(const Key('btnOpenCleanup')));
    await waitUntil(t, () => find.byKey(const Key('btnPhoneCleanupScan')).evaluate().isNotEmpty);
    expect(find.byKey(const Key('btnPhoneCleanupClean')), findsNothing);

    await t.tap(find.byKey(const Key('btnPhoneCleanupScan')));
    await waitUntil(t, () => find.byKey(const Key('btnPhoneCleanupClean')).evaluate().isNotEmpty);
    expect(pc.cleanupCalls, ['scan']);
    expect(find.text('3 fotos ya están en la laptop'), findsOneWidget);
    expect(find.text('Mover a la papelera (3)'), findsOneWidget);
    expect(find.text('Eliminar definitivamente (5)'), findsOneWidget);
    expect(find.text('5 de 12 fotos ya están a salvo en tu laptop'), findsOneWidget);

    await t.tap(find.byKey(const Key('btnPhoneCleanupClean')));
    await waitUntil(t, () => find.byKey(const Key('confirmPhoneCleanup')).evaluate().isNotEmpty);
    await t.tap(find.text('Cancelar'));
    await waitUntil(t, () => false, max: 5);
    expect(pc.cleanupCalls, ['scan']);

    await reveal(t, 'btnPhoneCleanupPermanent');
    await t.tap(find.byKey(const Key('btnPhoneCleanupPermanent')));
    await waitUntil(t, () => find.byKey(const Key('btnConfirmPhoneCleanup')).evaluate().isNotEmpty);
    await t.tap(find.byKey(const Key('btnConfirmPhoneCleanup')));
    await waitUntil(t, () => find.text('Listo: 3 fotos liberadas').evaluate().isNotEmpty);
    expect(pc.cleanupCalls, ['scan', 'clean:permanent']);

    // Si la laptop no puede, el celular muestra el motivo.
    pc.cleanupError = 'Primero inicia sesión con Google en la laptop.';
    await t.tap(find.byKey(const Key('btnPhoneCleanupScan')));
    await waitUntil(t, () => find.text('Primero inicia sesión con Google en la laptop.').evaluate().isNotEmpty);
    await t.pageBack();
    await waitUntil(t, () => false, max: 5);
    await shutdown(t);
  });
}
