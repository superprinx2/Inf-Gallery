import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:gi_core/gi_core.dart';

import 'cdp.dart';
import 'chrome_launcher.dart';

/// Fuente "Google Drive": todas las imágenes y videos TUYOS de tu Drive (no los
/// que otros compartieron contigo ni la papelera), con la misma ventana de Chrome
/// en la que iniciaste sesión para Google Fotos.
///
/// Solo copia: nunca borra nada de Drive.
class GoogleDriveSource implements CloudSource {
  final int port;
  final CdpBrowser _browser;
  CdpConnection? _page;
  String? _userAgent;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 30);

  /// Huella MD5 que Drive informa de cada archivo (para verificar la descarga).
  final Map<String, String> _md5 = {};

  GoogleDriveSource({this.port = ChromeLauncher.debugPort}) : _browser = CdpBrowser(port) {
    _http.autoUncompress = false;
  }

  static const driveUrl = 'https://drive.google.com/drive/my-drive';

  Future<void> dispose() async {
    await _page?.close();
    _browser.close();
    _http.close(force: true);
  }

  Future<CdpConnection> _ensurePage() async {
    final existing = _page;
    if (existing != null && !existing.isClosed) return existing;
    if (!await _browser.isAlive()) throw const CloudAuthException('Abre Google con el botón "Conectar Google Fotos"');
    _userAgent ??= await _browser.userAgent();
    bool isDrive(CdpTarget t) => t.type == 'page' && t.url.startsWith('https://drive.google.com');
    var targets = (await _browser.targets()).where(isDrive).toList();
    if (targets.isEmpty) {
      await _browser.newTab(driveUrl);
      for (var i = 0; i < 20 && targets.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        targets = (await _browser.targets()).where(isDrive).toList();
      }
    }
    if (targets.isEmpty || targets.first.wsUrl == null) {
      throw const CloudAuthException('No se pudo abrir Google Drive en la ventana de Chrome. Revisa que tu sesión de Google siga iniciada.');
    }
    final conn = await CdpConnection.connect(targets.first.wsUrl!);
    _page = conn;
    // Esperar a que la página de Drive cargue (y tenga la sesión).
    for (var i = 0; i < 40; i++) {
      try {
        final ok = await conn.evaluate("document.readyState === 'complete' && /SAPISID=/.test(document.cookie)", timeout: const Duration(seconds: 5));
        if (ok == true) break;
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return conn;
  }

  /// Lista una página de Drive desde la propia página de drive.google.com, con la
  /// sesión del usuario (cabecera SAPISIDHASH, como hace la web de Drive). Prueba
  /// la API interna (v2internal) y la pública (v3) con las claves que la página trae,
  /// y recuerda la combinación que funcionó.
  static const _listJs = r'''async (pageToken, learned) => {
  const ck = (n) => { const m = document.cookie.match(new RegExp('(?:^|; )' + n + '=([^;]+)')); return m ? m[1] : null; };
  const origin = location.origin;
  const sha1 = async (s) => [...new Uint8Array(await crypto.subtle.digest('SHA-1', new TextEncoder().encode(s)))].map(b => b.toString(16).padStart(2, '0')).join('');
  const auth = async () => {
    const ts = Math.floor(Date.now() / 1000);
    const parts = [];
    for (const [cookie, label] of [['SAPISID', 'SAPISIDHASH'], ['__Secure-1PAPISID', 'SAPISID1PHASH'], ['__Secure-3PAPISID', 'SAPISID3PHASH']]) {
      const v = ck(cookie);
      if (v) parts.push(label + ' ' + ts + '_' + await sha1(ts + ' ' + v + ' ' + origin));
    }
    return parts.join(' ');
  };
  const authHeader = await auth();
  if (!authHeader) return JSON.stringify({ok: false, auth: false, error: 'sin sesión de Google en Drive'});
  const keys = [];
  if (learned && learned.key) keys.push(learned.key);
  if (window.__giDriveCfg && !keys.includes(window.__giDriveCfg.key)) keys.push(window.__giDriveCfg.key);
  const html = document.documentElement.innerHTML;
  for (const m of html.matchAll(/AIza[0-9A-Za-z_\-]{35}/g)) if (!keys.includes(m[0])) keys.push(m[0]);
  // La clave que usa la propia web de Drive va primero.
  for (const k of ['AIzaSyC1qbk75NzWBvSaDh6KnsjjA9pIrP4lYIE', 'AIzaSyD_InbmSFufIEps5UAt2NmB_3LvBH3Sz_8']) if (!keys.includes(k)) keys.push(k);
  keys.push('');
  const q = "trashed = false and 'me' in owners and (mimeType contains 'image/' or mimeType contains 'video/')";
  const apis = [
    {name: 'v2internal', url: 'https://clients6.google.com/drive/v2internal/files', params: {q, maxResults: '1000', spaces: 'drive', corpora: 'default', fields: 'nextPageToken,items(id,title,mimeType,fileSize,md5Checksum,createdDate,modifiedDate,imageMediaMetadata(date))'}, list: 'items'},
    {name: 'v3', url: 'https://clients6.google.com/drive/v3/files', params: {q, pageSize: '1000', spaces: 'drive', corpora: 'user', fields: 'nextPageToken,files(id,name,mimeType,size,md5Checksum,createdTime,modifiedTime,imageMediaMetadata(time))'}, list: 'files'},
    {name: 'v3g', url: 'https://www.googleapis.com/drive/v3/files', params: {q, pageSize: '1000', spaces: 'drive', corpora: 'user', fields: 'nextPageToken,files(id,name,mimeType,size,md5Checksum,createdTime,modifiedTime,imageMediaMetadata(time))'}, list: 'files'},
  ];
  const order = window.__giDriveCfg ? apis.filter(a => a.name === window.__giDriveCfg.api).concat(apis.filter(a => a.name !== window.__giDriveCfg.api)) : apis;
  const errs = [];
  for (const api of order) {
    for (const key of keys.slice(0, 7)) {
      const u = new URL(api.url);
      for (const [k, v] of Object.entries(api.params)) u.searchParams.set(k, v);
      if (key) u.searchParams.set('key', key);
      if (pageToken) u.searchParams.set('pageToken', pageToken);
      try {
        // Con la clave de la web de Drive se copian sus mismas cabeceras; si no,
        // se prueba con y sin X-Origin (Google lo rechaza a veces: "XD3").
        const fromWeb = learned && learned.key === key && learned.headers;
        const variants = fromWeb ? [Object.assign({}, learned.headers)] : [{'X-Goog-AuthUser': '0', 'X-Origin': origin}, {'X-Goog-AuthUser': '0'}];
        let r = null, usedH = null;
        for (const h of variants) {
          h['Authorization'] = authHeader;
          usedH = h;
          r = await fetch(u.toString(), {credentials: 'include', headers: h});
          if (r.ok || r.status !== 400) break;
        }
        if (!r.ok) {
          let body = '';
          try { body = (await r.text()).replace(/\s+/g, ' ').slice(0, 160); } catch (_) {}
          errs.push(api.name + (key ? ' k..' + key.slice(-4) : ' sin clave') + (learned && learned.key === key ? ' (de la web)' : '') + ' HTTP ' + r.status + ' ' + body.replace(/^.*?"message": ?"([^"]*)".*$/, '$1'));
          continue;
        }
        const j = await r.json();
        const keepH = Object.assign({}, usedH); delete keepH['Authorization'];
        window.__giDriveCfg = {api: api.name, key, url: api.url, headers: keepH};
        const raw = j[api.list] || [];
        const files = raw.map(f => api.name !== 'v2internal'
          ? {id: f.id, name: f.name, mime: f.mimeType, size: f.size, md5: f.md5Checksum, taken: (f.imageMediaMetadata || {}).time || null, created: f.createdTime || f.modifiedTime || null}
          : {id: f.id, name: f.title, mime: f.mimeType, size: f.fileSize, md5: f.md5Checksum, taken: (f.imageMediaMetadata || {}).date || null, created: f.createdDate || f.modifiedDate || null});
        return JSON.stringify({ok: true, api: api.name, files, next: j.nextPageToken || null});
      } catch (e) { errs.push(api.name + ' ' + e); }
    }
  }
  const seen = {};
  const summary = errs.filter(e => { const a = e.split(' HTTP')[0]; if (seen[a]) return false; seen[a] = 1; return true; }).map(e => e.slice(0, 150)).slice(0, 6);
  return JSON.stringify({ok: false, error: summary.join(' | ') + ' (' + errs.length + ' intentos)'});
}''';

  /// Fecha "2019:05:01 12:30:00" (EXIF) o ISO de Drive.
  static DateTime? parseDate(Object? v) {
    if (v is! String || v.isEmpty) return null;
    final exif = RegExp(r'^(\d{4}):(\d{2}):(\d{2})[ T](\d{2}):(\d{2}):(\d{2})').firstMatch(v);
    if (exif != null) {
      final n = [for (var i = 1; i <= 6; i++) int.parse(exif.group(i)!)];
      if (n[0] < 1900) return null;
      return DateTime(n[0], n[1], n[2], n[3], n[4], n[5]);
    }
    return DateTime.tryParse(v)?.toLocal();
  }

  /// Convierte un archivo de la lista de Drive (ya normalizado por [_listJs]).
  static CloudItem? parseFile(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], name = raw['name'];
    if (id is! String || name is! String || id.isEmpty) return null;
    final mime = raw['mime'] as String? ?? '';
    if (!mime.startsWith('image/') && !mime.startsWith('video/')) return null;
    final size = int.tryParse('${raw['size'] ?? ''}');
    return CloudItem(
      id: id,
      fileName: name,
      size: size != null && size > 0 ? size : null,
      taken: parseDate(raw['taken']) ?? parseDate(raw['created']),
    );
  }

  /// Clave y cabeceras que usa la propia web de Drive (vistas al cargarla).
  Map<String, Object?>? _learned;
  bool _triedLearn = false;

  /// Extrae de una petición de la web de Drive lo necesario para imitarla.
  static Map<String, Object?>? learnFromRequest(String url, Map headers) {
    final u = Uri.tryParse(url);
    if (u == null || !u.host.endsWith('googleapis.com') && u.host != 'clients6.google.com') return null;
    if (!u.path.contains('/drive/')) return null;
    final key = u.queryParameters['key'];
    if (key == null || key.isEmpty) return null;
    final keep = <String, String>{};
    headers.forEach((k, v) {
      final n = '$k'.toLowerCase();
      if (n.startsWith('x-goog-') || n == 'x-origin' || n == 'x-referer' || n == 'x-javascript-user-agent') keep['$k'] = '$v';
    });
    return {'key': key, 'host': u.host, 'headers': keep};
  }

  /// Recarga la pestaña de Drive mirando sus peticiones a la API de Drive.
  Future<void> _learn(CdpConnection page) async {
    _triedLearn = true;
    final found = Completer<Map<String, Object?>>();
    final sub = page.events.listen((e) {
      if (e['method'] != 'Network.requestWillBeSent' || found.isCompleted) return;
      final req = (e['params'] as Map?)?['request'] as Map?;
      if (req == null) return;
      final l = learnFromRequest('${req['url']}', (req['headers'] as Map?) ?? const {});
      if (l != null) found.complete(l);
    });
    try {
      await page.send('Network.enable');
      await page.send('Page.reload', {});
      _learned = await found.future.timeout(learnTimeout);
    } catch (_) {
      // Sin aprender: se prueban las claves conocidas.
    } finally {
      await sub.cancel();
      // Esperar a que la página termine de cargar antes de usarla.
      for (var i = 0; i < 40; i++) {
        try {
          final ok = await page.evaluate("document.readyState === 'complete' && /SAPISID=/.test(document.cookie)", timeout: const Duration(seconds: 5));
          if (ok == true) break;
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
  }

  static Duration learnTimeout = const Duration(seconds: 25);

  @override
  Future<CloudPage> listPage(String? cursor) async {
    final page = await _ensurePage();
    if (!_triedLearn && cursor == null) await _learn(page);
    Object? r;
    try {
      r = await page.evaluate('($_listJs)(${jsonEncode(cursor)}, ${jsonEncode(_learned)})');
    } on CdpException catch (e) {
      _page = null;
      throw CloudAuthException('Se perdió la conexión con Chrome: $e');
    }
    if (r is! String) throw StateError('Respuesta inesperada de Google Drive');
    final j = jsonDecode(r) as Map;
    if (j['auth'] == false) throw const CloudAuthException('Inicia sesión con Google en la ventana de Chrome para ver tu Drive');
    if (j['ok'] != true) throw StateError('Google Drive no respondió (${j['error']})');
    final items = <CloudItem>[];
    for (final f in (j['files'] as List? ?? const [])) {
      final it = parseFile(f);
      if (it == null) continue;
      final md5v = (f as Map)['md5'];
      if (md5v is String && md5v.length == 32) _md5[it.id] = md5v.toLowerCase();
      items.add(it);
    }
    final next = j['next'];
    return CloudPage(items, next is String && next.isNotEmpty && next != cursor ? next : null);
  }

  /// Ya viene con nombre, tamaño y fecha.
  @override
  Future<List<CloudItem>> resolve(List<CloudItem> items) async => items;

  Future<String> _cookieHeaderFor(String url) async {
    final page = await _ensurePage();
    final r = await page.send('Network.getCookies', {
      'urls': [url]
    });
    final cookies = (r['cookies'] as List?) ?? const [];
    return cookies.whereType<Map>().map((c) => '${c['name']}=${c['value']}').join('; ');
  }

  /// Enlaces de descarga del original (el segundo es el de siempre de Drive).
  static List<Uri> downloadUris(String id) => [
        Uri.parse('https://drive.usercontent.google.com/download?id=${Uri.encodeQueryComponent(id)}&export=download&authuser=0&confirm=t'),
        Uri.parse('https://drive.google.com/uc?id=${Uri.encodeQueryComponent(id)}&export=download&confirm=t'),
      ];

  @override
  Future<void> download(CloudItem item, File target, {void Function(int received, int? total)? onProgress, CancelToken? cancel}) async {
    Object? lastError;
    for (final start in downloadUris(item.id)) {
      try {
        await _downloadFrom(start, item, target, onProgress: onProgress, cancel: cancel);
        final want = _md5[item.id];
        if (want != null) {
          final got = (await md5.bind(target.openRead()).first).toString();
          if (got != want) throw StateError('La copia de Drive no coincide con el original (MD5)');
        }
        return;
      } on CancelledException {
        rethrow;
      } on CloudAuthException catch (e) {
        lastError = e;
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError is CloudAuthException) throw lastError;
    throw StateError('No se pudo bajar ${item.fileName ?? item.id} de Drive: $lastError');
  }

  Future<void> _downloadFrom(Uri uri, CloudItem item, File target, {void Function(int, int?)? onProgress, CancelToken? cancel}) async {
    HttpClientResponse? res;
    for (var hop = 0; hop < 8; hop++) {
      final req = await _http.getUrl(uri);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.userAgentHeader, _userAgent ?? 'Mozilla/5.0');
      final cookie = await _cookieHeaderFor(uri.toString());
      if (cookie.isNotEmpty) req.headers.set(HttpHeaders.cookieHeader, cookie);
      final r = await req.close();
      if (r.isRedirect || (r.statusCode >= 300 && r.statusCode < 400)) {
        final loc = r.headers.value(HttpHeaders.locationHeader);
        await r.drain<void>();
        if (loc == null) throw StateError('Redirección sin destino');
        uri = uri.resolve(loc);
        if (uri.host == 'accounts.google.com') throw const CloudAuthException('Google Drive pidió iniciar sesión de nuevo');
        continue;
      }
      res = r;
      break;
    }
    if (res == null) throw StateError('Demasiadas redirecciones');
    if (res.statusCode == 401 || res.statusCode == 403) {
      await res.drain<void>();
      throw StateError('Drive rechazó la descarga (HTTP ${res.statusCode})');
    }
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw StateError('Descarga fallida (HTTP ${res.statusCode})');
    }
    if ((res.headers.contentType?.mimeType ?? '').startsWith('text/html')) {
      await res.drain<void>();
      throw StateError('Drive respondió una página en vez del archivo');
    }
    final total = res.contentLength > 0 ? res.contentLength : item.size;
    final sink = target.openWrite();
    var received = 0;
    try {
      await for (final chunk in res.timeout(const Duration(seconds: 60))) {
        if (cancel?.isCancelled ?? false) throw const CancelledException();
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (res.contentLength > 0 && received != res.contentLength) {
      throw StateError('Descarga incompleta ($received de ${res.contentLength} bytes)');
    }
  }

  /// Drive solo se copia: nunca se borra nada de ahí.
  /// Manda a la papelera ("trash") o borra para siempre ("delete") archivos de
  /// Drive, con la misma clave y cabeceras con las que se leyó la lista.
  static const _mutateJs = r'''async (ids, op) => {
  const cfg = window.__giDriveCfg;
  if (!cfg) return JSON.stringify({ok: false, error: 'primero hay que leer la lista de Drive'});
  const ck = (n) => { const m = document.cookie.match(new RegExp('(?:^|; )' + n + '=([^;]+)')); return m ? m[1] : null; };
  const origin = location.origin;
  const sha1 = async (s) => [...new Uint8Array(await crypto.subtle.digest('SHA-1', new TextEncoder().encode(s)))].map(b => b.toString(16).padStart(2, '0')).join('');
  const auth = async () => {
    const ts = Math.floor(Date.now() / 1000);
    const parts = [];
    for (const [cookie, label] of [['SAPISID', 'SAPISIDHASH'], ['__Secure-1PAPISID', 'SAPISID1PHASH'], ['__Secure-3PAPISID', 'SAPISID3PHASH']]) {
      const v = ck(cookie);
      if (v) parts.push(label + ' ' + ts + '_' + await sha1(ts + ' ' + v + ' ' + origin));
    }
    return parts.join(' ');
  };
  const authHeader = await auth();
  if (!authHeader) return JSON.stringify({ok: false, auth: false, error: 'sin sesión de Google en Drive'});
  const v2 = cfg.api === 'v2internal';
  const done = [], failed = [];
  for (const id of ids) {
    const u = new URL(cfg.url + '/' + encodeURIComponent(id) + (op === 'trash' && v2 ? '/trash' : ''));
    if (cfg.key) u.searchParams.set('key', cfg.key);
    const h = Object.assign({}, cfg.headers || {}, {'Authorization': authHeader});
    let init = {credentials: 'include', headers: h};
    if (op === 'delete') init.method = 'DELETE';
    else if (v2) init.method = 'POST';
    else { init.method = 'PATCH'; h['Content-Type'] = 'application/json'; init.body = JSON.stringify({trashed: true}); }
    let ok = false, err = '';
    for (let attempt = 1; attempt <= 3 && !ok; attempt++) {
      try {
        const r = await fetch(u.toString(), init);
        // 404: ya no existe en Drive (cuenta como hecho).
        if (r.ok || r.status === 204 || r.status === 404) ok = true;
        else {
          let body = ''; try { body = (await r.text()).replace(/\s+/g, ' ').slice(0, 120); } catch (_) {}
          err = 'HTTP ' + r.status + ' ' + body;
          if (r.status !== 429 && r.status < 500) break;
          await new Promise(res => setTimeout(res, 1500 * attempt));
        }
      } catch (e) { err = String(e); await new Promise(res => setTimeout(res, 1500 * attempt)); }
    }
    (ok ? done : failed).push(ok ? id : {id, error: err});
  }
  return JSON.stringify({ok: true, done, failed});
}''';

  /// Resultado de mandar a la papelera o borrar en Drive.
  Future<({List<String> done, Map<String, String> failed})> mutate(List<String> ids, {required bool permanent}) async {
    final page = await _ensurePage();
    var ready = await page.evaluate('!!window.__giDriveCfg');
    if (ready != true) {
      await listPage(null); // aprende la clave y cabeceras que funcionan
    }
    Object? r;
    try {
      r = await page.evaluate('($_mutateJs)(${jsonEncode(ids)}, ${jsonEncode(permanent ? 'delete' : 'trash')})', timeout: Duration(seconds: 60 + ids.length * 15));
    } on CdpException catch (e) {
      _page = null;
      throw CloudAuthException('Se perdió la conexión con Chrome: $e');
    }
    if (r is! String) throw StateError('Respuesta inesperada de Google Drive');
    final j = jsonDecode(r) as Map;
    if (j['auth'] == false) throw const CloudAuthException('Inicia sesión con Google en la ventana de Chrome para ver tu Drive');
    if (j['ok'] != true) throw StateError('Google Drive no respondió (${j['error']})');
    return (
      done: [for (final d in (j['done'] as List? ?? const [])) '$d'],
      failed: {for (final f in (j['failed'] as List? ?? const [])) if (f is Map) '${f['id']}': '${f['error']}'},
    );
  }

  /// A la papelera de Drive (se recupera 30 días; sigue ocupando espacio).
  @override
  Future<void> trash(List<CloudItem> items) async {
    final r = await mutate(items.map((e) => e.id).toList(), permanent: false);
    if (r.failed.isNotEmpty) throw StateError('Drive no dejó mover ${r.failed.length} archivo(s): ${r.failed.values.first}');
  }

  /// Borrar para siempre de Drive (libera el espacio).
  @override
  Future<void> deletePermanently(List<CloudItem> items) async {
    final r = await mutate(items.map((e) => e.id).toList(), permanent: true);
    if (r.failed.isNotEmpty) throw StateError('Drive no dejó borrar ${r.failed.length} archivo(s): ${r.failed.values.first}');
  }

  @override
  bool get canDeletePermanently => true;
}
