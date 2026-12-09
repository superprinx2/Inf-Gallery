import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Abre una ventana de Chrome (o Edge) con un perfil propio de Inf Gallery
/// y con el puerto de depuración local activado, para que el programa pueda
/// automatizar Google Fotos como si fuera el usuario.
class ChromeLauncher {
  static const int debugPort = 9333;

  static List<String> candidatePaths() {
    final env = Platform.environment;
    final pf = env['ProgramFiles'] ?? r'C:\Program Files';
    final pf86 = env['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)';
    final local = env['LOCALAPPDATA'] ?? '';
    return [
      p.join(pf, 'Google', 'Chrome', 'Application', 'chrome.exe'),
      p.join(pf86, 'Google', 'Chrome', 'Application', 'chrome.exe'),
      if (local.isNotEmpty) p.join(local, 'Google', 'Chrome', 'Application', 'chrome.exe'),
      p.join(pf86, 'Microsoft', 'Edge', 'Application', 'msedge.exe'),
      p.join(pf, 'Microsoft', 'Edge', 'Application', 'msedge.exe'),
      p.join(pf, 'BraveSoftware', 'Brave-Browser', 'Application', 'brave.exe'),
    ];
  }

  static String? findBrowser() {
    for (final c in candidatePaths()) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  static String profileDir() {
    final base = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    return p.join(base, 'GaleriaInfinite', 'navegador');
  }

  /// Lanza el navegador. Devuelve el proceso o lanza [StateError] si no hay navegador.
  /// Pantalla de inicio de sesión de Google que, al terminar, sigue a Google Fotos.
  static const signInUrl = 'https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fphotos.google.com%2F';

  /// Inicio de sesión con la cuenta ya elegida (la de tu Chrome): Google solo pide confirmarla.
  static String signInUrlFor(String? email) =>
      email == null || email.isEmpty ? signInUrl : '$signInUrl&Email=${Uri.encodeQueryComponent(email)}&login_hint=${Uri.encodeQueryComponent(email)}';

  /// Cuentas de Google con las que ya entraste en tu Chrome (o Edge) de siempre.
  /// Solo lee el archivo "Local State" (lista de perfiles); nunca toca contraseñas ni cookies.
  /// La más usada va primero.
  static List<String> browserAccounts({String? localAppData}) {
    final local = localAppData ?? Platform.environment['LOCALAPPDATA'] ?? '';
    if (local.isEmpty) return const [];
    final out = <String>[];
    for (final dir in [
      p.join(local, 'Google', 'Chrome', 'User Data'),
      p.join(local, 'Microsoft', 'Edge', 'User Data'),
      p.join(local, 'BraveSoftware', 'Brave-Browser', 'User Data'),
    ]) {
      try {
        final f = File(p.join(dir, 'Local State'));
        if (!f.existsSync()) continue;
        final j = jsonDecode(f.readAsStringSync());
        final profile = j is Map ? j['profile'] : null;
        if (profile is! Map) continue;
        final cache = profile['info_cache'];
        if (cache is! Map) continue;
        final last = profile['last_used'];
        final keys = cache.keys.map((e) => '$e').toList()..sort((a, b) => a == last ? -1 : (b == last ? 1 : a.compareTo(b)));
        for (final k in keys) {
          final info = cache[k];
          final mail = info is Map ? info['user_name'] : null;
          if (mail is String && mail.contains('@') && !out.contains(mail)) out.add(mail);
        }
      } catch (_) {}
    }
    return out;
  }

  static Future<Process> launch({String url = signInUrl, int port = debugPort, bool minimized = false}) async {
    final exe = findBrowser();
    if (exe == null) {
      throw StateError('No se encontró Google Chrome ni Microsoft Edge. Instala Chrome para conectar Google Fotos.');
    }
    final profile = profileDir();
    await Directory(profile).create(recursive: true);
    return Process.start(
        exe,
        [
          '--remote-debugging-port=$port',
          '--remote-allow-origins=http://127.0.0.1:$port',
          '--user-data-dir=$profile',
          '--no-first-run',
          '--no-default-browser-check',
          '--disable-features=Translate',
          '--window-size=520,720',
          if (minimized) '--start-minimized',
          // Ventana limpia, sin pestañas ni barra de direcciones: se ve como parte del programa.
          '--app=$url',
        ],
        mode: ProcessStartMode.detached);
  }
}
