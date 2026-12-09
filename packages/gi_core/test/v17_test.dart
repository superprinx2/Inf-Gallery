import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:gi_core/gi_core.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_helpers.dart';

/// Nube falsa cuyas descargas tardan un poco y cuenta cuántas van a la vez.
class SlowCloud extends FakeCloud {
  int running = 0, maxRunning = 0;
  Duration delay;
  SlowCloud({super.pageSize = 500, this.delay = const Duration(milliseconds: 30)});

  @override
  Future<void> download(CloudItem item, File target, {void Function(int, int?)? onProgress, CancelToken? cancel}) async {
    running++;
    if (running > maxRunning) maxRunning = running;
    try {
      await Future<void>.delayed(delay);
      if (cancel?.isCancelled ?? false) throw const CancelledException();
      await super.download(item, target, onProgress: onProgress, cancel: cancel);
    } finally {
      running--;
    }
  }
}

Uint8List realJpegWithExif() {
  final image = img.Image(width: 64, height: 48);
  img.fill(image, color: img.ColorRgb8(200, 80, 40));
  image.exif.imageIfd['Make'] = img.IfdValueAscii('samsung');
  image.exif.imageIfd['Model'] = img.IfdValueAscii('Galaxy S23');
  image.exif.imageIfd['ImageDescription'] = img.IfdValueAscii('Cumpleaños');
  image.exif.exifIfd['DateTimeOriginal'] = img.IfdValueAscii('2021:07:04 10:11:12');
  image.exif.gpsIfd.setGpsLocation(latitude: -12.0464, longitude: -77.0428);
  return img.encodeJpg(image);
}

void main() {
  late Directory dir;
  late Ledger ledger;

  setUp(() async {
    dir = await tempDir('v17');
    ledger = await Ledger.open(dir.path);
  });

  tearDown(() async {
    await ledger.close();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  MigrationEngine engine(FakeCloud cloud, {int concurrency = 20, DeleteMode mode = DeleteMode.trash, Future<File?> Function(CloudItem)? find, Future<void> Function(CloudItem, File)? onSaved}) =>
      MigrationEngine(
        source: cloud,
        ledger: ledger,
        layout: DestinationLayout(dir.path, FolderLayout.yearMonth),
        deleteMode: mode,
        concurrency: concurrency,
        findExisting: find,
        onSaved: onSaved,
      );

  group('Descargas simultáneas', () {
    test('20 a la vez: todas se guardan, verifican y borran', () async {
      final cloud = SlowCloud();
      for (var i = 0; i < 120; i++) {
        cloud.add('a$i', fakeJpeg(1000 + i, i));
      }
      final e = engine(cloud);
      final sw = Stopwatch()..start();
      await e.start();
      expect(e.snapshot.state, EngineState.finished);
      expect(cloud.maxRunning, 20);
      expect(cloud.trashed.length, 120);
      expect(ledger.withStatus(ItemStatus.deleted).length, 120);
      // 120 fotos de 30 ms: en serie serían 3,6 s; con 20 a la vez, mucho menos.
      expect(sw.elapsedMilliseconds, lessThan(2500));
      await e.dispose();
    });

    test('mismos nombres en paralelo no se pisan', () async {
      final cloud = SlowCloud();
      for (var i = 0; i < 30; i++) {
        cloud.add('d$i', fakeJpeg(700 + i, 50 + i), name: 'IMG_0001.jpg');
      }
      final e = engine(cloud);
      await e.start();
      final files = Directory(p.join(dir.path, '2023', '05-Mayo')).listSync().whereType<File>().toList();
      expect(files.length, 30);
      expect(files.map((f) => f.lengthSync()).toSet().length, 30, reason: 'cada archivo es una foto distinta');
      await e.dispose();
    });

    test('pausa con 20 en curso: nada queda a medias y se retoma tras "reiniciar"', () async {
      final cloud = SlowCloud(delay: const Duration(milliseconds: 40));
      for (var i = 0; i < 200; i++) {
        cloud.add('p$i', fakeJpeg(900 + i, 300 + i));
      }
      final e = engine(cloud);
      final run = e.start();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      e.pause();
      await run;
      expect(e.snapshot.state, EngineState.paused);
      final doneBefore = ledger.withStatus(ItemStatus.deleted).length;
      expect(doneBefore, greaterThan(0));
      expect(doneBefore, lessThan(200));
      // Ningún archivo temporal suelto y cada foto guardada coincide con lo borrado.
      final tmp = Directory(p.join(dir.path, Ledger.folderName, 'tmp'));
      expect(tmp.existsSync() ? tmp.listSync() : const [], isEmpty);
      await e.dispose();

      // "Se reinició la laptop": se vuelve a abrir el registro desde el disco.
      await ledger.close();
      ledger = await Ledger.open(dir.path);
      final downloadsBefore = cloud.downloads;
      final e2 = engine(cloud);
      await e2.start();
      expect(e2.snapshot.state, EngineState.finished);
      expect(cloud.trashed.length, 200);
      expect(cloud.downloads - downloadsBefore, 200 - doneBefore, reason: 'no vuelve a descargar lo que ya estaba');
      await e2.dispose();
    });
  });

  group('Fotos que ya estaban en la laptop', () {
    test('se reconocen por nombre y tamaño: no se descargan de nuevo', () async {
      final cloud = FakeCloud(pageSize: 10);
      for (var i = 0; i < 5; i++) {
        cloud.add('e$i', fakeJpeg(800 + i, 70 + i), name: 'VID_$i.jpg');
      }
      // e1 y e3 ya están (por ejemplo, de una instalación anterior)
      final lib = LibraryIndex(dir.path, maxAge: Duration.zero);
      for (final i in [1, 3]) {
        File(p.join(dir.path, 'antes', 'VID_$i.jpg'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(cloud.files['e$i']!);
      }
      // Mismo nombre pero otro tamaño: NO es la misma foto.
      File(p.join(dir.path, 'antes', 'VID_4.jpg')).writeAsBytesSync(fakeJpeg(10, 1));
      Future<File?> find(CloudItem it) async {
        for (final li in await lib.items()) {
          if (li.name.toLowerCase() == it.fileName!.toLowerCase() && li.size == it.size) return File(p.join(dir.path, li.relPath));
        }
        return null;
      }

      final e = engine(cloud, find: find);
      await e.start();
      expect(cloud.downloads, 3);
      expect(cloud.trashed.length, 5);
      expect(e.snapshot.alreadyDone, 2);
      expect(ledger['gp:e1']!.path, p.join(dir.path, 'antes', 'VID_1.jpg'));
      await e.dispose();
    });
  });

  group('Metadatos', () {
    test('EXIF: cámara, fecha original, descripción y ubicación', () {
      final m = MetadataReader.fromBytes(realJpegWithExif(), '2021/07-Julio/foto.jpg');
      expect(m.camera, 'Samsung Galaxy S23');
      expect(m.taken, DateTime(2021, 7, 4, 10, 11, 12));
      expect(m.description, 'Cumpleaños');
      expect(m.latitude, closeTo(-12.0464, 1e-4));
      expect(m.longitude, closeTo(-77.0428, 1e-4));
      expect(m.hasLocation, isTrue);
    });

    test('sin EXIF: la fecha sale del nombre del archivo', () {
      final m = MetadataReader.fromBytes(fakeJpeg(100), 'x/IMG_20190102_030405.jpg');
      expect(m.taken, DateTime(2019, 1, 2, 3, 4, 5));
      expect(m.camera, isNull);
    });

    test('se guardan al migrar, sobreviven al reinicio y el índice los usa', () async {
      final cloud = FakeCloud(pageSize: 10);
      cloud.add('m0', realJpegWithExif(), name: 'cumple.jpg', date: DateTime(2021, 7, 4, 10, 11, 12));
      var store = await MetadataStore.open(dir.path);
      final e = engine(cloud, mode: DeleteMode.keep, onSaved: (item, file) async {
        final exif = await MetadataReader.read(file, p.relative(file.path, from: dir.path));
        await store.put(exif.merge(MediaMetadata(relPath: exif.relPath, cloudId: item.id, taken: item.taken, description: item.description)));
      });
      await e.start();
      await e.dispose();
      await store.close();

      store = await MetadataStore.open(dir.path);
      expect(store.length, 1);
      final m = store.all.single;
      expect(m.cloudId, 'm0');
      expect(m.camera, 'Samsung Galaxy S23');
      final lib = LibraryIndex(dir.path, maxAge: Duration.zero, metadata: store);
      final it = (await lib.items()).single;
      expect(it.camera, 'Samsung Galaxy S23');
      expect(it.date, DateTime(2021, 7, 4, 10, 11, 12));
      expect(it.hasLocation, isTrue);
      final back = LibraryItem.fromJson(it.toJson())!;
      expect(back.camera, it.camera);
      expect(back.latitude, closeTo(-12.0464, 1e-4));
      await store.close();
    });

    test('completa en segundo plano los archivos que no tenían datos', () async {
      File(p.join(dir.path, 'a', 'uno.jpg'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(realJpegWithExif());
      File(p.join(dir.path, 'a', 'IMG_20200101_101010.jpg')).writeAsBytesSync(fakeJpeg(300));
      final store = await MetadataStore.open(dir.path);
      final n = await store.fillMissing(['a/uno.jpg', 'a/IMG_20200101_101010.jpg']);
      expect(n, 2);
      expect(store['a/uno.jpg']!.camera, 'Samsung Galaxy S23');
      expect(store['a/IMG_20200101_101010.jpg']!.taken, DateTime(2020, 1, 1, 10, 10, 10));
      expect(await store.fillMissing(['a/uno.jpg']), 0, reason: 'no se vuelve a leer');
      await store.close();
    });

    test('línea cortada por un apagón no rompe el archivo', () async {
      final f = File(p.join(dir.path, Ledger.folderName, MetadataStore.fileName));
      f.parent.createSync(recursive: true);
      f.writeAsStringSync('{"path":"a.jpg","make":"Apple","model":"iPhone 14"}\n{"path":"b.jp');
      final store = await MetadataStore.open(dir.path);
      expect(store['a.jpg']!.camera, 'Apple iPhone 14');
      expect(store['b.jpg'], isNull);
      await store.close();
    });
  });
}
