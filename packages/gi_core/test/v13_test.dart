import 'dart:io';

import 'package:gi_core/gi_core.dart';
import 'package:test/test.dart';

import 'sync_test.dart' show FakeHost;
import 'test_helpers.dart';

void main() {
  group('Migrar solo las fotos seleccionadas', () {
    late Directory dir;
    late Ledger ledger;
    late FakeCloud cloud;

    setUp(() async {
      dir = await tempDir('sel');
      ledger = await Ledger.open(dir.path);
      cloud = FakeCloud();
      for (var i = 0; i < 6; i++) {
        cloud.add('s$i', fakeJpeg(600, i));
      }
    });
    tearDown(() async {
      await ledger.close();
      await dir.delete(recursive: true);
    });

    MigrationEngine engine([DeleteMode m = DeleteMode.trash]) =>
        MigrationEngine(source: cloud, ledger: ledger, layout: DestinationLayout(dir.path, FolderLayout.yearMonth), deleteMode: m);

    test('solo migra las elegidas y avisa cuántas', () async {
      final e = engine();
      await e.start(only: [const CloudItem(id: 's1', deleteKey: 'dk_s1'), const CloudItem(id: 's4', deleteKey: 'dk_s4')]);
      expect(e.snapshot.state, EngineState.finished);
      expect(e.snapshot.message, contains('2 foto(s)'));
      expect(cloud.trashed, {'s1', 's4'});
      expect(e.isMigrated('s1'), isTrue);
      expect(e.isMigrated('s0'), isFalse);
      await e.dispose();
    });

    test('no repite las ya migradas', () async {
      final e = engine(DeleteMode.keep);
      await e.start(only: [const CloudItem(id: 's2', deleteKey: 'dk_s2')]);
      final d = cloud.downloads;
      await e.start(only: [const CloudItem(id: 's2', deleteKey: 'dk_s2')]);
      expect(cloud.downloads, d);
      await e.dispose();
    });

    test('nunca borra si la descarga falla', () async {
      cloud.failingDownload.add('s3');
      final e = engine();
      await e.start(only: [const CloudItem(id: 's3', deleteKey: 'dk_s3')]);
      expect(cloud.trashed, isEmpty);
      await e.dispose();
    });
  });

  group('Servidor: Mis fotos de Google y código cambiado', () {
    late Directory dir;
    late FakeHost host;
    late SyncServer server;
    late int port;
    final unauthorized = <String>[];

    setUp(() async {
      dir = await tempDir('cloudsrv');
      host = FakeHost();
      host.destination = DestinationLayout(dir.path, FolderLayout.yearMonth);
      host.ledger = await Ledger.open(dir.path);
      server = SyncServer(host)..onUnauthorized = unauthorized.add;
      port = await server.start(port: 0, discovery: false);
    });
    tearDown(() async {
      await server.stop();
      await host.ledger?.close();
      await dir.delete(recursive: true);
      unauthorized.clear();
    });

    SyncClient client([String? token]) => SyncClient(PairingInfo(pcName: 'x', hosts: ['127.0.0.1'], port: port, token: token ?? host.token));

    test('lista por páginas, miniatura y migrar seleccionadas', () async {
      host.cloudPages[null] = {
        'items': [
          {'id': 'a', 'taken': 1, 'video': false, 'done': true},
          {'id': 'b', 'taken': 2, 'video': true, 'done': false},
        ],
        'next': 'p2',
        'state': 'loggedIn',
      };
      host.cloudPages['p2'] = {'items': [], 'next': null, 'state': 'loggedIn'};
      host.cloudThumbs['a'] = fakeJpeg(300);
      final c = client();
      final page = await c.cloudList();
      expect((page['items'] as List).length, 2);
      expect(page['next'], 'p2');
      expect((await c.cloudList(cursor: 'p2'))['items'], isEmpty);
      // miniatura
      final http = HttpClient();
      final req = await http.getUrl((await c.fileUri('/api/cloud/thumb', {'id': 'a'})));
      c.authHeaders.forEach(req.headers.set);
      final res = await req.close();
      expect(res.statusCode, 200);
      expect(res.headers.contentType!.mimeType, 'image/jpeg');
      await res.drain<void>();
      http.close();
      // migrar
      await c.migrateSelected(['b', 'c']);
      expect(host.migratedIds, ['b', 'c']);
      c.close();
    });

    test('migrar sin fotos → error claro; error del host se informa', () async {
      final c = client();
      await expectLater(c.migrateSelected([]), throwsA(isA<SyncException>().having((e) => e.message, 'm', contains('No elegiste'))));
      host.migrateError = 'Primero conecta Google Fotos';
      await expectLater(c.migrateSelected(['x']), throwsA(isA<SyncException>().having((e) => e.message, 'm', contains('conecta Google'))));
      c.close();
    });

    test('código viejo: 401 con aviso de volver a escanear y la laptop se entera', () async {
      final c = client('codigo-viejo-1234567890xx');
      await expectLater(
        c.status(),
        throwsA(isA<SyncException>().having((e) => e.statusCode, 'code', 401).having((e) => e.message, 'msg', contains('Vuelve a escanear'))),
      );
      expect(unauthorized, isNotEmpty);
      expect(unauthorized.first, '127.0.0.1');
      c.close();
    });
  
    test('asistente de limpieza desde el celular: analizar y liberar', () async {
      final c = client();
      await c.cleanupScan();
      await c.cleanupClean();
      expect(host.cleanupCalls, ['scan', 'clean']);
      host.cleanupError = 'Primero conecta Google Fotos';
      await expectLater(c.cleanupScan(), throwsA(isA<SyncException>().having((e) => e.message, 'm', contains('conecta Google'))));
      c.close();
    });
});
}
