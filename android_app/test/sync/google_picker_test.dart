import 'dart:convert';
import 'dart:io';

import 'package:aves/sync/gi_share.dart';
import 'package:aves/sync/google_phone_library.dart';
import 'package:aves/sync/google_picker.dart';
import 'package:aves/sync/google_picker_page.dart';
import 'package:aves/sync/source_switcher.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:flutter/services.dart';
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

  /// Cortes de conexión simulados al revisar la sesión (como al volver del selector).
  int abortSessionGets = 0;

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
      } else if (req.method == 'GET' && req.uri.path == '/v1/sessions/s1' && abortSessionGets > 0) {
        abortSessionGets--;
        final sock = await res.detachSocket(writeHeaders: false);
        sock.destroy();
        return;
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
    await t.tap(find.byKey(const Key('btnPickToLaptop')));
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

  testWidgets('se corta la conexión al volver del selector de Google: reintenta solo, sin error', (t) async {
    GooglePhotosPickerApi.retryDelay = const Duration(milliseconds: 10);
    await boot(t);
    await t.tap(find.byKey(const Key('btnPickToLaptop')));
    await waitUntil(t, () => find.byKey(const Key('pickReady')).evaluate().isNotEmpty);
    await t.tap(find.byKey(const Key('btnOpenPicker')));
    await waitUntil(t, () => find.byKey(const Key('pickWaiting')).evaluate().isNotEmpty);
    google.abortSessionGets = 9; // más cortes que los reintentos de una sola petición
    google.itemsSet = true;
    await waitUntil(t, () => find.byKey(const Key('pickDone')).evaluate().isNotEmpty || find.byKey(const Key('pickError')).evaluate().isNotEmpty, max: 1500);
    expect(find.byKey(const Key('pickError')), findsNothing);
    expect(find.textContaining('2 foto(s) guardadas y verificadas'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('una descarga falla: las demás pasan y se informa', (t) async {
    await boot(t);
    google.failDownload = true;
    await t.tap(find.byKey(const Key('btnPickToLaptop')));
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

  testWidgets('SIN laptop: entra con la cuenta del celular y las fotos se ven en la app', (t) async {
    await boot(t, paired: false);
    final lib = GooglePhoneLibrary.instance;
    await t.runAsync(() async {
      lib.reset();
      lib.baseDirProvider = () async => Directory('${tmp.path}/gfotos');
    });
    expect(find.byKey(const Key('btnPickSignIn')), findsOneWidget);
    expect(find.byKey(const Key('btnPickToLaptop')), findsNothing);
    expect(find.byKey(const Key('btnPickPair')), findsOneWidget, reason: 'vincular es opcional');
    await t.tap(find.byKey(const Key('btnPickSignIn')));
    await waitUntil(t, () => find.byKey(const Key('pickReady')).evaluate().isNotEmpty);
    await t.tap(find.byKey(const Key('btnOpenPicker')));
    google.itemsSet = true;
    await waitUntil(t, () => find.byKey(const Key('pickDone')).evaluate().isNotEmpty, max: 800);
    expect(find.textContaining('2 foto(s) nuevas ya se ven en tu galería'), findsOneWidget);
    final items = await t.runAsync(() async {
      lib.reset();
      lib.baseDirProvider = () async => Directory('${tmp.path}/gfotos');
      return lib.items();
    });
    expect(items!.map((e) => e.name), containsAll(['IMG_20210601_100000.jpg', 'playa.jpg']), reason: 'se recuerda al reabrir');
    final thumbs = await t.runAsync(() async => [for (final i in items) await (await lib.thumbFile(i.id)).exists()]);
    expect(thumbs, [true, true]);
    expect(dir.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jpg')), isEmpty, reason: 'nada va a la laptop');
    // Elegir otra vez las mismas no las duplica
    await t.runAsync(() async {
      final api = GooglePhotosPickerApi('token-ok', base: google.base);
      final picked = await api.listItems('s1');
      expect(await lib.addPicked(api, picked), 0);
      api.close();
    });
    await shutdown(t);
  });

  testWidgets('"Colección ▾": la flecha abre el selector de origen', (t) async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({'giSources': ['phone', 'google']});
    await t.pumpWidget(MaterialApp(home: Scaffold(appBar: AppBar(title: const GiCollectionTitle(title: Text('Colección'))))));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('giCollectionArrow')), findsOneWidget);
    expect(find.text('Celular · Google Fotos'), findsOneWidget);
    await t.tap(find.byKey(const Key('giCollectionTitle')));
    await t.pumpAndSettle();
    expect(find.text('¿Dónde quieres ver tus fotos?'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('pickSource_google')), matching: find.byIcon(Icons.check_circle_rounded)), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('compartir la app: QR y enlace para celular y PC', (t) async {
    String? copied;
    final sent = <Object?>[];
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') copied = (c.arguments as Map)['text'] as String;
      return null;
    });
    const ch = MethodChannel('galeria_infinite/sync_service');
    m.setMockMethodCallHandler(ch, (c) async => c.method == 'shareText' ? (sent..add((c.arguments as Map)['text'])).isNotEmpty : null);
    addTearDown(() {
      m.setMockMethodCallHandler(SystemChannels.platform, null);
      m.setMockMethodCallHandler(ch, null);
    });
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => showGiShare(c), child: const Text('abrir'))))));
    await t.tap(find.text('abrir'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('shareQrPhone')), findsOneWidget);
    await t.tap(find.byKey(const Key('btnShareSend')));
    await t.pump();
    expect(sent.single, contains(ShareLinks.android));
    await t.tap(find.byKey(const Key('sharePc')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('shareQrPc')), findsOneWidget);
    await t.tap(find.byKey(const Key('btnShareCopy')));
    await t.pumpAndSettle();
    expect(copied, ShareLinks.pc);
    expect(find.text('Enlace copiado'), findsOneWidget);
    expect(find.byKey(const Key('giShareSheet')), findsNothing);
  });

  testWidgets('menú de ubicación en la barra superior', (t) async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    await t.pumpWidget(MaterialApp(home: Scaffold(appBar: AppBar(title: const Text('Colección'), actions: const [GiSourceMenuButton()]))));
    await t.tap(find.byKey(const Key('giSourceMenu')));
    await t.pumpAndSettle();
    expect(find.text('¿Dónde quieres ver tus fotos?'), findsOneWidget);
    expect(find.byKey(const Key('pickSource_phone')), findsOneWidget);
    expect(find.byKey(const Key('pickSource_pc')), findsOneWidget);
    expect(find.byKey(const Key('pickSource_google')), findsOneWidget);
    // Por defecto solo el celular está marcado.
    expect(find.descendant(of: find.byKey(const Key('pickSource_phone')), matching: find.byIcon(Icons.check_circle_rounded)), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('pickSource_pc')), matching: find.byIcon(Icons.check_circle_rounded)), findsNothing);
    // Marca también la laptop → vista combinada.
    await t.tap(find.byKey(const Key('pickSource_pc')));
    await t.pump();
    await t.tap(find.byKey(const Key('btnApplySources')));
    await t.pump();
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Todas mis fotos'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('giSources'), containsAll(['phone', 'pc']));
    await t.pumpWidget(const SizedBox());
    for (var i = 0; i < 12; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await t.pump(const Duration(seconds: 1));
    }
  });
}
