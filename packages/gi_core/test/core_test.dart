import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('PairingInfo (QR)', () {
    test('codifica y decodifica', () {
      final token = PairingInfo.generateToken();
      final info = PairingInfo(pcName: 'Laptop', hosts: ['192.168.1.5', '10.0.0.2'], port: 47810, token: token);
      final back = PairingInfo.tryDecode(info.encode())!;
      expect(back.pcName, 'Laptop');
      expect(back.hosts, ['192.168.1.5', '10.0.0.2']);
      expect(back.port, 47810);
      expect(back.token, token);
    });

    test('rechaza QR ajenos o dañados', () {
      for (final bad in [
        null,
        '',
        'hola',
        'https://google.com',
        '{"app":"otra","v":1,"hosts":["1.1.1.1"],"port":1,"token":"aaaaaaaaaaaaaaaaaaaa"}',
        '{"app":"galeria-infinite","v":99,"hosts":["1.1.1.1"],"port":1,"token":"aaaaaaaaaaaaaaaaaaaa"}',
        '{"app":"galeria-infinite","v":1,"hosts":[],"port":1,"token":"aaaaaaaaaaaaaaaaaaaa"}',
        '{"app":"galeria-infinite","v":1,"hosts":["1.1.1.1"],"port":70000,"token":"aaaaaaaaaaaaaaaaaaaa"}',
        '{"app":"galeria-infinite","v":1,"hosts":["1.1.1.1"],"port":1,"token":"corto"}',
        '[1,2,3]',
        'x' * 5000,
      ]) {
        expect(PairingInfo.tryDecode(bad), isNull, reason: 'debería rechazar: $bad');
      }
    });

    test('código manual (sin cámara)', () {
      final info = PairingInfo(pcName: 'L', hosts: ['192.168.1.5', '10.0.0.2'], port: 47810, token: PairingInfo.generateToken());
      final back = PairingInfo.tryDecode('  ${info.encodeManual()}  ')!;
      expect(back.hosts, info.hosts);
      expect(back.port, 47810);
      expect(back.token, info.token);
      expect(PairingInfo.tryDecode('gi:1.2.3.4:80:${info.token}'), isNotNull);
      for (final bad in ['GI:', 'GI:1.2.3.4:80', 'GI:1.2.3.4:x:${info.token}', 'GI:1.2.3.4:80:corto', 'GI:a b:80:${info.token}']) {
        expect(PairingInfo.tryDecode(bad), isNull, reason: bad);
      }
    });

    test('tokens aleatorios distintos y largos', () {
      final a = PairingInfo.generateToken();
      final b = PairingInfo.generateToken();
      expect(a, isNot(b));
      expect(a.length, greaterThanOrEqualTo(30));
    });
  });

  group('MediaVerifier', () {
    late Directory dir;
    setUp(() async => dir = await tempDir('verify'));
    tearDown(() async => dir.delete(recursive: true));

    test('detecta formatos por firma', () {
      expect(MediaVerifier.sniffFormat(fakeJpeg()), 'jpeg');
      expect(MediaVerifier.sniffFormat(fakeMp4()), 'isobmff');
      expect(MediaVerifier.sniffFormat(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0])), 'png');
      final heic = Uint8List(32)..setAll(4, 'ftypheic'.codeUnits);
      expect(MediaVerifier.sniffFormat(heic), 'heif');
      expect(MediaVerifier.sniffFormat(Uint8List.fromList('<html>'.codeUnits)), isNull);
      expect(MediaVerifier.sniffFormat(Uint8List(0)), isNull);
      expect(MediaVerifier.sniffFormat(Uint8List.fromList([0xFF])), isNull);
    });

    test('verifica tamaño, hash y formato', () async {
      final f = File(p.join(dir.path, 'a.jpg'));
      await f.writeAsBytes(fakeJpeg(1000));
      final ok = await MediaVerifier.verifyFile(f, expectedSize: 1000);
      expect(ok.ok, isTrue);
      expect(ok.sha256, hasLength(64));
      expect((await MediaVerifier.verifyFile(f, expectedSize: 999)).ok, isFalse);
      expect((await MediaVerifier.verifyFile(f, expectedSha256: 'a' * 64)).ok, isFalse);
      expect((await MediaVerifier.verifyFile(f, expectedSha256: ok.sha256)).ok, isTrue);
    });

    test('rechaza vacío, inexistente y páginas HTML (sesión expirada)', () async {
      final empty = File(p.join(dir.path, 'e.jpg'))..writeAsBytesSync([]);
      expect((await MediaVerifier.verifyFile(empty)).ok, isFalse);
      expect((await MediaVerifier.verifyFile(File(p.join(dir.path, 'no.jpg')))).ok, isFalse);
      final html = File(p.join(dir.path, 'login.jpg'))..writeAsStringSync('<!DOCTYPE html><html>Inicia sesión</html>');
      expect((await MediaVerifier.verifyFile(html)).ok, isFalse);
    });

    test('clasifica extensiones', () {
      expect(MediaVerifier.kindOf('IMG.JPG'), MediaKind.image);
      expect(MediaVerifier.kindOf('v.mov'), MediaKind.video);
      expect(MediaVerifier.kindOf('doc.pdf'), MediaKind.unknown);
      expect(MediaVerifier.kindOf('sinextension'), MediaKind.unknown);
      expect(MediaVerifier.extensionOf('a.'), '');
    });
  });

  group('DestinationLayout', () {
    late Directory dir;
    setUp(() async => dir = await tempDir('layout'));
    tearDown(() async => dir.delete(recursive: true));

    test('Año/Mes en español', () {
      final l = DestinationLayout(dir.path, FolderLayout.yearMonth);
      expect(l.relativeFolder(DateTime(2024, 3, 9)), p.join('2024', '03-Marzo'));
      expect(l.relativeFolder(DateTime(2020, 12, 31)), p.join('2020', '12-Diciembre'));
      expect(l.relativeFolder(null), 'Sin fecha');
      expect(DestinationLayout(dir.path, FolderLayout.flat).relativeFolder(DateTime(2024)), '');
    });

    test('limpia nombres inválidos de Windows', () {
      expect(DestinationLayout.sanitizeFileName('a:b*c?.jpg'), 'a_b_c_.jpg');
      expect(DestinationLayout.sanitizeFileName('../../etc/passwd'), 'passwd');
      expect(DestinationLayout.sanitizeFileName('..\\..\\win.ini'), 'win.ini');
      expect(DestinationLayout.sanitizeFileName('CON.jpg'), '_CON.jpg');
      expect(DestinationLayout.sanitizeFileName(''), 'archivo');
      expect(DestinationLayout.sanitizeFileName('foto. '), 'foto');
      expect(DestinationLayout.sanitizeFileName('${'x' * 300}.jpg').length, lessThanOrEqualTo(180));
    });

    test('nunca sobrescribe: agrega (1), (2)', () async {
      final l = DestinationLayout(dir.path, FolderLayout.yearMonth);
      final d = DateTime(2022, 1, 1);
      final a = await l.uniqueTarget('IMG.jpg', d);
      await a.writeAsString('1');
      final b = await l.uniqueTarget('IMG.jpg', d);
      await b.writeAsString('2');
      final c = await l.uniqueTarget('IMG.jpg', d);
      expect(p.basename(a.path), 'IMG.jpg');
      expect(p.basename(b.path), 'IMG (1).jpg');
      expect(p.basename(c.path), 'IMG (2).jpg');
    });
  });

  group('Fecha desde el nombre del archivo', () {
    test('formatos comunes de cámaras y apps', () {
      expect(dateFromFileName('IMG_20240315_142233.jpg'), DateTime(2024, 3, 15, 14, 22, 33));
      expect(dateFromFileName('PXL_20231201_101010123.mp4'), DateTime(2023, 12, 1, 10, 10, 10));
      expect(dateFromFileName('Screenshot_2022-07-04-10-11-12.png'), DateTime(2022, 7, 4, 10, 11, 12));
      expect(dateFromFileName('VID-20200101-WA0001.mp4'), DateTime(2020, 1, 1));
      expect(dateFromFileName('20191231_235959.jpg'), DateTime(2019, 12, 31, 23, 59, 59));
    });
    test('rechaza fechas imposibles o ausentes', () {
      expect(dateFromFileName('IMG_20240100_120000.jpg'), isNull);
      expect(dateFromFileName('IMG_20230230_120000.jpg'), isNull);
      expect(dateFromFileName('foto.jpg'), isNull);
      expect(dateFromFileName('IMG_1234.jpg'), isNull);
      expect(dateFromFileName('IMG_29991231.jpg'), isNull);
    });
  });

  group('Ledger (avance guardado)', () {
    late Directory dir;
    setUp(() async => dir = await tempDir('ledger'));
    tearDown(() async => dir.delete(recursive: true));

    test('persiste y recupera tras reabrir', () async {
      var l = await Ledger.open(dir.path);
      await l.record(LedgerRecord(id: 'gp:1', status: ItemStatus.saved, time: DateTime.now(), sha256: 'h1', size: 10, key: 'k1'));
      await l.record(LedgerRecord(id: 'gp:1', status: ItemStatus.deleted, time: DateTime.now(), sha256: 'h1', size: 10));
      await l.record(LedgerRecord(id: 'gp:2', status: ItemStatus.failed, time: DateTime.now(), attempts: 2));
      await l.close();
      l = await Ledger.open(dir.path);
      expect(l.isFinished('gp:1'), isTrue);
      expect(l.isFinished('gp:2'), isFalse);
      expect(l['gp:2']!.attempts, 2);
      expect(l.findBySha('h1'), isNotNull);
      expect(l.totalBytesSaved, 10);
      await l.close();
    });

    test('tolera líneas dañadas por un corte de luz', () async {
      final file = File(Ledger.pathFor(dir.path));
      await file.parent.create(recursive: true);
      await file.writeAsString('{"id":"gp:1","s":"deleted","t":"2024-01-01T00:00:00Z"}\n{"id":"gp:2","s":"sav');
      final l = await Ledger.open(dir.path);
      expect(l.isFinished('gp:1'), isTrue);
      expect(l['gp:2'], isNull);
      await l.record(LedgerRecord(id: 'gp:3', status: ItemStatus.deleted, time: DateTime.now()));
      await l.close();
      final l2 = await Ledger.open(dir.path);
      expect(l2.isFinished('gp:3'), isTrue, reason: 'el registro tras la línea dañada debe leerse');
      await l2.close();
    });
  });

  group('MigrationEngine', () {
    late Directory dir;
    late Ledger ledger;
    late FakeCloud cloud;

    setUp(() async {
      dir = await tempDir('engine');
      ledger = await Ledger.open(dir.path);
      cloud = FakeCloud();
    });
    tearDown(() async {
      await ledger.close();
      await dir.delete(recursive: true);
    });

    MigrationEngine engine({DeleteMode mode = DeleteMode.trash, Future<int?> Function()? free}) =>
        MigrationEngine(source: cloud, ledger: ledger, layout: DestinationLayout(dir.path, FolderLayout.yearMonth), deleteMode: mode, freeBytes: free);

    test('migra todo, verifica y luego borra (papelera)', () async {
      for (var i = 0; i < 7; i++) {
        cloud.add('m$i', fakeJpeg(1500 + i, i), date: DateTime(2021, i + 1, 3));
      }
      final e = engine();
      await e.start();
      expect(e.snapshot.state, EngineState.finished);
      expect(e.snapshot.migrated, 7);
      expect(cloud.visible, isEmpty);
      expect(cloud.purged, isEmpty);
      for (var i = 0; i < 7; i++) {
        final f = File(p.join(dir.path, '2021', '${(i + 1).toString().padLeft(2, '0')}-${DestinationLayout.monthNames[i]}', 'm$i.jpg'));
        expect(await f.exists(), isTrue, reason: f.path);
        expect(await f.readAsBytes(), cloud.files['m$i']);
      }
      // Orden correcto: siempre descarga antes de borrar
      for (var i = 0; i < 7; i++) {
        expect(cloud.callLog.indexOf('download:m$i'), lessThan(cloud.callLog.indexOf('trash:m$i')));
      }
      await e.dispose();
    });

    test('modo permanente: papelera + borrado definitivo', () async {
      cloud.add('a', fakeJpeg());
      cloud.add('b', fakeMp4(), name: 'video.mp4');
      final e = engine(mode: DeleteMode.permanent);
      await e.start();
      expect(cloud.purged, {'a', 'b'});
      await e.dispose();
    });

    test('modo permanente sin capacidad: no borra nada y avisa', () async {
      cloud.permanentAvailable = false;
      cloud.add('a', fakeJpeg());
      final e = engine(mode: DeleteMode.permanent);
      await e.start();
      expect(cloud.purged, isEmpty);
      expect(e.snapshot.failed, greaterThan(0));
      // La copia local sí quedó guardada y marcada como "saved" para reintentar
      expect(ledger['gp:a']!.status, ItemStatus.saved);
      await e.dispose();
    });

    test('NUNCA borra si la descarga está corrupta', () async {
      cloud.add('ok', fakeJpeg(1000, 1));
      cloud.add('bad', fakeJpeg(1000, 2));
      cloud.corruptDownload.add('bad');
      final e = engine();
      await e.start();
      expect(cloud.trashed, contains('ok'));
      expect(cloud.trashed, isNot(contains('bad')));
      expect(ledger['gp:bad']!.status, ItemStatus.failed);
      expect(e.snapshot.failed, greaterThanOrEqualTo(1));
      // No quedan temporales
      final tmp = Directory(p.join(dir.path, Ledger.folderName, 'tmp'));
      expect(tmp.listSync(), isEmpty);
      await e.dispose();
    });

    test('NUNCA borra si falla la red al descargar', () async {
      cloud.add('x', fakeJpeg());
      cloud.failingDownload.add('x');
      final e = engine();
      await e.start();
      expect(cloud.trashed, isEmpty);
      await e.dispose();
    });

    test('reintenta un elemento como máximo N veces por pasada, no se cuelga y NO dice "todas"', () async {
      cloud.add('x', fakeJpeg());
      cloud.failingDownload.add('x');
      final e = engine();
      await e.start();
      expect(ledger['gp:x']!.attempts, 3);
      expect(e.snapshot.state, EngineState.finished);
      expect(e.snapshot.remaining, 1);
      expect(e.snapshot.message, contains('Quedan 1 foto'));
      expect(e.snapshot.message, isNot(contains('Todas tus fotos')));
      // La próxima ejecución la vuelve a intentar (antes quedaba saltada para siempre)
      cloud.failingDownload.clear();
      await e.start();
      expect(ledger.isFinished('gp:x'), isTrue);
      expect(e.snapshot.remaining, 0);
      expect(e.snapshot.message, contains('Todas tus fotos'));
      await e.dispose();
    });

    test('demasiados errores seguidos: se detiene con mensaje', () async {
      for (var i = 0; i < 12; i++) {
        cloud.add('f$i', fakeJpeg(800, i));
        cloud.failingDownload.add('f$i');
      }
      final e = engine();
      await e.start();
      expect(e.snapshot.state, EngineState.error);
      expect(e.snapshot.message, contains('errores seguidos'));
      expect(cloud.trashed, isEmpty);
      await e.dispose();
    });

    test('sesión expirada: pide iniciar sesión y conserva el avance', () async {
      for (var i = 0; i < 5; i++) {
        cloud.add('s$i', fakeJpeg(900, i));
      }
      cloud.authFailAfter = 2;
      final e = engine();
      await e.start();
      expect(e.snapshot.state, EngineState.needsLogin);
      expect(cloud.trashed.length, 2);
      cloud.authFailAfter = null;
      await e.start();
      expect(e.snapshot.state, EngineState.finished);
      expect(cloud.visible, isEmpty);
      await e.dispose();
    });

    test('pausa y reanuda sin repetir lo hecho', () async {
      for (var i = 0; i < 9; i++) {
        cloud.add('p$i', fakeJpeg(700, i));
      }
      late MigrationEngine e;
      cloud.beforeDownload = (id) {
        if (id == 'p4') e.pause();
      };
      e = engine();
      await e.start();
      expect(e.snapshot.state, EngineState.paused);
      final doneBefore = cloud.trashed.length;
      expect(doneBefore, inInclusiveRange(4, 5));
      cloud.beforeDownload = null;
      final downloadsBefore = cloud.downloads;
      await e.start();
      expect(e.snapshot.state, EngineState.finished);
      expect(cloud.visible, isEmpty);
      // No volvió a descargar lo que ya estaba hecho
      expect(cloud.downloads - downloadsBefore, 9 - doneBefore);
      await e.dispose();
    });

    test('interrupción entre guardar y borrar: al reabrir termina el borrado', () async {
      cloud.add('z', fakeJpeg());
      cloud.failingTrash.add('z');
      var e = engine();
      await e.start();
      expect(ledger['gp:z']!.status, ItemStatus.saved);
      expect(cloud.visible, ['z']);
      await e.dispose();
      // "Reinicio" del programa
      await ledger.close();
      ledger = await Ledger.open(dir.path);
      cloud.failingTrash.clear();
      e = engine();
      await e.start();
      expect(ledger['gp:z']!.status, ItemStatus.deleted);
      expect(cloud.visible, isEmpty);
      expect(cloud.downloads, 1, reason: 'no debe volver a descargar');
      await e.dispose();
    });

    test('si la copia local fue alterada, NO termina el borrado pendiente', () async {
      cloud.add('z', fakeJpeg());
      cloud.failingTrash.add('z');
      var e = engine();
      await e.start();
      final path = ledger['gp:z']!.path!;
      await File(path).writeAsBytes(fakeJpeg(50, 99));
      await e.dispose();
      cloud.failingTrash.clear();
      cloud.order.clear(); // ya no se lista
      e = engine();
      await e.start();
      expect(cloud.trashed, isEmpty);
      expect(ledger['gp:z']!.status, ItemStatus.failed);
      await e.dispose();
    });

    test('omite fotos compartidas por otras personas', () async {
      cloud.add('mia', fakeJpeg());
      cloud.add('ajena', fakeJpeg(900, 5));
      cloud.notOwned.add('ajena');
      final e = engine();
      await e.start();
      expect(cloud.trashed, {'mia'});
      expect(ledger['gp:ajena']!.status, ItemStatus.skipped);
      await e.dispose();
    });

    test('sin espacio en disco: se detiene sin borrar', () async {
      cloud.add('a', fakeJpeg());
      final e = engine(free: () async => 10);
      await e.start();
      expect(cloud.trashed, isEmpty);
      expect(e.snapshot.message, contains('Espacio insuficiente'));
      await e.dispose();
    });

    test('nombres repetidos no se pisan', () async {
      cloud.add('a', fakeJpeg(600, 1), name: 'IMG_0001.jpg');
      cloud.add('b', fakeJpeg(600, 2), name: 'IMG_0001.jpg');
      final e = engine();
      await e.start();
      final folder = Directory(p.join(dir.path, '2023', '05-Mayo'));
      final names = folder.listSync().map((f) => p.basename(f.path)).toSet();
      expect(names, {'IMG_0001.jpg', 'IMG_0001 (1).jpg'});
      await e.dispose();
    });

    test('start() dos veces seguidas no duplica trabajo', () async {
      for (var i = 0; i < 4; i++) {
        cloud.add('d$i', fakeJpeg(500, i));
      }
      final e = engine();
      final a = e.start();
      final b = e.start();
      await Future.wait([a, b]);
      expect(cloud.downloads, 4);
      await e.dispose();
    });

    test('pause() sin estar corriendo no falla', () async {
      final e = engine();
      e.pause();
      await e.start();
      expect(e.snapshot.state, EngineState.finished);
      await e.dispose();
    });

    test('estrés: 300 fotos en páginas de 50', () async {
      cloud.pageSize = 50;
      final rnd = Random(7);
      for (var i = 0; i < 300; i++) {
        cloud.add('s$i', fakeJpeg(200 + rnd.nextInt(500), i), date: DateTime(2015 + rnd.nextInt(10), 1 + rnd.nextInt(12), 1));
      }
      final e = engine();
      await e.start();
      expect(e.snapshot.migrated, 300);
      expect(cloud.visible, isEmpty);
      expect(ledger.count(ItemStatus.deleted), 300);
      await e.dispose();
    });
  });
}
