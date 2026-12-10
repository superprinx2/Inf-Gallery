import 'dart:io';

import 'package:aves/sync/gi_filters.dart';
import 'package:aves/sync/pc_photos_page.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gi_core/gi_core.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'sync_page_test.dart' show FakePc;

void main() {
  late Directory pcDir, cacheDir;
  late FakePc pc;
  late SyncServer server;
  late int port;

  Future<void> waitUntil(WidgetTester t, bool Function() cond, {int max = 300}) async {
    for (var i = 0; i < max && !cond(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 30));
    }
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> boot(WidgetTester t, {bool serverOn = true}) async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 2.5;
    addTearDown(t.view.resetPhysicalSize);
    await t.runAsync(() async {
      pcDir = await Directory.systemTemp.createTemp('gi_pc');
      cacheDir = await Directory.systemTemp.createTemp('gi_cache');
      PcPhotoCache.instance.baseDirProvider = () async => cacheDir;
      // Fotos en la laptop
      final pic = img.Image(width: 600, height: 400);
      img.fill(pic, color: img.ColorRgb8(255, 80, 150));
      await Directory(p.join(pcDir.path, '2023', '06-Junio')).create(recursive: true);
      final f1 = File(p.join(pcDir.path, '2023', '06-Junio', 'playa.jpg'))..writeAsBytesSync(img.encodeJpg(pic));
      await f1.setLastModified(DateTime(2023, 6, 15));
      final v = File(p.join(pcDir.path, '2023', '06-Junio', 'video.mp4'))..writeAsBytesSync([0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, ...List.filled(500, 7)]);
      await v.setLastModified(DateTime(2023, 6, 16));
      pc = FakePc()..destination = DestinationLayout(pcDir.path, FolderLayout.yearMonth);
      pc.ledger = await Ledger.open(pcDir.path);
      pc.library = LibraryIndex(pcDir.path, maxAge: Duration.zero);
      pc.thumbnails = ThumbnailService(pcDir.path);
      server = SyncServer(pc);
      port = await server.start(port: 0, discovery: false);
      await SyncController.instance.forget(); // sin clientes de pruebas anteriores
      SyncController.instance.pairing = PairingInfo(pcName: pc.pcName, hosts: ['127.0.0.1'], port: port, token: pc.token);
      if (!serverOn) await server.stop();
    });
    await t.pumpWidget(MaterialApp(home: GiPcPhotosPage(controller: SyncController.instance)));
  }

  Future<void> shutdown(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async {
      await server.stop();
      await pc.ledger?.close();
      SyncController.instance.pairing = null;
      for (final d in [pcDir, cacheDir]) {
        try {
          await d.delete(recursive: true);
        } catch (_) {}
      }
    });
  }

  testWidgets('conectado: muestra las fotos de la laptop agrupadas por mes, con miniaturas', (t) async {
    await boot(t);
    await waitUntil(t, () => find.textContaining('Conectado a').evaluate().isNotEmpty);
    expect(find.textContaining('2 fotos y videos'), findsOneWidget);
    expect(find.text('Junio 2023'), findsOneWidget);
    expect(find.byKey(const Key('pcThumb_playa.jpg')), findsOneWidget);
    expect(find.byKey(const Key('pcThumb_video.mp4')), findsOneWidget);
    // La miniatura se descargó a la caché del celular
    await waitUntil(t, () => Directory(p.join(cacheDir.path, 'thumbs')).existsSync() && Directory(p.join(cacheDir.path, 'thumbs')).listSync().any((e) => e.path.endsWith('.jpg')));
    expect(Directory(p.join(cacheDir.path, 'thumbs')).listSync().where((e) => e.path.endsWith('.jpg')).length, 1);
    expect(File(p.join(cacheDir.path, 'biblioteca.json')).existsSync(), isTrue);
    // Abrir la foto en el visor
    await t.tap(find.byKey(const Key('pcThumb_playa.jpg')));
    await waitUntil(t, () => find.byType(InteractiveViewer).evaluate().isNotEmpty, max: 600);
    // Se ve con la vista grande (rápida), no bajando el original
    expect(Directory(p.join(cacheDir.path, 'preview')).listSync().where((e) => e.path.endsWith('.jpg')).length, 1);
    expect(find.byKey(const Key('btnPcOriginal')), findsOneWidget);
    expect(find.text('playa.jpg'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    // Deslizar al video
    // El video es más reciente: está antes (a la izquierda) de la foto.
    await t.drag(find.byType(PageView), const Offset(900, 0));
    await waitUntil(t, () => false, max: 10);
    expect(find.byKey(const Key('btnPlayPcVideo')), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('filtros: fotos, videos, favoritos y fecha; visor a pantalla completa', (t) async {
    GiPcFavorites.instance.resetForTest();
    await boot(t);
    t.view.padding = const FakeViewPadding(bottom: 120); // botones de Android
    t.view.viewPadding = const FakeViewPadding(bottom: 120);
    addTearDown(t.view.resetPadding);
    addTearDown(t.view.resetViewPadding);
    await waitUntil(t, () => find.byKey(const Key('pcThumb_playa.jpg')).evaluate().isNotEmpty);
    expect(find.byKey(const Key('giFilterBar')), findsOneWidget);
    // Solo videos
    await t.ensureVisible(find.byKey(const Key('filterVideos')));
    await t.pump();
    await t.tap(find.byKey(const Key('filterVideos')));
    await t.pump();
    expect(find.byKey(const Key('pcThumb_playa.jpg')), findsNothing);
    expect(find.byKey(const Key('pcThumb_video.mp4')), findsOneWidget);
    // Solo fotos
    await t.ensureVisible(find.byKey(const Key('filterPhotos')));
    await t.pump();
    await t.tap(find.byKey(const Key('filterPhotos')));
    await t.pump();
    expect(find.byKey(const Key('pcThumb_playa.jpg')), findsOneWidget);
    expect(find.byKey(const Key('pcThumb_video.mp4')), findsNothing);
    // Abrir: pantalla completa (sin barras); un toque las muestra
    await t.tap(find.byKey(const Key('pcThumb_playa.jpg')));
    await waitUntil(t, () => find.byKey(const Key('btnPcOriginal')).evaluate().isNotEmpty, max: 600);
    final bar = t.widget<AnimatedOpacity>(find.ancestor(of: find.byKey(const Key('giFullscreenBar')), matching: find.byType(AnimatedOpacity)));
    expect(bar.opacity, 0, reason: 'se abre a pantalla completa');
    // "Original" queda por encima de los botones de Android
    final screenH = t.view.physicalSize.height / t.view.devicePixelRatio;
    final btnBottom = t.getBottomLeft(find.byKey(const Key('btnPcOriginal'))).dy;
    expect(screenH - btnBottom, greaterThanOrEqualTo(120 / t.view.devicePixelRatio), reason: 'no queda tapado');
    await t.tapAt(t.getCenter(find.byType(PageView)));
    await t.pump(const Duration(milliseconds: 300));
    expect(t.widget<AnimatedOpacity>(find.ancestor(of: find.byKey(const Key('giFullscreenBar')), matching: find.byType(AnimatedOpacity))).opacity, 1);
    // Marcar como favorita
    await t.tap(find.byKey(const Key('btnPcFavorite')));
    await t.pump();
    expect(GiPcFavorites.instance.isFavorite(PcPhotoCacheTestIds.first(t)), isTrue);
    await t.pageBack();
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    // Favoritos (y todo tipo)
    await t.ensureVisible(find.byKey(const Key('filterAll')));
    await t.pump();
    await t.tap(find.byKey(const Key('filterAll')));
    await t.pump();
    expect(find.byKey(const Key('pcThumb_video.mp4')), findsOneWidget);
    await t.ensureVisible(find.byKey(const Key('filterFavorites')));
    await t.pump();
    await t.tap(find.byKey(const Key('filterFavorites')));
    await t.pump();
    expect(find.byKey(const Key('pcThumb_playa.jpg')), findsOneWidget);
    expect(find.byKey(const Key('pcThumb_video.mp4')), findsNothing);
    // Fecha: un mes sin fotos de la lista no aparece; junio 2023 sí
    await t.ensureVisible(find.byKey(const Key('filterFavorites')));
    await t.pump();
    await t.tap(find.byKey(const Key('filterFavorites')));
    await t.pump();
    await t.ensureVisible(find.byKey(const Key('filterDate')));
    await t.pump();
    await t.tap(find.byKey(const Key('filterDate')));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('dateMonth_2023_6')), findsOneWidget);
    expect(find.byKey(const Key('dateMonth_2023_1')), findsNothing);
    await t.tap(find.byKey(const Key('dateMonth_2023_6')));
    await t.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.text('Junio 2023'), findsWidgets);
    expect(find.byKey(const Key('pcThumb_video.mp4')), findsOneWidget);
    await t.ensureVisible(find.byKey(const Key('filterClear')));
    await t.pump();
    await t.tap(find.byKey(const Key('filterClear')));
    await t.pump();
    expect(find.byKey(const Key('filterClear')), findsNothing);
    await shutdown(t);
  });

  test('filtro: combina tipo, favoritos y fecha', () {
    const f = GiFilter(kind: GiKind.video, favorites: true, year: 2023, month: 6);
    expect(f.matches(isVideo: true, favorite: true, date: DateTime(2023, 6, 2)), isTrue);
    expect(f.matches(isVideo: false, favorite: true, date: DateTime(2023, 6, 2)), isFalse);
    expect(f.matches(isVideo: true, favorite: false, date: DateTime(2023, 6, 2)), isFalse);
    expect(f.matches(isVideo: true, favorite: true, date: DateTime(2023, 7, 2)), isFalse);
    expect(f.matches(isVideo: true, favorite: true, date: null), isFalse);
    expect(const GiFilter(year: 2023).matches(isVideo: false, favorite: false, date: DateTime(2023, 12)), isTrue);
    expect(f.copyWith(year: () => 2024).month, isNull, reason: 'cambiar de año quita el mes');
    expect(GiFilter.none.isEmpty, isTrue);
  });

  testWidgets('sin conexión: muestra lo guardado en caché y avisa', (t) async {
    // 1) Primera visita con la laptop encendida (llena la caché)
    await boot(t);
    await waitUntil(t, () => find.textContaining('Conectado a').evaluate().isNotEmpty);
    await waitUntil(t, () => Directory(p.join(cacheDir.path, 'thumbs')).existsSync() && Directory(p.join(cacheDir.path, 'thumbs')).listSync().any((e) => e.path.endsWith('.jpg')));
    await t.pumpWidget(const SizedBox());
    // 2) La laptop se apaga
    await t.runAsync(() => server.stop());
    await t.pumpWidget(MaterialApp(home: GiPcPhotosPage(controller: SyncController.instance)));
    await waitUntil(t, () => find.textContaining('mostrando lo guardado').evaluate().isNotEmpty, max: 900);
    expect(find.textContaining('mostrando lo guardado'), findsOneWidget);
    expect(find.byKey(const Key('pcThumb_playa.jpg')), findsOneWidget, reason: 'la lista viene de la caché');
    // Abrir una foto no guardada completa → muestra miniatura y aviso, sin colgarse
    await t.tap(find.byKey(const Key('pcThumb_playa.jpg')));
    await waitUntil(t, () => find.byKey(const Key('pcViewerError')).evaluate().isNotEmpty, max: 600);
    if (find.byKey(const Key('pcViewerError')).evaluate().isEmpty) {
      debugPrint('DBG textos: ${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).toList()}');
    }
    expect(find.textContaining('no está guardada'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('borrar caché pide confirmación y libera espacio', (t) async {
    await boot(t);
    await waitUntil(t, () => find.textContaining('Conectado a').evaluate().isNotEmpty);
    await t.tap(find.byKey(const Key('btnClearCache')));
    await waitUntil(t, () => find.byKey(const Key('btnConfirmClearCache')).evaluate().isNotEmpty);
    await t.tap(find.byKey(const Key('btnConfirmClearCache')));
    await waitUntil(t, () => find.textContaining('Caché borrada').evaluate().isNotEmpty);
    expect(File(p.join(cacheDir.path, 'biblioteca.json')).existsSync(), isFalse);
    expect(Directory(p.join(cacheDir.path, 'full')).existsSync(), isFalse);
    await shutdown(t);
  });

  testWidgets('sin laptop vinculada: explica qué hacer', (t) async {
    await boot(t);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => SyncController.instance.forget());
    await t.pumpWidget(MaterialApp(home: GiPcPhotosPage(controller: SyncController.instance)));
    await waitUntil(t, () => find.textContaining('vincula tu laptop').evaluate().isNotEmpty);
    expect(find.textContaining('vincula tu laptop'), findsOneWidget);
    await shutdown(t);
  });
}



/// Id de la foto de la playa en la laptop (el único favorito del test).
class PcPhotoCacheTestIds {
  static String first(WidgetTester t) {
    final ids = GiPcFavorites.instance;
    // El id lo da la laptop; basta con que haya exactamente un favorito.
    return ids.debugIds.single;
  }
}
