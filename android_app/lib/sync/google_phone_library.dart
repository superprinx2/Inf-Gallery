import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aves/sync/google_picker.dart';
import 'package:path_provider/path_provider.dart';

/// Una foto/video de tu Google Fotos que ya puedes ver en la app (sin laptop).
class GooglePhoneItem {
  final String id;
  final String name;
  final DateTime? created;
  final bool isVideo;
  const GooglePhoneItem({required this.id, required this.name, this.created, required this.isVideo});

  Map<String, Object?> toJson() => {'id': id, 'name': name, if (created != null) 'created': created!.millisecondsSinceEpoch, 'video': isVideo};

  static GooglePhoneItem? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String) return null;
    final c = j['created'];
    return GooglePhoneItem(
      id: j['id'] as String,
      name: (j['name'] as String?) ?? '',
      created: c is int ? DateTime.fromMillisecondsSinceEpoch(c) : null,
      isVideo: j['video'] == true,
    );
  }
}

/// Fotos de Google Fotos vistas con la cuenta de Gmail del CELULAR (Selector oficial de Google).
/// Se guarda una copia liviana para ver (≈2048 px, unos cientos de KB) y su miniatura;
/// el original sigue en tu Google Fotos. No necesita la laptop.
class GooglePhoneLibrary {
  GooglePhoneLibrary._();
  static final GooglePhoneLibrary instance = GooglePhoneLibrary._();

  /// Para pruebas.
  Future<Directory> Function() baseDirProvider = () async => Directory('${(await getApplicationSupportDirectory()).path}/google_fotos');

  Directory? _base;
  List<GooglePhoneItem>? _items;
  Future<void> _writing = Future.value();

  Future<Directory> base() async => _base ??= await baseDirProvider();

  /// Olvida lo cargado (pruebas o cambio de carpeta).
  void reset() {
    _base = null;
    _items = null;
    _writing = Future.value();
  }

  static String safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  Future<File> thumbFile(String id) async => File('${(await base()).path}/thumbs/${safe(id)}.jpg');
  Future<File> viewFile(String id) async => File('${(await base()).path}/vista/${safe(id)}.jpg');
  Future<File> _index() async => File('${(await base()).path}/index.json');

  Future<List<GooglePhoneItem>> items() async {
    if (_items != null) return _items!;
    try {
      final f = await _index();
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        _items = [for (final e in (j is List ? j : const [])) ?GooglePhoneItem.fromJson(e)];
        return _items!;
      }
    } catch (_) {}
    return _items = [];
  }

  bool _has(String id) => _items?.any((e) => e.id == id) ?? false;

  Future<void> _save() {
    final list = List<GooglePhoneItem>.of(_items ?? const []);
    return _writing = _writing.then((_) async {
      final f = await _index();
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(list.map((e) => e.toJson()).toList()));
      await tmp.rename(f.path);
    });
  }

  /// Guarda en la app lo elegido en el selector. Devuelve cuántas se agregaron.
  Future<int> addPicked(
    GooglePhotosPickerApi api,
    List<PickedItem> picked, {
    bool Function()? cancelled,
    void Function(int done, int total, String name)? onProgress,
    int parallel = 6,
  }) async {
    await items();
    var done = 0, added = 0;
    final queue = List<PickedItem>.of(picked);
    Future<void> worker() async {
      while (queue.isNotEmpty && !(cancelled?.call() ?? false)) {
        final it = queue.removeAt(0);
        try {
          if (!_has(it.id)) {
            await api.downloadSized(it, await thumbFile(it.id), 'w400-h400-c');
            if (!it.isVideo) await api.downloadSized(it, await viewFile(it.id), 'w2048-h2048');
            _items!.add(GooglePhoneItem(id: it.id, name: it.filename, created: it.created?.toLocal(), isVideo: it.isVideo));
            added++;
          }
        } catch (_) {
          // Si una falla, seguimos con las demás.
        }
        done++;
        onProgress?.call(done, picked.length, it.filename);
      }
    }

    await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
    await _save();
    return added;
  }

  /// Quita una foto de la app (no la borra de Google Fotos).
  Future<void> remove(String id) async {
    await items();
    _items!.removeWhere((e) => e.id == id);
    for (final f in [await thumbFile(id), await viewFile(id)]) {
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await _save();
  }

  Future<void> clear() async {
    try {
      final d = await base();
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
    _items = [];
  }
}
