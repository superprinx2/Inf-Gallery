import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:gi_core/gi_core.dart';

import '../google/google_photos_source.dart';
import 'system_info.dart';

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
  Future<void> setString(String key, String? value) async =>
      value == null ? data.remove(key) : data[key] = value;
}

/// Lo que la app necesita de Google Fotos (permite una versión falsa en pruebas).
abstract class GoogleConnector implements CloudSource {
  Future<void> openBrowser();
  Future<(GoogleConnState, String?)> checkState();
  Future<void> startLearning();
  Future<void> stopLearning();
  bool get isLearning;
  LearnedAction? get learnedPurge;
  set onLearned(void Function(LearnedAction action)? cb);
  Future<void> dispose();
}

class GooglePhotosConnector extends GooglePhotosSource
    implements GoogleConnector {
  GooglePhotosConnector({super.learnedPurge});
}

/// Estado y lógica central del programa de Windows.
class AppController extends ChangeNotifier implements SyncHost {
  final SettingsStore settings;
  final GoogleConnector google;
  final bool enableDiscovery;
  final int preferredPort;

  AppController(
      {required this.settings,
      required this.google,
      this.enableDiscovery = true,
      this.preferredPort = kDefaultSyncPort});

  // ----- ajustes
  String? destinationRoot;
  FolderLayout folderLayout = FolderLayout.yearMonth;
  DeleteMode deleteMode = DeleteMode.trash;
  late String _token;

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
  String? googleError;
  bool openingBrowser = false;

  // ----- migración
  Ledger? _ledger;
  MigrationEngine? _engine;
  StreamSubscription<EngineProgress>? _engineSub;
  EngineProgress progress = const EngineProgress();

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

  bool get isPhoneConnected =>
      pairedDevice != null &&
      lastSeen != null &&
      DateTime.now().difference(lastSeen!) < const Duration(seconds: 20);

  bool get hasDestination => destinationRoot != null;

  bool get isMigrating => _engine?.isRunning ?? false;

  String? get qrPayload => port == null || ips.isEmpty
      ? null
      : PairingInfo(pcName: pcName, hosts: ips, port: port!, token: _token)
          .encode();

  String? get manualCode => port == null || ips.isEmpty
      ? null
      : PairingInfo(pcName: pcName, hosts: ips, port: port!, token: _token).encodeManual();

  LearnedAction? get learnedPurge => google.learnedPurge;

  Future<void> init() async {
    _token = settings.getString('token') ?? PairingInfo.generateToken();
    await settings.setString('token', _token);
    folderLayout = FolderLayoutX.parse(settings.getString('layout'));
    deleteMode = DeleteModeX.parse(settings.getString('deleteMode'));
    final savedDevice = settings.getString('device');
    if (savedDevice != null) {
      try {
        pairedDevice = DeviceInfo.fromJson(jsonDecode(savedDevice));
      } catch (_) {}
    }
    google.onLearned = (action) {
      settings.setString('learnedPurge', jsonEncode(action.toJson()));
      _notify();
    };
    final dest = settings.getString('destination');
    if (dest != null && await Directory(dest).exists()) {
      await _openDestination(dest);
    }
    await _startServer();
    _ticker = Timer.periodic(const Duration(seconds: 3), (_) => _tick());
    initialized = true;
    _notify();
    unawaited(_tick());
  }

  Future<void> _startServer() async {
    try {
      ips = await SystemInfo.localIPv4();
      final server = SyncServer(this);
      port =
          await server.start(port: preferredPort, discovery: enableDiscovery);
      _server = server;
      serverError = ips.isEmpty
          ? 'No hay conexión de red. Conecta la laptop al Wi-Fi.'
          : null;
    } catch (e) {
      serverError = 'No se pudo iniciar la sincronización: $e';
    }
  }

  Future<void> refreshNetwork() async {
    final now = await SystemInfo.localIPv4();
    if (now.join(',') != ips.join(',')) {
      ips = now;
      serverError = ips.isEmpty
          ? 'No hay conexión de red. Conecta la laptop al Wi-Fi.'
          : null;
      _notify();
    }
  }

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
          if (state == GoogleConnState.loggedIn) googleError = null;
        }
      }
      _notify();
    } catch (_) {
    } finally {
      _ticking = false;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ------------------------------------------------------------ ajustes

  Future<void> _openDestination(String path) async {
    await _ledger?.close();
    destinationRoot = path;
    _ledger = await Ledger.open(path);
    progress = EngineProgress(
        migrated: _ledger!.count(ItemStatus.deleted),
        bytes: _ledger!.totalBytesSaved);
  }

  Future<String?> chooseDestination(String path) async {
    if (isMigrating) return 'Pausa la migración antes de cambiar la carpeta';
    final dir = Directory(path);
    try {
      await dir.create(recursive: true);
      final probe =
          File('${dir.path}${Platform.pathSeparator}.gi_prueba_escritura');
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

  Future<void> connectGoogle() async {
    if (openingBrowser) return;
    openingBrowser = true;
    googleError = null;
    _notify();
    try {
      await google.openBrowser();
      final (state, account) = await google.checkState();
      googleState = state == GoogleConnState.disconnected
          ? GoogleConnState.browserOpen
          : state;
      googleAccount = account;
    } catch (e) {
      googleError = '$e';
    } finally {
      openingBrowser = false;
      _notify();
    }
    unawaited(_tick());
  }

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
    if (google is GooglePhotosSource)
      (google as GooglePhotosSource).learnedPurge = null;
    if (deleteMode == DeleteMode.permanent)
      await setDeleteMode(DeleteMode.trash);
    _notify();
  }

  // ------------------------------------------------------------ migración

  Future<void> _disposeEngine() async {
    await _engineSub?.cancel();
    _engineSub = null;
    final e = _engine;
    _engine = null;
    if (e != null) await e.dispose();
  }

  /// Devuelve un mensaje si no se puede iniciar.
  String? startProblem() {
    if (destinationRoot == null)
      return 'Primero elige la carpeta donde se guardarán tus fotos.';
    if (googleState != GoogleConnState.loggedIn)
      return 'Primero conecta Google Fotos e inicia sesión.';
    if (deleteMode == DeleteMode.permanent && google.learnedPurge == null) {
      return 'Para el borrado permanente, primero enséñale al programa cómo se hace (botón "Aprender").';
    }
    return null;
  }

  Future<String?> startMigration() async {
    final problem = startProblem();
    if (problem != null) {
      progress = EngineProgress(
          state: EngineState.error,
          migrated: progress.migrated,
          bytes: progress.bytes,
          message: problem,
          log: progress.log);
      _notify();
      return problem;
    }
    if (isMigrating) return null;
    _engine ??= MigrationEngine(
      source: google,
      ledger: _ledger!,
      layout: DestinationLayout(destinationRoot!, folderLayout),
      deleteMode: deleteMode,
      freeBytes: () async => SystemInfo.freeBytes(destinationRoot!),
    );
    _engine!.deleteMode = deleteMode;
    _engineSub ??= _engine!.progress.listen((p) {
      progress = p;
      if (p.state == EngineState.needsLogin)
        googleState = GoogleConnState.browserOpen;
      _notify();
    });
    unawaited(_engine!.start());
    _notify();
    return null;
  }

  Future<void> pauseMigration() async {
    _engine?.pause();
    _notify();
  }

  // ------------------------------------------------------------ SyncHost

  @override
  DestinationLayout get destination => DestinationLayout(
      destinationRoot ?? Directory.systemTemp.path, folderLayout);

  @override
  Ledger? get ledger => _ledger;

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
        'local': {
          'received': localReceived,
          'bytes': localBytes,
          'last': lastLocalName
        },
      };

  @override
  Future<void> startCloudMigration() async {
    await startMigration();
  }

  @override
  Future<void> pauseCloudMigration() => pauseMigration();

  @override
  Future<void> dispose() async {
    _disposed = true;
    _ticker?.cancel();
    await _disposeEngine();
    await _server?.stop();
    await _ledger?.close();
    await google.dispose();
    super.dispose();
  }
}
