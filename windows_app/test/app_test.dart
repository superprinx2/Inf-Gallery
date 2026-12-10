import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:galeria_infinite_pc/google/google_photos_source.dart';
import 'package:galeria_infinite_pc/main.dart';
import 'package:galeria_infinite_pc/services/app_controller.dart';
import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;

Uint8List jpeg(int size, int seed) {
  final r = Random(seed);
  final b = Uint8List.fromList(List.generate(size, (_) => r.nextInt(256)));
  b.setAll(0, [0xFF, 0xD8, 0xFF, 0xE0]);
  return b;
}

/// Google Fotos falso para probar la interfaz sin internet.
/// Google Drive simulado: imágenes y videos con nombre, tamaño y fecha.
class FakeDrive implements CloudSource {
  final Map<String, Uint8List> files = {};
  final Set<String> trashed = {};
  final Set<String> deleted = {};
  int listed = 0;
  void add(int n) {
    for (var i = 0; i < n; i++) {
      files['d${files.length}'] = jpeg(600 + i, 500 + files.length);
    }
  }

  @override
  Future<CloudPage> listPage(String? cursor) async {
    listed++;
    return CloudPage([
      for (final e in files.entries)
        if (!trashed.contains(e.key) && !deleted.contains(e.key)) CloudItem(id: e.key, fileName: 'DRIVE_${e.key}.jpg', size: e.value.length, taken: DateTime(2019, 5, 1)),
    ], null);
  }

  @override
  Future<List<CloudItem>> resolve(List<CloudItem> items) async => items;
  @override
  Future<void> download(CloudItem item, File target, {void Function(int, int?)? onProgress, CancelToken? cancel}) async => target.writeAsBytes(files[item.id]!);
  @override
  Future<void> trash(List<CloudItem> items) async => trashed.addAll(items.map((e) => e.id));
  @override
  Future<void> deletePermanently(List<CloudItem> items) async => deleted.addAll(items.map((e) => e.id));
  @override
  bool get canDeletePermanently => true;
}

class FakeGoogle implements GoogleConnector {
  GoogleConnState state = GoogleConnState.disconnected;
  String? account;
  final Map<String, Uint8List> files = {};
  final List<String> order = [];
  final Set<String> trashed = {};
  final Set<String> purged = {};
  bool learning = false;
  int opened = 0;
  Duration downloadDelay = Duration.zero;
  @override
  LearnedAction? learnedPurge;
  void Function(LearnedAction)? _onLearned;

  void add(int n) {
    for (var i = 0; i < n; i++) {
      final id = 'f${order.length}';
      files[id] = jpeg(800 + i, order.length);
      order.add(id);
    }
  }

  @override
  set onLearned(void Function(LearnedAction action)? cb) => _onLearned = cb;

  void simulateUserTeaches() {
    learnedPurge = const LearnedAction('XwAOJf', '[null,2,"__GI_KEYS__",1]');
    learning = false;
    _onLearned?.call(learnedPurge!);
  }

  @override
  bool get isLearning => learning;
  @override
  bool get canDeletePermanently => true;
  int autoLearned = 0;
  bool lastOpenMinimized = false;
  final Map<String, List<int>> thumbs = {};

  int minimized = 0;
  @override
  Future<void> minimizeWindow() async => minimized++;

  @override
  Future<List<int>?> fetchThumb(String url) async {
    final id = url.split('/').last.split('=').first;
    return thumbs[id];
  }
  int recentCalls = 0;

  @override
  Future<CloudPage> listRecent(String? cursor) async {
    recentCalls++;
    final vis = order.reversed.where((id) => !trashed.contains(id)).toList();
    return CloudPage(vis.take(50).map((id) => CloudItem(id: id, deleteKey: 'k$id')).toList(), null);
  }

  String? lastAccountHint;
  @override
  Future<void> openBrowser({bool minimized = false, String? accountHint}) async {
    lastAccountHint = accountHint;
    lastOpenMinimized = minimized;
    opened++;
    if (state == GoogleConnState.disconnected) state = GoogleConnState.browserOpen;
  }

  @override
  Future<(GoogleConnState, String?)> checkState() async => (state, account);
  @override
  Future<void> startLearning() async => learning = true;
  @override
  Future<void> stopLearning() async => learning = false;
  @override
  Future<void> dispose() async {}

  @override
  Future<CloudPage> listPage(String? cursor) async {
    final vis = order.where((id) => !trashed.contains(id)).toList();
    final start = cursor == null ? 0 : int.parse(cursor);
    final pageItems = vis.skip(start).take(pageSize).toList();
    final next = start + pageSize < vis.length ? '${start + pageSize}' : null;
    return CloudPage(pageItems.map((id) => CloudItem(id: id, deleteKey: 'k$id', thumbUrl: 'https://lh3.test/$id', taken: DateTime(2022, 8, 1))).toList(), next);
  }

  int pageSize = 50;

  @override
  Future<List<CloudItem>> resolve(List<CloudItem> items) async => items.map((i) => i.copyWith(fileName: '${i.id}.jpg', size: files[i.id]!.length, taken: DateTime(2022, 8, 1))).toList();

  final Set<String> failing = {};
  @override
  Future<void> download(CloudItem item, File target, {void Function(int, int?)? onProgress, CancelToken? cancel}) async {
    if (downloadDelay > Duration.zero) await Future<void>.delayed(downloadDelay);
    if (failing.contains(item.id)) throw const SocketException('429 Too Many Requests');
    await target.writeAsBytes(files[item.id]!);
    onProgress?.call(files[item.id]!.length, files[item.id]!.length);
  }

  @override
  Future<void> trash(List<CloudItem> items) async => trashed.addAll(items.map((e) => e.id));
  @override
  Future<void> deletePermanently(List<CloudItem> items) async {
    if (learnedPurge == null) {
      // Igual que el programa real: lo descubre solo la primera vez.
      autoLearned++;
      learnedPurge = const LearnedAction('XwAOJf', '[null,2,"__GI_KEYS__",3]');
      _onLearned?.call(learnedPurge!);
    }
    purged.addAll(items.map((e) => e.id));
  }
}

void main() {
  late Directory tmp;
  late FakeGoogle google;
  late FakeDrive drive;
  late AppController controller;
  late MemorySettings settings;
  String? nextPick;
  var fakeAutoStart = false;
  final opened = <String>[];

  Future<void> boot(WidgetTester tester, {Size size = const Size(1400, 1000)}) async {
    // flutter_test bloquea HTTP por defecto (responde 400); aquí usamos la red local real.
    HttpOverrides.global = null;
    fakeAutoStart = false;
    AppController.chromeAccountsOverride = () => const [];
    AppController.thumbnailMaker = null;
    AppController.backoffBase = Duration.zero;
    AppController.skipGlobalLearned = true;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('gi_ui');
      google = FakeGoogle();
      drive = FakeDrive();
      settings = MemorySettings();
      controller = AppController(
        settings: settings,
        google: google,
        drive: drive,
        enableDiscovery: false,
        preferredPort: 0,
        watchInterval: const Duration(minutes: 10),
        autoStartReader: () async => fakeAutoStart,
        autoStartWriter: (v) async {
          fakeAutoStart = v;
          return true;
        },
      );
      await controller.init();
    });
    await tester.pumpWidget(GaleriaInfiniteApp(
      controller: controller,
      pickFolder: () async => nextPick,
      openFolder: (path) async => opened.add(path),
    ));
    await tester.pump();
  }

  Future<void> shutdown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    var done = false;
    controller.dispose().whenComplete(() => done = true);
    for (var i = 0; i < 200 && !done; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(done, isTrue, reason: 'el programa debe cerrarse sin colgarse');
    await tester.runAsync(() async {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });
  }

  /// Avanza la interfaz ~1 s (hay animaciones infinitas a propósito, p. ej. "buscando celular").
  Future<void> pumpFor(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Espera (con E/S real) hasta que se cumpla la condición.
  Future<void> waitUntil(WidgetTester tester, bool Function() cond, {int maxCycles = 2500}) async {
    for (var i = 0; i < maxCycles && !cond(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 30));
    }
    await tester.pump(const Duration(milliseconds: 700));
  }

  /// Deja correr E/S real (disco, red) intercalada con frames de la interfaz.
  Future<void> settle(WidgetTester tester, [int ms = 300]) async {
    final steps = (ms / 40).ceil().clamp(4, 50);
    for (var i = 0; i < steps; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  testWidgets('pantalla inicial: QR, esperando sincronización y pasos', (tester) async {
    await boot(tester);
    expect(find.byKey(const Key('pairingQr')), findsOneWidget);
    expect(find.text('Esperando sincronización…'), findsOneWidget);
    expect(find.byKey(const Key('waitingSpinner')), findsOneWidget);
    expect(find.text('Aún no elegiste una carpeta'), findsOneWidget);
    expect(find.text('Sin conectar'), findsOneWidget);
    expect(find.byKey(const Key('btnStart')), findsOneWidget);
    // El QR contiene un emparejamiento válido
    final info = PairingInfo.tryDecode(controller.qrPayload);
    expect(info, isNotNull);
    expect(info!.token, controller.token);
    await shutdown(tester);
  });

  testWidgets('Empezar sin carpeta → aviso claro, no se cuelga', (tester) async {
    await boot(tester);
    await tester.tap(find.byKey(const Key('btnStart')));
    await settle(tester);
    expect(find.textContaining('elige la carpeta'), findsWidgets);
    await shutdown(tester);
  });

  testWidgets('Elegir carpeta / cancelar / carpeta inválida / abrir carpeta', (tester) async {
    await boot(tester);
    // Cancelar el selector: no cambia nada
    nextPick = null;
    await tester.tap(find.byKey(const Key('btnChooseFolder')));
    await settle(tester);
    expect(find.text('Aún no elegiste una carpeta'), findsOneWidget);
    // Carpeta inválida
    final blocker = File(p.join(tmp.path, 'soy_un_archivo'))..writeAsStringSync('x');
    nextPick = p.join(blocker.path, 'sub');
    await tester.tap(find.byKey(const Key('btnChooseFolder')));
    await settle(tester);
    expect(find.textContaining('No se puede escribir'), findsOneWidget);
    // Carpeta válida
    nextPick = p.join(tmp.path, 'Fotos');
    await tester.tap(find.byKey(const Key('btnChooseFolder')));
    await waitUntil(tester, () => find.text(nextPick!).evaluate().isNotEmpty, maxCycles: 300);
    expect(find.text(nextPick!), findsOneWidget);
    expect(find.text('Cambiar carpeta'), findsOneWidget);
    await tester.tap(find.byKey(const Key('btnOpenFolder')));
    await settle(tester);
    expect(opened.last, nextPick);
    expect(settings.data['destination'], nextPick);
    await shutdown(tester);
  });

  testWidgets('Conectar Google Fotos: abre navegador y detecta la sesión', (tester) async {
    await boot(tester);
    await tester.tap(find.byKey(const Key('btnConnectGoogle')));
    await settle(tester);
    expect(google.opened, 1);
    expect(find.textContaining('Inicia sesión con tu cuenta'), findsOneWidget);
    google.state = GoogleConnState.loggedIn;
    google.account = 'usuario@gmail.com';
    await tester.tap(find.byKey(const Key('btnConnectGoogle')));
    await settle(tester, 600);
    debugPrint('STATE=${controller.googleState} acct=${controller.googleAccount} err=${controller.googleError} opened=${google.opened}');
    expect(find.text('Conectado como usuario@gmail.com'), findsOneWidget);
    await shutdown(tester);
  });

  testWidgets('Usa la cuenta de Google de tu Chrome para entrar', (tester) async {
    await boot(tester);
    AppController.chromeAccountsOverride = () => const ['yo.mismo@gmail.com', 'otra@gmail.com'];
    // Abrir de nuevo para que lea la cuenta (se lee una vez por arranque).
    await shutdown(tester);
    await tester.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('gi_ui');
      google = FakeGoogle();
      controller = AppController(settings: MemorySettings(), google: google, enableDiscovery: false, preferredPort: 0, autoStartReader: () async => false, autoStartWriter: (v) async => true);
      await controller.init();
    });
    await tester.pumpWidget(GaleriaInfiniteApp(controller: controller, pickFolder: () async => null, openFolder: (_) async {}));
    await settle(tester);
    expect(find.text('Se usará la cuenta de tu Chrome: yo.mismo@gmail.com'), findsOneWidget);
    await tester.tap(find.byKey(const Key('btnConnectGoogle')));
    await settle(tester);
    expect(google.lastAccountHint, 'yo.mismo@gmail.com');
    AppController.chromeAccountsOverride = () => const [];
    AppController.thumbnailMaker = null;
    await shutdown(tester);
  });

  testWidgets('Emparejar desde el celular muestra check verde y el modelo', (tester) async {
    await boot(tester);
    await tester.runAsync(() async {
      final info = PairingInfo.tryDecode(controller.qrPayload)!;
      final client = SyncClient(PairingInfo(pcName: info.pcName, hosts: ['127.0.0.1'], port: info.port, token: info.token));
      await client.pair(const DeviceInfo(name: 'Celular de Ana', model: 'Galaxy S25', manufacturer: 'Samsung'));
      client.close();
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('greenCheck')), findsOneWidget);
    expect(find.text('¡Sincronizado!'), findsOneWidget);
    expect(find.textContaining('Galaxy S25'), findsOneWidget);
    await shutdown(tester);
  });

  testWidgets('Migración completa: descarga, verifica, borra y muestra 100%', (tester) async {
    await boot(tester);
    google.add(12);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'Destino'));
      await controller.connectGoogle();
    });
    await tester.pump();
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    expect(controller.progress.state, EngineState.finished);
    expect(google.trashed.length, 12);
    expect(find.text('¡Migración completa!'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    final saved = Directory(p.join(tmp.path, 'Destino', '2022', '08-Agosto')).listSync();
    expect(saved.length, 12);
    // Registro de actividad
    await tester.ensureVisible(find.byKey(const Key('logTile')));
    await tester.tap(find.byKey(const Key('logTile')));
    await pumpFor(tester);
    expect(find.textContaining('Guardado y verificado'), findsWidgets);
    await shutdown(tester);
  });

  testWidgets('Pausar y continuar', (tester) async {
    await boot(tester);
    google.add(30);
    google.downloadDelay = const Duration(milliseconds: 40);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'D2'));
      await controller.connectGoogle();
    });
    await tester.pump();
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => google.trashed.length >= 3);
    expect(find.byKey(const Key('btnPause')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('btnPause')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('btnPause')));
    await waitUntil(tester, () => !controller.isMigrating);
    expect(controller.progress.state, EngineState.paused);
    final partial = google.trashed.length;
    expect(partial, lessThan(30));
    expect(find.text('Continuar migración'), findsOneWidget);
    google.downloadDelay = Duration.zero;
    await tester.ensureVisible(find.byKey(const Key('btnStart')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    if (google.trashed.length != 30) debugPrint(controller.progress.log.join(' | '));
    expect(google.trashed.length, 30);
    await shutdown(tester);
  });

  testWidgets('Ajustes: borrado permanente con confirmación y aprendizaje', (tester) async {
    await boot(tester);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() => controller.connectGoogle());
    await tester.tap(find.byKey(const Key('btnSettings')));
    await pumpFor(tester);
    // Cancelar
    await tester.tap(find.byKey(const Key('optPermanent')));
    await pumpFor(tester);
    expect(find.byKey(const Key('confirmPermanentDialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('btnCancelPermanent')));
    await pumpFor(tester);
    expect(controller.deleteMode, DeleteMode.trash);
    // Confirmar
    await tester.tap(find.byKey(const Key('optPermanent')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const Key('btnConfirmPermanent')));
    await settle(tester);
    expect(controller.deleteMode, DeleteMode.permanent);
    expect(settings.data['deleteMode'], 'permanent');
    // Aprendizaje
    await tester.ensureVisible(find.byKey(const Key('btnLearn')));
    await tester.tap(find.byKey(const Key('btnLearn')));
    await settle(tester);
    expect(google.learning, isTrue);
    expect(find.byKey(const Key('btnStopLearn')), findsOneWidget);
    google.simulateUserTeaches();
    await settle(tester);
    expect(find.text('Borrado permanente listo'), findsOneWidget);
    expect(settings.data['learnedPurge'], isNotNull);
    // Olvidar
    await tester.ensureVisible(find.byKey(const Key('btnForgetLearn')));
    await tester.tap(find.byKey(const Key('btnForgetLearn')));
    await settle(tester);
    expect(controller.deleteMode, DeleteMode.trash, reason: 'sin aprendizaje vuelve a papelera');
    // Volver a papelera explícitamente
    await tester.ensureVisible(find.byKey(const Key('optTrash')));
    await tester.tap(find.byKey(const Key('optTrash')));
    await settle(tester);
    expect(controller.deleteMode, DeleteMode.trash);
    // Organización
    await tester.ensureVisible(find.byKey(const Key('optFlat')));
    await tester.tap(find.byKey(const Key('optFlat')));
    await settle(tester);
    expect(controller.folderLayout, FolderLayout.flat);
    await tester.ensureVisible(find.byKey(const Key('optYearMonth')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const Key('optYearMonth')));
    await settle(tester);
    expect(controller.folderLayout, FolderLayout.yearMonth);
    // Cerrar
    await tester.ensureVisible(find.byKey(const Key('btnCloseSettings')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const Key('btnCloseSettings')));
    await pumpFor(tester);
    expect(find.byKey(const Key('btnCloseSettings')), findsNothing);
    await shutdown(tester);
  });

  testWidgets('Google Drive: tras Google Fotos copia sus imágenes y videos solo, sin borrar nada de Drive', (tester) async {
    await boot(tester);
    google.add(3);
    drive.add(4);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'DR'));
      await controller.connectGoogle();
    });
    await tester.pump();
    expect(find.byKey(const Key('driveStatus')), findsOneWidget);
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    expect(google.trashed.length, 3);
    // La revisión automática arranca Drive cuando Google Fotos ya no está bajando.
    await tester.runAsync(() => controller.refreshGoogleForTest());
    await waitUntil(tester, () => controller.driveProgress.state == EngineState.finished);
    expect(controller.driveProgress.googleTotal, 4);
    expect(controller.ledger!.records.where((r) => r.id.startsWith('gd:') && r.status == ItemStatus.kept).length, 4);
    expect(drive.trashed, isEmpty, reason: 'de Drive nunca se borra nada');
    expect(find.textContaining('Al día: tus 4 fotos y videos de Drive'), findsOneWidget);
    expect(File(p.join(tmp.path, 'DR', '2019', '05-Mayo', 'DRIVE_d0.jpg')).existsSync(), isTrue);
    // No vuelve a revisar Drive enseguida.
    final listed = drive.listed;
    await tester.runAsync(() => controller.refreshGoogleForTest());
    await tester.pump();
    expect(drive.listed, listed);
    // Asistente de limpieza: liberar Drive (solo lo que tiene copia completa).
    final changed = controller.driveCopied.firstWhere((r) => r.name == 'DRIVE_d1.jpg');
    await tester.runAsync(() => File(changed.path!).writeAsBytes([1, 2, 3])); // copia dañada: no se toca
    expect(await tester.runAsync(() => controller.cleanDrive(permanent: false)), isNull);
    expect(drive.trashed.length, 3);
    expect(drive.trashed.contains('d1'), isFalse, reason: 'su copia en la laptop no está completa');
    expect(controller.driveCleanMessage, contains('1 no se tocaron'));
    expect(controller.driveInTrash.length, 3);
    expect(await tester.runAsync(() => controller.cleanDrive(permanent: true)), isNull);
    expect(drive.deleted, containsAll(drive.trashed), reason: 'lo de la papelera también se borra para siempre');
    expect(drive.deleted.contains('d1'), isFalse);
    expect(controller.driveDeletedCount, 3);
    expect(controller.driveCleanMessage, contains('borrados para siempre'));
    // La siguiente revisión de Drive no se asusta porque haya menos archivos.
    final eng = MigrationEngine(source: drive, ledger: controller.ledger!, layout: DestinationLayout(p.join(tmp.path, 'DR'), FolderLayout.yearMonth), deleteMode: DeleteMode.keep, idPrefix: 'gd:');
    await tester.runAsync(() => eng.start());
    expect(eng.snapshot.state, EngineState.finished, reason: eng.snapshot.message);
    await tester.runAsync(() => eng.dispose());
    // Se puede apagar.
    await tester.ensureVisible(find.byKey(const Key('switchDrive')));
    await tester.tap(find.byKey(const Key('switchDrive')));
    await tester.pump();
    expect(controller.includeDrive, isFalse);
    expect(settings.data['includeDrive'], 'false');
    await shutdown(tester);
  });

  testWidgets('Ver errores en Ajustes: informe completo para copiar, sin el correo entero', (tester) async {
    await boot(tester);
    google.add(4);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'ER'));
      await controller.connectGoogle();
    });
    await tester.pump();
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    final text = await tester.runAsync(() => controller.errorReport());
    expect(text, contains('Inf Gallery — informe de errores'));
    expect(text, contains('--- Google Fotos ---'));
    expect(text, contains('diagnostico.txt'));
    expect(text, contains('Google mostró menos que en el conteo anterior'));
    if (controller.googleAccount != null && controller.googleAccount!.contains('@')) {
      expect(text, isNot(contains(controller.googleAccount!)));
    }
    await tester.tap(find.byKey(const Key('btnSettings')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const Key('btnErrorReport')));
    await waitUntil(tester, () => find.byKey(const Key('reportText')).evaluate().isNotEmpty);
    await tester.tap(find.byKey(const Key('btnSaveReport')));
    await waitUntil(tester, () => find.byKey(const Key('reportNote')).evaluate().isNotEmpty);
    expect(File(p.join(tmp.path, 'ER', '.galeria-infinite', 'informe_errores.txt')).existsSync(), isTrue);
    await tester.tap(find.byKey(const Key('btnCloseReport')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const Key('btnCloseSettings')));
    await pumpFor(tester);
    await shutdown(tester);
  });

  testWidgets('Fotos que nunca bajan: se listan con su motivo y se pueden reintentar', (tester) async {
    await boot(tester);
    google.add(3);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'ST'));
      await controller.connectGoogle();
      await controller.ledger!.record(LedgerRecord(id: 'gp:roto', status: ItemStatus.failed, time: DateTime.now(), name: 'VID_roto.mp4', error: 'Google no entregó un enlace de descarga', attempts: 12));
    });
    controller.notifyForTest();
    await tester.pump();
    expect(find.text('No se pudieron bajar (1)'), findsOneWidget);
    expect(find.textContaining('VID_roto.mp4'), findsOneWidget);
    expect(find.textContaining('no entrega el archivo original'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('btnRetryStuck')));
    await tester.tap(find.byKey(const Key('btnRetryStuck')));
    await tester.pump();
    expect(controller.ledger!['gp:roto']!.attempts, 0);
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    await shutdown(tester);
  });

  testWidgets('Migración con borrado permanente usa lo aprendido', (tester) async {
    await boot(tester);
    google.add(5);
    google.state = GoogleConnState.loggedIn;
    google.simulateUserTeaches();
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'D3'));
      await controller.connectGoogle();
      await controller.setDeleteMode(DeleteMode.permanent);
    });
    await tester.pump();
    expect(find.text('Borrado permanente'), findsOneWidget);
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    expect(google.purged.length, 5);
    await shutdown(tester);
  });

  testWidgets('Permanente sin enseñar nada: lo hace solo y lo guarda para siempre', (tester) async {
    await boot(tester);
    google.add(4);
    google.state = GoogleConnState.loggedIn;
    final dest = p.join(tmp.path, 'D4');
    await tester.runAsync(() async {
      await controller.chooseDestination(dest);
      await controller.connectGoogle();
      await controller.setDeleteMode(DeleteMode.permanent);
    });
    await tester.pump();
    expect(controller.startProblem(), isNull);
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    expect(google.purged.length, 4);
    expect(google.autoLearned, 1, reason: 'se descubre una sola vez');
    expect(settings.data['learnedPurge'], isNotNull);
    // También queda en la carpeta de fotos (sobrevive a reinstalar).
    final f = File(p.join(dest, Ledger.folderName, 'borrado_permanente.json'));
    await tester.runAsync(() async {
      for (var i = 0; i < 50 && !f.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    expect(f.existsSync(), isTrue);
    await shutdown(tester);
  });

  testWidgets('Desvincular celular cambia el QR', (tester) async {
    await boot(tester);
    final before = controller.token;
    await tester.tap(find.byKey(const Key('btnSettings')));
    await pumpFor(tester);
    await tester.ensureVisible(find.byKey(const Key('btnUnpair')));
    await tester.tap(find.byKey(const Key('btnUnpair')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const Key('btnConfirmUnpair')));
    await settle(tester);
    expect(controller.token, isNot(before));
    expect(PairingInfo.tryDecode(controller.qrPayload)!.token, controller.token);
    await tester.tap(find.byKey(const Key('btnCloseSettings')));
    await pumpFor(tester);
    await shutdown(tester);
  });

  testWidgets('Ventana angosta: se reorganiza sin desbordes', (tester) async {
    await boot(tester, size: const Size(780, 680));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('pairingQr')), findsOneWidget);
    await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -1500));
    await tester.pump();
    expect(find.byKey(const Key('btnStart')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await shutdown(tester);
  });

  testWidgets('Recibir fotos del celular actualiza el contador', (tester) async {
    await boot(tester);
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'D5'));
      final info = PairingInfo.tryDecode(controller.qrPayload)!;
      final client = SyncClient(PairingInfo(pcName: info.pcName, hosts: ['127.0.0.1'], port: info.port, token: info.token));
      final f = File(p.join(tmp.path, 'x.jpg'))..writeAsBytesSync(jpeg(4000, 9));
      await client.upload(f, name: 'IMG_9.jpg', sha256: await SyncClient.sha256OfFile(f), taken: DateTime(2020, 2, 2));
      client.close();
    });
    await tester.pump();
    expect(find.textContaining('Del celular: 1 archivos'), findsOneWidget);
    await shutdown(tester);
  });

  testWidgets('Solo copiar: migra sin borrar nada de Google Fotos', (tester) async {
    await boot(tester);
    google.add(4);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'K'));
      await controller.connectGoogle();
    });
    await tester.tap(find.byKey(const Key('btnSettings')));
    await pumpFor(tester);
    await tester.ensureVisible(find.byKey(const Key('optKeep')));
    await tester.tap(find.byKey(const Key('optKeep')));
    await settle(tester);
    expect(controller.deleteMode, DeleteMode.keep);
    expect(settings.data['deleteMode'], 'keep');
    await tester.tap(find.byKey(const Key('btnCloseSettings')));
    await pumpFor(tester);
    expect(find.text('Solo copiar'), findsOneWidget);
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    expect(google.trashed, isEmpty);
    expect(Directory(p.join(tmp.path, 'K', '2022', '08-Agosto')).listSync().length, 4);
    await shutdown(tester);
  });

  testWidgets('Vigilancia: interruptor, "Revisar ahora" trae solo lo nuevo', (tester) async {
    await boot(tester);
    google.add(3);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'W'));
      await controller.connectGoogle();
      await controller.setDeleteMode(DeleteMode.keep);
    });
    await tester.pump();
    expect(find.byKey(const Key('switchWatch')), findsOneWidget);
    expect(controller.autoWatch, isTrue);
    // Primero la migración completa
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    // Llegan 2 fotos nuevas y se pulsa "Revisar ahora"
    google.add(2);
    await tester.ensureVisible(find.byKey(const Key('btnCheckNow')));
    await tester.tap(find.byKey(const Key('btnCheckNow')));
    await waitUntil(tester, () => !controller.isMigrating && controller.lastWatch != null && Directory(p.join(tmp.path, 'W', '2022', '08-Agosto')).listSync().length == 5);
    expect(Directory(p.join(tmp.path, 'W', '2022', '08-Agosto')).listSync().length, 5);
    expect(google.recentCalls, greaterThanOrEqualTo(1));
    expect(find.textContaining('Última revisión'), findsOneWidget);
    // Apagar la vigilancia
    await tester.tap(find.byKey(const Key('switchWatch')));
    await settle(tester);
    expect(controller.autoWatch, isFalse);
    expect(settings.data['autoWatch'], 'false');
    expect(find.textContaining('Desactivado'), findsOneWidget);
    await shutdown(tester);
  });

  testWidgets('Ajustes: iniciar con Windows', (tester) async {
    await boot(tester);
    await tester.tap(find.byKey(const Key('btnSettings')));
    await pumpFor(tester);
    await tester.ensureVisible(find.byKey(const Key('switchAutoStart')));
    await tester.tap(find.byKey(const Key('switchAutoStart')));
    await settle(tester);
    expect(fakeAutoStart, isTrue);
    expect(controller.autoStart, isTrue);
    await tester.tap(find.byKey(const Key('switchAutoStart')));
    await settle(tester);
    expect(fakeAutoStart, isFalse);
    await tester.tap(find.byKey(const Key('btnCloseSettings')));
    await pumpFor(tester);
    await shutdown(tester);
  });

  testWidgets('El celular puede ver la biblioteca de la laptop', (tester) async {
    await boot(tester);
    google.add(3);
    google.state = GoogleConnState.loggedIn;
    late Map<String, Object?> lib;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'L'));
      await controller.connectGoogle();
      await controller.setDeleteMode(DeleteMode.keep);
    });
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    await tester.runAsync(() async {
      final info = PairingInfo.tryDecode(controller.qrPayload)!;
      final client = SyncClient(PairingInfo(pcName: 'x', hosts: ['127.0.0.1'], port: info.port, token: info.token));
      lib = await client.library();
      client.close();
    });
    expect(lib['total'], 3);
    await shutdown(tester);
  });

  testWidgets('Firewall: aviso y botón "Permitir conexión del celular"', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    var fixed = false;
    await tester.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('gi_fw');
      google = FakeGoogle();
      settings = MemorySettings();
      controller = AppController(
        settings: settings,
        google: google,
        enableDiscovery: false,
        preferredPort: 0,
        firewallChecker: () async => fixed,
        firewallFixer: () async {
          fixed = true;
          return true;
        },
      );
      await controller.init();
    });
    await tester.pumpWidget(GaleriaInfiniteApp(controller: controller, pickFolder: () async => null, openFolder: (_) async {}));
    await tester.pump();
    expect(find.byKey(const Key('firewallBanner')), findsOneWidget);
    await tester.tap(find.byKey(const Key('btnFixFirewall')));
    await settle(tester);
    expect(fixed, isTrue);
    expect(find.byKey(const Key('firewallBanner')), findsNothing);
    await shutdown(tester);
  });

  testWidgets('La ventana de Google se oculta sola al iniciar sesión', (tester) async {
    await boot(tester);
    await tester.tap(find.byKey(const Key('btnConnectGoogle')));
    await settle(tester);
    expect(google.minimized, 0, reason: 'mientras no inicia sesión la ventana queda visible');
    google.state = GoogleConnState.loggedIn;
    google.account = 'ana@gmail.com';
    await tester.runAsync(() => controller.refreshGoogleForTest());
    await settle(tester);
    expect(google.minimized, 1);
    expect(find.text('Ver ventana de Google'), findsOneWidget);
    await shutdown(tester);
  });

  testWidgets('Asistente de limpieza: analiza, confirma y borra lo que ya está en la laptop', (tester) async {
    await boot(tester);
    google.add(6);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'L'));
      await controller.connectGoogle();
      await controller.setDeleteMode(DeleteMode.keep);
    });
    await tester.pump();
    // Primero se copia todo sin borrar (Solo copiar).
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    expect(google.trashed, isEmpty);
    // Una foto extra que llegó a la laptop por otro camino (mismo nombre y tamaño).
    google.add(1);
    await tester.runAsync(() async {
      final f = File(p.join(tmp.path, 'L', 'del_celular', 'f6.jpg'));
      await f.create(recursive: true);
      await f.writeAsBytes(google.files['f6']!);
    });

    await tester.ensureVisible(find.byKey(const Key('btnOpenCleanup')));
    await tester.tap(find.byKey(const Key('btnOpenCleanup')));
    await pumpFor(tester);
    expect(find.text('Asistente de limpieza'), findsWidgets);
    // El asistente ofrece papelera y permanente él mismo (no depende de Ajustes).

    await tester.tap(find.byKey(const Key('btnCleanupScan')));
    await waitUntil(tester, () => controller.cleanupProgress.state == CleanupState.ready);
    expect(controller.cleanupProgress.matched, 7);
    expect(google.trashed, isEmpty, reason: 'analizar nunca borra');
    expect(find.byKey(const Key('btnCleanupClean')), findsOneWidget);
    expect(find.byKey(const Key('btnCleanupPermanent')), findsOneWidget);
    expect(find.byKey(const Key('cleanupSafeLine')), findsOneWidget);

    // Cancelar no borra nada.
    await tester.tap(find.byKey(const Key('btnCleanupClean')));
    await pumpFor(tester);
    expect(find.byKey(const Key('confirmCleanup')), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await pumpFor(tester);
    expect(google.trashed, isEmpty);

    await tester.tap(find.byKey(const Key('btnCleanupClean')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const Key('btnConfirmCleanup')));
    await waitUntil(tester, () => controller.cleanupProgress.state == CleanupState.done);
    expect(google.trashed.length, 7);
    expect(controller.cleanupProgress.deleted, 7);
    // Las copias de la laptop siguen intactas.
    expect(File(p.join(tmp.path, 'L', 'del_celular', 'f6.jpg')).existsSync(), isTrue);
    await tester.tap(find.byKey(const Key('btnCleanupBack')));
    await pumpFor(tester);
    await shutdown(tester);
  });

  testWidgets('Asistente de limpieza sin carpeta o sin Google explica qué falta', (tester) async {
    await boot(tester);
    await tester.ensureVisible(find.byKey(const Key('btnOpenCleanup')));
    await tester.tap(find.byKey(const Key('btnOpenCleanup')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const Key('btnCleanupScan')));
    await settle(tester);
    expect(find.textContaining('Primero elige la carpeta'), findsOneWidget);
    await tester.runAsync(() => controller.chooseDestination(p.join(tmp.path, 'M')));
    await tester.tap(find.byKey(const Key('btnCleanupScan')));
    await settle(tester);
    expect(find.textContaining('inicia sesión con Google'), findsWidgets);
    await shutdown(tester);
  });

  testWidgets('Asistente: si ninguna está en la laptop, ofrece "Continuar la migración" y la inicia', (tester) async {
    await boot(tester);
    google.add(12);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'V'));
      await controller.setDeleteMode(DeleteMode.trash);
    });
    await tester.tap(find.byKey(const Key('btnConnectGoogle')));
    await settle(tester);
    await tester.ensureVisible(find.byKey(const Key('btnOpenCleanup')));
    await tester.tap(find.byKey(const Key('btnOpenCleanup')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const Key('btnCleanupScan')));
    await waitUntil(tester, () => controller.cleanupProgress.state == CleanupState.ready);
    await pumpFor(tester);
    expect(controller.cleanupProgress.matched, 0);
    expect(find.textContaining('0 ya están en tu laptop'), findsOneWidget);
    expect(find.byKey(const Key('btnCleanupClean')), findsNothing);
    await tester.tap(find.byKey(const Key('btnCleanupMigrate')));
    await waitUntil(tester, () => controller.progress.migrated >= 12);
    expect(controller.progress.migrated, 12);
    await shutdown(tester);
  });

  testWidgets('Ajustes: botón "Máx" de descargas a la vez (se guarda y llega al motor)', (tester) async {
    await boot(tester);
    await tester.tap(find.byKey(const Key('btnSettings')));
    await pumpFor(tester);
    final max = find.byKey(const Key('concurrency_0'));
    await tester.ensureVisible(max);
    expect(find.text('Máx'), findsOneWidget);
    await tester.tap(max);
    await settle(tester);
    expect(controller.concurrency, MigrationEngine.maxConcurrency);
    expect(settings.data['concurrency'], '0');
    await shutdown(tester);
  });

  testWidgets('Asistente con parte ya migrada: cuenta las que faltan y "Continuar" baja el resto con avance real', (tester) async {
    await boot(tester);
    google.add(12);
    google.downloadDelay = const Duration(milliseconds: 20);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'W'));
      await controller.setDeleteMode(DeleteMode.keep);
      await controller.setConcurrency(1);
    });
    await tester.tap(find.byKey(const Key('btnConnectGoogle')));
    await settle(tester);
    await tester.ensureVisible(find.byKey(const Key('btnStart')));
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.migrated >= 4, maxCycles: 600);
    await tester.runAsync(() => controller.pauseMigration());
    await waitUntil(tester, () => controller.progress.state == EngineState.paused);
    final before = controller.progress.migrated;
    expect(before, lessThan(12));
    await tester.ensureVisible(find.byKey(const Key('btnOpenCleanup')));
    await tester.tap(find.byKey(const Key('btnOpenCleanup')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const Key('btnCleanupScan')));
    await waitUntil(tester, () => controller.cleanupProgress.state == CleanupState.ready);
    await pumpFor(tester);
    expect(controller.cleanupProgress.scanned, 12);
    expect(controller.cleanupProgress.matched, before);
    expect(controller.cleanupProgress.missing, 12 - before);
    expect(find.textContaining('faltan ${12 - before} por bajar'), findsOneWidget);
    expect(find.text('Continuar la migración (faltan ${12 - before})'), findsOneWidget);
    google.downloadDelay = Duration.zero;
    await tester.tap(find.byKey(const Key('btnCleanupMigrate')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    await pumpFor(tester);
    expect(controller.progress.migrated, 12);
    expect(controller.progress.googleTotal, 12);
    expect(controller.progress.remaining, 0);
    await shutdown(tester);
  });

  testWidgets('Si quedan fotos sin bajar: NO dice "completa" ni 100 %, y se queda para reintentar', (tester) async {
    await boot(tester);
    google.add(10);
    google.state = GoogleConnState.loggedIn;
    google.failing.addAll(['f2', 'f7']);
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'Q'));
      await controller.setDeleteMode(DeleteMode.trash);
    });
    await tester.tap(find.byKey(const Key('btnConnectGoogle')));
    await settle(tester);
    await tester.ensureVisible(find.byKey(const Key('btnStart')));
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished);
    await pumpFor(tester);
    expect(controller.progress.remaining, 2);
    expect(find.text('¡Migración completa!'), findsNothing);
    expect(find.textContaining('Quedan 2 foto(s) por bajar'), findsOneWidget);
    expect(find.text('100%'), findsNothing);
    expect(settings.data['resumeMigration'], '1', reason: 'se reintentará sola');
    // Ya sin el límite de Google, "Continuar migración" termina el resto.
    google.failing.clear();
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished && controller.progress.remaining == 0);
    await pumpFor(tester);
    expect(find.text('¡Migración completa!'), findsOneWidget);
    expect(settings.data['resumeMigration'], isNull);
    await shutdown(tester);
  });

  testWidgets('Cerrar el programa a mitad: al volver a abrirlo retoma solo, sin repetir fotos', (tester) async {
    await boot(tester);
    google.add(40);
    google.downloadDelay = const Duration(milliseconds: 30);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'R'));
      await controller.connectGoogle();
      await controller.setConcurrency(5);
    });
    expect(settings.data['concurrency'], '5');
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => google.trashed.length >= 8, maxCycles: 600);
    expect(controller.willResume, isTrue);
    // Se activó "Iniciar con Windows" para poder seguir tras reiniciar la laptop.
    expect(fakeAutoStart, isTrue);
    // "Se apaga la laptop": el programa se cierra sin que el usuario pause.
    await tester.pumpWidget(const SizedBox());
    var closed = false;
    controller.dispose().whenComplete(() => closed = true);
    for (var i = 0; i < 300 && !closed; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    final doneBefore = google.trashed.length;
    expect(doneBefore, lessThan(40));
    final downloadsBefore = google.files.length; // referencia
    expect(downloadsBefore, 40);

    // Se vuelve a abrir (mismos ajustes guardados).
    await tester.runAsync(() async {
      controller = AppController(
        settings: settings,
        google: google,
        enableDiscovery: false,
        preferredPort: 0,
        autoStartReader: () async => fakeAutoStart,
        autoStartWriter: (v) async {
          fakeAutoStart = v;
          return true;
        },
      );
      await controller.init();
    });
    await tester.pumpWidget(GaleriaInfiniteApp(controller: controller, pickFolder: () async => null, openFolder: (_) async {}));
    await waitUntil(tester, () => controller.progress.state == EngineState.finished && google.trashed.length == 40, maxCycles: 1500);
    expect(google.trashed.length, 40);
    final saved = Directory(p.join(tmp.path, 'R', '2022', '08-Agosto')).listSync();
    expect(saved.length, 40, reason: 'cada foto una sola vez');
    expect(controller.willResume, isFalse, reason: 'terminó: ya no hay nada que retomar');
    await shutdown(tester);
  });

  testWidgets('Pausar a propósito: al reabrir NO retoma sola', (tester) async {
    await boot(tester);
    google.add(30);
    google.downloadDelay = const Duration(milliseconds: 40);
    google.state = GoogleConnState.loggedIn;
    await tester.runAsync(() async {
      await controller.chooseDestination(p.join(tmp.path, 'P'));
      await controller.connectGoogle();
    });
    await tester.tap(find.byKey(const Key('btnStart')));
    await waitUntil(tester, () => google.trashed.isNotEmpty, maxCycles: 600);
    await tester.runAsync(() => controller.pauseMigration());
    await waitUntil(tester, () => controller.progress.state == EngineState.paused, maxCycles: 600);
    expect(controller.willResume, isFalse);
    await shutdown(tester);
  });
}
