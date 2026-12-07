import 'dart:convert';
import 'dart:io';

import 'package:aves/sync/google_picker.dart';
import 'package:aves/sync/google_picker_page.dart';
import 'package:aves/sync/source_switcher.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gi_core/gi_core.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sync_page_test.dart' show FakePc;

/// Selector de Google Fotos falso (API "Photos Picker").
class FakePickerServer {
  late HttpServer server;
  bool itemsSet = false;
  bool failDownload = false;
  final photo = img.encodeJpg(img.Image(width: 64, height: 48));
  final photo2 = img.encodeJpg(img.fill(img.Image(width: 50, height: 40), color: img.ColorRgb8(200, 30, 90)));
  String? lastAuth;
  int deletes = 0;

  Uri get base => Uri.parse('http://127.0.0.1:${server.port}/');

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      lastAuth = req.headers.value('authorization');
      final res = req.response;
      final b = 'http://127.0.0.1:${server.port}';
      if (lastAuth != 'Bearer token-ok') {
        res.statusCode = 401;
      } else if (req.method == 'POST' && req.uri.path == '/v1/sessions') {
        res.write(jsonEncode({'id': 's1', 'pickerUri': 'https://photos.google.com/picker/s1', 'mediaItemsSet': false, 'pollingConfig': {'pollInterval': '0.2s'}}));
      } else if (req.method == 'GET' && req.uri.path == '/v1/sessions/s1') {
        res.write(jsonEncode({'id': 's1', 'pickerUri': 'x', 'mediaItemsSet': itemsSet, 'pollingConfig': {'pollInterval': '0.2s'}}));
      } else if (req.method == 'DELETE') {
        deletes++;
      } else if (req.uri.path == '/v1/mediaItems') {
        res.write(jsonEncode({
          'mediaItems': [
            {'id': 'm1', 'createTime': '2021-06-01T10:00:00Z', 'type': 'PHOTO', 'mediaFile': {'baseUrl': '$b/media/m1', 'mimeType': 'image/jpeg', 'filename': 'IMG_20210601_100000.jpg'}},
            {'id': 'm2', 'createTime': '2022-02-02T10:00:00Z', 'type': 'PHOTO', 'mediaFile': {'baseUrl': '$b/media/m2', 'mimeType': 'image/jpeg', 'filename': 'playa.jpg'}},
          ],
        }));
      } else if (req.uri.path.startsWith('/media/')) {
        if (failDownload && req.uri.path.contains('m2')) {
          res.statusCode = 500;
        } else {
          final bytes = req.uri.path.contains('m2') ? photo2 : photo;
          res.contentLength = bytes.length;
          res.add(bytes);
        }
      } else {
        res.statusCode = 404;
      }
      await res.close();
    });
  }
}

void main() {
  late Directory dir, tmp;
  late FakePc pc;
  late SyncServer pcServer;
  late FakePickerServer google;
  final opened = <Uri>[];

  Future<void> waitUntil(WidgetTester t, bool Function() cond, {int max = 400}) async {
    for (var i = 0; i < max && !cond(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 30));
    }
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> boot(WidgetTester t, {bool paired = true, String token = 'token-ok', Object? authError}) async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 2.5;
    addTearDown(t.view.resetPhysicalSize);
    opened.clear();
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('gi_pick_pc');
      tmp = await Directory.systemTemp.createTemp('gi_pick_tmp');
      pc = FakePc()..destination = DestinationLayout(dir.path, FolderLayout.yearMonth);
      pc.ledger = await Ledger.open(dir.path);
      pcServer = SyncServer(pc);
      final port = await pcServer.start(port: 0, discovery: false);
      google = FakePickerServer();
      await google.start();
      await SyncController.instance.forget();
      if (paired) SyncController.instance.pairing = PairingInfo(pcName: pc.pcName, hosts: ['127.0.0.1'], port: port, token: pc.token);
    });
    await t.pumpWidget(MaterialApp(
      home: GiGooglePickerPage(
        controller: SyncController.instance,
        authorizeOverride: () async {
          if (authError != null) throw authError;
          return token;
        },
        apiFactory: (tk) => GooglePhotosPickerApi(tk, base: google.base),
        openUrlOverride: (u) async => opened.add(u),
        tempDirOverride: () async => tmp,
      ),
    ));
  }

  Future<void> shutdown(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async {
      await SyncController.instance.forget();
      await pcServer.stop();
      await google.server.close(force: true);
      await pc.ledger?.close();
      for (final d in [dir, tmp]) {
        try {
          await d.delete(recursive: true);
        } catch (_) {}
      }
    });
  }

  testWidgets('flujo completo: cuenta → selector → fotos verificadas en la laptop', (t) async {
    await boot(t);
    expect(find.byKey(const Key('pickIntro')), findsOneWidget);
    await t.tap(find.byKey(const Key('btnPickSignIn')));
    await waitUntil(t, () => find.byKey(const Key('pickReady')).evaluate().isNotEmpty);
    expect(find.text('¡Cuenta conectada!'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnOpenPicker')));
    await waitUntil(t, () => find.byKey(const Key('pickWaiting')).evaluate().isNotEmpty);
    expect(opened.single.toString(), 'https://photos.google.com/picker/s1/autoclose');
    // El usuario elige en Google Fotos
    google.itemsSet = true;
    await t.tap(find.byKey(const Key('btnPickCheck')));
    await waitUntil(t, () => find.byKey(const Key('pickDone')).evaluate().isNotEmpty, max: 800);
    expect(find.textContaining('2 foto(s) guardadas y verificadas'), findsOneWidget);
    final saved = dir.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jpg')).map((f) => f.path.replaceAll('\\', '/')).toList();
    expect(saved.any((p) => p.contains('2021/06-Junio/IMG_20210601_100000.jpg')), isTrue, reason: '$saved');
    expect(saved.any((p) => p.contains('2022/02-Febrero/playa.jpg')), isTrue, reason: '$saved');
    await waitUntil(t, () => google.deletes >= 1);
    expect(google.deletes, greaterThanOrEqualTo(1), reason: 'la sesión se cierra al terminar');
    expect(tmp.listSync(recursive: true).whereType<File>(), isEmpty, reason: 'no deja temporales');
    await shutdown(t);
  });

  testWidgets('una descarga falla: las demás pasan y se informa', (t) async {
    await boot(t);
    google.failDownload = true;
    await t.tap(find.byKey(const Key('btnPickSignIn')));
    await waitUntil(t, () => find.byKey(const Key('pickReady')).evaluate().isNotEmpty);
    await t.tap(find.byKey(const Key('btnOpenPicker')));
    google.itemsSet = true;
    await waitUntil(t, () => find.byKey(const Key('pickDone')).evaluate().isNotEmpty, max: 800);
    expect(find.textContaining('1 foto(s) guardadas'), findsOneWidget);
    expect(find.textContaining('1 no se pudieron pasar'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('app sin registrar en Google Cloud: explica y ofrece la guía', (t) async {
    await boot(t, authError: const PickerException('Falta registrar Inf Gallery en Google Cloud (una sola vez). Abre la guía.', needsSetup: true));
    await t.tap(find.byKey(const Key('btnPickSignIn')));
    await waitUntil(t, () => find.byKey(const Key('pickError')).evaluate().isNotEmpty);
    expect(find.textContaining('Falta registrar'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnPickGuide')));
    await waitUntil(t, () => opened.isNotEmpty);
    expect(opened.single.toString(), kGoogleSetupGuideUrl);
    await t.tap(find.byKey(const Key('btnPickRetry')));
    await waitUntil(t, () => find.byKey(const Key('pickIntro')).evaluate().isNotEmpty);
    await shutdown(t);
  });

  testWidgets('token vencido / sin permiso: mensaje claro', (t) async {
    await boot(t, token: 'token-malo');
    await t.tap(find.byKey(const Key('btnPickSignIn')));
    await waitUntil(t, () => find.byKey(const Key('pickError')).evaluate().isNotEmpty);
    expect(find.textContaining('sesión de Google expiró'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('sin laptop vinculada: pide vincular antes de elegir', (t) async {
    await boot(t, paired: false);
    expect(find.byKey(const Key('btnPickPair')), findsOneWidget);
    expect(find.byKey(const Key('btnPickSignIn')), findsNothing);
    await shutdown(t);
  });

  testWidgets('menú de ubicación en la barra superior', (t) async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    await t.pumpWidget(MaterialApp(home: Scaffold(appBar: AppBar(title: const Text('Colección'), actions: const [GiSourceMenuButton()]))));
    await t.tap(find.byKey(const Key('giSourceMenu')));
    await t.pumpAndSettle();
    expect(find.text('En el celular'), findsOneWidget);
    expect(find.text('En Google Fotos'), findsOneWidget);
    expect(find.text('En mi PC'), findsOneWidget);
    await t.tap(find.text('En mi PC'));
    await t.pump();
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Fotos en mi PC'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    for (var i = 0; i < 12; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await t.pump(const Duration(seconds: 1));
    }
  });
}
