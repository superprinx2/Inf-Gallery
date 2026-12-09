import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aves/sync/pc_photos_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gi_core/gi_core.dart';

/// Laptop simulada: responde miniaturas lentas y anota en qué orden las pidieron.
void main() {
  late HttpServer server;
  late Directory tmp;
  late SyncClient client;
  final served = <String>[];
  var maxParallel = 0, parallel = 0, connections = 0;

  setUp(() async {
    HttpOverrides.global = null;
    served.clear();
    maxParallel = 0;
    parallel = 0;
    connections = 0;
    tmp = await Directory.systemTemp.createTemp('gi_fetch');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final seenPorts = <int>{};
    server.listen((req) async {
      if (seenPorts.add(req.connectionInfo!.remotePort)) connections++;
      if (req.uri.path == '/api/info') {
        req.response.write(jsonEncode({'app': PairingInfo.appId, 'name': 'x', 'v': PairingInfo.protocolVersion}));
        return req.response.close();
      }
      parallel++;
      if (parallel > maxParallel) maxParallel = parallel;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      served.add(req.uri.queryParameters['id']!);
      parallel--;
      req.response.headers.contentType = ContentType('image', 'jpeg');
      req.response.add(List.filled(2000, 7));
      await req.response.close();
    });
    client = SyncClient(PairingInfo(pcName: 'x', hosts: ['127.0.0.1'], port: server.port, token: 'tok'));
  });

  tearDown(() async {
    client.close();
    await server.close(force: true);
    await tmp.delete(recursive: true);
  });

  test('scroll rápido por 300 fotos: solo baja lo que sigue en pantalla, lo último primero, sin pasar del límite', () async {
    final cancels = <GiPcCancel>[];
    final futures = <Future<Object?>>[];
    for (var i = 0; i < 300; i++) {
      final c = GiPcCancel();
      cancels.add(c);
      futures.add(GiPcFetch.fetch(client, '/api/thumb', {'id': 't$i'}, File('${tmp.path}/t$i.jpg'), cancel: c).then<Object?>((v) => v, onError: (Object e) => e));
    }
    // El usuario siguió bajando: las primeras 280 ya no están en pantalla.
    for (var i = 0; i < 280; i++) {
      cancels[i].cancel();
    }
    final results = await Future.wait(futures);
    expect(maxParallel, lessThanOrEqualTo(GiPcFetch.maxLow));
    // Se bajaron las 20 visibles + las pocas que ya habían empezado
    expect(served.length, lessThanOrEqualTo(20 + GiPcFetch.maxLow));
    for (var i = 280; i < 300; i++) {
      expect(results[i], isTrue, reason: 't$i está en pantalla');
      expect(File('${tmp.path}/t$i.jpg').existsSync(), isTrue);
    }
    expect(results.whereType<GiPcCancelled>().length, greaterThanOrEqualTo(280 - GiPcFetch.maxLow));
    // Lo último pedido se sirvió antes que lo anterior (pila)
    final visible = served.where((id) => int.parse(id.substring(1)) >= 280).toList();
    expect(visible.first, isNot('t280'));
    // Conexiones reutilizadas (keep-alive), no una por foto
    expect(connections, lessThan(served.length + 2));
  });

  test('abrir una foto (prioridad alta) no espera detrás de 100 miniaturas', () async {
    final thumbs = [for (var i = 0; i < 100; i++) GiPcFetch.fetch(client, '/api/thumb', {'id': 'm$i'}, File('${tmp.path}/m$i.jpg'))];
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final sw = Stopwatch()..start();
    final ok = await GiPcFetch.fetch(client, '/api/preview', {'id': 'VISOR'}, File('${tmp.path}/v.jpg'), high: true);
    final waited = sw.elapsedMilliseconds;
    expect(ok, isTrue);
    expect(served.indexOf('VISOR'), lessThan(30), reason: 'no esperó a las 100 miniaturas');
    expect(waited, lessThan(1500));
    await Future.wait(thumbs);
  });
}
