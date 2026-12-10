import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'destination_layout.dart';
import 'ledger.dart';
import 'media_verifier.dart';

/// Un elemento (foto o video) que vive en la nube.
class CloudItem {
  final String id;
  final String? deleteKey;
  final String? fileName;
  final int? size;
  final DateTime? taken;
  final String? thumbUrl;
  final bool isOwned;
  /// Descripción escrita en Google Fotos.
  final String? description;
  /// Cuándo se subió a Google Fotos.
  final DateTime? uploaded;
  /// Zona horaria de la toma, en minutos respecto a UTC.
  final int? tzOffsetMinutes;

  const CloudItem({
    required this.id,
    this.deleteKey,
    this.fileName,
    this.size,
    this.taken,
    this.thumbUrl,
    this.isOwned = true,
    this.description,
    this.uploaded,
    this.tzOffsetMinutes,
  });

  CloudItem copyWith({String? fileName, int? size, DateTime? taken, String? deleteKey, String? description, DateTime? uploaded, int? tzOffsetMinutes}) => CloudItem(
        id: id,
        deleteKey: deleteKey ?? this.deleteKey,
        fileName: fileName ?? this.fileName,
        size: size ?? this.size,
        taken: taken ?? this.taken,
        thumbUrl: thumbUrl,
        isOwned: isOwned,
        description: description ?? this.description,
        uploaded: uploaded ?? this.uploaded,
        tzOffsetMinutes: tzOffsetMinutes ?? this.tzOffsetMinutes,
      );
}

class CloudPage {
  final List<CloudItem> items;
  final String? nextCursor;
  const CloudPage(this.items, this.nextCursor);
}

/// La sesión con la nube expiró o no hay sesión iniciada.
class CloudAuthException implements Exception {
  final String message;
  const CloudAuthException([this.message = 'Debes iniciar sesión en Google Fotos']);
  @override
  String toString() => message;
}

/// Fuente de fotos en la nube (Google Fotos u otra, o una falsa para pruebas).
abstract class CloudSource {
  Future<CloudPage> listPage(String? cursor);

  /// Completa nombre de archivo, tamaño exacto y fecha.
  Future<List<CloudItem>> resolve(List<CloudItem> items);

  /// Descarga el original en [target]. Debe lanzar excepción si falla.
  Future<void> download(CloudItem item, File target, {void Function(int received, int? total)? onProgress, CancelToken? cancel});

  Future<void> trash(List<CloudItem> items);

  Future<void> deletePermanently(List<CloudItem> items);

  bool get canDeletePermanently;
}

class CancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class CancelledException implements Exception {
  const CancelledException();
  @override
  String toString() => 'Cancelado';
}

/// Qué hacer con el original en la nube después de copiarlo y verificarlo.
enum DeleteMode { trash, permanent, keep }

extension DeleteModeX on DeleteMode {
  String get id => name;
  static DeleteMode parse(String? id) => switch (id) {
        'permanent' => DeleteMode.permanent,
        'keep' => DeleteMode.keep,
        _ => DeleteMode.trash,
      };
}

/// Fuente que puede listar primero lo subido más recientemente (para vigilar novedades).
abstract class RecentCloudSource {
  Future<CloudPage> listRecent(String? cursor);
}

/// Fuente que puede renovar su sesión (p. ej. recargar la página de Google Fotos,
/// cuyos permisos internos caducan tras varias horas).
abstract class RefreshableCloudSource {
  Future<void> refreshSession();
}

/// Fuente que puede listar su papelera.
abstract class TrashCloudSource {
  Future<CloudPage> listTrash(String? cursor);
}

enum EngineState { idle, running, pausing, paused, needsLogin, finished, error }

class EngineProgress {
  final EngineState state;
  final int found;
  final int migrated;
  final int alreadyDone;
  final int failed;
  final int bytes;
  final String? currentName;
  final String? currentThumb;
  final int currentReceived;
  final int? currentTotal;
  final double bytesPerSecond;
  final String? message;
  final List<String> log;
  /// Descargas en curso al mismo tiempo.
  final int active;

  /// Fotos que siguen en Google Fotos sin pasar a la laptop al terminar una pasada
  /// (se reintentan solas). 0 = de verdad no queda nada.
  final int remaining;

  /// Fotos tuyas que hay en Google Fotos según el conteo inicial (0 = aún sin contar).
  final int googleTotal;

  /// true mientras cuenta las fotos de Google Fotos antes de empezar a bajarlas.
  final bool counting;

  const EngineProgress({
    this.state = EngineState.idle,
    this.found = 0,
    this.migrated = 0,
    this.alreadyDone = 0,
    this.failed = 0,
    this.bytes = 0,
    this.currentName,
    this.currentThumb,
    this.currentReceived = 0,
    this.currentTotal,
    this.bytesPerSecond = 0,
    this.message,
    this.log = const [],
    this.active = 0,
    this.remaining = 0,
    this.googleTotal = 0,
    this.counting = false,
  });

  Map<String, Object?> toJson() => {
        'state': state.name,
        'found': found,
        'migrated': migrated,
        'alreadyDone': alreadyDone,
        'failed': failed,
        'bytes': bytes,
        'currentName': currentName,
        'currentReceived': currentReceived,
        'currentTotal': currentTotal,
        'bytesPerSecond': bytesPerSecond,
        'message': message,
        'active': active,
        'remaining': remaining,
        'googleTotal': googleTotal,
        'counting': counting,
      };

  static EngineProgress fromJson(Map<String, Object?> j) => EngineProgress(
        state: EngineState.values.where((e) => e.name == j['state']).firstOrNull ?? EngineState.idle,
        found: (j['found'] as num?)?.toInt() ?? 0,
        migrated: (j['migrated'] as num?)?.toInt() ?? 0,
        alreadyDone: (j['alreadyDone'] as num?)?.toInt() ?? 0,
        failed: (j['failed'] as num?)?.toInt() ?? 0,
        bytes: (j['bytes'] as num?)?.toInt() ?? 0,
        currentName: j['currentName'] as String?,
        currentReceived: (j['currentReceived'] as num?)?.toInt() ?? 0,
        currentTotal: (j['currentTotal'] as num?)?.toInt(),
        bytesPerSecond: (j['bytesPerSecond'] as num?)?.toDouble() ?? 0,
        message: j['message'] as String?,
        active: (j['active'] as num?)?.toInt() ?? 0,
        remaining: (j['remaining'] as num?)?.toInt() ?? 0,
        googleTotal: (j['googleTotal'] as num?)?.toInt() ?? 0,
        counting: j['counting'] == true,
      );
}

/// Motor que migra la nube a la laptop **foto por foto**:
/// descargar → verificar → mover a su carpeta → registrar → borrar el original → registrar.
///
/// El original **solo** se borra si la copia local pasó la verificación.
/// Todo queda en el [Ledger], así una interrupción nunca obliga a empezar de cero.
class MigrationEngine {
  final CloudSource source;
  final Ledger ledger;
  final DestinationLayout layout;
  DeleteMode deleteMode;
  final int maxConsecutiveErrors;
  final int maxAttemptsPerItem;
  final Future<int?> Function()? freeBytes;
  final int minFreeBytes;
  final String idPrefix;

  /// Cuántas fotos se descargan al mismo tiempo (1–20), o [maxConcurrency] = "Máx":
  /// sube sola mientras todo va bien y baja si el internet o Google no dan más.
  int concurrency;

  static const maxConcurrency = 0;

  /// Tras tantos intentos fallidos (en varias pasadas), una foto deja de contar
  /// como pendiente: se muestra en la lista "No se pudieron bajar" con el motivo,
  /// y solo se reintenta cuando el usuario lo pide.
  static int stuckAfterAttempts = 9;

  bool _isStuck(String id) {
    final r = ledger[id];
    return r != null && isStuckRecord(r);
  }

  /// Falló al bajar, o ya está en la laptop pero Google no deja borrarla, muchas veces.
  static bool isStuckRecord(LedgerRecord r) => (r.status == ItemStatus.failed || r.status == ItemStatus.saved) && r.attempts >= stuckAfterAttempts;

  /// Fotos de esta fuente que Google no deja bajar (con su motivo).
  List<LedgerRecord> get stuckItems => ledger.records.where((r) => r.id.startsWith(idPrefix) && isStuckRecord(r)).toList();

  /// "Reintentar": vuelve a intentar las que no se pudieron bajar.
  Future<int> retryStuck() async {
    final list = stuckItems;
    for (final r in list) {
      await ledger.record(LedgerRecord(id: r.id, status: r.status, time: DateTime.now(), name: r.name, path: r.path, sha256: r.sha256, size: r.size, error: r.error, attempts: 0, key: r.key));
    }
    return list.length;
  }
  static const maxWorkers = 48;
  bool get isMax => concurrency <= 0;

  /// Busca en la laptop una copia que ya exista (mismo nombre y tamaño) para no
  /// volver a descargarla, p. ej. tras reinstalar o si llegó por otro camino.
  final Future<File?> Function(CloudItem item)? findExisting;

  /// Se llama con cada foto guardada (para registrar sus metadatos).
  final Future<void> Function(CloudItem item, File file)? onSaved;

  /// Espera base tras un error (se duplica con cada error seguido, máx. 60 s):
  /// si Google limita las descargas, el programa baja el ritmo en vez de rendirse.
  Duration backoffBase;

  final _controller = StreamController<EngineProgress>.broadcast();
  EngineProgress _p = const EngineProgress();
  final List<String> _log = [];
  bool _pauseRequested = false;
  CancelToken? _cancel;
  Future<void>? _running;

  MigrationEngine({
    required this.source,
    required this.ledger,
    required this.layout,
    this.deleteMode = DeleteMode.trash,
    this.maxConsecutiveErrors = 8,
    this.maxAttemptsPerItem = 3,
    this.freeBytes,
    this.minFreeBytes = 512 * 1024 * 1024,
    this.idPrefix = 'gp:',
    this.concurrency = 1,
    this.findExisting,
    this.onSaved,
    this.backoffBase = Duration.zero,
  }) {
    _p = EngineProgress(
      migrated: idPrefix == 'gp:' ? ledger.migratedCount : ledger.records.where((r) => r.id.startsWith(idPrefix) && (r.status == ItemStatus.kept || r.status == ItemStatus.deleted)).length,
      bytes: ledger.totalBytesSaved,
    );
  }

  Stream<EngineProgress> get progress => _controller.stream;
  EngineProgress get snapshot => _p;
  bool get isRunning => _running != null;

  void _emit(EngineProgress Function(EngineProgress) update) {
    final next = update(_p);
    _p = EngineProgress(
      state: next.state,
      found: next.found,
      migrated: next.migrated,
      alreadyDone: next.alreadyDone,
      failed: next.failed,
      bytes: next.bytes,
      currentName: next.currentName,
      currentThumb: next.currentThumb,
      currentReceived: next.currentReceived,
      currentTotal: next.currentTotal,
      bytesPerSecond: next.bytesPerSecond,
      message: next.message,
      log: List.unmodifiable(_log),
      active: _active,
      remaining: next.remaining,
      googleTotal: next.googleTotal,
      counting: next.counting,
    );
    if (!_controller.isClosed) _controller.add(_p);
  }

  void _addLog(String line) {
    final now = DateTime.now();
    final ts = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    _log.add('$ts  $line');
    if (_log.length > 300) _log.removeRange(0, _log.length - 300);
  }

  EngineProgress _with({
    EngineState? state,
    int? found,
    int? migrated,
    int? alreadyDone,
    int? failed,
    int? bytes,
    Object? currentName = _keep,
    Object? currentThumb = _keep,
    int? currentReceived,
    Object? currentTotal = _keep,
    double? bytesPerSecond,
    Object? message = _keep,
    int? remaining,
    int? googleTotal,
    bool? counting,
  }) =>
      EngineProgress(
        state: state ?? _p.state,
        found: found ?? _p.found,
        migrated: migrated ?? _p.migrated,
        alreadyDone: alreadyDone ?? _p.alreadyDone,
        failed: failed ?? _p.failed,
        bytes: bytes ?? _p.bytes,
        currentName: identical(currentName, _keep) ? _p.currentName : currentName as String?,
        currentThumb: identical(currentThumb, _keep) ? _p.currentThumb : currentThumb as String?,
        currentReceived: currentReceived ?? _p.currentReceived,
        currentTotal: identical(currentTotal, _keep) ? _p.currentTotal : currentTotal as int?,
        bytesPerSecond: bytesPerSecond ?? _p.bytesPerSecond,
        message: identical(message, _keep) ? _p.message : message as String?,
        remaining: remaining ?? _p.remaining,
        googleTotal: googleTotal ?? _p.googleTotal,
        counting: counting ?? _p.counting,
      );

  /// Inicia o reanuda. Si ya está corriendo no hace nada.
  Future<void> start({bool recentOnly = false, List<CloudItem>? only}) {
    if (_running != null) return _running!;
    _pauseRequested = false;
    _cancel = CancelToken();
    final run = (only != null ? _runSelected(only) : _run(recentOnly: recentOnly)).whenComplete(() {
      _running = null;
      _cancel = null;
    });
    _running = run;
    return run;
  }

  /// Pide pausar: termina de forma segura (nunca deja un borrado a medias).
  void pause() {
    if (_running == null) return;
    _pauseRequested = true;
    _cancel?.cancel();
    _emit((_) => _with(state: EngineState.pausing, message: 'Pausando de forma segura…'));
  }

  Future<void> dispose() async {
    pause();
    try {
      await _running;
    } catch (_) {}
    await _controller.close();
  }

  String _ledgerId(CloudItem item) => '$idPrefix${item.id}';

  Directory get _tmpDir => Directory(p.join(layout.root, Ledger.folderName, 'tmp'));

  String get _modeLabel => switch (deleteMode) {
        DeleteMode.permanent => 'borrado permanente',
        DeleteMode.keep => 'solo copiar, se conservan en la nube',
        DeleteMode.trash => 'enviar a papelera',
      };

  int _active = 0;
  int _consecutiveErrors = 0;
  int get _workers => isMax ? maxWorkers : concurrency.clamp(1, 20);
  int get _errorLimit => maxConsecutiveErrors > _workers * 2 ? maxConsecutiveErrors : _workers * 2;

  /// Procesa [items] con varias descargas a la vez. Un error grave (sesión,
  /// demasiados errores seguidos, sin espacio) detiene a todos los trabajadores.
  Future<void> _pool(List<CloudItem> items, Future<void> Function(CloudItem item) work) async {
    var next = 0;
    Object? fatal;
    StackTrace? fatalStack;
    Future<void> worker(int index) async {
      while (!_pauseRequested && fatal == null && next < items.length) {
        // Si Google está limitando, algunos trabajadores esperan su turno.
        if (index >= _dynWorkers) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          continue;
        }
        final item = items[next++];
        try {
          await work(item);
        } catch (e, st) {
          fatal ??= e;
          fatalStack ??= st;
        }
      }
    }

    final n = items.length < _workers ? items.length : _workers;
    await Future.wait([for (var i = 0; i < n; i++) worker(i)]);
    if (fatal != null) Error.throwWithStackTrace(fatal!, fatalStack!);
  }

  /// Procesa una foto y lleva la cuenta de errores seguidos.
  Future<bool> _processCounted(CloudItem item) async {
    final ok = await _processOne(item);
    _markProgress(_ledgerId(item));
    if (ok) {
      _consecutiveErrors = 0;
      _backoffSteps = 0;
      if (++_okStreak >= (isMax ? 10 : 20) && _dynWorkers < _workers) {
        _okStreak = 0;
        _dynWorkers = (_dynWorkers + (isMax ? 2 : 1)).clamp(1, _workers);
        _peakWorkers = _dynWorkers > _peakWorkers ? _dynWorkers : _peakWorkers;
      }
    } else {
      _okStreak = 0;
      // Menos descargas a la vez y una pausa que crece con cada error seguido.
      if (_dynWorkers > 2) _dynWorkers = (_dynWorkers / 2).ceil();
      if (backoffBase > Duration.zero) {
        final ms = backoffBase.inMilliseconds * (1 << (_backoffSteps < 5 ? _backoffSteps : 5));
        _backoffSteps++;
        await Future<void>.delayed(Duration(milliseconds: ms > 60000 ? 60000 : ms));
      }
      if (++_consecutiveErrors >= _errorLimit) {
        throw StateError('Demasiados errores seguidos ($_consecutiveErrors). Revisa tu internet o la sesión de Google.');
      }
    }
    return ok;
  }

  int _dynWorkers = 1;
  int _peakWorkers = 0;

  /// Descargas a la vez que el modo "Máx" alcanzó en esta pasada.
  int get peakWorkers => _peakWorkers;
  int get currentWorkers => _dynWorkers;
  int _okStreak = 0;
  int _backoffSteps = 0;

  /// Intentos de cada foto en ESTA pasada: una foto que falló se vuelve a
  /// intentar en la próxima ejecución (antes quedaba saltada para siempre).
  final Map<String, int> _runTries = {};
  final Set<String> _seenOwned = {};
  final Set<String> _seenShared = {};
  int _pagesListed = 0;

  /// Fotos que faltan pasar a la laptop (según el conteo y lo que se va viendo).
  final Set<String> _toDo = {};

  bool _isDone(String id) {
    final s = ledger[id]?.status;
    return s == ItemStatus.kept || s == ItemStatus.deleted;
  }

  void _markProgress(String id) {
    if (_toDo.isEmpty || !_isDone(id)) return;
    if (_toDo.remove(id)) _emit((_) => _with(remaining: _toDo.length));
  }

  /// ¿Esta foto de Google necesita trabajo? (sin efectos secundarios)
  bool _needsWork(CloudItem item) {
    if (!item.isOwned) return false;
    final rec = ledger[_ledgerId(item)];
    final status = rec?.status;
    if (status == ItemStatus.kept) return false;
    if (status == ItemStatus.deleted && deleteMode == DeleteMode.keep) return false;
    if (_isStuck(_ledgerId(item))) return false;
    return true; // nueva, fallida, guardada sin borrar, o "borrada" que sigue en Google
  }

  /// Paso 1: cuenta TODAS tus fotos de Google Fotos (las dos listas de Google)
  /// antes de bajar nada, para que el avance sea real.
  Future<List<CloudItem>> _census() async {
    _censusShortBy = 0;
    final expected = _expectedOwned();
    List<CloudItem>? best;
    var bestOwned = -1;
    for (var attempt = 0; attempt < 3; attempt++) {
      final src = source;
      if (src is RefreshableCloudSource && (attempt > 0 || (_sinceRefresh.isRunning && _sinceRefresh.elapsed > refreshEvery))) {
        try {
          _emit((_) => _with(counting: true, message: 'Renovando la conexión con Google Fotos…'));
          await (src as RefreshableCloudSource).refreshSession();
          _sinceRefresh
            ..reset()
            ..start();
        } on CloudAuthException {
          rethrow;
        } catch (e) {
          _addLog('No se pudo renovar la conexión con Google: $e');
        }
      }
      if (!_sinceRefresh.isRunning) _sinceRefresh.start();
      final items = await _countOnce();
      if (_pauseRequested) return const [];
      final owned = items.where((i) => i.isOwned).length;
      final agrees = bestOwned >= 0 && (owned - bestOwned).abs() <= max(2, bestOwned ~/ 100);
      if (owned > bestOwned) {
        best = items;
        bestOwned = owned;
      }
      if (expected == null || owned >= expected * 0.95 || expected - owned <= 20) break;
      if (agrees && owned > 0) {
        _addLog('Google confirma $owned foto(s) (antes había ~$expected; quizá borraste algunas en Google Fotos).');
        break;
      }
      _addLog('Google devolvió una lista incompleta ($owned de ~$expected foto(s)). Se renueva la conexión y se vuelve a contar.');
      if (attempt == 2) {
        // Nunca se detiene por esto: se baja lo que Google muestra, ese número pasa
        // a ser la nueva referencia, y al final no se dice "completa" sin volver a mirar.
        _censusShortBy = expected - bestOwned;
        _addLog('Google sigue mostrando $bestOwned de ~$expected foto(s). Se continúa con esas y se volverá a revisar al terminar.');
      }
    }
    final items = best ?? const <CloudItem>[];
    if (bestOwned <= 0 && expected != null && expected > 20) {
      // Google no entregó la lista (pasa si la página de Google no terminó de cargar).
      // Nunca se da por terminada así: se reintenta sola en unos minutos.
      throw StateError('${idPrefix == 'gd:' ? 'Google Drive' : 'Google Fotos'} no entregó tu lista de fotos (0 de ~$expected). No se da por terminada: '
          'se reintenta sola en unos minutos. Si sigue igual, cierra y abre la ventana de Google.');
    }
    await _saveCount(bestOwned);
    return _finishCensus(items);
  }

  /// En esta pasada Google mostró menos fotos de las esperadas (0 = normal).
  int _censusShortBy = 0;

  /// Renovar la sesión de Google al empezar cada pasada si pasó este tiempo.
  Duration refreshEvery = const Duration(minutes: 30);
  final Stopwatch _sinceRefresh = Stopwatch();

  /// Archivos propios de esta fuente (Google Fotos usa los nombres de siempre).
  String get _suffix => idPrefix == 'gp:' ? '' : '_${idPrefix.replaceAll(RegExp(r'[^a-z0-9]'), '')}';
  File get _countFile => File(p.join(layout.root, Ledger.folderName, 'conteo$_suffix.json'));
  Iterable<LedgerRecord> get _mine => ledger.records.where((r) => r.id.startsWith(idPrefix));

  /// Cuántas fotos tuyas debería haber en Google según el último conteo bueno,
  /// descontando las que Inf Gallery borró desde entonces.
  int? _expectedOwned() {
    try {
      if (!_countFile.existsSync()) return null;
      final j = jsonDecode(_countFile.readAsStringSync()) as Map;
      final owned = (j['owned'] as num).toInt();
      final at = DateTime.parse(j['at'] as String);
      // Lo borrado desde entonces (por la migración o por el asistente de limpieza).
      final removed = _mine.where((r) => r.status == ItemStatus.deleted && r.time.isAfter(at)).length;
      final e = owned - removed;
      return e > 0 ? e : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveCount(int owned) async {
    if (owned <= 0) return;
    try {
      await _countFile.parent.create(recursive: true);
      await _countFile.writeAsString(jsonEncode({'owned': owned, 'at': DateTime.now().toIso8601String()}));
    } catch (_) {}
  }

  Future<List<CloudItem>> _countOnce() async {
    final all = <String, CloudItem>{};
    var shared = 0;
    void add(List<CloudItem> items) {
      for (final i in items) {
        if (all.containsKey(i.id)) continue;
        all[i.id] = i;
        if (!i.isOwned) shared++;
      }
    }

    void tick() => _emit((_) => _with(
        counting: true,
        googleTotal: all.length - shared,
        message: 'Contando tus fotos en Google Fotos… ${all.length - shared} encontradas'));
    var libItems = 0, recentItems = 0;
    String? cursor;
    do {
      if (_pauseRequested) return const [];
      final page = await source.listPage(cursor);
      libItems += page.items.length;
      _pagesListed++;
      cursor = page.nextCursor;
      add(page.items);
      tick();
    } while (cursor != null && cursor.isNotEmpty);
    final src = source;
    if (src is RecentCloudSource) {
      String? c2;
      var pages = 0;
      do {
        if (_pauseRequested) return const [];
        final page = await (src as RecentCloudSource).listRecent(c2);
        recentItems += page.items.length;
        _pagesListed++;
        pages++;
        c2 = page.nextCursor;
        add(page.items);
        tick();
      } while (c2 != null && c2.isNotEmpty && pages < 5000);
    }
    _addLog('Listas de Google: biblioteca $libItems · subidas recientes $recentItems · distintas ${all.length} (tuyas ${all.length - shared}, compartidas $shared).');
    return all.values.toList();
  }

  List<CloudItem> _finishCensus(List<CloudItem> items) {
    final shared = items.where((i) => !i.isOwned).length;
    final all = items;
    final todo = items.where(_needsWork).toList();
    _toDo
      ..clear()
      ..addAll(todo.map(_ledgerId));
    final owned = all.length - shared;
    _addLog('Conteo: $owned foto(s) tuyas en Google Fotos; faltan ${todo.length} por pasar a la laptop${shared > 0 ? ' ($shared compartidas por otras personas)' : ''}.');
    _emit((_) => _with(
        counting: false,
        googleTotal: owned,
        found: owned,
        remaining: todo.length,
        message: todo.isEmpty ? 'Revisando…' : 'Faltan ${todo.length} de $owned foto(s). Migrando…'));
    return items;
  }

  bool _triedEnough(String id) => (_runTries[id] ?? 0) >= maxAttemptsPerItem;
  void _countTry(String id) => _runTries[id] = (_runTries[id] ?? 0) + 1;

  void _resetRun() {
    _runTries.clear();
    _seenOwned.clear();
    _seenShared.clear();
    _pagesListed = 0;
    _toDo.clear();
    _dynWorkers = isMax ? 12 : _workers;
    _peakWorkers = _dynWorkers;
    _okStreak = 0;
    _backoffSteps = 0;
  }

  /// Revisa una página: decide qué falta y lo procesa. Devuelve si hubo trabajo.
  Future<bool> _handlePage(List<CloudItem> items, {required void Function(int) onSeen}) async {
    var didWork = false;
    var consecutiveErrors = 0;
    final pending = <CloudItem>[];
    for (final item in items) {
      final id = _ledgerId(item);
      onSeen(1);
      if (!item.isOwned) {
        _seenShared.add(id);
        if (ledger[id]?.status != ItemStatus.skipped) {
          await ledger.record(LedgerRecord(id: id, status: ItemStatus.skipped, time: DateTime.now(), error: 'Compartido por otra persona'));
        }
        continue;
      }
      _seenOwned.add(id);
      final rec = ledger[id];
      final status = rec?.status;
      if (status == ItemStatus.kept) continue;
      if (status == ItemStatus.deleted && deleteMode == DeleteMode.keep) continue;
      if (_triedEnough(id) || _isStuck(id)) continue;
      if (status == ItemStatus.deleted || status == ItemStatus.saved) {
        // Ya está en la laptop. Si sigue apareciendo en Google, el borrado no se
        // completó: se vuelve a borrar (solo si la copia local sigue bien).
        if (_pauseRequested) break;
        if (rec!.path == null || !File(rec.path!).existsSync()) {
          if (status == ItemStatus.deleted) {
            // El archivo ya no está en la laptop: se vuelve a descargar.
            _countTry(id);
            _toDo.add(id);
            pending.add(item);
          }
          continue;
        }
        _countTry(id);
        _toDo.add(id);
        final ok = await _retryDelete(LedgerRecord(id: rec.id, status: ItemStatus.saved, time: rec.time, name: rec.name, path: rec.path, sha256: rec.sha256, size: rec.size, key: item.deleteKey ?? rec.key, attempts: rec.attempts));
        didWork = true;
        _markProgress(id);
        consecutiveErrors = ok ? 0 : consecutiveErrors + 1;
        if (consecutiveErrors >= maxConsecutiveErrors) {
          throw StateError('Demasiados errores seguidos ($consecutiveErrors). Revisa tu internet o la sesión de Google.');
        }
        continue;
      }
      if (status == ItemStatus.skipped) {
        // Antes se marcó como compartida, pero ahora Google dice que es tuya.
      }
      _countTry(id);
      _toDo.add(id);
      pending.add(item);
    }
    if (pending.isEmpty) return didWork;
    final resolved = await source.resolve(pending);
    if (resolved.isNotEmpty) didWork = true;
    await _pool(resolved, _processCounted);
    return didWork;
  }

  /// Fotos vistas en Google que todavía no están (de verdad) en la laptop.
  int get _remainingCount => _seenOwned.where((id) {
        final s = ledger[id]?.status;
        if (s == ItemStatus.kept) return false;
        if (s == ItemStatus.deleted) return false;
        if (_isStuck(id)) return false;
        return true;
      }).length;

  int get _stuckSeen => _seenOwned.where(_isStuck).length;

  Future<void> _writeDiagnostics(String reason) async {
    try {
      final byStatus = <String, int>{};
      for (final r in _mine) {
        byStatus[r.status.name] = (byStatus[r.status.name] ?? 0) + 1;
      }
      final failed = _mine.where((r) => r.status == ItemStatus.failed && r.error != null).toList()..sort((a, b) => b.time.compareTo(a.time));
      final f = File('${layout.root}${Platform.pathSeparator}${Ledger.folderName}${Platform.pathSeparator}diagnostico$_suffix.txt');
      await f.parent.create(recursive: true);
      await f.writeAsString([
        'Inf Gallery — informe de la última pasada (${DateTime.now()})',
        'Motivo de fin: $reason',
        'Modo: $_modeLabel · descargas a la vez: ${isMax ? 'Máx (llegó a $_peakWorkers)' : _workers}',
        'Páginas de Google revisadas: $_pagesListed',
        'Fotos tuyas vistas en Google en esta pasada: ${_seenOwned.length}',
        'Compartidas por otras personas (no se migran): ${_seenShared.length}',
        'Pendientes al terminar: $_remainingCount',
        'Google mostró menos que en el conteo anterior: $_censusShortBy',
        'No se pudieron bajar tras varios intentos: ${stuckItems.length}',
        'Registro total por estado: ${byStatus.entries.map((e) => '${e.key}=${e.value}').join(', ')}',
        '',
        'Últimos errores:',
        for (final r in failed.take(30)) '  ${r.time.toIso8601String().substring(0, 19)}  ${r.name ?? r.id}: ${r.error}',
      ].join('\n'));
    } catch (_) {}
  }

  // Elegir el nombre final y mover el archivo de a uno (dos descargas con el
  // mismo nombre no deben pisarse).
  Future<void> _targetLock = Future.value();
  Future<T> _locked<T>(Future<T> Function() f) {
    final run = _targetLock.then((_) => f());
    _targetLock = run.then((_) {}, onError: (_) {});
    return run;
  }

  // Velocidad total de todas las descargas juntas.
  int _rxTotal = 0;
  int _rxWindowBytes = 0;
  final Stopwatch _rxWatch = Stopwatch();
  int _rxWindowStart = 0;
  double _speed = 0;
  double _addReceived(int delta) {
    if (!_rxWatch.isRunning) _rxWatch.start();
    _rxTotal += delta;
    final ms = _rxWatch.elapsedMilliseconds;
    final span = ms - _rxWindowStart;
    if (span >= 1000) {
      _speed = (_rxTotal - _rxWindowBytes) * 1000 / span;
      _rxWindowBytes = _rxTotal;
      _rxWindowStart = ms;
    }
    return _speed;
  }

  Future<void> _run({bool recentOnly = false}) async {
    if (recentOnly) return _runRecent();
    _addLog('Iniciando migración ($_modeLabel)');
    _emit((_) => _with(state: EngineState.running, message: 'Buscando fotos…', failed: 0));
    try {
      await _tmpDir.create(recursive: true);
      await _finishPendingDeletes();
      _consecutiveErrors = 0;
      _resetRun();
      final counted = await _census();
      // Primero lo que el conteo encontró, en tandas.
      for (var i = 0; i < counted.length && !_pauseRequested; i += 200) {
        final chunk = counted.sublist(i, i + 200 > counted.length ? counted.length : i + 200);
        if (!chunk.any(_needsWork) && !chunk.any((c) => !c.isOwned)) {
          for (final c in chunk) {
            if (c.isOwned) _seenOwned.add(_ledgerId(c));
          }
          continue;
        }
        await _handlePage(chunk, onSeen: (_) {});
      }
      // Varias pasadas: como borramos mientras avanzamos, la lista cambia.
      // Al final, un barrido completo por fecha de subida confirma que no quedó nada.
      var sweepRounds = 0;
      while (!_pauseRequested) {
        var didWork = false;
        String? cursor;
        var seen = 0;
        do {
          if (_pauseRequested) break;
          final page = await source.listPage(cursor);
          _pagesListed++;
          cursor = page.nextCursor;
          if (await _handlePage(page.items, onSeen: (n) => seen += n)) didWork = true;
        } while (cursor != null && cursor.isNotEmpty);
        if (_pauseRequested) break;
        if (didWork) continue; // otra pasada: la lista cambió
        // Barrido de confirmación con la otra lista de Google (por fecha de subida).
        final src = source;
        if (src is! RecentCloudSource || sweepRounds >= 3) break;
        sweepRounds++;
        _emit((_) => _with(message: 'Revisando que no quede ninguna foto en Google Fotos…'));
        var sweptWork = false;
        String? c2;
        var pages = 0;
        do {
          if (_pauseRequested) break;
          final page = await (src as RecentCloudSource).listRecent(c2);
          _pagesListed++;
          pages++;
          c2 = page.nextCursor;
          if (await _handlePage(page.items, onSeen: (_) {})) sweptWork = true;
        } while (c2 != null && c2.isNotEmpty && pages < 5000);
        if (!sweptWork) break;
        _addLog('El barrido encontró fotos que faltaban: se siguen bajando.');
      }
      if (_pauseRequested) {
        _addLog('Pausado. El avance quedó guardado.');
        _emit((_) => _with(state: EngineState.paused, counting: false, message: 'En pausa. Puedes continuar cuando quieras.', currentName: null, currentThumb: null, currentReceived: 0, currentTotal: null, bytesPerSecond: 0));
      } else {
        final left = _remainingCount;
        final shared = _seenShared.length;
        final sharedNote = shared > 0 ? ' ($shared foto(s) compartidas por otras personas no se migran.)' : '';
        if (left == 0) {
          // Todo lo que Google muestra ya está en la laptop. Se avisa (sin quedarse
          // esperando para siempre) si Google mostró menos fotos que antes o si hay
          // fotos que Google no deja bajar.
          final stuck = _stuckSeen;
          final notes = [
            if (stuck > 0) '$stuck foto(s) no se pudieron bajar: míralas en "No se pudieron bajar" (con el motivo) y pulsa Reintentar si quieres.',
            if (_censusShortBy > 0) 'Google Fotos muestra ~$_censusShortBy foto(s) menos que en el conteo anterior (por ejemplo, si borraste algunas en Google).',
          ];
          _addLog('¡Migración completa! Se revisaron ${_seenOwned.length} foto(s) tuyas en Google Fotos.${stuck > 0 ? ' $stuck no se pudieron bajar.' : ''}${_censusShortBy > 0 ? ' Google mostró ~$_censusShortBy menos que antes.' : ''}');
          await _writeDiagnostics(stuck > 0 ? 'completa ($stuck no se pudieron bajar)' : 'completa');
          _emit((_) => _with(
              state: EngineState.finished,
              remaining: 0,
              counting: false,
              message: stuck > 0
                  ? '¡Listo! Se bajó todo lo que Google permite. ${notes.join(' ')}$sharedNote'
                  : _censusShortBy > 20
                      ? 'Se bajó todo lo que Google Fotos mostró. ${notes.join(' ')} Para confirmarlo, abre el Asistente de limpieza y pulsa "Volver a analizar".$sharedNote'
                      : '¡Listo! Todas tus fotos están en la laptop.${notes.isEmpty ? '' : ' ${notes.join(' ')}'}$sharedNote',
              currentName: null,
              currentThumb: null,
              currentReceived: 0,
              currentTotal: null,
              bytesPerSecond: 0));
        } else {
          _addLog('Pasada terminada: quedan $left foto(s) por bajar. Se reintentará sola.');
          await _writeDiagnostics('quedan $left pendientes');
          _emit((_) => _with(
              state: EngineState.finished,
              remaining: left,
              counting: false,
              message: 'Quedan $left foto(s) en Google Fotos que no se pudieron bajar todavía. El programa lo volverá a intentar solo en unos minutos.$sharedNote',
              currentName: null,
              currentThumb: null,
              currentReceived: 0,
              currentTotal: null,
              bytesPerSecond: 0));
        }
      }
    } on CloudAuthException catch (e) {
      _addLog('Sesión requerida: $e');
      _emit((_) => _with(state: EngineState.needsLogin, counting: false, message: e.toString(), bytesPerSecond: 0));
    } catch (e) {
      _addLog('Detenido por error: $e');
      await _writeDiagnostics('error: $e');
      _emit((_) => _with(state: EngineState.error, counting: false, message: '$e', bytesPerSecond: 0));
    }
  }

  /// Si el proceso se cortó entre "guardado" y "borrado", termina esos borrados
  /// — solo si la copia local sigue existiendo y su huella coincide.
  Future<void> _finishPendingDeletes() async {
    // Una vez por sesión se reintenta cada borrado pendiente (la copia local ya existe).
    // Solo los de esta fuente (Drive nunca toca lo pendiente de Google Fotos).
    final pending = ledger.withStatus(ItemStatus.saved).where((r) => r.id.startsWith(idPrefix) && !isStuckRecord(r)).toList();
    if (pending.isEmpty) return;
    _addLog('Retomando ${pending.length} borrado(s) pendiente(s) de la sesión anterior');
    for (final rec in pending) {
      if (_pauseRequested) return;
      await _retryDelete(rec);
    }
  }

  /// Borra el original de un elemento que ya está guardado y verificado en la laptop.
  Future<bool> _retryDelete(LedgerRecord rec) async {
    final path = rec.path;
    if (path == null || rec.key == null) {
      await ledger.record(LedgerRecord(id: rec.id, status: ItemStatus.failed, time: DateTime.now(), name: rec.name, error: 'Registro incompleto', attempts: rec.attempts + 1));
      return false;
    }
    final check = await MediaVerifier.verifyFile(File(path), expectedSha256: rec.sha256, allowUnknownFormat: true);
    if (!check.ok) {
      _addLog('No se borra ${rec.name}: la copia local no pasó la verificación (${check.error})');
      await ledger.record(LedgerRecord(id: rec.id, status: ItemStatus.failed, time: DateTime.now(), name: rec.name, error: 'Copia local inválida: ${check.error}', attempts: rec.attempts + 1, key: rec.key));
      _emit((_) => _with(failed: _p.failed + 1));
      return false;
    }
    final item = CloudItem(id: rec.id.substring(idPrefix.length), deleteKey: rec.key, fileName: rec.name);
    try {
      _emit((_) => _with(currentName: rec.name, message: 'Borrando de la nube ${rec.name}'));
      await _deleteRemote(item);
    } on CloudAuthException {
      rethrow;
    } catch (e) {
      await ledger.record(LedgerRecord(id: rec.id, status: ItemStatus.saved, time: DateTime.now(), name: rec.name, path: rec.path, sha256: rec.sha256, size: rec.size, key: rec.key, error: '$e', attempts: rec.attempts + 1));
      _addLog('✗ No se pudo borrar ${rec.name} de la nube: $e');
      _emit((_) => _with(failed: _p.failed + 1));
      return false;
    }
    await ledger.record(LedgerRecord(id: rec.id, status: _doneStatus, time: DateTime.now(), name: rec.name, path: rec.path, sha256: rec.sha256, size: rec.size, key: rec.key));
    _addLog(deleteMode == DeleteMode.keep ? '✓ Copia confirmada (se conserva en la nube): ${rec.name}' : '✓ Borrado pendiente completado: ${rec.name}');
    _emit((_) => _with(migrated: _p.migrated + 1));
    return true;
  }

  /// Migra solo los elementos elegidos por el usuario (desde "Mis fotos de Google").
  Future<void> _runSelected(List<CloudItem> items) async {
    final pending = items.where((i) => !ledger.isFinished(_ledgerId(i)) && i.isOwned).toList();
    _addLog('Migrando ${pending.length} foto(s) seleccionada(s) ($_modeLabel)');
    _emit((_) => _with(state: EngineState.running, message: 'Migrando las fotos seleccionadas…', failed: 0, found: pending.length, alreadyDone: 0));
    try {
      await _tmpDir.create(recursive: true);
      var done = 0;
      await _pool(await source.resolve(pending), (item) async {
        final rec = ledger[_ledgerId(item)];
        if (rec != null && rec.status == ItemStatus.saved) {
          if (await _retryDelete(rec)) done++;
          return;
        }
        if (await _processOne(item)) done++;
      });
      _emit((_) => _with(
          state: _pauseRequested ? EngineState.paused : EngineState.finished,
          message: _pauseRequested ? 'En pausa.' : '¡Listo! $done foto(s) seleccionada(s) ya están en la laptop.',
          currentName: null,
          currentThumb: null,
          currentReceived: 0,
          currentTotal: null,
          bytesPerSecond: 0));
    } on CloudAuthException catch (e) {
      _emit((_) => _with(state: EngineState.needsLogin, message: e.toString(), bytesPerSecond: 0));
    } catch (e) {
      _emit((_) => _with(state: EngineState.error, message: '$e', bytesPerSecond: 0));
    }
  }

  /// ¿Ya está en la laptop? (para marcar con ✓ en "Mis fotos de Google").
  bool isMigrated(String cloudId) => ledger.isFinished('$idPrefix$cloudId');

  Future<void> _runRecent() async {
    _runTries.clear();
    _dynWorkers = isMax ? 12 : _workers;
    _emit((_) => _with(state: EngineState.running, message: 'Buscando fotos nuevas…', failed: 0));
    try {
      await _tmpDir.create(recursive: true);
      await _finishPendingDeletes();
      final found = await _checkRecent();
      if (found > 0) _addLog('Fotos nuevas traídas: $found');
      _emit((_) => _with(
          state: _pauseRequested ? EngineState.paused : EngineState.finished,
          message: _pauseRequested ? 'En pausa.' : (_p.remaining > 0 ? _p.message : (found > 0 ? '¡Al día! Fotos nuevas traídas: $found.' : '¡Al día! Sin fotos nuevas por ahora.')),
          currentName: null,
          currentThumb: null,
          currentReceived: 0,
          currentTotal: null,
          bytesPerSecond: 0));
    } on CloudAuthException catch (e) {
      _emit((_) => _with(state: EngineState.needsLogin, message: e.toString(), bytesPerSecond: 0));
    } catch (e) {
      _addLog('La revisión de fotos nuevas falló: $e');
      _emit((_) => _with(state: EngineState.error, message: '$e', bytesPerSecond: 0));
    }
  }

  /// Revisa solo lo más reciente (primeras páginas) y trae lo que falte.
  /// Se detiene en cuanto una página no tiene nada pendiente.
  Future<int> _checkRecent({int maxPages = 10}) async {
    var processed = 0;
    String? cursor;
    for (var page = 0; page < maxPages && !_pauseRequested; page++) {
      final src = source;
      final p = src is RecentCloudSource ? await (src as RecentCloudSource).listRecent(cursor) : await src.listPage(cursor);
      cursor = p.nextCursor;
      final pending = <CloudItem>[];
      for (final item in p.items) {
        final id = _ledgerId(item);
        if (ledger.isFinished(id) || !item.isOwned) continue;
        final rec = ledger[id];
        if (_triedEnough(id) || _isStuck(id)) continue;
        _countTry(id);
        if (rec != null && rec.status == ItemStatus.saved) {
          await _retryDelete(rec);
          continue;
        }
        pending.add(item);
      }
      if (pending.isEmpty) break;
      _emit((_) => _with(found: _p.found + pending.length));
      await _pool(await source.resolve(pending), (item) async {
        if (await _processOne(item)) processed++;
      });
      if (cursor == null || cursor.isEmpty) break;
    }
    return processed;
  }

  ItemStatus get _doneStatus => deleteMode == DeleteMode.keep ? ItemStatus.kept : ItemStatus.deleted;

  Future<void> _deleteRemote(CloudItem item) async {
    if (deleteMode == DeleteMode.keep) return;
    await source.trash([item]);
    if (deleteMode == DeleteMode.permanent) {
      if (!source.canDeletePermanently) {
        throw StateError('El borrado permanente no está disponible con esta conexión. Usa "Enviar a papelera".');
      }
      await source.deletePermanently([item]);
    }
  }

  Future<bool> _processOne(CloudItem item) async {
    final id = _ledgerId(item);
    final prev = ledger[id];
    final name = DestinationLayout.sanitizeFileName(item.fileName ?? '${item.id}.jpg');
    final tmp = File(p.join(_tmpDir.path, '${DestinationLayout.sanitizeFileName(item.id)}.part'));
    _active++;
    _emit((_) => _with(currentName: name, currentThumb: item.thumbUrl, currentReceived: 0, currentTotal: item.size, message: _active > 1 ? 'Descargando $_active fotos a la vez' : 'Descargando $name'));
    try {
      // ¿Ya está en la laptop (misma foto, mismo tamaño)? Entonces no se descarga de nuevo.
      final existing = await _existingCopy(item);
      if (existing != null) {
        final (file, v) = existing;
        final fname = p.basename(file.path);
        await ledger.record(LedgerRecord(id: id, status: ItemStatus.saved, time: DateTime.now(), name: fname, path: file.path, sha256: v.sha256, size: v.size, key: item.deleteKey, attempts: prev?.attempts ?? 0));
        _addLog('✓ Ya estaba en la laptop: ${p.relative(file.path, from: layout.root)}');
        if (onSaved != null) {
          try {
            await onSaved!(item, file);
          } catch (_) {}
        }
        await _deleteRemote(item);
        await ledger.record(LedgerRecord(id: id, status: _doneStatus, time: DateTime.now(), name: fname, path: file.path, sha256: v.sha256, size: v.size, key: item.deleteKey));
        _emit((_) => _with(migrated: _p.migrated + 1, alreadyDone: _p.alreadyDone + 1));
        return true;
      }
      if (freeBytes != null) {
        final free = await freeBytes!();
        final needed = (item.size ?? 50 * 1024 * 1024) + minFreeBytes;
        if (free != null && free < needed) {
          _pauseRequested = true;
          throw StateError('Espacio insuficiente en el disco destino. Libera espacio o elige otra carpeta.');
        }
      }
      if (await tmp.exists()) await tmp.delete();
      final sw = Stopwatch()..start();
      var lastTick = 0;
      var lastReceived = 0;
      await source.download(item, tmp, cancel: _cancel, onProgress: (received, total) {
        final total2 = _addReceived(received - lastReceived);
        lastReceived = received;
        final ms = sw.elapsedMilliseconds;
        if (ms - lastTick < 200 && (total == null || received < total)) return;
        lastTick = ms;
        final speed = total2 > 0 ? total2 : (ms > 0 ? received * 1000 / ms : 0.0);
        _emit((_) => _with(currentReceived: received, currentTotal: total ?? item.size, bytesPerSecond: speed));
      });
      if (_cancel?.isCancelled ?? false) throw const CancelledException();

      // 1) Verificar la descarga contra el tamaño exacto que reporta la nube.
      final v1 = await MediaVerifier.verifyFile(tmp, expectedSize: item.size);
      if (!v1.ok) throw StateError('Verificación fallida: ${v1.error}');

      // 2) Mover a su carpeta final y volver a verificar (misma huella).
      final target = await _locked(() async {
        final t = await layout.uniqueTarget(name, item.taken);
        await _moveFile(tmp, t);
        return t;
      });
      if (item.taken != null) {
        try {
          await target.setLastModified(item.taken!);
        } catch (_) {}
      }
      final v2 = await MediaVerifier.verifyFile(target, expectedSize: v1.size, expectedSha256: v1.sha256);
      if (!v2.ok) throw StateError('Verificación final fallida: ${v2.error}');

      await ledger.record(LedgerRecord(id: id, status: ItemStatus.saved, time: DateTime.now(), name: name, path: target.path, sha256: v2.sha256, size: v2.size, key: item.deleteKey, attempts: prev?.attempts ?? 0));
      _addLog('✓ Guardado y verificado: ${p.relative(target.path, from: layout.root)}');
      if (onSaved != null) {
        try {
          await onSaved!(item, target);
        } catch (_) {}
      }

      // 3) Ahora sí: borrar el original de la nube.
      if (deleteMode != DeleteMode.keep) _emit((_) => _with(message: 'Borrando de la nube $name'));
      await _deleteRemote(item);
      await ledger.record(LedgerRecord(id: id, status: _doneStatus, time: DateTime.now(), name: name, path: target.path, sha256: v2.sha256, size: v2.size, key: item.deleteKey));
      _emit((_) => _with(migrated: _p.migrated + 1, bytes: _p.bytes + (v2.size ?? 0)));
      return true;
    } on CloudAuthException {
      rethrow;
    } on CancelledException {
      if (await tmp.exists()) await tmp.delete().catchError((_) => tmp);
      return true;
    } catch (e) {
      if (_pauseRequested && e is StateError && e.message.startsWith('Espacio')) {
        _addLog('✗ $e');
        _emit((_) => _with(message: e.message));
        rethrow;
      }
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      // Si ya se había guardado pero falló el borrado remoto, queda en "saved"
      // y se reintentará el borrado la próxima vez.
      final now = ledger[id];
      if (now != null && now.status == ItemStatus.saved) {
        await ledger.record(LedgerRecord(id: id, status: ItemStatus.saved, time: DateTime.now(), name: now.name, path: now.path, sha256: now.sha256, size: now.size, key: now.key, error: '$e', attempts: now.attempts + 1));
      } else {
        await ledger.record(LedgerRecord(id: id, status: ItemStatus.failed, time: DateTime.now(), name: name, error: '$e', attempts: (prev?.attempts ?? 0) + 1, key: item.deleteKey));
      }
      _addLog('✗ $name: $e');
      _emit((_) => _with(failed: _p.failed + 1));
      return false;
    } finally {
      _active--;
    }
  }

  /// Copia ya existente en la laptop, verificada contra el tamaño exacto de la nube.
  Future<(File, VerificationResult)?> _existingCopy(CloudItem item) async {
    final finder = findExisting;
    if (finder == null || item.size == null || item.fileName == null) return null;
    try {
      final f = await finder(item);
      if (f == null) return null;
      final v = await MediaVerifier.verifyFile(f, expectedSize: item.size);
      return v.ok ? (f, v) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _moveFile(File from, File to) async {
    try {
      await from.rename(to.path);
    } on FileSystemException {
      // Distinto disco: copiar y borrar.
      await from.copy(to.path);
      await from.delete();
    }
  }
}

const Object _keep = Object();
