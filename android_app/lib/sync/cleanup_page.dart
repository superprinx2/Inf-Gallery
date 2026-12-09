import 'package:aves/sync/sync_controller.dart';
import 'package:aves/sync/sync_page.dart' show GiColors, GiSyncPage;
import 'package:gi_core/gi_core.dart';
import 'package:material_ui/material_ui.dart';

String _bytes(int b) {
  if (b >= 1 << 30) return '${(b / (1 << 30)).toStringAsFixed(1)} GB';
  if (b >= 1 << 20) return '${(b / (1 << 20)).toStringAsFixed(1)} MB';
  if (b >= 1 << 10) return '${(b / (1 << 10)).toStringAsFixed(0)} KB';
  return '$b B';
}

/// Asistente de limpieza desde el celular: le pide a la laptop que encuentre las
/// fotos de Google Fotos que ya tiene guardadas y que las borre de la nube.
class GiCleanupPage extends StatelessWidget {
  static const routeName = '/gi_cleanup';
  final SyncController? controller;
  const GiCleanupPage({super.key, this.controller});

  SyncController get c => controller ?? SyncController.instance;

  void _snack(BuildContext context, String m, {bool error = false}) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m), backgroundColor: error ? GiColors.red : null));

  Future<void> _clean(BuildContext context, {required bool permanent}) async {
    final pr = c.cleanupProgress;
    final n = permanent ? pr.matched + pr.trashMatched : pr.matched;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('confirmPhoneCleanup'),
        title: Text(permanent ? '¿Eliminar definitivamente $n foto(s)?' : '¿Mover $n foto(s) a la papelera?'),
        content: Text(permanent
            ? 'Todas tienen copia en tu laptop; se verifica cada una antes. Se borran de Google Fotos para siempre '
                '(${_bytes(pr.matchedBytes + pr.trashBytes)}), incluidas las que ya estaban en la papelera.'
            : 'Todas tienen copia en tu laptop; se verifica cada una antes. Quedan 60 días en la papelera de Google.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            key: const Key('btnConfirmPhoneCleanup'),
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
      listenable: c,
      builder: (context, _) {
        final pr = c.cleanupProgress;
        final busy = pr.state == CleanupState.scanning || pr.state == CleanupState.cleaning;
        return Scaffold(
          appBar: AppBar(title: const Text('Asistente de limpieza')),
          body: c.pairing == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.link_off_rounded, size: 56, color: GiColors.violet),
                      const SizedBox(height: 12),
                      const Text('El asistente trabaja en tu laptop. Primero vincula el celular escaneando el QR del programa.', textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      FilledButton(
                        key: const Key('btnCleanupPair'),
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                          settings: const RouteSettings(name: GiSyncPage.routeName),
                          builder: (_) => GiSyncPage(controller: c),
                        )),
                        child: const Text('Vincular con la laptop'),
                      ),
                    ]),
                  ),
                )
              : ListView(padding: const EdgeInsets.all(16), children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0xFF7C4DFF), Color(0xFF00BCD4)]),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: const Row(children: [
                      Icon(Icons.auto_awesome_rounded, color: Colors.white, size: 34),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text('Encuentra en tu Google Fotos lo que ya está guardado en la laptop y lo borra para liberar espacio. '
                            'Verifica cada copia antes de borrar.',
                            style: TextStyle(color: Colors.white)),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    pr.message ?? 'Pulsa "Analizar" para ver cuánto espacio puedes liberar. Analizar no borra nada.',
                    key: const Key('phoneCleanupMessage'),
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: pr.state == CleanupState.error ? GiColors.red : null),
                  ),
                  if (busy) ...[const SizedBox(height: 10), LinearProgressIndicator(value: pr.phase > 0 && pr.phase < 1 ? pr.phase : null)],
                  if (pr.total > 0) ...[
                    const SizedBox(height: 12),
                    Text('${pr.onLaptop} de ${pr.total} fotos ya están a salvo en tu laptop', key: const Key('phoneCleanupSafe'), style: const TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(minHeight: 8, value: (pr.onLaptop / pr.total).clamp(0, 1).toDouble(), color: GiColors.green),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    _Chip('Total', '${pr.total}', GiColors.violet),
                    _Chip('En tu laptop', '${pr.onLaptop}', GiColors.cyan),
                    _Chip('Faltan bajar', '${pr.missing}', GiColors.amber),
                    _Chip('En Google con copia', '${pr.matched}', GiColors.green),
                    _Chip('Papelera con copia', '${pr.trashMatched}', GiColors.pink),
                    _Chip('Liberadas', '${pr.deleted}', GiColors.pink),
                    if (pr.failed > 0) _Chip('Con problemas', '${pr.failed}', GiColors.red),
                  ]),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const Key('btnPhoneCleanupScan'),
                    onPressed: busy
                        ? null
                        : () async {
                            final err = await c.cleanupScan();
                            if (err != null && context.mounted) _snack(context, err, error: true);
                          },
                    icon: const Icon(Icons.search_rounded),
                    label: Text(pr.state == CleanupState.idle ? 'Analizar' : 'Volver a analizar'),
                  ),
                  if (pr.matched > 0 && !busy) ...[
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      key: const Key('btnPhoneCleanupClean'),
                      onPressed: () => _clean(context, permanent: false),
                      style: FilledButton.styleFrom(backgroundColor: GiColors.green),
                      icon: const Icon(Icons.delete_outline_rounded),
                      label: Text('Mover a la papelera (${pr.matched})'),
                    ),
                  ],
                  if (pr.matched + pr.trashMatched > 0 && !busy) ...[
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      key: const Key('btnPhoneCleanupPermanent'),
                      onPressed: () => _clean(context, permanent: true),
                      style: FilledButton.styleFrom(backgroundColor: GiColors.red, foregroundColor: Colors.white),
                      icon: const Icon(Icons.delete_forever_rounded),
                      label: Text('Eliminar definitivamente (${pr.matched + pr.trashMatched})'),
                    ),
                  ],
                  if (pr.log.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    for (final l in pr.log.reversed.take(30)) Text(l, style: const TextStyle(fontSize: 12)),
                  ],
                ]),
        );
      },
    );
  }
}

class _Chip extends StatelessWidget {
  final String label, value;
  final Color color;
  const _Chip(this.label, this.value, this.color);
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: color.withValues(alpha: .12), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontSize: 11)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        ]),
      );
}
