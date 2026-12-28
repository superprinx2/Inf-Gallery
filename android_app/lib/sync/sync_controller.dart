import 'dart:async';
import 'dart:io';

import 'package:aves/model/entry/entry.dart';
import 'package:aves/model/source/collection_source.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:gi_core/gi_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Canal hacia el servicio nativo (notificación fija + Wi-Fi/CPU despiertos).
class SyncNative {
  static const _ch = MethodChannel('galeria_infinite/sync_service');

  static Future<void> start(String text) => _ch.invokeMethod('start', {'text': text}).catchError((_) => null);
  static Future<void> update(String text, {String? title}) => _ch.invokeMethod('update', {'text': text, 'title': title}).catchError((_) => null);
  static Future<void> stop() => _ch.invokeMethod('stop').catchError((_) => null);
  static Future<bool> isRunning() async => (await _ch.invokeMethod<bool>('isRunning').catchError((_) => false)) ?? false;
  static Future<bool> wasStoppedByUser() async => (await _ch.invokeMethod<bool>('wasStoppedByUser').catchError((_) => false)) ?? false;
  static Future<bool> ignoringBattery() async => (await _ch.invokeMethod<bool>('isIgnoringBatteryOptimizations').catchError((_) => true)) ?? true;
  static Future<void> requestIgnoreBattery() => _ch.invokeMethod('requestIgnoreBatteryOptimizations').catchError((_) => null);
  static Future<bool> canManageMedia() async => (await _ch.invokeMethod<bool>('canManageMedia').catchError((_) => true)) ?? true;
  static Future<void> requestManageMedia() => _ch.invokeMethod('requestManageMedia').catchError((_) => null);
  static Future<List<String>> deleteMedia(List<String> uris) async =>
      ((await _ch.invokeMethod<List>('deleteMedia', {'uris': uris}).catchError((_) => null)) ?? const []).whereType<String>().toList();
  /// Abre el instalador de Android con el APK descargado. Devuelve 'started' o 'needs_permission'.
  static Future<String?> installApk(String path) => _ch.invokeMethod<String>('installApk', {'path': path}).catchError((_) => null);
  static Future<String?> contentUriFor(String path) => _ch.invokeMethod<String>('contentUriFor', {'path': path}).catchError((_) => null);
  /// Menú de Android para enviar un texto (WhatsApp, correo…).
  static Future<void> shareText(String text, String title) => _ch.invokeMethod('shareText', {'text': text, 'title': title}).catchError((_) => null);
  static Future<String?> deviceName() => _ch.invokeMethod<String>('deviceName').catchError((_) => null);
}

enum LinkState { unpaired, connecting, connected, offline, needsRescan }

/// Estado de la transferencia de fotos del celular a la laptop.
class LocalMoveProgress {
  final int total;
  final int done;
  final int failed;
  final int bytes;
  final String? current;
  final double currentRatio;
  final bool running;
  final String? lastError;

  const LocalMoveProgress({this.total = 0, this.done = 0, this.failed = 0, this.bytes = 0, this.current, this.currentRatio = 0, this.running = false, this.lastError});

  LocalMoveProgress copyWith({int? total, int? done, int? failed, int? bytes, Object? current = _keep, double? currentRatio, bool? running, Object? lastError = _keep}) => LocalMoveProgress(
        total: total ?? this.total,
        done: done ?? this.done,
        failed: failed ?? this.failed,
        bytes: bytes ?? this.bytes,
        current: identical(current, _keep) ? this.current : current as String?,
        currentRatio: currentRatio ?? this.currentRatio,
        running: running ?? this.running,
        lastError: identical(lastError, _keep) ? this.lastError : lastError as String?,
      );
}

const Object _keep = Object();

/// Lógica de sincronización del celular (Inf Gallery).
class SyncController extends ChangeNotifier {
  SyncController._();

  static final SyncController instance = SyncController._();

  static const _kPairing = 'gi_pairing';
  static const _kAuto = 'gi_auto_move';

  PairingInfo? pairing;
  SyncClient? _client;
  LinkState state = LinkState.unpaired;
  Map<String, Object?> pcStatus = {};
  String? lastError;
  bool autoMove = false;
  LocalMoveProgress local = const LocalMoveProgress();
  bool _loaded = false;
  Timer? _heartbeat;
  int _failures = 0;
  bool _busyHeartbeat = false;
  bool _cancelLocal = false;
  CollectionSource? _source;
  final Set<String> _sentKeys = {};

  bool get isActive => _heartbeat != null;

  /// Desde cuándo no encontramos la laptop (para mostrar ayuda).
  DateTime? offlineSince;
  bool get offlineForAWhile => state == LinkState.offline && offlineSince != null && DateTime.now().difference(offlineSince!) > const Duration(seconds: 25);

  /// Cliente hacia la laptop (null si no está vinculada).
  SyncClient? get client {
    if (_client == null && pairing != null) _client = SyncClient(pairing!);
    return _client;
  }

  EngineProgress get cloudProgress {
    final p = pcStatus['progress'];
    return p is Map ? EngineProgress.fromJson(p.cast<String, Object?>()) : const EngineProgress();
  }

  String get pcName => (pcStatus['pcName'] as String?) ?? pairing?.pcName ?? 'PC';

  String? get googleState => (pcStatus['google'] as Map?)?['state'] as String?;
  String? get googleAccount => (pcStatus['google'] as Map?)?['account'] as String?;
  bool get pcHasDestination => pcStatus['hasDestination'] == true;
  String? get startProblem => pcStatus['startProblem'] as String?;
  String? get deleteMode => pcStatus['deleteMode'] as String?;
  CleanupProgress get cleanupProgress => CleanupProgress.fromJson(pcStatus['cleanup']);

  /// El asistente de la laptop busca lo que ya está guardado ahí (no borra nada).
  Future<String?> cleanupScan() => _cleanupCall((cl) => cl.cleanupScan());

  /// El asistente de la laptop borra de Google Fotos lo que ya verificó en la laptop.
  Future<String?> cleanupClean({String? mode}) => _cleanupCall((cl) => cl.cleanupClean(mode: mode));

  Future<String?> _cleanupCall(Future<void> Function(SyncClient) op) async {
    final cl = _client;
    if (cl == null) return 'Primero vincula el celular con la laptop.';
    try {
      await op(cl);
      await _beat();
      return null;
    } on SyncException catch (e) {
      return e.message;
    }
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    pairing = PairingInfo.tryDecode(prefs.getString(_kPairing));
    autoMove = prefs.getBool(_kAuto) ?? false;
    if (pairing != null) {
      state = LinkState.offline;
      _client = SyncClient(pairing!);
    }
    notifyListeners();
  }

  void attachSource(CollectionSource source) => _source = source;

  /// Al abrir la app (o volver a ella): conectar solo con la laptop, sin tener
  /// que entrar en "Sincronizar con PC". No arranca si la detuviste tú.
  Future<void> autoConnect({CollectionSource? source}) async {
    try {
      if (source != null) _source = source;
      await load();
      if (pairing == null || state == LinkState.needsRescan) return;
      if (isActive) {
        // Ya estaba activa: revisar enseguida (y mandar lo nuevo si está activado).
        unawaited(_beat().then((_) => _maybeAutoMove()));
        return;
      }
      if (await SyncNative.wasStoppedByUser() && !await SyncNative.isRunning()) return;
      await start();
    } catch (_) {}
  }

  /// Procesa el texto leído del QR. Devuelve un mensaje de error o null si todo salió bien.
  Future<String?> pairWith(String raw) async {
    final info = PairingInfo.tryDecode(raw);
    if (info == null) {
      if (raw.trim().toUpperCase().startsWith('GI:')) {
        return 'El código está incompleto o mal escrito. Debe verse así: GI:192.168.1.5:47810:… (cópialo tal cual aparece en la laptop).';
      }
      return 'Ese código no es de Inf Gallery. Escanea el QR que muestra el programa en tu laptop.';
    }
    _client?.close();
    final client = SyncClient(info);
    state = LinkState.connecting;
    lastError = null;
    notifyListeners();
    try {
      await client.pair(await _deviceInfo());
    } on SyncException catch (e) {
      client.close();
      state = pairing == null ? LinkState.unpaired : LinkState.offline;
      lastError = e.message;
      notifyListeners();
      return '${e.message}\n\nComprueba que el celular y la laptop estén en el mismo Wi-Fi.';
    }
    pairing = client.pairing;
    _client = client;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPairing, client.pairing.encode());
    state = LinkState.connected;
    _failures = 0;
    notifyListeners();
    await start();
    return null;
  }

  Future<DeviceInfo> _deviceInfo() async {
    try {
      final a = await DeviceInfoPlugin().androidInfo;
      final name = await SyncNative.deviceName() ?? '${a.manufacturer} ${a.model}';
      return DeviceInfo(name: name, model: a.model, manufacturer: a.manufacturer, osVersion: 'Android ${a.version.release}');
    } catch (_) {
      return const DeviceInfo(name: 'Celular Android');
    }
  }

  /// Activa la sincronización continua (también con la pantalla bloqueada).
  Future<void> start() async {
    if (pairing == null) return;
    _client ??= SyncClient(pairing!);
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(const Duration(seconds: 3), (_) => _beat());
    notifyListeners();
    await SyncNative.start('Conectando con ${pairing!.pcName}…');
    unawaited(_beat());
  }

  /// Detiene la sincronización y quita la notificación.
  Future<void> stop() async {
    _heartbeat?.cancel();
    _heartbeat = null;
    _cancelLocal = true;
    if (pairing != null) state = LinkState.offline;
    notifyListeners();
    await SyncNative.stop();
  }

  Future<void> forget() async {
    await stop();
    _client?.close();
    _client = null;
    pairing = null;
    pcStatus = {};
    state = LinkState.unpaired;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kPairing);
    notifyListeners();
  }

  Future<void> _beat() async {
    if (_busyHeartbeat || _client == null) return;
    _busyHeartbeat = true;
    try {
      if (await SyncNative.wasStoppedByUser() && !(await SyncNative.isRunning())) {
        // El usuario pulsó "Detener" en la notificación.
        _heartbeat?.cancel();
        _heartbeat = null;
        state = LinkState.offline;
        notifyListeners();
        return;
      }
      pcStatus = await _client!.status();
      _failures = 0;
      final wasOffline = state != LinkState.connected;
      state = LinkState.connected;
      lastError = null;
      notifyListeners();
      await SyncNative.update(_notificationText(), title: _notificationTitle());
      if (wasOffline || autoMove) unawaited(_maybeAutoMove());
    } on SyncException catch (e) {
      if (e.statusCode == 401) {
        // La laptop ya no reconoce este código (se reinstaló o se desvinculó): no tiene sentido
        // seguir "cargando"; hay que volver a escanear el QR.
        state = LinkState.needsRescan;
        lastError = e.message;
        offlineSince = null;
        notifyListeners();
        await SyncNative.update('Toca para abrir y vuelve a escanear el QR de la laptop', title: 'Inf Gallery · El código de tu PC cambió');
        return;
      }
      _failures++;
      if (_failures >= 2) {
        if (state != LinkState.offline) offlineSince = DateTime.now();
        state = LinkState.offline;
        lastError = e.message;
        notifyListeners();
        await SyncNative.update('Abre Inf Gallery en la laptop y únete al mismo Wi-Fi', title: 'Inf Gallery · Buscando tu PC…');
      }
    } finally {
      _busyHeartbeat = false;
    }
  }

  String _notificationTitle() {
    if (local.running) return 'Inf Gallery · Pasando fotos a tu PC…';
    if (cloudProgress.state == EngineState.running) return 'Inf Gallery · Migrando Google Fotos…';
    return 'Inf Gallery · Sincronizado con tu PC ✓';
  }

  String _notificationText() {
    final p = cloudProgress;
    final parts = <String>['Conectado a $pcName'];
    if (p.state == EngineState.running) parts.add('Google Fotos: ${p.migrated} fotos migradas');
    if (local.running) parts.add('Celular: ${local.done}/${local.total}');
    if (!local.running && p.state != EngineState.running) parts.add('Todo al día');
    if (lastLocalSummary != null && !local.running) parts.add(lastLocalSummary!);
    return parts.join(' · ');
  }

  /// Resumen del último envío del celular (para la confirmación).
  String? lastLocalSummary;

  /// Se completa cada vez que termina un envío del celular (para mostrar la confirmación).
  final StreamController<LocalMoveProgress> _localDone = StreamController.broadcast();
  Stream<LocalMoveProgress> get localDone => _localDone.stream;

  Future<String?> startCloud() async {
    try {
      await _client?.startCloud();
      await _beat();
      return null;
    } on SyncException catch (e) {
      return e.message;
    }
  }

  Future<String?> pauseCloud() async {
    try {
      await _client?.pauseCloud();
      await _beat();
      return null;
    } on SyncException catch (e) {
      return e.message;
    }
  }

  Future<void> setAutoMove(bool v) async {
    autoMove = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAuto, v);
    notifyListeners();
    if (v) unawaited(_maybeAutoMove());
  }

  Future<void> _maybeAutoMove() async {
    if (!autoMove || local.running || state != LinkState.connected || !pcHasDestination) return;
    final source = _source;
    if (source == null) return;
    final pending = source.visibleEntries.where((e) => !e.trashed && !_sentKeys.contains(_key(e))).toList();
    if (pending.isEmpty) return;
    await moveEntries(pending);
  }

  static String _key(AvesEntry e) => '${e.uri}|${e.sizeBytes}|${e.dateModifiedMillis}';

  /// Mueve fotos del celular a la laptop: enviar → la laptop verifica la huella
  /// → solo entonces se borra del celular.
  Future<void> moveEntries(List<AvesEntry> entries, {bool deleteAfter = true}) async {
    final client = _client;
    if (client == null || local.running) return;
    final list = entries.where((e) => e.path != null).toList();
    if (list.isEmpty) return;
    _cancelLocal = false;
    local = LocalMoveProgress(total: list.length, running: true);
    notifyListeners();
    final toDelete = <AvesEntry>[];
    for (final entry in list) {
      if (_cancelLocal) break;
      final name = entry.path!.split('/').last;
      local = local.copyWith(current: name, currentRatio: 0);
      notifyListeners();
      try {
        final file = File(entry.path!);
        if (!await file.exists()) throw const SyncException('El archivo ya no existe');
        final sha = await SyncClient.sha256OfFile(file);
        // Prioridad a la fecha del nombre de cámara (IMG_20240315_...): Android/Aves
        // rellenan la "fecha de captura" con la fecha de copia cuando no hay EXIF.
        final taken = dateFromFileName(name) ?? entry.bestDate;
        var lastNotify = 0;
        final res = await client.upload(file, name: name, sha256: sha, taken: taken, onProgress: (sent, total) {
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastNotify > 250) {
            lastNotify = now;
            local = local.copyWith(currentRatio: total == 0 ? 0 : sent / total);
            notifyListeners();
          }
        });
        if (res['ok'] == true && res['sha256'] == sha) {
          _sentKeys.add(_key(entry));
          toDelete.add(entry);
          local = local.copyWith(done: local.done + 1, bytes: local.bytes + (entry.sizeBytes ?? 0));
        } else {
          throw const SyncException('La laptop no confirmó el archivo');
        }
      } catch (e) {
        local = local.copyWith(failed: local.failed + 1, lastError: '$name: $e');
      }
      notifyListeners();
      // Borrar en tandas pequeñas, solo lo confirmado por la laptop.
      if (deleteAfter && toDelete.length >= 10) {
        await _deleteLocal(List.of(toDelete));
        toDelete.clear();
      }
    }
    if (deleteAfter && toDelete.isNotEmpty) await _deleteLocal(toDelete);
    local = local.copyWith(running: false, current: null);
    lastLocalSummary = local.failed == 0 ? '✓ ${local.done} fotos pasadas a la PC' : '${local.done} pasadas, ${local.failed} con error';
    notifyListeners();
    _localDone.add(local);
    unawaited(SyncNative.update(_notificationText(), title: _notificationTitle()));
  }

  void cancelLocal() => _cancelLocal = true;

  Future<void> _deleteLocal(List<AvesEntry> entries) async {
    try {
      // Solo se borran las fotos que la laptop ya confirmó (misma huella SHA-256).
      final deletedUris = (await SyncNative.deleteMedia(entries.map((e) => e.uri).toList())).toSet();
      final notDeleted = entries.length - deletedUris.length;
      if (deletedUris.isNotEmpty) await _source?.removeEntries(deletedUris, includeTrash: true);
      if (notDeleted > 0) {
        local = local.copyWith(lastError: '$notDeleted foto(s) ya están en la laptop pero no se borraron del celular (permiso denegado). Puedes volver a intentarlo.');
      }
    } catch (e) {
      local = local.copyWith(lastError: 'No se pudieron borrar algunas fotos del celular: $e');
    }
  }

}
