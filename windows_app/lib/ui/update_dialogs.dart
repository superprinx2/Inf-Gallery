import 'package:flutter/material.dart';

import '../services/update_controller.dart';
import 'theme.dart';

/// Aviso "Hay una nueva versión" con las tres opciones.
class UpdatePromptDialog extends StatelessWidget {
  final UpdateController updates;
  const UpdatePromptDialog({super.key, required this.updates});

  @override
  Widget build(BuildContext context) {
    final rel = updates.latest!;
    final notes = rel.notes.trim();
    return AlertDialog(
      key: const Key('updatePrompt'),
      backgroundColor: GiColors.card,
      icon: const Icon(Icons.system_update_rounded, size: 44, color: GiColors.cyan),
      title: Text('¡Nueva versión ${rel.version} disponible!'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 320),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('Tienes la versión ${updates.current}. La actualización se descarga desde GitHub, se verifica y se instala sola; '
                'tus fotos, ajustes y avance no se tocan.'),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text('Novedades:', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(notes.length > 1500 ? '${notes.substring(0, 1500)}…' : notes, style: const TextStyle(color: GiColors.textDim)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('btnRemindNextLaunch'),
          onPressed: () {
            updates.remindNextLaunch();
            Navigator.pop(context);
          },
          child: const Text('Recordar al volver a abrir'),
        ),
        TextButton(
          key: const Key('btnRemindTomorrow'),
          onPressed: () {
            updates.remindTomorrow();
            Navigator.pop(context);
          },
          child: const Text('Recordar mañana'),
        ),
        FilledButton.icon(
          key: const Key('btnUpdateNow'),
          onPressed: () {
            Navigator.pop(context);
            updates.updateNow();
          },
          icon: const Icon(Icons.download_rounded),
          label: const Text('Actualizar ahora'),
        ),
      ],
    );
  }
}

/// Banda superior con el progreso de descarga / instalación / errores.
class UpdateBanner extends StatelessWidget {
  final UpdateController updates;
  const UpdateBanner({super.key, required this.updates});

  @override
  Widget build(BuildContext context) {
    final u = updates;
    final Widget? content = switch (u.state) {
      UpdateState.downloading => Row(children: [
          const Icon(Icons.downloading_rounded, color: GiColors.cyan),
          const SizedBox(width: 10),
          Text('Descargando actualización ${u.latest?.version}… ${(u.progress * 100).toStringAsFixed(0)}%'),
          const SizedBox(width: 12),
          Expanded(child: LinearProgressIndicator(value: u.progress)),
        ]),
      UpdateState.installing => const Row(children: [
          SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          SizedBox(width: 10),
          Text('Instalando la actualización… el programa se volverá a abrir solo.'),
        ]),
      UpdateState.error when u.error != null && u.latest != null => Row(children: [
          const Icon(Icons.error_outline_rounded, color: GiColors.red),
          const SizedBox(width: 10),
          Expanded(child: Text('No se pudo actualizar: ${u.error}')),
          TextButton(onPressed: u.updateNow, child: const Text('Reintentar')),
        ]),
      _ => null,
    };
    if (content == null) return const SizedBox.shrink();
    return Container(
      key: const Key('updateBanner'),
      margin: const EdgeInsets.fromLTRB(24, 0, 24, 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(color: GiColors.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: GiColors.cyan.withValues(alpha: 0.5))),
      child: content,
    );
  }
}

/// Envuelve la pantalla y muestra el aviso cuando hay una actualización.
class UpdatePromptHost extends StatefulWidget {
  final UpdateController? updates;
  final Widget child;
  const UpdatePromptHost({super.key, required this.updates, required this.child});

  @override
  State<UpdatePromptHost> createState() => _UpdatePromptHostState();
}

class _UpdatePromptHostState extends State<UpdatePromptHost> {
  bool _open = false;

  @override
  void initState() {
    super.initState();
    widget.updates?.addListener(_onChange);
  }

  @override
  void dispose() {
    widget.updates?.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    final u = widget.updates;
    if (u == null || !u.showPrompt || _open || !mounted) return;
    _open = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await showDialog<void>(context: context, barrierDismissible: false, builder: (_) => UpdatePromptDialog(updates: u));
      _open = false;
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
