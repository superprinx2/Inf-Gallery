import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:gi_core/gi_core.dart';

import 'cdp.dart';
import 'chrome_launcher.dart';

/// Plantilla aprendida del usuario para borrar definitivamente desde la papelera.
class LearnedAction {
  final String rpcId;
  final String template; // JSON con "__GI_KEYS__" donde van las claves

  const LearnedAction(this.rpcId, this.template);

  Map<String, String> toJson() => {'rpc': rpcId, 'tpl': template};

  static LearnedAction? fromJson(Object? j) {
    if (j is! Map) return null;
    final rpc = j['rpc'], tpl = j['tpl'];
    if (rpc is! String || tpl is! String || !tpl.contains('"__GI_KEYS__"')) return null;
    return LearnedAction(rpc, tpl);
  }
}

enum GoogleConnState { disconnected, browserOpen, loggedIn }

/// Fuente "Google Fotos" que funciona a través de la ventana de Chrome en la que
/// el usuario inició sesión. Usa las mismas llamadas internas que la web de
/// Google Fotos (descubiertas por el proyecto abierto Google-Photos-Toolkit).
class GooglePhotosSource implements CloudSource, RecentCloudSource, RefreshableCloudSource, TrashCloudSource {
  final int port;
  final CdpBrowser _browser;
  CdpConnection? _page;
  String? _userAgent;
  LearnedAction? learnedPurge;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 30);

  /// Se llama cuando se aprende el borrado permanente.
  void Function(LearnedAction action)? onLearned;
  StreamSubscription? _learnSub;
  bool _learning = false;

  GooglePhotosSource({this.port = ChromeLauncher.debugPort, this.learnedPurge}) : _browser = CdpBrowser(port) {
    _http.autoUncompress = true;
  }

  bool get isLearning => _learning;

  /// Siempre disponible: si aún no se conoce la forma de borrar definitivamente,
  /// el programa la descubre solo la primera vez (ver [autoLearnPurge]).
  @override
  bool get canDeletePermanently => true;

  /// Formas posibles de "Eliminar definitivamente" de la papelera, en orden.
  /// Se prueban SOLO sobre fotos que ya están en la papelera y cuya copia en la
  /// laptop ya se verificó, y se confirma mirando la papelera de Google.
  static const purgeCandidates = [
    '[null,2,"__GI_KEYS__",3]',
    '[null,2,"__GI_KEYS__",2]',
    '[null,2,"__GI_KEYS__",1]',
    '[null,2,"__GI_KEYS__",4]',
    '[null,2,"__GI_KEYS__"]',
    '[null,4,"__GI_KEYS__",3]',
    '[null,5,"__GI_KEYS__",3]',
  ];

  /// Espera tras cada intento antes de mirar la papelera (Google tarda un poco).
  Duration purgeSettle = const Duration(seconds: 2);
  Future<LearnedAction?>? _autoLearning;
  bool _autoLearnFailed = false;
  String? _learnedWithId;

  /// ¿Está esta foto en la papelera de Google Fotos? (lista zy0IHe)
  Future<bool> inTrash(CloudItem item, {int maxPages = 60}) async {
    String? page;
    for (var i = 0; i < maxPages; i++) {
      final data = await rpc('zy0IHe', [page]);
      final raw = jsonEncode(data);
      if (raw.contains('"${item.id}"') || (item.deleteKey != null && raw.contains('"${item.deleteKey}"'))) return true;
      final next = _at<String>(data, [1]);
      if (next == null || next.isEmpty || next == page) return false;
      page = next;
    }
    return false;
  }

  /// ¿Sigue la foto en la biblioteca (p. ej. si un intento la restauró)?
  Future<bool> _alive(CloudItem item) async {
    try {
      final r = await resolve([CloudItem(id: item.id, deleteKey: item.deleteKey)]);
      return r.isNotEmpty && r.first.fileName != null;
    } catch (_) {
      return false;
    }
  }

  /// Descubre solo cómo borrar definitivamente, usando [trashed] (que ya está en
  /// la papelera). Guarda lo aprendido para no volver a hacerlo nunca.
  Future<LearnedAction?> autoLearnPurge(CloudItem trashed) {
    if (learnedPurge != null) return Future.value(learnedPurge);
    if (_autoLearnFailed) return Future.value(null);
    return _autoLearning ??= _autoLearn(trashed).whenComplete(() => _autoLearning = null);
  }

  Future<LearnedAction?> _autoLearn(CloudItem item) async {
    final key = item.deleteKey;
    if (key == null) return null;
    // Nunca se prueba con algo que no esté en la papelera (Google tarda un poco en mostrarla ahí).
    var trashed = false;
    for (var i = 0; i < 4 && !trashed; i++) {
      if (i > 0) await Future<void>.delayed(purgeSettle * 2);
      trashed = await inTrash(item);
    }
    if (!trashed) return null;
    for (final tpl in purgeCandidates) {
      final action = LearnedAction('XwAOJf', tpl);
      try {
        await rpc(action.rpcId, jsonDecode(tpl.replaceAll('"__GI_KEYS__"', jsonEncode([key]))));
      } on CloudAuthException {
        rethrow;
      } catch (_) {
        continue; // Google rechazó esta forma: probar la siguiente
      }
      await Future<void>.delayed(purgeSettle);
      if (await inTrash(item)) continue; // no hizo nada
      if (await _alive(item)) {
        // La sacó de la papelera en vez de borrarla: se devuelve a la papelera.
        try {
          await trash([item]);
        } catch (_) {}
        continue;
      }
      learnedPurge = action;
      _learnedWithId = item.id;
      onLearned?.call(action);
      return action;
    }
    _autoLearnFailed = true;
    return null;
  }

  Future<void> dispose() async {
    await _learnSub?.cancel();
    await _page?.close();
    _browser.close();
    _http.close(force: true);
  }

  // ---------------------------------------------------------------- conexión

  Future<bool> browserAlive() => _browser.isAlive();

  Future<void> openBrowser({bool minimized = false, String? accountHint}) async {
    if (await _browser.isAlive()) {
      // Ya está abierto: traer/abrir pestaña de Google Fotos.
      final ts = await _browser.targets();
      final page = ts.where((t) => t.type == 'page' && (t.url.contains('photos.google.com') || t.url.contains('accounts.google.com'))).firstOrNull;
      if (page == null) {
        await _browser.newTab('https://photos.google.com/');
      } else if (!minimized) {
        try {
          await _browser.setWindowState(page.id, 'normal');
        } catch (_) {}
      }
      return;
    }
    await ChromeLauncher.launch(url: ChromeLauncher.signInUrlFor(accountHint), port: port, minimized: minimized);
    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (await _browser.isAlive()) return;
    }
    throw StateError('Chrome no respondió. Ciérralo por completo e inténtalo de nuevo.');
  }

  /// Oculta (minimiza) la ventana de Google cuando ya hay sesión: trabaja en segundo plano.
  Future<void> minimizeWindow() async {
    try {
      final ts = await _browser.targets();
      final page = ts.where((t) => t.type == 'page' && t.url.contains('photos.google.com')).firstOrNull;
      if (page != null) await _browser.setWindowState(page.id, 'minimized');
    } catch (_) {}
  }

  Future<CdpConnection> _ensurePage() async {
    final existing = _page;
    if (existing != null && !existing.isClosed) return existing;
    if (!await _browser.isAlive()) throw const CloudAuthException('Abre Google Fotos con el botón "Conectar Google Fotos"');
    _userAgent ??= await _browser.userAgent();
    var targets = (await _browser.targets()).where((t) => t.type == 'page' && t.url.startsWith('https://photos.google.com')).toList();
    if (targets.isEmpty) {
      await _browser.newTab('https://photos.google.com/');
      await Future<void>.delayed(const Duration(seconds: 3));
      targets = (await _browser.targets()).where((t) => t.type == 'page' && t.url.startsWith('https://photos.google.com')).toList();
    }
    if (targets.isEmpty || targets.first.wsUrl == null) {
      throw const CloudAuthException('Inicia sesión en Google Fotos en la ventana de Chrome');
    }
    final conn = await CdpConnection.connect(targets.first.wsUrl!);
    _page = conn;
    return conn;
  }

  /// Estado de la conexión y correo de la cuenta (si se puede leer).
  Future<(GoogleConnState, String?)> checkState() async {
    try {
      if (!await _browser.isAlive()) return (GoogleConnState.disconnected, null);
      final page = await _ensurePage();
      final r = await page.evaluate('''(() => {
        const w = window.WIZ_global_data;
        if (!w || !w.SNlM0e) return null;
        return JSON.stringify({account: w.oPEP7c || ''});
      })()''', timeout: const Duration(seconds: 8));
      if (r is! String) return (GoogleConnState.browserOpen, null);
      final j = jsonDecode(r) as Map;
      final acct = j['account'] as String?;
      return (GoogleConnState.loggedIn, acct == null || acct.isEmpty ? null : acct);
    } catch (_) {
      _page = null;
      return (await _browser.isAlive() ? GoogleConnState.browserOpen : GoogleConnState.disconnected, null);
    }
  }

  // --------------------------------------------------------------- llamadas RPC

  static const _rpcJs = r'''
async (rpcid, payloadJson) => {
  const w = window.WIZ_global_data;
  if (!w || !w.SNlM0e) return JSON.stringify({auth: false});
  const wrapped = [[[rpcid, payloadJson, null, 'generic']]];
  const body = 'f.req=' + encodeURIComponent(JSON.stringify(wrapped)) + '&at=' + encodeURIComponent(w.SNlM0e) + '&';
  const params = new URLSearchParams({rpcids: rpcid, 'source-path': location.pathname, 'f.sid': w.FdrFJe, bl: w.cfb2h, pageId: 'none', rt: 'c'});
  const url = 'https://photos.google.com' + (w.eptZe || '/') + 'data/batchexecute?' + params.toString();
  let last = '';
  for (let attempt = 1; attempt <= 3; attempt++) {
    try {
      const r = await fetch(url, {method: 'POST', credentials: 'include', headers: {'content-type': 'application/x-www-form-urlencoded;charset=UTF-8'}, body});
      if (r.status === 401 || r.status === 403) return JSON.stringify({auth: false});
      if (!r.ok) throw new Error('HTTP ' + r.status);
      const text = await r.text();
      const line = text.split('\n').find(l => l.includes('wrb.fr'));
      if (!line) throw new Error('Respuesta sin datos');
      const outer = JSON.parse(line);
      const payload = outer && outer[0] && outer[0][2];
      return JSON.stringify({ok: true, data: payload ? JSON.parse(payload) : null});
    } catch (e) {
      last = String(e);
      await new Promise(res => setTimeout(res, 1500 * attempt));
    }
  }
  return JSON.stringify({ok: false, error: last});
}''';

  Future<Object?> rpc(String rpcId, Object? payload) async {
    final page = await _ensurePage();
    final expr = '($_rpcJs)(${jsonEncode(rpcId)}, ${jsonEncode(jsonEncode(payload))})';
    Object? r;
    try {
      r = await page.evaluate(expr);
    } on CdpException catch (e) {
      _page = null;
      throw CloudAuthException('Se perdió la conexión con Chrome: $e');
    }
    if (r is! String) throw StateError('Respuesta inesperada de Google Fotos');
    final j = jsonDecode(r) as Map;
    if (j['auth'] == false) throw const CloudAuthException('La sesión de Google Fotos no está iniciada o expiró');
    if (j['ok'] != true) throw StateError('Google Fotos no respondió (${j['error']})');
    return j['data'];
  }

  // ------------------------------------------------------------ CloudSource

  static T? _at<T>(Object? list, List<int> path) {
    Object? cur = list;
    for (final i in path) {
      if (cur is List && i >= 0 && i < cur.length) {
        cur = cur[i];
      } else if (cur is List && i < 0 && cur.length + i >= 0) {
        cur = cur[cur.length + i];
      } else {
        return null;
      }
    }
    return cur is T ? cur : null;
  }

  /// Espera extra tras recargar la página de Google Fotos.
  static Duration settleAfterReload = const Duration(seconds: 4);

  /// Recarga la pestaña de Google Fotos: renueva los permisos internos de la
  /// página, que caducan tras varias horas (antes había que cerrar y abrir).
  @override
  Future<void> refreshSession() async {
    final page = await _ensurePage();
    try {
      // Marca la página actual: así se sabe cuándo ya cargó la NUEVA (antes se
      // creía lista mientras aún se veía la vieja y Google devolvía listas vacías).
      await page.evaluate('window.__giOld = 1; true', timeout: const Duration(seconds: 5));
      await page.send('Page.reload', {});
    } on CdpException catch (e) {
      _page = null;
      throw CloudAuthException('Se perdió la conexión con Chrome: $e');
    } catch (_) {}
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 750));
      try {
        final ok = await page.evaluate(
            '!window.__giOld && document.readyState === "complete" && !!(window.WIZ_global_data && window.WIZ_global_data.SNlM0e)',
            timeout: const Duration(seconds: 5));
        if (ok == true) {
          // Deja que la página termine de arrancar antes de pedirle la lista.
          await Future<void>.delayed(settleAfterReload);
          return;
        }
      } catch (_) {}
    }
    throw const CloudAuthException('Google Fotos no terminó de cargar. Revisa que tu sesión siga iniciada.');
  }

  /// Papelera de Google Fotos (zy0IHe). Todo lo de tu papelera es tuyo.
  @override
  Future<CloudPage> listTrash(String? cursor) async {
    final data = await rpc('zy0IHe', [cursor]);
    final items = (_at<List>(data, [0]) ?? const []).map(parseLibraryItem).whereType<CloudItem>().map((i) => CloudItem(id: i.id, deleteKey: i.deleteKey, taken: i.taken, thumbUrl: i.thumbUrl)).toList();
    final next = _at<String>(data, [1]);
    return CloudPage(items, next == null || next.isEmpty || next == cursor ? null : next);
  }

  /// Convierte un elemento crudo de la lista de la biblioteca (lcxiM).
  static CloudItem? parseLibraryItem(Object? raw) {
    final mediaKey = _at<String>(raw, [0]);
    if (mediaKey == null) return null;
    final ts = _at<num>(raw, [2]);
    final dedup = _at<String>(raw, [3]);
    var owned = true;
    final ownership = _at<List>(raw, [7]);
    if (ownership != null) {
      owned = !ownership.any((e) => e is List && e.contains(27));
    }
    return CloudItem(
      id: mediaKey,
      deleteKey: dedup,
      taken: ts != null ? DateTime.fromMillisecondsSinceEpoch(ts.toInt()) : null,
      thumbUrl: _at<String>(raw, [1, 0]),
      isOwned: owned,
    );
  }

  @override
  Future<CloudPage> listPage(String? cursor) async {
    final c = LibraryCursor.decode(cursor);
    Object? data = await rpc('lcxiM', c.request());
    var items = _itemsOf(data);
    // Si el identificador de página no avanzó (o no devolvió nada), se sigue por fecha.
    if (c.pageId != null && c.lastTs != null && (items.isEmpty || items.first.id == c.firstId)) {
      final byDate = LibraryCursor(lastTs: c.lastTs, firstId: c.firstId);
      data = await rpc('lcxiM', byDate.request());
      items = _itemsOf(data);
    }
    return CloudPage(items, LibraryCursor.next(c, data, items)?.encode());
  }

  List<CloudItem> _itemsOf(Object? data) => (_at<List>(data, [0]) ?? const []).map(parseLibraryItem).whereType<CloudItem>().toList();

  /// Lo subido más recientemente primero (para traer fotos nuevas).
  @override
  Future<CloudPage> listRecent(String? cursor) async {
    final data = await rpc('EzkLib', [
      '',
      [
        [4, 'ra', 0, 0]
      ],
      cursor
    ]);
    final rawItems = _at<List>(data, [0]) ?? const [];
    final items = rawItems.map(parseLibraryItem).whereType<CloudItem>().toList();
    return CloudPage(items, _at<String>(data, [1]));
  }

  @override
  Future<List<CloudItem>> resolve(List<CloudItem> items) async {
    final out = <CloudItem>[];
    for (var i = 0; i < items.length; i += 100) {
      final chunk = items.sublist(i, i + 100 > items.length ? items.length : i + 100);
      final keys = chunk.map((e) => [e.id]).toList();
      final filler = List<Object?>.filled(36, null)
        ..[24] = []
        ..[35] = [];
      Map<String, ({String? name, int? size, String? desc, int? tz, int? uploaded, int? taken})> info = {};
      try {
        final data = await rpc('EWgK9e', [
          [
            [keys],
            [filler]
          ]
        ]);
        final list = _at<List>(data, [0, 1]) ?? const [];
        for (final it in list) {
          final key = _at<String>(it, [0]);
          if (key == null) continue;
          final d = _at<String>(it, [1, 2]);
          info[key] = (
            name: _at<String>(it, [1, 3]),
            size: _at<num>(it, [1, 9])?.toInt(),
            desc: d != null && d.trim().isNotEmpty ? d.trim() : null,
            tz: _at<num>(it, [1, 7])?.toInt(),
            uploaded: _at<num>(it, [1, 8])?.toInt(),
            taken: _at<num>(it, [1, 6])?.toInt(),
          );
        }
      } on CloudAuthException {
        rethrow;
      } catch (_) {
        // Sin info extra: se descargará igual y se verificará por formato.
      }
      for (final e in chunk) {
        final inf = info[e.id];
        out.add(e.copyWith(
          fileName: inf?.name,
          size: inf?.size,
          description: inf?.desc,
          tzOffsetMinutes: inf?.tz == null ? null : inf!.tz! ~/ 60000,
          uploaded: inf?.uploaded == null ? null : DateTime.fromMillisecondsSinceEpoch(inf!.uploaded!),
          taken: e.taken == null && inf?.taken != null ? DateTime.fromMillisecondsSinceEpoch(inf!.taken!) : null,
        ));
      }
    }
    return out;
  }

  /// Obtiene la URL del archivo original.
  Future<String?> originalUrl(CloudItem item) async {
    final data = await rpc('VrseUb', [item.id, null, null, null, null]);
    final orig = _at<String>(data, [7]) ?? _at<String>(data, [1]);
    if (orig != null && orig.startsWith('http')) return orig;
    final thumb = item.thumbUrl ?? _at<String>(data, [0, 1, 0]);
    if (thumb == null) return null;
    final isVideo = MediaVerifier.kindOf(item.fileName ?? '') == MediaKind.video;
    return '$thumb=${isVideo ? 'dv' : 'd'}';
  }

  Future<String> _cookieHeaderFor(String url) async {
    final page = await _ensurePage();
    final r = await page.send('Network.getCookies', {
      'urls': [url]
    });
    final cookies = (r['cookies'] as List?) ?? const [];
    return cookies.whereType<Map>().map((c) => '${c['name']}=${c['value']}').join('; ');
  }

  /// Descarga una miniatura usando la sesión del usuario (cookies de Chrome).
  Future<List<int>?> fetchThumb(String url) async {
    final uri = Uri.parse(url);
    final req = await _http.getUrl(uri).timeout(const Duration(seconds: 20));
    req.headers.set(HttpHeaders.userAgentHeader, _userAgent ?? 'Mozilla/5.0');
    try {
      final cookie = await _cookieHeaderFor(url);
      if (cookie.isNotEmpty) req.headers.set(HttpHeaders.cookieHeader, cookie);
    } catch (_) {}
    final res = await req.close().timeout(const Duration(seconds: 20));
    if (res.statusCode != 200 || !(res.headers.contentType?.primaryType == 'image')) {
      await res.drain<void>();
      return null;
    }
    final out = <int>[];
    await for (final chunk in res.timeout(const Duration(seconds: 30))) {
      out.addAll(chunk);
      if (out.length > 3 * 1024 * 1024) return null;
    }
    return out;
  }

  @override
  Future<void> download(CloudItem item, File target, {void Function(int received, int? total)? onProgress, CancelToken? cancel}) async {
    final url = await originalUrl(item);
    if (url == null) throw StateError('Google Fotos no entregó el enlace de descarga');
    var uri = Uri.parse(url);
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
        continue;
      }
      res = r;
      break;
    }
    if (res == null) throw StateError('Demasiadas redirecciones');
    if (res.statusCode == 401 || res.statusCode == 403) {
      await res.drain<void>();
      throw const CloudAuthException('Google rechazó la descarga: vuelve a iniciar sesión');
    }
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw StateError('Descarga fallida (HTTP ${res.statusCode})');
    }
    final ctype = res.headers.contentType?.mimeType ?? '';
    if (ctype.startsWith('text/html')) {
      await res.drain<void>();
      throw const CloudAuthException('Google pidió iniciar sesión de nuevo');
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

  @override
  Future<void> trash(List<CloudItem> items) async {
    final keys = items.map((e) => e.deleteKey).whereType<String>().toList();
    if (keys.length != items.length) throw StateError('Falta la clave para borrar en Google Fotos');
    await rpc('XwAOJf', [null, 1, keys, 3]);
  }

  @override
  Future<void> deletePermanently(List<CloudItem> items) async {
    if (items.isEmpty) return;
    var action = learnedPurge;
    if (action == null) {
      // Primera vez: descubrirlo solo con la primera foto (ya está en la papelera).
      action = await autoLearnPurge(items.first);
      if (action == null) {
        throw StateError('No se pudo borrar definitivamente: la foto quedó en la papelera de Google Fotos (se vacía sola en 60 días). '
            'Puedes enseñarle al programa con el botón "Enseñar manualmente" en Ajustes.');
      }
      // La foto con la que se aprendió ya quedó borrada.
      items = items.where((i) => i.id != _learnedWithId).toList();
      if (items.isEmpty) return;
    }
    final keys = items.map((e) => e.deleteKey).whereType<String>().toList();
    final payload = jsonDecode(action.template.replaceAll('"__GI_KEYS__"', jsonEncode(keys)));
    await rpc(action.rpcId, payload);
  }

  // ---------------------------------------------- aprendizaje (modo "IA")

  /// Observa la red de Chrome mientras el usuario borra UNA foto de la papelera
  /// de forma permanente, y aprende cómo hacerlo para repetirlo automáticamente.
  Future<void> startLearning() async {
    final page = await _ensurePage();
    await page.send('Network.enable');
    await page.send('Page.navigate', {'url': 'https://photos.google.com/trash'});
    _learning = true;
    await _learnSub?.cancel();
    _learnSub = page.events.listen((ev) {
      if (ev['method'] != 'Network.requestWillBeSent') return;
      final req = (ev['params'] as Map?)?['request'] as Map?;
      final url = req?['url'] as String? ?? '';
      final post = req?['postData'] as String?;
      if (!url.contains('batchexecute') || post == null) return;
      final learned = learnFromRequest(url, post);
      if (learned != null) {
        learnedPurge = learned;
        _learning = false;
        _learnSub?.cancel();
        page.send('Network.disable').catchError((_) => <String, Object?>{});
        onLearned?.call(learned);
      }
    });
  }

  Future<void> stopLearning() async {
    _learning = false;
    await _learnSub?.cancel();
    _learnSub = null;
  }

  /// Analiza una petición de la web de Google Fotos. Devuelve la plantilla si
  /// es un borrado de papelera (XwAOJf con acción distinta de "mover a
  /// papelera" (1) y de "restaurar" (3)).
  static LearnedAction? learnFromRequest(String url, String postData) {
    try {
      final rpcids = Uri.parse(url).queryParameters['rpcids'];
      if (rpcids != 'XwAOJf') return null;
      final form = Uri.splitQueryString(postData);
      final freq = form['f.req'];
      if (freq == null) return null;
      final outer = jsonDecode(freq);
      final inner = _at<String>(outer, [0, 0, 1]);
      if (inner == null) return null;
      final payload = jsonDecode(inner);
      if (payload is! List || payload.length < 3) return null;
      final action = payload[1];
      if (action == 1 || action == 3) return null;
      if (payload[2] is! List || (payload[2] as List).isEmpty || (payload[2] as List).any((e) => e is! String)) return null;
      final tpl = List<Object?>.from(payload);
      tpl[2] = '__GI_KEYS__';
      return LearnedAction('XwAOJf', jsonEncode(tpl));
    } catch (_) {
      return null;
    }
  }
}


/// Posición en la biblioteca de Google Fotos (lcxiM devuelve 500 por página).
///
/// Google entrega un identificador de la página siguiente, pero no siempre: por eso
/// también se guarda la fecha de la última foto y se continúa "desde esa fecha hacia
/// atrás" hasta que no queden más. Así nunca se queda en las primeras 500.
class LibraryCursor {
  static const pageSize = 500;
  final String? pageId;
  final int? lastTs;
  final String? firstId;
  const LibraryCursor({this.pageId, this.lastTs, this.firstId});

  static LibraryCursor decode(String? raw) {
    if (raw == null || raw.isEmpty) return const LibraryCursor();
    if (raw.startsWith('{')) {
      try {
        final j = jsonDecode(raw) as Map;
        return LibraryCursor(pageId: j['p'] as String?, lastTs: (j['t'] as num?)?.toInt(), firstId: j['f'] as String?);
      } catch (_) {}
    }
    return LibraryCursor(pageId: raw); // formato antiguo: solo el identificador
  }

  String encode() => jsonEncode({'p': pageId, 't': lastTs, 'f': firstId});

  /// Carga útil de lcxiM: [página, fecha, tamaño, null, 1, origen].
  List<Object?> request() => pageId != null ? [pageId, null, pageSize, null, 1, 3] : [null, lastTs, pageSize, null, 1, 3];

  /// Cursor de la página siguiente, o null si ya no hay más.
  static LibraryCursor? next(LibraryCursor prev, Object? data, List<CloudItem> items) {
    if (items.isEmpty) return null;
    final pid = GooglePhotosSource._at<String>(data, [1]);
    final rawTs = GooglePhotosSource._at<Object>(data, [2]);
    var ts = rawTs is num ? rawTs.toInt() : (rawTs is String ? int.tryParse(rawTs) : null);
    final dated = items.where((i) => i.taken != null).map((i) => i.taken!.millisecondsSinceEpoch);
    if (dated.isNotEmpty) {
      final oldest = dated.reduce((a, b) => a < b ? a : b);
      if (ts == null || oldest < ts) ts = oldest;
    }
    if (pid == null && ts == null) return null;
    // Por fecha: la misma página otra vez significa que hay que retroceder 1 ms.
    if (pid == null && prev.pageId == null && items.first.id == prev.firstId && ts != null) ts -= 1;
    if (pid == null && ts != null && prev.lastTs != null && ts > prev.lastTs!) return null; // no retrocede: fin
    return LibraryCursor(pageId: (pid == null || pid.isEmpty) ? null : pid, lastTs: ts, firstId: items.first.id);
  }
}
