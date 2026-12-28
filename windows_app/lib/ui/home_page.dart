import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gi_core/gi_core.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../google/google_photos_source.dart';
import '../services/app_controller.dart';
import '../services/system_info.dart';
import 'phone_status.dart';
import 'cleanup_page.dart';
import 'cloud_page.dart';
import 'gallery_page.dart';
import 'settings_dialog.dart';
import 'share_dialog.dart';
import 'update_dialogs.dart';
import '../services/update_controller.dart';
import 'theme.dart';

typedef FolderPicker = Future<String?> Function();
typedef FolderOpener = Future<void> Function(String path);

/// Pestañas de la ventana principal: Inicio · Galería · Google Fotos · Limpieza.
class HomeTabs extends InheritedWidget {
  final int current;
  final void Function(int tab) go;
  final VoidCallback back;
  const HomeTabs({super.key, required this.current, required this.go, required this.back, required super.child});

  static const home = 0, gallery = 1, google = 2, cleanup = 3;

  static HomeTabs? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<HomeTabs>();

  @override
  bool updateShouldNotify(HomeTabs old) => old.current != current;
}

/// "Volver": dentro de una pestaña regresa a la anterior; en una ventana aparte, la cierra.
void goBackFrom(BuildContext context) {
  final tabs = HomeTabs.maybeOf(context);
  if (tabs != null) {
    tabs.back();
  } else {
    Navigator.of(context).maybePop();
  }
}

class HomePage extends StatefulWidget {
  final AppController controller;
  final FolderPicker pickFolder;
  final FolderOpener openFolder;
  final UpdateController? updates;

  const HomePage({super.key, required this.controller, required this.pickFolder, required this.openFolder, this.updates});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = HomeTabs.home;
  int _previous = HomeTabs.home;
  final Set<int> _built = {HomeTabs.home};

  void _go(int t) {
    if (t == _tab) return;
    setState(() {
      _previous = _tab;
      _tab = t;
      _built.add(t);
    });
  }

  void _back() => _go(_previous == _tab ? HomeTabs.home : _previous);

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return HomeTabs(
      current: _tab,
      go: _go,
      back: _back,
      child: Scaffold(
        body: ColoredBox(
          color: GiColors.bg,
          child: SafeArea(
            child: Column(
              children: [
                ListenableBuilder(listenable: controller, builder: (context, _) => _TopBar(controller: controller, updates: widget.updates, tab: _tab, onTab: _go)),
                if (widget.updates != null) ListenableBuilder(listenable: widget.updates!, builder: (context, _) => UpdateBanner(updates: widget.updates!)),
                Expanded(
                  child: IndexedStack(
                    index: _tab,
                    children: [
                      ListenableBuilder(listenable: controller, builder: (context, _) => _homeBody()),
                      _built.contains(HomeTabs.gallery) ? GalleryPage(controller: controller, launcher: debugGalleryLauncher ?? defaultFileLauncher, embedded: true) : const SizedBox(),
                      _built.contains(HomeTabs.google) ? GooglePhotosPage(controller: controller, embedded: true) : const SizedBox(),
                      _built.contains(HomeTabs.cleanup) ? CleanupPage(controller: controller, embedded: true) : const SizedBox(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _homeBody() {
    final controller = widget.controller;
    final pickFolder = widget.pickFolder;
    final openFolder = widget.openFolder;
    return LayoutBuilder(builder: (context, c) {
                      final wide = c.maxWidth > 980;
                      final left = _PairingColumn(controller: controller);
                      final right = _MigrationColumn(controller: controller, pickFolder: pickFolder, openFolder: openFolder);
                      return SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                        child: wide
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(width: 400, child: left),
                                  const SizedBox(width: 22),
                                  Expanded(child: right),
                                ],
                              )
                            : Column(children: [left, const SizedBox(height: 22), right]),
                      );
    });
  }
}

class _TopBar extends StatelessWidget {
  final AppController controller;
  final UpdateController? updates;
  final int tab;
  final void Function(int) onTab;
  const _TopBar({required this.controller, this.updates, required this.tab, required this.onTab});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 16, 12),
      child: Row(
        children: [
          ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.asset('assets/logo.png', width: 42, height: 42)),
          const SizedBox(width: 12),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: ShaderMask(
                shaderCallback: (r) => GiColors.brandGradient.createShader(r),
                child: const Text('Inf Gallery', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 23, fontWeight: FontWeight.w800, color: Colors.white)),
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: GiColors.card, borderRadius: BorderRadius.circular(24)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              _TabButton(key: const Key('tabHome'), icon: Icons.home_rounded, label: 'Inicio', selected: tab == HomeTabs.home, onTap: () => onTab(HomeTabs.home)),
              _TabButton(key: const Key('btnOpenGallery'), icon: Icons.photo_library_rounded, label: 'Galería', selected: tab == HomeTabs.gallery, onTap: () => onTab(HomeTabs.gallery)),
              _TabButton(key: const Key('tabGoogle'), icon: Icons.cloud_rounded, label: 'Google Fotos', selected: tab == HomeTabs.google, onTap: () => onTab(HomeTabs.google)),
              _TabButton(key: const Key('tabCleanup'), icon: Icons.auto_awesome_rounded, label: 'Limpieza', selected: tab == HomeTabs.cleanup, onTap: () => onTab(HomeTabs.cleanup)),
            ]),
          ),
          const SizedBox(width: 8),
          IconButton(
            key: const Key('btnShareApp'),
            tooltip: 'Compartir la app',
            iconSize: 24,
            onPressed: () => showDialog<void>(context: context, builder: (_) => const ShareDialog()),
            icon: const Icon(Icons.ios_share_rounded),
          ),
          IconButton(
            key: const Key('btnSettings'),
            tooltip: 'Ajustes',
            iconSize: 28,
            onPressed: () => showDialog(context: context, builder: (_) => SettingsDialog(controller: controller, updates: updates)),
            icon: const Icon(Icons.settings_rounded),
          ),
        ],
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _TabButton({super.key, required this.icon, required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => Tooltip(
        message: label,
        child: GiPress(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(color: selected ? Colors.white : Colors.transparent, borderRadius: BorderRadius.circular(20)),
            child: LayoutBuilder(builder: (context, _) {
              final narrow = MediaQuery.sizeOf(context).width < 1100;
              return Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 18, color: selected ? Colors.black : GiColors.textDim),
                if (!narrow || selected) ...[
                  const SizedBox(width: 6),
                  Text(label, style: TextStyle(fontWeight: selected ? FontWeight.w600 : FontWeight.w500, color: selected ? Colors.black : GiColors.textDim)),
                ],
              ]);
            }),
          ),
        ),
      );
}

class _PairingColumn extends StatelessWidget {
  final AppController controller;
  const _PairingColumn({required this.controller});

  @override
  Widget build(BuildContext context) {
    final connected = controller.isPhoneConnected;
    return StepCard(
      step: 1,
      title: 'Conecta tu celular',
      icon: Icons.qr_code_2_rounded,
      done: connected,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _QrBox(controller: controller),
          PhoneStatus(device: controller.pairedDevice, connected: connected),
          if (controller.showOldCodeNotice) ...[
            const SizedBox(height: 12),
            Container(
              key: const Key('oldCodeBanner'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: GiColors.red.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
              child: const Row(children: [
                Icon(Icons.qr_code_scanner_rounded, color: GiColors.red),
                SizedBox(width: 10),
                Expanded(
                  child: Text('Un celular usó un código viejo: escanea este QR otra vez.',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ),
              ]),
            ),
          ],
          if (!controller.firewallOk && !connected) ...[
            const SizedBox(height: 12),
            Container(
              key: const Key('firewallBanner'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: GiColors.amber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Row(children: [
                  Icon(Icons.shield_rounded, color: GiColors.amber, size: 20),
                  SizedBox(width: 8),
                  Expanded(child: Text('¿El celular se queda en "Conectando…"?', style: TextStyle(fontWeight: FontWeight.w700))),
                ]),
                const SizedBox(height: 4),
                const Text('Puede ser el Firewall. Windows te pedirá confirmar.',
                    style: TextStyle(color: GiColors.textDim, fontSize: 12.5)),
                const SizedBox(height: 8),
                FilledButton.icon(
                  key: const Key('btnFixFirewall'),
                  onPressed: controller.fixingFirewall ? null : controller.fixFirewall,
                  style: FilledButton.styleFrom(backgroundColor: GiColors.amber, foregroundColor: Colors.black),
                  icon: controller.fixingFirewall ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.verified_user_rounded),
                  label: const Text('Permitir conexión del celular'),
                ),
              ]),
            ),
          ],
          if (!connected) ...[
            const SizedBox(height: 14),
            const Text('En la app del celular toca "Sincronizar con PC" y escanea este código, en el mismo Wi-Fi.', style: TextStyle(color: GiColors.textDim, height: 1.4)),
          ],
          if (controller.manualCode != null && !connected) ...[
            const SizedBox(height: 10),
            Row(children: [
              const Icon(Icons.keyboard_rounded, size: 16, color: GiColors.textDim),
              const SizedBox(width: 6),
              Expanded(
                child: SelectableText('Código manual: ${controller.manualCode}', key: const Key('manualCode'), style: const TextStyle(color: GiColors.textDim, fontSize: 12)),
              ),
              IconButton(
                key: const Key('btnCopyCode'),
                tooltip: 'Copiar código',
                iconSize: 18,
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: controller.manualCode!));
                  if (context.mounted) {
                    giToast(context, 'Código copiado', ok: true);
                  }
                },
                icon: const Icon(Icons.copy_rounded),
              ),
            ]),
          ],
          if (controller.localReceived > 0) ...[
            const SizedBox(height: 12),
            _InfoPill(
              icon: Icons.phone_android_rounded,
              color: GiColors.cyan,
              text: 'Del celular: ${controller.localReceived} archivos (${SystemInfo.formatBytes(controller.localBytes)})',
            ),
          ],
        ],
      ),
    );
  }
}

/// El código QR. Con el celular ya conectado se guarda detrás de un botón.
class _QrBox extends StatefulWidget {
  final AppController controller;
  const _QrBox({required this.controller});
  @override
  State<_QrBox> createState() => _QrBoxState();
}

class _QrBoxState extends State<_QrBox> {
  bool _show = false;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final qr = controller.qrPayload;
    final hidden = controller.isPhoneConnected && !_show;
    return AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
      alignment: Alignment.topCenter,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!hidden) ...[
          Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 400),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
              ),
              child: qr == null
                  ? SizedBox(
                      width: 250,
                      height: 250,
                      child: Center(
                        child: Text(controller.serverError ?? 'Preparando código…', textAlign: TextAlign.center, style: const TextStyle(color: Colors.black87)),
                      ),
                    )
                  : QrImageView(
                      key: const Key('pairingQr'),
                      data: qr,
                      size: 250,
                      backgroundColor: Colors.white,
                      eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.circle, color: Color(0xFF5B21B6)),
                      dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.circle, color: Color(0xFF1E1B4B)),
                      embeddedImage: const AssetImage('assets/logo.png'),
                      embeddedImageStyle: const QrEmbeddedImageStyle(size: Size(46, 46)),
                      errorCorrectionLevel: QrErrorCorrectLevel.H,
                    ),
            ),
          ),
          const SizedBox(height: 18),
        ],
        if (controller.isPhoneConnected)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('btnToggleQr'),
              onPressed: () => setState(() => _show = !_show),
              icon: const Icon(Icons.qr_code_2_rounded, size: 18),
              label: Text(_show ? 'Ocultar código' : 'Mostrar código'),
            ),
          ),
      ]),
    );
  }
}

class _InfoPill extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;
  const _InfoPill({required this.icon, required this.color, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: GiColors.tile, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 8),
        Expanded(child: Text(text)),
      ]),
    );
  }
}

class _MigrationColumn extends StatelessWidget {
  final AppController controller;
  final FolderPicker pickFolder;
  final FolderOpener openFolder;
  const _MigrationColumn({required this.controller, required this.pickFolder, required this.openFolder});

  void _snack(BuildContext context, String msg, {bool error = false}) {
    giToast(context, msg, error: error);
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final free = c.destinationRoot != null ? SystemInfo.freeBytes(c.destinationRoot!) : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StepCard(
          step: 2,
          title: 'Carpeta de tus fotos',
          icon: Icons.folder_rounded,
          done: c.hasDestination,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                c.destinationRoot ?? 'Aún no elegiste una carpeta',
                key: const Key('destinationText'),
                style: TextStyle(fontSize: 15, color: c.hasDestination ? Colors.white : GiColors.textDim, fontWeight: FontWeight.w600),
              ),
              if (free != null) ...[
                const SizedBox(height: 4),
                Text('Espacio libre: ${SystemInfo.formatBytes(free)}${free < 110 * 1024 * 1024 * 1024 ? '  ·  Puede no alcanzar' : ''}',
                    style: TextStyle(color: free < 110 * 1024 * 1024 * 1024 ? GiColors.amber : GiColors.textDim, fontSize: 12.5)),
              ],
              const SizedBox(height: 12),
              Wrap(spacing: 10, runSpacing: 10, children: [
                FilledButton.icon(
                  key: const Key('btnChooseFolder'),
                  style: c.hasDestination ? FilledButton.styleFrom(backgroundColor: GiColors.tile) : null,
                  onPressed: c.isMigrating
                      ? null
                      : () async {
                          final path = await pickFolder();
                          if (path == null) return;
                          final err = await c.chooseDestination(path);
                          if (err != null && context.mounted) _snack(context, err, error: true);
                        },
                  icon: const Icon(Icons.create_new_folder_rounded),
                  label: Text(c.hasDestination ? 'Cambiar carpeta' : 'Elegir carpeta'),
                ),
                if (c.hasDestination)
                  OutlinedButton.icon(
                    key: const Key('btnOpenGallery2'),
                    onPressed: () => openGallery(context, c),
                    icon: const Icon(Icons.photo_library_rounded),
                    label: const Text('Ver mis fotos'),
                  ),
                if (c.hasDestination)
                  OutlinedButton.icon(
                    key: const Key('btnOpenFolder'),
                    onPressed: () => openFolder(c.destinationRoot!),
                    icon: const Icon(Icons.open_in_new_rounded),
                    label: const Text('Abrir carpeta'),
                  ),
              ]),
            ],
          ),
        ),
        const SizedBox(height: 22),
        _GoogleCard(controller: c),
        const SizedBox(height: 22),
        _ProgressCard(controller: c, onError: (m) => _snack(context, m, error: true)),
        if (c.stuckItems.isNotEmpty) ...[
          const SizedBox(height: 22),
          _StuckCard(controller: c, onError: (m) => _snack(context, m, error: true)),
        ],
        if (c.drive != null) ...[
          const SizedBox(height: 22),
          _DriveCard(controller: c, onError: (m) => _snack(context, m, error: true)),
        ],
      ],
    );
  }
}

/// Fotos que Google no deja bajar: se muestran con su motivo, sin bloquear la migración.
class _StuckCard extends StatelessWidget {
  final AppController controller;
  final void Function(String) onError;
  const _StuckCard({required this.controller, required this.onError});

  static String _reason(String? e) {
    final t = (e ?? '').toLowerCase();
    if (t.contains('enlace de descarga') || t.contains('no entregó')) return 'Google no entrega el archivo original (a veces pasa con videos que Google aún procesa o fotos dañadas en Google).';
    if (t.contains('verific') || t.contains('incomplet') || t.contains('formato')) return 'La copia bajada no pasó la verificación (archivo dañado o incompleto en Google).';
    if (t.contains('espacio')) return 'No había espacio en el disco de la laptop.';
    if (t.contains('429') || t.contains('too many')) return 'Google limitó las descargas en ese momento.';
    if (t.contains('http 404') || t.contains('http 410')) return 'Google ya no tiene ese archivo.';
    return e == null || e.isEmpty ? 'Motivo desconocido.' : e;
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final items = c.stuckItems;
    return StepCard(
      title: 'No se pudieron bajar (${items.length})',
      icon: Icons.report_problem_rounded,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
          'Fallaron en varios intentos y siguen en Google Fotos. No frenan la migración.',
          key: const Key('stuckText'),
          style: const TextStyle(color: GiColors.textDim, fontSize: 12.5),
        ),
        const SizedBox(height: 8),
        for (final r in items.take(30))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.error_outline_rounded, size: 16, color: GiColors.amber),
              const SizedBox(width: 6),
              Expanded(
                  child: Text(
                      '${r.name ?? r.id.substring(3)} — ${r.status == ItemStatus.saved ? 'Ya está a salvo en tu laptop, pero Google no deja borrarla de Google Fotos.' : _reason(r.error)}',
                      style: const TextStyle(fontSize: 12.5))),
            ]),
          ),
        if (items.length > 30) Text('… y ${items.length - 30} más', style: const TextStyle(color: GiColors.textDim, fontSize: 12)),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            key: const Key('btnRetryStuck'),
            onPressed: c.isMigrating
                ? null
                : () async {
                    final err = await c.retryStuck();
                    if (err != null) onError(err);
                  },
            icon: const Icon(Icons.refresh_rounded),
            label: Text('Reintentar estas ${items.length}'),
          ),
        ),
      ]),
    );
  }
}

/// Google Drive: también se copian sus imágenes y videos (Drive nunca se borra).
class _DriveCard extends StatelessWidget {
  final AppController controller;
  final void Function(String) onError;
  const _DriveCard({required this.controller, required this.onError});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final p = c.driveProgress;
    final running = c.isDriveRunning;
    final (text, color) = switch (p.state) {
      _ when !c.includeDrive => ('Desactivado: solo se copia Google Fotos.', GiColors.textDim),
      EngineState.running when p.counting => ('Contando tus fotos y videos de Drive… ${p.googleTotal}', GiColors.cyan),
      EngineState.running => ('Copiando de Drive: faltan ${p.remaining} de ${p.googleTotal}', GiColors.cyan),
      EngineState.pausing || EngineState.paused => ('En pausa', GiColors.amber),
      EngineState.finished when p.remaining > 0 => ('Quedan ${p.remaining} por copiar; se reintenta sola', GiColors.amber),
      EngineState.finished => ('Al día: tus ${p.googleTotal} fotos y videos de Drive están en la laptop', GiColors.green),
      EngineState.needsLogin => ('Necesita tu sesión de Google en la ventana de Chrome', GiColors.amber),
      EngineState.error => ('No se pudo leer Drive: ${p.message ?? ''} (se reintenta en 15 min)', GiColors.red),
      EngineState.idle => (c.isMigrating ? 'Empieza cuando termine Google Fotos.' : 'Listo: copiará tus fotos y videos de Drive.', GiColors.textDim),
    };
    final total = p.googleTotal;
    final done = total == 0 ? 0.0 : ((total - p.remaining) / total).clamp(0.0, 1.0);
    return StepCard(
      title: 'Google Drive',
      icon: Icons.add_to_drive_rounded,
      trailing: Tooltip(message: 'Incluir Drive', child: Switch(key: const Key('switchDrive'), value: c.includeDrive, onChanged: (v) => c.setIncludeDrive(v))),
      done: p.state == EngineState.finished && p.remaining == 0 && total > 0,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(text, key: const Key('driveStatus'), style: TextStyle(fontWeight: FontWeight.w700, color: color)),
        if (running || total > 0) ...[
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(minHeight: 8, value: p.counting ? null : done, color: GiColors.cyan, backgroundColor: Colors.white10),
          ),
          const SizedBox(height: 6),
          Text('${p.migrated} copiadas desde Drive', style: const TextStyle(color: GiColors.textDim, fontSize: 12)),
        ],
        const SizedBox(height: 10),
        Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilledButton.icon(
            key: const Key('btnDriveNow'),
            onPressed: running || !c.includeDrive
                ? null
                : () async {
                    final err = await c.startDrive();
                    if (err != null) onError(err);
                  },
            icon: const Icon(Icons.cloud_download_rounded),
            label: const Text('Copiar ahora'),
          ),
        ]),
      ]),
    );
  }
}

class _GoogleCard extends StatelessWidget {
  final AppController controller;
  const _GoogleCard({required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final state = c.googleState;
    final (label, color, icon) = switch (state) {
      GoogleConnState.loggedIn => ('Conectado${c.googleAccount != null ? ' como ${c.googleAccount}' : ''}', GiColors.green, Icons.verified_rounded),
      GoogleConnState.browserOpen => ('Inicia sesión con tu cuenta de Google en la ventana de Chrome', GiColors.amber, Icons.login_rounded),
      GoogleConnState.disconnected => ('Sin conectar', GiColors.textDim, Icons.cloud_off_rounded),
    };
    return StepCard(
      step: 3,
      title: 'Google Fotos',
      icon: Icons.cloud_rounded,
      done: state == GoogleConnState.loggedIn,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Icon(icon, color: color),
            const SizedBox(width: 10),
            Expanded(child: Text(label, key: const Key('googleStatus'), style: TextStyle(color: color, fontWeight: FontWeight.w600))),
          ]),
          if (c.googleError != null) ...[
            const SizedBox(height: 8),
            Text(c.googleError!, style: const TextStyle(color: GiColors.red)),
          ],
          const SizedBox(height: 12),
          if (state != GoogleConnState.loggedIn && c.chromeAccount.isNotEmpty) ...[
            Row(key: const Key('chromeAccountHint'), children: [
              const Icon(Icons.account_circle_rounded, size: 18, color: GiColors.cyan),
              const SizedBox(width: 6),
              Expanded(child: Text('Se usará la cuenta de tu Chrome: ${c.chromeAccount}', style: const TextStyle(fontWeight: FontWeight.w600))),
            ]),
            const SizedBox(height: 6),
          ],
          if (state != GoogleConnState.loggedIn) Text(
            c.chromeAccount.isNotEmpty
                ? 'Tu correo ya viene puesto: solo confírmalo. Es una sola vez y el programa nunca ve tu contraseña.'
                : 'Entra con tu Gmail en la ventana de Google. Es una sola vez y el programa nunca ve tu contraseña.',
            style: TextStyle(color: GiColors.textDim.withValues(alpha: 0.9), fontSize: 12.5, height: 1.35),
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 10, children: [
            FilledButton.icon(
              key: const Key('btnConnectGoogle'),
              onPressed: c.openingBrowser ? null : c.connectGoogle,
              style: state == GoogleConnState.loggedIn ? FilledButton.styleFrom(backgroundColor: GiColors.tile) : null,
              icon: c.openingBrowser ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.open_in_browser_rounded),
              label: Text(state == GoogleConnState.loggedIn ? 'Ver ventana de Google' : 'Iniciar sesión con Google'),
            ),
            OutlinedButton.icon(
              key: const Key('btnOpenCleanup'),
              onPressed: () => HomeTabs.maybeOf(context)?.go(HomeTabs.cleanup),
              icon: const Icon(Icons.auto_awesome_rounded),
              label: const Text('Asistente de limpieza'),
            ),
            OutlinedButton.icon(
              key: const Key('btnOpenCloud'),
              onPressed: () => HomeTabs.maybeOf(context)?.go(HomeTabs.google),
              icon: const Icon(Icons.photo_library_rounded),
              label: const Text('Ver mis fotos de Google'),
            ),
          ]),
        ],
      ),
    );
  }
}

class _ProgressCard extends StatelessWidget {
  final AppController controller;
  final void Function(String) onError;
  const _ProgressCard({required this.controller, required this.onError});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final p = c.progress;
    final running = c.isMigrating;
    // Si al terminar quedaron fotos en Google, nunca se muestra 100 %.
    // El avance se mide contra el conteo real de Google Fotos: fotos en la laptop
    // frente a las que todavía faltan. Nunca 100 % si queda alguna.
    final counted = p.googleTotal > 0 || p.state == EngineState.finished;
    final pending = p.remaining;
    final leftover = p.state == EngineState.finished && p.remaining > 0;
    final total = p.migrated + pending;
    final ratio = p.counting || (running && !counted)
        ? 0.0
        : total == 0
            ? (p.state == EngineState.finished ? 1.0 : 0.0)
            : min(pending > 0 ? 0.99 : 1.0, p.migrated / total);
    final eta = p.bytesPerSecond > 0 && pending > 0 && p.migrated > 0 ? Duration(seconds: (pending * (p.bytes / max(1, p.migrated)) / p.bytesPerSecond).round()) : null;

    final (stateText, stateColor) = switch (p.state) {
      EngineState.idle => (p.migrated > 0 ? 'Listo para continuar donde te quedaste' : 'Listo para empezar', GiColors.textDim),
      EngineState.running when p.counting => ('Contando tus fotos en Google Fotos… ${p.googleTotal}', GiColors.cyan),
      EngineState.running => ('Migrando foto por foto…', GiColors.cyan),
      EngineState.pausing => ('Pausando de forma segura…', GiColors.amber),
      EngineState.paused => ('En pausa — el avance está guardado', GiColors.amber),
      EngineState.needsLogin => ('Necesita que inicies sesión en Google', GiColors.amber),
      EngineState.finished when leftover => ('Quedan ${p.remaining} foto(s) por bajar — se reintenta sola', GiColors.amber),
      EngineState.finished => ('¡Migración completa!', GiColors.green),
      EngineState.error => ('Detenido', GiColors.red),
    };

    return StepCard(
      step: 4,
      title: 'Migración',
      icon: Icons.swap_horiz_rounded,
      done: p.state == EngineState.finished && !leftover,
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(color: GiColors.tile, borderRadius: BorderRadius.circular(20)),
        child: Text(
            switch (c.deleteMode) {
              DeleteMode.permanent => 'Borrado permanente',
              DeleteMode.keep => 'Solo copiar',
              DeleteMode.trash => 'Enviar a papelera',
            },
            key: const Key('deleteModeChip'),
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _Ring(ratio: ratio, migrated: p.migrated, active: running),
              const SizedBox(width: 24),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(stateText, key: const Key('engineState'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: stateColor)),
                    if (p.googleTotal > 0 && !p.counting) ...[
                      const SizedBox(height: 4),
                      Text('Tu Google Fotos: ${p.googleTotal} foto(s) · faltan ${p.remaining} por pasar a la laptop',
                          key: const Key('engineCount'), style: const TextStyle(color: GiColors.textDim)),
                    ],
                    if (p.message != null && p.state != EngineState.running) ...[
                      const SizedBox(height: 4),
                      Text(p.message!, key: const Key('engineMessage'), style: const TextStyle(color: GiColors.textDim)),
                    ],
                    const SizedBox(height: 14),
                    Wrap(spacing: 10, runSpacing: 10, children: [
                      GiStat(label: 'Migradas', value: '${p.migrated}'),
                      GiStat(label: 'Pendientes', value: !counted ? '—' : '$pending'),
                      if (p.failed > 0) GiStat(label: 'Errores', value: '${p.failed}', color: GiColors.red),
                      GiStat(label: 'Transferido', value: SystemInfo.formatBytes(p.bytes)),
                      if (running) GiStat(label: 'Velocidad', value: '${SystemInfo.formatBytes(p.bytesPerSecond)}/s'),
                      if (running && p.active > 1) GiStat(key: const Key('statActive'), label: 'A la vez', value: '${p.active} fotos'),
                      if (running && eta != null) GiStat(label: 'Tiempo restante', value: SystemInfo.formatDuration(eta)),
                    ]),
                  ],
                ),
              ),
            ],
          ),
          if (running && p.currentName != null) ...[
            const SizedBox(height: 16),
            Row(children: [
              const Icon(Icons.image_rounded, size: 18, color: GiColors.textDim),
              const SizedBox(width: 8),
              Expanded(child: Text(p.active > 1 ? 'Bajando ${p.active} fotos a la vez · ${p.currentName!}' : p.currentName!, overflow: TextOverflow.ellipsis)),
              if (p.currentTotal != null) Text('${SystemInfo.formatBytes(p.currentReceived)} / ${SystemInfo.formatBytes(p.currentTotal!)}', style: const TextStyle(color: GiColors.textDim)),
            ]),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                minHeight: 8,
                value: p.currentTotal != null && p.currentTotal! > 0 ? (p.currentReceived / p.currentTotal!).clamp(0.0, 1.0) : null,
              ),
            ),
          ],
          const SizedBox(height: 18),
          Wrap(spacing: 12, runSpacing: 12, children: [
            if (!running)
              FilledButton.icon(
                key: const Key('btnStart'),
                onPressed: () async {
                  final err = await c.startMigration();
                  if (err != null) onError(err);
                },
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(p.migrated > 0 || p.state == EngineState.paused ? 'Continuar migración' : 'Empezar migración'),
              ),
            if (running)
              FilledButton.icon(
                key: const Key('btnPause'),
                onPressed: p.state == EngineState.pausing ? null : c.pauseMigration,
                style: FilledButton.styleFrom(backgroundColor: GiColors.tile),
                icon: const Icon(Icons.pause_rounded),
                label: const Text('Pausar'),
              ),
          ]),
          const SizedBox(height: 16),
          _WatchBox(controller: c),
          if (p.log.isNotEmpty) ...[
            const SizedBox(height: 14),
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                key: const Key('logTile'),
                tilePadding: EdgeInsets.zero,
                title: const Text('Registro', style: TextStyle(color: GiColors.textDim)),
                children: [
                  Container(
                    height: 180,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(12)),
                    child: ListView(
                      reverse: true,
                      children: [for (final l in p.log.reversed) Text(l, style: const TextStyle(fontFamily: 'Consolas', fontSize: 12))],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Interruptor "Traer automáticamente fotos nuevas" de Google Fotos.
class _WatchBox extends StatelessWidget {
  final AppController controller;
  const _WatchBox({required this.controller});

  String _ago(DateTime? t) {
    if (t == null) return 'todavía no';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'hace unos segundos';
    if (d.inMinutes < 60) return 'hace ${d.inMinutes} min';
    return 'hace ${d.inHours} h';
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final on = c.autoWatch;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: BoxDecoration(
        color: GiColors.tile,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(children: [
        Icon(on ? Icons.autorenew_rounded : Icons.sync_disabled_rounded, color: on ? GiColors.cyan : GiColors.textDim),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Traer solas las fotos nuevas', style: TextStyle(fontWeight: FontWeight.w700)),
            Text(
              on
                  ? 'Cada ${c.watchInterval.inMinutes} min · Última revisión: ${_ago(c.lastWatch)}'
                  : 'Desactivado',
              key: const Key('watchText'),
              style: const TextStyle(color: GiColors.textDim, fontSize: 12.5),
            ),
          ]),
        ),
        TextButton(
          key: const Key('btnCheckNow'),
          onPressed: c.isMigrating || !c.hasDestination || c.googleState != GoogleConnState.loggedIn ? null : c.checkForNewPhotos,
          child: const Text('Revisar ahora'),
        ),
        Switch(key: const Key('switchWatch'), value: on, onChanged: (v) => c.setAutoWatch(v)),
      ]),
    );
  }
}

class _Ring extends StatelessWidget {
  final double ratio;
  final int migrated;
  final bool active;
  const _Ring({required this.ratio, required this.migrated, required this.active});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 150,
      height: 150,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: ratio),
        duration: const Duration(milliseconds: 600),
        builder: (context, v, _) => CustomPaint(
          painter: _RingPainter(v),
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('${(v * 100).toStringAsFixed(0)}%', style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
              Text('$migrated fotos', style: const TextStyle(color: GiColors.textDim, fontSize: 12)),
            ]),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double v;
  _RingPainter(this.v);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final stroke = 14.0;
    final r = rect.deflate(stroke / 2);
    canvas.drawArc(
        r,
        0,
        2 * pi,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = Colors.white10);
    if (v > 0) {
      canvas.drawArc(
          r,
          -pi / 2,
          2 * pi * v,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = stroke
            ..strokeCap = StrokeCap.round
            ..shader = const SweepGradient(colors: [GiColors.pink, GiColors.orange, GiColors.violet, GiColors.cyan, GiColors.pink], transform: GradientRotation(-pi / 2)).createShader(rect));
    }
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) => old.v != v;
}

/// Abre el Explorador de Windows en la carpeta.
Future<void> openInExplorer(String path) async {
  if (Platform.isWindows) {
    await Process.start('explorer.exe', [path], mode: ProcessStartMode.detached);
  }
}
