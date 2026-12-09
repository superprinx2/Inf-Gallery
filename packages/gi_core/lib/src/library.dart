import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'ledger.dart';
import 'media_metadata.dart';
import 'media_verifier.dart';

/// Una foto o video guardado en la carpeta de la laptop.
class LibraryItem {
  final String id;
  final String relPath;
  final String name;
  final int size;
  final DateTime date;
  final MediaKind kind;
  /// Cámara ("Samsung Galaxy S23"), si se conoce.
  final String? camera;
  final double? latitude;
  final double? longitude;
  final int? width;
  final int? height;
  final String? description;

  const LibraryItem({
    required this.id,
    required this.relPath,
    required this.name,
    required this.size,
    required this.date,
    required this.kind,
    this.camera,
    this.latitude,
    this.longitude,
    this.width,
    this.height,
    this.description,
  });

  bool get hasLocation => latitude != null && longitude != null;

  Map<String, Object?> toJson() {
    final m = <String, Object?>{
      'id': id,
      'name': name,
      'folder': p.dirname(relPath) == '.' ? '' : p.dirname(relPath).replaceAll('\\', '/'),
      'size': size,
      'date': date.millisecondsSinceEpoch,
      'kind': kind.name,
      'camera': camera,
      'lat': latitude,
      'lon': longitude,
      'w': width,
      'h': height,
      'desc': description,
    };
    m.removeWhere((_, v) => v == null);
    return m;
  }

  static LibraryItem? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], name = j['name'], size = j['size'], date = j['date'], kind = j['kind'];
    if (id is! String || name is! String || size is! num || date is! num) return null;
    final folder = j['folder'] is String ? j['folder'] as String : '';
    return LibraryItem(
      id: id,
      relPath: folder.isEmpty ? name : '$folder/$name',
      name: name,
      size: size.toInt(),
      date: DateTime.fromMillisecondsSinceEpoch(date.toInt()),
      kind: MediaKind.values.where((k) => k.name == kind).firstOrNull ?? MediaKind.unknown,
      camera: j['camera'] is String ? j['camera'] as String : null,
      latitude: (j['lat'] as num?)?.toDouble(),
      longitude: (j['lon'] as num?)?.toDouble(),
      width: (j['w'] as num?)?.toInt(),
      height: (j['h'] as num?)?.toInt(),
      description: j['desc'] is String ? j['desc'] as String : null,
    );
  }
}

/// Índice de la carpeta destino para que el celular pueda ver las fotos de la laptop.
class LibraryIndex {
  final String root;
  final Duration maxAge;
  List<LibraryItem> _items = const [];
  DateTime? _scannedAt;
  Future<void>? _scanning;

  /// Metadatos (fecha real, cámara, lugar). Opcional.
  MetadataStore? metadata;

  LibraryIndex(this.root, {this.maxAge = const Duration(minutes: 2), this.metadata});

  /// Cambia cuando cambia el contenido de la carpeta (para que el celular no
  /// vuelva a bajar la lista completa si no hay nada nuevo).
  String rev = '';

  static String idFor(String relPath) => base64Url.encode(utf8.encode(relPath.replaceAll('\\', '/'))).replaceAll('=', '');

  static String? relPathFromId(String id) {
    try {
      final padded = id.padRight((id.length + 3) ~/ 4 * 4, '=');
      return utf8.decode(base64Url.decode(padded));
    } catch (_) {
      return null;
    }
  }

  void invalidate() => _scannedAt = null;

  Future<List<LibraryItem>> items() async {
    final fresh = _scannedAt != null && DateTime.now().difference(_scannedAt!) < maxAge;
    if (!fresh) {
      _scanning ??= _scan().whenComplete(() {
        _scanning = null;
      });
      await _scanning;
    }
    return _items;
  }

  Future<void> _scan() async {
    final dir = Directory(root);
    final out = <LibraryItem>[];
    if (await dir.exists()) {
      await for (final e in dir.list(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        final rel = p.relative(e.path, from: root);
        if (rel.split(RegExp(r'[\\/]')).any((part) => part.startsWith('.'))) continue; // .galeria-infinite, ocultos
        final kind = MediaVerifier.kindOf(e.path);
        if (kind == MediaKind.unknown) continue;
        try {
          final st = await e.stat();
          final m = metadata?[rel];
          out.add(LibraryItem(
            id: idFor(rel),
            relPath: rel,
            name: p.basename(rel),
            size: st.size,
            date: m?.taken ?? st.modified,
            kind: kind,
            camera: m?.camera,
            latitude: m?.hasLocation == true ? m!.latitude : null,
            longitude: m?.hasLocation == true ? m!.longitude : null,
            width: m?.width,
            height: m?.height,
            description: m?.description,
          ));
        } catch (_) {}
      }
    }
    out.sort((a, b) => b.date.compareTo(a.date));
    var h = out.length;
    for (final it in out) {
      h = (h * 31 + it.id.hashCode + it.size + it.date.millisecondsSinceEpoch) & 0x7fffffffffff;
    }
    rev = h.toRadixString(36);
    _items = out;
    _scannedAt = DateTime.now();
  }

  /// Devuelve el archivo SOLO si está dentro de la carpeta y es multimedia.
  File? resolve(String id) {
    final rel = relPathFromId(id);
    if (rel == null || rel.isEmpty) return null;
    final full = p.normalize(p.join(root, rel));
    if (!p.isWithin(p.normalize(root), full)) return null;
    if (rel.split(RegExp(r'[\\/]')).any((part) => part == '..' || part.startsWith('.'))) return null;
    if (MediaVerifier.kindOf(full) == MediaKind.unknown) return null;
    final f = File(full);
    return f.existsSync() ? f : null;
  }
}

/// Genera y guarda miniaturas JPEG (en `.galeria-infinite/miniaturas`) y vistas
/// grandes para el visor del celular (en `.galeria-infinite/vistas`).
///
/// Si se da [native] (en Windows: el motor de miniaturas del sistema), se usa
/// primero: es ~10 veces más rápido y también sirve para videos y HEIC.
class ThumbnailService {
  final String root;
  final int maxSide;
  final int previewSide;
  final Future<List<int>?> Function(String path, int maxSide)? native;
  final int workers;
  int _active = 0;
  final _waiters = <Completer<void>>[];
  final Map<String, Future<File?>> _inFlight = {};
  bool _warmStop = false;
  int warmed = 0;

  ThumbnailService(this.root, {this.maxSide = 360, this.previewSide = 1920, this.native, int? workers})
      : workers = workers ?? (Platform.numberOfProcessors - 1).clamp(2, 6);

  Directory _dir(String name) => Directory(p.join(root, Ledger.folderName, name));

  Future<File?> thumbnailFor(File source) => _get(source, maxSide, 'miniaturas');

  /// Vista grande (lado mayor [previewSide]) para ver la foto en el celular sin
  /// bajar el original de varios MB. También funciona para HEIC.
  Future<File?> previewFor(File source) => _get(source, previewSide, 'vistas');

  Future<File?> _get(File source, int side, String dirName) async {
    final st = await source.stat();
    final key = sha1.convert(utf8.encode('${source.path}|${st.size}|${st.modified.millisecondsSinceEpoch}|$side')).toString();
    final out = File(p.join(_dir(dirName).path, key.substring(0, 2), '$key.jpg'));
    if (await out.exists()) return out;
    // Compatibilidad: miniaturas guardadas por versiones anteriores (sin subcarpeta).
    final old = File(p.join(_dir(dirName).path, '$key.jpg'));
    if (await old.exists()) return old;
    // Ojo: el callback no debe devolver el propio Future (se esperaría a sí mismo).
    return _inFlight[key] ??= _generate(source, out, side).whenComplete(() {
      _inFlight.remove(key);
    });
  }

  Future<File?> _generate(File source, File out, int side) async {
    final kind = MediaVerifier.kindOf(source.path);
    if (kind != MediaKind.image && kind != MediaKind.video) return null;
    while (_active >= workers) {
      final c = Completer<void>();
      _waiters.add(c);
      await c.future;
    }
    _active++;
    try {
      List<int>? bytes;
      final nat = native;
      if (nat != null) {
        try {
          bytes = await nat(source.path, side).timeout(const Duration(seconds: 40));
        } catch (_) {}
      }
      if (bytes == null && kind == MediaKind.image) {
        bytes = await _thumbInIsolate(source.path, side).timeout(const Duration(seconds: 60));
      }
      if (bytes == null) return null;
      await out.parent.create(recursive: true);
      final tmp = File('${out.path}.part');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(out.path);
      return out;
    } catch (_) {
      return null;
    } finally {
      _active--;
      // El último en pedir (lo que el usuario está viendo ahora) va primero.
      if (_waiters.isNotEmpty) _waiters.removeLast().complete();
    }
  }

  /// Prepara en segundo plano las miniaturas de toda la carpeta (las más nuevas
  /// primero), sin estorbar a lo que pide el celular en ese momento.
  Future<void> warmUp(List<File> files) async {
    _warmStop = false;
    for (final f in files) {
      if (_warmStop) return;
      // Cede el paso si el celular está pidiendo miniaturas.
      while (!_warmStop && (_waiters.isNotEmpty || _active >= workers - 1)) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      if (_warmStop) return;
      try {
        if (await thumbnailFor(f) != null) warmed++;
      } catch (_) {}
    }
  }

  void stopWarmUp() => _warmStop = true;

  /// Mantiene las vistas grandes bajo [maxBytes] (borra las menos usadas).
  Future<void> trimPreviews({int maxBytes = 3 * 1024 * 1024 * 1024}) async {
    final d = _dir('vistas');
    if (!await d.exists()) return;
    final files = <File, FileStat>{};
    await for (final e in d.list(recursive: true)) {
      if (e is File) files[e] = await e.stat();
    }
    var total = files.values.fold<int>(0, (s, st) => s + st.size);
    if (total <= maxBytes) return;
    final sorted = files.entries.toList()..sort((a, b) => a.value.accessed.compareTo(b.value.accessed));
    for (final e in sorted) {
      if (total <= maxBytes) break;
      total -= e.value.size;
      try {
        await e.key.delete();
      } catch (_) {}
    }
  }

  static List<int>? makeThumbBytes(String path, int maxSide) {
    final data = File(path).readAsBytesSync();
    final decoded = img.decodeImage(data);
    if (decoded == null) return null;
    final oriented = img.bakeOrientation(decoded);
    final w = oriented.width, h = oriented.height;
    final scale = maxSide / (w > h ? w : h);
    final resized = scale < 1 ? img.copyResize(oriented, width: (w * scale).round(), height: (h * scale).round(), interpolation: img.Interpolation.average) : oriented;
    return img.encodeJpg(resized, quality: 78);
  }
}

/// Función de nivel superior: el cierre solo captura `path` y `side`
/// (un cierre dentro de un método capturaría todo el objeto y no se podría enviar).
Future<List<int>?> _thumbInIsolate(String path, int side) => Isolate.run(() => ThumbnailService.makeThumbBytes(path, side));
