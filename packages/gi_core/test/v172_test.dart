import 'dart:io';

import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_helpers.dart';

/// Google limita: si hay más de [limit] descargas a la vez, responde error (como un 429).
class ThrottledCloud extends FakeCloud {
  final int limit;
  int running = 0, rejected = 0;
  ThrottledCloud({super.pageSize = 100, this.limit = 4});

  @override
  Future<void> download(CloudItem item, File target, {void Function(int, int?)? onProgress, CancelToken? cancel}) async {
    running++;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      if (running > limit) {
        rejected++;
        throw const HttpException('429 Too Many Requests');
      }
      await super.download(item, target, onProgress: onProgress, cancel: cancel);
    } finally {
      running--;
    }
  }
}

/// La lista principal de Google se corta antes de tiempo (como pasó con bibliotecas grandes);
/// la lista por fecha de subida sí muestra todo.
class TruncatedListCloud extends FakeCloud {
  final int cutAfter;
  TruncatedListCloud({super.pageSize = 50, this.cutAfter = 150});

  @override
  Future<CloudPage> listPage(String? cursor) async {
    final page = await super.listPage(cursor);
    final pos = cursor == null ? 0 : int.parse(cursor);
    // Después de [cutAfter] posiciones, Google "dice" que no hay más.
    if (pos + pageSize >= cutAfter) return CloudPage(page.items, null);
    return page;
  }
}

/// El borrado "responde bien" pero la foto sigue en Google (falló en silencio).
class SilentTrashCloud extends FakeCloud {
  final Set<String> ignoreTrashOnce = {};
  SilentTrashCloud() : super(pageSize: 10);

  @override
  Future<void> trash(List<CloudItem> items) async {
    for (final i in items) {
      if (ignoreTrashOnce.remove(i.id)) {
        callLog.add('trash-ignored:${i.id}');
        continue;
      }
      await super.trash([i]);
    }
  }
}

void main() {
  late Directory dir;
  late Ledger ledger;

  setUp(() async {
    dir = await tempDir('v172');
    ledger = await Ledger.open(dir.path);
  });

  tearDown(() async {
    await ledger.close();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  MigrationEngine engine(FakeCloud cloud, {int concurrency = 20, DeleteMode mode = DeleteMode.trash}) => MigrationEngine(
        source: cloud,
        ledger: ledger,
        layout: DestinationLayout(dir.path, FolderLayout.yearMonth),
        deleteMode: mode,
        concurrency: concurrency,
        backoffBase: const Duration(milliseconds: 1),
      );

  test('Google limita las descargas (429): baja el ritmo y termina TODAS, sin saltarse ninguna', () async {
    final cloud = ThrottledCloud(limit: 4);
    for (var i = 0; i < 300; i++) {
      cloud.add('t$i', fakeJpeg(400 + i % 50, i));
    }
    final e = engine(cloud);
    await e.start();
    expect(cloud.rejected, greaterThan(0), reason: 'la prueba sí simula el límite de Google');
    expect(cloud.visible, isEmpty, reason: 'no debe quedar ninguna en Google');
    expect(ledger.migratedCount, 300);
    expect(e.snapshot.remaining, 0);
    expect(e.snapshot.message, contains('Todas tus fotos'));
    await e.dispose();
  });

  test('la lista principal se corta a mitad: el barrido final encuentra y baja el resto', () async {
    final cloud = TruncatedListCloud(cutAfter: 150);
    for (var i = 0; i < 400; i++) {
      cloud.add('l$i', fakeJpeg(300 + i % 40, i));
    }
    final e = engine(cloud, concurrency: 10);
    await e.start();
    expect(cloud.visible, isEmpty, reason: 'antes se quedaba en 150 y decía "completa"');
    expect(ledger.migratedCount, 400);
    expect(e.snapshot.remaining, 0);
    await e.dispose();
  });

  test('un borrado que no se aplicó en Google se detecta y se vuelve a borrar', () async {
    final cloud = SilentTrashCloud();
    for (var i = 0; i < 25; i++) {
      cloud.add('s$i', fakeJpeg(200 + i, i));
    }
    cloud.ignoreTrashOnce.addAll(['s3', 's17']);
    final e = engine(cloud, concurrency: 5);
    await e.start();
    expect(cloud.visible, isEmpty);
    expect(cloud.callLog.where((c) => c == 'trash:s3').length, 1, reason: 'se reintentó el borrado');
    expect(ledger.migratedCount, 25);
    await e.dispose();
  });

  test('cerrar y volver a abrir: retoma lo que había fallado en una sesión anterior', () async {
    final cloud = FakeCloud(pageSize: 20);
    for (var i = 0; i < 40; i++) {
      cloud.add('r$i', fakeJpeg(250 + i, i));
    }
    cloud.failingDownload.addAll(['r5', 'r6', 'r30']);
    final e1 = engine(cloud, concurrency: 8);
    await e1.start();
    expect(e1.snapshot.remaining, 3);
    expect(e1.snapshot.message, contains('Quedan 3 foto'));
    await e1.dispose();
    // "Reinicio" de la laptop: registro reabierto, motor nuevo, ya hay internet.
    await ledger.close();
    ledger = await Ledger.open(dir.path);
    cloud.failingDownload.clear();
    final e2 = engine(cloud, concurrency: 8);
    await e2.start();
    expect(cloud.visible, isEmpty);
    expect(e2.snapshot.remaining, 0);
    expect(ledger.migratedCount, 40);
    // El informe queda escrito para poder revisarlo
    final diag = File(p.join(dir.path, Ledger.folderName, 'diagnostico.txt'));
    expect(diag.existsSync(), isTrue);
    expect(diag.readAsStringSync(), contains('Pendientes al terminar: 0'));
    await e2.dispose();
  });

  test('"solo copiar": lo que ya está en la laptop no se vuelve a bajar ni cuenta como pendiente', () async {
    final cloud = FakeCloud(pageSize: 10);
    for (var i = 0; i < 15; i++) {
      cloud.add('k$i', fakeJpeg(150 + i, i));
    }
    final e = engine(cloud, mode: DeleteMode.keep, concurrency: 4);
    await e.start();
    final downloads = cloud.downloads;
    await e.start();
    expect(cloud.downloads, downloads, reason: 'nada se descarga dos veces');
    expect(e.snapshot.remaining, 0);
    expect(cloud.visible.length, 15, reason: 'en "solo copiar" quedan en Google');
    await e.dispose();
  });

  test('tras reiniciar: primero cuenta todo y el avance NUNCA marca 100 % mientras faltan fotos', () async {
    final cloud = FakeCloud(pageSize: 100);
    for (var i = 0; i < 500; i++) {
      cloud.add('c$i', fakeJpeg(200 + i % 30, i));
    }
    // Sesión anterior: 300 ya bajadas (y borradas de Google)
    final e1 = engine(cloud, concurrency: 10);
    cloud.beforeDownload = (id) {
      if (cloud.downloads >= 300) e1.pause();
    };
    await e1.start();
    await e1.dispose();
    cloud.beforeDownload = null;
    final already = ledger.migratedCount;
    expect(already, greaterThanOrEqualTo(250));
    final e2 = engine(cloud, concurrency: 10);
    final samples = <EngineProgress>[];
    final sub = e2.progress.listen(samples.add);
    await e2.start();
    await sub.cancel();
    final counted = samples.firstWhere((s) => !s.counting && s.googleTotal > 0);
    expect(counted.googleTotal, 500 - already, reason: 'contó las que siguen en Google');
    expect(counted.remaining, 500 - already);
    // Mientras corría, faltaban fotos ⇒ el avance (laptop / (laptop + faltan)) < 100 %
    for (final s in samples.where((s) => s.state == EngineState.running && !s.counting && s.googleTotal > 0)) {
      if (s.remaining > 0) expect(s.migrated / (s.migrated + s.remaining), lessThan(1.0));
    }
    expect(samples.map((s) => s.remaining).where((r) => r > 0).toList(), isNotEmpty);
    expect(e2.snapshot.remaining, 0);
    expect(cloud.visible, isEmpty);
    await e2.dispose();
  });

  test('"Máx": sube las descargas a la vez por encima de 20 si el internet aguanta, y baja si Google limita', () async {
    final cloud = ThrottledCloud(limit: 30);
    for (var i = 0; i < 800; i++) {
      cloud.add('m$i', fakeJpeg(200 + i % 50, i));
    }
    final e = engine(cloud, concurrency: MigrationEngine.maxConcurrency);
    await e.start();
    expect(e.peakWorkers, greaterThan(20));
    expect(cloud.visible, isEmpty);
    expect(ledger.migratedCount, 800);
    expect(e.snapshot.remaining, 0);
    await e.dispose();
  });

  test('borrado permanente en la migración: papelera + definitivo para cada foto', () async {
    final cloud = ThrottledCloud(limit: 6);
    for (var i = 0; i < 120; i++) {
      cloud.add('p$i', fakeJpeg(150 + i, i));
    }
    final e = engine(cloud, mode: DeleteMode.permanent, concurrency: 20);
    await e.start();
    expect(cloud.purged.length, 120);
    expect(cloud.visible, isEmpty);
    expect(e.snapshot.remaining, 0);
    await e.dispose();
  });
}
