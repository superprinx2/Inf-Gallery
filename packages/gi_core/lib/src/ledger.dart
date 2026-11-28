import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Estados por los que pasa cada foto/video.
enum ItemStatus {
  /// Descargado, verificado y guardado en la laptop. Aún no se borró el original.
  saved,

  /// Original borrado (papelera o permanente). Trabajo terminado.
  deleted,

  /// Algo falló. Se reintentará en la siguiente pasada.
  failed,

  /// Se omitió a propósito (p. ej. no es tuyo o es un formato no soportado).
  skipped,

  /// Copiado y verificado; el original se conserva en la nube (modo "solo copiar").
  kept,
}

class LedgerRecord {
  final String id;
  final ItemStatus status;
  final String? name;
  final String? path;
  final String? sha256;
  final int? size;
  final String? error;
  final int attempts;
  final DateTime time;

  /// Clave extra de la fuente (p. ej. `dedupKey` de Google Fotos) necesaria para borrar.
  final String? key;

  const LedgerRecord({
    required this.id,
    required this.status,
    required this.time,
    this.name,
    this.path,
    this.sha256,
    this.size,
    this.error,
    this.attempts = 0,
    this.key,
  });

  Map<String, Object?> toJson() => {
        'id': id,
        's': status.name,
        't': time.toUtc().toIso8601String(),
        if (name != null) 'n': name,
        if (path != null) 'p': path,
        if (sha256 != null) 'h': sha256,
        if (size != null) 'z': size,
        if (error != null) 'e': error,
        if (attempts != 0) 'a': attempts,
        if (key != null) 'k': key,
      };

  static LedgerRecord? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final s = json['s'];
    if (id is! String || s is! String) return null;
    final status = ItemStatus.values.where((e) => e.name == s).firstOrNull;
    if (status == null) return null;
    return LedgerRecord(
      id: id,
      status: status,
      time: DateTime.tryParse(json['t'] as String? ?? '') ?? DateTime.now(),
      name: json['n'] as String?,
      path: json['p'] as String?,
      sha256: json['h'] as String?,
      size: (json['z'] as num?)?.toInt(),
      error: json['e'] as String?,
      attempts: (json['a'] as num?)?.toInt() ?? 0,
      key: json['k'] as String?,
    );
  }
}

/// Registro de avance persistente (una línea JSON por evento).
///
/// Se guarda dentro de la carpeta destino (`.galeria-infinite/progreso.jsonl`)
/// para que, si el proceso se interrumpe (corte de luz, cierre, sin internet),
/// al volver a abrirlo continúe donde se quedó y nunca repita lo ya hecho.
class Ledger {
  static const folderName = '.galeria-infinite';
  static const fileName = 'progreso.jsonl';

  final File file;
  final Map<String, LedgerRecord> _latest = {};
  RandomAccessFile? _raf;
  Future<void> _queue = Future.value();

  Ledger._(this.file);

  static String pathFor(String destinationRoot) => p.join(destinationRoot, folderName, fileName);

  static Future<Ledger> open(String destinationRoot) async {
    final ledger = Ledger._(File(pathFor(destinationRoot)));
    await ledger._load();
    return ledger;
  }

  Future<void> _load() async {
    await file.parent.create(recursive: true);
    if (await file.exists()) {
      final lines = file.openRead().transform(utf8.decoder).transform(const LineSplitter());
      await for (final line in lines) {
        if (line.trim().isEmpty) continue;
        try {
          final rec = LedgerRecord.fromJson(jsonDecode(line));
          if (rec != null) _latest[rec.id] = rec;
        } catch (_) {
          // Línea dañada (p. ej. corte de luz a mitad de escritura): se ignora.
        }
      }
    }
    _raf = await file.open(mode: FileMode.append);
    // Si la última línea quedó cortada (corte de luz), empezar en línea nueva.
    final len = await _raf!.length();
    if (len > 0) {
      final reader = await file.open();
      try {
        await reader.setPosition(len - 1);
        final last = await reader.readByte();
        if (last != 10) await _raf!.writeByte(10);
      } finally {
        await reader.close();
      }
    }
  }

  LedgerRecord? operator [](String id) => _latest[id];

  bool isFinished(String id) {
    final s = _latest[id]?.status;
    return s == ItemStatus.deleted || s == ItemStatus.skipped || s == ItemStatus.kept;
  }

  Iterable<LedgerRecord> get records => _latest.values;

  Iterable<LedgerRecord> withStatus(ItemStatus status) => _latest.values.where((r) => r.status == status);

  int count(ItemStatus status) => withStatus(status).length;

  int get totalBytesSaved => _latest.values
      .where((r) => r.status == ItemStatus.saved || r.status == ItemStatus.deleted || r.status == ItemStatus.kept)
      .fold(0, (sum, r) => sum + (r.size ?? 0));

  /// Elementos ya copiados a la laptop (con o sin borrar el original).
  int get migratedCount => count(ItemStatus.deleted) + count(ItemStatus.kept);

  /// Busca si ya tenemos guardado un archivo con este hash (evita duplicados).
  LedgerRecord? findBySha(String sha256) {
    for (final r in _latest.values) {
      if (r.sha256 == sha256 && (r.status == ItemStatus.saved || r.status == ItemStatus.deleted || r.status == ItemStatus.kept)) return r;
    }
    return null;
  }

  Future<void> record(LedgerRecord rec) {
    _latest[rec.id] = rec;
    final line = '${jsonEncode(rec.toJson())}\n';
    _queue = _queue.then((_) async {
      final raf = _raf;
      if (raf == null) return;
      await raf.writeString(line);
      await raf.flush();
    });
    return _queue;
  }

  Future<void> close() async {
    await _queue;
    await _raf?.close();
    _raf = null;
  }
}
