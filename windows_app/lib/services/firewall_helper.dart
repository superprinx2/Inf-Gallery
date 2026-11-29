import 'dart:io';

/// Windows Firewall puede bloquear en silencio las conexiones del celular:
/// las reglas van ligadas a la RUTA exacta del .exe, y si se cerró el aviso
/// "¿Permitir acceso?" Windows crea reglas de BLOQUEO. Además, muchas redes
/// Wi-Fi domésticas quedan marcadas como "Públicas".
///
/// Esto revisa que exista una regla de entrada que PERMITA a este .exe (y que
/// no haya bloqueos), y si el usuario lo pide, lo arregla con permisos de
/// administrador (Windows muestra su aviso de confirmación).
class FirewallHelper {
  static const ruleName = 'Inf Gallery';

  static String _psQuote(String s) => "'${s.replaceAll("'", "''")}'";

  static Future<String> _ps(String script) async {
    final r = await Process.run('powershell', ['-NoProfile', '-NonInteractive', '-Command', script]);
    return '${r.stdout}'.trim();
  }

  /// true si este .exe tiene permiso de entrada y ningún bloqueo (o no es Windows).
  static Future<bool> hasRule({String? exePath}) async {
    if (!Platform.isWindows) return true;
    final exe = exePath ?? Platform.resolvedExecutable;
    try {
      final out = await _ps('''
\$exe = ${_psQuote(exe)}
\$rules = Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue | Where-Object { \$_.Program -and (\$_.Program -ieq \$exe) } | Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object { \$_.Direction -eq 'Inbound' -and \$_.Enabled -eq 'True' }
\$allow = @(\$rules | Where-Object { \$_.Action -eq 'Allow' }).Count
\$block = @(\$rules | Where-Object { \$_.Action -eq 'Block' }).Count
"\$allow|\$block"
''');
      final parts = out.split('|');
      final allow = int.tryParse(parts.first) ?? 0;
      final block = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
      return allow > 0 && block == 0;
    } catch (_) {
      return true; // si no se puede saber, no molestar
    }
  }

  /// Quita bloqueos y crea la regla de permiso para redes privadas y públicas.
  /// Windows pide confirmación de administrador. Devuelve true si quedó bien.
  static Future<bool> addRule({String? exePath}) async {
    if (!Platform.isWindows) return true;
    final exe = exePath ?? Platform.resolvedExecutable;
    final inner = '''
\$exe = ${_psQuote(exe)}
Get-NetFirewallApplicationFilter | Where-Object { \$_.Program -ieq \$exe } | Get-NetFirewallRule | Where-Object { \$_.Direction -eq 'Inbound' -and \$_.Action -eq 'Block' } | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName ${_psQuote(ruleName)} -Direction Inbound -Action Allow -Program \$exe -Profile Private,Public -Enabled True | Out-Null
''';
    final encoded = _encode(inner);
    try {
      await _ps("Start-Process powershell -Verb RunAs -WindowStyle Hidden -Wait -ArgumentList '-NoProfile','-EncodedCommand','$encoded'");
    } catch (_) {}
    return hasRule(exePath: exe);
  }

  /// PowerShell -EncodedCommand espera UTF-16LE en Base64.
  static String _encode(String script) {
    final units = script.codeUnits;
    final bytes = <int>[];
    for (final u in units) {
      bytes
        ..add(u & 0xFF)
        ..add(u >> 8);
    }
    return _base64(bytes);
  }

  static String _base64(List<int> bytes) {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    final sb = StringBuffer();
    for (var i = 0; i < bytes.length; i += 3) {
      final b0 = bytes[i];
      final b1 = i + 1 < bytes.length ? bytes[i + 1] : 0;
      final b2 = i + 2 < bytes.length ? bytes[i + 2] : 0;
      sb.write(chars[b0 >> 2]);
      sb.write(chars[((b0 & 3) << 4) | (b1 >> 4)]);
      sb.write(i + 1 < bytes.length ? chars[((b1 & 15) << 2) | (b2 >> 6)] : '=');
      sb.write(i + 2 < bytes.length ? chars[b2 & 63] : '=');
    }
    return sb.toString();
  }
}
