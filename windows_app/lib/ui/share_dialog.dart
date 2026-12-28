import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gi_core/gi_core.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'theme.dart';

/// Compartir Inf Gallery: código QR y enlace para el celular o la PC.
class ShareDialog extends StatefulWidget {
  const ShareDialog({super.key});
  @override
  State<ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends State<ShareDialog> {
  bool _pc = false;

  Future<void> _copy() async {
    final page = Navigator.of(context).context;
    await Clipboard.setData(ClipboardData(text: ShareLinks.link(_pc)));
    if (!mounted) return;
    Navigator.pop(context);
    if (page.mounted) giToast(page, 'Enlace copiado', ok: true);
  }

  @override
  Widget build(BuildContext context) => Dialog(
        key: const Key('shareDialog'),
        child: SizedBox(
          width: 400,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                const Expanded(child: Text('Compartir Inf Gallery', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700))),
                IconButton(key: const Key('btnCloseShare'), tooltip: 'Cerrar', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close_rounded)),
              ]),
              const SizedBox(height: 12),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                GiPill(key: const Key('sharePhone'), label: 'Celular', icon: Icons.smartphone_rounded, selected: !_pc, onTap: () => setState(() => _pc = false)),
                const SizedBox(width: 8),
                GiPill(key: const Key('sharePc'), label: 'PC', icon: Icons.laptop_windows_rounded, selected: _pc, onTap: () => setState(() => _pc = true)),
              ]),
              const SizedBox(height: 18),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                  child: QrImageView(key: Key(_pc ? 'shareQrPc' : 'shareQrPhone'), data: ShareLinks.link(_pc), size: 210, padding: EdgeInsets.zero, errorCorrectionLevel: QrErrorCorrectLevel.M),
                ),
              ),
              const SizedBox(height: 16),
              Text(ShareLinks.help(_pc), textAlign: TextAlign.center, style: const TextStyle(color: GiColors.textDim, fontSize: 13, height: 1.4)),
              const SizedBox(height: 16),
              FilledButton.icon(key: const Key('btnShareCopy'), onPressed: _copy, icon: const Icon(Icons.link_rounded), label: const Text('Copiar enlace')),
            ]),
          ),
        ),
      );
}
