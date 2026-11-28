import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Integración con el escritorio de Windows:
/// * una sola instancia (abrirlo otra vez muestra la ventana existente),
/// * ventana ajustada a la pantalla (con su barra de título visible),
/// * icono en la bandeja (abajo a la derecha): la X oculta la ventana y solo
///   "Finalizar" del menú del icono cierra el programa,
/// * inicio automático con Windows (opcional).
class DesktopShell with TrayListener, WindowListener {
  static const int instancePort = 47819;
  static const _runKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const _runValue = 'GaleriaInfinite';

  final Future<void> Function() onQuit;
  ServerSocket? _instanceServer;
  bool _quitting = false;
  bool _hiddenHintShown = false;
  void Function(String message)? onNotice;

  DesktopShell({required this.onQuit});

  /// Devuelve false si ya hay otra instancia abierta (y le pide que se muestre).
  Future<bool> ensureSingleInstance() async {
    try {
      _instanceServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, instancePort);
      _instanceServer!.listen((client) {
        client.listen((data) {
          if (String.fromCharCodes(data).contains('show')) showWindow();
        }, onError: (_) {});
        client.close();
      });
      return true;
    } on SocketException {
      // Ya hay una instancia: pedirle que se muestre.
      try {
        final s = await Socket.connect(InternetAddress.loopbackIPv4, instancePort, timeout: const Duration(seconds: 2));
        s.write('show');
        await s.flush();
        await s.close();
      } catch (_) {}
      return false;
    }
  }

  /// Calcula un tamaño que entre en la pantalla (deja espacio para la barra de tareas).
  static Future<Size> fittedWindowSize({Size preferred = const Size(1320, 900)}) async {
    try {
      final d = await screenRetriever.getPrimaryDisplay();
      final visible = d.visibleSize ?? d.size;
      return Size(
        preferred.width.clamp(760, visible.width * 0.94).toDouble(),
        preferred.height.clamp(600, visible.height * 0.92).toDouble(),
      );
    } catch (_) {
      return const Size(1100, 720);
    }
  }

  Future<void> init({required bool startHidden, required String iconPath}) async {
    await windowManager.ensureInitialized();
    final size = await fittedWindowSize();
    await windowManager.waitUntilReadyToShow(
      WindowOptions(
        title: 'Inf Gallery',
        size: size,
        minimumSize: const Size(760, 600),
        center: true,
        titleBarStyle: TitleBarStyle.normal,
      ),
      () async {
        await windowManager.setPreventClose(true);
        if (!startHidden) {
          await windowManager.show();
          await windowManager.focus();
        }
      },
    );
    windowManager.addListener(this);
    trayManager.addListener(this);
    await trayManager.setIcon(iconPath);
    await trayManager.setToolTip('Inf Gallery — sincronizando tus fotos');
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'open', label: 'Abrir Inf Gallery'),
      MenuItem.separator(),
      MenuItem(key: 'quit', label: 'Finalizar'),
    ]));
  }

  Future<void> showWindow() async {
    if (await windowManager.isMinimized()) await windowManager.restore();
    await windowManager.show();
    await windowManager.focus();
  }

  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    try {
      await onQuit().timeout(const Duration(seconds: 8));
    } catch (_) {}
    try {
      await trayManager.destroy();
    } catch (_) {}
    await _instanceServer?.close();
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
    exit(0);
  }

  // ---- ventana
  @override
  void onWindowClose() async {
    if (_quitting) return;
    // La X no cierra: se oculta en la bandeja y sigue trabajando.
    await windowManager.hide();
    if (!_hiddenHintShown) {
      _hiddenHintShown = true;
      onNotice?.call('Inf Gallery sigue trabajando en la bandeja (abajo a la derecha).');
    }
  }

  // ---- bandeja
  @override
  void onTrayIconMouseDown() => showWindow();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'open':
        showWindow();
      case 'quit':
        quit();
    }
  }

  // ---- inicio con Windows
  static Future<bool> isAutoStartEnabled() async {
    if (!Platform.isWindows) return false;
    try {
      final r = await Process.run('reg', ['query', _runKey, '/v', _runValue]);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setAutoStart(bool enabled) async {
    if (!Platform.isWindows) return false;
    try {
      final ProcessResult r;
      if (enabled) {
        final exe = Platform.resolvedExecutable;
        r = await Process.run('reg', ['add', _runKey, '/v', _runValue, '/t', 'REG_SZ', '/d', '"$exe" --minimized', '/f']);
      } else {
        r = await Process.run('reg', ['delete', _runKey, '/v', _runValue, '/f']);
      }
      return r.exitCode == 0;
    } catch (e) {
      debugPrint('autostart: $e');
      return false;
    }
  }
}
