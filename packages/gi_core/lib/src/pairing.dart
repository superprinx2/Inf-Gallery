import 'dart:convert';
import 'dart:math';

/// Datos que viajan dentro del código QR que muestra el programa de Windows.
///
/// El celular los escanea y con ellos sabe a qué IP/puerto conectarse y con
/// qué token autenticarse.
class PairingInfo {
  static const String appId = 'galeria-infinite';
  static const int protocolVersion = 1;

  final String pcName;
  final List<String> hosts;
  final int port;
  final String token;

  const PairingInfo({
    required this.pcName,
    required this.hosts,
    required this.port,
    required this.token,
  });

  Map<String, Object?> toJson() => {
        'app': appId,
        'v': protocolVersion,
        'name': pcName,
        'hosts': hosts,
        'port': port,
        'token': token,
      };

  String encode() => jsonEncode(toJson());

  /// Código para escribir a mano si la cámara no funciona:
  /// `GI:192.168.1.5,10.0.0.2:47810:TOKEN`
  String encodeManual() => 'GI:${hosts.join(',')}:$port:$token';

  /// Devuelve `null` si el texto no es un QR válido de Galería Infinite.
  static PairingInfo? tryDecode(String? raw) {
    if (raw == null || raw.isEmpty || raw.length > 4096) return null;
    final trimmed = raw.trim();
    if (trimmed.toUpperCase().startsWith('GI:')) return _tryDecodeManual(trimmed);
    try {
      final data = jsonDecode(raw);
      if (data is! Map) return null;
      if (data['app'] != appId) return null;
      final v = data['v'];
      if (v is! int || v > protocolVersion || v < 1) return null;
      final hosts = data['hosts'];
      final port = data['port'];
      final token = data['token'];
      final name = data['name'];
      if (hosts is! List || hosts.isEmpty) return null;
      if (port is! int || port <= 0 || port > 65535) return null;
      if (token is! String || token.length < 16) return null;
      final hostList = hosts.whereType<String>().where((h) => h.isNotEmpty).toList();
      if (hostList.isEmpty) return null;
      return PairingInfo(
        pcName: name is String && name.isNotEmpty ? name : 'PC',
        hosts: hostList,
        port: port,
        token: token,
      );
    } catch (_) {
      return null;
    }
  }

  static PairingInfo? _tryDecodeManual(String raw) {
    final parts = raw.substring(3).split(':');
    if (parts.length != 3) return null;
    final hosts = parts[0].split(',').map((h) => h.trim()).where((h) => RegExp(r'^[0-9A-Za-z.\-]+$').hasMatch(h)).toList();
    final port = int.tryParse(parts[1].trim());
    final token = parts[2].trim();
    if (hosts.isEmpty || port == null || port <= 0 || port > 65535 || token.length < 16) return null;
    return PairingInfo(pcName: 'PC', hosts: hosts, port: port, token: token);
  }

  static String generateToken([Random? random]) {
    final rnd = random ?? Random.secure();
    final bytes = List<int>.generate(24, (_) => rnd.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }
}
