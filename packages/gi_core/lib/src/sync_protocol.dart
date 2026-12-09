import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'destination_layout.dart';
import 'ledger.dart';
import 'library.dart';
import 'media_verifier.dart';
import 'pairing.dart';

/// Puertos por defecto.
const int kDefaultSyncPort = 47810;
const int kDiscoveryPort = 47811;

/// Información del celular emparejado.
class DeviceInfo {
  final String name;
  final String model;
  final String manufacturer;
  final String osVersion;

  const DeviceInfo({required this.name, this.model = '', this.manufacturer = '', this.osVersion = ''});

  Map<String, Object?> toJson() => {'name': name, 'model': model, 'manufacturer': manufacturer, 'osVersion': osVersion};

  static DeviceInfo fromJson(Object? j) {
    if (j is! Map) return const DeviceInfo(name: 'Celular');
    String s(Object? v, [String d = '']) => v is String ? (v.length > 80 ? v.substring(0, 80) : v) : d;
    return DeviceInfo(
      name: s(j['name'], 'Celular').isEmpty ? 'Celular' : s(j['name'], 'Celular'),
      model: s(j['model']),
      manufacturer: s(j['manufacturer']),
      osVersion: s(j['osVersion']),
    );
  }
}

/// Lo que el programa de Windows debe proveer al servidor.
abstract class SyncHost {
  String get pcName;
  String get token;
  void onDevicePaired(DeviceInfo device);
  void onDeviceSeen();
  Map<String, Object?> statusJson();
  Future<void> startCloudMigration();
  Future<void> pauseCloudMigration();

  /// Carpeta y organización para lo que llega desde el celular.
  DestinationLayout get destination;
  Ledger? get ledger;
  void onLocalFileReceived(String name, int size);

  /// Biblioteca de la laptop para verla desde el celular (null si no hay carpeta).
  LibraryIndex? get library;
  ThumbnailService? get thumbnails;

  /// "Mis fotos de Google": una página del listado de la nube
  /// ({items:[{id,taken,video,done}], next, state}).
  Future<Map<String, Object?>> cloudList(String? cursor);

  /// Miniatura (JPEG) de un elemento de la nube, o null.
  Future<List<int>?> cloudThumb(String id);

  /// Migra los elementos elegidos. Devuelve un mensaje de error o null.
  Future<String?> migrateSelected(List<String> ids);

  /// Asistente de limpieza: analizar (no borra) y liberar espacio. Mensaje de error o null.
  Future<String?> cleanupScan();
  /// [mode]: 'trash' o 'permanent' (si falta, el de Ajustes).
  Future<String?> cleanupClean({String? mode});
}

/// Servidor HTTP en la red local (Wi-Fi) que corre en la laptop.
class SyncServer {
  final SyncHost host;

  /// Se llama cuando un celular usa un código viejo o falso (para avisar en la laptop).
  void Function(String remoteAddress)? onUnauthorized;
  HttpServer? _server;
  RawDatagramSocket? _discovery;
  int _activeUploads = 0;

  SyncServer(this.host);

  int? get port => _server?.port;
  bool get isRunning => _server != null;

  Future<int> start({int port = kDefaultSyncPort, bool discovery = true}) async {
    if (_server != null) return _server!.port;
    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    } on SocketException {
      // Puerto ocupado: usar uno libre.
      server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    server.idleTimeout = const Duration(seconds: 120);
    _server = server;
    server.listen(_handle, onError: (_) {});
    if (discovery) {
      try {
        final sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, kDiscoveryPort, reuseAddress: true);
        _discovery = sock;
        sock.listen((event) {
          if (event != RawSocketEvent.read) return;
          final dg = sock.receive();
          if (dg == null) return;
          final msg = utf8.decode(dg.data, allowMalformed: true);
          if (msg == 'GI?${tokenTag(host.token)}') {
            sock.send(utf8.encode('GI!${_server?.port ?? port}'), dg.address, dg.port);
          }
        });
      } catch (_) {
        // Sin descubrimiento automático: igual funciona con las IPs del QR.
      }
    }
    return server.port;
  }

  Future<void> stop() async {
    _discovery?.close();
    _discovery = null;
    await _server?.close(force: true);
    _server = null;
  }

  /// Clave de solo lectura (para que un reproductor de video externo abra un archivo).
  static String viewKey(String token) => sha256.convert(utf8.encode('gi-view:$token')).toString().substring(0, 32);

  static String tokenTag(String token) => sha256.convert(utf8.encode('gi-discovery:$token')).toString().substring(0, 16);

  Future<void> _json(HttpResponse res, int code, Object body) async {
    res.statusCode = code;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }

  bool _authorized(HttpRequest req) {
    final auth = req.headers.value(HttpHeaders.authorizationHeader);
    if (auth == null) return false;
    final expected = 'Bearer ${host.token}';
    if (auth.length != expected.length) return false;
    var diff = 0;
    for (var i = 0; i < auth.length; i++) {
      diff |= auth.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<Object?> _readJson(HttpRequest req) async {
    final body = await utf8.decoder.bind(req).join().timeout(const Duration(seconds: 20));
    if (body.length > 64 * 1024) throw const FormatException('Cuerpo demasiado grande');
    if (body.isEmpty) return null;
    return jsonDecode(body);
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final path = req.uri.path;
      if (path == '/api/info' && req.method == 'GET') {
        return await _json(res, 200, {'app': PairingInfo.appId, 'name': host.pcName, 'v': PairingInfo.protocolVersion});
      }
      if (!path.startsWith('/api/')) return await _json(res, 404, {'error': 'No encontrado'});
      if (path == '/api/file' && req.method == 'GET' && req.uri.queryParameters['k'] == viewKey(host.token)) {
        return await _serveFile(req);
      }
      if (!_authorized(req)) {
        await req.drain<void>().catchError((_) {});
        try {
          onUnauthorized?.call(req.connectionInfo?.remoteAddress.address ?? '?');
        } catch (_) {}
        return await _json(res, 401, {'error': 'El código de la laptop cambió. Vuelve a escanear el QR que muestra el programa.', 'code': 'rescan'});
      }
      host.onDeviceSeen();
      switch ('${req.method} $path') {
        case 'POST /api/pair':
          final device = DeviceInfo.fromJson(await _readJson(req));
          host.onDevicePaired(device);
          return await _json(res, 200, {'ok': true, 'pcName': host.pcName});
        case 'GET /api/status':
        case 'POST /api/heartbeat':
          if (req.method == 'POST') await req.drain<void>();
          return await _json(res, 200, host.statusJson());
        case 'POST /api/cloud/start':
          await req.drain<void>();
          unawaited(host.startCloudMigration());
          return await _json(res, 200, {'ok': true});
        case 'POST /api/cloud/pause':
          await req.drain<void>();
          await host.pauseCloudMigration();
          return await _json(res, 200, {'ok': true});
        case 'GET /api/has':
          final sha = req.uri.queryParameters['sha256'] ?? '';
          final rec = host.ledger?.findBySha(sha.toLowerCase());
          return await _json(res, 200, {'exists': rec != null, 'path': rec?.path});
        case 'GET /api/library':
          return await _library(req);
        case 'GET /api/thumb':
          return await _thumb(req);
        case 'GET /api/preview':
          return await _thumb(req, preview: true);
        case 'GET /api/file':
          return await _serveFile(req);
        case 'GET /api/cloud/list':
          return await _json(res, 200, await host.cloudList(req.uri.queryParameters['cursor']));
        case 'GET /api/cloud/thumb':
          final bytes = await host.cloudThumb(req.uri.queryParameters['id'] ?? '');
          if (bytes == null) return await _json(res, 404, {'error': 'Sin miniatura'});
          res.headers.contentType = ContentType('image', 'jpeg');
          res.headers.set(HttpHeaders.cacheControlHeader, 'private, max-age=604800');
          res.contentLength = bytes.length;
          res.add(bytes);
          return await res.close();
        case 'POST /api/cloud/migrate':
          final body = await _readJson(req);
          final ids = body is Map && body['ids'] is List ? (body['ids'] as List).whereType<String>().take(5000).toList() : <String>[];
          if (ids.isEmpty) return await _json(res, 400, {'error': 'No elegiste fotos'});
          final err = await host.migrateSelected(ids);
          return await _json(res, err == null ? 200 : 409, err == null ? {'ok': true, 'count': ids.length} : {'error': err});
        case 'POST /api/cleanup/scan':
          await req.drain<void>();
          final e1 = await host.cleanupScan();
          return await _json(res, e1 == null ? 200 : 409, e1 == null ? {'ok': true} : {'error': e1});
        case 'POST /api/cleanup/clean':
          await req.drain<void>();
          final e2 = await host.cleanupClean(mode: req.uri.queryParameters['mode']);
          return await _json(res, e2 == null ? 200 : 409, e2 == null ? {'ok': true} : {'error': e2});
        case 'PUT /api/upload':
          return await _upload(req);
        default:
          await req.drain<void>().catchError((_) {});
          return await _json(res, 404, {'error': 'Ruta desconocida'});
      }
    } catch (e) {
      try {
        await _json(res, 500, {'error': '$e'});
      } catch (_) {}
    }
  }

  Future<void> _library(HttpRequest req) async {
    final lib = host.library;
    if (lib == null) return _json(req.response, 409, {'error': 'La laptop aún no tiene carpeta de fotos'});
    final q = req.uri.queryParameters;
    final offset = (int.tryParse(q['offset'] ?? '') ?? 0).clamp(0, 1 << 30);
    final limit = (int.tryParse(q['limit'] ?? '') ?? 500).clamp(1, 2000);
    final all = await lib.items();
    if (q['rev'] != null && q['rev'] == lib.rev && lib.rev.isNotEmpty) {
      return _json(req.response, 200, {'total': all.length, 'unchanged': true, 'rev': lib.rev, 'viewKey': viewKey(host.token)});
    }
    final page = all.skip(offset).take(limit).map((e) => e.toJson()).toList();
    return _json(req.response, 200, {'total': all.length, 'offset': offset, 'items': page, 'rev': lib.rev, 'viewKey': viewKey(host.token)});
  }

  Future<void> _thumb(HttpRequest req, {bool preview = false}) async {
    final res = req.response;
    final file = host.library?.resolve(req.uri.queryParameters['id'] ?? '');
    if (file == null) return _json(res, 404, {'error': 'No existe'});
    final svc = host.thumbnails;
    final thumb = preview ? await svc?.previewFor(file) : await svc?.thumbnailFor(file);
    if (thumb == null) return _json(res, 404, {'error': 'Sin miniatura para este formato'});
    res.headers.contentType = ContentType('image', 'jpeg');
    res.headers.set(HttpHeaders.cacheControlHeader, 'private, max-age=31536000, immutable');
    res.contentLength = await thumb.length();
    await res.addStream(thumb.openRead());
    await res.close();
  }

  static const _mime = {
    'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png', 'gif': 'image/gif', 'webp': 'image/webp',
    'heic': 'image/heic', 'heif': 'image/heif', 'avif': 'image/avif', 'bmp': 'image/bmp', 'tif': 'image/tiff', 'tiff': 'image/tiff',
    'dng': 'image/x-adobe-dng', 'mp4': 'video/mp4', 'm4v': 'video/mp4', 'mov': 'video/quicktime', '3gp': 'video/3gpp',
    'mkv': 'video/x-matroska', 'webm': 'video/webm', 'avi': 'video/x-msvideo', 'mts': 'video/mp2t', 'm2ts': 'video/mp2t',
    'wmv': 'video/x-ms-wmv', 'mpg': 'video/mpeg', 'mpeg': 'video/mpeg',
  };

  /// Envía el archivo original; admite "Range" para que los videos se puedan adelantar.
  Future<void> _serveFile(HttpRequest req) async {
    final res = req.response;
    final file = host.library?.resolve(req.uri.queryParameters['id'] ?? '');
    if (file == null) return _json(res, 404, {'error': 'No existe'});
    final length = await file.length();
    final ext = MediaVerifier.extensionOf(file.path);
    final parts = (_mime[ext] ?? 'application/octet-stream').split('/');
    res.headers.contentType = ContentType(parts[0], parts[1]);
    res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    res.headers.set(HttpHeaders.cacheControlHeader, 'private, max-age=31536000');
    var start = 0, end = length - 1;
    final range = req.headers.value(HttpHeaders.rangeHeader);
    if (range != null) {
      final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range.trim());
      if (m == null) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
        return res.close();
      }
      final a = m.group(1)!, b = m.group(2)!;
      if (a.isEmpty && b.isNotEmpty) {
        start = (length - int.parse(b)).clamp(0, length);
      } else {
        start = int.tryParse(a) ?? 0;
        if (b.isNotEmpty) end = int.parse(b).clamp(0, length - 1);
      }
      if (start > end || start >= length) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
        return res.close();
      }
      res.statusCode = HttpStatus.partialContent;
      res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$length');
    }
    res.contentLength = end - start + 1;
    if (req.method == 'HEAD') return res.close();
    await res.addStream(file.openRead(start, end + 1));
    await res.close();
  }

  Future<void> _upload(HttpRequest req) async {
    final res = req.response;
    final ledger = host.ledger;
    if (ledger == null) {
      await req.drain<void>().catchError((_) {});
      return await _json(res, 409, {'error': 'Elige primero una carpeta destino en el programa de la laptop'});
    }
    final rawName = Uri.decodeComponent(req.headers.value('x-gi-name') ?? 'archivo');
    final size = int.tryParse(req.headers.value('x-gi-size') ?? '');
    final expectedSha = (req.headers.value('x-gi-sha256') ?? '').toLowerCase();
    final takenMs = int.tryParse(req.headers.value('x-gi-taken') ?? '');
    final taken = takenMs != null && takenMs > 0 ? DateTime.fromMillisecondsSinceEpoch(takenMs) : null;
    if (size == null || size <= 0 || expectedSha.length != 64) {
      await req.drain<void>().catchError((_) {});
      return await _json(res, 400, {'error': 'Faltan datos del archivo (tamaño o huella)'});
    }
    final existing = ledger.findBySha(expectedSha);
    if (existing != null && existing.path != null && await File(existing.path!).exists()) {
      await req.drain<void>().catchError((_) {});
      return await _json(res, 200, {'ok': true, 'duplicate': true, 'path': existing.path, 'sha256': expectedSha});
    }

    final dest = host.destination;
    final tmpDir = Directory('${dest.root}${Platform.pathSeparator}${Ledger.folderName}${Platform.pathSeparator}tmp');
    await tmpDir.create(recursive: true);
    final tmp = File('${tmpDir.path}${Platform.pathSeparator}up_${DateTime.now().microsecondsSinceEpoch}_${_activeUploads++}.part');
    final sink = tmp.openWrite();
    var received = 0;
    try {
      await for (final chunk in req.timeout(const Duration(seconds: 60))) {
        received += chunk.length;
        if (received > size) throw const FormatException('Se recibieron más bytes de los anunciados');
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      if (received != size) throw FormatException('Transferencia incompleta ($received de $size bytes)');
      final v = await MediaVerifier.verifyFile(tmp, expectedSize: size, expectedSha256: expectedSha);
      if (!v.ok) throw FormatException(v.error ?? 'Verificación fallida');
      final target = await dest.uniqueTarget(DestinationLayout.sanitizeFileName(rawName), taken);
      try {
        await tmp.rename(target.path);
      } on FileSystemException {
        await tmp.copy(target.path);
        await tmp.delete();
      }
      if (taken != null) {
        try {
          await target.setLastModified(taken);
        } catch (_) {}
      }
      final v2 = await MediaVerifier.verifyFile(target, expectedSize: size, expectedSha256: expectedSha);
      if (!v2.ok) throw FormatException('Verificación final fallida: ${v2.error}');
      await ledger.record(LedgerRecord(
        id: 'local:$expectedSha',
        status: ItemStatus.deleted,
        time: DateTime.now(),
        name: rawName,
        path: target.path,
        sha256: expectedSha,
        size: size,
      ));
      host.library?.invalidate();
      host.onLocalFileReceived(rawName, size);
      return await _json(res, 200, {'ok': true, 'path': target.path, 'sha256': expectedSha});
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return await _json(res, 422, {'ok': false, 'error': '$e'});
    } finally {
      _activeUploads--;
    }
  }
}

class SyncException implements Exception {
  final String message;
  final int? statusCode;
  const SyncException(this.message, [this.statusCode]);
  @override
  String toString() => message;
}

/// Cliente que usa el celular para hablar con la laptop.
class SyncClient {
  PairingInfo pairing;
  String? _workingHost;
  final Duration timeout;
  final HttpClient _http = HttpClient();

  SyncClient(this.pairing, {this.timeout = const Duration(seconds: 6)}) {
    _http.connectionTimeout = timeout;
  }

  String? get currentHost => _workingHost;

  void close() => _http.close(force: true);

  Uri _uri(String host, String path, [Map<String, String>? q]) => Uri(scheme: 'http', host: host, port: pairing.port, path: path, queryParameters: q);

  Future<String> _resolveHost() async {
    if (_workingHost != null) return _workingHost!;
    final hosts = [...pairing.hosts];
    // Probar todas las IPs del QR en paralelo y quedarse con la primera que responda.
    final completer = Completer<String>();
    var failures = 0;
    for (final h in hosts) {
      () async {
        try {
          final req = await _http.getUrl(_uri(h, '/api/info')).timeout(timeout);
          final res = await req.close().timeout(timeout);
          final body = await utf8.decoder.bind(res).join().timeout(timeout);
          final j = jsonDecode(body);
          if (res.statusCode == 200 && j is Map && j['app'] == PairingInfo.appId) {
            if (!completer.isCompleted) completer.complete(h);
            return;
          }
        } catch (_) {}
        failures++;
        if (failures == hosts.length && !completer.isCompleted) {
          completer.completeError(const SyncException('No se encuentra la laptop en la red Wi-Fi'));
        }
      }();
    }
    try {
      _workingHost = await completer.future;
    } on SyncException {
      final found = await discover(pairing.token, timeout: const Duration(seconds: 3));
      if (found == null) rethrow;
      pairing = PairingInfo(pcName: pairing.pcName, hosts: [found.$1, ...pairing.hosts.where((h) => h != found.$1)], port: found.$2, token: pairing.token);
      _workingHost = found.$1;
    }
    return _workingHost!;
  }

  void forgetHost() => _workingHost = null;

  Future<Map<String, Object?>> _call(String method, String path, {Object? body, Map<String, String>? query, Duration? overrideTimeout}) async {
    final t = overrideTimeout ?? timeout;
    final host = await _resolveHost();
    try {
      final req = await _http.openUrl(method, _uri(host, path, query)).timeout(t);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${pairing.token}');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close().timeout(t);
      final text = await utf8.decoder.bind(res).join().timeout(t);
      final j = text.isEmpty ? <String, Object?>{} : jsonDecode(text);
      final map = j is Map ? j.cast<String, Object?>() : <String, Object?>{};
      if (res.statusCode >= 400) {
        throw SyncException(map['error'] as String? ?? 'Error ${res.statusCode}', res.statusCode);
      }
      return map;
    } on SyncException {
      rethrow;
    } catch (e) {
      _workingHost = null;
      throw SyncException('Se perdió la conexión con la laptop ($e)');
    }
  }

  Future<Map<String, Object?>> pair(DeviceInfo device) => _call('POST', '/api/pair', body: device.toJson());
  Future<Map<String, Object?>> status() => _call('GET', '/api/status');
  Future<void> startCloud() => _call('POST', '/api/cloud/start');
  Future<void> pauseCloud() => _call('POST', '/api/cloud/pause');

  /// Lista las fotos guardadas en la laptop (más recientes primero).
  Future<Map<String, Object?>> library({int offset = 0, int limit = 500, String? rev}) =>
      _call('GET', '/api/library', query: {'offset': '$offset', 'limit': '$limit', if (rev != null && rev.isNotEmpty) 'rev': rev}, overrideTimeout: const Duration(seconds: 60));

  /// URL base actual (para miniaturas/archivos) y cabeceras de autorización.
  Future<Uri> fileUri(String path, Map<String, String> query) async {
    final host = await _resolveHost();
    return _uri(host, path, query);
  }

  Map<String, String> get authHeaders => {HttpHeaders.authorizationHeader: 'Bearer ${pairing.token}'};

  /// "Mis fotos de Google" (a través de la laptop).
  Future<Map<String, Object?>> cloudList({String? cursor}) =>
      _call('GET', '/api/cloud/list', query: {if (cursor != null) 'cursor': cursor}, overrideTimeout: const Duration(seconds: 60));

  Future<void> cleanupScan() => _call('POST', '/api/cleanup/scan');
  Future<void> cleanupClean({String? mode}) => _call('POST', '/api/cleanup/clean', query: {if (mode != null) 'mode': mode});

  Future<void> migrateSelected(List<String> ids) => _call('POST', '/api/cloud/migrate', body: {'ids': ids}, overrideTimeout: const Duration(seconds: 30));

  Future<bool> has(String sha256) async {
    final r = await _call('GET', '/api/has', query: {'sha256': sha256});
    return r['exists'] == true;
  }

  /// Sube un archivo y devuelve la respuesta del servidor solo si la laptop
  /// confirmó que lo guardó y verificó (misma huella SHA-256).
  Future<Map<String, Object?>> upload(File file, {required String name, required String sha256, DateTime? taken, void Function(int sent, int total)? onProgress}) async {
    final host = await _resolveHost();
    final size = await file.length();
    try {
      final req = await _http.openUrl('PUT', _uri(host, '/api/upload')).timeout(timeout);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${pairing.token}');
      req.headers.set('x-gi-name', Uri.encodeComponent(name));
      req.headers.set('x-gi-size', '$size');
      req.headers.set('x-gi-sha256', sha256);
      if (taken != null) req.headers.set('x-gi-taken', '${taken.millisecondsSinceEpoch}');
      req.contentLength = size;
      var sent = 0;
      await req.addStream(file.openRead().map((chunk) {
        sent += chunk.length;
        onProgress?.call(sent, size);
        return chunk;
      }));
      final res = await req.close().timeout(const Duration(minutes: 5));
      final text = await utf8.decoder.bind(res).join();
      final j = jsonDecode(text);
      final map = j is Map ? j.cast<String, Object?>() : <String, Object?>{};
      if (res.statusCode != 200 || map['ok'] != true || map['sha256'] != sha256) {
        throw SyncException(map['error'] as String? ?? 'La laptop no confirmó el archivo', res.statusCode);
      }
      return map;
    } on SyncException {
      rethrow;
    } catch (e) {
      _workingHost = null;
      throw SyncException('Falló el envío de $name ($e)');
    }
  }

  static Future<String> sha256OfFile(File file) async => (await sha256.bind(file.openRead()).first).toString();

  /// Busca la laptop por difusión UDP en la red local (si cambió su IP).
  static Future<(String, int)?> discover(String token, {Duration timeout = const Duration(seconds: 3)}) async {
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sock.broadcastEnabled = true;
      final completer = Completer<(String, int)?>();
      sock.listen((e) {
        if (e != RawSocketEvent.read) return;
        final dg = sock!.receive();
        if (dg == null) return;
        final msg = utf8.decode(dg.data, allowMalformed: true);
        if (msg.startsWith('GI!')) {
          final port = int.tryParse(msg.substring(3));
          if (port != null && !completer.isCompleted) completer.complete((dg.address.address, port));
        }
      });
      final payload = utf8.encode('GI?${SyncServer.tokenTag(token)}');
      for (var i = 0; i < 3 && !completer.isCompleted; i++) {
        sock.send(payload, InternetAddress('255.255.255.255'), kDiscoveryPort);
        await Future.any([completer.future, Future.delayed(const Duration(milliseconds: 700))]);
      }
      return await completer.future.timeout(timeout, onTimeout: () => null);
    } catch (_) {
      return null;
    } finally {
      sock?.close();
    }
  }
}
