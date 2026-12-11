import 'package:flutter/material.dart';

// All hardware details are vector-painted; no bitmap textures or asset decoding.
class MetalChassisPainter extends CustomPainter {
  const MetalChassisPainter();

  @override
  void paint(Canvas canvas, Size size) {
    // Smooth satin metal with a restrained machined edge, no grain stripes.
    if (size.width < 12 || size.height < 12) return;
    final edge = (Offset.zero & size).deflate(.8);
    final rim = Paint()..style = PaintingStyle.stroke..strokeWidth = .8
      ..shader = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Color(0xbbe8ebed), Color(0x00777d81), Color(0xaa181c20)],
        stops: [0, .45, 1]).createShader(edge);
    canvas.drawRRect(RRect.fromRectAndRadius(edge, const Radius.circular(16)), rim);
    // Only the header/bank chassis has screws, never the advertisement footer.
    for (final y in <double>[5, 69, 116]) {
      if (y + 4 >= size.height || size.width < 100) continue;
      for (final x in <double>[3.5, size.width - 3.5]) {
        _screw(canvas, Offset(x, y));
      }
    }
  }

  void _screw(Canvas c, Offset center) {
    final p = Paint();
    c.drawCircle(center.translate(0, .7), 3.7, p..color = const Color(0xff16191b));
    final r = Rect.fromCircle(center: center, radius: 3.2);
    p.shader = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xffbec3c6), Color(0xff71777b), Color(0xff373c40), Color(0xff9a9fa2)]).createShader(r);
    c.drawCircle(center, 3.2, p);
    p.shader = null;
    p.color = const Color(0xff292d30);
    p.strokeWidth = .85;
    c.drawLine(center.translate(-1.7, -1.2), center.translate(1.7, 1.2), p);
    c.drawLine(center.translate(-1.2, 1.7), center.translate(1.2, -1.7), p);
  }

  @override
  bool shouldRepaint(covariant MetalChassisPainter oldDelegate) => false;
}

class MetalVentPainter extends CustomPainter {
  const MetalVentPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint();
    for (double x = 1; x + 2 < size.width; x += 4) {
      final r = RRect.fromRectAndRadius(Rect.fromLTWH(x, 1, 2, size.height - 2), const Radius.circular(.7));
      canvas.drawRRect(r, p..color = const Color(0xff15181a));
      canvas.drawLine(Offset(x + 2, 2), Offset(x + 2, size.height - 2),
        p..color = const Color(0xff777c80)..strokeWidth = .55);
    }
  }

  @override
  bool shouldRepaint(covariant MetalVentPainter oldDelegate) => false;
}

class MetalPadPainter extends CustomPainter {
  MetalPadPainter({required this.travel, required this.playing, this.pulse}) : super(repaint: pulse);
  final double travel;
  final bool playing;
  final Animation<double>? pulse;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 12 || size.height < 12) return;
    final p = Paint()..isAntiAlias = true;
    final base = Offset.zero & size;
    final cavity = RRect.fromRectAndRadius(base.deflate(.5), const Radius.circular(7));
    canvas.drawRRect(cavity, p..color = const Color(0xff111416));
    final rect = Rect.fromLTRB(2, 1.5 + 2 * travel, size.width - 2, size.height - 2.5);
    final cap = RRect.fromRectAndRadius(rect, const Radius.circular(5.5));
    p.shader = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xff46494c), Color(0xff333639), Color(0xff2b2e31), Color(0xff24272a)],
      stops: [0, .22, .84, 1]).createShader(rect);
    canvas.drawRRect(cap, p);
    p.shader = null;
    p.style = PaintingStyle.stroke;
    p.strokeWidth = .7;
    p.shader = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xff919599), Color(0xff5c6063), Color(0xff26292c)]).createShader(rect);
    canvas.drawRRect(cap.deflate(.5), p);
    p.shader = null;
    p.style = PaintingStyle.fill;
    canvas.save();
    canvas.clipRRect(cap);
    final bevel = Rect.fromLTRB(rect.left, rect.bottom - 4, rect.right, rect.bottom);
    p.shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Color(0x00111416), Color(0xff111416)]).createShader(bevel);
    canvas.drawRect(bevel, p);
    p.shader = null;
    canvas.restore();

    // Indicator lives in the recessed slot. No light on the cap, label or border.
    final slot = Rect.fromLTWH(size.width * .30, size.height - 11, size.width * .40, 5);
    final well = RRect.fromRectAndRadius(slot, const Radius.circular(2));
    canvas.drawRRect(well, p..color = const Color(0xff111516));
    final led = Rect.fromLTWH(slot.left + 1, slot.top + 1, slot.width - 2, 2.4);
    final a = playing ? .13 + .87 * Curves.easeInOut.transform(pulse?.value ?? 1) : 0.0;
    final low = Color.lerp(const Color(0xff272e29), const Color(0xff206037), a)!;
    final high = Color.lerp(const Color(0xff272e29), const Color(0xffb0ffc6), a)!;
    p.shader = LinearGradient(colors: [low, high, low]).createShader(led);
    canvas.drawRRect(RRect.fromRectAndRadius(led, const Radius.circular(1)), p);
    p.shader = null;
  }

  @override
  bool shouldRepaint(covariant MetalPadPainter oldDelegate) =>
      oldDelegate.travel != travel || oldDelegate.playing != playing || oldDelegate.pulse != pulse;
}

class MetalKeyFace extends StatelessWidget {
  const MetalKeyFace({super.key, required this.travel, required this.enabled,
    required this.child, this.lcd = false, this.signal});
  final double travel;
  final bool enabled, lcd;
  final Color? signal;
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _MetalKeyPainter(travel: travel, enabled: enabled, lcd: lcd, signal: signal),
    child: Padding(
      padding: EdgeInsets.fromLTRB(3, (lcd ? 8 : 2) + 2 * travel, 3, !lcd && signal != null ? 7 : 3),
      child: Center(child: child),
    ),
  );
}

class _MetalKeyPainter extends CustomPainter {
  const _MetalKeyPainter({required this.travel, required this.enabled, required this.lcd, this.signal});
  final double travel;
  final bool enabled, lcd;
  final Color? signal;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 8 || size.height < 8) return;
    final p = Paint()..isAntiAlias = true;
    final base = Offset.zero & size;
    canvas.drawRRect(RRect.fromRectAndRadius(base.deflate(.5), const Radius.circular(4)),
      p..color = const Color(0xff16191c));
    final face = Rect.fromLTRB(1.5, 1.5 + 2 * travel, size.width - 1.5, size.height - 3);
    final rr = RRect.fromRectAndRadius(face, const Radius.circular(3));
    p.shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: lcd ? const [Color(0xff08191b), Color(0xff102d2b)] :
        enabled ? const [Color(0xff3e4246), Color(0xff24272a), Color(0xff292c2f), Color(0xff1b1e21)] :
        const [Color(0xff3d4144), Color(0xff292d30)]).createShader(face);
    canvas.drawRRect(rr, p);
    p.shader = null;
    p.style = PaintingStyle.stroke;
    p.strokeWidth = .65;
    p.shader = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xff8b9093), Color(0xff34383b), Color(0xff16191b)]).createShader(face);
    canvas.drawRRect(rr.deflate(.25), p);
    p.shader = null;
    p.style = PaintingStyle.fill;
    if (lcd && face.width > 20 && face.height > 12) {
      // A recessed light pipe fitted inside the upper LCD lip. The glow
      // is clipped to the display, never painted on the metal chassis.
      canvas.save();
      canvas.clipRRect(rr);
      final slot = Rect.fromLTRB(face.left + 5, face.top + 1.6,
        face.right - 5, face.top + 5.6);
      canvas.drawRRect(RRect.fromRectAndRadius(slot, const Radius.circular(1.8)),
        p..color = const Color(0xff050d0d));
      final core = slot.deflate(.8);
      final tint = !enabled ? const Color(0xff38514a) :
        signal != null ? const Color(0xff8dffaf) : const Color(0xff66d9b9);
      final spill = Rect.fromLTRB(core.left, core.top, core.right, core.bottom + 7);
      p.shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [tint.withAlpha(enabled ? 68 : 16), tint.withAlpha(0)]).createShader(spill);
      canvas.drawRect(spill, p);
      p.shader = LinearGradient(colors: [tint.withAlpha(100), tint, tint.withAlpha(100)])
        .createShader(core);
      canvas.drawRRect(RRect.fromRectAndRadius(core, const Radius.circular(1)), p);
      p.shader = null;
      canvas.restore();
    }
    if (!lcd && signal != null) {
      final w = (size.width * .26).clamp(5.0, 20.0).toDouble();
      final slot = Rect.fromLTWH((size.width - w) / 2, size.height - 6, w, 2);
      canvas.drawRRect(RRect.fromRectAndRadius(slot, const Radius.circular(1)),
        p..color = enabled ? signal! : const Color(0xff4b5053));
    }
  }

  @override
  bool shouldRepaint(covariant _MetalKeyPainter oldDelegate) => oldDelegate.travel != travel ||
      oldDelegate.enabled != enabled || oldDelegate.lcd != lcd || oldDelegate.signal != signal;
}
