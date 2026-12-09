import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_helpers.dart';

class FakeHost implements SyncHost {
  @override
  final String token = PairingInfo.generateToken();
  @override
  String get pcName => 'Laptop de prueba';
  DeviceInfo? paired;
  int seen = 0;
  int starts = 0;
  int pauses = 0;
  final received = <String>[];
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
    return cleanupError;
  }
  @override
  Future<String?> cleanupClean({String? mode}) async {
    cleanupCalls.add('clean');
    return cleanupError;
  }
  final List<String> cleanupCalls = [];
  String? cleanupError;

  @override
  Future<Map<String, Object?>> cloudList(String? cursor) async => cloudPages[cursor] ?? {'items': [], 'next': null, 'state': 'loggedIn'};
  @override
  Future<List<int>?> cloudThumb(String id) async => cloudThumbs[id];
  @override
  Future<String?> migrateSelected(List<String> ids) async {
    migratedIds.addAll(ids);
    return migrateError;
  }
  final Map<String?, Map<String, Object?>> cloudPages = {};
  final Map<String, List<int>> cloudThumbs = {};
  final List<String> migratedIds = [];
  String? migrateError;

  @override
  void onDevicePaired(DeviceInfo device) => paired = device;
  @override
  void onDeviceSeen() => seen++;
  @override
  Map<String, Object?> statusJson() => {'paired': paired?.toJson(), 'starts': starts};
  @override
  Future<void> startCloudMigration() async => starts++;
  @override
  Future<void> pauseCloudMigration() async => pauses++;
  @override
  void onLocalFileReceived(String name, int size) => received.add(name);
}

void main() {
  late Directory dir;
  late FakeHost host;
  late SyncServer server;
  late SyncClient client;
  late int port;

  setUp(() async {
    dir = await tempDir('sync');
    host = FakeHost();
    host.destination = DestinationLayout(dir.path, FolderLayout.yearMonth);
    host.ledger = await Ledger.open(dir.path);
    host.library = LibraryIndex(dir.path, maxAge: Duration.zero);
    host.thumbnails = ThumbnailService(dir.path);
    server = SyncServer(host);
    port = await server.start(port: 0, discovery: false);
    client = SyncClient(PairingInfo(pcName: 'x', hosts: ['127.0.0.1'], port: port, token: host.token));
  });

  tearDown(() async {
    client.close();
    await server.stop();
    await host.ledger?.close();
    await dir.delete(recursive: true);
  });

  test('emparejar y consultar estado', () async {
    final r = await client.pair(const DeviceInfo(name: 'Mi celular', model: 'Pixel 9', manufacturer: 'Google'));
    expect(r['ok'], isTrue);
    expect(host.paired!.model, 'Pixel 9');
    final s = await client.status();
    expect((s['paired'] as Map)['name'], 'Mi celular');
  });

  test('rechaza tokens incorrectos (otro QR / atacante en la red)', () async {
    final evil = SyncClient(PairingInfo(pcName: 'x', hosts: ['127.0.0.1'], port: port, token: 'token-falso-1234567890'));
    await expectLater(evil.pair(const DeviceInfo(name: 'malo')), throwsA(isA<SyncException>().having((e) => e.statusCode, 'code', 401)));
    expect(host.paired, isNull);
    evil.close();
  });

  test('peticiones sin cabecera de autorización → 401', () async {
    final http = HttpClient();
    final req = await http.postUrl(Uri.parse('http://127.0.0.1:$port/api/pair'));
    req.write('{}');
    final res = await req.close();
    expect(res.statusCode, 401);
    await res.drain<void>();
    http.close();
  });

  test('ruta /api/info es pública y no revela el token', () async {
    final http = HttpClient();
    final res = await (await http.getUrl(Uri.parse('http://127.0.0.1:$port/api/info'))).close();
    final body = await utf8.decoder.bind(res).join();
    expect(body, contains('galeria-infinite'));
    expect(body, isNot(contains(host.token)));
    http.close();
  });

  test('iniciar y pausar la migración en la nube desde el celular', () async {
    await client.startCloud();
    await client.pauseCloud();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(host.starts, 1);
    expect(host.pauses, 1);
  });

  test('subir foto: se guarda, se verifica y se confirma con la huella', () async {
    final src = File(p.join(dir.path, 'src.jpg'))..writeAsBytesSync(fakeJpeg(5000));
    final sha = await SyncClient.sha256OfFile(src);
    final r = await client.upload(src, name: 'IMG_1.jpg', sha256: sha, taken: DateTime(2019, 7, 4));
    expect(r['ok'], isTrue);
    final saved = File(r['path'] as String);
    expect(saved.path, contains(p.join('2019', '07-Julio')));
    expect(await saved.readAsBytes(), await src.readAsBytes());
    expect(await client.has(sha), isTrue);
    expect(host.received, ['IMG_1.jpg']);
  });

  test('subir con huella incorrecta → rechazado y sin archivo', () async {
    final src = File(p.join(dir.path, 'src.jpg'))..writeAsBytesSync(fakeJpeg(3000));
    await expectLater(client.upload(src, name: 'malo.jpg', sha256: 'b' * 64), throwsA(isA<SyncException>()));
    final files = dir.listSync(recursive: true).whereType<File>().where((f) => p.basename(f.path) == 'malo.jpg');
    expect(files, isEmpty);
  });

  test('subir algo que no es foto ni video → rechazado', () async {
    final src = File(p.join(dir.path, 'x.jpg'))..writeAsStringSync('no soy una foto' * 20);
    final sha = await SyncClient.sha256OfFile(src);
    await expectLater(client.upload(src, name: 'x.jpg', sha256: sha), throwsA(isA<SyncException>()));
  });

  test('duplicado: no se guarda dos veces', () async {
    final src = File(p.join(dir.path, 'src.jpg'))..writeAsBytesSync(fakeJpeg(2000));
    final sha = await SyncClient.sha256OfFile(src);
    await client.upload(src, name: 'a.jpg', sha256: sha);
    final r2 = await client.upload(src, name: 'a.jpg', sha256: sha);
    expect(r2['duplicate'], isTrue);
    final copies = dir.listSync(recursive: true).whereType<File>().where((f) => p.basename(f.path).startsWith('a'));
    expect(copies.length, 1);
  });

  test('nombre malicioso no escapa de la carpeta destino', () async {
    final src = File(p.join(dir.path, 'src.jpg'))..writeAsBytesSync(fakeJpeg(1200));
    final sha = await SyncClient.sha256OfFile(src);
    final r = await client.upload(src, name: '..\\..\\..\\Windows\\evil.jpg', sha256: sha);
    expect(p.isWithin(dir.path, r['path'] as String), isTrue);
  });

  test('sin carpeta destino configurada → error claro', () async {
    await host.ledger!.close();
    host.ledger = null;
    final src = File(p.join(dir.path, 'src.jpg'))..writeAsBytesSync(fakeJpeg(1200));
    final sha = await SyncClient.sha256OfFile(src);
    await expectLater(client.upload(src, name: 'a.jpg', sha256: sha), throwsA(isA<SyncException>().having((e) => e.message, 'msg', contains('carpeta'))));
  });

  test('10 subidas simultáneas', () async {
    final futures = <Future>[];
    for (var i = 0; i < 10; i++) {
      final src = File(p.join(dir.path, 'c$i.jpg'))..writeAsBytesSync(fakeJpeg(3000 + i, i));
      futures.add(SyncClient.sha256OfFile(src).then((sha) => client.upload(src, name: 'c$i.jpg', sha256: sha)));
    }
    await Future.wait(futures);
    expect(host.received.length, 10);
  });

  test('IP caída en el QR: usa la siguiente IP que responda', () async {
    final c = SyncClient(PairingInfo(pcName: 'x', hosts: ['10.255.255.1', '127.0.0.1'], port: port, token: host.token), timeout: const Duration(seconds: 2));
    final s = await c.status();
    expect(s, isA<Map>());
    expect(c.currentHost, '127.0.0.1');
    c.close();
  });

  test('servidor apagado → error amigable, no excepción rara', () async {
    await server.stop();
    final c = SyncClient(PairingInfo(pcName: 'x', hosts: ['127.0.0.1'], port: port, token: host.token), timeout: const Duration(seconds: 1));
    await expectLater(c.status(), throwsA(isA<SyncException>()));
    c.close();
  });

  test('descubrimiento UDP responde solo al token correcto', () async {
    await server.stop();
    server = SyncServer(host);
    await server.start(port: 0, discovery: true);
    // En algunas redes/CI el broadcast está bloqueado; solo verificamos que no falle.
    final found = await SyncClient.discover(host.token, timeout: const Duration(seconds: 2));
    if (found != null) expect(found.$2, server.port);
    final wrong = await SyncClient.discover('otro-token-cualquiera-123', timeout: const Duration(seconds: 2));
    expect(wrong, isNull);
  });

  group('Ver la biblioteca de la laptop desde el celular (miles de fotos)', () {
    Future<(int, List<int>)> get(String path, Map<String, String> q) async {
      final http = HttpClient();
      try {
        final req = await http.getUrl(await client.fileUri(path, q));
        client.authHeaders.forEach(req.headers.set);
        final res = await req.close();
        final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
        return (res.statusCode, bytes);
      } finally {
        http.close(force: true);
      }
    }

    test('3000 fotos: lista en páginas y no se vuelve a bajar si no cambió', () async {
      for (var i = 0; i < 3000; i++) {
        final f = File('${dir.path}/2022/${(i % 12 + 1).toString().padLeft(2, '0')}/f$i.jpg');
        f.parent.createSync(recursive: true);
        f.writeAsBytesSync(fakeJpeg(64, i));
      }
      host.library = LibraryIndex(dir.path, maxAge: const Duration(minutes: 5));
      final sw = Stopwatch()..start();
      final p1 = await client.library(offset: 0, limit: 2000);
      final p2 = await client.library(offset: 2000, limit: 2000);
      expect(p1['total'], 3000);
      expect((p1['items'] as List).length + (p2['items'] as List).length, 3000);
      final rev = p1['rev'] as String;
      expect(rev, isNotEmpty);
      // Segunda visita: la laptop dice "sin cambios" y no manda 3000 elementos otra vez
      final again = await client.library(rev: rev);
      expect(again['unchanged'], isTrue);
      expect(again['items'], isNull);
      // Llega una foto nueva → cambia
      File('${dir.path}/2022/nueva.jpg').writeAsBytesSync(fakeJpeg(80, 9999));
      host.library!.invalidate();
      final changed = await client.library(rev: rev);
      expect(changed['unchanged'], isNot(true));
      expect(changed['total'], 3001);
      expect(sw.elapsed, lessThan(const Duration(seconds: 30)));
    });

    test('miniaturas de VIDEOS y uso del motor nativo primero', () async {
      final calls = <String>[];
      host.thumbnails = ThumbnailService(dir.path, native: (path, side) async {
        calls.add('${p.basename(path)}@$side');
        final im = img.Image(width: side, height: side * 9 ~/ 16);
        return img.encodeJpg(im);
      });
      File('${dir.path}/2023/clip.mp4')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, ...List.filled(300, 1)]);
      File('${dir.path}/2023/foto.jpg').writeAsBytesSync(fakeJpeg(200, 1));
      final items = await host.library!.items();
      final video = items.firstWhere((e) => e.name == 'clip.mp4');
      final (code, bytes) = await get('/api/thumb', {'id': video.id});
      expect(code, 200);
      expect(img.decodeJpg(Uint8List.fromList(bytes))!.width, 360);
      // Segunda vez: sale de la caché del disco, sin volver a generarla
      await get('/api/thumb', {'id': video.id});
      expect(calls.where((c) => c.startsWith('clip.mp4')).length, 1);
      // Vista grande para el visor
      final photo = items.firstWhere((e) => e.name == 'foto.jpg');
      final (c2, _) = await get('/api/preview', {'id': photo.id});
      expect(c2, 200);
      expect(calls, contains('foto.jpg@1920'));
    });

    test('sin motor nativo: la vista grande de una foto enorme se reduce a 1920 px', () async {
      final big = img.Image(width: 4000, height: 3000);
      img.fill(big, color: img.ColorRgb8(10, 120, 200));
      File('${dir.path}/2024/grande.jpg')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(img.encodeJpg(big));
      final it = (await host.library!.items()).firstWhere((e) => e.name == 'grande.jpg');
      final (code, bytes) = await get('/api/preview', {'id': it.id});
      expect(code, 200);
      final d = img.decodeJpg(Uint8List.fromList(bytes))!;
      expect(d.width, 1920);
      expect(bytes.length, lessThan(File('${dir.path}/2024/grande.jpg').lengthSync()));
    });

    test('preparar miniaturas en segundo plano: todas quedan listas', () async {
      for (var i = 0; i < 40; i++) {
        File('${dir.path}/2021/w$i.jpg')
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(img.encodeJpg(img.Image(width: 400 + i, height: 300)));
      }
      final th = ThumbnailService(dir.path);
      final lib = host.library!;
      final files = [for (final it in await lib.items()) lib.resolve(it.id)].whereType<File>().toList();
      await th.warmUp(files);
      expect(th.warmed, 40);
      final cached = Directory('${dir.path}/${Ledger.folderName}/miniaturas').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jpg'));
      expect(cached.length, 40);
    });
  });
}
