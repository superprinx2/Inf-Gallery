import 'dart:async';
import 'dart:io';
import 'dart:math';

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

  /// Ya está en la papelera de Google Fotos (solo falta eliminarla definitivamente).
  final bool inTrash;
  const CleanupMatch(this.cloud, this.local, this.reason, {this.inTrash = false});
}

enum CleanupState { idle, scanning, ready, cleaning, done, needsLogin, error }

class CleanupProgress {
  final CleanupState state;
  final int scanned;
  final int matched;
  final int matchedBytes;
  /// Fotos tuyas en Google Fotos que todavía NO están en la laptop.
  final int missing;

  /// Todas tus fotos de Google, contando las que ya se pasaron a la laptop y se
  /// quitaron de Google (biblioteca + papelera + registro).
  final int total;

  /// Fotos de Google que ya tienen su copia en la laptop.
  final int onLaptop;

  /// Fotos en la papelera de Google que ya tienen copia en la laptop.
  final int trashMatched;
  final int trashBytes;

  /// Paso actual del análisis, para la barra (0..1).
  final double phase;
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
    this.total = 0,
    this.onLaptop = 0,
    this.trashMatched = 0,
    this.trashBytes = 0,
    this.phase = 0,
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
        'total': total,
        'onLaptop': onLaptop,
        'trashMatched': trashMatched,
        'trashBytes': trashBytes,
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
      total: (j['total'] as num?)?.toInt() ?? 0,
      onLaptop: (j['onLaptop'] as num?)?.toInt() ?? 0,
      trashMatched: (j['trashMatched'] as num?)?.toInt() ?? 0,
      trashBytes: (j['trashBytes'] as num?)?.toInt() ?? 0,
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
      total: n.total,
      onLaptop: n.onLaptop,
      trashMatched: n.trashMatched,
      trashBytes: n.trashBytes,
      phase: n.phase,
      deleted: n.deleted,
      failed: n.failed,
      message: n.message,
      log: List.unmodifiable(_log),
    );
    if (!_controller.isClosed) _controller.add(_p);
  }

  CleanupProgress _with(
          {CleanupState? state,
          int? scanned,
          int? matched,
          int? matchedBytes,
          int? missing,
          int? total,
          int? onLaptop,
          int? trashMatched,
          int? trashBytes,
          double? phase,
          int? deleted,
          int? failed,
          Object? message = _k}) =>
      CleanupProgress(
        state: state ?? _p.state,
        scanned: scanned ?? _p.scanned,
        matched: matched ?? _p.matched,
        matchedBytes: matchedBytes ?? _p.matchedBytes,
        missing: missing ?? _p.missing,
        total: total ?? _p.total,
        onLaptop: onLaptop ?? _p.onLaptop,
        trashMatched: trashMatched ?? _p.trashMatched,
        trashBytes: trashBytes ?? _p.trashBytes,
        phase: phase ?? _p.phase,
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

  /// "IMG_1 (2).jpg" → "img_1.jpg": así se reconoce una copia renombrada al guardarse.
  static String _plain(String name) => name.toLowerCase().replaceFirst(RegExp(r' \(\d+\)(?=\.[^.]+$)'), '');

  /// Espera entre reintentos cuando Google falla o limita (en pruebas, cero).
  Duration retryDelay = const Duration(seconds: 3);

  /// Repite una llamada a Google si falla (internet, límites), sin abortar el análisis.
  Future<T> _retry<T>(Future<T> Function() f, String what) async {
    Object? last;
    for (var i = 0; i < 4; i++) {
      if (i > 0) await Future<void>.delayed(retryDelay * (1 << (i - 1)));
      try {
        return await f();
      } on CloudAuthException {
        rethrow;
      } catch (e) {
        last = e;
        _addLog('Google no respondió ($what), reintento ${i + 1}/3…');
      }
    }
    throw StateError('Google Fotos no respondió al $what: $last');
  }

  /// Paso 1: analizar. No borra nada.
  ///
  /// Cuenta TODO: tu biblioteca de Google Fotos (las dos listas), tu papelera y lo
  /// que Inf Gallery ya pasó a la laptop (aunque ya no esté en Google). Así el total
  /// coincide con tus ~N fotos de siempre y se ve cuántas ya están a salvo.
  Future<void> scan({int maxPages = 100000}) async {
    if (_busy) return;
    _busy = true;
    _stop = false;
    _matches.clear();
    _log.clear();
    _addLog('Analizando tu Google Fotos, su papelera y tu carpeta de la laptop…');
    _emit((_) => const CleanupProgress(state: CleanupState.scanning, message: 'Analizando…'));
    try {
      // 1) Laptop: índice por nombre + tamaño (también sin el " (2)" que se agrega al repetir nombres).
      library.invalidate();
      final local = <String, File>{};
      for (final it in await library.items()) {
        final f = library.resolve(it.id);
        if (f == null) continue;
        local.putIfAbsent(_key(it.name, it.size), () => f);
        local.putIfAbsent(_key(_plain(it.name), it.size), () => f);
      }
      // 2) Registro de Inf Gallery: qué fotos de Google ya se guardaron (y dónde).
      final byKey = <String, LedgerRecord>{};
      final safe = <String, File>{}; // id de Google → copia en la laptop
      for (final r in ledger.records) {
        if (!r.id.startsWith(idPrefix)) continue;
        if (r.status != ItemStatus.kept && r.status != ItemStatus.saved && r.status != ItemStatus.deleted) continue;
        final f = _fileOf(r, local);
        if (f == null) continue;
        safe[r.id.substring(idPrefix.length)] = f;
        if (r.key != null) byKey[r.key!] = r;
      }
      _addLog('En tu laptop: ${safe.length} foto(s) que Inf Gallery ya bajó de Google.');
      _emit((_) => _with(onLaptop: safe.length, total: safe.length, phase: 0.05, message: 'Ya hay ${safe.length} foto(s) de Google en tu laptop. Contando Google Fotos…'));

      // 3) Biblioteca de Google (las dos listas, sin duplicados).
      final library_ = <String, CloudItem>{};
      var shared = 0;
      void add(List<CloudItem> items) {
        for (final i in items) {
          if (!i.isOwned) {
            shared++;
            continue;
          }
          library_.putIfAbsent(i.id, () => i);
        }
      }

      void tick(String where) {
        final total = {...library_.keys, ...safe.keys}.length;
        _emit((_) => _with(scanned: library_.length, total: total, phase: 0.1, message: 'Contando tus fotos de Google Fotos ($where)… ${library_.length}'));
      }

      String? cursor;
      for (var page = 0; page < maxPages && !_stop; page++) {
        final pg = await _retry(() => source.listPage(cursor), 'listar tu biblioteca');
        cursor = pg.nextCursor;
        add(pg.items);
        tick('biblioteca');
        if (cursor == null || cursor.isEmpty) break;
      }
      final src = source;
      if (src is RecentCloudSource && !_stop) {
        String? c2;
        for (var page = 0; page < maxPages && !_stop; page++) {
          final pg = await _retry(() => (src as RecentCloudSource).listRecent(c2), 'listar lo subido');
          c2 = pg.nextCursor;
          add(pg.items);
          tick('por fecha de subida');
          if (c2 == null || c2.isEmpty) break;
        }
      }
      // 4) Papelera de Google.
      final trash = <String, CloudItem>{};
      if (src is TrashCloudSource && !_stop) {
        String? c3;
        for (var page = 0; page < maxPages && !_stop; page++) {
          final pg = await _retry(() => (src as TrashCloudSource).listTrash(c3), 'listar la papelera');
          c3 = pg.nextCursor;
          for (final i in pg.items) {
            if (!library_.containsKey(i.id)) trash.putIfAbsent(i.id, () => i);
          }
          _emit((_) => _with(phase: 0.4, message: 'Revisando la papelera de Google Fotos… ${trash.length}'));
          if (c3 == null || c3.isEmpty) break;
        }
      }
      if (_stop) {
        _emit((_) => _with(state: CleanupState.idle, message: 'Análisis detenido.'));
        return;
      }

      // 5) ¿Cuáles ya tienen copia? Primero por el registro (rápido y seguro)…
      final unresolved = <CloudItem>[];
      final unresolvedTrash = <CloudItem>[];
      LedgerRecord? recOf(CloudItem i) {
        final r = ledger['$idPrefix${i.id}'];
        if (r != null && safe.containsKey(i.id)) return r;
        return i.deleteKey != null ? byKey[i.deleteKey] : null;
      }

      void matchByRecord(CloudItem item, bool inTrash, List<CloudItem> rest) {
        final r = recOf(item);
        final f = r == null ? null : safe[r.id.substring(idPrefix.length)];
        if (r != null && f != null) {
          _matches.add(CleanupMatch(item.copyWith(size: r.size, fileName: r.name), f, 'registro', inTrash: inTrash));
          safe.putIfAbsent(item.id, () => f);
        } else {
          rest.add(item);
        }
      }

      for (final i in library_.values) {
        matchByRecord(i, false, unresolved);
      }
      for (final i in trash.values) {
        matchByRecord(i, true, unresolvedTrash);
      }
      // …luego por nombre + tamaño exacto (fotos que llegaron por otro camino).
      if (local.isNotEmpty) {
        for (final (list, inTrash) in [(unresolved, false), (unresolvedTrash, true)]) {
          for (var i = 0; i < list.length && !_stop; i += 100) {
            final chunk = list.sublist(i, min(i + 100, list.length));
            List<CloudItem> got;
            try {
              got = await _retry(() => source.resolve(chunk), 'leer nombres y tamaños');
            } on CloudAuthException {
              rethrow;
            } catch (e) {
              _addLog('No se pudieron leer ${chunk.length} foto(s); se cuentan como pendientes.');
              continue;
            }
            for (final item in got) {
              final name = item.fileName, size = item.size;
              if (name == null || size == null || size <= 0) continue;
              final base = p.basename(name);
              final f = local[_key(base, size)] ?? local[_key(_plain(base), size)];
              if (f != null) {
                _matches.add(CleanupMatch(item, f, 'nombre+tamaño', inTrash: inTrash));
                safe.putIfAbsent(item.id, () => f);
              }
            }
            _emit((_) => _with(phase: 0.5 + 0.5 * (i + chunk.length) / max(1, unresolved.length + unresolvedTrash.length), message: 'Comparando con tu laptop… ${_matches.length} con copia'));
          }
        }
      }

      final inLib = _matches.where((m) => !m.inTrash).toList();
      final inTr = _matches.where((m) => m.inTrash).toList();
      final missing = library_.length - inLib.length;
      final total = {...library_.keys, ...trash.keys, ...safe.keys}.length;
      final onLaptop = safe.length;
      final bytes = inLib.fold<int>(0, (s, m) => s + (m.cloud.size ?? 0));
      final tBytes = inTr.fold<int>(0, (s, m) => s + (m.cloud.size ?? 0));
      _addLog('Total: $total foto(s) tuyas · en tu laptop: $onLaptop · faltan bajar: $missing · en Google con copia: ${inLib.length} · en la papelera con copia: ${inTr.length}'
          '${shared > 0 ? ' · $shared compartidas por otros (no se tocan)' : ''}.');
      final parts = <String>[
        'Tienes $total foto(s) en total: $onLaptop ya están en tu laptop${missing > 0 ? ' y faltan $missing por bajar' : ''}.',
        if (inLib.isNotEmpty) '${inLib.length} siguen ocupando espacio en Google Fotos aunque ya tienes la copia.',
        if (inTr.isNotEmpty) '${inTr.length} están en la papelera de Google con copia en la laptop: puedes eliminarlas definitivamente.',
        if (missing > 0) 'Pulsa "Continuar la migración" para bajar las que faltan.',
      ];
      _emit((_) => _with(
          state: CleanupState.ready,
          scanned: library_.length,
          matched: inLib.length,
          matchedBytes: bytes,
          missing: missing,
          total: total,
          onLaptop: onLaptop,
          trashMatched: inTr.length,
          trashBytes: tBytes,
          phase: 1,
          message: total == 0 ? 'No se pudo leer tu Google Fotos. Revisa que la ventana de Google tenga tu sesión iniciada y vuelve a analizar.' : parts.join(' ')));
    } on CloudAuthException catch (e) {
      _emit((_) => _with(state: CleanupState.needsLogin, message: e.toString()));
    } catch (e) {
      _addLog('Error al analizar: $e');
      _emit((_) => _with(state: CleanupState.error, message: '$e'));
    } finally {
      _busy = false;
    }
  }

  /// La copia de la laptop de un registro: en su ruta, o (si la carpeta se movió o
  /// cambió de letra) la que tenga el mismo nombre y tamaño.
  File? _fileOf(LedgerRecord r, Map<String, File> local) {
    final path = r.path;
    if (path != null && File(path).existsSync()) return File(path);
    final size = r.size;
    if (size == null) return null;
    final name = r.name ?? (path != null ? p.basename(path) : null);
    if (name != null) {
      final f = local[_key(name, size)] ?? local[_key(_plain(name), size)];
      if (f != null) return f;
    }
    if (path != null) return local[_key(p.basename(path), size)];
    return null;
  }

  /// Paso 2: liberar espacio. Foto por foto: vuelve a verificar la copia local y
  /// solo entonces borra el original de Google Fotos.
  ///
  /// [mode] elige desde el asistente: papelera (recuperable 60 días) o
  /// permanente, que además vacía de la papelera las que ya tienen copia.
  Future<void> clean({DeleteMode? mode}) async {
    if (_busy || _matches.isEmpty) return;
    final deleteMode = mode ?? this.deleteMode;
    if (deleteMode == DeleteMode.keep) {
      _emit((_) => _with(state: CleanupState.error, message: 'Elige en Ajustes "Enviar a la papelera" o "Borrar de forma permanente" para liberar espacio.'));
      return;
    }
    if (deleteMode == DeleteMode.permanent && !source.canDeletePermanently) {
      _emit((_) => _with(state: CleanupState.error, message: 'El borrado permanente no está disponible con esta conexión. Usa "Mover a la papelera".'));
      return;
    }
    _busy = true;
    _stop = false;
    _emit((_) => _with(state: CleanupState.cleaning, deleted: 0, failed: 0, message: 'Liberando espacio en Google Fotos…'));
    var deleted = 0, failed = 0;
    try {
      final all = deleteMode == DeleteMode.permanent ? List.of(_matches) : _matches.where((m) => !m.inTrash).toList();
      if (all.isEmpty) {
        _emit((_) => _with(state: CleanupState.ready, message: 'Las fotos con copia ya están en la papelera. Elige "Eliminar definitivamente" para quitarlas del todo.'));
        return;
      }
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
          final lib = ms.where((m) => !m.inTrash).map((m) => m.cloud).toList();
          final tr = ms.where((m) => m.inTrash).map((m) => m.cloud).toList();
          if (lib.isNotEmpty) {
            await source.trash(lib);
            if (deleteMode == DeleteMode.permanent) await source.deletePermanently(lib);
          }
          if (tr.isNotEmpty) await source.deletePermanently(tr);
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
        _emit((_) => _with(
            deleted: deleted,
            failed: failed,
            matched: _matches.where((m) => !m.inTrash).length,
            matchedBytes: _matches.where((m) => !m.inTrash).fold<int>(0, (s, m) => s + (m.cloud.size ?? 0)),
            trashMatched: _matches.where((m) => m.inTrash).length,
            trashBytes: _matches.where((m) => m.inTrash).fold<int>(0, (s, m) => s + (m.cloud.size ?? 0)),
            phase: (i + batch.length) / all.length,
            message: '${deleteMode == DeleteMode.permanent ? 'Eliminando definitivamente' : 'Enviando a la papelera'}… $deleted de ${all.length}'));
      }
      _emit((_) => _with(
          state: _stop ? CleanupState.ready : CleanupState.done,
          message: _stop
              ? 'Detenido. $deleted borradas.'
              : deleteMode == DeleteMode.permanent
                  ? '¡Listo! $deleted foto(s) eliminadas definitivamente de Google Fotos. Siguen a salvo en tu laptop.${failed > 0 ? ' ($failed con problemas: revisa el registro)' : ''}'
                  : '¡Listo! $deleted foto(s) enviadas a la papelera de Google Fotos (recuperables 60 días).${failed > 0 ? ' ($failed con problemas)' : ''}'));
    } on CloudAuthException catch (e) {
      _emit((_) => _with(state: CleanupState.needsLogin, message: e.toString()));
    } finally {
      _busy = false;
    }
  }

  Future<void> dispose() async => _controller.close();
}

const Object _k = Object();
