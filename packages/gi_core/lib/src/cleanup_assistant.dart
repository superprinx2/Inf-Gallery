import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'ledger.dart';
import 'library.dart';
import 'media_verifier.dart';
import 'migration_engine.dart';

/// Una foto de Google Fotos cuya copia ya está en la laptop.
class CleanupMatch {
  final CloudItem cloud;
  final File local;

  /// Cómo se reconoció: 'registro' (la migró Inf Gallery) o 'nombre+tamaño'.
  final String reason;
  const CleanupMatch(this.cloud, this.local, this.reason);
}

enum CleanupState { idle, scanning, ready, cleaning, done, needsLogin, error }

class CleanupProgress {
  final CleanupState state;
  final int scanned;
  final int matched;
  final int matchedBytes;
  final int deleted;
  final int failed;
  final String? message;
  final List<String> log;

  const CleanupProgress({
    this.state = CleanupState.idle,
    this.scanned = 0,
    this.matched = 0,
    this.matchedBytes = 0,
    this.deleted = 0,
    this.failed = 0,
    this.message,
    this.log = const [],
  });

  Map<String, Object?> toJson() => {
        'state': state.name,
        'scanned': scanned,
        'matched': matched,
        'matchedBytes': matchedBytes,
        'deleted': deleted,
        'failed': failed,
        'message': message,
      };

  static CleanupProgress fromJson(Object? j) {
    if (j is! Map) return const CleanupProgress();
    return CleanupProgress(
      state: CleanupState.values.where((e) => e.name == j['state']).firstOrNull ?? CleanupState.idle,
      scanned: (j['scanned'] as num?)?.toInt() ?? 0,
      matched: (j['matched'] as num?)?.toInt() ?? 0,
      matchedBytes: (j['matchedBytes'] as num?)?.toInt() ?? 0,
      deleted: (j['deleted'] as num?)?.toInt() ?? 0,
      failed: (j['failed'] as num?)?.toInt() ?? 0,
      message: j['message'] as String?,
    );
  }
}

/// Asistente inteligente de limpieza: revisa toda tu biblioteca de Google Fotos,
/// reconoce las fotos que YA están guardadas en tu laptop y las borra de la nube
/// (papelera o permanente) — siempre volviendo a verificar la copia local antes.
///
/// Reconoce una foto de dos formas:
///  * **registro**: la migró Inf Gallery (modo "solo copiar" o un borrado que quedó pendiente);
///  * **nombre + tamaño exacto**: llegó a la laptop por otro camino (desde el celular,
///    el selector de Google, o copiada a mano).
class CleanupAssistant {
  final CloudSource source;
  final Ledger ledger;
  final LibraryIndex library;
  DeleteMode deleteMode;
  final String idPrefix;

  final _controller = StreamController<CleanupProgress>.broadcast();
  CleanupProgress _p = const CleanupProgress();
  final List<String> _log = [];
  final List<CleanupMatch> _matches = [];
  bool _stop = false;
  bool _busy = false;

  CleanupAssistant({required this.source, required this.ledger, required this.library, this.deleteMode = DeleteMode.trash, this.idPrefix = 'gp:'});

  Stream<CleanupProgress> get progress => _controller.stream;
  CleanupProgress get snapshot => _p;
  List<CleanupMatch> get matches => List.unmodifiable(_matches);
  bool get isBusy => _busy;

  void _emit(CleanupProgress Function(CleanupProgress) f) {
    final n = f(_p);
    _p = CleanupProgress(
      state: n.state,
      scanned: n.scanned,
      matched: n.matched,
      matchedBytes: n.matchedBytes,
      deleted: n.deleted,
      failed: n.failed,
      message: n.message,
      log: List.unmodifiable(_log),
    );
    if (!_controller.isClosed) _controller.add(_p);
  }

  CleanupProgress _with({CleanupState? state, int? scanned, int? matched, int? matchedBytes, int? deleted, int? failed, Object? message = _k}) => CleanupProgress(
        state: state ?? _p.state,
        scanned: scanned ?? _p.scanned,
        matched: matched ?? _p.matched,
        matchedBytes: matchedBytes ?? _p.matchedBytes,
        deleted: deleted ?? _p.deleted,
        failed: failed ?? _p.failed,
        message: identical(message, _k) ? _p.message : message as String?,
      );

  void _addLog(String l) {
    final t = DateTime.now();
    _log.add('${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}  $l');
    if (_log.length > 300) _log.removeRange(0, _log.length - 300);
  }

  void stop() => _stop = true;

  static String _key(String name, int size) => '${name.toLowerCase()}|$size';

  /// Paso 1: analizar. No borra nada; solo encuentra lo que se puede liberar.
  Future<void> scan({int maxPages = 1000}) async {
    if (_busy) return;
    _busy = true;
    _stop = false;
    _matches.clear();
    _log.clear();
    _addLog('Analizando tu Google Fotos y tu carpeta de la laptop…');
    _emit((_) => const CleanupProgress(state: CleanupState.scanning, message: 'Analizando…'));
    try {
      // Índice de la laptop por nombre + tamaño
      library.invalidate();
      final local = <String, File>{};
      for (final it in await library.items()) {
        final f = library.resolve(it.id);
        if (f != null) local[_key(it.name, it.size)] = f;
      }
      String? cursor;
      var scanned = 0;
      for (var page = 0; page < maxPages && !_stop; page++) {
        final pg = await source.listPage(cursor);
        cursor = pg.nextCursor;
        final owned = pg.items.where((i) => i.isOwned).toList();
        // ¿Ya registradas por Inf Gallery?
        final unresolved = <CloudItem>[];
        for (final item in owned) {
          final rec = ledger['$idPrefix${item.id}'];
          if (rec != null && (rec.status == ItemStatus.kept || rec.status == ItemStatus.saved) && rec.path != null && File(rec.path!).existsSync()) {
            _matches.add(CleanupMatch(item.copyWith(size: rec.size, fileName: rec.name), File(rec.path!), 'registro'));
          } else if (rec == null || rec.status != ItemStatus.deleted) {
            unresolved.add(item);
          }
        }
        if (unresolved.isNotEmpty && local.isNotEmpty) {
          for (final item in await source.resolve(unresolved)) {
            final name = item.fileName, size = item.size;
            if (name == null || size == null || size <= 0) continue;
            final f = local[_key(p.basename(name), size)];
            if (f != null) _matches.add(CleanupMatch(item, f, 'nombre+tamaño'));
          }
        }
        scanned += pg.items.length;
        final bytes = _matches.fold<int>(0, (s, m) => s + (m.cloud.size ?? 0));
        _emit((_) => _with(scanned: scanned, matched: _matches.length, matchedBytes: bytes, message: 'Analizando… $scanned revisadas'));
        if (cursor == null || cursor.isEmpty) break;
      }
      final bytes = _matches.fold<int>(0, (s, m) => s + (m.cloud.size ?? 0));
      _addLog('Análisis listo: ${_matches.length} foto(s) de Google Fotos ya están en tu laptop.');
      _emit((_) => _with(
          state: CleanupState.ready,
          matched: _matches.length,
          matchedBytes: bytes,
          message: _matches.isNotEmpty
              ? '${_matches.length} foto(s) ya están en tu laptop y se pueden borrar de Google Fotos.'
              : scanned == 0
                  ? 'No se pudo leer tu Google Fotos. Revisa que la ventana de Google tenga tu sesión iniciada y vuelve a analizar.'
                  : 'Revisé $scanned foto(s) de tu Google Fotos y todavía no están en tu laptop, así que no hay nada que liberar. '
                      'Para traerlas, pulsa "Continuar la migración".'));
    } on CloudAuthException catch (e) {
      _emit((_) => _with(state: CleanupState.needsLogin, message: e.toString()));
    } catch (e) {
      _addLog('Error al analizar: $e');
      _emit((_) => _with(state: CleanupState.error, message: '$e'));
    } finally {
      _busy = false;
    }
  }

  /// Paso 2: liberar espacio. Foto por foto: vuelve a verificar la copia local y
  /// solo entonces borra el original de Google Fotos.
  Future<void> clean() async {
    if (_busy || _matches.isEmpty) return;
    if (deleteMode == DeleteMode.keep) {
      _emit((_) => _with(state: CleanupState.error, message: 'Elige en Ajustes "Enviar a la papelera" o "Borrar de forma permanente" para liberar espacio.'));
      return;
    }
    if (deleteMode == DeleteMode.permanent && !source.canDeletePermanently) {
      _emit((_) => _with(state: CleanupState.error, message: 'Para el borrado permanente, primero enséñale al asistente cómo se hace (Ajustes → Aprender).'));
      return;
    }
    _busy = true;
    _stop = false;
    _emit((_) => _with(state: CleanupState.cleaning, deleted: 0, failed: 0, message: 'Liberando espacio en Google Fotos…'));
    var deleted = 0, failed = 0;
    try {
      for (final m in List.of(_matches)) {
        if (_stop) break;
        final v = await MediaVerifier.verifyFile(m.local, expectedSize: m.reason == 'nombre+tamaño' ? m.cloud.size : null, allowUnknownFormat: true);
        if (!v.ok) {
          failed++;
          _addLog('✗ No se borra ${m.cloud.fileName ?? m.cloud.id}: la copia de la laptop no pasó la verificación (${v.error})');
          _emit((_) => _with(failed: failed));
          continue;
        }
        try {
          await source.trash([m.cloud]);
          if (deleteMode == DeleteMode.permanent) await source.deletePermanently([m.cloud]);
          await ledger.record(LedgerRecord(
            id: '$idPrefix${m.cloud.id}',
            status: ItemStatus.deleted,
            time: DateTime.now(),
            name: m.cloud.fileName ?? p.basename(m.local.path),
            path: m.local.path,
            sha256: v.sha256,
            size: v.size,
            key: m.cloud.deleteKey,
          ));
          _matches.remove(m);
          deleted++;
          _addLog('✓ Liberado de Google Fotos: ${m.cloud.fileName ?? p.basename(m.local.path)}');
          _emit((_) => _with(deleted: deleted, matched: _matches.length, message: 'Liberando espacio… $deleted borradas'));
        } on CloudAuthException {
          rethrow;
        } catch (e) {
          failed++;
          _addLog('✗ ${m.cloud.fileName ?? m.cloud.id}: $e');
          _emit((_) => _with(failed: failed));
        }
      }
      _emit((_) => _with(
          state: _stop ? CleanupState.ready : CleanupState.done,
          message: _stop ? 'Detenido. $deleted borradas.' : '¡Listo! $deleted foto(s) liberadas de Google Fotos${failed > 0 ? ' ($failed con problemas)' : ''}.'));
    } on CloudAuthException catch (e) {
      _emit((_) => _with(state: CleanupState.needsLogin, message: e.toString()));
    } finally {
      _busy = false;
    }
  }

  Future<void> dispose() async => _controller.close();
}

const Object _k = Object();
