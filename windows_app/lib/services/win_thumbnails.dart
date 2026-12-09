import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;

/// Miniaturas con el motor de Windows (el mismo del Explorador de archivos):
/// fotos JPG/PNG/HEIC, RAW y **videos** (MP4, MOV…), usando la caché de miniaturas
/// del sistema. Es mucho más rápido que decodificar la foto completa en Dart.
class WinThumbnails {
  /// Devuelve un JPEG con el lado mayor <= [maxSide], o null si Windows no puede.
  static Future<List<int>?> make(String path, int maxSide) {
    if (!Platform.isWindows) return Future.value(null);
    return Isolate.run(() => _makeSync(path, maxSide));
  }

  static List<int>? _makeSync(String path, int maxSide) {
    final ole32 = DynamicLibrary.open('ole32.dll');
    final shell32 = DynamicLibrary.open('shell32.dll');
    final gdi32 = DynamicLibrary.open('gdi32.dll');
    final user32 = DynamicLibrary.open('user32.dll');

    final coInit = ole32.lookupFunction<Int32 Function(Pointer<Void>, Uint32), int Function(Pointer<Void>, int)>('CoInitializeEx');
    final coUninit = ole32.lookupFunction<Void Function(), void Function()>('CoUninitialize');
    final shCreate = shell32.lookupFunction<Int32 Function(Pointer<Utf16>, Pointer<Void>, Pointer<_Guid>, Pointer<Pointer<IntPtr>>),
        int Function(Pointer<Utf16>, Pointer<Void>, Pointer<_Guid>, Pointer<Pointer<IntPtr>>)>('SHCreateItemFromParsingName');
    final getObject = gdi32.lookupFunction<Int32 Function(IntPtr, Int32, Pointer<_Bitmap>), int Function(int, int, Pointer<_Bitmap>)>('GetObjectW');
    final getDIBits = gdi32.lookupFunction<Int32 Function(IntPtr, IntPtr, Uint32, Uint32, Pointer<Uint8>, Pointer<_BitmapInfoHeader>, Uint32),
        int Function(int, int, int, int, Pointer<Uint8>, Pointer<_BitmapInfoHeader>, int)>('GetDIBits');
    final deleteObject = gdi32.lookupFunction<Int32 Function(IntPtr), int Function(int)>('DeleteObject');
    final getDC = user32.lookupFunction<IntPtr Function(IntPtr), int Function(int)>('GetDC');
    final releaseDC = user32.lookupFunction<Int32 Function(IntPtr, IntPtr), int Function(int, int)>('ReleaseDC');

    final hrInit = coInit(nullptr, 0x2 /* COINIT_APARTMENTTHREADED */);
    final arena = Arena();
    var hbm = 0;
    Pointer<IntPtr>? factory;
    try {
      // IID_IShellItemImageFactory {bcc18b79-ba16-442f-80c4-8a59c30c463b}
      final iid = arena<_Guid>();
      iid.ref
        ..d1 = 0xbcc18b79
        ..d2 = 0xba16
        ..d3 = 0x442f;
      const d4 = [0x80, 0xc4, 0x8a, 0x59, 0xc3, 0x0c, 0x46, 0x3b];
      for (var i = 0; i < 8; i++) {
        iid.ref.d4[i] = d4[i];
      }
      final out = arena<Pointer<IntPtr>>();
      final hr = shCreate(File(path).absolute.path.replaceAll('/', String.fromCharCode(92)).toNativeUtf16(allocator: arena), nullptr, iid, out);
      if (hr != 0 || out.value == nullptr) return null;
      factory = out.value;
      // vtable: 0 QueryInterface, 1 AddRef, 2 Release, 3 GetImage(SIZE, SIIGBF, HBITMAP*)
      final vtbl = Pointer<IntPtr>.fromAddress(factory.value);
      final getImage = Pointer<NativeFunction<Int32 Function(Pointer<IntPtr>, _Size, Int32, Pointer<IntPtr>)>>.fromAddress(vtbl[3])
          .asFunction<int Function(Pointer<IntPtr>, _Size, int, Pointer<IntPtr>)>();
      final size = arena<_Size>();
      size.ref
        ..cx = maxSide
        ..cy = maxSide;
      final phbm = arena<IntPtr>();
      // SIIGBF_BIGGERSIZEOK (0x1) | SIIGBF_THUMBNAILONLY (0x8): nunca devuelve el ícono genérico.
      var r = getImage(factory, size.ref, 0x1 | 0x8, phbm);
      if (r != 0 || phbm.value == 0) {
        // Algunos formatos solo dan imagen sin THUMBNAILONLY (p. ej. sin caché aún).
        r = getImage(factory, size.ref, 0x0, phbm);
        if (r != 0 || phbm.value == 0) return null;
      }
      hbm = phbm.value;
      final bmp = arena<_Bitmap>();
      if (getObject(hbm, sizeOf<_Bitmap>(), bmp) == 0) return null;
      final w = bmp.ref.bmWidth, h = bmp.ref.bmHeight.abs();
      if (w <= 0 || h <= 0 || w > 8192 || h > 8192) return null;
      final bi = arena<_BitmapInfoHeader>();
      bi.ref
        ..biSize = sizeOf<_BitmapInfoHeader>()
        ..biWidth = w
        ..biHeight = -h // de arriba hacia abajo
        ..biPlanes = 1
        ..biBitCount = 32
        ..biCompression = 0;
      final buf = arena<Uint8>(w * h * 4);
      final dc = getDC(0);
      final lines = getDIBits(dc, hbm, 0, h, buf, bi, 0 /* DIB_RGB_COLORS */);
      releaseDC(0, dc);
      if (lines == 0) return null;
      final bytes = Uint8List.fromList(buf.asTypedList(w * h * 4));
      var image = img.Image.fromBytes(width: w, height: h, bytes: bytes.buffer, numChannels: 4, order: img.ChannelOrder.bgra);
      image = image.convert(numChannels: 3); // sin transparencia
      final scale = maxSide / (w > h ? w : h);
      if (scale < 1) {
        image = img.copyResize(image, width: (w * scale).round(), height: (h * scale).round(), interpolation: img.Interpolation.average);
      }
      return img.encodeJpg(image, quality: maxSide > 600 ? 85 : 78);
    } catch (_) {
      return null;
    } finally {
      if (hbm != 0) deleteObject(hbm);
      final f = factory;
      if (f != null) {
        final vtbl = Pointer<IntPtr>.fromAddress(f.value);
        Pointer<NativeFunction<Uint32 Function(Pointer<IntPtr>)>>.fromAddress(vtbl[2]).asFunction<int Function(Pointer<IntPtr>)>()(f);
      }
      arena.releaseAll();
      if (hrInit >= 0) coUninit();
    }
  }
}

final class _Guid extends Struct {
  @Uint32()
  external int d1;
  @Uint16()
  external int d2;
  @Uint16()
  external int d3;
  @Array(8)
  external Array<Uint8> d4;
}

final class _Size extends Struct {
  @Int32()
  external int cx;
  @Int32()
  external int cy;
}

final class _Bitmap extends Struct {
  @Int32()
  external int bmType;
  @Int32()
  external int bmWidth;
  @Int32()
  external int bmHeight;
  @Int32()
  external int bmWidthBytes;
  @Uint16()
  external int bmPlanes;
  @Uint16()
  external int bmBitsPixel;
  external Pointer<Void> bmBits;
}

final class _BitmapInfoHeader extends Struct {
  @Uint32()
  external int biSize;
  @Int32()
  external int biWidth;
  @Int32()
  external int biHeight;
  @Uint16()
  external int biPlanes;
  @Uint16()
  external int biBitCount;
  @Uint32()
  external int biCompression;
  @Uint32()
  external int biSizeImage;
  @Int32()
  external int biXPelsPerMeter;
  @Int32()
  external int biYPelsPerMeter;
  @Uint32()
  external int biClrUsed;
  @Uint32()
  external int biClrImportant;
}
