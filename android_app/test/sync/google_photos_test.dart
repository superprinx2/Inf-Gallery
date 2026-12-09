import 'dart:io';

import 'package:aves/sync/google_phone_library.dart';
import 'package:aves/sync/google_photos_page.dart';
import 'package:aves/sync/pc_photos_page.dart' show PcPhotoCache;
import 'package:aves/sync/source_switcher.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:aves/sync/sync_page.dart';
import 'package:aves/sync/unified_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gi_core/gi_core.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sync_page_test.dart' show FakePc;

void main() {
  late Directory dir;
  late FakePc pc;
  late SyncServer server;
  late int port;

  Future<void> waitUntil(WidgetTester t, bool Function() cond, {int max = 300}) async {
    for (var i = 0; i < max && !cond(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 30));
    }
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> boot(WidgetTester t, Widget Function() page) async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 2.5;
    addTearDown(t.view.resetPhysicalSize);
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('gi_gp');
      pc = FakePc()..destination = DestinationLayout(dir.path, FolderLayout.yearMonth);
      pc.ledger = await Ledger.open(dir.path);
      final thumb = img.encodeJpg(img.Image(width: 30, height: 30));
      pc.cloudPages[null] = {
        'items': [
          {'id': 'g1', 'taken': DateTime(2021, 5, 1).millisecondsSinceEpoch, 'video': false, 'done': true},
          {'id': 'g2', 'taken': DateTime(2021, 5, 2).millisecondsSinceEpoch, 'video': true, 'done': false},
          {'id': 'g3', 'taken': DateTime(2020, 1, 3).millisecondsSinceEpoch, 'video': false, 'done': false},
        ],
        'next': 'p2',
        'state': 'loggedIn',
      };
      pc.cloudPages['p2'] = {
        'items': [
          {'id': 'g4', 'taken': DateTime(2019, 7, 7).millisecondsSinceEpoch, 'video': false, 'done': false},
        ],
        'next': null,
        'state': 'loggedIn',
      };
      for (final id in ['g1', 'g2', 'g3', 'g4']) {
        pc.cloudThumbs[id] = thumb;
      }
      server = SyncServer(pc);
      port = await server.start(port: 0, discovery: false);
      await SyncController.instance.forget();
      SyncController.instance.pairing = PairingInfo(pcName: pc.pcName, hosts: ['127.0.0.1'], port: port, token: pc.token);
    });
    await t.pumpWidget(MaterialApp(home: page()));
  }

  Future<void> shutdown(WidgetTester t) async {
    var done = false;
    SyncController.instance.forget().whenComplete(() => done = true);
    await waitUntil(t, () => done);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async {
      await server.stop();
      await pc.ledger?.close();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
  }

  testWidgets('Mis fotos de Google: lista por mes, ✓ en migradas, cargar más', (t) async {
    await boot(t, () => GiGooglePhotosPage(controller: SyncController.instance));
    await waitUntil(t, () => find.byKey(const Key('gTile_g1')).evaluate().isNotEmpty);
    expect(find.text('Mayo 2021'), findsOneWidget);
    expect(find.text('Enero 2020'), findsOneWidget);
    expect(find.byKey(const Key('gDone_g1')), findsOneWidget);
    expect(find.byKey(const Key('gDone_g2')), findsNothing);
    expect(find.textContaining('3 cargadas · 1 ya en la laptop'), findsOneWidget);
    await waitUntil(t, () => find.byType(Image).evaluate().length >= 3);
    await t.scrollUntilVisible(find.byKey(const Key('btnGMore')), 200, scrollable: find.byType(Scrollable).last);
    await t.tap(find.byKey(const Key('btnGMore')));
    await waitUntil(t, () => find.byKey(const Key('gTile_g4')).evaluate().isNotEmpty);
    expect(find.text('Julio 2019'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('seleccionar, quitar, migrar seleccionadas y migrar todo', (t) async {
    await boot(t, () => GiGooglePhotosPage(controller: SyncController.instance));
    await waitUntil(t, () => find.byKey(const Key('gTile_g2')).evaluate().isNotEmpty);
    // La ya migrada no se puede seleccionar
    await t.tap(find.byKey(const Key('gTile_g1')));
    await t.pump();
    expect(find.byKey(const Key('btnGMigrateSelected')), findsNothing);
    await t.tap(find.byKey(const Key('gTile_g2')));
    await t.tap(find.byKey(const Key('gTile_g3')));
    await t.pump();
    expect(find.text('Migrar seleccionadas (2)'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnGClear')));
    await t.pump();
    expect(find.byKey(const Key('btnGMigrateSelected')), findsNothing);
    await t.tap(find.byKey(const Key('btnGSelectAll')));
    await t.pump();
    expect(find.text('Migrar seleccionadas (2)'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnGMigrateSelected')));
    await waitUntil(t, () => pc.migratedIds.isNotEmpty);
    expect(pc.migratedIds, ['g2', 'g3']);
    // Migrar todo (confirma) → la laptop recibe la orden
    await t.runAsync(() => SyncController.instance.start());
    await waitUntil(t, () => SyncController.instance.pcStatus.isNotEmpty);
    await t.tap(find.byKey(const Key('btnGMigrateAll')));
    await waitUntil(t, () => find.byKey(const Key('confirmMigrateAll')).evaluate().isNotEmpty);
    await t.tap(find.byKey(const Key('btnConfirmMigrateAll')));
    await waitUntil(t, () => pc.starts > 0);
    expect(pc.starts, 1);
    await shutdown(t);
  });

  testWidgets('la laptop sin sesión de Google: muestra el motivo', (t) async {
    await boot(t, () => GiGooglePhotosPage(controller: SyncController.instance));
    await t.runAsync(() async {
      pc.cloudPages[null] = {'items': [], 'next': null, 'state': 'disconnected', 'error': 'Primero conecta Google Fotos en la laptop e inicia sesión.'};
    });
    await t.tap(find.byKey(const Key('btnGReload')));
    await waitUntil(t, () => find.byKey(const Key('gError')).evaluate().isNotEmpty);
    expect(find.textContaining('conecta Google Fotos en la laptop'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('código viejo: deja de "cargar" y pide escanear de nuevo', (t) async {
    await boot(t, () => GiSyncPage(controller: SyncController.instance, scanOverride: (_) async => null));
    // El celular tiene un código que la laptop ya no reconoce
    await t.runAsync(() async {
      SyncController.instance.pairing = PairingInfo(pcName: pc.pcName, hosts: ['127.0.0.1'], port: port, token: 'codigo-viejo-1234567890abc');
      await SyncController.instance.forget().then((_) {});
      SyncController.instance.pairing = PairingInfo(pcName: pc.pcName, hosts: ['127.0.0.1'], port: port, token: 'codigo-viejo-1234567890abc');
      await SyncController.instance.start();
    });
    await waitUntil(t, () => SyncController.instance.state == LinkState.needsRescan, max: 600);
    expect(SyncController.instance.state, LinkState.needsRescan);
    expect(find.text('El código de la laptop cambió'), findsOneWidget);
    expect(find.byKey(const Key('btnRescanBig')), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('sin laptop vinculada: explica que el Gmail se conecta en la laptop y ofrece vincular', (t) async {
    await boot(t, () => GiGooglePhotosPage(controller: SyncController.instance));
    await t.pumpWidget(const SizedBox());
    // Dejar terminar la búsqueda de la laptop que inició la primera pantalla.
    for (var i = 0; i < 12; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await t.pump(const Duration(seconds: 1));
    }
    await t.runAsync(() => SyncController.instance.forget());
    await t.pumpWidget(MaterialApp(home: GiGooglePhotosPage(controller: SyncController.instance)));
    await waitUntil(t, () => find.byKey(const Key('gNotPaired')).evaluate().isNotEmpty);
    expect(find.text('Ver tus fotos de Google'), findsOneWidget);
    expect(find.textContaining('Gmail se conecta en el programa'), findsOneWidget);
    expect(find.byKey(const Key('btnGOpenWeb')), findsOneWidget);
    expect(find.byKey(const Key('btnGMigrateAll')), findsNothing, reason: 'sin laptop no hay acciones de migración');
    await t.tap(find.byKey(const Key('btnGPair')));
    await waitUntil(t, () => find.text('Sincronizar con PC').evaluate().isNotEmpty);
    expect(find.text('Conecta con tu laptop'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('filtro Celular / Google Fotos / Mi PC', (t) async {
    await boot(t, () => const Scaffold(body: Center(child: GiSourceSwitcher())));
    expect(find.text('Celular'), findsOneWidget);
    expect(find.text('Google Fotos'), findsOneWidget);
    expect(find.text('Mi PC'), findsOneWidget);
    await t.tap(find.byKey(const Key('source_google')));
    await waitUntil(t, () => find.text('Mis fotos de Google').evaluate().isNotEmpty);
    expect(find.text('Mis fotos de Google'), findsOneWidget);
    await t.pageBack();
    await waitUntil(t, () => find.byKey(const Key('giSourceSwitcher')).evaluate().isNotEmpty);
    await t.tap(find.byKey(const Key('source_pc')));
    await waitUntil(t, () => find.text('Fotos en mi PC').evaluate().isNotEmpty);
    expect(find.text('Fotos en mi PC'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('Celular + Laptop + Google Fotos: todo junto, por mes, con su origen', (t) async {
    await boot(t, () => const SizedBox());
    await t.runAsync(() async {
      final f = File('${dir.path}/2021/05/laptop.jpg');
      await f.create(recursive: true);
      await f.writeAsBytes(img.encodeJpg(img.Image(width: 20, height: 20)));
      await f.setLastModified(DateTime(2021, 5, 20));
      pc.library = LibraryIndex(dir.path, maxAge: Duration.zero);
      final cache = await Directory.systemTemp.createTemp('gi_uc');
      PcPhotoCache.instance.baseDirProvider = () async => cache;
      GooglePhoneLibrary.instance
        ..reset()
        ..baseDirProvider = () async => Directory('${cache.path}/gfotos');
    });
    await t.pumpWidget(MaterialApp(
      home: GiUnifiedPage(
        sources: const {GiSource.phone, GiSource.pc, GiSource.google},
        controller: SyncController.instance,
        phoneItems: () => [
          GiPhoneItem(path: null, name: 'cel.jpg', date: DateTime(2021, 5, 15), isVideo: false),
          GiPhoneItem(path: null, name: 'viejo.mp4', date: DateTime(2018, 2, 1), isVideo: true),
        ],
      ),
    ));
    await waitUntil(t, () => find.byKey(const Key('uniTile_gp:g1')).evaluate().isNotEmpty && find.byKey(const Key('uniTile_ph:cel.jpg')).evaluate().isNotEmpty && find.textContaining('Laptop · 1').evaluate().isNotEmpty);
    expect(find.text('Todas mis fotos'), findsOneWidget);
    expect(find.text('Mayo 2021'), findsOneWidget); // celular, laptop y Google juntos
    expect(find.textContaining('Celular · 2'), findsOneWidget);
    expect(find.textContaining('Google Fotos · 3'), findsOneWidget);
    // Filtrar solo Google Fotos
    await t.ensureVisible(find.byKey(const Key('uni_google')));
    await t.pump();
    await t.tap(find.byKey(const Key('uni_google')));
    await t.pump();
    expect(find.byKey(const Key('uniTile_ph:cel.jpg')), findsNothing);
    expect(find.byKey(const Key('uniTile_gp:g1')), findsOneWidget);
    await t.ensureVisible(find.byKey(const Key('uniAll')));
    await t.pump();
    await t.tap(find.byKey(const Key('uniAll')));
    await t.pump();
    expect(find.byKey(const Key('uniTile_ph:cel.jpg')), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('sin laptop: el celular se ve igual y Google ofrece entrar con la cuenta del celular', (t) async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    final g = await t.runAsync(() async {
      await SyncController.instance.forget();
      final d = await Directory.systemTemp.createTemp('gi_gl');
      GooglePhoneLibrary.instance
        ..reset()
        ..baseDirProvider = () async => d;
      return d;
    });
    await t.pumpWidget(MaterialApp(
      home: GiUnifiedPage(
        sources: const {GiSource.phone, GiSource.google},
        controller: SyncController.instance,
        phoneItems: () => [GiPhoneItem(path: null, name: 'a.jpg', date: DateTime(2022, 3, 3), isVideo: false)],
      ),
    ));
    await waitUntil(t, () => find.byKey(const Key('uniGoogleSignIn')).evaluate().isNotEmpty);
    expect(find.byKey(const Key('uniTile_ph:a.jpg')), findsOneWidget);
    expect(find.text('Marzo 2022'), findsOneWidget);
    expect(find.byKey(const Key('btnUniGoogleSignIn')), findsOneWidget);
    expect(find.byKey(const Key('uniCloudError')), findsNothing, reason: 'ya no exige la laptop');
    // Con fotos ya traídas desde el celular, se ven junto a las del celular
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async {
      final f = File('${g!.path}/index.json');
      await f.writeAsString('[{"id":"m9","name":"nube.jpg","created":${DateTime(2022, 3, 9).millisecondsSinceEpoch},"video":false}]');
      GooglePhoneLibrary.instance.reset();
      GooglePhoneLibrary.instance.baseDirProvider = () async => g;
    });
    await t.pumpWidget(MaterialApp(
      home: GiUnifiedPage(
        sources: const {GiSource.phone, GiSource.google},
        controller: SyncController.instance,
        phoneItems: () => [GiPhoneItem(path: null, name: 'a.jpg', date: DateTime(2022, 3, 3), isVideo: false)],
      ),
    ));
    await waitUntil(t, () => find.byKey(const Key('uniTile_gm:m9')).evaluate().isNotEmpty);
    expect(find.byKey(const Key('uniGoogleSignIn')), findsNothing);
    expect(find.text('Marzo 2022'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
