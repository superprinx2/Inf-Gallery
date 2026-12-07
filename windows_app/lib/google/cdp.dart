import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Cliente mínimo del protocolo Chrome DevTools (CDP).
///
/// Permite al programa "usar" la ventana de Chrome igual que lo haría el
/// usuario (leer la página, ejecutar acciones de Google Fotos, observar la red)
/// sin pedirle nunca su contraseña: el usuario inicia sesión él mismo.
class CdpConnection {
  final WebSocket _ws;
  int _nextId = 1;
  final Map<int, Completer<Map<String, Object?>>> _pending = {};
  final _events = StreamController<Map<String, Object?>>.broadcast();
  bool _closed = false;

  CdpConnection._(this._ws) {
    _ws.listen(
      (data) {
        if (data is! String) return;
        final msg = jsonDecode(data);
        if (msg is! Map) return;
        final id = msg['id'];
        if (id is int) {
          final c = _pending.remove(id);
          if (c == null) return;
          if (msg['error'] != null) {
            c.completeError(CdpException('${(msg['error'] as Map)['message']}'));
          } else {
            c.complete(((msg['result'] as Map?) ?? {}).cast<String, Object?>());
          }
        } else if (msg['method'] is String) {
          _events.add(msg.cast<String, Object?>());
        }
      },
      onDone: _onClosed,
      onError: (_) => _onClosed(),
      cancelOnError: true,
    );
  }

  static Future<CdpConnection> connect(String wsUrl) async {
    final ws = await WebSocket.connect(wsUrl).timeout(const Duration(seconds: 10));
    ws.pingInterval = const Duration(seconds: 20);
    return CdpConnection._(ws);
  }

  bool get isClosed => _closed;
  Stream<Map<String, Object?>> get events => _events.stream;

  void _onClosed() {
    if (_closed) return;
    _closed = true;
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(const CdpException('Se cerró la ventana de Chrome'));
    }
    _pending.clear();
    _events.close();
  }

  Future<Map<String, Object?>> send(String method, [Map<String, Object?>? params, Duration timeout = const Duration(seconds: 60)]) {
    if (_closed) return Future.error(const CdpException('Se cerró la ventana de Chrome'));
    final id = _nextId++;
    final c = Completer<Map<String, Object?>>();
    _pending[id] = c;
    _ws.add(jsonEncode({'id': id, 'method': method, if (params != null) 'params': params}));
    return c.future.timeout(timeout, onTimeout: () {
      _pending.remove(id);
      throw CdpException('Chrome no respondió a $method');
    });
  }

  /// Ejecuta JavaScript en la página y devuelve el valor (JSON serializable).
  Future<Object?> evaluate(String expression, {Duration timeout = const Duration(seconds: 90)}) async {
    final r = await send(
        'Runtime.evaluate',
        {
          'expression': expression,
          'awaitPromise': true,
          'returnByValue': true,
          'userGesture': true,
        },
        timeout);
    final ex = r['exceptionDetails'];
    if (ex is Map) {
      final desc = (ex['exception'] as Map?)?['description'] ?? ex['text'];
      throw CdpException('Error en la página: $desc');
    }
    return (r['result'] as Map?)?['value'];
  }

  Future<void> close() async {
    _onClosed();
    await _ws.close();
  }
}

class CdpException implements Exception {
  final String message;
  const CdpException(this.message);
  @override
  String toString() => message;
}

/// Pestaña/objetivo listado por `http://127.0.0.1:<puerto>/json`.
class CdpTarget {
  final String id;
  final String type;
  final String url;
  final String title;
  final String? wsUrl;
  const CdpTarget(this.id, this.type, this.url, this.title, this.wsUrl);
}

class CdpBrowser {
  final int port;
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 3);

  CdpBrowser(this.port);

  Future<Object?> _getJson(String path, {String method = 'GET'}) async {
    final req = await _http.openUrl(method, Uri.parse('http://127.0.0.1:$port$path')).timeout(const Duration(seconds: 4));
    final res = await req.close().timeout(const Duration(seconds: 4));
    final body = await utf8.decoder.bind(res).join();
    return jsonDecode(body);
  }

  Future<bool> isAlive() async {
    try {
      await _getJson('/json/version');
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> browserWsUrl() async {
    try {
      final j = await _getJson('/json/version');
      return (j as Map)['webSocketDebuggerUrl'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// Minimiza ('minimized') o muestra ('normal') la ventana de una pestaña.
  Future<void> setWindowState(String targetId, String state) async {
    final ws = await browserWsUrl();
    if (ws == null) return;
    final conn = await CdpConnection.connect(ws);
    try {
      final w = await conn.send('Browser.getWindowForTarget', {'targetId': targetId});
      final id = w['windowId'];
      if (id != null) {
        await conn.send('Browser.setWindowBounds', {
          'windowId': id,
          'bounds': {'windowState': state}
        });
      }
    } finally {
      await conn.close();
    }
  }

  Future<String?> userAgent() async {
    try {
      final j = await _getJson('/json/version');
      return (j as Map)['User-Agent'] as String?;
    } catch (_) {
      return null;
    }
  }

  Future<List<CdpTarget>> targets() async {
    final j = await _getJson('/json/list');
    if (j is! List) return [];
    return j.whereType<Map>().map((t) => CdpTarget('${t['id']}', '${t['type']}', '${t['url']}', '${t['title']}', t['webSocketDebuggerUrl'] as String?)).toList();
  }

  Future<CdpTarget> newTab(String url) async {
    final j = await _getJson('/json/new?${Uri.encodeComponent(url)}', method: 'PUT');
    final t = j as Map;
    return CdpTarget('${t['id']}', '${t['type']}', '${t['url']}', '${t['title']}', t['webSocketDebuggerUrl'] as String?);
  }

  void close() => _http.close(force: true);
}
