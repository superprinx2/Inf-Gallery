import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'google/google_photos_source.dart';
import 'services/app_controller.dart';
import 'ui/home_page.dart';
import 'ui/theme.dart';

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

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();
  await windowManager.waitUntilReadyToShow(
    const WindowOptions(
      title: 'Galería Infinite',
      size: Size(1320, 900),
      minimumSize: Size(760, 640),
      center: true,
      backgroundColor: GiColors.bg,
    ),
    () async {
      await windowManager.show();
      await windowManager.focus();
    },
  );

  final prefs = await SharedPreferences.getInstance();
  final settings = PrefsSettings(prefs);
  LearnedAction? learned;
  try {
    final raw = settings.getString('learnedPurge');
    if (raw != null) learned = LearnedAction.fromJson(jsonDecode(raw));
  } catch (_) {}
  final controller = AppController(
      settings: settings, google: GooglePhotosConnector(learnedPurge: learned));
  unawaited(controller.init());

  FlutterError.onError = (details) => FlutterError.presentError(details);
  runApp(GaleriaInfiniteApp(controller: controller));
}

class GaleriaInfiniteApp extends StatelessWidget {
  final AppController controller;
  final FolderPicker? pickFolder;
  final FolderOpener? openFolder;

  const GaleriaInfiniteApp(
      {super.key, required this.controller, this.pickFolder, this.openFolder});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Galería Infinite',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: HomePage(
        controller: controller,
        pickFolder: pickFolder ??
            () => getDirectoryPath(confirmButtonText: 'Usar esta carpeta'),
        openFolder: openFolder ?? openInExplorer,
      ),
    );
  }
}
