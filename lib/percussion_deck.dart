import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

/// A moulded percussion surface, independent of the audio and bank logic.
class PercussionDeckLogo extends StatelessWidget {
  const PercussionDeckLogo({super.key});

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.fromLTRB(8, 9, 8, 8),
    child: Align(alignment: Alignment.centerLeft, child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text.rich(TextSpan(text: 'SOUNDBOARD ', style: TextStyle(
        color: Color(0xffe8eae6), fontFamily: 'Roboto', fontSize: 17,
        fontWeight: FontWeight.w900, fontStyle: FontStyle.italic,
        height: 1.1, letterSpacing: .4),
        children: [TextSpan(text: 'X', style: TextStyle(color: Color(0xffe0563d)))]),
        maxLines: 1, textScaler: TextScaler.noScaling),
    )),
  );
}

/// The control module belongs below the pads. The green LCD uses the
/// existing decoded, selected-bank source envelope rather than fake levels.
class PercussionDeckControls extends StatelessWidget {
  const PercussionDeckControls({super.key, required this.bankName,
    required this.bankPosition, required this.bankCount, required this.bankId,
    required this.signal, required this.currentSong, required this.playingHere,
    required this.playingBefore, required this.playingAfter, required this.playingAny,
    this.keepFaceEnabled = false, this.onBank, this.onPrevious, this.onNext,
    this.onFind, this.onStop, this.onSettings});

  final String bankName, currentSong;
  final int bankPosition, bankCount, bankId;
  final ValueListenable<(int, double?)?> signal;
  final bool playingHere, playingBefore, playingAfter, playingAny, keepFaceEnabled;
  final VoidCallback? onBank, onPrevious, onNext, onFind, onStop, onSettings;

  @override
  Widget build(BuildContext context) {
    final lcd = _PercussionLcd(
      bankName: bankName, bankPosition: bankPosition, bankCount: bankCount,
      bankId: bankId, signal: signal, playing: playingHere,
      currentSong: currentSong, onTap: onBank,
    );
    final keys = Column(children: [
      SizedBox(height: 44, child: Row(children: [
        Expanded(child: _PercussionKey(label: 'Search banks and sounds', onTap: onFind,
          keepFaceEnabled: keepFaceEnabled,
          child: const Icon(Icons.search, size: 19, color: Color(0xffe4e9e4)))),
        const SizedBox(width: 5),
        Expanded(child: _PercussionKey(label: 'Settings', onTap: onSettings,
          keepFaceEnabled: keepFaceEnabled,
          child: const Icon(Icons.settings, size: 19, color: Color(0xffe4e9e4)))),
      ])),
      const SizedBox(height: 5),
      SizedBox(height: 44, child: Row(children: [
        Expanded(child: _PercussionKey(
          label: playingBefore ? 'Previous bank. Audio playing in earlier banks' : 'Previous bank',
          onTap: onPrevious, keepFaceEnabled: keepFaceEnabled,
          child: Icon(Icons.chevron_left, size: 23,
            color: playingBefore ? const Color(0xff99e9a2) : const Color(0xffe4e9e4)))),
        const SizedBox(width: 5),
        Expanded(child: _PercussionKey(
          label: playingAfter ? 'Next bank. Audio playing in later banks' : 'Next bank',
          onTap: onNext, keepFaceEnabled: keepFaceEnabled,
          child: Icon(Icons.chevron_right, size: 23,
            color: playingAfter ? const Color(0xff99e9a2) : const Color(0xffe4e9e4)))),
      ])),
      const SizedBox(height: 5),
      SizedBox(height: 44, width: double.infinity,
        child: _PercussionKey(label: 'Stop all sounds', onTap: onStop,
          keepFaceEnabled: keepFaceEnabled, stop: true, running: playingAny,
          child: const Text('STOP', maxLines: 1, textScaler: TextScaler.noScaling,
            style: TextStyle(color: Color(0xfff6d2c5), fontSize: 12, height: 1.1,
              fontWeight: FontWeight.w800, letterSpacing: .7)))),
    ]);
    return Container(
      padding: const EdgeInsets.fromLTRB(3, 9, 3, 2),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Color(0xff0d1110))),
      ),
      child: LayoutBuilder(builder: (context, constraints) {
        // Keep the five transport keys tappable on narrow split-screen windows.
        if (constraints.maxWidth < 220) {
          return Column(children: [
            SizedBox(height: 95, width: double.infinity, child: lcd),
            const SizedBox(height: 6), keys,
          ]);
        }
        final keyWidth = (constraints.maxWidth * .34).clamp(99.0, 130.0).toDouble();
        return SizedBox(height: 142, child: Row(crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: lcd), const SizedBox(width: 8),
            SizedBox(width: keyWidth, child: keys),
          ],
        ));
      }),
    );
  }
}

class _PercussionLcd extends StatelessWidget {
  const _PercussionLcd({required this.bankName, required this.bankPosition,
    required this.bankCount, required this.bankId, required this.signal,
    required this.playing, required this.currentSong, this.onTap});

  final String bankName, currentSong;
  final int bankPosition, bankCount, bankId;
  final ValueListenable<(int, double?)?> signal;
  final bool playing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(button: true, enabled: onTap != null,
    label: 'Bank $bankPosition of $bankCount, $bankName. ${playing ? "Audio playing. " : ""}Manage banks',
    excludeSemantics: true, onTap: onTap, onLongPress: onTap,
    child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, onLongPress: onTap,
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: const Color(0xff0c1010),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: const Color(0xff111715)),
          boxShadow: const [BoxShadow(color: Color(0xff515754), offset: Offset(0, 1))]),
        child: ClipRRect(borderRadius: BorderRadius.circular(2),
          child: DecoratedBox(
            decoration: const BoxDecoration(gradient: LinearGradient(
              begin: Alignment.topCenter, end: Alignment.bottomCenter,
              colors: [Color(0xffbcc577), Color(0xff8e9b50)])),
            child: LayoutBuilder(builder: (context, constraints) {
              final compact = constraints.maxHeight < 100;
              return Padding(padding: EdgeInsets.symmetric(horizontal: 7, vertical: compact ? 5 : 9),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
                    child: Text('BANK ${bankPosition.toString().padLeft(2, '0')}/${bankCount.toString().padLeft(2, '0')} · 50 PADS',
                      maxLines: 1, textScaler: TextScaler.noScaling,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 9,
                        height: 1.1, fontWeight: FontWeight.w600, color: Color(0xff435022)))),
                  Expanded(child: Align(alignment: Alignment.centerLeft,
                    child: Text(bankName.toUpperCase(), maxLines: compact ? 1 : 2,
                      overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 15,
                        height: 1.1, fontWeight: FontWeight.w800, color: Color(0xff293219))))),
                  Text(currentSong, maxLines: 1, overflow: TextOverflow.ellipsis,
                    textScaler: TextScaler.noScaling,
                    style: const TextStyle(fontFamily: 'Roboto', fontSize: 11,
                      height: 1.1, fontWeight: FontWeight.w500, color: Color(0xff354321))),
                  const SizedBox(height: 7),
                  SizedBox(height: 7, width: double.infinity, child: RepaintBoundary(
                    child: CustomPaint(painter: _LcdSignalPainter(
                      bankId: bankId, playing: playing, signal: signal)))),
                ]),
              );
            }),
          ),
        ),
      ),
    ),
  );
}

class _LcdSignalPainter extends CustomPainter {
  _LcdSignalPainter({required this.bankId, required this.playing, required this.signal})
    : super(repaint: signal);
  final int bankId;
  final bool playing;
  final ValueListenable<(int, double?)?> signal;

  static const _thresholds = [-40.0, -35.0, -30.0, -25.0, -20.0, -16.0,
    -12.0, -9.0, -6.0, -4.0, -2.0, -.5];

  @override
  void paint(Canvas canvas, Size size) {
    final sample = signal.value;
    final amplitude = playing && sample != null && sample.$1 == bankId
        ? sample.$2 ?? 0.0 : 0.0;
    final db = amplitude > .0001 ? 20 * math.log(amplitude) / math.ln10 : -80.0;
    final gap = math.min(2.0, size.width / 24);
    final width = (size.width - 11 * gap) / 12;
    final p = Paint();
    for (var i = 0; i < 12; i++) {
      p.color = db >= _thresholds[i] ? const Color(0xff35471f) : const Color(0xff7d8a48);
      canvas.drawRect(Rect.fromLTWH(i * (width + gap), 0, width, size.height), p);
    }
  }

  @override
  bool shouldRepaint(covariant _LcdSignalPainter oldDelegate) =>
    oldDelegate.bankId != bankId || oldDelegate.playing != playing || oldDelegate.signal != signal;
}

class _PercussionKey extends StatefulWidget {
  const _PercussionKey({required this.label, required this.child, this.onTap,
    this.keepFaceEnabled = false, this.stop = false, this.running = false});
  final String label;
  final Widget child;
  final VoidCallback? onTap;
  final bool keepFaceEnabled, stop, running;

  @override
  State<_PercussionKey> createState() => _PercussionKeyState();
}

class _PercussionKeyState extends State<_PercussionKey> {
  bool pressed = false;

  void _press(bool value) {
    if (mounted && pressed != value) setState(() => pressed = value);
  }

  @override
  void didUpdateWidget(covariant _PercussionKey oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Semantics(button: true, enabled: enabled, label: widget.label,
      excludeSemantics: true, onTap: widget.onTap,
      child: GestureDetector(behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTapDown: enabled ? (_) => _press(true) : null,
        onTapUp: enabled ? (_) => _press(false) : null,
        onTapCancel: enabled ? () => _press(false) : null,
        child: AnimatedContainer(duration: const Duration(milliseconds: 55),
          margin: EdgeInsets.only(top: pressed ? 2 : 0, bottom: pressed ? 0 : 2),
          decoration: BoxDecoration(
            gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
              colors: [Color(0xff414744), Color(0xff2b302e)]),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: const Color(0xff121615)),
            boxShadow: pressed ? null : const [
              BoxShadow(color: Color(0xff0d1110), offset: Offset(0, 2)),
            ]),
          child: Stack(fit: StackFit.expand, children: [
            if (widget.stop)
              Positioned(left: 3, right: 3, bottom: 1, child: Container(height: 2,
                decoration: BoxDecoration(color: widget.running
                    ? const Color(0xffdc634d) : const Color(0xffa9422e),
                  borderRadius: BorderRadius.circular(1)))),
            Center(child: Opacity(opacity: enabled || widget.keepFaceEnabled ? 1 : .52,
              child: widget.child)),
          ]),
        ),
      ),
    );
  }
}

/// Only the rubber strike surface moves inward; the red separator rails
/// and the small recessed status lamp remain confined to the pad.
class PercussionPadFace extends StatelessWidget {
  const PercussionPadFace({super.key, required this.number, required this.assigned,
    required this.playing, required this.travel, required this.light,
    required this.label, required this.loop});

  final int number;
  final bool assigned, playing, loop;
  final double travel;
  final Color light;
  final Widget label;

  @override
  Widget build(BuildContext context) => RepaintBoundary(child: ClipRRect(
    borderRadius: BorderRadius.circular(3),
    child: CustomPaint(
      painter: _RubberPadPainter(assigned: assigned, playing: playing,
        travel: travel, light: light),
      child: Padding(padding: EdgeInsets.fromLTRB(9, 8 + 2 * travel, 9, 10),
        child: MediaQuery.withNoTextScaling(child: Stack(fit: StackFit.expand, children: [
          Align(alignment: Alignment.topLeft, child: Text('P${number.toString().padLeft(2, '0')}',
            maxLines: 1, textScaler: TextScaler.noScaling,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 10, height: 1.1,
              fontWeight: FontWeight.w600, color: Color(0xffb9beb9)))),
          if (assigned)
            Center(child: Padding(padding: const EdgeInsets.only(top: 10, bottom: 9), child: label)),
          if (loop)
            const Align(alignment: Alignment.bottomLeft,
              child: Icon(Icons.repeat, size: 10, color: Color(0xffb9beb9))),
        ])),
      ),
    ),
  ));
}

class _RubberPadPainter extends CustomPainter {
  const _RubberPadPainter({required this.assigned, required this.playing,
    required this.travel, required this.light});
  final bool assigned, playing;
  final double travel;
  final Color light;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 8 || size.height < 8) return;
    final paint = Paint()..isAntiAlias = true;
    final bounds = Offset.zero & size;
    final base = RRect.fromRectAndRadius(bounds, const Radius.circular(3));
    canvas.drawRRect(base, paint..color = const Color(0xff111615));
    final cap = Rect.fromLTRB(1, 1 + travel * 2, size.width - 1, size.height - 3 + travel * 2);
    final face = RRect.fromRectAndRadius(cap, const Radius.circular(3));
    final upper = playing ? const Color(0xff444b45) : assigned
        ? const Color(0xff383a39) : const Color(0xff2e3130);
    final lower = playing ? const Color(0xff343937) : assigned
        ? const Color(0xff2c2f2e) : const Color(0xff232625);
    paint.shader = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [upper, lower]).createShader(cap);
    canvas.drawRRect(face, paint);
    paint.shader = null;
    canvas.save();
    canvas.clipRRect(face);
    // Tiny, deterministic rubber grain; one draw call and no bitmap assets.
    final dots = <Offset>[];
    for (double y = cap.top + 2.5; y < cap.bottom - 2; y += 3.8) {
      for (double x = cap.left + 2.5; x < cap.right - 2; x += 3.8) {
        final jitter = ((x.toInt() * 13 + y.toInt() * 17) % 9) * .11;
        dots.add(Offset(x + jitter, y + jitter * .6));
      }
    }
    paint
      ..strokeWidth = .8
      ..strokeCap = StrokeCap.round
      ..color = const Color(0x12e4e7df);
    canvas.drawPoints(ui.PointMode.points, dots, paint);
    paint
      ..strokeWidth = 1
      ..color = const Color(0x55797b74);
    canvas.drawLine(cap.topLeft.translate(2, .5), cap.topRight.translate(-2, .5), paint);
    paint.color = const Color(0xff171b1a);
    canvas.drawRect(Rect.fromLTWH(cap.left, cap.bottom - 3, cap.width, 3), paint);
    canvas.restore();
    // A recessed light pipe with no bloom or painted halo.
    final width = math.min(23.0, cap.width * .29);
    final lamp = Rect.fromLTWH(cap.right - width - 7, cap.bottom - 11, width, 5);
    final lens = RRect.fromRectAndRadius(lamp, const Radius.circular(1));
    canvas.drawRRect(lens, paint..color = const Color(0xff111814));
    final inner = RRect.fromRectAndRadius(lamp.deflate(.75), const Radius.circular(.65));
    paint.color = playing ? light : assigned
        ? Color.lerp(const Color(0xff131b18), light, .4)! : const Color(0xff141a16);
    canvas.drawRRect(inner, paint);
    if (playing) {
      paint
        ..strokeWidth = .6
        ..color = const Color(0x88ffffff);
      canvas.drawLine(lamp.topLeft.translate(1.5, 1), lamp.topRight.translate(-1.5, 1), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _RubberPadPainter oldDelegate) =>
    oldDelegate.assigned != assigned || oldDelegate.playing != playing ||
    oldDelegate.travel != travel || oldDelegate.light != light;
}
