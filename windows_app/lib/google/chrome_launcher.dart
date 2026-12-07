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
