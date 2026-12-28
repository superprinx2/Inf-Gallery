import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:galeria_infinite_pc/ui/share_dialog.dart';
import 'package:galeria_infinite_pc/ui/theme.dart';
import 'package:gi_core/gi_core.dart';
import 'package:qr_flutter/qr_flutter.dart';

List<String> matrix(String text) {
  final code = QrCode.fromData(data: text, errorCorrectLevel: QrErrorCorrectLevel.M);
  final im = QrImage(code);
  return [for (var y = 0; y < im.moduleCount; y++) [for (var x = 0; x < im.moduleCount; x++) im.isDark(y, x) ? '1' : '0'].join()];
}

void main() {
  test('los códigos QR guardados llevan a los enlaces de descarga', () {
    for (final pc in [false, true]) {
      final m = matrix(ShareLinks.link(pc));
      expect(ShareLinks.qr(pc), m, reason: 'QR:${pc ? 'P' : 'A'}:${m.join(',')}:');
    }
  });

  testWidgets('compartir la app: cambia entre celular y PC y copia el enlace', (t) async {
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') copied = (c.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => showDialog<void>(context: c, builder: (_) => const ShareDialog()), child: const Text('abrir'))))));
    await t.tap(find.text('abrir'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('shareQrPhone')), findsOneWidget);
    await t.tap(find.byKey(const Key('sharePc')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('shareQrPc')), findsOneWidget);
    await t.tap(find.byKey(const Key('btnShareCopy')));
    await t.pumpAndSettle();
    expect(copied, ShareLinks.pc);
    expect(find.byKey(const Key('shareDialog')), findsNothing);
    expect(find.text('Enlace copiado'), findsOneWidget);
  });
}
