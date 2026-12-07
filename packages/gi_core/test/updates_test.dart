import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:gi_core/gi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('Versiones', () {
    test('compara versiones', () {
      expect(AppVersion.tryParse('v1.1.0')! > AppVersion.tryParse('1.0.9')!, isTrue);
      expect(AppVersion.tryParse('1.10.0')! > AppVersion.tryParse('1.9.9')!, isTrue);
      expect(AppVersion.tryParse('2.0')! > AppVersion.tryParse('1.99.99')!, isTrue);
      expect(AppVersion.tryParse('1.0.0')! > AppVersion.tryParse('1.0.0')!, isFalse);
      expect(AppVersion.tryParse('basura'), isNull);
      expect(AppVersion.tryParse('1.15.13+187').toString(), '1.15.13');
    });
  });

  group('Aviso de actualización (omitir / recordar)', () {
    final rel = ReleaseInfo(version: const AppVersion(1, 2, 0), tag: 'v1.2.0', title: 't', notes: '', pageUrl: '', assets: const []);
    const cur = AppVersion(1, 1, 0);

    test('avisa si hay versión nueva', () {
      expect(UpdatePolicy.shouldNotify(current: cur, latest: rel, dismissedThisSession: false), isTrue);
    });
    test('no avisa si ya estás al día o no hay info', () {
      expect(UpdatePolicy.shouldNotify(current: const AppVersion(1, 2, 0), latest: rel, dismissedThisSession: false), isFalse);
      expect(UpdatePolicy.shouldNotify(current: cur, latest: null, dismissedThisSession: false), isFalse);
    });
    test('"Recordar al volver a abrir": no vuelve a salir en esta sesión', () {
      expect(UpdatePolicy.shouldNotify(current: cur, latest: rel, dismissedThisSession: true), isFalse);
    });
    test('"Recordar mañana": oculto hoy, vuelve mañana', () {
      final now = DateTime(2026, 11, 28, 22, 30);
      final until = UpdatePolicy.tomorrow(now);
      expect(until, DateTime(2026, 11, 29));
      expect(UpdatePolicy.shouldNotify(current: cur, latest: rel, dismissedThisSession: false, snoozeUntil: until, now: now), isFalse);
      expect(UpdatePolicy.shouldNotify(current: cur, latest: rel, dismissedThisSession: false, snoozeUntil: until, now: DateTime(2026, 11, 29, 8)), isTrue);
    });
  });

  group('Descarga verificada desde "GitHub"', () {
    late HttpServer server;
    late Directory dir;
    late List<int> apk;
    late String sumsBody;
    var tamper = false;

    setUp(() async {
      dir = await tempDir('upd');
      apk = fakeJpeg(50000, 9);
      sumsBody = '${sha256.convert(apk)} *GaleriaInfinite-1.2.0-android-arm64.apk\n${'0' * 64} *otro.exe\n';
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final base = 'http://127.0.0.1:${server.port}';
        switch (req.uri.path) {
          case '/latest':
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({
              'tag_name': 'v1.2.0',
              'name': 'Inf Gallery 1.2.0',
              'body': 'Novedades',
              'html_url': '$base/page',
              'assets': [
                {'name': 'GaleriaInfinite-1.2.0-android-arm64.apk', 'browser_download_url': '$base/redirect', 'size': apk.length},
                {'name': 'GaleriaInfinite-Setup-1.2.0.exe', 'browser_download_url': '$base/exe', 'size': 10},
                {'name': 'SHA256SUMS.txt', 'browser_download_url': '$base/sums', 'size': sumsBody.length},
              ],
            }));
          case '/redirect':
            req.response.statusCode = 302;
            req.response.headers.set('location', '$base/apk');
          case '/apk':
            final data = List<int>.from(apk);
            if (tamper) data[100] ^= 0xFF;
            req.response.contentLength = data.length;
            req.response.add(data);
          case '/sums':
          case '/yo/app/releases/download/v1.2.0/SHA256SUMS.txt':
            req.response.write(sumsBody);
          case '/limited':
            req.response.statusCode = 403;
            req.response.write('{"message":"API rate limit exceeded"}');
          case '/yo/app/releases/latest':
            req.response.statusCode = 302;
            req.response.headers.set('location', '$base/yo/app/releases/tag/v1.2.0');
          case '/yo/app/releases/download/v1.2.0/GaleriaInfinite-1.2.0-android-arm64.apk':
            final data = List<int>.from(apk);
            if (tamper) data[100] ^= 0xFF;
            req.response.contentLength = data.length;
            req.response.add(data);
          default:
            req.response.statusCode = 404;
        }
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await dir.delete(recursive: true);
      tamper = false;
    });

    Uri web() => Uri.parse('http://127.0.0.1:${server.port}');
    UpdateChecker checker() => UpdateChecker(apiOverride: Uri.parse('http://127.0.0.1:${server.port}/latest'), webBase: web());

    test('API limitada por GitHub (403) → usa la página web y verifica la huella', () async {
      final c = UpdateChecker(repo: 'yo/app', apiOverride: Uri.parse('http://127.0.0.1:${server.port}/limited'), webBase: web());
      final r = (await c.latest())!;
      expect(r.version.toString(), '1.2.0');
      expect(r.tag, 'v1.2.0');
      final a = r.assetFor('android-arm64')!;
      expect(a.name, 'GaleriaInfinite-1.2.0-android-arm64.apk');
      final f = await c.download(r, a, File(p.join(dir.path, 'web.apk')));
      expect(await f.readAsBytes(), apk);
      tamper = true;
      await expectLater(c.download(r, a, File(p.join(dir.path, 'web2.apk'))), throwsA(isA<UpdateException>()));
      c.close();
    });

    test('API limitada y sin página web → mensaje claro', () async {
      final c = UpdateChecker(repo: 'otro/repo', apiOverride: Uri.parse('http://127.0.0.1:${server.port}/limited'), webBase: web());
      await expectLater(c.latest(), throwsA(isA<UpdateException>().having((e) => e.message, 'message', contains('403'))));
      c.close();
    });

    test('lee la última versión y elige el archivo correcto', () async {
      final c = checker();
      final r = (await c.latest())!;
      expect(r.version.toString(), '1.2.0');
      expect(r.assetFor('android-arm64')!.name, contains('arm64'));
      expect(r.assetFor('windows')!.name, 'GaleriaInfinite-Setup-1.2.0.exe');
      expect(r.assetFor('android-armv7'), isNull);
      c.close();
    });

    test('descarga siguiendo redirecciones y verifica la huella', () async {
      final c = checker();
      final r = (await c.latest())!;
      var last = 0;
      final f = await c.download(r, r.assetFor('android-arm64')!, File(p.join(dir.path, 'upd.apk')), onProgress: (got, _) => last = got);
      expect(await f.readAsBytes(), apk);
      expect(last, apk.length);
      c.close();
    });

    test('archivo alterado → se rechaza y se borra', () async {
      tamper = true;
      final c = checker();
      final r = (await c.latest())!;
      final target = File(p.join(dir.path, 'malo.apk'));
      await expectLater(c.download(r, r.assetFor('android-arm64')!, target), throwsA(isA<UpdateException>()));
      expect(await target.exists(), isFalse);
      expect(await File('${target.path}.part').exists(), isFalse);
      c.close();
    });

    test('sin internet / repo inexistente → error amigable', () async {
      final c = UpdateChecker(apiOverride: Uri.parse('http://127.0.0.1:1/latest'), webBase: Uri.parse('http://127.0.0.1:1'));
      await expectLater(c.latest(), throwsA(isA<UpdateException>()));
      c.close();
      final c2 = UpdateChecker(apiOverride: Uri.parse('http://127.0.0.1:${server.port}/no-existe'), webBase: web());
      await expectLater(c2.latest(), throwsA(isA<UpdateException>()));
      c2.close();
    });

    test('ignora borradores y pre-versiones', () {
      expect(ReleaseInfo.fromGitHubJson({'tag_name': 'v9.0.0', 'draft': true}), isNull);
      expect(ReleaseInfo.fromGitHubJson({'tag_name': 'v9.0.0', 'prerelease': true}), isNull);
      expect(ReleaseInfo.fromGitHubJson({'tag_name': 'sin-version'}), isNull);
    });
  });
}
