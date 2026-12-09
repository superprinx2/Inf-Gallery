import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:gi_core/gi_core.dart';

/// Permiso que pide la app: solo leer las fotos que TÚ elijas en el selector de Google.
const String kPhotosPickerScope = 'https://www.googleapis.com/auth/photospicker.mediaitems.readonly';

class PickerException implements Exception {
  final String message;

  /// true si falta registrar la app en Google Cloud (ver guía).
  final bool needsSetup;
  const PickerException(this.message, {this.needsSetup = false});
  @override
  String toString() => message;
}

/// Inicio de sesión con la cuenta de Google del celular (selector oficial de Android).
class GoogleAccountAuth {
  static const _ch = MethodChannel('galeria_infinite/google_auth');

  static Future<bool> hasPlayServices() async => (await _ch.invokeMethod<bool>('hasPlayServices').catchError((_) => false)) ?? false;

  /// Muestra el selector de cuentas de Gmail del celular y devuelve un token de acceso.
  static Future<String> authorize() async {
    try {
      final r = await _ch.invokeMapMethod<String, Object?>('authorize', {
        'scopes': [kPhotosPickerScope]
      });
      final token = r?['token'] as String?;
      if (token == null || token.isEmpty) throw const PickerException('Google no entregó el permiso. Inténtalo de nuevo.');
      return token;
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') throw const PickerException('Cancelaste el inicio de sesión.');
      final status = e.details is int ? e.details as int : null;
      // 10 = DEVELOPER_ERROR: la app aún no está registrada en Google Cloud con su huella.
      if (status == 10 || '${e.message}'.contains('10:')) {
        throw const PickerException('Falta registrar Inf Gallery en Google Cloud (una sola vez). Abre la guía.', needsSetup: true);
      }
      throw PickerException('No se pudo iniciar sesión con Google: ${e.message}');
    } on MissingPluginException {
      throw const PickerException('Este celular no tiene los servicios de Google necesarios.');
    }
  }
}

/// Un elemento elegido en el Selector de Google Fotos.
class PickedItem {
  final String id;
  final String baseUrl;
  final String mimeType;
  final String filename;
  final DateTime? created;
  final bool isVideo;
  const PickedItem({required this.id, required this.baseUrl, required this.mimeType, required this.filename, this.created, required this.isVideo});

  static PickedItem? fromJson(Object? j) {
    if (j is! Map) return null;
    final file = j['mediaFile'];
    if (file is! Map) return null;
    final base = file['baseUrl'], id = j['id'];
    if (base is! String || id is! String) return null;
    final mime = (file['mimeType'] as String?) ?? 'image/jpeg';
    final type = j['type'] as String?;
    return PickedItem(
      id: id,
      baseUrl: base,
      mimeType: mime,
      filename: (file['filename'] as String?) ?? '$id${mime.startsWith('video') ? '.mp4' : '.jpg'}',
      created: DateTime.tryParse((j['createTime'] as String?) ?? ''),
      isVideo: type == 'VIDEO' || mime.startsWith('video'),
    );
  }
}

/// Sesión del Selector de Google Fotos (API oficial "Photos Picker").
class PickerSession {
  final String id;
  final String pickerUri;
  final bool itemsSet;
  final Duration pollInterval;
  const PickerSession(this.id, this.pickerUri, this.itemsSet, this.pollInterval);

  static Duration _dur(Object? s, Duration def) {
    if (s is! String) return def;
    final m = RegExp(r'^([\d.]+)s$').firstMatch(s);
    if (m == null) return def;
    return Duration(milliseconds: (double.parse(m.group(1)!) * 1000).round());
  }

  static PickerSession fromJson(Map<String, Object?> j) => PickerSession(
        j['id'] as String,
        (j['pickerUri'] as String?) ?? '',
        j['mediaItemsSet'] == true,
        _dur((j['pollingConfig'] as Map?)?['pollInterval'], const Duration(seconds: 5)),
      );
}

/// Cliente REST de la API del Selector de Google Fotos.
class GooglePhotosPickerApi {
  final String token;
  final Uri base;
  HttpClient _http = _newClient();
  static HttpClient _newClient() => HttpClient()..connectionTimeout = const Duration(seconds: 15);

  /// Pausa entre reintentos cuando se corta la conexión.
  static Duration retryDelay = const Duration(seconds: 2);

  /// Corte de red (no un "no" de Google): pasa al volver del selector de Google,
  /// porque Android corta las conexiones de la app mientras está en segundo plano.
  static bool isNetworkError(Object e) => e is SocketException || e is HttpException || e is TimeoutException || e is HandshakeException || e is TlsException;

  GooglePhotosPickerApi(this.token, {Uri? base}) : base = base ?? Uri.parse('https://photospicker.googleapis.com/');

  void close() => _http.close(force: true);

  Future<Map<String, Object?>> _req(String method, String path, {Map<String, String>? query, Object? body}) async {
    for (var attempt = 1;; attempt++) {
      try {
        return await _reqOnce(method, path, query: query, body: body);
      } catch (e) {
        if (!isNetworkError(e) || attempt >= 4) {
          if (isNetworkError(e)) throw const PickerException('Sin conexión con Google. Revisa tu internet y vuelve a intentar.');
          rethrow;
        }
        // Conexión vieja cortada: se descarta y se abre una nueva.
        _http.close(force: true);
        _http = _newClient();
        await Future<void>.delayed(retryDelay * attempt);
      }
    }
  }

  Future<Map<String, Object?>> _reqOnce(String method, String path, {Map<String, String>? query, Object? body}) async {
    final uri = base.resolve(path).replace(queryParameters: query);
    final req = await _http.openUrl(method, uri).timeout(const Duration(seconds: 20));
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final res = await req.close().timeout(const Duration(seconds: 30));
    final text = await utf8.decoder.bind(res).join();
    if (res.statusCode == 401) throw const PickerException('Tu sesión de Google expiró. Vuelve a elegir tu cuenta.');
    if (res.statusCode == 403) {
      throw PickerException(
          text.contains('SERVICE_DISABLED') || text.contains('has not been used')
              ? 'Falta activar la "Photos Picker API" en tu proyecto de Google Cloud. Abre la guía.'
              : 'Google no dio permiso (403). Revisa que tu Gmail esté como usuario de prueba. Abre la guía.',
          needsSetup: true);
    }
    if (res.statusCode >= 400) throw PickerException('Google respondió ${res.statusCode}');
    if (text.isEmpty) return {};
    final j = jsonDecode(text);
    return j is Map ? j.cast<String, Object?>() : {};
  }

  Future<PickerSession> createSession() async => PickerSession.fromJson(await _req('POST', 'v1/sessions', body: {}));

  Future<PickerSession> getSession(String id) async => PickerSession.fromJson(await _req('GET', 'v1/sessions/$id'));

  Future<void> deleteSession(String id) async {
    try {
      await _reqOnce('DELETE', 'v1/sessions/$id'); // al salir: sin reintentos
    } catch (_) {}
  }

  /// Todos los elementos que el usuario eligió en la sesión.
  Future<List<PickedItem>> listItems(String sessionId) async {
    final out = <PickedItem>[];
    String? page;
    do {
      final j = await _req('GET', 'v1/mediaItems', query: {'sessionId': sessionId, 'pageSize': '100', if (page != null) 'pageToken': page});
      for (final it in (j['mediaItems'] as List? ?? const [])) {
        final p = PickedItem.fromJson(it);
        if (p != null) out.add(p);
      }
      page = j['nextPageToken'] as String?;
    } while (page != null && page.isNotEmpty);
    return out;
  }

  /// Descarga una versión reducida (miniatura o copia para ver), p. ej. `w400-h400-c`.
  Future<File> downloadSized(PickedItem item, File target, String size) async {
    final req = await _http.getUrl(Uri.parse('${item.baseUrl}=$size')).timeout(const Duration(seconds: 20));
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    final res = await req.close().timeout(const Duration(seconds: 60));
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw PickerException('No se pudo descargar ${item.filename} (${res.statusCode})');
    }
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.part');
    final sink = tmp.openWrite();
    try {
      await sink.addStream(res.timeout(const Duration(seconds: 60)));
    } finally {
      await sink.close();
    }
    await tmp.rename(target.path);
    return target;
  }

  /// Descarga el ORIGINAL (=d para fotos, =dv para videos).
  Future<File> download(PickedItem item, File target, {void Function(int got, int total)? onProgress}) async {
    final uri = Uri.parse('${item.baseUrl}=${item.isVideo ? 'dv' : 'd'}');
    final req = await _http.getUrl(uri).timeout(const Duration(seconds: 20));
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    final res = await req.close().timeout(const Duration(seconds: 60));
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw PickerException('No se pudo descargar ${item.filename} (${res.statusCode})');
    }
    await target.parent.create(recursive: true);
    final sink = target.openWrite();
    var got = 0;
    final total = res.contentLength;
    try {
      await for (final chunk in res.timeout(const Duration(seconds: 60))) {
        sink.add(chunk);
        got += chunk.length;
        onProgress?.call(got, total);
      }
    } finally {
      await sink.close();
    }
    if (total > 0 && got != total) throw PickerException('Descarga incompleta de ${item.filename}');
    final v = await MediaVerifier.verifyFile(target);
    if (!v.ok) throw PickerException('${item.filename}: ${v.error}');
    return target;
  }
}
