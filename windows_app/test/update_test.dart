import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:galeria_infinite_pc/main.dart';
import 'package:galeria_infinite_pc/services/app_controller.dart';
import 'package:galeria_infinite_pc/services/update_controller.dart';
import 'package:gi_core/gi_core.dart';

import 'app_test.dart' show FakeGoogle;

/// GitHub falso en la red local de la prueba.
Future<HttpServer> fakeGitHub(String tag, List<int> exe) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final ver = tag.substring(1);
  server.listen((req) async {
    final base = 'http://127.0.0.1:${server.port}';
    switch (req.uri.path) {
      case '/latest':
        req.response.write(jsonEncode({
          'tag_name': tag,
          'name': 'Inf Gallery $tag',
          'body': '- Bandeja del sistema\n- Fotos nuevas automáticas',
          'html_url': '$base/page',
          'assets': [
            {'name': 'GaleriaInfinite-Setup-$ver.exe', 'browser_download_url': '$base/exe', 'size': exe.length},
            {'name': 'SHA256SUMS.txt', 'browser_download_url': '$base/sums', 'size': 100},
          ],
        }));
      case '/exe':
        req.response.add(exe);
      case '/sums':
        req.response.write('${sha256.convert(exe)} *GaleriaInfinite-Setup-$ver.exe\n');
      default:
        req.response.statusCode = 404;
    }
    await req.response.close();
  });
  return server;
}

void main() {
  late HttpServer gh;
  late MemorySettings settings;
  late AppController controller;
  late UpdateController updates;
  File? installed;
  final exe = List<int>.generate(30000, (i) => i % 251);

  Future<void> boot(WidgetTester t, String tag) async {
    HttpOverrides.global = null;
    t.view.physicalSize = const Size(1400, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    installed = null;
    await t.runAsync(() async {
      gh = await fakeGitHub(tag, exe);
      settings = MemorySettings();
      controller = AppController(settings: settings, google: FakeGoogle(), enableDiscovery: false, preferredPort: 0);
      await controller.init();
      updates = UpdateController(
        settings: settings,
        current: const AppVersion(1, 1, 0),
        checkerFactory: () => UpdateChecker(apiOverride: Uri.parse('http://127.0.0.1:${gh.port}/latest'), webBase: Uri.parse('http://127.0.0.1:${gh.port}')),
        runInstaller: (f) async => installed = f,
      );
    });
    await t.pumpWidget(GaleriaInfiniteApp(controller: controller, updates: updates, pickFolder: () async => null, openFolder: (_) async {}));
    await t.pump();
  }

  Future<void> run(WidgetTester t, Future<void> Function() f) async {
    var done = false;
    f().whenComplete(() => done = true);
    for (var i = 0; i < 300 && !done; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 30));
    }
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> waitState(WidgetTester t, bool Function() cond) => run(t, () async {
        for (var i = 0; i < 500 && !cond(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });

  Future<void> shutdown(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    var done = false;
    controller.dispose().whenComplete(() => done = true);
    for (var i = 0; i < 200 && !done; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 50));
    }
    await t.runAsync(() => gh.close(force: true));
  }

  Future<void> openSettings(WidgetTester t) async {
    await t.tap(find.byKey(const Key('btnSettings')));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.ensureVisible(find.byKey(const Key('btnCheckUpdates')));
    await t.pump(const Duration(milliseconds: 200));
  }

  testWidgets('al abrir: aviso con novedades; "Recordar mañana" guarda la fecha', (t) async {
    await boot(t, 'v1.2.0');
    await run(t, updates.checkOnStartup);
    expect(find.byKey(const Key('updatePrompt')), findsOneWidget);
    expect(find.text('¡Nueva versión 1.2.0 disponible!'), findsOneWidget);
    expect(find.textContaining('Bandeja del sistema'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnRemindTomorrow')));
    await run(t, () async {});
    expect(find.byKey(const Key('updatePrompt')), findsNothing);
    expect(updates.snoozeUntil, UpdatePolicy.tomorrow());
    await run(t, updates.checkOnStartup);
    expect(find.byKey(const Key('updatePrompt')), findsNothing, reason: 'hoy ya no debe molestar');
    await shutdown(t);
  });

  testWidgets('"Recordar al volver a abrir": no vuelve a salir en esta sesión', (t) async {
    await boot(t, 'v1.2.0');
    await run(t, updates.checkOnStartup);
    await t.tap(find.byKey(const Key('btnRemindNextLaunch')));
    await run(t, () async {});
    expect(find.byKey(const Key('updatePrompt')), findsNothing);
    expect(updates.snoozeUntil, isNull);
    await run(t, updates.checkOnStartup);
    expect(find.byKey(const Key('updatePrompt')), findsNothing);
    await shutdown(t);
  });

  testWidgets('"Actualizar ahora": descarga verificada y ejecuta el instalador', (t) async {
    await boot(t, 'v1.2.0');
    await run(t, updates.checkOnStartup);
    await t.tap(find.byKey(const Key('btnUpdateNow')));
    await waitState(t, () => installed != null || updates.state == UpdateState.error);
    expect(updates.state, UpdateState.installing, reason: updates.error ?? '');
    expect(installed, isNotNull);
    expect(await t.runAsync(() => installed!.readAsBytes()), exe);
    expect(find.textContaining('Instalando la actualización'), findsOneWidget);
    await shutdown(t);
  });

  testWidgets('Ajustes → Buscar actualizaciones: al día', (t) async {
    await boot(t, 'v1.1.0');
    await openSettings(t);
    expect(find.text('Versión 1.1.0'), findsOneWidget);
    await t.tap(find.byKey(const Key('btnCheckUpdates')));
    await waitState(t, () => updates.state != UpdateState.checking && updates.state != UpdateState.idle);
    expect(find.text('Tienes la última versión ✓'), findsOneWidget);
    expect(find.byKey(const Key('updatePrompt')), findsNothing);
    await shutdown(t);
  });

  testWidgets('Ajustes → Buscar actualizaciones: informa aunque se haya pospuesto', (t) async {
    await boot(t, 'v2.0.0');
    await settings.setString('updateSnoozeUntil', '${DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch}');
    await openSettings(t);
    await t.tap(find.byKey(const Key('btnCheckUpdates')));
    await waitState(t, () => updates.state != UpdateState.checking && updates.state != UpdateState.idle);
    expect(updates.state, UpdateState.available);
    expect(find.byKey(const Key('updatePrompt')), findsOneWidget, reason: 'la búsqueda manual siempre informa');
    await t.tap(find.byKey(const Key('btnRemindNextLaunch')));
    await run(t, () async {});
    await shutdown(t);
  });

  testWidgets('sin internet: no molesta al abrir y explica el error', (t) async {
    await boot(t, 'v1.2.0');
    final offline = UpdateController(
      settings: settings,
      current: const AppVersion(1, 1, 0),
      checkerFactory: () => UpdateChecker(apiOverride: Uri.parse('http://127.0.0.1:1/latest'), webBase: Uri.parse('http://127.0.0.1:1')),
      runInstaller: (_) async {},
    );
    await run(t, offline.checkOnStartup);
    expect(offline.state, UpdateState.error);
    expect(offline.showPrompt, isFalse);
    expect(offline.error, contains('Sin conexión'));
    await shutdown(t);
  });
}
