import 'dart:io';

import 'package:path/path.dart' as p;

enum FolderLayout { yearMonth, flat }

extension FolderLayoutX on FolderLayout {
  String get id => this == FolderLayout.yearMonth ? 'yearMonth' : 'flat';

  static FolderLayout parse(String? id) => id == 'flat' ? FolderLayout.flat : FolderLayout.yearMonth;
}

/// Calcula dónde se guarda cada foto en la laptop.
class DestinationLayout {
  static const monthNames = [
    'Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio',
    'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre',
  ];

  static const _reserved = {
    'CON', 'PRN', 'AUX', 'NUL',
    'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
    'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9',
  };

  final String root;
  final FolderLayout layout;

  const DestinationLayout(this.root, this.layout);

  /// Carpeta relativa para una fecha, p. ej. `2024\03-Marzo`.
  String relativeFolder(DateTime? taken) {
    if (layout == FolderLayout.flat) return '';
    if (taken == null) return 'Sin fecha';
    final m = taken.month;
    return p.join('${taken.year}', '${m.toString().padLeft(2, '0')}-${monthNames[m - 1]}');
  }

  /// Limpia un nombre de archivo para que sea válido en Windows.
  static String sanitizeFileName(String name, {String fallback = 'archivo'}) {
    var base = p.basename(name.replaceAll('\\', '/'));
    base = base.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
    while (base.endsWith('.') || base.endsWith(' ')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty || base == '.' || base == '..') base = fallback;
    final stem = p.basenameWithoutExtension(base);
    if (_reserved.contains(stem.toUpperCase())) base = '_$base';
    if (base.length > 180) {
      final ext = p.extension(base);
      base = base.substring(0, 180 - ext.length) + ext;
    }
    return base;
  }

  /// Ruta final libre (sin pisar archivos existentes): agrega " (1)", " (2)"...
  Future<File> uniqueTarget(String fileName, DateTime? taken) async {
    final dir = Directory(p.join(root, relativeFolder(taken)));
    await dir.create(recursive: true);
    final clean = sanitizeFileName(fileName);
    final stem = p.basenameWithoutExtension(clean);
    final ext = p.extension(clean);
    var candidate = File(p.join(dir.path, clean));
    var i = 1;
    while (await candidate.exists()) {
      candidate = File(p.join(dir.path, '$stem ($i)$ext'));
      i++;
      if (i > 100000) throw StateError('Demasiados archivos con el mismo nombre: $clean');
    }
    return candidate;
  }
}
