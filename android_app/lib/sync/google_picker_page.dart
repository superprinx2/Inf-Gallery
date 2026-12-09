import 'dart:async';
import 'dart:io';

import 'package:aves/sync/google_phone_library.dart';
import 'package:aves/sync/google_picker.dart';
import 'package:aves/sync/sync_controller.dart';
import 'package:aves/sync/sync_page.dart' show GiColors, GiSyncPage, formatBytes;
import 'package:gi_core/gi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

const String kGoogleSetupGuideUrl = 'https://github.com/superprinx2/Inf-Gallery/blob/main/docs/CONFIGURAR_GOOGLE.md';

/// A dónde van las fotos elegidas: verlas en la app (celular) o pasar los originales a la laptop.
enum GiPickerDest { phone, laptop }

enum _Step { intro, signingIn, readyToPick, waiting, transferring, done, error }

/// "Elegir fotos con mi cuenta de Google": usa la cuenta de Gmail del celular y el
/// Selector oficial de Google Fotos; las fotos elegidas se envían verificadas a la laptop.
class GiGooglePickerPage extends StatefulWidget {
  static const routeName = '/gi_google_picker';
  final SyncController? controller;
  final Future<String> Function()? authorizeOverride;
  final GooglePhotosPickerApi Function(String token)? apiFactory;
  final Future<void> Function(Uri uri)? openUrlOverride;
  final Future<Directory> Function()? tempDirOverride;

  /// Si se indica, empieza directo a iniciar sesión con ese destino.
  final GiPickerDest? autoStart;

  const GiGooglePickerPage({super.key, this.controller, this.authorizeOverride, this.apiFactory, this.openUrlOverride, this.tempDirOverride, this.autoStart});

  @override
  State<GiGooglePickerPage> createState() => _GiGooglePickerPageState();
}

class _GiGooglePickerPageState extends State<GiGooglePickerPage> with WidgetsBindingObserver {
  SyncController get c => widget.controller ?? SyncController.instance;
  _Step _step = _Step.intro;
  String? _error;
  bool _needsSetup = false;
  GooglePhotosPickerApi? _api;
  PickerSession? _session;
  Timer? _poll;
  List<PickedItem> _items = [];
  int _sent = 0, _failed = 0, _bytes = 0;
  String? _current;
  double _currentRatio = 0;
  bool _cancel = false;
  GiPickerDest _dest = GiPickerDest.phone;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final auto = widget.autoStart;
    if (auto != null) WidgetsBinding.instance.addPostFrameCallback((_) => _signIn(dest: auto));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    final s = _session;
    if (s != null) unawaited(_api?.deleteSession(s.id));
    _api?.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Al volver del selector de Google, revisar enseguida si ya elegiste.
    if (state == AppLifecycleState.resumed && _step == _Step.waiting) _checkSession();
  }

  /// "Volver a intentar": si ya habías elegido en Google, se sigue desde ahí.
  void _retry() {
    final s = _session;
    if (s != null && _api != null && _items.isEmpty) {
      _netFails = 0;
      setState(() => _step = _Step.waiting);
      _poll?.cancel();
      _poll = Timer.periodic(s.pollInterval, (_) => _checkSession());
      _checkSession();
    } else {
      setState(() => _step = _Step.intro);
    }
  }

  void _fail(Object e) {
    _poll?.cancel();
    setState(() {
      _step = _Step.error;
      _error = '$e';
      _needsSetup = e is PickerException && e.needsSetup;
    });
  }

  Future<void> _signIn({GiPickerDest? dest}) async {
    _dest = dest ?? _dest;
    if (_dest == GiPickerDest.laptop && c.pairing == null) {
      _fail('Primero vincula tu laptop: los originales que elijas se guardarán allí.');
      return;
    }
    setState(() {
      _step = _Step.signingIn;
      _error = null;
    });
    try {
      final token = await (widget.authorizeOverride ?? GoogleAccountAuth.authorize)();
      _api?.close();
      _api = (widget.apiFactory ?? (t) => GooglePhotosPickerApi(t))(token);
      _session = await _api!.createSession();
      if (!mounted) return;
      setState(() => _step = _Step.readyToPick);
    } catch (e) {
      if (mounted) _fail(e);
    }
  }

  Future<void> _openPicker() async {
    final s = _session;
    if (s == null) return;
    // "/autoclose" hace que el selector de Google se cierre solo al terminar.
    final uri = Uri.parse(s.pickerUri.endsWith('/') ? '${s.pickerUri}autoclose' : '${s.pickerUri}/autoclose');
    await (widget.openUrlOverride ?? (u) => launchUrl(u, mode: LaunchMode.externalApplication))(uri);
    if (!mounted) return;
    setState(() => _step = _Step.waiting);
    _poll?.cancel();
    _poll = Timer.periodic(s.pollInterval, (_) => _checkSession());
  }

  bool _checking = false;
  int _netFails = 0;

  Future<void> _checkSession() async {
    final s = _session;
    // Una sola revisión a la vez (el temporizador, el botón y volver a la app pueden coincidir).
    if (s == null || _api == null || _checking || _step != _Step.waiting) return;
    _checking = true;
    try {
      final PickerSession now;
      try {
        now = await _api!.getSession(s.id);
        _netFails = 0;
      } catch (e) {
        // Un corte al volver del selector no es un error: se sigue esperando.
        if (e is! PickerException || e.message.startsWith('Sin conexión')) {
          if (++_netFails < 8) return;
        }
        rethrow;
      }
      if (!now.itemsSet || _step != _Step.waiting) return;
      _poll?.cancel();
      if (mounted) setState(() => _step = _Step.transferring);
      final items = await _api!.listItems(s.id);
      if (!mounted) return;
      _items = items;
      await _transfer();
    } catch (e) {
      if (mounted) _fail(e);
    } finally {
      _checking = false;
    }
  }

  Future<void> _saveToPhone() async {
    setState(() {
      _step = _Step.transferring;
      _sent = 0;
      _failed = 0;
      _bytes = 0;
      _cancel = false;
    });
    var done = 0;
    final added = await GooglePhoneLibrary.instance.addPicked(_api!, _items, cancelled: () => _cancel || !mounted, onProgress: (d, total, name) {
      done = d;
      if (mounted) {
        setState(() {
          _current = name;
          _currentRatio = 0;
          _sent = d;
        });
      }
    });
    _sent = added;
    _failed = 0;
    if (done < _items.length && !_cancel) _failed = _items.length - done;
    final s = _session;
    if (s != null) unawaited(_api?.deleteSession(s.id));
    _session = null;
    if (mounted) setState(() => _step = _Step.done);
  }

  Future<void> _transfer() async {
    if (_dest == GiPickerDest.phone) return _saveToPhone();
    final client = c.client;
    if (client == null) {
      _fail('Vincula tu laptop para guardar las fotos.');
      return;
    }
    setState(() {
      _step = _Step.transferring;
      _sent = 0;
      _failed = 0;
      _bytes = 0;
      _cancel = false;
    });
    final tmpRoot = widget.tempDirOverride != null ? await widget.tempDirOverride!() : await getTemporaryDirectory();
    final dir = Directory('${tmpRoot.path}/google_picker');
    await dir.create(recursive: true);
    for (final it in _items) {
      if (_cancel || !mounted) break;
      setState(() {
        _current = it.filename;
        _currentRatio = 0;
      });
      final f = File('${dir.path}/${it.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}');
      try {
        await _api!.download(it, f, onProgress: (got, total) {
          if (mounted && total > 0) setState(() => _currentRatio = got / total * 0.5);
        });
        final sha = await SyncClient.sha256OfFile(f);
        final taken = dateFromFileName(it.filename) ?? it.created?.toLocal();
        await client.upload(f, name: it.filename, sha256: sha, taken: taken, onProgress: (sent, total) {
          if (mounted && total > 0) setState(() => _currentRatio = 0.5 + sent / total * 0.5);
        });
        _bytes += await f.length();
        _sent++;
      } catch (e) {
        _failed++;
        _error = '${it.filename}: $e';
      } finally {
        try {
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      if (mounted) setState(() {});
    }
    final s = _session;
    if (s != null) unawaited(_api?.deleteSession(s.id));
    _session = null;
    if (mounted) setState(() => _step = _Step.done);
  }

  Future<void> _openGuide() => (widget.openUrlOverride ?? (u) => launchUrl(u, mode: LaunchMode.externalApplication))(Uri.parse(kGoogleSetupGuideUrl));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mi cuenta de Google')),
      body: ListView(padding: const EdgeInsets.all(20), children: [_content()]),
    );
  }

  Widget _big(IconData icon, Color color) => Padding(padding: const EdgeInsets.only(bottom: 14), child: Icon(icon, size: 64, color: color));

  Widget _content() {
    switch (_step) {
      case _Step.intro:
        final paired = c.pairing != null;
        return Column(key: const Key('pickIntro'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _big(Icons.account_circle_rounded, GiColors.violet),
          const Text('Tu Google Fotos en la app', textAlign: TextAlign.center, style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
          const SizedBox(height: 12),
          const Text(
            '1. Eliges tu cuenta de Gmail de este celular (sin escribir contraseña).\n'
            '2. Se abre Google Fotos: marca las fotos y videos que quieras ver (puedes marcar días o meses enteros).\n'
            '3. Aparecen en tu galería, junto a las del celular. No necesitas la laptop.',
            style: TextStyle(height: 1.5),
          ),
          const SizedBox(height: 18),
          FilledButton.icon(
            key: const Key('btnPickSignIn'),
            onPressed: () => _signIn(dest: GiPickerDest.phone),
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16), backgroundColor: GiColors.violet),
            icon: const Icon(Icons.login_rounded),
            label: const Text('Entrar con mi cuenta de Google'),
          ),
          const SizedBox(height: 10),
          if (paired)
            OutlinedButton.icon(
              key: const Key('btnPickToLaptop'),
              onPressed: () => _signIn(dest: GiPickerDest.laptop),
              icon: const Icon(Icons.laptop_windows_rounded),
              label: const Text('Pasar los originales a mi laptop'),
            )
          else
            TextButton.icon(
              key: const Key('btnPickPair'),
              onPressed: () async {
                await Navigator.of(context).push(MaterialPageRoute(builder: (_) => GiSyncPage(controller: c)));
                if (mounted) setState(() {});
              },
              icon: const Icon(Icons.qr_code_scanner_rounded),
              label: const Text('Opcional: vincular laptop para guardar los originales'),
            ),
        ]);
      case _Step.signingIn:
        return const Column(key: Key('pickSigningIn'), children: [
          SizedBox(height: 40),
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('Conectando con tu cuenta de Google…'),
        ]);
      case _Step.readyToPick:
        return Column(key: const Key('pickReady'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _big(Icons.check_circle_rounded, GiColors.green),
          const Text('¡Cuenta conectada!', textAlign: TextAlign.center, style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          Text(_dest == GiPickerDest.phone
              ? 'Ahora se abrirá Google Fotos para que marques las fotos y videos que quieres ver en la app. '
                  'Cuando termines, pulsa "Listo" en Google Fotos y vuelve aquí.'
              : 'Ahora se abrirá Google Fotos para que marques las fotos y videos que quieres pasar a tu laptop. '
                  'Cuando termines, pulsa "Listo" en Google Fotos y vuelve aquí.', textAlign: TextAlign.center),
          const SizedBox(height: 18),
          FilledButton.icon(
            key: const Key('btnOpenPicker'),
            onPressed: _openPicker,
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16), backgroundColor: GiColors.violet),
            icon: const Icon(Icons.photo_library_rounded),
            label: const Text('Elegir fotos en Google Fotos'),
          ),
        ]);
      case _Step.waiting:
        return Column(key: const Key('pickWaiting'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: 20),
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 16),
          const Text('Esperando que elijas tus fotos en Google Fotos…', textAlign: TextAlign.center),
          const SizedBox(height: 16),
          OutlinedButton(key: const Key('btnPickCheck'), onPressed: _checkSession, child: const Text('Ya terminé de elegir')),
          TextButton(key: const Key('btnPickReopen'), onPressed: _openPicker, child: const Text('Volver a abrir el selector')),
        ]);
      case _Step.transferring:
        final total = _items.length;
        return Column(key: const Key('pickTransferring'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _big(Icons.cloud_download_rounded, GiColors.cyan),
          Text(_dest == GiPickerDest.phone ? 'Trayendo $_sent de $total a tu galería…' : 'Pasando ${_sent + _failed + 1 > total ? total : _sent + _failed + 1} de $total a tu laptop…', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
          const SizedBox(height: 12),
          LinearProgressIndicator(value: total == 0 ? null : (_sent + _failed + _currentRatio) / total),
          const SizedBox(height: 8),
          if (_current != null) Text(_current!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 14),
          OutlinedButton(key: const Key('btnPickStop'), onPressed: () => setState(() => _cancel = true), child: const Text('Detener')),
        ]);
      case _Step.done:
        return Column(key: const Key('pickDone'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _big(_failed == 0 ? Icons.task_alt_rounded : Icons.warning_rounded, _failed == 0 ? GiColors.green : GiColors.amber),
          Text(_failed == 0 ? '¡Listo!' : 'Terminado con algunos errores', textAlign: TextAlign.center, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          Text(
              _dest == GiPickerDest.phone
                  ? '$_sent foto(s) nuevas ya se ven en tu galería (pestaña Google Fotos).${_failed > 0 ? '\n$_failed no se pudieron traer.' : ''}'
                  : '$_sent foto(s) guardadas y verificadas en tu laptop (${formatBytes(_bytes)}).${_failed > 0 ? '\n$_failed no se pudieron pasar.' : ''}',
              key: const Key('pickSummary'), textAlign: TextAlign.center),
          if (_failed > 0 && _error != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_error!, style: const TextStyle(color: GiColors.red, fontSize: 12), textAlign: TextAlign.center)),
          const SizedBox(height: 18),
          FilledButton(key: const Key('btnPickMore'), onPressed: _signIn, child: const Text('Elegir más fotos')),
          TextButton(key: const Key('btnPickClose'), onPressed: () => Navigator.of(context).maybePop(_dest == GiPickerDest.phone && _sent > 0), child: Text(_dest == GiPickerDest.phone ? 'Ver mis fotos' : 'Cerrar')),
        ]);
      case _Step.error:
        return Column(key: const Key('pickError'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _big(Icons.error_outline_rounded, GiColors.red),
          Text(_error ?? 'Error', key: const Key('pickErrorText'), textAlign: TextAlign.center),
          const SizedBox(height: 16),
          if (_needsSetup)
            FilledButton.icon(
              key: const Key('btnPickGuide'),
              onPressed: _openGuide,
              icon: const Icon(Icons.menu_book_rounded),
              label: const Text('Abrir la guía de configuración'),
            ),
          OutlinedButton(key: const Key('btnPickRetry'), onPressed: _retry, child: const Text('Volver a intentar')),
        ]);
    }
  }
}
