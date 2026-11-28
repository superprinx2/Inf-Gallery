import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:gi_core/gi_core.dart';

/// Bytes de un JPEG mínimo con contenido aleatorio (firma válida).
Uint8List fakeJpeg([int size = 2048, int seed = 1]) {
  final rnd = Random(seed);
  final b = Uint8List(size);
  for (var i = 0; i < size; i++) {
    b[i] = rnd.nextInt(256);
  }
  b[0] = 0xFF;
  b[1] = 0xD8;
  b[2] = 0xFF;
  b[3] = 0xE0;
  return b;
}

Uint8List fakeMp4([int size = 4096, int seed = 2]) {
  final b = fakeJpeg(size, seed);
  b.setAll(0, [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32]);
  return b;
}

/// Nube falsa en memoria para probar el motor sin internet.
class FakeCloud implements CloudSource {
  final Map<String, Uint8List> files = {};
  final Map<String, String> names = {};
  final Map<String, DateTime> dates = {};
  final List<String> order = [];
  final Set<String> trashed = {};
  final Set<String> purged = {};
  final Set<String> notOwned = {};
  int pageSize;
  bool permanentAvailable;

  /// Si se define, la descarga de ese id devuelve bytes corruptos.
  final Set<String> corruptDownload = {};

  /// Ids cuya descarga lanza excepción.
  final Set<String> failingDownload = {};

  /// Ids cuyo borrado remoto lanza excepción.
  final Set<String> failingTrash = {};

  /// Lanza CloudAuthException tras N descargas.
  int? authFailAfter;
  int downloads = 0;
  final List<String> callLog = [];

  /// Se llama antes de cada descarga (para simular pausas/cortes).
  void Function(String id)? beforeDownload;

  FakeCloud({this.pageSize = 3, this.permanentAvailable = true});

  void add(String id, Uint8List bytes, {String? name, DateTime? date}) {
    files[id] = bytes;
    names[id] = name ?? '$id.jpg';
    dates[id] = date ?? DateTime(2023, 5, 17, 10);
    order.add(id);
  }

  List<String> get visible => order.where((id) => !trashed.contains(id)).toList();

  @override
  bool get canDeletePermanently => permanentAvailable;

  @override
  Future<CloudPage> listPage(String? cursor) async {
    callLog.add('list:$cursor');
    // Cursor estable (como los tokens reales): posición en la lista completa.
    var pos = cursor == null ? 0 : int.parse(cursor);
    final items = <CloudItem>[];
    while (pos < order.length && items.length < pageSize) {
      final id = order[pos++];
      if (trashed.contains(id)) continue;
      items.add(CloudItem(id: id, deleteKey: 'dk_$id', isOwned: !notOwned.contains(id)));
    }
    final more = order.skip(pos).any((id) => !trashed.contains(id));
    return CloudPage(items, more ? '$pos' : null);
  }

  @override
  Future<List<CloudItem>> resolve(List<CloudItem> items) async =>
      items.map((i) => i.copyWith(fileName: names[i.id], size: files[i.id]!.length, taken: dates[i.id])).toList();

  @override
  Future<void> download(CloudItem item, File target, {void Function(int, int?)? onProgress, CancelToken? cancel}) async {
    beforeDownload?.call(item.id);
    downloads++;
    callLog.add('download:${item.id}');
    if (authFailAfter != null && downloads > authFailAfter!) throw const CloudAuthException();
    if (failingDownload.contains(item.id)) throw const SocketException('sin internet');
    var bytes = files[item.id]!;
    if (corruptDownload.contains(item.id)) bytes = Uint8List.fromList(bytes.sublist(0, bytes.length ~/ 2));
    await target.writeAsBytes(bytes, flush: true);
    onProgress?.call(bytes.length, bytes.length);
  }

  @override
  Future<void> trash(List<CloudItem> items) async {
    for (final i in items) {
      callLog.add('trash:${i.id}');
      if (failingTrash.contains(i.id)) throw StateError('fallo al borrar');
      if (i.deleteKey != 'dk_${i.id}') throw StateError('clave de borrado incorrecta para ${i.id}: ${i.deleteKey}');
      trashed.add(i.id);
    }
  }

  @override
  Future<void> deletePermanently(List<CloudItem> items) async {
    for (final i in items) {
      callLog.add('purge:${i.id}');
      if (!trashed.contains(i.id)) throw StateError('no está en papelera');
      purged.add(i.id);
    }
  }
}

Future<Directory> tempDir(String name) => Directory.systemTemp.createTemp('gi_test_$name');
