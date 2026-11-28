import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// En Windows, los ajustes (carpeta elegida, emparejamiento) se guardan en
/// %APPDATA%\<CompanyName>\<ProductName>. Si cambian, una actualización
/// "olvidaría" todo. Esta prueba lo impide.
void main() {
  test('CompanyName y ProductName no cambian entre versiones', () {
    final rc = File('windows/runner/Runner.rc').readAsStringSync();
    expect(rc, contains('VALUE "CompanyName", "com.galeriainfinite"'));
    expect(rc, contains('VALUE "ProductName", "galeria_infinite_pc"'));
  });
}
