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
  /// Fotos tuyas en Google Fotos que todavía NO están en la laptop.
  final int missing;
  final int deleted;
  final int failed;
  final String? message;
  final List<String> log;

  const CleanupProgress({
    this.state = CleanupState.idle,
    this.scanned = 0,
    this.matched = 0,
    this.matchedBytes = 0,
    this.missing = 0,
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
        'missing': missing,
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
      missing: (j['missing'] as num?)?.toInt() ?? 0,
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

  /// Cuántas fotos se borran por petición a Google.
  int batchSize = 25;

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
      missing: n.missing,
      deleted: n.deleted,
      failed: n.failed,
      message: n.message,
      log: List.unmodifiable(_log),
    );
    if (!_controller.isClosed) _controller.add(_p);
  }

  CleanupProgress _with({CleanupState? state, int? scanned, int? matched, int? matchedBytes, int? missing, int? deleted, int? failed, Object? message = _k}) => CleanupProgress(
        state: state ?? _p.state,
        scanned: scanned ?? _p.scanned,
        matched: matched ?? _p.matched,
        matchedBytes: matchedBytes ?? _p.matchedBytes,
        missing: missing ?? _p.missing,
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
      var scanned = 0, missing = 0;
      final seen = <String>{};
      Future<void> handle(List<CloudItem> items) async {
        final fresh = items.where((i) => seen.add(i.id)).toList();
        final owned = fresh.where((i) => i.isOwned).toList();
        final before = _matches.length;
        final unresolved = <CloudItem>[];
        for (final item in owned) {
          final rec = ledger['$idPrefix${item.id}'];
          final hasFile = rec?.path != null && File(rec!.path!).existsSync();
          // Registrada por Inf Gallery con su copia en la laptop. Si dice "borrada"
          // pero sigue en Google, el borrado no se aplicó: se ofrece de nuevo.
          if (rec != null && hasFile && (rec.status == ItemStatus.kept || rec.status == ItemStatus.saved || rec.status == ItemStatus.deleted)) {
            _matches.add(CleanupMatch(item.copyWith(size: rec.size, fileName: rec.name), File(rec.path!), 'registro'));
          } else {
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
        scanned += owned.length;
        missing += owned.length - (_matches.length - before);
        final bytes = _matches.fold<int>(0, (s, m) => s + (m.cloud.size ?? 0));
        _emit((_) => _with(scanned: scanned, matched: _matches.length, matchedBytes: bytes, missing: missing, message: 'Contando tus fotos de Google Fotos… $scanned revisadas'));
      }

      String? cursor;
      for (var page = 0; page < maxPages && !_stop; page++) {
        final pg = await source.listPage(cursor);
        cursor = pg.nextCursor;
        await handle(pg.items);
        if (cursor == null || cursor.isEmpty) break;
      }
      // Segunda lista de Google (por fecha de subida): por si la primera se corta.
      final src = source;
      if (src is RecentCloudSource && !_stop) {
        String? c2;
        for (var page = 0; page < maxPages * 2 && !_stop; page++) {
          final pg = await (src as RecentCloudSource).listRecent(c2);
          c2 = pg.nextCursor;
          await handle(pg.items);
          if (c2 == null || c2.isEmpty) break;
        }
      }
      final bytes = _matches.fold<int>(0, (s, m) => s + (m.cloud.size ?? 0));
      _addLog('Conteo listo: $scanned foto(s) tuyas en Google Fotos · ${_matches.length} ya en la laptop · $missing faltan bajar.');
      final missingNote = missing > 0 ? ' Faltan $missing foto(s) por bajar a tu laptop: pulsa "Continuar la migración".' : '';
      _emit((_) => _with(
          state: CleanupState.ready,
          matched: _matches.length,
          matchedBytes: bytes,
          missing: missing,
          message: scanned == 0
              ? 'No se pudo leer tu Google Fotos. Revisa que la ventana de Google tenga tu sesión iniciada y vuelve a analizar.'
              : _matches.isNotEmpty
                  ? 'Tu Google Fotos tiene $scanned foto(s). ${_matches.length} ya están en tu laptop y se pueden borrar de Google Fotos.$missingNote'
                  : 'Revisé $scanned foto(s) de tu Google Fotos y todavía no están en tu laptop, así que no hay nada que liberar.$missingNote'));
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
      final all = List.of(_matches);
      for (var i = 0; i < all.length && !_stop; i += batchSize) {
        final batch = all.sublist(i, i + batchSize > all.length ? all.length : i + batchSize);
        // 1) Volver a verificar cada copia de la laptop.
        final ok = <(CleanupMatch, VerificationResult)>[];
        for (final m in batch) {
          if (_stop) break;
          final v = await MediaVerifier.verifyFile(m.local, expectedSize: m.reason == 'nombre+tamaño' ? m.cloud.size : null, allowUnknownFormat: true);
          if (v.ok) {
            ok.add((m, v));
          } else {
            failed++;
            _addLog('✗ No se borra ${m.cloud.fileName ?? m.cloud.id}: la copia de la laptop no pasó la verificación (${v.error})');
            _emit((_) => _with(failed: failed));
          }
        }
        if (ok.isEmpty) continue;
        // 2) Borrar en tanda; si la tanda falla, una por una.
        Future<void> delete(List<CleanupMatch> ms) async {
          final items = ms.map((m) => m.cloud).toList();
          await source.trash(items);
          if (deleteMode == DeleteMode.permanent) await source.deletePermanently(items);
        }

        Future<void> done((CleanupMatch, VerificationResult) e) async {
          final (m, v) = e;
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
        }

        try {
          await delete(ok.map((e) => e.$1).toList());
          for (final e in ok) {
            await done(e);
          }
        } on CloudAuthException {
          rethrow;
        } catch (_) {
          for (final e in ok) {
            try {
              await delete([e.$1]);
              await done(e);
            } on CloudAuthException {
              rethrow;
            } catch (err) {
              failed++;
              _addLog('✗ ${e.$1.cloud.fileName ?? e.$1.cloud.id}: $err');
            }
          }
        }
        _emit((_) => _with(deleted: deleted, failed: failed, matched: _matches.length, message: 'Liberando espacio… $deleted borradas'));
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
