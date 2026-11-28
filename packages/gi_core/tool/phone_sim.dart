import 'dart:convert';
import 'dart:io';
import 'package:gi_core/gi_core.dart';

Future<void> main(List<String> a) async {
  final prefs = jsonDecode(File(a[0]).readAsStringSync()) as Map;
  final token = prefs['flutter.token'] as String;
  final port = int.parse(a[1]);
  final c = SyncClient(PairingInfo(pcName: 'PC', hosts: ['127.0.0.1'], port: port, token: token));
  print('pair: ${await c.pair(const DeviceInfo(name: 'Celular de prueba', model: 'Galaxy S24', manufacturer: 'Samsung', osVersion: 'Android 15'))}');
  final s = await c.status();
  print('status: hasDestination=${s['hasDestination']} google=${s['google']}');
  if (s['hasDestination'] == true) {
    final f = File(a[2]);
    print('upload: ${await c.upload(f, name: 'IMG_20230615_101010.jpg', sha256: await SyncClient.sha256OfFile(f), taken: dateFromFileName('IMG_20230615_101010.jpg'))}');
  }
  c.close();
}
