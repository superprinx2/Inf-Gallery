import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;

import '../google/chrome_launcher.dart';
import '../google/google_photos_source.dart';
import '../version.dart';
import 'system_info.dart';
import 'win_thumbnails.dart';

/// Almacenamiento de ajustes (SharedPreferences en la app, memoria en pruebas).
abstract class SettingsStore {
  String? getString(String key);
  Future<void> setString(String key, String? value);
}

class MemorySettings implements SettingsStore {
  final Map<String, String> data = {};
  @override
  String? getString(String key) => data[key];
  @override
  Future<void> setString(String key, String? value) async => value == null ? data.remove(key) : data[key] = value;
}

/// Lo que la app necesita de Google Fotos (permite una versión falsa en pruebas).
abstract class GoogleConnector implements CloudSource, RecentCloudSource {
  Future<void> openBrowser({bool minimized = false, String? accountHint});

  /// Bytes JPEG de una miniatura de Google Fotos (con la sesión del usuario).
  Future<List<int>?> fetchThumb(String url);

  /// Oculta la ventana de inicio de sesión cuando ya hay sesión.
  Future<void> minimizeWindow();
  Future<(GoogleConnState, String?)> checkState();
  Future<void> startLearning();
  Future<void> stopLearning();
  bool get isLearning;
  LearnedAction? get learnedPurge;
  set learnedPurge(LearnedAction? action);
  set onLearned(void Function(LearnedAction action)? cb);
  Future<void> dispose();
}

class GooglePhotosConnector extends GooglePhotosSource implements GoogleConnector {
  GooglePhotosConnector({super.learnedPurge});
}

/// Estado y lógica central del programa de Windows.
class AppController extends ChangeNotifier implements SyncHost {
  final SettingsStore settings;
  final GoogleConnector google;
  final bool enableDiscovery;
  final int preferredPort;

  AppController({
    required this.settings,
    required this.google,
    this.enableDiscovery = true,
    this.preferredPort = kDefaultSyncPort,
    this.watchInterval = const Duration(minutes: 10),
    this.autoStartReader,
    this.autoStartWriter,
    this.firewallChecker,
    this.firewallFixer,
    this.drive,
  });

  /// Google Drive (solo copia sus imágenes y videos; nunca borra de Drive).
  final CloudSource? drive;

  /// Revisa / arregla la regla del Firewall de Windows (inyectable en pruebas).
  final Future<bool> Function()? firewallChecker;
  final Future<bool> Function()? firewallFixer;

  /// false si el Firewall podría estar bloqueando al celular.
  bool firewallOk = true;
  bool fixingFirewall = false;

  /// Cada cuánto se revisa Google Fotos en busca de fotos nuevas.
  final Duration watchInterval;
  final Future<bool> Function()? autoStartReader;
  final Future<bool> Function(bool enabled)? autoStartWriter;

  // ----- ajustes
  String? destinationRoot;
  FolderLayout folderLayout = FolderLayout.yearMonth;
  DeleteMode deleteMode = DeleteMode.trash;
  late String _token;

  /// Fotos que se descargan a la vez (1–20).
  int concurrency = 20;
  /// 0 = "Máx": tantas como aguanten tu internet y tu laptop (sube y baja sola).
  static const concurrencyChoices = [1, 5, 10, 20, MigrationEngine.maxConcurrency];

  // ----- red / emparejamiento
  SyncServer? _server;
  List<String> ips = [];
  int? port;
  DeviceInfo? pairedDevice;
  DateTime? lastSeen;
  String? serverError;

  // ----- Google
  GoogleConnState googleState = GoogleConnState.disconnected;
  String? googleAccount;

  /// Espera tras errores de descarga (Google puede limitar si se baja muy rápido).
  @visibleForTesting
  static Duration backoffBase = const Duration(seconds: 2);

  /// La cuenta de Google de tu Chrome de siempre: se usa para entrar sin escribir el correo.
  String get chromeAccount => _chromeAccount ??= (chromeAccountsOverride ?? ChromeLauncher.browserAccounts)().firstOrNull ?? '';
  String? _chromeAccount;
  @visibleForTesting
  static List<String> Function()? chromeAccountsOverride;
  String? googleError;
  bool openingBrowser = false;

  // ----- migración
  Ledger? _ledger;
  MigrationEngine? _engine;
  StreamSubscription<EngineProgress>? _engineSub;
  EngineProgress progress = const EngineProgress();

  // ----- vigilancia de fotos nuevas
  bool autoWatch = true;
  DateTime? lastWatch;
  bool _watchRunning = false;

  // ----- inicio con Windows
  bool autoStart = false;

  // ----- biblioteca para el celular
  LibraryIndex? _library;
  ThumbnailService? _thumbnails;
  MetadataStore? _meta;

  /// Metadatos de las fotos de la carpeta (fecha real, cámara, lugar…).
  MetadataStore? get metadata => _meta;

  // ----- retomar sola la migración tras cerrar el programa o reiniciar la laptop
  bool _resumeBrowserOpened = false;
  DateTime? _lastResumeAttempt;
  bool get willResume => settings.getString('resumeMigration') == '1';
  bool _fullRunActive = false;

  // ----- un celular intentó conectarse con un código viejo
  DateTime? unauthorizedAt;
  bool get showOldCodeNotice => unauthorizedAt != null && DateTime.now().difference(unauthorizedAt!) < const Duration(minutes: 3) && !isPhoneConnected;

  // ----- asistente inteligente de limpieza
  CleanupAssistant? _cleanup;
  StreamSubscription<CleanupProgress>? _cleanupSub;
  CleanupProgress cleanupProgress = const CleanupProgress();
  List<CleanupMatch> get cleanupMatches => _cleanup?.matches ?? const [];
  bool get isCleaning => _cleanup?.isBusy ?? false;

  CleanupAssistant? _ensureCleanup() {
    final ledger = _ledger, lib = _library;
    if (ledger == null || lib == null) return null;
    _cleanup ??= CleanupAssistant(source: google, ledger: ledger, library: lib, deleteMode: deleteMode);
    _cleanup!.deleteMode = deleteMode;
    _cleanupSub ??= _cleanup!.progress.listen((p) {
      cleanupProgress = p;
      if (p.state == CleanupState.needsLogin) googleState = GoogleConnState.browserOpen;
      _notify();
    });
    return _cleanup;
  }

  String? _cleanupProblem() {
    if (destinationRoot == null) return 'Primero elige la carpeta de tus fotos en la laptop.';
    if (googleState != GoogleConnState.loggedIn) return 'Primero inicia sesión con Google en la laptop.';
    if (isMigrating) return 'Espera a que termine la migración en curso.';
    return null;
  }

  @override
  Future<String?> cleanupScan() async {
    final problem = _cleanupProblem();
    if (problem != null) return problem;
    final a = _ensureCleanup();
    if (a == null || a.isBusy) return a == null ? 'Elige una carpeta primero.' : null;
    unawaited(a.scan());
    _notify();
    return null;
  }

  @override
  Future<String?> cleanupClean({String? mode}) async {
    final problem = _cleanupProblem();
    if (problem != null) return problem;
    final a = _ensureCleanup();
    if (a == null) return 'Elige una carpeta primero.';
    if (a.isBusy) return null;
    if (a.matches.isEmpty) return 'Primero analiza: no hay fotos marcadas para liberar.';
    final m = mode == null ? null : DeleteModeX.parse(mode);
    unawaited(a.clean(mode: m).whenComplete(() => _library?.invalidate()));
    _notify();
    return null;
  }

  void stopCleanup() => _cleanup?.stop();

  // ----- "Mis fotos de Google"
  final Map<String, CloudItem> _cloudItems = {};
  final Map<String, List<int>> _thumbCache = {};

  // ----- recibido del celular
  int localReceived = 0;
  int localBytes = 0;
  String? lastLocalName;

  Timer? _ticker;
  bool _disposed = false;
  bool initialized = false;

  @override
  String get token => _token;

  @override
  String get pcName => SystemInfo.pcName();

  bool get isPhoneConnected => pairedDevice != null && lastSeen != null && DateTime.now().difference(lastSeen!) < const Duration(seconds: 20);

  bool get hasDestination => destinationRoot != null;

  bool get isMigrating => _engine?.isRunning ?? false;

  String? get qrPayload => port == null || ips.isEmpty ? null : PairingInfo(pcName: pcName, hosts: ips, port: port!, token: _token).encode();

  String? get manualCode => port == null || ips.isEmpty ? null : PairingInfo(pcName: pcName, hosts: ips, port: port!, token: _token).encodeManual();

  LearnedAction? get learnedPurge => google.learnedPurge;

  Future<void> init() async {
    _token = settings.getString('token') ?? PairingInfo.generateToken();
    await settings.setString('token', _token);
    folderLayout = FolderLayoutX.parse(settings.getString('layout'));
    autoWatch = settings.getString('autoWatch') != 'false';
    includeDrive = settings.getString('includeDrive') != 'false';
    if (autoStartReader != null) {
      try {
        autoStart = await autoStartReader!();
      } catch (_) {}
    }
    deleteMode = DeleteModeX.parse(settings.getString('deleteMode'));
    concurrency = (int.tryParse(settings.getString('concurrency') ?? '') ?? 20).clamp(0, 20);
    final savedDevice = settings.getString('device');
    if (savedDevice != null) {
      try {
        pairedDevice = DeviceInfo.fromJson(jsonDecode(savedDevice));
      } catch (_) {}
    }
    google.onLearned = (action) {
      unawaited(_saveLearned(action));
      _notify();
    };
    // Lo aprendido se guarda también fuera de los ajustes, así no se pierde al
    // reinstalar ni al cambiar de laptop (viaja con la carpeta de fotos).
    if (google.learnedPurge != null) {
      unawaited(_saveLearned(google.learnedPurge!));
    } else {
      _adoptLearned(_readLearnedFile(globalLearnedFile));
    }
    final dest = settings.getString('destination');
    if (dest != null && await Directory(dest).exists()) {
      await _openDestination(dest);
    }
    await _startServer();
    if (firewallChecker != null) {
      try {
        firewallOk = await firewallChecker!();
      } catch (_) {}
    }
    _ticker = Timer.periodic(const Duration(seconds: 3), (_) => _tick());
    initialized = true;
    _notify();
    unawaited(_tick());
  }

  Future<void> _startServer() async {
    try {
      ips = await SystemInfo.localIPv4();
      final server = SyncServer(this)
        ..onUnauthorized = (ip) {
          unauthorizedAt = DateTime.now();
          _notify();
        };
      port = await server.start(port: preferredPort, discovery: enableDiscovery);
      _server = server;
      serverError = ips.isEmpty ? 'No hay conexión de red. Conecta la laptop al Wi-Fi.' : null;
    } catch (e) {
      serverError = 'No se pudo iniciar la sincronización: $e';
    }
  }

  Future<void> refreshNetwork() async {
    final now = await SystemInfo.localIPv4();
    if (now.join(',') != ips.join(',')) {
      ips = now;
      serverError = ips.isEmpty ? 'No hay conexión de red. Conecta la laptop al Wi-Fi.' : null;
      _notify();
    }
  }

  /// Solo para pruebas: ejecuta una revisión periódica ya.
  @visibleForTesting
  Future<void> refreshGoogleForTest() => _tick();
  @visibleForTesting
  void notifyForTest() => _notify();

  bool _ticking = false;
  Future<void> _tick() async {
    if (_ticking || _disposed) return;
    _ticking = true;
    try {
      await refreshNetwork();
      if (!isMigrating) {
        final (state, account) = await google.checkState();
        if (state != googleState || account != googleAccount) {
          googleState = state;
          googleAccount = account;
          if (state == GoogleConnState.loggedIn) {
            googleError = null;
            await settings.setString('googleEverLoggedIn', '1');
            // Ya inició sesión: la ventana de Google se oculta y trabaja en segundo plano.
            if (_hideWindowOnLogin) {
              _hideWindowOnLogin = false;
              unawaited(google.minimizeWindow());
            }
          }
        }
        await _maybeResume();
        await _maybeWatch();
        await _maybeDrive();
      }
      _notify();
    } catch (_) {
    } finally {
      _ticking = false;
    }
  }

  /// Si la migración estaba en curso cuando se cerró el programa (o se apagó la
  /// laptop), la retoma sola donde se quedó. Si falló por internet o sesión, lo
  /// vuelve a intentar cada 10 minutos.
  Future<void> _maybeResume() async {
    if (!willResume || destinationRoot == null || isMigrating || _watchRunning || isDriveRunning) return;
    if (progress.state == EngineState.paused || progress.state == EngineState.pausing) return;
    if (_lastResumeAttempt != null && DateTime.now().difference(_lastResumeAttempt!) < resumeDelay) return;
    if (googleState == GoogleConnState.disconnected && settings.getString('googleEverLoggedIn') == '1') {
      if (!_resumeBrowserOpened) {
        _resumeBrowserOpened = true;
        try {
          await google.openBrowser(minimized: true);
        } catch (_) {}
      }
      return;
    }
    if (googleState != GoogleConnState.loggedIn) return;
    if (startProblem() != null) return;
    _lastResumeAttempt = DateTime.now();
    await startMigration(resuming: true);
  }

  /// Revisa Google Fotos cada [watchInterval] y trae automáticamente lo nuevo.
  Future<void> _maybeWatch() async {
    if (!autoWatch || isMigrating || _watchRunning || destinationRoot == null) return;
    // Solo después de que el usuario haya iniciado una migración por su cuenta.
    if (settings.getString('migrationStarted') != '1') return;
    // Mientras la migración completa no termine de verdad, se encarga ella (que
    // también trae lo nuevo). Una revisión rápida no debe darla por terminada.
    if (willResume) return;
    // Respetar la pausa del usuario y no reintentar si falta iniciar sesión.
    if (progress.state == EngineState.paused || progress.state == EngineState.pausing) return;
    if (lastWatch != null && DateTime.now().difference(lastWatch!) < watchInterval) return;
    if (deleteMode == DeleteMode.permanent && !google.canDeletePermanently) return;
    if (googleState == GoogleConnState.disconnected && settings.getString('googleEverLoggedIn') == '1') {
      // Chrome se cerró: se vuelve a abrir minimizado (la sesión sigue guardada).
      try {
        await google.openBrowser(minimized: true);
      } catch (_) {}
      lastWatch = DateTime.now();
      return;
    }
    if (googleState != GoogleConnState.loggedIn) return;
    lastWatch = DateTime.now();
    await checkForNewPhotos();
  }

  /// Busca fotos nuevas en Google Fotos ahora mismo y las trae.
  Future<void> checkForNewPhotos() async {
    if (isMigrating || _watchRunning || destinationRoot == null) return;
    _watchRunning = true;
    lastWatch = DateTime.now();
    try {
      _ensureEngine();
      _notify();
      await _engine!.start(recentOnly: true);
      _library?.invalidate();
    } finally {
      _watchRunning = false;
      _notify();
    }
  }

  /// Botón "Permitir conexión del celular".
  Future<void> fixFirewall() async {
    if (firewallFixer == null || fixingFirewall) return;
    fixingFirewall = true;
    _notify();
    try {
      firewallOk = await firewallFixer!();
    } catch (_) {
    } finally {
      fixingFirewall = false;
      _notify();
    }
  }

  // ------------------------------------------------------------ Google Drive

  /// Copiar también las imágenes y videos de Google Drive.
  bool includeDrive = true;
  MigrationEngine? _driveEngine;
  StreamSubscription<EngineProgress>? _driveSub;
  EngineProgress driveProgress = const EngineProgress();
  bool get isDriveRunning => _driveEngine?.isRunning ?? false;

  /// Cada cuánto se vuelve a revisar Drive cuando ya está al día.
  static Duration driveInterval = const Duration(hours: 6);

  Future<void> setIncludeDrive(bool v) async {
    includeDrive = v;
    await settings.setString('includeDrive', v ? 'true' : 'false');
    if (!v) _driveEngine?.pause();
    _notify();
  }

  /// Baja de Google Drive lo que todavía no está en la laptop.
  Future<String?> startDrive() async {
    if (drive == null) return 'Google Drive no está disponible.';
    if (destinationRoot == null || _ledger == null) return 'Primero elige la carpeta donde se guardarán tus fotos.';
    if (googleState != GoogleConnState.loggedIn) return 'Primero conecta Google e inicia sesión.';
    if (isDriveRunning) return null;
    _driveEngine ??= MigrationEngine(
      source: drive!,
      ledger: _ledger!,
      layout: DestinationLayout(destinationRoot!, folderLayout),
      deleteMode: DeleteMode.keep,
      idPrefix: 'gd:',
      freeBytes: () async => SystemInfo.freeBytes(destinationRoot!),
      concurrency: concurrency == 0 ? 10 : concurrency.clamp(1, 10),
      findExisting: _findExisting,
      onSaved: _saveMetadata,
      backoffBase: backoffBase,
    );
    _driveSub ??= _driveEngine!.progress.listen((p) {
      driveProgress = p;
      if (p.state == EngineState.finished) {
        settings.setString('driveLast', DateTime.now().toIso8601String());
        _library?.invalidate();
        unawaited(_warmThumbnails());
      }
      _notify();
    });
    unawaited(_driveEngine!.start().whenComplete(() => _library?.invalidate()));
    _notify();
    return null;
  }

  /// Revisa Drive solo cuando Google Fotos no está bajando: la primera vez en
  /// cuanto se pueda, luego cada [driveInterval] (o 15 minutos tras un error).
  Future<void> _maybeDrive() async {
    if (!includeDrive || drive == null || isDriveRunning || isMigrating || destinationRoot == null) return;
    if (googleState != GoogleConnState.loggedIn) return;
    if (settings.getString('migrationStarted') != '1') return;
    final wait = driveProgress.state == EngineState.error || driveProgress.state == EngineState.needsLogin ? const Duration(minutes: 15) : driveInterval;
    final last = _driveTriedAt ?? DateTime.tryParse(settings.getString('driveLast') ?? '');
    if (last != null && DateTime.now().difference(last) < wait) return;
    _driveTriedAt = DateTime.now();
    await startDrive();
  }

  DateTime? _driveTriedAt;

  Future<void> _disposeDrive() async {
    await _driveSub?.cancel();
    _driveSub = null;
    final e = _driveEngine;
    _driveEngine = null;
    if (e != null) await e.dispose();
  }

  Future<void> setAutoWatch(bool v) async {
    autoWatch = v;
    await settings.setString('autoWatch', v ? 'true' : 'false');
    _notify();
  }

  Future<void> setAutoStart(bool v) async {
    await settings.setString('autoStartChosen', '1');
    final ok = autoStartWriter == null ? false : await autoStartWriter!(v);
    if (ok) autoStart = v;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ------------------------------------------------------------ ajustes

  Future<void> _openDestination(String path) async {
    await _cleanupSub?.cancel();
    _cleanupSub = null;
    _cleanup = null;
    await _ledger?.close();
    await _meta?.close();
    destinationRoot = path;
    _ledger = await Ledger.open(path);
    try {
      _meta = await MetadataStore.open(path);
    } catch (_) {
      _meta = null;
    }
    _library = LibraryIndex(path, metadata: _meta);
    _thumbnails?.stopWarmUp();
    _thumbnails = ThumbnailService(path, native: thumbnailMaker);
    progress = EngineProgress(migrated: _ledger!.migratedCount, bytes: _ledger!.totalBytesSaved);
    unawaited(_fillMetadata(path));
    unawaited(_warmThumbnails());
    if (google.learnedPurge == null) {
      _adoptLearned(_readLearnedFile(_folderLearnedFile));
    } else {
      unawaited(_saveLearned(google.learnedPurge!));
    }
  }

  /// Motor de miniaturas de Windows (fotos, HEIC y videos). Se puede cambiar en pruebas.
  @visibleForTesting
  static Future<List<int>?> Function(String path, int side)? thumbnailMaker = WinThumbnails.make;

  /// Prepara en segundo plano las miniaturas de toda la carpeta, para que el
  /// celular las vea al instante.
  bool _warming = false;
  Future<void> _warmThumbnails() async {
    final lib = _library, th = _thumbnails;
    if (lib == null || th == null || _warming || thumbnailMaker == null) return;
    _warming = true;
    try {
      final items = await lib.items();
      await th.warmUp([for (final it in items) lib.resolve(it.id)].whereType<File>().toList());
      await th.trimPreviews();
    } catch (_) {
    } finally {
      _warming = false;
    }
  }

  /// Lee en segundo plano los datos (EXIF) de las fotos que aún no los tienen.
  Future<void> _fillMetadata(String path) async {
    final meta = _meta, lib = _library;
    if (meta == null || lib == null) return;
    try {
      final items = await lib.items();
      final n = await meta.fillMissing(items.map((e) => e.relPath), stop: () => _disposed || destinationRoot != path);
      if (n > 0 && destinationRoot == path) {
        lib.invalidate();
        _notify();
      }
    } catch (_) {}
  }

  /// Copia que ya esté en la carpeta (mismo nombre y tamaño exacto).
  Future<File?> _findExisting(CloudItem item) async {
    final lib = _library, root = destinationRoot;
    if (lib == null || root == null || item.fileName == null || item.size == null) return null;
    final items = await lib.items();
    if (!identical(items, _bySizeFor)) {
      _bySizeFor = items;
      _bySize = {for (final it in items) '${it.name.toLowerCase()}|${it.size}': it.relPath};
    }
    final rel = _bySize['${DestinationLayout.sanitizeFileName(item.fileName!).toLowerCase()}|${item.size}'];
    return rel == null ? null : File('$root${Platform.pathSeparator}$rel');
  }

  List<LibraryItem>? _bySizeFor;
  Map<String, String> _bySize = {};

  /// Guarda los metadatos de una foto recién migrada: los de Google y su EXIF.
  Future<void> _saveMetadata(CloudItem item, File file) async {
    final meta = _meta, root = destinationRoot;
    if (meta == null || root == null) return;
    final rel = file.path.substring(root.length).replaceAll(RegExp(r'^[\\/]+'), '');
    final exif = await MetadataReader.read(file, rel);
    await meta.put(exif.merge(MediaMetadata(
      relPath: rel,
      cloudId: item.id,
      taken: item.taken,
      tzOffsetMinutes: item.tzOffsetMinutes,
      uploaded: item.uploaded,
      description: item.description,
    )));
  }

  Future<String?> chooseDestination(String path) async {
    if (isMigrating) return 'Pausa la migración antes de cambiar la carpeta';
    final dir = Directory(path);
    try {
      await dir.create(recursive: true);
      final probe = File('${dir.path}${Platform.pathSeparator}.gi_prueba_escritura');
      await probe.writeAsString('ok');
      await probe.delete();
    } catch (e) {
      return 'No se puede escribir en esa carpeta. Elige otra.';
    }
    await _disposeEngine();
    await _openDestination(path);
    await settings.setString('destination', path);
    _notify();
    return null;
  }

  Future<void> setLayout(FolderLayout layout) async {
    folderLayout = layout;
    await settings.setString('layout', layout.id);
    await _disposeEngine();
    _notify();
  }

  Future<void> setConcurrency(int n) async {
    concurrency = n.clamp(0, 20);
    _engine?.concurrency = concurrency;
    await settings.setString('concurrency', '$concurrency');
    _notify();
  }

  Future<void> setDeleteMode(DeleteMode mode) async {
    deleteMode = mode;
    _engine?.deleteMode = mode;
    await settings.setString('deleteMode', mode.id);
    _notify();
  }

  Future<void> unpair() async {
    _token = PairingInfo.generateToken();
    await settings.setString('token', _token);
    pairedDevice = null;
    lastSeen = null;
    await settings.setString('device', null);
    _notify();
  }

  // ------------------------------------------------------------ Google

  bool _hideWindowOnLogin = false;

  Future<void> connectGoogle() async {
    if (openingBrowser) return;
    _hideWindowOnLogin = googleState != GoogleConnState.loggedIn;
    openingBrowser = true;
    googleError = null;
    _notify();
    try {
      final hint = chromeAccount;
      await google.openBrowser(accountHint: hint.isEmpty ? null : hint);
      final (state, account) = await google.checkState();
      googleState = state == GoogleConnState.disconnected ? GoogleConnState.browserOpen : state;
      googleAccount = account;
      if (state == GoogleConnState.loggedIn && _hideWindowOnLogin) {
        // La sesión ya estaba guardada: no hace falta mostrar la ventana de Google.
        _hideWindowOnLogin = false;
        googleError = null;
        await settings.setString('googleEverLoggedIn', '1');
        unawaited(google.minimizeWindow());
      }
    } catch (e) {
      googleError = '$e';
    } finally {
      openingBrowser = false;
      _notify();
    }
    unawaited(_tick());
  }

  /// Archivo con lo aprendido, común a todas las carpetas de este usuario de Windows.
  static String? get globalLearnedFile {
    final appData = Platform.environment['APPDATA'];
    return appData == null ? null : p.join(appData, 'com.galeriainfinite', 'borrado_permanente.json');
  }

  String? get _folderLearnedFile => destinationRoot == null ? null : p.join(destinationRoot!, Ledger.folderName, 'borrado_permanente.json');

  LearnedAction? _readLearnedFile(String? path) {
    if (path == null) return null;
    try {
      final f = File(path);
      if (!f.existsSync()) return null;
      return LearnedAction.fromJson(jsonDecode(f.readAsStringSync()));
    } catch (_) {
      return null;
    }
  }

  void _adoptLearned(LearnedAction? a) {
    if (a == null || google.learnedPurge != null) return;
    google.learnedPurge = a;
    unawaited(_saveLearned(a));
  }

  Future<void> _saveLearned(LearnedAction action) async {
    final json = jsonEncode(action.toJson());
    if (settings.getString('learnedPurge') != json) await settings.setString('learnedPurge', json);
    for (final path in [if (!_skipGlobalLearned) globalLearnedFile, _folderLearnedFile]) {
      if (path == null) continue;
      try {
        final f = File(path);
        if (f.existsSync() && f.readAsStringSync() == json) continue;
        await f.parent.create(recursive: true);
        await f.writeAsString(json, flush: true);
      } catch (_) {}
    }
  }

  /// En pruebas no se toca el archivo global del usuario.
  @visibleForTesting
  static bool skipGlobalLearned = false;
  bool get _skipGlobalLearned => skipGlobalLearned;

  Future<void> startLearning() async {
    try {
      await google.startLearning();
      googleError = null;
    } catch (e) {
      googleError = 'No se pudo abrir la papelera: $e';
    }
    _notify();
  }

  Future<void> stopLearning() async {
    await google.stopLearning();
    _notify();
  }

  Future<void> forgetLearned() async {
    await settings.setString('learnedPurge', null);
    for (final path in [if (!_skipGlobalLearned) globalLearnedFile, _folderLearnedFile]) {
      try {
        if (path != null && File(path).existsSync()) await File(path).delete();
      } catch (_) {}
    }
    google.learnedPurge = null;
    if (deleteMode == DeleteMode.permanent) await setDeleteMode(DeleteMode.trash);
    _notify();
  }

  // ------------------------------------------------------------ migración

  Future<void> _disposeEngine() async {
    await _disposeDrive();
    await _engineSub?.cancel();
    _engineSub = null;
    final e = _engine;
    _engine = null;
    if (e != null) await e.dispose();
  }

  /// Devuelve un mensaje si no se puede iniciar.
  String? startProblem() {
    if (destinationRoot == null) return 'Primero elige la carpeta donde se guardarán tus fotos.';
    if (googleState != GoogleConnState.loggedIn) return 'Primero conecta Google Fotos e inicia sesión.';
    return null;
  }

  Future<String?> startMigration({bool resuming = false}) async {
    final problem = startProblem();
    if (problem != null) {
      progress = EngineProgress(state: EngineState.error, migrated: progress.migrated, bytes: progress.bytes, message: problem, log: progress.log);
      _notify();
      return problem;
    }
    if (isMigrating) return null;
    await settings.setString('migrationStarted', '1');
    await settings.setString('resumeMigration', '1');
    // Para seguir tras reiniciar la laptop el programa debe abrirse con Windows
    // (si el usuario no lo desactivó a propósito).
    if (!resuming && !autoStart && settings.getString('autoStartChosen') == null && autoStartWriter != null) {
      try {
        if (await autoStartWriter!(true)) autoStart = true;
      } catch (_) {}
    }
    _ensureEngine();
    _fullRunActive = true;
    unawaited(_engine!.start().whenComplete(() {
      _library?.invalidate();
    }));
    _notify();
    return null;
  }

  void _ensureEngine() {
    _engine ??= MigrationEngine(
      source: google,
      ledger: _ledger!,
      layout: DestinationLayout(destinationRoot!, folderLayout),
      deleteMode: deleteMode,
      freeBytes: () async => SystemInfo.freeBytes(destinationRoot!),
      concurrency: concurrency,
      findExisting: _findExisting,
      onSaved: _saveMetadata,
      backoffBase: backoffBase,
    );
    _engine!.deleteMode = deleteMode;
    _engine!.concurrency = concurrency;
    _engineSub ??= _engine!.progress.listen((p) {
      progress = p;
      // Al terminar una migración, la próxima revisión automática será en [watchInterval].
      if (p.state == EngineState.finished) {
        lastWatch = DateTime.now();
        _library?.invalidate();
        unawaited(_warmThumbnails());
        if (_fullRunActive && !_watchRunning) {
          _fullRunActive = false;
          // Solo se da por terminada si de verdad no quedó nada en Google;
          // si quedaron fotos, se reintenta sola cada 10 minutos.
          if (p.remaining == 0) settings.setString('resumeMigration', null);
          if (p.remaining > 0) _lastResumeAttempt = DateTime.now();
        }
      }
      if (p.state == EngineState.needsLogin) googleState = GoogleConnState.browserOpen;
      if ((p.state == EngineState.error || p.state == EngineState.needsLogin) && _fullRunActive && !_watchRunning) {
        // Se cortó a mitad (internet, Google, Chrome): se retoma sola en ~2 minutos.
        _fullRunActive = false;
        _lastResumeAttempt = DateTime.now().subtract(resumeDelay - quickResumeDelay);
      }
      _notify();
    });
  }

  // ---------------------------------------------------- Limpieza de Drive

  /// Copiados de Drive que todavía están en Drive.
  List<LedgerRecord> get driveCopied => _ledger?.records.where((r) => r.id.startsWith('gd:') && r.status == ItemStatus.kept).toList() ?? const [];

  /// Ya movidos a la papelera de Drive (siguen ocupando espacio en Google).
  List<LedgerRecord> get driveInTrash =>
      _ledger?.records.where((r) => r.id.startsWith('gd:') && r.status == ItemStatus.deleted && r.key == 'drive-trash').toList() ?? const [];

  /// Borrados para siempre de Drive.
  int get driveDeletedCount => _ledger?.records.where((r) => r.id.startsWith('gd:') && r.status == ItemStatus.deleted && r.key != 'drive-trash').length ?? 0;

  bool driveCleaning = false;
  String? driveCleanMessage;
  int driveCleanDone = 0, driveCleanTotal = 0;

  /// ¿La copia de la laptop está completa? (mismo tamaño y misma huella SHA-256).
  static Future<bool> verifyLocalCopy(LedgerRecord r) async {
    final path = r.path;
    if (path == null) return false;
    final f = File(path);
    try {
      if (!await f.exists()) return false;
      if (r.size != null && await f.length() != r.size) return false;
      if (r.sha256 != null && r.sha256!.isNotEmpty) {
        final digest = await sha256.bind(f.openRead()).first;
        if (digest.toString() != r.sha256!.toLowerCase()) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Libera Drive: manda a la papelera (o borra para siempre) SOLO los archivos
  /// de Drive cuya copia en la laptop se comprobó completa justo antes.
  Future<String?> cleanDrive({required bool permanent}) async {
    final d = drive, l = _ledger;
    if (d == null || l == null) return 'Primero elige la carpeta de tus fotos.';
    if (driveCleaning) return null;
    if (isDriveRunning) return 'Espera a que termine la copia de Drive en curso.';
    final todo = [...driveCopied, if (permanent) ...driveInTrash];
    if (todo.isEmpty) return 'No hay archivos de Drive con copia para borrar.';
    driveCleaning = true;
    driveCleanDone = 0;
    driveCleanTotal = todo.length;
    driveCleanMessage = 'Comprobando las copias de tu laptop…';
    _notify();
    var ok = 0, noCopy = 0, failed = 0;
    String? lastError;
    try {
      for (var i = 0; i < todo.length; i += 20) {
        final batch = todo.sublist(i, i + 20 > todo.length ? todo.length : i + 20);
        final verified = <LedgerRecord>[];
        for (final r in batch) {
          if (await verifyLocalCopy(r)) {
            verified.add(r);
          } else {
            noCopy++;
          }
        }
        Future<void> mark(LedgerRecord r) async {
          ok++;
          await l.record(LedgerRecord(
              id: r.id, status: ItemStatus.deleted, time: DateTime.now(), name: r.name, path: r.path, sha256: r.sha256, size: r.size, key: permanent ? 'drive-deleted' : 'drive-trash'));
        }

        Future<void> apply(List<LedgerRecord> rs) {
          final items = [for (final r in rs) CloudItem(id: r.id.substring(3), fileName: r.name, size: r.size)];
          return permanent ? d.deletePermanently(items) : d.trash(items);
        }

        if (verified.isNotEmpty) {
          try {
            await apply(verified);
            for (final r in verified) {
              await mark(r);
            }
          } on CloudAuthException {
            rethrow;
          } catch (_) {
            // Uno a uno, para saber cuáles fallaron.
            for (final r in verified) {
              try {
                await apply([r]);
                await mark(r);
              } on CloudAuthException {
                rethrow;
              } catch (e) {
                failed++;
                lastError = '$e';
              }
            }
          }
        }
        driveCleanDone = i + batch.length;
        driveCleanMessage = '${permanent ? 'Borrando de Drive' : 'Moviendo a la papelera de Drive'}… $driveCleanDone de ${todo.length}';
        _notify();
      }
      driveCleanMessage = [
        permanent ? 'Listo: $ok archivo(s) borrados para siempre de Drive (se liberó su espacio).' : 'Listo: $ok archivo(s) en la papelera de Drive. Ojo: siguen ocupando espacio hasta que se eliminen definitivamente.',
        if (noCopy > 0) '$noCopy no se tocaron porque su copia en la laptop no está completa (falta o cambió).',
        if (failed > 0) '$failed no se pudieron borrar: $lastError',
      ].join(' ');
      return null;
    } on CloudAuthException catch (e) {
      driveCleanMessage = 'Se detuvo: $e';
      return '$e';
    } catch (e) {
      driveCleanMessage = 'Se detuvo: $e';
      return '$e';
    } finally {
      driveCleaning = false;
      _notify();
    }
  }

  /// Informe para soporte ("Ver errores" en Ajustes): todo lo que hace falta para
  /// entender qué pasa, sin contraseñas ni el correo completo.
  Future<String> errorReport() async {
    String mask(String? m) {
      if (m == null || !m.contains('@')) return m ?? '-';
      final i = m.indexOf('@');
      return '${m.substring(0, i > 2 ? 2 : 1)}***${m.substring(i)}';
    }

    String prog(EngineProgress x) => 'estado=${x.state.name} · en Google=${x.googleTotal} · migradas=${x.migrated} · ya estaban=${x.alreadyDone} · '
        'pendientes=${x.remaining} · errores=${x.failed} · encontradas=${x.found} · bytes=${x.bytes}\n  mensaje: ${x.message ?? '-'}';

    Future<String> readFile(String name) async {
      final root = destinationRoot;
      if (root == null) return '(sin carpeta)';
      final f = File(p.join(root, Ledger.folderName, name));
      try {
        if (!await f.exists()) return '(no existe)';
        final t = await f.readAsString();
        return t.length > 20000 ? '${t.substring(0, 20000)}\n…(recortado)' : t;
      } catch (e) {
        return '(no se pudo leer: $e)';
      }
    }

    final b = StringBuffer()
      ..writeln('===== Inf Gallery — informe de errores =====')
      ..writeln('Versión: $kAppVersion · ${DateTime.now().toIso8601String().substring(0, 19)}')
      ..writeln('Windows: ${Platform.operatingSystemVersion}')
      ..writeln('Carpeta de fotos: ${destinationRoot ?? '-'}')
      ..writeln('Google: ${googleState.name} (${mask(googleAccount)})')
      ..writeln('Modo de borrado: ${deleteMode.name} · descargas a la vez: ${concurrency == 0 ? 'Máx' : concurrency} · Drive: ${includeDrive ? 'sí' : 'no'}')
      ..writeln('Migrando ahora: ${isMigrating ? 'sí' : 'no'} · Drive copiando: ${isDriveRunning ? 'sí' : 'no'}')
      ..writeln()
      ..writeln('--- Google Fotos ---')
      ..writeln(prog(progress))
      ..writeln('--- Google Drive ---')
      ..writeln(prog(driveProgress));
    final l = _ledger;
    if (l != null) {
      final by = <String, int>{};
      for (final r in l.records) {
        final k = '${r.id.length > 3 ? r.id.substring(0, 3) : '?'}${r.status.name}';
        by[k] = (by[k] ?? 0) + 1;
      }
      b
        ..writeln()
        ..writeln('--- Registro (fuente+estado = cantidad) ---')
        ..writeln((by.entries.toList()..sort((x, y) => x.key.compareTo(y.key))).map((e) => '${e.key}=${e.value}').join(', '));
      final failed = l.records.where((r) => r.status == ItemStatus.failed || (r.status == ItemStatus.saved && r.attempts > 0)).toList()
        ..sort((x, y) => y.time.compareTo(x.time));
      b
        ..writeln()
        ..writeln('--- Fotos con problemas (${failed.length}) ---');
      for (final r in failed.take(80)) {
        b.writeln('${r.time.toIso8601String().substring(0, 19)}  ${r.status.name}  intentos=${r.attempts}  ${r.name ?? r.id}: ${r.error ?? '-'}');
      }
    }
    b
      ..writeln()
      ..writeln('--- Conteo anterior de Google Fotos (conteo.json) ---')
      ..writeln(await readFile('conteo.json'))
      ..writeln()
      ..writeln('--- Última pasada de Google Fotos (diagnostico.txt) ---')
      ..writeln(await readFile('diagnostico.txt'))
      ..writeln()
      ..writeln('--- Última pasada de Drive (diagnostico_gd.txt) ---')
      ..writeln(await readFile('diagnostico_gd.txt'))
      ..writeln()
      ..writeln('--- Actividad reciente de Google Fotos ---');
    for (final line in progress.log) {
      b.writeln(line);
    }
    b
      ..writeln()
      ..writeln('--- Actividad reciente de Drive ---');
    for (final line in driveProgress.log) {
      b.writeln(line);
    }
    return b.toString();
  }

  /// Guarda el informe en un archivo de la carpeta de fotos y devuelve la ruta.
  Future<String> saveErrorReport() async {
    final text = await errorReport();
    final dir = destinationRoot == null ? Directory.systemTemp : Directory(p.join(destinationRoot!, Ledger.folderName));
    await dir.create(recursive: true);
    final f = File(p.join(dir.path, 'informe_errores.txt'));
    await f.writeAsString(text);
    return f.path;
  }

  /// Fotos de Google Fotos que Google no deja bajar (tras varios intentos), con su motivo.
  List<LedgerRecord> get stuckItems {
    final l = _ledger;
    if (l == null) return const [];
    return l.records.where((r) => r.id.startsWith('gp:') && MigrationEngine.isStuckRecord(r)).toList()
      ..sort((a, b) => (a.name ?? a.id).compareTo(b.name ?? b.id));
  }

  /// "Reintentar": vuelve a intentar las que no se pudieron bajar y arranca la migración.
  Future<String?> retryStuck() async {
    final l = _ledger;
    if (l == null) return 'Primero elige la carpeta de tus fotos.';
    if (isMigrating) return 'Espera a que termine la pasada en curso.';
    for (final r in stuckItems) {
      await l.record(LedgerRecord(id: r.id, status: r.status, time: DateTime.now(), name: r.name, path: r.path, sha256: r.sha256, size: r.size, error: r.error, attempts: 0, key: r.key));
    }
    _notify();
    return startMigration();
  }

  /// Espera normal entre reintentos automáticos, y la espera tras un corte.
  static Duration resumeDelay = const Duration(minutes: 10);
  static Duration quickResumeDelay = const Duration(minutes: 2);

  Future<void> pauseMigration() async {
    // El usuario pausó: no se retoma sola hasta que pulse "Continuar".
    await settings.setString('resumeMigration', null);
    _engine?.pause();
    _notify();
  }

  // ------------------------------------------------------------ SyncHost

  @override
  DestinationLayout get destination => DestinationLayout(destinationRoot ?? Directory.systemTemp.path, folderLayout);

  @override
  Ledger? get ledger => _ledger;

  @override
  LibraryIndex? get library => _library;

  @override
  ThumbnailService? get thumbnails => _thumbnails;

  @override
  void onDevicePaired(DeviceInfo device) {
    pairedDevice = device;
    lastSeen = DateTime.now();
    settings.setString('device', jsonEncode(device.toJson()));
    _notify();
  }

  @override
  void onDeviceSeen() {
    final wasConnected = isPhoneConnected;
    lastSeen = DateTime.now();
    if (!wasConnected) _notify();
  }

  @override
  void onLocalFileReceived(String name, int size) {
    localReceived++;
    localBytes += size;
    lastLocalName = name;
    _notify();
  }

  @override
  Map<String, Object?> statusJson() => {
        'pcName': pcName,
        'paired': pairedDevice?.toJson(),
        'destination': destinationRoot,
        'hasDestination': destinationRoot != null,
        'deleteMode': deleteMode.id,
        'layout': folderLayout.id,
        'google': {'state': googleState.name, 'account': googleAccount},
        'canStart': startProblem() == null,
        'startProblem': startProblem(),
        'progress': progress.toJson(),
        'autoWatch': autoWatch,
        'cleanup': cleanupProgress.toJson(),
        'lastWatch': lastWatch?.millisecondsSinceEpoch,
        'local': {'received': localReceived, 'bytes': localBytes, 'last': lastLocalName},
      };

  @override
  Future<void> startCloudMigration() async {
    await startMigration();
  }

  @override
  Future<void> pauseCloudMigration() => pauseMigration();

  @override
  Future<Map<String, Object?>> cloudList(String? cursor) async {
    if (googleState != GoogleConnState.loggedIn) {
      return {'items': const [], 'next': null, 'state': googleState.name, 'error': 'Primero conecta Google Fotos en la laptop e inicia sesión.'};
    }
    try {
      final page = await google.listPage(cursor);
      final ledger = _ledger;
      final items = <Map<String, Object?>>[];
      for (final it in page.items) {
        _cloudItems[it.id] = it;
        final ext = it.thumbUrl ?? '';
        items.add({
          'id': it.id,
          'taken': it.taken?.millisecondsSinceEpoch,
          'video': ext.contains('video') || ext.contains('=m'),
          'done': ledger != null && ledger.isFinished('gp:${it.id}'),
          'owned': it.isOwned,
        });
      }
      return {'items': items, 'next': page.nextCursor, 'state': googleState.name};
    } on CloudAuthException catch (e) {
      googleState = GoogleConnState.browserOpen;
      _notify();
      return {'items': const [], 'next': null, 'state': googleState.name, 'error': e.message};
    } catch (e) {
      return {'items': const [], 'next': null, 'state': googleState.name, 'error': '$e'};
    }
  }

  @override
  Future<List<int>?> cloudThumb(String id) async {
    final cached = _thumbCache[id];
    if (cached != null) return cached;
    final url = _cloudItems[id]?.thumbUrl;
    if (url == null) return null;
    try {
      final bytes = await google.fetchThumb('$url=w320-h320-c');
      if (bytes != null) {
        if (_thumbCache.length > 3000) _thumbCache.remove(_thumbCache.keys.first);
        _thumbCache[id] = bytes;
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> migrateSelected(List<String> ids) async {
    final problem = startProblem();
    if (problem != null) return problem;
    if (isMigrating) return 'Ya hay una migración en curso. Espera a que termine o páusala.';
    final items = ids.map((id) => _cloudItems[id] ?? CloudItem(id: id)).where((i) => i.deleteKey != null || deleteMode == DeleteMode.keep).toList();
    if (items.isEmpty) return 'Vuelve a cargar "Mis fotos de Google" y elige de nuevo.';
    await settings.setString('migrationStarted', '1');
    _ensureEngine();
    unawaited(_engine!.start(only: items).whenComplete(() {
      _library?.invalidate();
    }));
    _notify();
    return null;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _ticker?.cancel();
    _thumbnails?.stopWarmUp();
    await _disposeEngine();
    await _server?.stop();
    await _ledger?.close();
    await _meta?.close();
    await google.dispose();
    super.dispose();
  }
}
