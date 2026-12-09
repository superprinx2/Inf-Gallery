import 'dart:io';

import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  late Directory dir;
  late Ledger ledger;
  late FakeCloud cloud;
  late LibraryIndex library;

  setUp(() async {
    dir = await tempDir('cleanup');
    ledger = await Ledger.open(dir.path);
    cloud = FakeCloud(pageSize: 3);
    library = LibraryIndex(dir.path, maxAge: Duration.zero);
    // En la nube: 6 fotos
    for (var i = 0; i < 6; i++) {
      cloud.add('c$i', fakeJpeg(900 + i, i), name: 'IMG_$i.jpg');
    }
    // c0: migrada con "solo copiar" (registro)
    final f0 = File(p.join(dir.path, '2023', '05-Mayo', 'IMG_0.jpg'))..createSync(recursive: true);
    f0.writeAsBytesSync(cloud.files['c0']!);
    await ledger.record(LedgerRecord(id: 'gp:c0', status: ItemStatus.kept, time: DateTime.now(), name: 'IMG_0.jpg', path: f0.path, size: cloud.files['c0']!.length, key: 'dk_c0'));
    // c2 y c4: copiadas a la laptop por otro camino (mismo nombre y tamaño)
    for (final i in [2, 4]) {
      File(p.join(dir.path, 'del_celular', 'IMG_$i.jpg'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(cloud.files['c$i']!);
    }
    // c5: mismo nombre pero distinto tamaño → NO es la misma foto
    File(p.join(dir.path, 'otra', 'IMG_5.jpg'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(fakeJpeg(100, 77));
  });

  tearDown(() async {
    await ledger.close();
    await dir.delete(recursive: true);
  });

  CleanupAssistant assistant([DeleteMode m = DeleteMode.trash]) => CleanupAssistant(source: cloud, ledger: ledger, library: library, deleteMode: m);

  test('analizar: reconoce por registro y por nombre+tamaño, sin borrar nada', () async {
    final a = assistant();
    await a.scan();
    expect(a.snapshot.state, CleanupState.ready);
    expect(a.snapshot.scanned, 6);
    expect(a.matches.map((m) => m.cloud.id).toSet(), {'c0', 'c2', 'c4'});
    expect(a.matches.firstWhere((m) => m.cloud.id == 'c0').reason, 'registro');
    expect(a.matches.firstWhere((m) => m.cloud.id == 'c2').reason, 'nombre+tamaño');
    expect(a.snapshot.matchedBytes, greaterThan(0));
    expect(cloud.trashed, isEmpty, reason: 'analizar nunca borra');
    await a.dispose();
  });

  test('nada en la laptop todavía: lo dice claro y sugiere continuar la migración (no "no hay fotos")', () async {
    final empty = await tempDir('cleanup_vacia');
    final a = CleanupAssistant(source: cloud, ledger: ledger, library: LibraryIndex(empty.path, maxAge: Duration.zero), deleteMode: DeleteMode.trash);
    await a.scan();
    expect(a.snapshot.scanned, 6);
    expect(a.matches.where((m) => m.reason != 'registro'), isEmpty);
    await a.dispose();
    await empty.delete(recursive: true);
    // Sin registro ni archivos: ninguna coincide
    final dir2 = await tempDir('cleanup_vacia2');
    final l2 = await Ledger.open(dir2.path);
    final b = CleanupAssistant(source: cloud, ledger: l2, library: LibraryIndex(dir2.path, maxAge: Duration.zero), deleteMode: DeleteMode.trash);
    await b.scan();
    expect(b.snapshot.matched, 0);
    expect(b.snapshot.message, contains('Tienes 6 foto(s) en total: 0 ya están'));
    expect(b.snapshot.message, contains('Continuar la migración'));
    await b.dispose();
    await l2.close();
    await dir2.delete(recursive: true);
  });

  test('liberar: borra solo las que están en la laptop y lo registra', () async {
    final a = assistant();
    await a.scan();
    await a.clean();
    expect(a.snapshot.state, CleanupState.done);
    expect(cloud.trashed, {'c0', 'c2', 'c4'});
    expect(ledger['gp:c2']!.status, ItemStatus.deleted);
    expect(a.snapshot.message, contains('3 foto(s) enviadas a la papelera'));
    // Un segundo análisis ya no las encuentra
    await a.scan();
    expect(a.matches, isEmpty);
    await a.dispose();
  });

  test('NUNCA borra si la copia de la laptop está dañada', () async {
    final a = assistant();
    await a.scan();
    File(p.join(dir.path, 'del_celular', 'IMG_2.jpg')).writeAsBytesSync(fakeJpeg(10, 5));
    await a.clean();
    expect(cloud.trashed, isNot(contains('c2')));
    expect(cloud.trashed, containsAll(['c0', 'c4']));
    expect(a.snapshot.failed, 1);
    await a.dispose();
  });

  test('borrado permanente usa lo aprendido', () async {
    final a = assistant(DeleteMode.permanent);
    await a.scan();
    await a.clean();
    expect(cloud.purged, {'c0', 'c2', 'c4'});
    await a.dispose();
  });

  test('modo "solo copiar" o permanente sin aprender: explica y no borra', () async {
    final a = assistant(DeleteMode.keep);
    await a.scan();
    await a.clean();
    expect(a.snapshot.state, CleanupState.error);
    expect(a.snapshot.message, contains('papelera'));
    cloud.permanentAvailable = false;
    a.deleteMode = DeleteMode.permanent;
    await a.clean();
    expect(a.snapshot.message, contains('papelera'));
    expect(cloud.trashed, isEmpty);
    await a.dispose();
  });

  test('sesión de Google vencida: pide iniciar sesión', () async {
    final a = assistant();
    await a.scan();
    cloud.failingTrash.clear();
    final orig = cloud.trash;
    expect(orig, isNotNull);
    cloud.authFailAfter = 0;
    // la sesión vence al listar
    final b = CleanupAssistant(source: _AuthFailCloud(), ledger: ledger, library: library);
    await b.scan();
    expect(b.snapshot.state, CleanupState.needsLogin);
    await a.dispose();
    await b.dispose();
  });
  test('el conteo dice cuántas faltan bajar y ofrece continuar aunque ya haya algunas en la laptop', () async {
    final a = assistant();
    await a.scan();
    expect(a.snapshot.scanned, 6);
    expect(a.snapshot.matched, 3);
    expect(a.snapshot.missing, 3, reason: 'c1, c3 y c5 no están en la laptop');
    expect(a.snapshot.message, contains('faltan 3 por bajar'));
    await a.dispose();
  });

  test('una foto "borrada" que sigue en Google se ofrece para borrarla otra vez', () async {
    final f = File(p.join(dir.path, '2023', 'IMG_1.jpg'))..createSync(recursive: true);
    f.writeAsBytesSync(cloud.files['c1']!);
    await ledger.record(LedgerRecord(id: 'gp:c1', status: ItemStatus.deleted, time: DateTime.now(), name: 'IMG_1.jpg', path: f.path, size: cloud.files['c1']!.length, key: 'dk_c1'));
    final a = assistant();
    await a.scan();
    expect(a.matches.map((m) => m.cloud.id), contains('c1'));
    await a.clean();
    expect(cloud.trashed, contains('c1'));
    await a.dispose();
  });

  test('papelera vs permanente con miles de fotos: en tandas, verificando cada copia', () async {
    final big = FakeCloud(pageSize: 500);
    final d2 = await tempDir('cleanup_big');
    final l2 = await Ledger.open(d2.path);
    for (var i = 0; i < 1200; i++) {
      final bytes = fakeJpeg(300 + i % 30, i);
      big.add('b$i', bytes, name: 'B_$i.jpg');
      final f = File(p.join(d2.path, 'fotos', 'B_$i.jpg'))..createSync(recursive: true);
      f.writeAsBytesSync(bytes);
      await l2.record(LedgerRecord(id: 'gp:b$i', status: ItemStatus.kept, time: DateTime.now(), name: 'B_$i.jpg', path: f.path, size: bytes.length, key: 'dk_b$i'));
    }
    // Papelera: quedan en la papelera, no se borran definitivamente
    final a = CleanupAssistant(source: big, ledger: l2, library: LibraryIndex(d2.path, maxAge: Duration.zero), deleteMode: DeleteMode.trash);
    await a.scan();
    expect(a.snapshot.matched, 1200);
    expect(a.snapshot.missing, 0);
    // la mitad primero, en papelera
    a.batchSize = 25;
    var calls = 0;
    big.beforeDownload = (_) {};
    await a.clean();
    calls = big.callLog.where((c) => c.startsWith('trash:')).length;
    expect(calls, 1200);
    expect(big.trashed.length, 1200);
    expect(big.purged, isEmpty, reason: 'papelera NO borra definitivamente');
    expect(a.snapshot.state, CleanupState.done);
    expect(a.snapshot.deleted, 1200);
    await a.dispose();
    await l2.close();
    await d2.delete(recursive: true);
  });

  test('permanente: si una tanda falla, sigue una por una y no pierde ninguna', () async {
    for (var i = 0; i < 6; i++) {
      final f = File(p.join(dir.path, 'x', 'IMG_$i.jpg'))..createSync(recursive: true);
      f.writeAsBytesSync(cloud.files['c$i']!);
      await ledger.record(LedgerRecord(id: 'gp:c$i', status: ItemStatus.kept, time: DateTime.now(), name: 'IMG_$i.jpg', path: f.path, size: cloud.files['c$i']!.length, key: 'dk_c$i'));
    }
    cloud.failingTrash.add('c3');
    final a = assistant(DeleteMode.permanent)..batchSize = 4;
    await a.scan();
    await a.clean();
    expect(cloud.purged, {'c0', 'c1', 'c2', 'c4', 'c5'});
    expect(a.snapshot.failed, 1);
    expect(ledger['gp:c3']!.status, ItemStatus.kept, reason: 'la que falló sigue registrada como copia, no como borrada');
    expect(ledger['gp:c4']!.status, ItemStatus.deleted);
    await a.dispose();
  });
}

class _AuthFailCloud extends FakeCloud {
  @override
  Future<CloudPage> listPage(String? cursor) async => throw const CloudAuthException();
}
