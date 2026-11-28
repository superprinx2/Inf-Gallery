import 'dart:math';

import 'package:flutter/material.dart';
import 'package:gi_core/gi_core.dart';

import 'theme.dart';

/// Ilustración del celular con un check verde cuando está sincronizado,
/// o una animación de "Esperando sincronización…".
class PhoneStatus extends StatefulWidget {
  final DeviceInfo? device;
  final bool connected;

  const PhoneStatus({super.key, required this.device, required this.connected});

  @override
  State<PhoneStatus> createState() => _PhoneStatusState();
}

class _PhoneStatusState extends State<PhoneStatus>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1600))
    ..repeat();

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final connected = widget.connected && widget.device != null;
    final paired = widget.device != null;
    final title = connected
        ? '¡Sincronizado!'
        : paired
            ? 'Celular desconectado'
            : 'Esperando sincronización…';
    final subtitle = connected
        ? '${widget.device!.name}${widget.device!.model.isNotEmpty ? ' · ${widget.device!.model}' : ''}'
        : paired
            ? 'Abre Galería Infinite en "${widget.device!.name}" y únete al mismo Wi-Fi'
            : 'Escanea el código con la app Galería Infinite';

    return Row(
      key: const Key('phoneStatus'),
      children: [
        SizedBox(
          width: 92,
          height: 150,
          child: AnimatedBuilder(
            animation: _anim,
            builder: (context, _) => CustomPaint(
                painter: _PhonePainter(
                    connected: connected, paired: paired, t: _anim.value)),
          ),
        ),
        const SizedBox(width: 18),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 400),
                    transitionBuilder: (c, a) =>
                        ScaleTransition(scale: a, child: c),
                    child: connected
                        ? Container(
                            key: const Key('greenCheck'),
                            padding: const EdgeInsets.all(4),
                            decoration: const BoxDecoration(
                                color: GiColors.green, shape: BoxShape.circle),
                            child: const Icon(Icons.check_rounded,
                                color: Colors.white, size: 18),
                          )
                        : SizedBox(
                            key: const Key('waitingSpinner'),
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: paired ? GiColors.amber : GiColors.cyan),
                          ),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(title,
                        key: const Key('phoneStatusTitle'),
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: connected ? GiColors.green : Colors.white)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(subtitle,
                  style:
                      const TextStyle(color: GiColors.textDim, height: 1.35)),
            ],
          ),
        ),
      ],
    );
  }
}

class _PhonePainter extends CustomPainter {
  final bool connected;
  final bool paired;
  final double t;

  _PhonePainter(
      {required this.connected, required this.paired, required this.t});

  @override
  void paint(Canvas canvas, Size size) {
    final body = RRect.fromRectAndRadius(
        Rect.fromLTWH(6, 4, size.width - 12, size.height - 8),
        const Radius.circular(18));
    // Ondas de búsqueda
    if (!connected) {
      for (var i = 0; i < 2; i++) {
        final p = (t + i * 0.5) % 1.0;
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = (paired ? GiColors.amber : GiColors.cyan)
              .withValues(alpha: (1 - p) * 0.5);
        canvas.drawRRect(body.inflate(p * 10), paint);
      }
    }
    // Cuerpo
    canvas.drawRRect(body, Paint()..color = const Color(0xFF2A2440));
    canvas.drawRRect(
        body,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..color = connected ? GiColors.green : const Color(0xFF4A4370));
    // Pantalla
    final screen = RRect.fromRectAndRadius(
        Rect.fromLTWH(12, 12, size.width - 24, size.height - 24),
        const Radius.circular(13));
    final shader = (connected || paired
            ? GiColors.brandGradient
            : const LinearGradient(
                colors: [Color(0xFF3B3560), Color(0xFF2B2648)]))
        .createShader(screen.outerRect);
    canvas.drawRRect(
        screen,
        Paint()
          ..shader = shader
          ..color =
              Colors.white.withValues(alpha: paired && !connected ? 0.4 : 1));
    if (paired && !connected) {
      canvas.drawRRect(
          screen, Paint()..color = Colors.black.withValues(alpha: 0.45));
    }
    // Isla / cámara
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromCenter(
                center: Offset(size.width / 2, 19), width: 22, height: 6),
            const Radius.circular(3)),
        Paint()..color = Colors.black87);
    // Mini galería en la pantalla
    final cell = (size.width - 24 - 16) / 3;
    final rnd = Random(3);
    for (var r = 0; r < 4; r++) {
      for (var c = 0; c < 3; c++) {
        final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(16 + c * (cell + 4), 32 + r * (cell + 4), cell, cell),
            const Radius.circular(3));
        canvas.drawRRect(
            rect,
            Paint()
              ..color = Colors.white
                  .withValues(alpha: 0.18 + rnd.nextDouble() * 0.25));
      }
    }
    // Check verde
    if (connected) {
      final center = Offset(size.width - 12, size.height - 16);
      canvas.drawCircle(center, 15, Paint()..color = GiColors.bg);
      canvas.drawCircle(center, 12.5, Paint()..color = GiColors.green);
      final path = Path()
        ..moveTo(center.dx - 5.5, center.dy)
        ..lineTo(center.dx - 1.5, center.dy + 4)
        ..lineTo(center.dx + 6, center.dy - 4.5);
      canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3
            ..strokeCap = StrokeCap.round
            ..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(covariant _PhonePainter old) =>
      old.t != t || old.connected != connected || old.paired != paired;
}
