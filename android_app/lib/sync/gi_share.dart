import 'package:aves/sync/gi_kit.dart';
import 'package:aves/sync/sync_controller.dart' show SyncNative;
import 'package:flutter/services.dart';
import 'package:gi_core/gi_core.dart';
import 'package:material_ui/material_ui.dart';

/// Compartir Inf Gallery: código QR, copiar o enviar el enlace (Celular o PC).
Future<void> showGiShare(BuildContext context) => giSheet<void>(context, key: const Key('giShareSheet'), title: 'Compartir Inf Gallery', children: (_) => [_ShareBody(page: context)]);

class _ShareBody extends StatefulWidget {
  final BuildContext page;
  const _ShareBody({required this.page});
  @override
  State<_ShareBody> createState() => _ShareBodyState();
}

class _ShareBodyState extends State<_ShareBody> {
  bool _pc = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: ShareLinks.link(_pc)));
    if (mounted) Navigator.pop(context);
    if (widget.page.mounted) giToast(widget.page, 'Enlace copiado', ok: true);
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
        child: Column(children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            GiPill(key: const Key('sharePhone'), label: 'Celular', icon: Icons.smartphone_rounded, selected: !_pc, onTap: () => setState(() => _pc = false)),
            GiPill(key: const Key('sharePc'), label: 'PC', icon: Icons.laptop_windows_rounded, selected: _pc, onTap: () => setState(() => _pc = true)),
          ]),
          const SizedBox(height: 18),
          Semantics(
            label: 'Código QR para descargar Inf Gallery',
            image: true,
            child: Container(
              key: Key(_pc ? 'shareQrPc' : 'shareQrPhone'),
              width: 212,
              height: 212,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
              child: CustomPaint(painter: _QrPainter(ShareLinks.qr(_pc))),
            ),
          ),
          const SizedBox(height: 20),
          Row(children: [
            Expanded(child: OutlinedButton(key: const Key('btnShareCopy'), onPressed: _copy, child: const Text('Copiar enlace', maxLines: 1))),
            const SizedBox(width: 10),
            Expanded(child: FilledButton(key: const Key('btnShareSend'), onPressed: () => SyncNative.shareText(ShareLinks.message(_pc), 'Compartir Inf Gallery'), child: const Text('Enviar'))),
          ]),
          const SizedBox(height: 14),
          Text(ShareLinks.help(_pc), textAlign: TextAlign.center, style: giDim(context, 13)),
        ]),
      );
}

class _QrPainter extends CustomPainter {
  final List<String> rows;
  _QrPainter(this.rows);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / rows.length;
    final p = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var y = 0; y < rows.length; y++) {
      for (var x = 0; x < rows.length; x++) {
        if (rows[y][x] == '1') canvas.drawRect(Rect.fromLTRB(x * s, y * s, (x + 1) * s, (y + 1) * s), p);
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.rows != rows;
}
