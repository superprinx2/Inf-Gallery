@Timeout(Duration(minutes: 4))
library;

import 'dart:io';
import 'dart:math';

import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_helpers.dart';

/// Google Fotos con papelera y una sesión que "envejece": mientras está vieja,
/// las listas vuelven vacías (como pasaba tras horas de migración).
class TrashCloud extends FakeCloud implements TrashCloudSource, RefreshableCloudSource {
  bool stale = false;

  /// Cuántas renovaciones hacen falta para que la sesión vuelva a funcionar.
  int refreshesToFix = 1;
  int refreshes = 0;
  int failResolve = 0;
  TrashCloud({super.pageSize = 500});

  @override
  Future<void> refreshSession() async {
    refreshes++;
    if (refreshes >= refreshesToFix) stale = false;
  }

  @override
  Future<CloudPage> listPage(String? cursor) async => stale ? const CloudPage([], null) : super.listPage(cursor);

  @override
  Future<CloudPage> listRecent(String? cursor) async => stale ? const CloudPage([], null) : super.listRecent(cursor);

  @override
  Future<List<CloudItem>> resolve(List<CloudItem> items) async {
    if (failResolve > 0) {
      failResolve--;
      throw const SocketException('Google limitó las peticiones');
    }
    return super.resolve(items);
  }

  @override
  Future<CloudPage> listTrash(String? cursor) async {
    final inTrash = order.where((id) => trashed.contains(id) && !purged.contains(id)).toList();
    final start = cursor == null ? 0 : int.parse(cursor);
    final end = min(start + pageSize, inTrash.length);
    return CloudPage([for (final id in inTrash.sublist(start, end)) CloudItem(id: id, deleteKey: 'dk_$id')], end < inTrash.length ? '$end' : null);
  }
}

void main() {
  late Directory dir;
  late Ledger ledger;

  setUp(() async {
    dir = await tempDir('v176');
    ledger = await Ledger.open(dir.path);
  });

  tearDown(() async {
    await ledger.close();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  group('Asistente de limpieza con 10.000 fotos', () {
    late TrashCloud cloud;

    /// 10.000 fotos: 6.000 sin bajar · 1.000 bajadas que siguen en Google ·
    /// 2.000 bajadas y en la papelera · 1.000 bajadas y ya borradas del todo.
    setUp(() async {
      cloud = TrashCloud();
      for (var i = 0; i < 10000; i++) {
        cloud.add('g$i', fakeJpeg(200 + i % 97, i), name: 'IMG_$i.jpg');
      }
      for (var i = 6000; i < 10000; i++) {
        final id = 'g$i';
        final f = File(p.join(dir.path, '2024', 'IMG_$i.jpg'))..createSync(recursive: true);
        f.writeAsBytesSync(cloud.files[id]!);
        await ledger.record(LedgerRecord(
            id: 'gp:$id', status: i < 7000 ? ItemStatus.kept : ItemStatus.deleted, time: DateTime.now(), name: 'IMG_$i.jpg', path: f.path, size: cloud.files[id]!.length, key: 'dk_$id'));
        if (i >= 7000) cloud.trashed.add(id);
        if (i >= 9000) cloud.purged.add(id);
      }
    });

    CleanupAssistant assistant() => CleanupAssistant(source: cloud, ledger: ledger, library: LibraryIndex(dir.path, maxAge: Duration.zero))..retryDelay = Duration.zero;

    test('cuenta las 10.000, cuántas ya están en la laptop, las que faltan y las de la papelera', () async {
      final a = assistant();
      await a.scan();
      final s = a.snapshot;
      expect(s.state, CleanupState.ready, reason: s.message);
      expect(s.total, 10000);
      expect(s.onLaptop, 4000);
      expect(s.missing, 6000);
      expect(s.matched, 1000);
      expect(s.trashMatched, 2000);
      expect(s.message, contains('Tienes 10000 foto(s) en total: 4000 ya están en tu laptop y faltan 6000 por bajar'));
      expect(cloud.trashed.length, 3000, reason: 'analizar nunca borra');
      await a.dispose();
    });

    test('"Eliminar definitivamente": borra las que siguen en Google y vacía las de la papelera; nunca toca las 6.000 sin copia', () async {
      final a = assistant();
      await a.scan();
      await a.clean(mode: DeleteMode.permanent);
      expect(a.snapshot.state, CleanupState.done, reason: a.snapshot.message);
      expect(a.snapshot.deleted, 3000);
      expect(cloud.purged.length, 4000, reason: '1000 que ya estaban + 1000 de Google + 2000 de la papelera');
      for (var i = 0; i < 6000; i++) {
        expect(cloud.trashed.contains('g$i'), isFalse);
      }
      expect(a.snapshot.message, contains('eliminadas definitivamente'));
      // Al volver a analizar ya no queda nada que borrar, y siguen contadas como "en tu laptop".
      await a.scan();
      expect(a.snapshot.onLaptop, 4000);
      expect(a.snapshot.total, 10000);
      expect(a.snapshot.matched + a.snapshot.trashMatched, 0);
      await a.dispose();
    });

    test('"Mover a la papelera": solo las que siguen en Google; las de la papelera no se tocan', () async {
      final a = assistant();
      await a.scan();
      await a.clean(mode: DeleteMode.trash);
      expect(a.snapshot.deleted, 1000);
      expect(cloud.trashed.length, 4000);
      expect(cloud.purged.length, 1000);
      await a.dispose();
    });

    test('si se movió la carpeta de fotos (otra letra de disco), igual las reconoce por nombre y tamaño', () async {
      final moved = Directory(p.join(dir.path, '..', '${p.basename(dir.path)}_movida'));
      await Directory(p.join(dir.path, '2024')).rename(p.join(moved.path, '2024').replaceAll('/', Platform.pathSeparator)).catchError((_) async {
        await moved.create(recursive: true);
        return Directory(p.join(dir.path, '2024')).rename(p.join(moved.path, '2024'));
      });
      final a = CleanupAssistant(source: cloud, ledger: ledger, library: LibraryIndex(moved.path, maxAge: Duration.zero))..retryDelay = Duration.zero;
      await a.scan();
      expect(a.snapshot.onLaptop, 4000);
      expect(a.snapshot.matched, 1000);
      await a.dispose();
      await moved.delete(recursive: true);
    });

    test('si Google falla un momento al leer nombres, reintenta y no aborta el análisis', () async {
      cloud.failResolve = 2;
      // Fotos que llegaron por otro camino (sin registro): obligan a leer nombres.
      for (var i = 0; i < 10; i++) {
        File(p.join(dir.path, 'celular', 'IMG_$i.jpg'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(cloud.files['g$i']!);
      }
      final a = assistant();
      await a.scan();
      expect(a.snapshot.state, CleanupState.ready, reason: a.snapshot.message);
      expect(a.snapshot.matched, 1010);
      await a.dispose();
    });
  });

  group('Migración que se iba al 100 % de la nada', () {
    MigrationEngine engine(FakeCloud cloud, {DeleteMode mode = DeleteMode.keep}) => MigrationEngine(
          source: cloud,
          ledger: ledger,
          layout: DestinationLayout(dir.path, FolderLayout.yearMonth),
          deleteMode: mode,
          concurrency: 10,
          backoffBase: const Duration(milliseconds: 1),
        );

    test('sesión vieja (listas vacías): renueva la conexión y sigue, sin decir "completa"', () async {
      final cloud = TrashCloud(pageSize: 100);
      for (var i = 0; i < 300; i++) {
        cloud.add('m$i', fakeJpeg(300 + i % 40, i));
      }
      final e1 = engine(cloud);
      await e1.start();
      expect(e1.snapshot.googleTotal, 300);
      await e1.dispose();
      // Horas después: hay 200 fotos nuevas, pero la página de Google quedó vieja.
      for (var i = 300; i < 500; i++) {
        cloud.add('m$i', fakeJpeg(300 + i % 40, i));
      }
      cloud
        ..stale = true
        ..refreshes = 0
        ..refreshesToFix = 2;
      final e2 = engine(cloud);
      await e2.start();
      expect(cloud.refreshes, greaterThanOrEqualTo(2));
      expect(e2.snapshot.state, EngineState.finished, reason: e2.snapshot.message);
      expect(e2.snapshot.googleTotal, 500);
      expect(ledger.migratedCount, 500, reason: 'bajó las 200 nuevas');
      await e2.dispose();
    });

    test('si Google sigue devolviendo una lista incompleta, NO la da por terminada (se reintenta sola)', () async {
      final cloud = TrashCloud(pageSize: 100);
      for (var i = 0; i < 300; i++) {
        cloud.add('m$i', fakeJpeg(300 + i % 40, i));
      }
      final e1 = engine(cloud);
      await e1.start();
      await e1.dispose();
      for (var i = 300; i < 400; i++) {
        cloud.add('m$i', fakeJpeg(300 + i % 40, i));
      }
      cloud
        ..stale = true
        ..refreshes = 0
        ..refreshesToFix = 999;
      final e2 = engine(cloud);
      await e2.start();
      expect(e2.snapshot.state, EngineState.error);
      expect(e2.snapshot.message, contains('lista incompleta'));
      expect(e2.snapshot.message, isNot(contains('Todas tus fotos')));
      await e2.dispose();
    });

    test('las que la migración ya borró de Google no cuentan como "lista incompleta"', () async {
      final cloud = TrashCloud(pageSize: 100);
      for (var i = 0; i < 300; i++) {
        cloud.add('m$i', fakeJpeg(300 + i % 40, i));
      }
      // Con "papelera": cuenta 300 y las borra de Google.
      final e1 = engine(cloud, mode: DeleteMode.trash);
      await e1.start();
      expect(cloud.visible, isEmpty);
      await e1.dispose();
      // La siguiente pasada ve 0 en Google: está bien (las borró Inf Gallery), no es "incompleta".
      final e2 = engine(cloud, mode: DeleteMode.trash);
      await e2.start();
      expect(e2.snapshot.state, EngineState.finished, reason: e2.snapshot.message);
      expect(e2.snapshot.remaining, 0);
      await e2.dispose();
    });
  });
}
