import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gi_core/gi_core.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sync_test.dart' show FakeHost;
import 'test_helpers.dart';

void main() {
  group('Modo "solo copiar" y vigilancia de fotos nuevas', () {
    late Directory dir;
    late Ledger ledger;
    late FakeCloud cloud;

    setUp(() async {
      dir = await tempDir('v11');
      ledger = await Ledger.open(dir.path);
      cloud = FakeCloud();
    });
    tearDown(() async {
      await ledger.close();
      await dir.delete(recursive: true);
    });

    MigrationEngine engine(DeleteMode mode) =>
        MigrationEngine(source: cloud, ledger: ledger, layout: DestinationLayout(dir.path, FolderLayout.yearMonth), deleteMode: mode);

    test('solo copiar: guarda y verifica, pero NO borra de la nube', () async {
      for (var i = 0; i < 5; i++) {
        cloud.add('k$i', fakeJpeg(700, i));
      }
      final e = engine(DeleteMode.keep);
      await e.start();
      expect(e.snapshot.state, EngineState.finished);
      expect(cloud.trashed, isEmpty);
      expect(ledger.count(ItemStatus.kept), 5);
      expect(e.snapshot.migrated, 5);
      // Una segunda pasada no vuelve a descargar nada
      final before = cloud.downloads;
      await e.start();
      expect(cloud.downloads, before);
      await e.dispose();
    });

    test('vigilancia: solo trae lo nuevo y se detiene en la primera página sin novedades', () async {
      cloud.pageSize = 4;
      for (var i = 0; i < 20; i++) {
        cloud.add('old$i', fakeJpeg(500, i));
      }
      final e = engine(DeleteMode.keep);
      await e.start(); // migración inicial
      expect(ledger.migratedCount, 20);
      // Llegan 3 fotos nuevas
      for (var i = 0; i < 3; i++) {
        cloud.add('new$i', fakeJpeg(600, 100 + i));
      }
      cloud.callLog.clear();
      await e.start(recentOnly: true);
      expect(e.snapshot.state, EngineState.finished);
      expect(e.snapshot.message, contains('Al día'));
      expect(ledger.isFinished('gp:new0') && ledger.isFinished('gp:new1') && ledger.isFinished('gp:new2'), isTrue);
      // Revisó pocas páginas, no toda la biblioteca
      final pagesRead = cloud.callLog.where((c) => c.startsWith('recent:')).length;
      expect(pagesRead, lessThanOrEqualTo(2));
      await e.dispose();
    });

    test('vigilancia sin novedades: una sola consulta y nada se descarga', () async {
      cloud.add('a', fakeJpeg());
      final e = engine(DeleteMode.trash);
      await e.start();
      cloud.callLog.clear();
      final dl = cloud.downloads;
      await e.start(recentOnly: true);
      expect(cloud.downloads, dl);
      expect(cloud.callLog.where((c) => c.startsWith('recent:')).length, 1);
      await e.dispose();
    });

    test('vigilancia con borrado: trae lo nuevo y lo manda a papelera tras verificar', () async {
      final e = engine(DeleteMode.trash);
      await e.start();
      cloud.add('n1', fakeJpeg(800, 7));
      await e.start(recentOnly: true);
      expect(cloud.trashed, contains('n1'));
      expect(ledger['gp:n1']!.status, ItemStatus.deleted);
      await e.dispose();
    });

    test('vigilancia con sesión expirada: pide iniciar sesión sin romperse', () async {
      cloud.add('x', fakeJpeg());
      cloud.authFailAfter = 0;
      final e = engine(DeleteMode.keep);
      await e.start(recentOnly: true);
      expect(e.snapshot.state, EngineState.needsLogin);
      await e.dispose();
    });

    test('DeleteMode se guarda y se lee', () {
      for (final m in DeleteMode.values) {
        expect(DeleteModeX.parse(m.id), m);
      }
      expect(DeleteModeX.parse(null), DeleteMode.trash);
      expect(DeleteModeX.parse('raro'), DeleteMode.trash);
    });
  });

  group('Biblioteca de la laptop', () {
    late Directory dir;
    setUp(() async => dir = await tempDir('lib'));
    tearDown(() async => dir.delete(recursive: true));

    Future<File> write(String rel, List<int> bytes, DateTime when) async {
      final f = File(p.join(dir.path, rel));
      await f.parent.create(recursive: true);
      await f.writeAsBytes(bytes);
      await f.setLastModified(when);
      return f;
    }

    test('indexa fotos y videos, ordena por fecha e ignora ocultos y otros archivos', () async {
      await write('2020/01-Enero/a.jpg', fakeJpeg(), DateTime(2020, 1, 5));
      await write('2023/05-Mayo/b.mp4', fakeMp4(), DateTime(2023, 5, 1));
      await write('notas.txt', [1, 2, 3], DateTime(2024));
      await write('.galeria-infinite/miniaturas/x.jpg', fakeJpeg(), DateTime(2025));
      final lib = LibraryIndex(dir.path, maxAge: Duration.zero);
      final items = await lib.items();
      expect(items.map((e) => e.name), ['b.mp4', 'a.jpg']);
      expect(items.first.kind, MediaKind.video);
      final j = items.last.toJson();
      expect(j['folder'], '2020/01-Enero');
      expect(LibraryItem.fromJson(j)!.relPath, '2020/01-Enero/a.jpg');
    });

    test('resolve() nunca sale de la carpeta (seguridad)', () async {
      await write('a.jpg', fakeJpeg(), DateTime(2020));
      final outside = File(p.join(dir.parent.path, 'secreto_${DateTime.now().microsecondsSinceEpoch}.jpg'))..writeAsBytesSync(fakeJpeg());
      final lib = LibraryIndex(dir.path);
      expect(lib.resolve(LibraryIndex.idFor('a.jpg')), isNotNull);
      for (final evil in ['../${p.basename(outside.path)}', '..\\${p.basename(outside.path)}', '.galeria-infinite/progreso.jsonl', 'notas.txt', '']) {
        expect(lib.resolve(LibraryIndex.idFor(evil)), isNull, reason: evil);
      }
      expect(lib.resolve('%%%no-base64'), isNull);
      outside.deleteSync();
    });

    test('miniaturas: genera JPEG pequeño, respeta proporción y las reutiliza', () async {
      final big = img.Image(width: 2000, height: 1000);
      img.fill(big, color: img.ColorRgb8(200, 50, 120));
      final f = await write('foto.jpg', img.encodeJpg(big), DateTime(2021));
      final th = ThumbnailService(dir.path);
      final t1 = await th.thumbnailFor(f);
      expect(t1, isNotNull);
      final decoded = img.decodeJpg(await t1!.readAsBytes())!;
      expect(decoded.width, 360);
      expect(decoded.height, 180);
      final t2 = await th.thumbnailFor(f);
      expect(t2!.path, t1.path, reason: 'debe usar la caché');
    });

    test('miniaturas: video o archivo dañado → null, sin excepción', () async {
      final v = await write('v.mp4', fakeMp4(), DateTime(2021));
      final broken = await write('roto.jpg', fakeJpeg(300), DateTime(2021));
      final th = ThumbnailService(dir.path);
      expect(await th.thumbnailFor(v), isNull);
      expect(await th.thumbnailFor(broken), isNull);
    });
  });

  group('Servidor: ver fotos de la laptop desde el celular', () {
    late Directory dir;
    late FakeHost host;
    late SyncServer server;
    late SyncClient client;
    late HttpClient http;
    late int port;

    setUp(() async {
      dir = await tempDir('srvlib');
      host = FakeHost();
      host.destination = DestinationLayout(dir.path, FolderLayout.yearMonth);
      host.ledger = await Ledger.open(dir.path);
      host.library = LibraryIndex(dir.path, maxAge: Duration.zero);
      host.thumbnails = ThumbnailService(dir.path);
      server = SyncServer(host);
      port = await server.start(port: 0, discovery: false);
      client = SyncClient(PairingInfo(pcName: 'x', hosts: ['127.0.0.1'], port: port, token: host.token));
      http = HttpClient();
      final pic = img.Image(width: 800, height: 600);
      img.fill(pic, color: img.ColorRgb8(10, 200, 90));
      await Directory(p.join(dir.path, '2022', '08-Agosto')).create(recursive: true);
      File(p.join(dir.path, '2022', '08-Agosto', 'foto.jpg')).writeAsBytesSync(img.encodeJpg(pic));
      File(p.join(dir.path, '2022', '08-Agosto', 'clip.mp4')).writeAsBytesSync(fakeMp4(10000));
    });

    tearDown(() async {
      http.close(force: true);
      client.close();
      await server.stop();
      await host.ledger?.close();
      await dir.delete(recursive: true);
    });

    Future<HttpClientResponse> get(String path, {Map<String, String>? q, bool auth = true, String? range}) async {
      final req = await http.getUrl(Uri(scheme: 'http', host: '127.0.0.1', port: port, path: path, queryParameters: q));
      if (auth) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${host.token}');
      if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
      return req.close();
    }

    test('lista la biblioteca con paginación', () async {
      final r = await client.library(limit: 1);
      expect(r['total'], 2);
      expect((r['items'] as List).length, 1);
      final r2 = await client.library(offset: 1, limit: 10);
      expect((r2['items'] as List).length, 1);
      expect(r['viewKey'], SyncServer.viewKey(host.token));
    });

    test('miniatura de foto (JPEG) y 404 para video', () async {
      final items = (await client.library())['items'] as List;
      final photo = items.firstWhere((e) => e['name'] == 'foto.jpg') as Map;
      final video = items.firstWhere((e) => e['name'] == 'clip.mp4') as Map;
      final res = await get('/api/thumb', q: {'id': photo['id'] as String});
      expect(res.statusCode, 200);
      expect(res.headers.contentType!.mimeType, 'image/jpeg');
      final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(img.decodeJpg(Uint8List.fromList(bytes))!.width, 360);
      final rv = await get('/api/thumb', q: {'id': video['id'] as String});
      expect(rv.statusCode, 404);
      await rv.drain<void>();
    });

    test('archivo completo y por rangos (adelantar video)', () async {
      final items = (await client.library())['items'] as List;
      final id = (items.firstWhere((e) => e['name'] == 'clip.mp4') as Map)['id'] as String;
      final full = await get('/api/file', q: {'id': id});
      expect(full.statusCode, 200);
      expect(full.headers.value('accept-ranges'), 'bytes');
      expect((await full.fold<List<int>>([], (a, b) => a..addAll(b))).length, 10000);
      final part = await get('/api/file', q: {'id': id}, range: 'bytes=100-199');
      expect(part.statusCode, 206);
      expect(part.headers.value('content-range'), 'bytes 100-199/10000');
      expect((await part.fold<List<int>>([], (a, b) => a..addAll(b))).length, 100);
      final tail = await get('/api/file', q: {'id': id}, range: 'bytes=-50');
      expect(tail.statusCode, 206);
      expect((await tail.fold<List<int>>([], (a, b) => a..addAll(b))).length, 50);
      final bad = await get('/api/file', q: {'id': id}, range: 'bytes=20000-');
      expect(bad.statusCode, 416);
      await bad.drain<void>();
    });

    test('clave de solo lectura abre archivos pero NO la lista ni subidas', () async {
      final items = (await client.library())['items'] as List;
      final id = (items.first as Map)['id'] as String;
      final k = SyncServer.viewKey(host.token);
      final ok = await get('/api/file', q: {'id': id, 'k': k}, auth: false);
      expect(ok.statusCode, 200);
      await ok.drain<void>();
      final wrong = await get('/api/file', q: {'id': id, 'k': 'x' * 32}, auth: false);
      expect(wrong.statusCode, 401);
      await wrong.drain<void>();
      final list = await get('/api/library', q: {'k': k}, auth: false);
      expect(list.statusCode, 401);
      await list.drain<void>();
    });

    test('sin token → 401; id malicioso → 404', () async {
      final r = await get('/api/library', auth: false);
      expect(r.statusCode, 401);
      await r.drain<void>();
      final evil = await get('/api/file', q: {'id': LibraryIndex.idFor('../../Windows/win.ini')});
      expect(evil.statusCode, 404);
      final body = jsonDecode(await utf8.decoder.bind(evil).join());
      expect(body['error'], isNotNull);
    });

    test('una foto recién recibida del celular aparece en la biblioteca', () async {
      final f = File(p.join(dir.path, 'nueva.jpg'))..writeAsBytesSync(fakeJpeg(3000, 42));
      await client.upload(f, name: 'IMG_20190101_101010.jpg', sha256: await SyncClient.sha256OfFile(f), taken: DateTime(2019, 1, 1));
      f.deleteSync();
      final names = ((await client.library())['items'] as List).map((e) => (e as Map)['name']).toList();
      expect(names, contains('IMG_20190101_101010.jpg'));
    });
  });
}
