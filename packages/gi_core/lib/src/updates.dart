import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Repositorio público de donde salen las actualizaciones.
const String kUpdateRepo = 'superprinx2/Inf-Gallery';

/// Versión "1.2.3" comparable.
class AppVersion implements Comparable<AppVersion> {
  final int major, minor, patch;
  const AppVersion(this.major, this.minor, this.patch);

  static AppVersion? tryParse(String? raw) {
    if (raw == null) return null;
    final m = RegExp(r'(\d+)\.(\d+)(?:\.(\d+))?').firstMatch(raw);
    if (m == null) return null;
    return AppVersion(int.parse(m.group(1)!), int.parse(m.group(2)!), int.tryParse(m.group(3) ?? '') ?? 0);
  }

  @override
  int compareTo(AppVersion o) => major != o.major ? major - o.major : (minor != o.minor ? minor - o.minor : patch - o.patch);
  bool operator >(AppVersion o) => compareTo(o) > 0;
  @override
  String toString() => '$major.$minor.$patch';
}

class ReleaseAsset {
  final String name;
  final String url;
  final int size;
  const ReleaseAsset(this.name, this.url, this.size);
}

class ReleaseInfo {
  final AppVersion version;
  final String tag;
  final String title;
  final String notes;
  final String pageUrl;
  final List<ReleaseAsset> assets;
  const ReleaseInfo({required this.version, required this.tag, required this.title, required this.notes, required this.pageUrl, required this.assets});

  static ReleaseInfo? fromGitHubJson(Object? j) {
    if (j is! Map) return null;
    if (j['draft'] == true || j['prerelease'] == true) return null;
    final tag = j['tag_name'];
    final v = AppVersion.tryParse(tag is String ? tag : null);
    if (v == null) return null;
    final assets = <ReleaseAsset>[];
    for (final a in (j['assets'] as List? ?? const [])) {
      if (a is Map && a['name'] is String && a['browser_download_url'] is String) {
        assets.add(ReleaseAsset(a['name'] as String, a['browser_download_url'] as String, (a['size'] as num?)?.toInt() ?? 0));
      }
    }
    return ReleaseInfo(
      version: v,
      tag: tag as String,
      title: (j['name'] as String?) ?? 'Inf Gallery $v',
      notes: (j['body'] as String?) ?? '',
      pageUrl: (j['html_url'] as String?) ?? 'https://github.com/$kUpdateRepo/releases',
      assets: assets,
    );
  }

  /// Elige el archivo adecuado: 'windows', 'android-arm64', 'android-armv7'.
  ReleaseAsset? assetFor(String target) {
    bool m(ReleaseAsset a) {
      final n = a.name.toLowerCase();
      return switch (target) {
        'windows' => n.endsWith('.exe') && n.contains('setup'),
        'android-arm64' => n.endsWith('.apk') && n.contains('arm64'),
        'android-armv7' => n.endsWith('.apk') && n.contains('armv7'),
        _ => false,
      };
    }

    return assets.where(m).firstOrNull;
  }

  ReleaseAsset? get checksums => assets.where((a) => a.name.toUpperCase().startsWith('SHA256SUMS')).firstOrNull;
}

class UpdateException implements Exception {
  final String message;
  const UpdateException(this.message);
  @override
  String toString() => message;
}

/// Consulta GitHub y descarga actualizaciones verificadas.
class UpdateChecker {
  final String repo;
  final Uri? apiOverride; // para pruebas
  /// Sitio web de GitHub (para pruebas se apunta a un servidor local).
  final Uri webBase;
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 15);

  UpdateChecker({this.repo = kUpdateRepo, this.apiOverride, Uri? webBase}) : webBase = webBase ?? Uri.parse('https://github.com');

  void close() => _http.close(force: true);

  Future<String> _getText(Uri uri) async {
    final req = await _http.getUrl(uri).timeout(const Duration(seconds: 20));
    req.headers.set(HttpHeaders.userAgentHeader, 'GaleriaInfinite-Updater');
    req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
    final res = await req.close().timeout(const Duration(seconds: 20));
    final body = await utf8.decoder.bind(res).join().timeout(const Duration(seconds: 30));
    if (res.statusCode == 404) throw const UpdateException('No hay versiones publicadas todavía');
    if (res.statusCode != 200) throw _HttpStatusException(res.statusCode);
    return body;
  }

  /// Última versión publicada (null si no hay o falla la red).
  ///
  /// Primero usa la API de GitHub. Si GitHub la limita (403/429: muchas redes
  /// móviles comparten la misma IP y agotan el cupo de 60 consultas por hora),
  /// lee la página pública de la versión, que no tiene ese límite.
  Future<ReleaseInfo?> latest() async {
    final uri = apiOverride ?? Uri.parse('https://api.github.com/repos/$repo/releases/latest');
    try {
      return ReleaseInfo.fromGitHubJson(jsonDecode(await _getText(uri)));
    } on _HttpStatusException catch (e) {
      try {
        return await _latestFromWeb();
      } catch (_) {
        throw UpdateException('GitHub no respondió (${e.code}). Intenta más tarde.');
      }
    } on UpdateException {
      rethrow;
    } catch (e) {
      try {
        return await _latestFromWeb();
      } catch (_) {
        throw UpdateException('Sin conexión para buscar actualizaciones ($e)');
      }
    }
  }

  /// Versión más reciente leída del sitio web (sin la API): la redirección de
  /// /releases/latest dice la etiqueta y SHA256SUMS.txt lista los archivos.
  Future<ReleaseInfo?> _latestFromWeb() async {
    final req = await _http.getUrl(webBase.resolve('/$repo/releases/latest')).timeout(const Duration(seconds: 20));
    req.followRedirects = false;
    req.headers.set(HttpHeaders.userAgentHeader, 'GaleriaInfinite-Updater');
    final res = await req.close().timeout(const Duration(seconds: 20));
    await res.drain<void>();
    final loc = res.headers.value(HttpHeaders.locationHeader);
    if (loc == null) throw const UpdateException('No hay versiones publicadas todavía');
    final tag = Uri.parse(loc).pathSegments.where((s) => s.isNotEmpty).lastOrNull;
    final version = AppVersion.tryParse(tag);
    if (tag == null || version == null || !loc.contains('/releases/tag/')) {
      throw const UpdateException('No hay versiones publicadas todavía');
    }
    String dl(String name) => webBase.resolve('/$repo/releases/download/$tag/${Uri.encodeComponent(name)}').toString();
    final sumsName = 'SHA256SUMS.txt';
    final sums = await _getText(Uri.parse(dl(sumsName)));
    final assets = <ReleaseAsset>[ReleaseAsset(sumsName, dl(sumsName), 0)];
    for (final line in const LineSplitter().convert(sums)) {
      final m = RegExp(r'^[0-9a-fA-F]{64}\s+\*?(.+)$').firstMatch(line.trim());
      if (m != null) assets.add(ReleaseAsset(m.group(1)!.trim(), dl(m.group(1)!.trim()), 0));
    }
    return ReleaseInfo(
      version: version,
      tag: tag,
      title: 'Inf Gallery $version',
      notes: '',
      pageUrl: webBase.resolve('/$repo/releases/tag/$tag').toString(),
      assets: assets,
    );
  }

  /// Hash esperado del archivo según SHA256SUMS.txt (null si no está publicado).
  Future<String?> expectedSha256(ReleaseInfo release, ReleaseAsset asset) async {
    final sums = release.checksums;
    if (sums == null) return null;
    final text = await _getText(Uri.parse(sums.url));
    for (final line in const LineSplitter().convert(text)) {
      final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line.trim());
      if (m != null && m.group(2)!.trim() == asset.name) return m.group(1)!.toLowerCase();
    }
    return null;
  }

  /// Descarga y verifica (tamaño y SHA-256). Si algo no coincide, borra el archivo.
  Future<File> download(ReleaseInfo release, ReleaseAsset asset, File target, {void Function(int received, int total)? onProgress}) async {
    final expected = await expectedSha256(release, asset);
    var uri = Uri.parse(asset.url);
    HttpClientResponse? res;
    for (var hop = 0; hop < 6; hop++) {
      final req = await _http.getUrl(uri).timeout(const Duration(seconds: 30));
      req.followRedirects = false;
      req.headers.set(HttpHeaders.userAgentHeader, 'GaleriaInfinite-Updater');
      final r = await req.close();
      if (r.isRedirect || (r.statusCode >= 300 && r.statusCode < 400)) {
        final loc = r.headers.value(HttpHeaders.locationHeader);
        await r.drain<void>();
        if (loc == null) break;
        uri = uri.resolve(loc);
        continue;
      }
      res = r;
      break;
    }
    if (res == null || res.statusCode != 200) {
      await res?.drain<void>();
      throw UpdateException('No se pudo descargar la actualización (${res?.statusCode})');
    }
    await target.parent.create(recursive: true);
    final part = File('${target.path}.part');
    final sink = part.openWrite();
    final digestSink = _DigestSink();
    final hasher = sha256.startChunkedConversion(digestSink);
    var received = 0;
    final total = res.contentLength > 0 ? res.contentLength : asset.size;
    try {
      await for (final chunk in res.timeout(const Duration(seconds: 60))) {
        sink.add(chunk);
        hasher.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
    } finally {
      await sink.close();
      hasher.close();
    }
    try {
      final want = asset.size > 0 ? asset.size : (res.contentLength > 0 ? res.contentLength : 0);
      if (want > 0 && received != want) throw UpdateException('Descarga incompleta ($received de $want bytes)');
      final got = digestSink.value.toString();
      if (expected != null && got != expected) throw const UpdateException('La huella del archivo no coincide: descarga dañada o alterada');
      if (await target.exists()) await target.delete();
      return await part.rename(target.path);
    } catch (_) {
      if (await part.exists()) await part.delete();
      rethrow;
    }
  }
}

class _HttpStatusException extends UpdateException {
  final int code;
  _HttpStatusException(this.code) : super('GitHub respondió $code');
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// Decide si mostrar el aviso de actualización.
///
/// * "Recordar mañana" guarda [snoozeUntil] (inicio del día siguiente).
/// * "Recordar al volver a abrir" solo lo oculta durante esta sesión.
class UpdatePolicy {
  static bool shouldNotify({
    required AppVersion current,
    required ReleaseInfo? latest,
    required bool dismissedThisSession,
    DateTime? snoozeUntil,
    DateTime? now,
  }) {
    if (latest == null || !(latest.version > current)) return false;
    if (dismissedThisSession) return false;
    final t = now ?? DateTime.now();
    if (snoozeUntil != null && t.isBefore(snoozeUntil)) return false;
    return true;
  }

  static DateTime tomorrow([DateTime? now]) {
    final t = now ?? DateTime.now();
    return DateTime(t.year, t.month, t.day).add(const Duration(days: 1));
  }
}
