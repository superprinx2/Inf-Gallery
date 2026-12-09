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

  void _snack(BuildContext context, String m, {bool error = false}) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m), backgroundColor: error ? GiColors.red : null, behavior: SnackBarBehavior.floating));

  Future<void> _confirmClean(BuildContext context) async {
    final c = controller;
    final pr = c.cleanupProgress;
    final permanent = c.deleteMode == DeleteMode.permanent;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('confirmCleanup'),
        icon: const Icon(Icons.cleaning_services_rounded, size: 40, color: GiColors.cyan),
        title: Text('¿Liberar ${SystemInfo.formatBytes(pr.matchedBytes)} en Google Fotos?'),
        content: Text(
          '${pr.matched} foto(s) ya están guardadas en tu laptop. El asistente volverá a verificar cada copia y solo entonces '
          '${permanent ? 'la borrará de Google Fotos de forma PERMANENTE.' : 'la enviará a la papelera de Google Fotos (recuperable 60 días).'}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            key: const Key('btnConfirmCleanup'),
            style: FilledButton.styleFrom(backgroundColor: permanent ? GiColors.red : GiColors.green),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Liberar espacio'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final err = await c.cleanupClean();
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
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(gradient: GiColors.brandGradient, borderRadius: BorderRadius.circular(14)),
                  child: const Icon(Icons.auto_awesome_rounded, color: Colors.white),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Asistente de limpieza', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
                    Text('Libera espacio en Google Fotos borrando lo que ya está en tu laptop', style: TextStyle(color: GiColors.textDim)),
                  ]),
                ),
              ]),
              const SizedBox(height: 20),
              StepCard(
                title: '¿Cómo trabaja?',
                icon: Icons.psychology_rounded,
                child: const Text(
                  '1. Revisa toda tu biblioteca de Google Fotos.\n'
                  '2. Reconoce las fotos que ya están en tu carpeta de la laptop: las que migró Inf Gallery y las que llegaron por otro camino '
                  '(mismo nombre y tamaño exacto, por ejemplo desde el celular).\n'
                  '3. Antes de borrar cada una, vuelve a comprobar que la copia de la laptop está completa.\n'
                  '4. La borra de Google Fotos (papelera o permanente, según tus Ajustes).',
                  style: TextStyle(color: GiColors.textDim, height: 1.5),
                ),
              ),
              const SizedBox(height: 16),
              StepCard(
                title: 'Estado',
                icon: Icons.insights_rounded,
                done: pr.state == CleanupState.done,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(
                    pr.message ?? 'Pulsa "Analizar" para ver cuánto espacio puedes liberar. Analizar no borra nada.',
                    key: const Key('cleanupMessage'),
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: pr.state == CleanupState.error ? GiColors.red : Colors.white),
                  ),
                  if (busy) ...[const SizedBox(height: 10), const LinearProgressIndicator()],
                  const SizedBox(height: 14),
                  Wrap(spacing: 10, runSpacing: 10, children: [
                    _Pill(icon: Icons.photo_library_rounded, label: 'Revisadas', value: '${pr.scanned}', color: GiColors.violet),
                    _Pill(icon: Icons.content_copy_rounded, label: 'Ya en la laptop', value: '${pr.matched}', color: GiColors.cyan),
                    _Pill(key: const Key('pillMissing'), icon: Icons.cloud_download_rounded, label: 'Faltan bajar', value: '${pr.missing}', color: pr.missing > 0 ? GiColors.amber : GiColors.textDim),
                    _Pill(icon: Icons.save_alt_rounded, label: 'Espacio a liberar', value: SystemInfo.formatBytes(pr.matchedBytes), color: GiColors.green),
                    _Pill(icon: Icons.delete_sweep_rounded, label: 'Liberadas', value: '${pr.deleted}', color: GiColors.pink),
                    if (pr.failed > 0) _Pill(icon: Icons.error_rounded, label: 'Con problemas', value: '${pr.failed}', color: GiColors.red),
                  ]),
                  const SizedBox(height: 16),
                  Wrap(spacing: 12, runSpacing: 10, children: [
                    FilledButton.icon(
                      key: const Key('btnCleanupScan'),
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
                        onPressed: busy ? null : () => _confirmClean(context),
                        style: FilledButton.styleFrom(backgroundColor: GiColors.green),
                        icon: const Icon(Icons.cleaning_services_rounded),
                        label: Text('Liberar ${SystemInfo.formatBytes(pr.matchedBytes)}'),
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
                        style: FilledButton.styleFrom(backgroundColor: GiColors.violet, foregroundColor: Colors.white),
                        icon: const Icon(Icons.cloud_download_rounded),
                        label: Text(pr.missing > 0 ? 'Continuar la migración (faltan ${pr.missing})' : 'Continuar la migración'),
                      ),
                    if (busy) OutlinedButton(key: const Key('btnCleanupStop'), onPressed: c.stopCleanup, child: const Text('Detener')),
                  ]),
                  if (c.deleteMode == DeleteMode.keep)
                    const Padding(
                      padding: EdgeInsets.only(top: 10),
                      child: Text('Tienes elegido "Solo copiar": en Ajustes elige "Enviar a la papelera" o "Borrar de forma permanente" para liberar espacio.',
                          style: TextStyle(color: GiColors.amber)),
                    ),
                ]),
              ),
              if (c.cleanupMatches.isNotEmpty) ...[
                const SizedBox(height: 16),
                StepCard(
                  title: 'Fotos que se pueden liberar',
                  icon: Icons.list_alt_rounded,
                  child: Column(children: [
                    for (final m in c.cleanupMatches.take(40))
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.check_circle_rounded, color: GiColors.green),
                        title: Text(m.cloud.fileName ?? p.basename(m.local.path)),
                        subtitle: Text('En la laptop: ${m.local.path}  ·  ${m.reason == 'registro' ? 'migrada por Inf Gallery' : 'mismo nombre y tamaño'}',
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

class _Pill extends StatelessWidget {
  final IconData icon;
  final String label, value;
  final Color color;
  const _Pill({super.key, required this.icon, required this.label, required this.value, required this.color});
  @override
  Widget build(BuildContext context) => Container(
        width: 160,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: color.withValues(alpha: .1), borderRadius: BorderRadius.circular(14), border: Border.all(color: color.withValues(alpha: .35))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [Icon(icon, size: 15, color: color), const SizedBox(width: 6), Flexible(child: Text(label, style: const TextStyle(color: GiColors.textDim, fontSize: 12)))]),
          const SizedBox(height: 4),
          Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        ]),
      );
}
