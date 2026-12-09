import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:galeria_infinite_pc/main.dart';
import 'package:galeria_infinite_pc/services/app_controller.dart';
import 'package:galeria_infinite_pc/ui/gallery_page.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'app_test.dart' show FakeGoogle;

void main() {
  late Directory tmp;
  late AppController controller;
  final launched = <String>[];

  Future<void> writePhoto(String rel, DateTime when, {int w = 640, int h = 480, int r = 200}) async {
    final f = File(p.join(tmp.path, rel));
    await f.parent.create(recursive: true);
    final im = img.Image(width: w, height: h);
    img.fill(im, color: img.ColorRgb8(r, 80, 160));
    await f.writeAsBytes(img.encodeJpg(im));
    await f.setLastModified(when);
  }

  Future<void> boot(WidgetTester t, {bool withFolder = true}) async {
    t.view.physicalSize = const Size(1400, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    launched.clear();
    debugGalleryLauncher = (path, {bool reveal = false}) async => launched.add('${reveal ? 'reveal' : 'open'}:${p.basename(path)}');
    await t.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('gi_gallery');
      await writePhoto('2024/03-Marzo/IMG_20240310_101010.jpg', DateTime(2024, 3, 10, 10, 10));
      await writePhoto('2024/03-Marzo/IMG_20240311_111111.jpg', DateTime(2024, 3, 11, 11, 11), r: 90);
      await writePhoto('2023/12-Diciembre/navidad.jpg', DateTime(2023, 12, 24, 20), r: 30);
      final v = File(p.join(tmp.path, '2023', '12-Diciembre', 'clip.mp4'))..writeAsBytesSync([0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, ...List.filled(300, 1)]);
      await v.setLastModified(DateTime(2023, 12, 25));
      controller = AppController(settings: MemorySettings(), google: FakeGoogle(), enableDiscovery: false, preferredPort: 0);
      await controller.init();
      if (withFolder) await controller.chooseDestination(tmp.path);
    });
    await t.pumpWidget(GaleriaInfiniteApp(controller: controller, pickFolder: () async => null, openFolder: (_) async {}));
    await t.pump();
  }

  Future<void> settle(WidgetTester t, [int cycles = 40]) async {
    for (var i = 0; i < cycles; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await t.pump(const Duration(milliseconds: 40));
    }
  }

  Future<void> shutdown(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    var done = false;
    controller.dispose().whenComplete(() => done = true);
    for (var i = 0; i < 200 && !done; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 50));
    }
    await t.runAsync(() async {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });
    debugGalleryLauncher = null;
  }

  testWidgets('botón "Ver mis fotos": línea de tiempo por mes con miniaturas', (t) async {
    await boot(t);
    await t.tap(find.byKey(const Key('btnOpenGallery')));
    await settle(t);
    expect(find.text('Mis fotos'), findsOneWidget);
    expect(find.textContaining('4 fotos y videos'), findsOneWidget);
    expect(find.text('Marzo 2024'), findsOneWidget);
    expect(find.text('Diciembre 2023'), findsOneWidget);
    expect(find.byKey(const Key('galleryTile_navidad.jpg')), findsOneWidget);
    expect(find.byKey(const Key('galleryTile_clip.mp4')), findsOneWidget);
    // miniaturas generadas en la carpeta del programa
    await settle(t, 60);
    final thumbs = Directory(p.join(tmp.path, '.galeria-infinite', 'miniaturas'));
    expect(thumbs.existsSync() && thumbs.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.jpg')).length >= 3, isTrue, reason: '3 fotos (+ el video con el motor de Windows)');
    await shutdown(t);
  });

  testWidgets('visor: abrir, flechas, teclado, zoom, info, abrir con y mostrar en carpeta', (t) async {
    await boot(t);
    await t.tap(find.byKey(const Key('btnOpenGallery')));
    await settle(t);
    await t.tap(find.byKey(const Key('galleryTile_IMG_20240311_111111.jpg')));
    await settle(t, 15);
    expect(find.byKey(const Key('viewerImage')), findsOneWidget);
    expect(find.text('IMG_20240311_111111.jpg'), findsOneWidget);
    expect(find.text('1 / 4'), findsOneWidget);
    expect(find.byKey(const Key('btnViewerPrev')), findsNothing, reason: 'es la primera');
    // Siguiente con botón
    await t.tap(find.byKey(const Key('btnViewerNext')));
    await settle(t, 10);
    expect(find.text('2 / 4'), findsOneWidget);
    expect(find.text('IMG_20240310_101010.jpg'), findsOneWidget);
    // Siguiente con teclado
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t, 10);
    expect(find.text('3 / 4'), findsOneWidget);
    // Anterior con teclado
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(t, 10);
    expect(find.text('2 / 4'), findsOneWidget);
    // Zoom
    await t.tap(find.byKey(const Key('btnZoomIn')));
    await t.tap(find.byKey(const Key('btnZoomOut')));
    await settle(t, 5);
    // Info
    expect(find.byKey(const Key('viewerInfo')), findsOneWidget);
    expect(find.textContaining('10 de Marzo de 2024'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnViewerInfo')));
    await settle(t, 5);
    expect(find.byKey(const Key('viewerInfo')), findsNothing);
    // Abrir con / mostrar en carpeta
    await t.tap(find.byKey(const Key('btnViewerOpenWith')));
    await t.tap(find.byKey(const Key('btnViewerReveal')));
    await settle(t, 5);
    expect(launched, ['open:IMG_20240310_101010.jpg', 'reveal:IMG_20240310_101010.jpg']);
    // El video es el 3.º (orden por fecha): reproducir
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t, 10);
    expect(find.text('3 / 4'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnViewerPlay')));
    await settle(t, 5);
    expect(launched.last, 'open:clip.mp4');
    // Último elemento: no hay flecha "siguiente"
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t, 10);
    expect(find.text('4 / 4'), findsOneWidget);
    expect(find.byKey(const Key('btnViewerNext')), findsNothing, reason: 'es la última');
    // Cerrar con Esc
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 10);
    expect(find.byKey(const Key('viewerImage')), findsNothing);
    expect(find.text('Mis fotos'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('álbumes: carpetas con portada; entrar y volver', (t) async {
    await boot(t);
    await t.tap(find.byKey(const Key('btnOpenGallery')));
    await settle(t);
    await t.tap(find.text('Álbumes'));
    await settle(t);
    expect(find.byKey(const Key('album_2024/03-Marzo')), findsOneWidget);
    expect(find.byKey(const Key('album_2023/12-Diciembre')), findsOneWidget);
    expect(find.text('2 elementos'), findsNWidgets(2));
    await t.tap(find.byKey(const Key('album_2023/12-Diciembre')));
    await settle(t);
    expect(find.text('2023 / 12-Diciembre'), findsOneWidget);
    expect(find.textContaining('2 fotos y videos'), findsOneWidget);
    expect(find.byKey(const Key('galleryTile_navidad.jpg')), findsOneWidget);
    expect(find.byKey(const Key('galleryTile_IMG_20240310_101010.jpg')), findsNothing);
    // Abrir carpeta del álbum en el Explorador
    await t.tap(find.byKey(const Key('btnGalleryOpenFolder')));
    await settle(t, 3);
    expect(launched.last, 'open:12-Diciembre');
    // Volver a álbumes y luego a la pantalla principal
    await t.tap(find.byKey(const Key('btnGalleryBack')));
    await settle(t);
    expect(find.byKey(const Key('albumGrid')), findsOneWidget);
    await t.tap(find.byKey(const Key('btnGalleryBack')));
    await settle(t);
    expect(find.byKey(const Key('btnOpenGallery')), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('buscar por nombre y por carpeta; sin resultados', (t) async {
    await boot(t);
    await t.tap(find.byKey(const Key('btnOpenGallery')));
    await settle(t);
    await t.enterText(find.byKey(const Key('gallerySearch')), 'navidad');
    await settle(t, 5);
    expect(find.textContaining('1 fotos y videos'), findsOneWidget);
    await t.enterText(find.byKey(const Key('gallerySearch')), 'marzo');
    await settle(t, 5);
    expect(find.textContaining('2 fotos y videos'), findsOneWidget);
    await t.enterText(find.byKey(const Key('gallerySearch')), 'zzz-no-existe');
    await settle(t, 5);
    expect(find.textContaining('No hay fotos que coincidan'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('sin carpeta elegida: explica qué hacer', (t) async {
    await boot(t, withFolder: false);
    await t.tap(find.byKey(const Key('btnOpenGallery')));
    await settle(t, 5);
    expect(find.textContaining('Primero elige la carpeta'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('carpeta vacía: mensaje amable; "Actualizar" muestra fotos nuevas', (t) async {
    await boot(t, withFolder: false);
    late Directory empty;
    await t.runAsync(() async {
      empty = await Directory.systemTemp.createTemp('gi_empty');
      await controller.chooseDestination(empty.path);
    });
    await t.tap(find.byKey(const Key('btnOpenGallery')));
    await settle(t);
    expect(find.textContaining('Todavía no hay fotos'), findsOneWidget);
    await t.runAsync(() async {
      final f = File(p.join(empty.path, 'nueva.jpg'));
      final im = img.Image(width: 50, height: 50);
      await f.writeAsBytes(img.encodeJpg(im));
    });
    await t.tap(find.byKey(const Key('btnGalleryRefresh')));
    await settle(t);
    expect(find.byKey(const Key('galleryTile_nueva.jpg')), findsOneWidget);
    await t.runAsync(() async {
      try {
        await empty.delete(recursive: true);
      } catch (_) {}
    });
    await shutdown(t);
  });

  testWidgets('filtro por ubicación: "Google Fotos" abre Mis fotos de Google', (t) async {
    await boot(t);
    await t.tap(find.byKey(const Key('btnOpenGallery')));
    await settle(t);
    await t.tap(find.byKey(const Key('tabGoogle')));
    await settle(t);
    expect(find.text('Mis fotos de Google'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnCloudBack')));
    await settle(t);
    expect(find.text('Mis fotos'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('pestañas de la ventana principal: Inicio · Galería · Google Fotos · Limpieza', (t) async {
    await boot(t);
    expect(find.byKey(const Key('btnStart')), findsOneWidget);
    await t.tap(find.byKey(const Key('btnOpenGallery')));
    await settle(t);
    expect(find.text('Mis fotos'), findsOneWidget);
    expect(find.byKey(const Key('galleryTile_navidad.jpg')), findsOneWidget);
    await t.tap(find.byKey(const Key('tabGoogle')));
    await settle(t);
    expect(find.text('Mis fotos de Google'), findsOneWidget);
    await t.tap(find.byKey(const Key('tabCleanup')));
    await settle(t);
    expect(find.text('Asistente de limpieza'), findsWidgets);
    expect(find.byKey(const Key('btnCleanupScan')), findsOneWidget);
    // "Volver" regresa a la pestaña anterior
    await t.tap(find.byKey(const Key('btnCleanupBack')));
    await settle(t);
    expect(find.text('Mis fotos de Google'), findsOneWidget);
    await t.tap(find.byKey(const Key('tabHome')));
    await settle(t);
    expect(find.byKey(const Key('btnStart')), findsOneWidget);
    // La galería conserva su estado al volver
    await t.tap(find.byKey(const Key('btnOpenGallery')));
    await settle(t, 5);
    expect(find.byKey(const Key('galleryTile_navidad.jpg')), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('filtros con metadatos: fotos, videos, cámara y ubicación', (t) async {
    await boot(t);
    await t.runAsync(() async {
      final im = img.Image(width: 80, height: 60);
      img.fill(im, color: img.ColorRgb8(10, 200, 120));
      im.exif.imageIfd['Make'] = img.IfdValueAscii('samsung');
      im.exif.imageIfd['Model'] = img.IfdValueAscii('Galaxy S23');
      im.exif.exifIfd['DateTimeOriginal'] = img.IfdValueAscii('2022:02:14 18:30:00');
      im.exif.gpsIfd.setGpsLocation(latitude: -12.12, longitude: -77.03);
      final f = File(p.join(tmp.path, '2022', '02-Febrero', 'playa.jpg'));
      await f.parent.create(recursive: true);
      await f.writeAsBytes(img.encodeJpg(im));
      // Volver a abrir la carpeta: lee en segundo plano los datos de las fotos nuevas.
      await controller.chooseDestination(tmp.path);
      for (var i = 0; i < 200 && controller.metadata?['2022/02-Febrero/playa.jpg']?.camera == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    });
    expect(controller.metadata!['2022/02-Febrero/playa.jpg']!.camera, 'Samsung Galaxy S23');
    await t.tap(find.byKey(const Key('btnOpenGallery')));
    await settle(t);
    // La fecha sale del EXIF (14 de febrero de 2022), no de cuándo se copió el archivo.
    expect(find.text('Febrero 2022'), findsOneWidget);
    await t.tap(find.byKey(const Key('filterVideos')));
    await settle(t, 5);
    expect(find.byKey(const Key('galleryTile_clip.mp4')), findsOneWidget);
    expect(find.byKey(const Key('galleryTile_navidad.jpg')), findsNothing);
    await t.tap(find.byKey(const Key('filterPhotos')));
    await settle(t, 5);
    expect(find.byKey(const Key('galleryTile_clip.mp4')), findsNothing);
    expect(find.byKey(const Key('galleryTile_navidad.jpg')), findsOneWidget);
    await t.tap(find.byKey(const Key('filterAll')));
    await t.tap(find.byKey(const Key('filterPlaces')));
    await settle(t, 5);
    expect(find.byKey(const Key('galleryTile_playa.jpg')), findsOneWidget);
    expect(find.byKey(const Key('galleryTile_navidad.jpg')), findsNothing);
    await t.tap(find.byKey(const Key('filterPlaces')));
    await t.tap(find.byKey(const Key('filterCamera')));
    await settle(t, 5);
    await t.tap(find.byKey(const Key('camera_Samsung Galaxy S23')));
    await settle(t, 5);
    expect(find.byKey(const Key('galleryTile_playa.jpg')), findsOneWidget);
    expect(find.byKey(const Key('galleryTile_navidad.jpg')), findsNothing);
    // Buscar por cámara también funciona
    await t.tap(find.byKey(const Key('galleryTile_playa.jpg')));
    await settle(t, 10);
    expect(find.byKey(const Key('viewerCamera')), findsOneWidget);
    expect(find.byKey(const Key('viewerPlace')), findsOneWidget);
    expect(find.text('80 × 60 px'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 5);
    await shutdown(t);
  });
}
