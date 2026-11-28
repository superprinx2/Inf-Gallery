import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:galeria_infinite_pc/google/cdp.dart';
import 'package:galeria_infinite_pc/google/chrome_launcher.dart';
import 'package:galeria_infinite_pc/google/google_photos_source.dart';

void main() {
  group('Lectura de respuestas de Google Fotos', () {
    test('elemento de biblioteca (formato lcxiM)', () {
      final raw = [
        'AF1QipMediaKey123',
        ['https://lh3.googleusercontent.com/abc', 4032, 3024],
        1700000000000,
        'dedupKeyXYZ',
        -18000000,
        1700000100000,
        null,
        [
          [1, 2]
        ],
      ];
      final item = GooglePhotosSource.parseLibraryItem(raw)!;
      expect(item.id, 'AF1QipMediaKey123');
      expect(item.deleteKey, 'dedupKeyXYZ');
      expect(item.taken, DateTime.fromMillisecondsSinceEpoch(1700000000000));
      expect(item.thumbUrl, 'https://lh3.googleusercontent.com/abc');
      expect(item.isOwned, isTrue);
    });

    test('elemento compartido por otra persona (marca 27)', () {
      final raw = [
        'k',
        null,
        1,
        'd',
        0,
        0,
        null,
        [
          [27, 1]
        ]
      ];
      expect(GooglePhotosSource.parseLibraryItem(raw)!.isOwned, isFalse);
    });

    test('datos basura no rompen el programa', () {
      for (final bad in [
        null,
        5,
        'x',
        [],
        [null],
        {},
        [1, 2, 3]
      ]) {
        expect(() => GooglePhotosSource.parseLibraryItem(bad), returnsNormally);
      }
      expect(GooglePhotosSource.parseLibraryItem([]), isNull);
    });
  });

  group('Aprendizaje del borrado permanente', () {
    String req(List payload) {
      final freq = jsonEncode([
        [
          ['XwAOJf', jsonEncode(payload), null, 'generic']
        ]
      ]);
      return 'f.req=${Uri.encodeQueryComponent(freq)}&at=TOKEN&';
    }

    const url = 'https://photos.google.com/_/PhotosUi/data/batchexecute?rpcids=XwAOJf&source-path=%2Ftrash';

    test('aprende de "Eliminar definitivamente"', () {
      final a = GooglePhotosSource.learnFromRequest(
          url,
          req([
            null,
            2,
            ['dk1'],
            1
          ]))!;
      expect(a.rpcId, 'XwAOJf');
      expect(jsonDecode(a.template.replaceAll('"__GI_KEYS__"', '["A","B"]')), [
        null,
        2,
        ['A', 'B'],
        1
      ]);
      // ida y vuelta por JSON (se guarda en ajustes)
      expect(LearnedAction.fromJson(a.toJson())!.template, a.template);
    });

    test('NO aprende de mover a papelera (1) ni de restaurar (3)', () {
      expect(
          GooglePhotosSource.learnFromRequest(
              url,
              req([
                null,
                1,
                ['dk1'],
                3
              ])),
          isNull);
      expect(
          GooglePhotosSource.learnFromRequest(
              url,
              req([
                null,
                3,
                ['dk1'],
                2
              ])),
          isNull);
    });

    test('ignora otras llamadas y datos raros', () {
      expect(
          GooglePhotosSource.learnFromRequest(
              url.replaceAll('XwAOJf', 'lcxiM'),
              req([
                null,
                2,
                ['x'],
                1
              ])),
          isNull);
      expect(GooglePhotosSource.learnFromRequest(url, 'basura'), isNull);
      expect(
          GooglePhotosSource.learnFromRequest(
              url,
              req([
                null,
                2,
                [1, 2],
                1
              ])),
          isNull);
      expect(LearnedAction.fromJson({'rpc': 'X', 'tpl': '[1]'}), isNull);
    });
  });

  group('Chrome real por DevTools (CDP)', () {
    final chrome = ChromeLauncher.findBrowser();
    Process? proc;
    Directory? profile;
    const port = 9455;

    setUpAll(() async {
      if (chrome == null) return;
      profile = await Directory.systemTemp.createTemp('gi_chrome');
      proc = await Process.start(chrome, [
        '--headless=new',
        '--remote-debugging-port=$port',
        '--user-data-dir=${profile!.path}',
        '--no-first-run',
        'data:text/html,<title>prueba</title><h1>Hola</h1>',
      ]);
      final b = CdpBrowser(port);
      for (var i = 0; i < 60 && !await b.isAlive(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      b.close();
    });

    tearDownAll(() async {
      proc?.kill();
      await Future<void>.delayed(const Duration(seconds: 1));
      try {
        await profile?.delete(recursive: true);
      } catch (_) {}
    });

    test('conecta, lista pestañas y ejecuta JavaScript', () async {
      if (chrome == null) return markTestSkipped('Chrome no instalado');
      final b = CdpBrowser(port);
      expect(await b.isAlive(), isTrue);
      final ua = await b.userAgent();
      expect(ua, contains('Chrome'));
      final page = (await b.targets()).firstWhere((t) => t.type == 'page');
      final conn = await CdpConnection.connect(page.wsUrl!);
      expect(await conn.evaluate('1 + 2'), 3);
      expect(await conn.evaluate('document.querySelector("h1").textContent'), 'Hola');
      expect(await conn.evaluate('new Promise(r => setTimeout(() => r("ok"), 50))'), 'ok');
      await expectLater(conn.evaluate('throw new Error("boom")'), throwsA(isA<CdpException>()));
      await conn.close();
      b.close();
    });

    test('sin sesión de Google: estado "navegador abierto", nunca "conectado"', () async {
      if (chrome == null) return markTestSkipped('Chrome no instalado');
      final src = GooglePhotosSource(port: port);
      final (state, _) = await src.checkState();
      expect(state, isNot(GoogleConnState.loggedIn));
      await src.dispose();
    });

    test('Chrome cerrado: estado desconectado, sin excepciones', () async {
      final src = GooglePhotosSource(port: 9999);
      final (state, _) = await src.checkState();
      expect(state, GoogleConnState.disconnected);
      await expectLater(src.listPage(null), throwsA(anything));
      await src.dispose();
    });
  });
}
