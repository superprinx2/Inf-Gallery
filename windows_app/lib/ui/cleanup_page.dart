import 'package:flutter/material.dart';
import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;

import '../services/app_controller.dart';
import '../services/system_info.dart';
import 'home_page.dart' show HomeTabs, goBackFrom;
import 'theme.dart';

/// Asistente inteligente de limpieza: encuentra las fotos de Google Fotos que ya
/// están en la laptop y las borra de la nube, verificando cada copia antes.
class CleanupPage extends StatelessWidget {
  final AppController controller;
  /// Dentro de la pestaña "Limpieza" de la ventana principal.
  final bool embedded;
  const CleanupPage({super.key, required this.controller, this.embedded = false});

  void _snack(BuildContext context, String m, {bool error = false}) => giToast(context, m, error: error);

  Future<void> _confirmClean(BuildContext context, {required bool permanent}) async {
    final c = controller;
    final pr = c.cleanupProgress;
    final n = permanent ? pr.matched + pr.trashMatched : pr.matched;
    final bytes = permanent ? pr.matchedBytes + pr.trashBytes : pr.matchedBytes;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('confirmCleanup'),
        icon: Icon(permanent ? Icons.delete_forever_rounded : Icons.delete_outline_rounded, size: 40, color: permanent ? GiColors.red : GiColors.cyan),
        title: Text(permanent ? '¿Eliminar definitivamente $n foto(s) de Google Fotos?' : '¿Mover $n foto(s) a la papelera de Google Fotos?'),
        content: Text(permanent
            ? 'Todas tienen su copia en tu laptop. Antes de cada una, el asistente vuelve a comprobar que la copia está completa. '
                'Se liberan ${SystemInfo.formatBytes(bytes)} en Google y NO se podrán recuperar desde Google Fotos '
                '(${pr.trashMatched > 0 ? 'incluye ${pr.trashMatched} que ya estaban en la papelera' : 'tus copias siguen en la laptop'}).'
            : 'Todas tienen su copia en tu laptop. Antes de cada una, el asistente vuelve a comprobar que la copia está completa. '
                'Quedarán en la papelera de Google 60 días (recuperables) y luego Google las borra solo.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            key: const Key('btnConfirmCleanup'),
            style: FilledButton.styleFrom(backgroundColor: permanent ? GiColors.red : GiColors.green),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(permanent ? 'Eliminar definitivamente' : 'Mover a la papelera'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final err = await c.cleanupClean(mode: permanent ? 'permanent' : 'trash');
    if (err != null && context.mounted) _snack(context, err, error: true);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = controller;
        final pr = c.cleanupProgress;
        final busy = pr.state == CleanupState.scanning || pr.state == CleanupState.cleaning;
        return Scaffold(
          backgroundColor: GiColors.bg,
          body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(24), children: [
              Row(children: [
                IconButton(key: const Key('btnCleanupBack'), tooltip: 'Volver', onPressed: () => goBackFrom(context), icon: const Icon(Icons.arrow_back_rounded)),
                const SizedBox(width: 8),
                const Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Asistente de limpieza', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                    Text('Borra de Google lo que ya está en tu laptop. Nunca toca una foto sin copia verificada.', style: TextStyle(color: GiColors.textDim)),
                  ]),
                ),
              ]),
              const SizedBox(height: 20),
              StepCard(
                title: 'Google Fotos',
                icon: Icons.cloud_rounded,
                done: pr.state == CleanupState.done,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(
                    pr.message ?? 'Mira cuánto espacio puedes liberar. Analizar no borra nada.',
                    key: const Key('cleanupMessage'),
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: pr.state == CleanupState.error ? GiColors.red : Colors.white),
                  ),
                  if (busy) ...[const SizedBox(height: 10), LinearProgressIndicator(value: pr.phase > 0 && pr.phase < 1 ? pr.phase : null)],
                  if (pr.total > 0) ...[
                    const SizedBox(height: 14),
                    Row(children: [
                      Expanded(
                        child: Text('${pr.onLaptop} de ${pr.total} fotos ya están a salvo en tu laptop',
                            key: const Key('cleanupSafeLine'), style: const TextStyle(fontWeight: FontWeight.w700)),
                      ),
                      Text('${(100 * pr.onLaptop / pr.total).floor()} %', style: const TextStyle(fontWeight: FontWeight.w700, color: GiColors.green)),
                    ]),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(minHeight: 10, value: (pr.onLaptop / pr.total).clamp(0, 1).toDouble(), color: GiColors.green, backgroundColor: Colors.white10),
                    ),
                  ],
                  const SizedBox(height: 14),
                  if (pr.state != CleanupState.idle) Wrap(spacing: 10, runSpacing: 10, children: [
                    GiStat(key: const Key('pillTotal'), label: 'Total de tus fotos', value: '${pr.total}'),
                    GiStat(key: const Key('pillOnLaptop'), label: 'Ya en tu laptop', value: '${pr.onLaptop}'),
                    GiStat(key: const Key('pillMissing'), label: 'Faltan bajar', value: '${pr.missing}', color: pr.missing > 0 ? GiColors.amber : null),
                    GiStat(key: const Key('pillInGoogle'), label: 'En Google con copia', value: '${pr.matched} · ${SystemInfo.formatBytes(pr.matchedBytes)}', color: GiColors.green),
                    GiStat(key: const Key('pillTrash'), label: 'En la papelera con copia', value: '${pr.trashMatched} · ${SystemInfo.formatBytes(pr.trashBytes)}'),
                    GiStat(label: 'Liberadas', value: '${pr.deleted}'),
                    if (pr.failed > 0) GiStat(label: 'Con problemas', value: '${pr.failed}', color: GiColors.red),
                  ]),
                  const SizedBox(height: 16),
                  Wrap(spacing: 12, runSpacing: 10, children: [
                    FilledButton.icon(
                      key: const Key('btnCleanupScan'),
                      style: pr.state == CleanupState.idle ? null : FilledButton.styleFrom(backgroundColor: GiColors.tile),
                      onPressed: busy
                          ? null
                          : () async {
                              final err = await c.cleanupScan();
                              if (err != null && context.mounted) _snack(context, err, error: true);
                            },
                      icon: const Icon(Icons.search_rounded),
                      label: Text(pr.state == CleanupState.idle ? 'Analizar' : 'Volver a analizar'),
                    ),
                    if (pr.matched > 0)
                      FilledButton.icon(
                        key: const Key('btnCleanupClean'),
                        onPressed: busy ? null : () => _confirmClean(context, permanent: false),
                        icon: const Icon(Icons.delete_outline_rounded),
                        label: Text('Mover a la papelera (${pr.matched})'),
                      ),
                    if (pr.matched + pr.trashMatched > 0)
                      FilledButton.icon(
                        key: const Key('btnCleanupPermanent'),
                        onPressed: busy ? null : () => _confirmClean(context, permanent: true),
                        style: FilledButton.styleFrom(backgroundColor: GiColors.red, foregroundColor: Colors.white),
                        icon: const Icon(Icons.delete_forever_rounded),
                        label: Text('Eliminar definitivamente (${pr.matched + pr.trashMatched})'),
                      ),
                    if (!busy && !c.isMigrating && pr.state == CleanupState.ready && pr.scanned > 0 && (pr.missing > 0 || pr.matched == 0))
                      FilledButton.icon(
                        key: const Key('btnCleanupMigrate'),
                        onPressed: () async {
                          final err = await c.startMigration();
                          if (!context.mounted) return;
                          if (err != null) {
                            _snack(context, err, error: true);
                          } else {
                            HomeTabs.maybeOf(context)?.go(HomeTabs.home);
                          }
                        },
                        icon: const Icon(Icons.cloud_download_rounded),
                        label: Text(pr.missing > 0 ? 'Continuar la migración (faltan ${pr.missing})' : 'Continuar la migración'),
                      ),
                    if (busy) OutlinedButton(key: const Key('btnCleanupStop'), onPressed: c.stopCleanup, child: const Text('Detener')),
                  ]),
                ]),
              ),
              if (c.drive != null) ...[
                const SizedBox(height: 16),
                _DriveCleanCard(controller: c),
              ],
              if (c.cleanupMatches.isNotEmpty) ...[
                const SizedBox(height: 16),
                StepCard(
                  title: 'Se pueden borrar de Google',
                  icon: Icons.list_alt_rounded,
                  child: Column(children: [
                    for (final m in c.cleanupMatches.take(40))
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(m.inTrash ? Icons.delete_rounded : Icons.check_circle_rounded, color: m.inTrash ? GiColors.pink : GiColors.green),
                        title: Text(m.cloud.fileName ?? p.basename(m.local.path)),
                        subtitle: Text('${m.inTrash ? 'En la papelera de Google · ' : ''}En la laptop: ${m.local.path}  ·  ${m.reason == 'registro' ? 'migrada por Inf Gallery' : 'mismo nombre y tamaño'}',
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: Text(SystemInfo.formatBytes(m.cloud.size ?? 0), style: const TextStyle(color: GiColors.textDim)),
                      ),
                    if (c.cleanupMatches.length > 40) Text('… y ${c.cleanupMatches.length - 40} más', style: const TextStyle(color: GiColors.textDim)),
                  ]),
                ),
              ],
              if (pr.log.isNotEmpty) ...[
                const SizedBox(height: 16),
                StepCard(
                  title: 'Registro',
                  icon: Icons.receipt_long_rounded,
                  child: Container(
                    height: 160,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(12)),
                    child: ListView(reverse: true, children: [for (final l in pr.log.reversed) Text(l, style: const TextStyle(fontFamily: 'Consolas', fontSize: 12))]),
                  ),
                ),
              ],
            ]),
          ),
        );
      },
    );
  }
}

/// Liberar Google Drive: solo lo que ya tiene copia completa en la laptop.
class _DriveCleanCard extends StatelessWidget {
  final AppController controller;
  const _DriveCleanCard({required this.controller});

  Future<void> _confirm(BuildContext context, {required bool permanent}) async {
    final c = controller;
    final list = [...c.driveCopied, if (permanent) ...c.driveInTrash];
    final bytes = list.fold<int>(0, (a, r) => a + (r.size ?? 0));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: GiColors.card,
        title: Text(permanent ? '¿Eliminar definitivamente de Drive?' : '¿Mover a la papelera de Drive?'),
        content: Text(permanent
            ? 'Se borrarán para siempre de Google Drive ${list.length} archivo(s) (${SystemInfo.formatBytes(bytes)}) y se liberará ese espacio. '
                'NO se podrán recuperar desde Drive. Antes de borrar cada uno se comprueba que la copia de tu laptop está completa; los que no, no se tocan.'
            : 'Se moverán a la papelera de Google Drive ${list.length} archivo(s) (${SystemInfo.formatBytes(bytes)}). '
                'Se pueden recuperar durante 30 días, pero en Drive la papelera SIGUE ocupando espacio: para liberarlo, usa "Eliminar definitivamente".'),
        actions: [
          TextButton(key: const Key('btnDriveCleanCancel'), onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
              key: const Key('btnDriveCleanOk'),
              style: permanent ? FilledButton.styleFrom(backgroundColor: GiColors.red) : null,
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(permanent ? 'Eliminar definitivamente' : 'Mover a la papelera')),
        ],
      ),
    );
    if (ok != true) return;
    final err = await c.cleanDrive(permanent: permanent);
    if (err != null && context.mounted) {
      giToast(context, err, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final copied = c.driveCopied, inTrash = c.driveInTrash;
    final copiedBytes = copied.fold<int>(0, (a, r) => a + (r.size ?? 0));
    final trashBytes = inTrash.fold<int>(0, (a, r) => a + (r.size ?? 0));
    final busy = c.driveCleaning || c.isDriveRunning;
    return StepCard(
      title: 'Google Drive',
      icon: Icons.add_to_drive_rounded,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 10, runSpacing: 10, children: [
          GiStat(key: const Key('pillDriveCopied'), label: 'En Drive con copia', value: '${copied.length} · ${SystemInfo.formatBytes(copiedBytes)}', color: GiColors.green),
          GiStat(key: const Key('pillDriveTrash'), label: 'En la papelera de Drive', value: '${inTrash.length} · ${SystemInfo.formatBytes(trashBytes)}'),
          GiStat(key: const Key('pillDriveDeleted'), label: 'Liberados de Drive', value: '${c.driveDeletedCount}'),
        ]),
        if (c.driveCleanMessage != null) ...[
          const SizedBox(height: 10),
          Text(c.driveCleanMessage!, key: const Key('driveCleanMessage')),
        ],
        if (c.driveCleaning && c.driveCleanTotal > 0) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(value: c.driveCleanDone / c.driveCleanTotal),
        ],
        if (c.isDriveRunning) ...[
          const SizedBox(height: 8),
          const Text('Se está copiando Drive: espera a que termine para borrar.', style: TextStyle(color: GiColors.amber)),
        ],
        const SizedBox(height: 12),
        Wrap(spacing: 10, runSpacing: 10, children: [
          OutlinedButton.icon(
            key: const Key('btnDriveTrash'),
            onPressed: busy || copied.isEmpty ? null : () => _confirm(context, permanent: false),
            icon: const Icon(Icons.delete_outline_rounded),
            label: Text('Mover a la papelera (${copied.length})'),
          ),
          FilledButton.icon(
            key: const Key('btnDrivePermanent'),
            style: FilledButton.styleFrom(backgroundColor: GiColors.red),
            onPressed: busy || copied.length + inTrash.length == 0 ? null : () => _confirm(context, permanent: true),
            icon: const Icon(Icons.delete_forever_rounded),
            label: Text('Eliminar definitivamente (${copied.length + inTrash.length})'),
          ),
        ]),
      ]),
    );
  }
}
