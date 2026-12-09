import 'dart:async';
import 'dart:io';

import 'package:aves/sync/gi_style.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:gi_core/gi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Versión de Inf Gallery (se compara con la última publicada en GitHub).
const String kGiVersion = '1.7.4';

enum GiUpdateState { idle, checking, upToDate, available, downloading, readyToInstall, error }

/// Busca e instala actualizaciones de la app desde GitHub.
class GiUpdates extends ChangeNotifier {
  GiUpdates._();
  static final GiUpdates instance = GiUpdates._();

  /// Para pruebas.
  UpdateChecker Function() checkerFactory = () => UpdateChecker();

  final AppVersion current = AppVersion.tryParse(kGiVersion)!;
  GiUpdateState state = GiUpdateState.idle;
  ReleaseInfo? latest;
  String? error;
  double progress = 0;
  bool _dismissedThisSession = false;
  bool _promptOpen = false;

  static const _kSnooze = 'gi_update_snooze_until';

  Future<DateTime?> _snoozeUntil() async {
    final ms = (await SharedPreferences.getInstance()).getInt(_kSnooze);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Al abrir la app: solo avisa si corresponde.
  Future<void> checkOnStartup(GlobalKey<NavigatorState> navigatorKey) async {
    await _check();
    final notify = UpdatePolicy.shouldNotify(current: current, latest: latest, dismissedThisSession: _dismissedThisSession, snoozeUntil: await _snoozeUntil());
    final ctx = navigatorKey.currentContext;
    if (notify && ctx != null && ctx.mounted) await showPrompt(ctx);
  }

  /// Botón "Buscar actualizaciones": siempre informa.
  Future<void> checkNow(BuildContext context) async {
    await _check();
    if (!context.mounted) return;
    if (state == GiUpdateState.available) {
      await showPrompt(context);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(state == GiUpdateState.upToDate ? 'Tienes la última versión ($current) ✓' : (error ?? 'No se pudo revisar')),
      ));
    }
  }

  Future<void> _check() async {
    if (state == GiUpdateState.checking || state == GiUpdateState.downloading) return;
    state = GiUpdateState.checking;
    error = null;
    notifyListeners();
    final c = checkerFactory();
    try {
      latest = await c.latest();
      state = latest != null && latest!.version > current ? GiUpdateState.available : GiUpdateState.upToDate;
    } catch (e) {
      state = GiUpdateState.error;
      error = '$e';
    } finally {
      c.close();
      notifyListeners();
    }
  }

  Future<void> remindTomorrow() async {
    await (await SharedPreferences.getInstance()).setInt(_kSnooze, UpdatePolicy.tomorrow().millisecondsSinceEpoch);
  }

  void remindNextLaunch() => _dismissedThisSession = true;

  Future<String> _abiTarget() async {
    try {
      final abis = (await DeviceInfoPlugin().androidInfo).supportedAbis;
      return abis.contains('arm64-v8a') ? 'android-arm64' : 'android-armv7';
    } catch (_) {
      return 'android-arm64';
    }
  }

  /// Descarga verificada (SHA-256) y abre el instalador de Android.
  Future<void> updateNow(BuildContext context) async {
    final rel = latest;
    if (rel == null) return;
    final asset = rel.assetFor(await _abiTarget()) ?? rel.assetFor('android-arm64');
    if (asset == null) {
      error = 'Esta versión no trae APK para tu celular';
      state = GiUpdateState.error;
      notifyListeners();
      return;
    }
    state = GiUpdateState.downloading;
    progress = 0;
    notifyListeners();
    final c = checkerFactory();
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
      final file = await c.download(rel, asset, File('${dir.path}/${asset.name}'), onProgress: (got, total) {
        final next = total > 0 ? got / total : 0.0;
        if (next - progress > 0.01 || next >= 1) {
          progress = next;
          notifyListeners();
        }
      });
      state = GiUpdateState.readyToInstall;
      notifyListeners();
      (await SharedPreferences.getInstance()).remove(_kSnooze);
      final r = await SyncNative.installApk(file.path);
      if (r == 'needs_permission' && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          duration: Duration(seconds: 8),
          content: Text('Activa "Permitir de esta fuente" para Inf Gallery y vuelve a pulsar Actualizar.'),
        ));
      }
    } catch (e) {
      state = GiUpdateState.error;
      error = '$e';
      notifyListeners();
    } finally {
      c.close();
    }
  }

  Future<void> showPrompt(BuildContext context) async {
    if (_promptOpen || latest == null) return;
    _promptOpen = true;
    final rel = latest!;
    final notes = rel.notes.trim();
    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        key: const Key('giUpdatePrompt'),
        icon: const Icon(Icons.system_update_rounded, size: 40),
        title: Text('¡Nueva versión ${rel.version}!'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Tienes la $current. Se descarga desde GitHub, se verifica y se instala encima: no pierdes fotos ni ajustes.'),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(notes.length > 900 ? '${notes.substring(0, 900)}…' : notes, style: const TextStyle(fontSize: 13)),
            ],
          ]),
        ),
        actionsOverflowDirection: VerticalDirection.up,
        actionsOverflowButtonSpacing: 4,
        actions: [
          TextButton(key: const Key('giBtnRemindNext'), onPressed: () => Navigator.pop(ctx, 'next'), child: const Text('Recordar al volver a abrir')),
          TextButton(key: const Key('giBtnRemindTomorrow'), onPressed: () => Navigator.pop(ctx, 'tomorrow'), child: const Text('Recordar mañana')),
          FilledButton(key: const Key('giBtnUpdateNow'), onPressed: () => Navigator.pop(ctx, 'now'), child: const Text('Actualizar ahora')),
        ],
      ),
    );
    _promptOpen = false;
    switch (choice) {
      case 'now':
        if (context.mounted) await updateNow(context);
      case 'tomorrow':
        await remindTomorrow();
      default:
        remindNextLaunch();
    }
  }
}

/// Fila "Actualizaciones" para la pantalla de sincronización.
class GiUpdateTile extends StatelessWidget {
  const GiUpdateTile({super.key});

  @override
  Widget build(BuildContext context) {
    final u = GiUpdates.instance;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        final status = switch (u.state) {
          GiUpdateState.checking => 'Buscando…',
          GiUpdateState.upToDate => 'Tienes la última versión ✓',
          GiUpdateState.available => 'Nueva versión disponible: ${u.latest?.version}',
          GiUpdateState.downloading => 'Descargando… ${(u.progress * 100).toStringAsFixed(0)}%',
          GiUpdateState.readyToInstall => 'Abriendo el instalador…',
          GiUpdateState.error => u.error ?? 'Error',
          GiUpdateState.idle => 'Se revisa sola al abrir la app',
        };
        final ok = u.state == GiUpdateState.upToDate;
        return Card(
          elevation: 0,
          margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
          color: giCardColor(context),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            leading: const GiIconBadge(icon: Icons.system_update_alt_rounded, gradient: GiColors.gradient),
            title: const Text('Actualizaciones', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
            subtitle: Text.rich(
              TextSpan(children: [
                TextSpan(text: 'Inf Gallery ${u.current} · '),
                TextSpan(text: status, style: TextStyle(color: ok ? GiColors.green : null, fontWeight: ok ? FontWeight.w600 : null)),
              ]),
              key: const Key('giUpdateStatus'),
            ),
            trailing: u.state == GiUpdateState.downloading
                ? SizedBox(width: 32, height: 32, child: CircularProgressIndicator(value: u.progress))
                : u.state == GiUpdateState.available
                    ? FilledButton(key: const Key('giBtnTileUpdate'), onPressed: () => u.updateNow(context), child: const Text('Actualizar'))
                    : FilledButton.tonal(
                        key: const Key('giBtnCheckUpdates'),
                        onPressed: u.state == GiUpdateState.checking ? null : () => u.checkNow(context),
                        child: const Text('Buscar'),
                      ),
          ),
        );
      },
    );
  }
}
