import 'package:flutter/material.dart';
import 'package:gi_core/gi_core.dart';

import '../services/app_controller.dart';
import 'theme.dart';

class SettingsDialog extends StatelessWidget {
  final AppController controller;
  const SettingsDialog({super.key, required this.controller});

  Future<void> _choosePermanent(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('confirmPermanentDialog'),
        icon: const Icon(Icons.warning_amber_rounded,
            color: GiColors.amber, size: 40),
        title: const Text('¿Borrar de forma permanente?'),
        content: const Text(
          'Cada foto se borrará de Google Fotos para siempre, sin pasar 60 días en la papelera, '
          'pero SOLO después de comprobar que la copia en tu laptop está completa y es idéntica.\n\n'
          'Esto no se puede deshacer.',
        ),
        actions: [
          TextButton(
              key: const Key('btnCancelPermanent'),
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar')),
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
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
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
                    const Expanded(
                        child: Text('Ajustes',
                            style: TextStyle(
                                fontSize: 22, fontWeight: FontWeight.w800))),
                    IconButton(
                        key: const Key('btnCloseSettings'),
                        tooltip: 'Cerrar',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded)),
                  ]),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(26, 10, 26, 26),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const _Section(
                            '¿Qué hacer con la foto en Google Fotos después de copiarla?'),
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
                              subtitle:
                                  'Recomendado. Se puede recuperar durante 60 días desde Google Fotos.',
                              enabled: !c.isMigrating,
                            ),
                            _OptionTile<DeleteMode>(
                              key: const Key('optPermanent'),
                              value: DeleteMode.permanent,
                              icon: Icons.delete_forever_rounded,
                              title: 'Borrar de forma permanente',
                              subtitle:
                                  'Libera el espacio al instante. No se puede deshacer.',
                              enabled: !c.isMigrating,
                            ),
                          ]),
                        ),
                        if (c.deleteMode == DeleteMode.permanent ||
                            c.learnedPurge != null)
                          _LearnBox(controller: c),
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
                              subtitle:
                                  r'Ejemplo: Fotos\2024\03-Marzo\IMG_1234.jpg',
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
                        const _Section('Celular'),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.phone_android_rounded),
                          title: Text(c.pairedDevice?.name ??
                              'Ningún celular vinculado'),
                          subtitle: const Text(
                              'Desvincular genera un código QR nuevo; el celular anterior ya no podrá conectarse.'),
                          trailing: OutlinedButton(
                            key: const Key('btnUnpair'),
                            onPressed: () async {
                              final ok = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: const Text('¿Desvincular el celular?'),
                                  content: const Text(
                                      'Tendrás que volver a escanear el código QR.'),
                                  actions: [
                                    TextButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, false),
                                        child: const Text('Cancelar')),
                                    FilledButton(
                                        key: const Key('btnConfirmUnpair'),
                                        onPressed: () =>
                                            Navigator.pop(ctx, true),
                                        child: const Text('Desvincular')),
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
                          'Galería Infinite · Proyecto de código abierto. La app Android está basada en Aves (BSD-3) y la '
                          'automatización de Google Fotos se inspira en Google-Photos-Toolkit.',
                          style:
                              TextStyle(color: GiColors.textDim, fontSize: 12),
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
        child: Text(text,
            style: const TextStyle(
                fontWeight: FontWeight.w700, color: GiColors.textDim)),
      );
}

class _OptionTile<T> extends StatelessWidget {
  final T value;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool enabled;
  const _OptionTile(
      {super.key,
      required this.value,
      required this.icon,
      required this.title,
      required this.subtitle,
      required this.enabled});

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
        color:
            (learned ? GiColors.green : GiColors.violet).withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: (learned ? GiColors.green : GiColors.violet)
                .withValues(alpha: 0.4)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(learned ? Icons.psychology_rounded : Icons.school_rounded,
              color: learned ? GiColors.green : GiColors.violet),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              learned
                  ? 'Aprendido: ya sé borrar de forma permanente'
                  : 'Modo aprendizaje (asistente inteligente)',
              key: const Key('learnStatus'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Text(
          learned
              ? 'Repetiré automáticamente la acción que me enseñaste, foto por foto y solo después de verificar la copia.'
              : 'Google no ofrece una forma oficial de borrar definitivamente. Enséñame una vez:\n'
                  '1. Pulsa "Aprender". Se abrirá la Papelera de Google Fotos en Chrome.\n'
                  '2. Elige UNA foto de la papelera y pulsa "Eliminar definitivamente".\n'
                  '3. Yo observo cómo lo hace la web y lo repito después por ti.',
          style: const TextStyle(color: GiColors.textDim, height: 1.4),
        ),
        const SizedBox(height: 10),
        Wrap(spacing: 10, children: [
          if (!learned && !learning)
            FilledButton.icon(
              key: const Key('btnLearn'),
              onPressed:
                  c.googleState.name == 'disconnected' ? null : c.startLearning,
              icon: const Icon(Icons.school_rounded),
              label: const Text('Aprender'),
            ),
          if (learning) ...[
            const Padding(
                padding: EdgeInsets.all(8),
                child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))),
            const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Observando… borra una foto de la papelera')),
            TextButton(
                key: const Key('btnStopLearn'),
                onPressed: c.stopLearning,
                child: const Text('Cancelar')),
          ],
          if (learned)
            TextButton(
                key: const Key('btnForgetLearn'),
                onPressed: c.forgetLearned,
                child: const Text('Olvidar lo aprendido')),
        ]),
        if (c.googleState.name == 'disconnected' && !learned)
          const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('Primero conecta Google Fotos.',
                  style: TextStyle(color: GiColors.amber, fontSize: 12))),
      ]),
    );
  }
}
