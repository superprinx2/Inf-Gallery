import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'google/google_photos_source.dart';
import 'google/google_drive_source.dart';
import 'services/app_controller.dart';
import 'services/desktop_shell.dart';
import 'services/firewall_helper.dart';
import 'services/update_controller.dart';
import 'ui/update_dialogs.dart';
import 'ui/home_page.dart';
import 'ui/theme.dart';

/// Si el archivo de ajustes está dañado (p. ej. por un corte de luz), lo aparta
/// y arranca con ajustes nuevos en vez de quedarse congelado.
Future<SharedPreferences> _loadPrefsSafely() async {
  // El plugin no informa el error de un archivo dañado (se queda esperando),
  // así que se valida antes de cargarlo.
  final appData = Platform.environment['APPDATA'];
  if (appData != null) {
    final f = File('$appData/com.galeriainfinite/galeria_infinite_pc/shared_preferences.json');
    try {
      if (await f.exists()) {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is! Map) throw const FormatException('no es un objeto');
      }
    } catch (_) {
      try {
        await f.rename('${f.path}.danado-${DateTime.now().millisecondsSinceEpoch}');
      } catch (_) {}
    }
  }
  return SharedPreferences.getInstance();
}

class PrefsSettings implements SettingsStore {
  final SharedPreferences prefs;
  PrefsSettings(this.prefs);
  @override
  String? getString(String key) => prefs.getString(key);
  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, value);
    }
  }
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  late final AppController controller;
  final shell = DesktopShell(onQuit: () => controller.dispose());

  // Si ya está abierto (por ejemplo, en la bandeja), solo se muestra esa ventana.
  if (!await shell.ensureSingleInstance()) exit(0);

  await shell.init(startHidden: args.contains('--minimized'), iconPath: 'assets/app_icon.ico');

  final prefs = await _loadPrefsSafely();
  final settings = PrefsSettings(prefs);
  LearnedAction? learned;
  try {
    final raw = settings.getString('learnedPurge');
    if (raw != null) learned = LearnedAction.fromJson(jsonDecode(raw));
  } catch (_) {}
  controller = AppController(
    settings: settings,
    google: GooglePhotosConnector(learnedPurge: learned),
    drive: GoogleDriveSource(),
    autoStartReader: DesktopShell.isAutoStartEnabled,
    autoStartWriter: DesktopShell.setAutoStart,
    firewallChecker: FirewallHelper.hasRule,
    firewallFixer: FirewallHelper.addRule,
  );
  unawaited(controller.init());

  final updates = UpdateController(
    settings: settings,
    runInstaller: (installer) async {
      // Instalación silenciosa; el instalador vuelve a abrir el programa al terminar.
      await Process.start(installer.path, ['/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CLOSEAPPLICATIONS'], mode: ProcessStartMode.detached);
      await shell.quit();
    },
  );
  Timer(const Duration(seconds: 4), () => updates.checkOnStartup());

  FlutterError.onError = (details) => FlutterError.presentError(details);
  runApp(GaleriaInfiniteApp(controller: controller, updates: updates));
}

class GaleriaInfiniteApp extends StatelessWidget {
  final AppController controller;
  final FolderPicker? pickFolder;
  final FolderOpener? openFolder;
  final UpdateController? updates;

  const GaleriaInfiniteApp({super.key, required this.controller, this.pickFolder, this.openFolder, this.updates});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Inf Gallery',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: UpdatePromptHost(
        updates: updates,
        child: HomePage(
          updates: updates,
          controller: controller,
          pickFolder: pickFolder ?? () => getDirectoryPath(confirmButtonText: 'Usar esta carpeta'),
          openFolder: openFolder ?? openInExplorer,
        ),
      ),
    );
  }
}
