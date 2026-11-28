import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

enum MediaKind { image, video, unknown }

/// Comprueba que un archivo descargado/recibido es realmente una foto o video
/// íntegro antes de permitir que se borre el original.
class MediaVerifier {
  static const _imageExt = {
    'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif', 'avif', 'bmp', 'tif', 'tiff',
    'dng', 'cr2', 'nef', 'arw', 'raf', 'orf', 'rw2',
  };
  static const _videoExt = {'mp4', 'm4v', 'mov', '3gp', '3g2', 'mkv', 'webm', 'avi', 'mts', 'm2ts', 'wmv', 'mpg', 'mpeg'};

  static String extensionOf(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0 || dot == fileName.length - 1) return '';
    return fileName.substring(dot + 1).toLowerCase();
  }

  static MediaKind kindOf(String fileName) {
    final ext = extensionOf(fileName);
    if (_imageExt.contains(ext)) return MediaKind.image;
    if (_videoExt.contains(ext)) return MediaKind.video;
    return MediaKind.unknown;
  }

  /// Reconoce el formato por su "firma" (primeros bytes). Devuelve `null` si
  /// no se reconoce ningún formato multimedia.
  static String? sniffFormat(Uint8List head) {
    bool at(int offset, List<int> sig) {
      if (head.length < offset + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (head[offset + i] != sig[i]) return false;
      }
      return true;
    }

    if (at(0, [0xFF, 0xD8, 0xFF])) return 'jpeg';
    if (at(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) return 'png';
    if (at(0, [0x47, 0x49, 0x46, 0x38])) return 'gif';
    if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50])) return 'webp';
    if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x41, 0x56, 0x49, 0x20])) return 'avi';
    if (at(0, [0x42, 0x4D])) return 'bmp';
    if (at(0, [0x49, 0x49, 0x2A, 0x00]) || at(0, [0x4D, 0x4D, 0x00, 0x2A])) return 'tiff'; // también DNG/CR2/NEF/ARW
    if (at(0, [0x49, 0x49, 0x55, 0x00])) return 'rw2';
    if (at(0, [0x46, 0x55, 0x4A, 0x49])) return 'raf';
    if (at(0, [0x49, 0x49, 0x52, 0x4F])) return 'orf';
    if (at(0, [0x1A, 0x45, 0xDF, 0xA3])) return 'matroska'; // mkv / webm
    if (at(0, [0x30, 0x26, 0xB2, 0x75])) return 'asf'; // wmv
    if (at(0, [0x00, 0x00, 0x01, 0xBA]) || at(0, [0x00, 0x00, 0x01, 0xB3])) return 'mpeg';
    if (head.isNotEmpty && head[0] == 0x47 && (head.length < 189 || head[188] == 0x47)) return 'mpegts';
    if (head.length > 4 && head[4] == 0x47 && (head.length < 193 || head[192] == 0x47)) return 'mpegts'; // m2ts
    // Familia ISO-BMFF: mp4, mov, 3gp, heic, avif...
    if (at(4, [0x66, 0x74, 0x79, 0x70])) {
      final brand = String.fromCharCodes(head.sublist(8, 12.clamp(0, head.length)));
      if (const {'heic', 'heix', 'hevc', 'hevx', 'heim', 'heis', 'mif1', 'msf1'}.contains(brand)) return 'heif';
      if (brand.startsWith('avi')) return 'avif';
      return 'isobmff';
    }
    // QuickTime antiguo sin 'ftyp' (moov/mdat/wide/free al inicio)
    for (final atom in const ['moov', 'mdat', 'wide', 'free', 'skip', 'pnot']) {
      if (at(4, atom.codeUnits)) return 'isobmff';
    }
    return null;
  }

  /// Verificación completa de un archivo ya escrito en disco.
  ///
  /// * Debe existir y no estar vacío.
  /// * Si se conoce el tamaño esperado, debe coincidir exactamente.
  /// * Si se conoce el hash esperado (sha256), debe coincidir.
  /// * Debe tener una firma multimedia reconocible (salvo [allowUnknownFormat]).
  static Future<VerificationResult> verifyFile(
    File file, {
    int? expectedSize,
    String? expectedSha256,
    bool allowUnknownFormat = false,
  }) async {
    if (!await file.exists()) return const VerificationResult.fail('El archivo no existe');
    final length = await file.length();
    if (length == 0) return const VerificationResult.fail('El archivo está vacío');
    if (expectedSize != null && expectedSize > 0 && length != expectedSize) {
      return VerificationResult.fail('Tamaño incorrecto: $length bytes, se esperaban $expectedSize');
    }
    final raf = await file.open();
    Uint8List head;
    try {
      head = await raf.read(512);
    } finally {
      await raf.close();
    }
    final format = sniffFormat(head);
    if (format == null && !allowUnknownFormat) {
      return const VerificationResult.fail('No parece una foto ni un video válido');
    }
    final digest = await sha256.bind(file.openRead()).first;
    final hash = digest.toString();
    if (expectedSha256 != null && expectedSha256.isNotEmpty && expectedSha256.toLowerCase() != hash) {
      return const VerificationResult.fail('La huella digital (SHA-256) no coincide');
    }
    return VerificationResult.ok(sha256: hash, size: length, format: format ?? 'desconocido');
  }
}

class VerificationResult {
  final bool ok;
  final String? error;
  final String? sha256;
  final int? size;
  final String? format;

  const VerificationResult.ok({required this.sha256, required this.size, required this.format})
      : ok = true,
        error = null;

  const VerificationResult.fail(this.error)
      : ok = false,
        sha256 = null,
        size = null,
        format = null;

  @override
  String toString() => ok ? 'OK($format, $size bytes, $sha256)' : 'FALLO($error)';
}
