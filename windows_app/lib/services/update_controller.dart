import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;

import '../version.dart';
import 'app_controller.dart' show SettingsStore;

enum UpdateState { idle, checking, upToDate, available, downloading, installing, error }

/// Busca actualizaciones del programa en GitHub, avisa y las instala.
class UpdateController extends ChangeNotifier {
  final SettingsStore settings;
  final UpdateChecker Function() checkerFactory;
  final Future<void> Function(File installer) runInstaller;
  final AppVersion current;

  UpdateController({
    required this.settings,
    required this.runInstaller,
    UpdateChecker Function()? checkerFactory,
    AppVersion? current,
  })  : checkerFactory = checkerFactory ?? (() => UpdateChecker()),
        current = current ?? AppVersion.tryParse(kAppVersion)!;

  UpdateState state = UpdateState.idle;
  ReleaseInfo? latest;
  String? error;
  double progress = 0;
  bool _dismissedThisSession = false;

  /// true cuando hay que mostrar el aviso "Hay una actualización".
  bool showPrompt = false;

  DateTime? get snoozeUntil {
    final ms = int.tryParse(settings.getString('updateSnoozeUntil') ?? '');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Al abrir el programa: avisa solo si corresponde (respeta "recordar mañana").
  Future<void> checkOnStartup() => _check(manual: false);

  /// Botón "Buscar actualizaciones" de Ajustes: siempre informa el resultado.
  Future<void> checkNow() => _check(manual: true);

  Future<void> _check({required bool manual}) async {
    if (state == UpdateState.checking || state == UpdateState.downloading) return;
    state = UpdateState.checking;
    error = null;
    notifyListeners();
    final c = checkerFactory();
    try {
      latest = await c.latest();
      final newer = latest != null && latest!.version > current;
      state = newer ? UpdateState.available : UpdateState.upToDate;
      showPrompt = manual ? newer : UpdatePolicy.shouldNotify(current: current, latest: latest, dismissedThisSession: _dismissedThisSession, snoozeUntil: snoozeUntil);
    } catch (e) {
      state = UpdateState.error;
      error = '$e';
      showPrompt = false;
    } finally {
      c.close();
      notifyListeners();
    }
  }

  /// "Recordar mañana".
  Future<void> remindTomorrow() async {
    showPrompt = false;
    await settings.setString('updateSnoozeUntil', '${UpdatePolicy.tomorrow().millisecondsSinceEpoch}');
    notifyListeners();
  }

  /// "Recordar al volver a abrir": no molesta más en esta sesión.
  void remindNextLaunch() {
    showPrompt = false;
    _dismissedThisSession = true;
    notifyListeners();
  }

  /// Descarga el instalador verificado y lo ejecuta.
  Future<void> updateNow() async {
    final rel = latest;
    final asset = rel?.assetFor('windows');
    if (rel == null || asset == null) {
      error = 'Esta versión no tiene instalador para Windows';
      state = UpdateState.error;
      notifyListeners();
      return;
    }
    showPrompt = false;
    state = UpdateState.downloading;
    progress = 0;
    notifyListeners();
    final c = checkerFactory();
    try {
      final target = File(p.join(Directory.systemTemp.path, 'GaleriaInfinite-Update', asset.name));
      final file = await c.download(rel, asset, target, onProgress: (got, total) {
        final next = total > 0 ? got / total : 0.0;
        if (next - progress > 0.01 || next >= 1) {
          progress = next;
          notifyListeners();
        }
      });
      state = UpdateState.installing;
      notifyListeners();
      await settings.setString('updateSnoozeUntil', null);
      await runInstaller(file);
    } catch (e) {
      state = UpdateState.error;
      error = '$e';
      notifyListeners();
    } finally {
      c.close();
    }
  }
}
