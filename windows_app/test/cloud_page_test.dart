import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:galeria_infinite_pc/google/google_photos_source.dart';
import 'package:galeria_infinite_pc/main.dart';
import 'package:galeria_infinite_pc/services/app_controller.dart';
import 'package:gi_core/gi_core.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'app_test.dart' show FakeGoogle;

void main() {
  late Directory tmp;
  late FakeGoogle google;
  late AppController controller;

  Future<void> boot(WidgetTester t, {bool loggedIn = true, int photos = 8}) async {
    HttpOverrides.global = null;
    t.view.physicalSize = const Size(1500, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    await t.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('gi_cloud');
      google = FakeGoogle()..pageSize = 5;
      google.add(photos);
      final thumb = img.encodeJpg(img.Image(width: 40, height: 40));
      for (final id in google.order) {
        google.thumbs[id] = thumb;
      }
      google.state = loggedIn ? GoogleConnState.loggedIn : GoogleConnState.disconnected;
      controller = AppController(settings: MemorySettings(), google: google, enableDiscovery: false, preferredPort: 0);
      await controller.init();
      await controller.chooseDestination(tmp.path);
      await controller.setDeleteMode(DeleteMode.keep);
      if (loggedIn) await controller.connectGoogle();
    });
    await t.pumpWidget(GaleriaInfiniteApp(controller: controller, pickFolder: () async => null, openFolder: (_) async {}));
    await t.pump();
  }

  Future<void> settle(WidgetTester t, [int cycles = 40]) async {
    for (var i = 0; i < cycles; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 40));
    }
  }

  Future<void> waitUntil(WidgetTester t, bool Function() c, {int max = 600}) async {
    for (var i = 0; i < max && !c(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 30));
    }
    await t.pump(const Duration(milliseconds: 500));
  }

  Future<void> shutdown(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    var done = false;
    controller.dispose().whenComplete(() => done = true);
    for (var i = 0; i < 200 && !done; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 50));
    }
    await t.runAsync(() async {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });
  }

  testWidgets('abre "Mis fotos de Google", carga por páginas y muestra miniaturas', (t) async {
    await boot(t);
    await t.tap(find.byKey(const Key('btnOpenCloud')));
    await settle(t);
    expect(find.text('Mis fotos de Google'), findsOneWidget);
    expect(find.byKey(const Key('cloudTile_f0')), findsOneWidget);
    expect(find.textContaining('5 cargadas'), findsOneWidget);
    expect(find.byType(Image), findsWidgets);
    await t.tap(find.byKey(const Key('btnCloudMore')));
    await settle(t);
    expect(find.textContaining('8 cargadas'), findsOneWidget);
    expect(find.text('Fin de tu biblioteca'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('seleccionar y "Migrar seleccionadas": solo esas, y luego aparecen con ✓', (t) async {
    await boot(t);
    await t.tap(find.byKey(const Key('btnOpenCloud')));
    await settle(t);
    await t.tap(find.byKey(const Key('cloudTile_f1')));
    await t.tap(find.byKey(const Key('cloudTile_f3')));
    await t.pump();
    expect(find.text('Migrar seleccionadas (2)'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnMigrateSelected')));
    await waitUntil(t, () => controller.progress.state == EngineState.finished);
    final saved = Directory(p.join(tmp.path, '2022', '08-Agosto')).listSync().map((e) => p.basename(e.path)).toSet();
    expect(saved, {'f1.jpg', 'f3.jpg'});
    expect(find.textContaining('2 foto(s) seleccionada(s)'), findsOneWidget);
    // recargar: ahora tienen ✓
    await t.tap(find.byKey(const Key('btnCloudReload')));
    await settle(t);
    expect(find.byKey(const Key('cloudDone_f1')), findsOneWidget);
    expect(find.byKey(const Key('cloudDone_f3')), findsOneWidget);
    expect(find.byKey(const Key('cloudDone_f0')), findsNothing);
    await shutdown(t);
  });

  testWidgets('"Seleccionar todo lo cargado", "Quitar selección" y "Migrar todo"', (t) async {
    await boot(t, photos: 4);
    await t.tap(find.byKey(const Key('btnOpenCloud')));
    await settle(t);
    await t.tap(find.byKey(const Key('btnCloudSelectAll')));
    await t.pump();
    expect(find.text('Migrar seleccionadas (4)'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnCloudClearSel')));
    await t.pump();
    expect(find.byKey(const Key('btnCloudMigrateAll')), findsOneWidget);
    await t.tap(find.byKey(const Key('btnCloudMigrateAll')));
    await waitUntil(t, () => controller.progress.state == EngineState.finished);
    expect(Directory(p.join(tmp.path, '2022', '08-Agosto')).listSync().length, 4);
    await shutdown(t);
  });

  testWidgets('sin sesión de Google: pide conectar', (t) async {
    await boot(t, loggedIn: false);
    await t.tap(find.byKey(const Key('btnOpenCloud')));
    await settle(t);
    expect(find.byKey(const Key('cloudNeedsLogin')), findsOneWidget);
    google.state = GoogleConnState.loggedIn;
    await t.tap(find.byKey(const Key('btnCloudConnect')));
    await settle(t);
    expect(find.byKey(const Key('cloudTile_f0')), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('celular con código viejo: la laptop muestra el aviso', (t) async {
    await boot(t);
    await t.runAsync(() async {
      final info = PairingInfo.tryDecode(controller.qrPayload)!;
      final c = SyncClient(PairingInfo(pcName: 'x', hosts: ['127.0.0.1'], port: info.port, token: 'codigo-viejo-${Random().nextInt(99999)}-abcdefgh'));
      try {
        await c.status();
      } catch (_) {}
      c.close();
    });
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('oldCodeBanner')), findsOneWidget);
    expect(Uint8List(0), isEmpty);
    await shutdown(t);
  });
}
