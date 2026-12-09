import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gi_core/gi_core.dart';

import '../services/app_controller.dart';
import '../services/update_controller.dart';
import '../version.dart';
import 'theme.dart';

class SettingsDialog extends StatelessWidget {
  final AppController controller;
  final UpdateController? updates;
  const SettingsDialog({super.key, required this.controller, this.updates});

  Future<void> _choosePermanent(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('confirmPermanentDialog'),
        icon: const Icon(Icons.warning_amber_rounded, color: GiColors.amber, size: 40),
        title: const Text('¿Borrar de forma permanente?'),
        content: const Text(
          'Cada foto se borrará de Google Fotos para siempre, sin pasar 60 días en la papelera, '
          'pero SOLO después de comprobar que la copia en tu laptop está completa y es idéntica.\n\n'
          'Esto no se puede deshacer.',
        ),
        actions: [
          TextButton(key: const Key('btnCancelPermanent'), onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            key: const Key('btnConfirmPermanent'),
            style: FilledButton.styleFrom(backgroundColor: GiColors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sí, borrar permanente'),
          ),
        ],
      ),
    );
    if (ok == true) await controller.setDeleteMode(DeleteMode.permanent);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = controller;
        return Dialog(
          backgroundColor: GiColors.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620, maxHeight: 720),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(26, 20, 16, 4),
                  child: Row(children: [
                    const Icon(Icons.settings_rounded),
                    const SizedBox(width: 10),
                    const Expanded(child: Text('Ajustes', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800))),
                    IconButton(key: const Key('btnCloseSettings'), tooltip: 'Cerrar', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close_rounded)),
                  ]),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(26, 10, 26, 26),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            key: const Key('btnErrorReport'),
                            onPressed: () => showDialog<void>(context: context, builder: (_) => ErrorReportDialog(controller: c)),
                            icon: const Icon(Icons.bug_report_rounded),
                            label: const Text('Ver errores (informe para soporte)'),
                          ),
                        ),
                        const SizedBox(height: 14),
                        const _Section('¿Qué hacer con la foto en Google Fotos después de copiarla?'),
                        RadioGroup<DeleteMode>(
                          groupValue: c.deleteMode,
                          onChanged: (m) {
                            if (m == null || c.isMigrating) return;
                            if (m == DeleteMode.permanent) {
                              _choosePermanent(context);
                            } else {
                              c.setDeleteMode(m);
                            }
                          },
                          child: Column(children: [
                            _OptionTile<DeleteMode>(
                              key: const Key('optTrash'),
                              value: DeleteMode.trash,
                              icon: Icons.delete_outline_rounded,
                              title: 'Enviar a la papelera',
                              subtitle: 'Recomendado. Se puede recuperar durante 60 días desde Google Fotos.',
                              enabled: !c.isMigrating,
                            ),
                            _OptionTile<DeleteMode>(
                              key: const Key('optPermanent'),
                              value: DeleteMode.permanent,
                              icon: Icons.delete_forever_rounded,
                              title: 'Borrar de forma permanente',
                              subtitle: 'Libera el espacio al instante. No se puede deshacer.',
                              enabled: !c.isMigrating,
                            ),
                            _OptionTile<DeleteMode>(
                              key: const Key('optKeep'),
                              value: DeleteMode.keep,
                              icon: Icons.cloud_done_rounded,
                              title: 'Conservar en Google Fotos (solo copiar)',
                              subtitle: 'Tendrás tus fotos en la laptop y también en la nube. No libera espacio en Google.',
                              enabled: !c.isMigrating,
                            ),
                          ]),
                        ),
                        if (c.deleteMode == DeleteMode.permanent || c.learnedPurge != null) _LearnBox(controller: c),
                        const SizedBox(height: 18),
                        const _Section('Organización de carpetas'),
                        RadioGroup<FolderLayout>(
                          groupValue: c.folderLayout,
                          onChanged: (l) {
                            if (l != null && !c.isMigrating) c.setLayout(l);
                          },
                          child: Column(children: [
                            _OptionTile<FolderLayout>(
                              key: const Key('optYearMonth'),
                              value: FolderLayout.yearMonth,
                              icon: Icons.calendar_month_rounded,
                              title: 'Por año y mes',
                              subtitle: r'Ejemplo: Fotos\2024\03-Marzo\IMG_1234.jpg',
                              enabled: !c.isMigrating,
                            ),
                            _OptionTile<FolderLayout>(
                              key: const Key('optFlat'),
                              value: FolderLayout.flat,
                              icon: Icons.folder_copy_rounded,
                              title: 'Todo en una carpeta',
                              subtitle: 'Todos los archivos juntos.',
                              enabled: !c.isMigrating,
                            ),
                          ]),
                        ),
                        const SizedBox(height: 18),
                        const _Section('Descargas simultáneas'),
                        const Text('Cuántas fotos se bajan a la vez. "Máx" usa todo lo que aguanten tu internet y tu laptop: sube solo mientras todo va bien y baja si Google o la red no dan más.', style: TextStyle(color: GiColors.textDim, fontSize: 12)),
                        const SizedBox(height: 8),
                        SegmentedButton<int>(
                          key: const Key('segConcurrency'),
                          segments: [
                            for (final n in AppController.concurrencyChoices)
                              ButtonSegment(
                                  value: n,
                                  label: Text(n == MigrationEngine.maxConcurrency ? 'Máx' : (n == 1 ? '1 (lento)' : '$n'), key: Key('concurrency_$n')),
                                  icon: n == MigrationEngine.maxConcurrency ? const Icon(Icons.rocket_launch_rounded) : (n == 20 ? const Icon(Icons.bolt_rounded) : null)),
                          ],
                          selected: {c.concurrency},
                          onSelectionChanged: (v) => c.setConcurrency(v.first),
                        ),
                        const SizedBox(height: 18),
                        const _Section('Programa'),
                        SwitchListTile(
                          key: const Key('switchAutoStart'),
                          contentPadding: EdgeInsets.zero,
                          secondary: const Icon(Icons.power_settings_new_rounded),
                          value: c.autoStart,
                          onChanged: (v) => c.setAutoStart(v),
                          title: const Text('Iniciar con Windows', style: TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: const Text('Se abre minimizado en la bandeja al encender la laptop, para traer tus fotos nuevas sin que hagas nada.'),
                        ),
                        const Padding(
                          padding: EdgeInsets.only(left: 4, bottom: 4),
                          child: Text(
                            'Al cerrar la ventana con la X, el programa sigue en la bandeja (abajo a la derecha). Para cerrarlo del todo: clic derecho en su icono → Finalizar.',
                            style: TextStyle(color: GiColors.textDim, fontSize: 12),
                          ),
                        ),
                        const SizedBox(height: 18),
                        const _Section('Actualizaciones'),
                        if (updates != null) _UpdatesTile(updates: updates!) else const Text('Versión $kAppVersion'),
                        const SizedBox(height: 18),
                        const _Section('Celular'),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.phone_android_rounded),
                          title: Text(c.pairedDevice?.name ?? 'Ningún celular vinculado'),
                          subtitle: const Text('Desvincular genera un código QR nuevo; el celular anterior ya no podrá conectarse.'),
                          trailing: OutlinedButton(
                            key: const Key('btnUnpair'),
                            onPressed: () async {
                              final ok = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('¿Desvincular el celular?'),
                                  content: const Text('Tendrás que volver a escanear el código QR.'),
                                  actions: [
                                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
                                    FilledButton(key: const Key('btnConfirmUnpair'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Desvincular')),
                                  ],
                                ),
                              );
                              if (ok == true) await c.unpair();
                            },
                            child: const Text('Desvincular'),
                          ),
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          'Inf Gallery · Proyecto de código abierto. La app Android está basada en Aves (BSD-3) y la '
                          'automatización de Google Fotos se inspira en Google-Photos-Toolkit.',
                          style: TextStyle(color: GiColors.textDim, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Section extends StatelessWidget {
  final String text;
  const _Section(this.text);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text, style: const TextStyle(fontWeight: FontWeight.w700, color: GiColors.textDim)),
      );
}

class _OptionTile<T> extends StatelessWidget {
  final T value;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool enabled;
  const _OptionTile({super.key, required this.value, required this.icon, required this.title, required this.subtitle, required this.enabled});

  @override
  Widget build(BuildContext context) {
    return RadioListTile<T>(
      value: value,
      enabled: enabled,
      contentPadding: EdgeInsets.zero,
      secondary: Icon(icon),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle),
    );
  }
}

class _LearnBox extends StatelessWidget {
  final AppController controller;
  const _LearnBox({required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final learned = c.learnedPurge != null;
    final learning = c.google.isLearning;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: (learned ? GiColors.green : GiColors.violet).withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: (learned ? GiColors.green : GiColors.violet).withValues(alpha: 0.4)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(learned ? Icons.psychology_rounded : Icons.school_rounded, color: learned ? GiColors.green : GiColors.violet),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              learned ? 'Borrado permanente listo' : 'Borrado permanente automático',
              key: const Key('learnStatus'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Text(
          learned
              ? 'Cada foto se borra de Google Fotos para siempre solo después de verificar que su copia ya está en tu laptop. '
                  'Queda guardado en el programa y en tu carpeta de fotos: no te lo volverá a pedir.'
              : 'No necesitas hacer nada: con la primera foto ya copiada a tu laptop, el programa la envía a la papelera '
                  'y la elimina definitivamente él solo. Si Google no lo permitiera, la foto queda en la papelera '
                  '(se vacía sola en 60 días) y puedes enseñárselo a mano aquí abajo.',
          style: const TextStyle(color: GiColors.textDim, height: 1.4),
        ),
        const SizedBox(height: 10),
        Wrap(spacing: 10, children: [
          if (!learned && !learning)
            FilledButton.icon(
              key: const Key('btnLearn'),
              onPressed: c.googleState.name == 'disconnected' ? null : c.startLearning,
              icon: const Icon(Icons.school_rounded),
              label: const Text('Enseñar manualmente'),
            ),
          if (learning) ...[
            const Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
            const Padding(padding: EdgeInsets.only(top: 8), child: Text('Observando… borra una foto de la papelera')),
            TextButton(key: const Key('btnStopLearn'), onPressed: c.stopLearning, child: const Text('Cancelar')),
          ],
          if (learned) TextButton(key: const Key('btnForgetLearn'), onPressed: c.forgetLearned, child: const Text('Olvidar lo aprendido')),
        ]),
        if (c.googleState.name == 'disconnected' && !learned)
          const Padding(padding: EdgeInsets.only(top: 6), child: Text('Primero conecta Google Fotos.', style: TextStyle(color: GiColors.amber, fontSize: 12))),
      ]),
    );
  }
}

class _UpdatesTile extends StatelessWidget {
  final UpdateController updates;
  const _UpdatesTile({required this.updates});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: updates,
      builder: (context, _) {
        final u = updates;
        final status = switch (u.state) {
          UpdateState.checking => 'Buscando…',
          UpdateState.upToDate => 'Tienes la última versión ✓',
          UpdateState.available => 'Hay una versión nueva: ${u.latest?.version}',
          UpdateState.downloading => 'Descargando… ${(u.progress * 100).toStringAsFixed(0)}%',
          UpdateState.installing => 'Instalando…',
          UpdateState.error => u.error ?? 'Error',
          UpdateState.idle => 'Se revisa sola cada vez que abres el programa',
        };
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.system_update_alt_rounded),
          title: Text('Versión ${u.current}', key: const Key('versionText')),
          subtitle: Text(status, key: const Key('updateStatus')),
          trailing: Wrap(spacing: 8, children: [
            if (u.state == UpdateState.available)
              FilledButton(
                key: const Key('btnSettingsUpdateNow'),
                onPressed: () {
                  Navigator.pop(context);
                  u.updateNow();
                },
                child: const Text('Actualizar'),
              ),
            OutlinedButton(
              key: const Key('btnCheckUpdates'),
              onPressed: u.state == UpdateState.checking || u.state == UpdateState.downloading ? null : u.checkNow,
              child: const Text('Buscar actualizaciones'),
            ),
          ]),
        );
      },
    );
  }
}


/// "Ver errores": muestra el informe completo para copiarlo y enviarlo.
class ErrorReportDialog extends StatefulWidget {
  final AppController controller;
  const ErrorReportDialog({super.key, required this.controller});

  @override
  State<ErrorReportDialog> createState() => _ErrorReportDialogState();
}

class _ErrorReportDialogState extends State<ErrorReportDialog> {
  String? _text;
  String? _note;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final t = await widget.controller.errorReport();
    if (mounted) setState(() => _text = t);
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: GiColors.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820, maxHeight: 760),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              const Icon(Icons.bug_report_rounded),
              const SizedBox(width: 10),
              const Expanded(child: Text('Informe de errores', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
              IconButton(key: const Key('btnCloseReport'), tooltip: 'Cerrar', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close_rounded)),
            ]),
            const Text('Pulsa "Copiar todo" y pégalo en el chat de soporte. No incluye contraseñas ni tu correo completo.',
                style: TextStyle(color: GiColors.textDim, fontSize: 12.5)),
            const SizedBox(height: 10),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.25), borderRadius: BorderRadius.circular(12)),
                child: _text == null
                    ? const Center(child: CircularProgressIndicator())
                    : SingleChildScrollView(
                        child: SelectableText(_text!, key: const Key('reportText'), style: const TextStyle(fontFamily: 'Consolas', fontSize: 12)),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              FilledButton.icon(
                key: const Key('btnCopyReport'),
                onPressed: _text == null
                    ? null
                    : () async {
                        await Clipboard.setData(ClipboardData(text: _text!));
                        if (mounted) setState(() => _note = 'Copiado. Pégalo en el chat (Ctrl+V).');
                      },
                icon: const Icon(Icons.copy_rounded),
                label: const Text('Copiar todo'),
              ),
              OutlinedButton.icon(
                key: const Key('btnSaveReport'),
                onPressed: () async {
                  final path = await widget.controller.saveErrorReport();
                  if (mounted) setState(() => _note = 'Guardado en: $path');
                },
                icon: const Icon(Icons.save_alt_rounded),
                label: const Text('Guardar como archivo'),
              ),
              TextButton.icon(onPressed: () { setState(() => _text = null); _load(); }, icon: const Icon(Icons.refresh_rounded), label: const Text('Actualizar')),
              if (_note != null) Text(_note!, key: const Key('reportNote'), style: const TextStyle(color: GiColors.green, fontSize: 12.5)),
            ]),
          ]),
        ),
      ),
    );
  }
}
