import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _GetDiskFreeSpaceExNative = Int32 Function(
    Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>);
typedef _GetDiskFreeSpaceExDart = int Function(
    Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>);

class SystemInfo {
  /// Bytes libres en el disco de [path] (null si no se puede saber).
  static int? freeBytes(String path) {
    if (!Platform.isWindows) return null;
    try {
      final k32 = DynamicLibrary.open('kernel32.dll');
      final fn = k32.lookupFunction<_GetDiskFreeSpaceExNative,
          _GetDiskFreeSpaceExDart>('GetDiskFreeSpaceExW');
      final p = path.toNativeUtf16();
      final free = calloc<Uint64>();
      final total = calloc<Uint64>();
      final totalFree = calloc<Uint64>();
      try {
        final ok = fn(p, free, total, totalFree);
        return ok != 0 ? free.value : null;
      } finally {
        calloc.free(p);
        calloc.free(free);
        calloc.free(total);
        calloc.free(totalFree);
      }
    } catch (_) {
      return null;
    }
  }

  /// IPs IPv4 locales, priorizando redes domésticas (192.168.x / 10.x / 172.16-31.x).
  static Future<List<String>> localIPv4() async {
    final result = <(int, String)>[];
    try {
      final ifaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4, includeLoopback: false);
      for (final i in ifaces) {
        final name = i.name.toLowerCase();
        final virtual = name.contains('vmware') ||
            name.contains('virtualbox') ||
            name.contains('vethernet') ||
            name.contains('hyper-v') ||
            name.contains('wsl') ||
            name.contains('loopback') ||
            name.contains('bluetooth');
        for (final a in i.addresses) {
          final ip = a.address;
          if (ip.startsWith('169.254.')) continue;
          var score = 50;
          if (ip.startsWith('192.168.')) score = 10;
          if (ip.startsWith('10.')) score = 20;
          if (RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip)) score = 30;
          if (name.contains('wi-fi') ||
              name.contains('wifi') ||
              name.contains('wlan') ||
              name.contains('inalámbrica')) score -= 5;
          if (virtual) score += 100;
          result.add((score, ip));
        }
      }
    } catch (_) {}
    result.sort((a, b) => a.$1.compareTo(b.$1));
    return result.map((e) => e.$2).toSet().toList();
  }

  static String pcName() =>
      Platform.environment['COMPUTERNAME'] ?? Platform.localHostname;

  static String formatBytes(num bytes) {
    if (bytes < 1024) return '${bytes.toInt()} B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var v = bytes / 1024;
    var i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
  }

  static String formatDuration(Duration d) {
    if (d.inSeconds < 60) return '${d.inSeconds} s';
    if (d.inMinutes < 60) return '${d.inMinutes} min';
    if (d.inHours < 48) return '${d.inHours} h ${d.inMinutes % 60} min';
    return '${d.inDays} días';
  }
}
