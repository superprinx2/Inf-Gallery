@Timeout(Duration(minutes: 4))
library;

import 'dart:convert';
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

    test('si Google sigue mostrando menos fotos: NO se detiene, baja lo que ve, no dice "completa" y la siguiente pasada lo confirma', () async {
      final cloud = TrashCloud(pageSize: 100);
      for (var i = 0; i < 300; i++) {
        cloud.add('m$i', fakeJpeg(300 + i % 40, i));
      }
      final e1 = engine(cloud);
      await e1.start();
      await e1.dispose();
      // Google ahora muestra solo 200 de las 300 (p. ej. se borraron 100 en la web)
      // y hay 50 nuevas que bajar.
      for (var i = 0; i < 100; i++) {
        cloud.trashed.add('m$i');
      }
      for (var i = 300; i < 350; i++) {
        cloud.add('m$i', fakeJpeg(300 + i % 40, i));
      }
      final e2 = engine(cloud);
      await e2.start();
      expect(e2.snapshot.state, EngineState.finished, reason: 'nunca queda "Detenido" por esto');
      expect(ledger.migratedCount, 350, reason: 'bajó las 50 nuevas igual');
      // Google confirmó el mismo número dos veces: es real (se borraron en la web).
      expect(e2.snapshot.remaining, 0);
      await e2.dispose();
    });

    test('si Google da un número distinto cada vez (lista inestable): sigue bajando, no dice "completa" y la siguiente pasada confirma', () async {
      final cloud = _WobblyCloud();
      for (var i = 0; i < 300; i++) {
        cloud.add('m$i', fakeJpeg(300 + i % 40, i));
      }
      final e1 = engine(cloud);
      await e1.start();
      await e1.dispose();
      for (var i = 300; i < 350; i++) {
        cloud.add('m$i', fakeJpeg(300 + i % 40, i));
      }
      cloud.wobble = true;
      final e2 = engine(cloud);
      await e2.start();
      expect(e2.snapshot.state, EngineState.finished, reason: 'nunca "Detenido": ${e2.snapshot.message}');
      expect(e2.snapshot.remaining, 0, reason: 'no se queda esperando para siempre');
      expect(e2.snapshot.message, contains('menos que en el conteo anterior'));
      await e2.dispose();
      cloud.wobble = false;
      final e3 = engine(cloud);
      await e3.start();
      expect(e3.snapshot.state, EngineState.finished);
      expect(ledger.migratedCount, 350);
      expect(e3.snapshot.remaining, 0);
      expect(e3.snapshot.message, contains('Todas tus fotos'));
      await e3.dispose();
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

  group('Google entrega la lista vacía tras recargar (1.8.0: "0 de ~1973" y "completa")', () {
    MigrationEngine eng(FakeCloud cloud) => MigrationEngine(
        source: cloud, ledger: ledger, layout: DestinationLayout(dir.path, FolderLayout.yearMonth), deleteMode: DeleteMode.trash, backoffBase: const Duration(milliseconds: 1));

    Future<void> seedCount(int owned) async {
      final f = File(p.join(dir.path, Ledger.folderName, 'conteo.json'));
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode({'owned': owned, 'at': DateTime.now().subtract(const Duration(days: 1)).toIso8601String()}));
    }

    test('el primer conteo no recarga la página (la recarga era lo que vaciaba la lista)', () async {
      final cloud = _BreaksOnReloadCloud();
      for (var i = 0; i < 300; i++) {
        cloud.add('r$i', fakeJpeg(200 + i, i));
      }
      await seedCount(300);
      final e = eng(cloud);
      await e.start();
      expect(cloud.reloads, 0);
      expect(e.snapshot.state, EngineState.finished);
      expect(e.snapshot.googleTotal, 300);
      expect(ledger.migratedCount, 300);
      await e.dispose();
    });

    test('si Google entrega 0 fotos cuando debería haber ~1973, NUNCA dice "completa": error y reintento', () async {
      final cloud = TrashCloud(pageSize: 100)..refreshesToFix = 99;
      for (var i = 0; i < 50; i++) {
        cloud.add('z$i', fakeJpeg(200 + i, i));
      }
      cloud.stale = true;
      await seedCount(1973);
      final e = eng(cloud);
      await e.start();
      expect(e.snapshot.state, EngineState.error, reason: e.snapshot.message);
      expect(e.snapshot.message, contains('no entregó tu lista'));
      expect(e.snapshot.message, isNot(contains('Listo')));
      expect(cloud.refreshes, 2, reason: 'reintenta renovando la conexión');
      final count = jsonDecode(File(p.join(dir.path, Ledger.folderName, 'conteo.json')).readAsStringSync()) as Map;
      expect(count['owned'], 1973, reason: 'no se pierde la referencia buena');
      await e.dispose();
      // Cuando Google vuelve a entregar la lista, sigue normal.
      cloud.stale = false;
      final e2 = eng(cloud);
      await e2.start();
      expect(e2.snapshot.state, EngineState.finished);
      expect(ledger.migratedCount, 50);
      await e2.dispose();
    });
  });

  group('Las últimas fotos que nunca bajan (se quedaba en "quedan 208")', () {
    MigrationEngine eng(FakeCloud cloud, DeleteMode mode) => MigrationEngine(
        source: cloud, ledger: ledger, layout: DestinationLayout(dir.path, FolderLayout.yearMonth), deleteMode: mode, backoffBase: const Duration(milliseconds: 1));

    Future<EngineProgress> runUntilDone(FakeCloud cloud, DeleteMode mode) async {
      late EngineProgress last;
      for (var i = 0; i < 6; i++) {
        final e = eng(cloud, mode);
        await e.start();
        last = e.snapshot;
        await e.dispose();
        if (last.state == EngineState.finished && last.remaining == 0) break;
      }
      return last;
    }

    test('las que Google nunca entrega dejan de frenar: termina, las lista con el motivo y se pueden reintentar', () async {
      final cloud = TrashCloud(pageSize: 100);
      for (var i = 0; i < 40; i++) {
        cloud.add('s$i', fakeJpeg(300 + i, i));
      }
      for (var i = 0; i < 5; i++) {
        cloud.failingDownload.add('s$i');
      }
      final first = eng(cloud, DeleteMode.trash);
      await first.start();
      expect(first.snapshot.remaining, 5, reason: 'la primera vez se reintentará');
      await first.dispose();
      final last = await runUntilDone(cloud, DeleteMode.trash);
      expect(last.state, EngineState.finished);
      expect(last.remaining, 0, reason: 'no se queda en "quedan 5" para siempre');
      expect(last.message, contains('5 foto(s) no se pudieron bajar'));
      final probe = eng(cloud, DeleteMode.trash);
      expect(probe.stuckItems.length, 5);
      expect(probe.stuckItems.first.error, contains('sin internet'));
      expect(cloud.trashed.where((id) => id.startsWith('s') && int.parse(id.substring(1)) < 5), isEmpty, reason: 'nunca se borra una que no se bajó');
      // Reintentar (ahora Google sí las entrega).
      cloud.failingDownload.clear();
      expect(await probe.retryStuck(), 5);
      await probe.start();
      expect(probe.snapshot.remaining, 0);
      expect(probe.snapshot.message, contains('Todas tus fotos'));
      expect(ledger.migratedCount, 40);
      await probe.dispose();
    });

    test('ya bajadas pero que Google no deja borrar: tampoco frenan para siempre', () async {
      final cloud = TrashCloud(pageSize: 100);
      for (var i = 0; i < 20; i++) {
        cloud.add('t$i', fakeJpeg(300 + i, i));
      }
      cloud.failingTrash.addAll(['t1', 't2', 't3']);
      final last = await runUntilDone(cloud, DeleteMode.trash);
      expect(last.remaining, 0);
      expect(last.message, contains('3 foto(s) no se pudieron bajar'));
      for (final id in ['t1', 't2', 't3']) {
        expect(ledger['gp:$id']?.status, ItemStatus.saved, reason: 'su copia está en la laptop');
      }
    });
  });

  group('Google Drive junto a Google Fotos', () {
    test('el motor de Drive (solo copiar) nunca toca lo pendiente de borrar de Google Fotos ni su conteo', () async {
      final photos = TrashCloud(pageSize: 100);
      for (var i = 0; i < 20; i++) {
        photos.add('p$i', fakeJpeg(300 + i, i));
      }
      final pe = MigrationEngine(source: photos, ledger: ledger, layout: DestinationLayout(dir.path, FolderLayout.yearMonth), deleteMode: DeleteMode.trash, backoffBase: const Duration(milliseconds: 1));
      photos.failingTrash.add('p3'); // queda "guardada, falta borrar"
      await pe.start();
      await pe.dispose();
      expect(ledger['gp:p3']?.status, ItemStatus.saved);
      final photosCount = File(p.join(dir.path, Ledger.folderName, 'conteo.json')).readAsStringSync();

      final drv = TrashCloud(pageSize: 100);
      for (var i = 0; i < 15; i++) {
        drv.add('d$i', fakeJpeg(500 + i, 100 + i));
      }
      final de = MigrationEngine(source: drv, ledger: ledger, layout: DestinationLayout(dir.path, FolderLayout.yearMonth), deleteMode: DeleteMode.keep, idPrefix: 'gd:', backoffBase: const Duration(milliseconds: 1));
      await de.start();
      expect(de.snapshot.state, EngineState.finished, reason: de.snapshot.message);
      expect(de.snapshot.googleTotal, 15);
      expect(ledger.records.where((r) => r.id.startsWith('gd:') && r.status == ItemStatus.kept).length, 15);
      expect(drv.trashed, isEmpty, reason: 'de Drive no se borra nada');
      expect(ledger['gp:p3']?.status, ItemStatus.saved, reason: 'Drive no marca como "conservada" una foto de Google Fotos pendiente de borrar');
      expect(File(p.join(dir.path, Ledger.folderName, 'conteo.json')).readAsStringSync(), photosCount);
      expect(File(p.join(dir.path, Ledger.folderName, 'conteo_gd.json')).existsSync(), isTrue);
      await de.dispose();
    });
  });
}

/// Lista inestable: cada conteo muestra una parte distinta y más chica.
class _WobblyCloud extends TrashCloud {
  bool wobble = false;
  int _n = 0;
  _WobblyCloud() : super(pageSize: 100);

  @override
  Future<CloudPage> listPage(String? cursor) async {
    final page = await super.listPage(cursor);
    if (!wobble) return page;
    if (cursor == null) _n++;
    final keep = page.items.where((i) => int.parse(i.id.substring(1)) % (2 + _n % 3) != 0).toList();
    return CloudPage(keep, page.nextCursor);
  }

  @override
  Future<CloudPage> listRecent(String? cursor) async => wobble ? const CloudPage([], null) : super.listRecent(cursor);
}


/// Simula lo visto en la laptop real: tras recargar la página, Google entrega la lista vacía.
class _BreaksOnReloadCloud extends TrashCloud {
  int reloads = 0;
  _BreaksOnReloadCloud() : super(pageSize: 100);

  @override
  Future<void> refreshSession() async {
    reloads++;
    stale = true;
  }
}
