import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'file_dates.dart';
import 'ledger.dart';
import 'media_verifier.dart';

/// Todos los datos conocidos de una foto o video guardado en la laptop.
///
/// El archivo original nunca se modifica (conserva su EXIF intacto); estos datos
/// se guardan aparte para poder ordenar y filtrar rápido (fecha, cámara, lugar…).
class MediaMetadata {
  final String relPath;
  final String? cloudId;
  final DateTime? taken;
  final int? tzOffsetMinutes;
  final DateTime? uploaded;
  final String? description;
  final String? make;
  final String? model;
  final String? lens;
  final double? latitude;
  final double? longitude;
  final int? width;
  final int? height;
  final double? fNumber;
  final double? exposureSeconds;
  final double? focalLength;
  final int? iso;
  final String? software;

  const MediaMetadata({
    required this.relPath,
    this.cloudId,
    this.taken,
    this.tzOffsetMinutes,
    this.uploaded,
    this.description,
    this.make,
    this.model,
    this.lens,
    this.latitude,
    this.longitude,
    this.width,
    this.height,
    this.fNumber,
    this.exposureSeconds,
    this.focalLength,
    this.iso,
    this.software,
  });

  /// "Samsung Galaxy S23", "Apple iPhone 14"… (sin repetir la marca).
  String? get camera {
    final mk = make?.trim(), md = model?.trim();
    if ((md == null || md.isEmpty) && (mk == null || mk.isEmpty)) return null;
    if (md == null || md.isEmpty) return _title(mk!);
    if (mk == null || mk.isEmpty || md.toLowerCase().startsWith(mk.toLowerCase().split(' ').first)) return md;
    return '${_title(mk)} $md';
  }

  bool get hasLocation => latitude != null && longitude != null && !(latitude == 0 && longitude == 0);

  /// "SAMSUNG"/"samsung" → "Samsung"; "OnePlus" se deja igual.
  static String _title(String s) => s.isEmpty || (s != s.toUpperCase() && s != s.toLowerCase()) ? s : s[0].toUpperCase() + s.substring(1).toLowerCase();

  /// Combina: lo que ya hay se conserva salvo que [other] traiga un dato nuevo.
  MediaMetadata merge(MediaMetadata other) => MediaMetadata(
        relPath: other.relPath,
        cloudId: other.cloudId ?? cloudId,
        taken: other.taken ?? taken,
        tzOffsetMinutes: other.tzOffsetMinutes ?? tzOffsetMinutes,
        uploaded: other.uploaded ?? uploaded,
        description: other.description ?? description,
        make: other.make ?? make,
        model: other.model ?? model,
        lens: other.lens ?? lens,
        latitude: other.latitude ?? latitude,
        longitude: other.longitude ?? longitude,
        width: other.width ?? width,
        height: other.height ?? height,
        fNumber: other.fNumber ?? fNumber,
        exposureSeconds: other.exposureSeconds ?? exposureSeconds,
        focalLength: other.focalLength ?? focalLength,
        iso: other.iso ?? iso,
        software: other.software ?? software,
      );

  Map<String, Object?> toJson() {
    final m = <String, Object?>{
      'path': relPath.replaceAll('\\', '/'),
      'cloudId': cloudId,
      'taken': taken?.millisecondsSinceEpoch,
      'tz': tzOffsetMinutes,
      'uploaded': uploaded?.millisecondsSinceEpoch,
      'description': description,
      'make': make,
      'model': model,
      'lens': lens,
      'lat': latitude,
      'lon': longitude,
      'w': width,
      'h': height,
      'f': fNumber,
      'exp': exposureSeconds,
      'focal': focalLength,
      'iso': iso,
      'software': software,
    };
    m.removeWhere((_, v) => v == null);
    return m;
  }

  static MediaMetadata? fromJson(Object? j) {
    if (j is! Map || j['path'] is! String) return null;
    DateTime? d(Object? v) => v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;
    double? n(Object? v) => v is num ? v.toDouble() : null;
    int? i(Object? v) => v is num ? v.toInt() : null;
    String? s(Object? v) => v is String && v.isNotEmpty ? v : null;
    return MediaMetadata(
      relPath: j['path'] as String,
      cloudId: s(j['cloudId']),
      taken: d(j['taken']),
      tzOffsetMinutes: i(j['tz']),
      uploaded: d(j['uploaded']),
      description: s(j['description']),
      make: s(j['make']),
      model: s(j['model']),
      lens: s(j['lens']),
      latitude: n(j['lat']),
      longitude: n(j['lon']),
      width: i(j['w']),
      height: i(j['h']),
      fNumber: n(j['f']),
      exposureSeconds: n(j['exp']),
      focalLength: n(j['focal']),
      iso: i(j['iso']),
      software: s(j['software']),
    );
  }
}

/// Lee el EXIF del archivo (cámara, lente, fecha original, GPS, medidas, ajustes).
class MetadataReader {
  /// Basta con el inicio del archivo: el EXIF va en la cabecera.
  static const headBytes = 256 * 1024;

  static Future<MediaMetadata> read(File file, String relPath) async {
    Uint8List? head;
    if (MediaVerifier.kindOf(file.path) == MediaKind.image) {
      try {
        final raf = await file.open();
        try {
          head = await raf.read(headBytes);
        } finally {
          await raf.close();
        }
      } catch (_) {}
    }
    return fromBytes(head, relPath);
  }

  static MediaMetadata fromBytes(Uint8List? head, String relPath) {
    final fromName = dateFromFileName(p.basename(relPath));
    if (head == null || head.length < 4 || head[0] != 0xFF || head[1] != 0xD8) {
      return MediaMetadata(relPath: relPath, taken: fromName);
    }
    final size = jpegSize(head);
    img.ExifData? exif;
    try {
      exif = img.decodeJpgExif(head);
    } catch (_) {}
    if (exif == null || exif.isEmpty) return MediaMetadata(relPath: relPath, taken: fromName, width: size?.$1, height: size?.$2);
    final i0 = exif.imageIfd, ex = exif.exifIfd, gps = exif.gpsIfd;
    String? str(img.IfdDirectory d, String tag) {
      final v = d[tag]?.toString().replaceAll('\x00', '').trim();
      return v == null || v.isEmpty ? null : v;
    }

    double? num1(img.IfdDirectory d, String tag) {
      try {
        final v = d[tag]?.toDouble();
        return v == null || v.isNaN || v.isInfinite || v == 0 ? null : v;
      } catch (_) {
        return null;
      }
    }

    int? int1(img.IfdDirectory d, String tag) {
      try {
        final v = d[tag]?.toInt();
        return v == null || v == 0 ? null : v;
      } catch (_) {
        return null;
      }
    }

    double? dms(int tag, int refTag) {
      final v = gps[tag];
      if (v == null) return null;
      try {
        final deg = v.toDouble(0), min = v.length > 1 ? v.toDouble(1) : 0.0, sec = v.length > 2 ? v.toDouble(2) : 0.0;
        var out = deg + min / 60 + sec / 3600;
        final ref = gps[refTag]?.toString().trim().toUpperCase() ?? '';
        if (ref.startsWith('S') || ref.startsWith('W')) out = -out;
        return out.isNaN ? null : out;
      } catch (_) {
        return null;
      }
    }

    final original = parseExifDate(str(ex, 'DateTimeOriginal') ?? str(ex, 'DateTimeDigitized') ?? str(i0, 'DateTime'));
    return MediaMetadata(
      relPath: relPath,
      taken: original ?? fromName,
      description: str(i0, 'ImageDescription'),
      make: str(i0, 'Make'),
      model: str(i0, 'Model'),
      lens: str(ex, 'LensModel'),
      latitude: dms(0x0002, 0x0001),
      longitude: dms(0x0004, 0x0003),
      width: int1(ex, 'PixelXDimension') ?? int1(i0, 'ImageWidth') ?? size?.$1,
      height: int1(ex, 'PixelYDimension') ?? int1(i0, 'ImageHeight') ?? size?.$2,
      fNumber: num1(ex, 'FNumber'),
      exposureSeconds: num1(ex, 'ExposureTime'),
      focalLength: num1(ex, 'FocalLength'),
      iso: int1(ex, 'ISOSpeedRatings'),
      software: str(i0, 'Software'),
    );
  }

  /// Medidas reales leídas del marcador SOF del JPEG (ancho, alto).
  static (int, int)? jpegSize(Uint8List b) {
    var i = 2;
    while (i + 9 < b.length) {
      if (b[i] != 0xFF) return null;
      final marker = b[i + 1];
      if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        i += 2;
        continue;
      }
      final len = (b[i + 2] << 8) | b[i + 3];
      final isSof = marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC;
      if (isSof) {
        final h = (b[i + 5] << 8) | b[i + 6];
        final w = (b[i + 7] << 8) | b[i + 8];
        return w > 0 && h > 0 ? (w, h) : null;
      }
      if (marker == 0xDA || len < 2) return null; // empieza la imagen: sin SOF antes
      i += 2 + len;
    }
    return null;
  }

  /// "2024:03:15 14:22:33" → fecha.
  static DateTime? parseExifDate(String? raw) {
    if (raw == null) return null;
    final m = RegExp(r'(\d{4})[:\-](\d{2})[:\-](\d{2})[ T](\d{2}):(\d{2}):(\d{2})').firstMatch(raw);
    if (m == null) return null;
    final y = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), d = int.parse(m.group(3)!);
    if (y < 1900 || mo < 1 || mo > 12 || d < 1 || d > 31) return null;
    return DateTime(y, mo, d, int.parse(m.group(4)!), int.parse(m.group(5)!), int.parse(m.group(6)!));
  }
}

/// Guarda los metadatos de toda la carpeta en `.galeria-infinite/metadatos.jsonl`.
class MetadataStore {
  static const fileName = 'metadatos.jsonl';
  final String root;
  final Map<String, MediaMetadata> _byPath = {};
  RandomAccessFile? _raf;
  Future<void> _queue = Future.value();
  int _lines = 0;

  MetadataStore._(this.root);

  static String _key(String relPath) => relPath.replaceAll('\\', '/').toLowerCase();

  static Future<MetadataStore> open(String root) async {
    final s = MetadataStore._(root);
    final f = File(p.join(root, Ledger.folderName, fileName));
    await f.parent.create(recursive: true);
    if (await f.exists()) {
      for (final line in const LineSplitter().convert(await f.readAsString())) {
        if (line.trim().isEmpty) continue;
        try {
          final m = MediaMetadata.fromJson(jsonDecode(line));
          if (m != null) {
            final k = _key(m.relPath);
            final prev = s._byPath[k];
            s._byPath[k] = prev == null ? m : prev.merge(m);
            s._lines++;
          }
        } catch (_) {} // línea cortada por un apagón: se ignora
      }
    }
    s._raf = await f.open(mode: FileMode.append);
    // Si el archivo creció mucho por actualizaciones, se reescribe compacto.
    if (s._lines > s._byPath.length * 2 + 1000) await s._compact(f);
    return s;
  }

  Future<void> _compact(File f) async {
    await _raf?.close();
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(_byPath.values.map((m) => '${jsonEncode(m.toJson())}\n').join(), flush: true);
    await tmp.rename(f.path);
    _lines = _byPath.length;
    _raf = await f.open(mode: FileMode.append);
  }

  int get length => _byPath.length;
  MediaMetadata? operator [](String relPath) => _byPath[_key(relPath)];
  Iterable<MediaMetadata> get all => _byPath.values;

  /// Agrega o completa los datos de un archivo.
  Future<void> put(MediaMetadata m) {
    final k = _key(m.relPath);
    final prev = _byPath[k];
    final merged = prev == null ? m : prev.merge(m);
    _byPath[k] = merged;
    final line = '${jsonEncode(merged.toJson())}\n';
    _lines++;
    _queue = _queue.then((_) async {
      final raf = _raf;
      if (raf == null) return;
      await raf.writeString(line);
      await raf.flush();
    });
    return _queue;
  }

  /// Lee el EXIF de los archivos que aún no tienen datos (en segundo plano, de a poco).
  Future<int> fillMissing(Iterable<String> relPaths, {bool Function()? stop, int batch = 40}) async {
    final missing = relPaths.where((r) => this[r] == null).toList();
    var done = 0;
    for (var i = 0; i < missing.length; i += batch) {
      if (stop?.call() ?? false) break;
      final chunk = missing.sublist(i, i + batch > missing.length ? missing.length : i + batch);
      final metas = await _readManyInIsolate(root, chunk);
      for (final j in metas) {
        final m = MediaMetadata.fromJson(j);
        if (m != null) await put(m);
      }
      done += chunk.length;
    }
    return done;
  }

  Future<void> close() async {
    await _queue;
    await _raf?.close();
    _raf = null;
  }
}

/// Nivel superior: el cierre solo captura la carpeta y la lista (no el objeto).
Future<List<Map<String, Object?>>> _readManyInIsolate(String root, List<String> relPaths) => Isolate.run(() => _readMany(root, relPaths));

/// En un isolate: lee la cabecera de cada archivo y extrae su EXIF.
List<Map<String, Object?>> _readMany(String root, List<String> relPaths) {
  final out = <Map<String, Object?>>[];
  for (final rel in relPaths) {
    final f = File(p.join(root, rel));
    Uint8List? head;
    if (MediaVerifier.kindOf(f.path) == MediaKind.image) {
      try {
        final raf = f.openSync();
        try {
          head = raf.readSync(MetadataReader.headBytes);
        } finally {
          raf.closeSync();
        }
      } catch (_) {}
    }
    out.add(MetadataReader.fromBytes(head, rel).toJson());
  }
  return out;
}
