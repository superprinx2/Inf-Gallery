// Servidor de PC por consola (herramienta de pruebas / modo sin interfaz).
//
// Uso: dart run tool/pc_server.dart <carpeta_destino> [token]
// Recibe las fotos del celular por Wi-Fi igual que el programa de Windows.
import 'dart:io';

import 'package:gi_core/gi_core.dart';

class ConsoleHost implements SyncHost {
  @override
  final String token;
  @override
  late DestinationLayout destination;
  @override
  Ledger? ledger;
  @override
  LibraryIndex? library;
  @override
  ThumbnailService? thumbnails;
  DeviceInfo? device;
  int received = 0;

  ConsoleHost(this.token);

  @override
  String get pcName => Platform.localHostname;
  @override
  void onDevicePaired(DeviceInfo d) {
    device = d;
    stdout.writeln('EMPAREJADO: ${d.name} (${d.manufacturer} ${d.model}, ${d.osVersion})');
  }



  @override
  Future<String?> cleanupScan() async {
    cleanupCalls.add('scan');
    return cleanupError;
  }
  @override
  Future<String?> cleanupClean() async {
    cleanupCalls.add('clean');
    return cleanupError;
  }
  final List<String> cleanupCalls = [];
  String? cleanupError;

  @override
  Future<Map<String, Object?>> cloudList(String? cursor) async => cloudPages[cursor] ?? {'items': [], 'next': null, 'state': 'loggedIn'};
  @override
  Future<List<int>?> cloudThumb(String id) async => cloudThumbs[id];
  @override
  Future<String?> migrateSelected(List<String> ids) async {
    migratedIds.addAll(ids);
    return migrateError;
  }
  final Map<String?, Map<String, Object?>> cloudPages = {};
  final Map<String, List<int>> cloudThumbs = {};
  final List<String> migratedIds = [];
  String? migrateError;

  @override
  void onDeviceSeen() {}
  @override
  void onLocalFileReceived(String name, int size) {
    received++;
    stdout.writeln('RECIBIDO: $name ($size bytes) total=$received');
  }

  @override
  Future<void> startCloudMigration() async => stdout.writeln('ORDEN: iniciar migración');
  @override
  Future<void> pauseCloudMigration() async => stdout.writeln('ORDEN: pausar migración');
  @override
  Map<String, Object?> statusJson() => {
        'pcName': pcName,
        'paired': device?.toJson(),
        'hasDestination': true,
        'deleteMode': 'trash',
        'google': {'state': 'disconnected'},
        'startProblem': 'Modo consola: sin Google Fotos',
        'progress': const EngineProgress().toJson(),
        'local': {'received': received},
      };
}

Future<void> main(List<String> args) async {
  final dest = args.isNotEmpty ? args[0] : '${Directory.systemTemp.path}/gi_destino';
  final host = ConsoleHost(args.length > 1 ? args[1] : PairingInfo.generateToken());
  host.destination = DestinationLayout(dest, FolderLayout.yearMonth);
  host.ledger = await Ledger.open(dest);
  host.library = LibraryIndex(dest);
  host.thumbnails = ThumbnailService(dest);
  final server = SyncServer(host);
  final port = await server.start();
  final ips = <String>['10.0.2.2'];
  for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    ips.addAll(i.addresses.map((a) => a.address));
  }
  final info = PairingInfo(pcName: host.pcName, hosts: ips, port: port, token: host.token);
  stdout.writeln('DESTINO: $dest');
  stdout.writeln('PUERTO: $port');
  stdout.writeln('CODIGO: ${info.encodeManual()}');
  stdout.writeln('QR: ${info.encode()}');
}
