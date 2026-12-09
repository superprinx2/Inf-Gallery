import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:galeria_infinite_pc/google/cdp.dart';
import 'package:galeria_infinite_pc/google/chrome_launcher.dart';
import 'package:galeria_infinite_pc/google/google_photos_source.dart';
import 'package:gi_core/gi_core.dart';

/// Biblioteca falsa de Google Fotos que responde lcxiM por fecha (más nuevas primero).
class _FakeLibrary {
  final List<(String, int)> items; // (id, fecha)
  final bool givesPageId;
  _FakeLibrary(int n, {this.givesPageId = false, int sameTsEvery = 0})
      : items = List.generate(n, (i) => ('id$i', 1700000000000 - (sameTsEvery > 0 ? (i ~/ sameTsEvery) * 1000 : i * 1000)));

  Object? lcxiM(List<Object?> req) {
    final pageId = req[0] as String?;
    final ts = req[1] as int?;
    var start = 0;
    if (pageId != null) {
      start = int.parse(pageId);
    } else if (ts != null) {
      start = items.indexWhere((e) => e.$2 <= ts);
      if (start < 0) return [[], null, null];
    }
    final page = items.skip(start).take(500).toList();
    final raw = [for (final e in page) [e.$1, ['https://lh3/x'], e.$2, 'k${e.$1}']];
    final more = start + 500 < items.length;
    return [raw, givesPageId && more ? '${start + 500}' : null, page.isEmpty ? null : '${page.last.$2}'];
  }

  Set<String> readAll() {
    final seen = <String>{};
    String? cursor;
    for (var guard = 0; guard < 100; guard++) {
      final c = LibraryCursor.decode(cursor);
      final data = lcxiM(c.request());
      final list = (data as List)[0] as List;
      final parsed = list.map(GooglePhotosSource.parseLibraryItem).whereType<CloudItem>().toList();
      seen.addAll(parsed.map((e) => e.id));
      cursor = LibraryCursor.next(c, data, parsed)?.encode();
      if (cursor == null) return seen;
    }
    fail('la paginación no terminó');
  }
}

void main() {
  group('Paginación de la biblioteca (más de 500 fotos)', () {
    test('sin identificador de página: continúa por fecha y trae todas', () {
      expect(_FakeLibrary(1234).readAll().length, 1234);
    });
    test('con identificador de página: también trae todas', () {
      expect(_FakeLibrary(10000, givesPageId: true).readAll().length, 10000);
    });
    test('10 000 fotos sin identificador', () {
      expect(_FakeLibrary(10000).readAll().length, 10000);
    });
    test('ráfagas con la misma fecha no se pierden ni se repiten sin fin', () {
      expect(_FakeLibrary(1500, sameTsEvery: 7).readAll().length, 1500);
    });
    test('biblioteca pequeña: una sola página', () {
      expect(_FakeLibrary(30).readAll().length, 30);
      expect(_FakeLibrary(0).readAll(), isEmpty);
    });
    test('cursor del formato anterior se entiende', () {
      expect(LibraryCursor.decode('abc').pageId, 'abc');
      expect(LibraryCursor.decode(null).request()[0], isNull);
    });
  });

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

  group('Cuenta de tu Chrome', () {
    test('lee las cuentas de Local State (la más usada primero) y arma el inicio con el correo puesto', () async {
      final dir = await Directory.systemTemp.createTemp('gi_ls');
      final chrome = Directory('${dir.path}/Google/Chrome/User Data')..createSync(recursive: true);
      File('${chrome.path}/Local State').writeAsStringSync(jsonEncode({
        'profile': {
          'last_used': 'Profile 1',
          'info_cache': {
            'Default': {'user_name': 'casa@gmail.com'},
            'Profile 1': {'user_name': 'trabajo@gmail.com'},
            'Profile 2': {'user_name': ''},
          }
        }
      }));
      final edge = Directory('${dir.path}/Microsoft/Edge/User Data')..createSync(recursive: true);
      File('${edge.path}/Local State').writeAsStringSync('no es json');
      expect(ChromeLauncher.browserAccounts(localAppData: dir.path), ['trabajo@gmail.com', 'casa@gmail.com']);
      expect(ChromeLauncher.browserAccounts(localAppData: '${dir.path}/nada'), isEmpty);
      final url = Uri.parse(ChromeLauncher.signInUrlFor('trabajo@gmail.com'));
      expect(url.queryParameters['Email'], 'trabajo@gmail.com');
      expect(url.queryParameters['continue'], 'https://photos.google.com/');
      expect(ChromeLauncher.signInUrlFor(null), ChromeLauncher.signInUrl);
      await dir.delete(recursive: true);
    });
  });

  group('Borrado en Google Fotos (lo que se envía)', () {
    test('papelera: XwAOJf con acción 1 y las claves de todas las fotos de la tanda', () async {
      final g = _RecordingSource();
      await g.trash([const CloudItem(id: 'a', deleteKey: 'kA'), const CloudItem(id: 'b', deleteKey: 'kB')]);
      expect(g.calls.single.$1, 'XwAOJf');
      expect(jsonEncode(g.calls.single.$2), jsonEncode([null, 1, ['kA', 'kB'], 3]));
    });

    test('papelera: si falta una clave, no envía nada', () async {
      final g = _RecordingSource();
      await expectLater(g.trash([const CloudItem(id: 'a', deleteKey: 'kA'), const CloudItem(id: 'b')]), throwsStateError);
      expect(g.calls, isEmpty);
    });

    test('permanente: repite exactamente lo aprendido, con las claves nuevas', () async {
      const url = 'https://photos.google.com/_/PhotosUi/data/batchexecute?rpcids=XwAOJf&source-path=%2Ftrash';
      final learned = GooglePhotosSource.learnFromRequest(
          url, 'f.req=${Uri.encodeQueryComponent(jsonEncode([[['XwAOJf', jsonEncode([null, 2, ['kVieja'], 4]), null, 'generic']]]))}');
      expect(learned, isNotNull);
      final g = _RecordingSource()..learnedPurge = learned;
      expect(g.canDeletePermanently, isTrue);
      await g.deletePermanently([const CloudItem(id: 'a', deleteKey: 'k1'), const CloudItem(id: 'b', deleteKey: 'k2')]);
      expect(g.calls.single.$1, 'XwAOJf');
      expect(jsonEncode(g.calls.single.$2), jsonEncode([null, 2, ['k1', 'k2'], 4]));
    });

    test('permanente sin aprender: no se puede y no envía nada', () async {
      final g = _RecordingSource();
      expect(g.canDeletePermanently, isFalse);
      await expectLater(g.deletePermanently([const CloudItem(id: 'a', deleteKey: 'k1')]), throwsStateError);
      expect(g.calls, isEmpty);
    });
  });
}

class _RecordingSource extends GooglePhotosSource {
  final List<(String, Object?)> calls = [];
  _RecordingSource() : super(port: 1);
  @override
  Future<Object?> rpc(String rpcId, Object? payload) async {
    calls.add((rpcId, payload));
    return null;
  }
}
