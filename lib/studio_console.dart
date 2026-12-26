import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, ValueListenable;
import 'package:flutter/scheduler.dart' show Ticker;
import 'premium_hub.dart';

/// Sapphire & Graphite studio console. The physical controls share the existing board
/// callbacks; this skin does not own playback, banks or premium entitlement.
class StudioDeckHeader extends StatelessWidget {
  const StudioDeckHeader({super.key, required this.bankName, required this.bankPosition,
    required this.bankCount, required this.bankId, required this.signal,
    required this.playingHere, required this.playingBefore, required this.playingAfter,
    required this.playingAny, this.onBank, this.onPrevious, this.onNext, this.onFind,
    this.onStop, this.onSettings, this.onPremium, this.keepFaceEnabled = false});

  final String bankName;
  final int bankPosition, bankCount, bankId;
  final ValueListenable<(int, double?)?> signal;
  final bool playingHere, playingBefore, playingAfter, playingAny, keepFaceEnabled;
  final VoidCallback? onBank, onPrevious, onNext, onFind, onStop, onSettings, onPremium;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(7, 9, 7, 8),
    decoration: BoxDecoration(
      color: const Color(0xff242b35),
      borderRadius: BorderRadius.circular(7),
      border: Border.all(color: const Color(0xff1a2028)),
      boxShadow: const [BoxShadow(color: Color(0x660b172e), offset: Offset(0, 2), blurRadius: 4)]),
    child: Column(children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        const Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: Text.rich(
        TextSpan(text: 'SOUNDBOARD ', style: TextStyle(fontFamily: 'Roboto',
          color: Color(0xffedf1e9), fontSize: 17, height: 1.1, fontWeight: FontWeight.w900,
          letterSpacing: 1.5), children: [TextSpan(text: 'X', style: TextStyle(color: Color(0xffed624e)))]),
        maxLines: 1, textScaler: TextScaler.noScaling))),
        const SizedBox(width: 4),
        PremiumCrownKey(skin: 3, height: 23, onTap: onPremium),
      ]),
      const SizedBox(height: 13),
      Semantics(button: true, enabled: onBank != null,
        label: 'Bank $bankPosition of $bankCount, $bankName. ${playingHere ? "Audio playing. " : ""}Manage banks',
        excludeSemantics: true,
        onTap: onBank, onLongPress: onBank,
        child: GestureDetector(behavior: HitTestBehavior.opaque,
          onTap: onBank, onLongPress: onBank,
          child: SizedBox(height: 110, width: double.infinity,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                  colors: [Color(0xff77838f), Color(0xff343d46), Color(0xff12191e), Color(0xff697580)],
                  stops: [0, .22, .72, 1]),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xff5e6873), width: .7),
                boxShadow: const [BoxShadow(color: Color(0x6611221a),
                  offset: Offset(0, 2), blurRadius: 3)]),
              child: Padding(padding: const EdgeInsets.all(4),
                child: ClipRRect(borderRadius: BorderRadius.circular(5),
                  child: Stack(fit: StackFit.expand, children: [
                    const DecoratedBox(decoration: BoxDecoration(
                      gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                        colors: [Color(0xff142e3c), Color(0xff080f16)]))),
                    Positioned.fill(child: RepaintBoundary(child: _StudioSignalTrace(
                      bankId: bankId, playing: playingHere, signal: signal))),
                    LayoutBuilder(builder: (context, bounds) {
                      final chamber = math.min(28.0, math.max(0.0, (bounds.maxWidth - 120) / 4));
                      final side = chamber >= 13 ? chamber * 2 + 6 : 8.0;
                      return Padding(padding: EdgeInsets.fromLTRB(side, 0, side, 30),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Text('BANK ${bankPosition.toString().padLeft(2, '0')}/${bankCount.toString().padLeft(2, '0')} · 50 PADS',
                          textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis,
                          textScaler: TextScaler.noScaling,
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 9, height: 1.1,
                            color: Color(0xff92a7b8), letterSpacing: .5)),
                        const SizedBox(height: 6),
                        Text(bankName.toUpperCase(), textAlign: TextAlign.center,
                          maxLines: 1, overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling,
                          style: const TextStyle(fontFamily: 'Roboto', fontWeight: FontWeight.w800,
                            letterSpacing: .7, fontSize: 15, height: 1.1, color: Color(0xffedf5fb))),
                        const SizedBox(height: 7),
                        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Container(width: 4, height: 4, decoration: BoxDecoration(shape: BoxShape.circle,
                            color: playingHere ? const Color(0xff72eabb) : const Color(0xff627783))),
                          const SizedBox(width: 4),
                          Flexible(child: Text(playingHere ? 'SIGNAL ACTIVE' : 'STANDBY',
                            maxLines: 1, overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling,
                            style: const TextStyle(fontSize: 8, letterSpacing: .8, color: Color(0xff8ca8ba)))),
                        ]),
                      ]));
                    }),
                  ])),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      // One machined control enclosure, separate from the bank display
      // and the playable round pads. Keep the five existing hit targets.
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [Color(0xff8e979d), Color(0xff41494e),
              Color(0xff262e35), Color(0xff171d23), Color(0xff717b84)],
            stops: [0, .1, .46, .90, 1]),
          border: Border.all(color: const Color(0xff10171d)),
          borderRadius: BorderRadius.circular(11),
          boxShadow: const [
            BoxShadow(color: Color(0xff101820), offset: Offset(0, 2), blurRadius: 2),
            BoxShadow(color: Color(0x558f9ba4), offset: Offset(0, -1), blurRadius: .5),
          ]),
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 7),
            decoration: BoxDecoration(
              gradient: const LinearGradient(begin: Alignment.topCenter,
                end: Alignment.bottomCenter, colors: [
                  Color(0xff151c23), Color(0xff232c34), Color(0xff232b32),
                  Color(0xff2c353e)], stops: [0, .25, .85, 1]),
              border: Border.all(color: const Color(0xff10171e)),
              borderRadius: BorderRadius.circular(7),
              boxShadow: const [BoxShadow(color: Color(0x44778088),
                offset: Offset(0, 1), blurRadius: .5)]),
            child: LayoutBuilder(builder: (context, bounds) {
              // Retain a generous hit target on narrow devices; give STOP
              // slightly less relative width before shrinking the four keys.
              final compact = bounds.maxWidth < 284;
              final gap = compact ? 3.0 : 5.0;
              final sideFlex = compact ? 2 : 1;
              final stopFlex = compact ? 3 : 2;
              return SizedBox(height: 62, child: Row(children: [
                Expanded(flex: sideFlex, child: _StudioControl(
                  label: playingBefore ? 'Previous bank. Audio playing in earlier banks' : 'Previous bank',
                  onTap: onPrevious, keepFaceEnabled: keepFaceEnabled,
                  kind: _StudioControlKind.navigation,
                  child: Icon(Icons.chevron_left, color: playingBefore
                    ? const Color(0xff7cfcc1) : const Color(0xfff0f3f4), size: 23))),
                SizedBox(width: gap),
                Expanded(flex: sideFlex, child: _StudioControl(
                  label: 'Search banks and sounds', onTap: onFind,
                  keepFaceEnabled: keepFaceEnabled,
                  kind: _StudioControlKind.silver,
                  child: const Icon(Icons.search, size: 21, color: Color(0xff303a3f)))),
                SizedBox(width: gap),
                Expanded(flex: stopFlex, child: _StudioControl(
                  label: 'Stop all sounds', onTap: onStop,
                  keepFaceEnabled: keepFaceEnabled, kind: _StudioControlKind.stop,
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.stop, size: 14, color: playingAny
                      ? const Color(0xfffff4f2) : const Color(0xfffff0e9)),
                    const SizedBox(width: 4),
                    const Text('STOP', maxLines: 1, textScaler: TextScaler.noScaling,
                      style: TextStyle(fontSize: 11, fontFamily: 'Roboto',
                        letterSpacing: .5, fontWeight: FontWeight.w800,
                        color: Color(0xfffff4f2))),
                  ]))),
                SizedBox(width: gap),
                Expanded(flex: sideFlex, child: _StudioControl(
                  label: 'Settings', onTap: onSettings, keepFaceEnabled: keepFaceEnabled,
                  kind: _StudioControlKind.silver,
                  child: const Icon(Icons.settings, size: 21, color: Color(0xff303a3f)))),
                SizedBox(width: gap),
                Expanded(flex: sideFlex, child: _StudioControl(
                  label: playingAfter ? 'Next bank. Audio playing in later banks' : 'Next bank',
                  onTap: onNext, keepFaceEnabled: keepFaceEnabled,
                  kind: _StudioControlKind.navigation, next: true,
                  child: Icon(Icons.chevron_right, color: playingAfter
                    ? const Color(0xff7cfcc1) : const Color(0xfff0f3f4), size: 23))),
              ]));
            }),
          ),
        ),
      ),
    ]),
  );
}

enum _StudioControlKind { navigation, silver, stop }

class _StudioControl extends StatefulWidget {
  const _StudioControl({required this.label, this.onTap, required this.child,
    required this.kind, this.keepFaceEnabled = false, this.next = false});
  final String label;
  final VoidCallback? onTap;
  final Widget child;
  final _StudioControlKind kind;
  final bool keepFaceEnabled, next;

  @override
  State<_StudioControl> createState() => _StudioControlState();
}

class _StudioControlState extends State<_StudioControl> {
  bool _pressed = false;

  void _press(bool value) {
    if (_pressed != value && mounted) setState(() => _pressed = value);
  }

  @override
  void didUpdateWidget(covariant _StudioControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) _pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final stop = widget.kind == _StudioControlKind.stop;
    final silver = widget.kind == _StudioControlKind.silver;
    const shape = BoxShape.rectangle;
    final nav = !stop && !silver;
    final large = Radius.circular(23);
    const small = Radius.circular(7);
    final outerRadius = nav
      ? BorderRadius.horizontal(left: widget.next ? small : large, right: widget.next ? large : small)
      : BorderRadius.circular(stop ? 13 : 8);
    final faceRadius = nav
      ? BorderRadius.horizontal(left: Radius.circular(widget.next ? 4 : 20), right: Radius.circular(widget.next ? 20 : 4))
      : BorderRadius.circular(stop ? 9 : 5);
    final rimColors = stop
      ? const [Color(0xffd5b598), Color(0xff746458), Color(0xff201c1c), Color(0xff9a8372)]
      : const [Color(0xffc2c9cc), Color(0xff59646c), Color(0xff151c23), Color(0xff7b878e)];
    final faceColors = stop
      ? const [Color(0xff683f3a), Color(0xff352023), Color(0xff1d1418)]
      : silver
        ? const [Color(0xfff1f3f2), Color(0xffaab4ba), Color(0xffdce2e4), Color(0xff84929c)]
        : const [Color(0xff343e47), Color(0xff151c23), Color(0xff202931)];
    final faceBorder = stop ? const Color(0xffbd8d78)
      : silver ? const Color(0xffd3dde0) : const Color(0xff5d6c77);
    final highlight = stop ? const Color(0xffe8a69a)
      : silver ? const Color(0xfffafbf5) : const Color(0x446e7981);
    final light = stop ? const Color(0xffff8065)
      : silver ? const Color(0xff3e555f) : const Color(0xffa1e4fa);

    return Semantics(button: true, enabled: enabled, label: widget.label,
      excludeSemantics: true, onTap: widget.onTap,
      child: GestureDetector(behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTapDown: enabled ? (_) => _press(true) : null,
        onTapUp: enabled ? (_) => _press(false) : null,
        onTapCancel: enabled ? () => _press(false) : null,
        child: LayoutBuilder(builder: (context, size) {
          final width = size.maxWidth;
          final height = stop ? 62.0 : 56.0;
          // Animate only this actuator. The shared enclosure and its
          // siblings never move or flash on unrelated player-state changes.
          return Center(child: AnimatedContainer(
            duration: const Duration(milliseconds: 70),
            width: width, height: height,
            transform: Matrix4.translationValues(0, _pressed ? 2.0 : 0.0, 0),
            decoration: BoxDecoration(
              shape: shape, borderRadius: outerRadius,
              gradient: LinearGradient(begin: Alignment.topLeft,
                end: Alignment.bottomRight, colors: rimColors),
              border: Border.all(color: const Color(0xff111a21)),
              boxShadow: _pressed ? null : const [
                BoxShadow(color: Color(0xff0d1a29), offset: Offset(0, 2), blurRadius: 1),
                BoxShadow(color: Color(0x66839099), offset: Offset(0, -.5), blurRadius: .5),
              ]),
            padding: const EdgeInsets.all(3),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 70),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 2),
              decoration: BoxDecoration(
                shape: shape, borderRadius: faceRadius,
                gradient: LinearGradient(begin: Alignment.topCenter,
                  end: Alignment.bottomCenter, colors: _pressed
                    ? faceColors.map((color) => Color.lerp(color, Colors.black, .13)!).toList()
                    : faceColors),
                border: Border.all(color: faceBorder),
                boxShadow: _pressed ? null : [
                  const BoxShadow(color: Color(0x99000000), offset: Offset(0, 2), blurRadius: 2),
                  BoxShadow(color: highlight, offset: const Offset(0, -.5), blurRadius: .5),
                ]),
              child: Opacity(opacity: enabled || widget.keepFaceEnabled ? 1 : .52,
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: widget.child)),
                  const SizedBox(height: 5),
                  Container(width: stop ? 24 : 13, height: 2,
                    decoration: BoxDecoration(color: light, borderRadius: BorderRadius.circular(2))),
                ])),
            ),
          ));
        }),
      ),
    );
  }
}

/// Scroll the actual selected bank's source-level history under the bank name.
/// The existing PCM meter already measures a 25 ms envelope; no second decoder,
/// fabricated peaks, microphone access or output processing is required.
class _StudioSignalTrace extends StatefulWidget {
  const _StudioSignalTrace({required this.bankId, required this.playing, required this.signal});
  final int bankId;
  final bool playing;
  final ValueListenable<(int, double?)?> signal;

  @override
  State<_StudioSignalTrace> createState() => _StudioSignalTraceState();
}

class _StudioSignalTraceState extends State<_StudioSignalTrace>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _ticker;
  final _history = _StudioTraceHistory();
  Duration? _lastFrame;
  int _sinceSample = 0;
  bool _foreground = true;
  bool _reduceMotion = false;
  double? _traceReferenceDb;
  double _traceDeviationDb = 1.0;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _ticker = createTicker(_tick);
  }

  double _sourceLevel() {
    final snapshot = widget.signal.value;
    final amplitude = snapshot != null && snapshot.$1 == widget.bankId ? snapshot.$2 : null;
    if (amplitude == null || !amplitude.isFinite || amplitude <= .0018) {
      // Missing data and genuine silence must stay flat, never create a beat.
      _traceReferenceDb = null;
      _traceDeviationDb = 1.0;
      return 0;
    }
    // Display relative RMS dynamics, not an absolute dBFS meter. Loud
    // mastered recordings otherwise sit almost permanently near the top.
    // Track a slow local reference and a bounded contrast range, retaining
    // the actual timing of every measured rise/fall even at high volume.
    final db = 20 * math.log(amplitude.clamp(.0001, 1.0)) / math.ln10;
    final reference = _traceReferenceDb ?? db - 1.5;
    final difference = db - reference;
    final range = math.max(1.1, _traceDeviationDb * 1.75);
    final level = (.46 + .56 * difference / range).clamp(.015, .98).toDouble();
    final gate = ((db + 55) / 17).clamp(0.0, 1.0).toDouble();
    final alpha = _reduceMotion ? .15 : .05;
    _traceReferenceDb = reference + difference * alpha;
    _traceDeviationDb += (difference.abs() - _traceDeviationDb) * alpha;
    return level * gate;
  }

  void _reset() {
    _lastFrame = null;
    _sinceSample = 0;
    _traceReferenceDb = null;
    _traceDeviationDb = 1.0;
    _history.reset();
  }

  void _sync() {
    if (widget.playing && _foreground) {
      if (!_ticker.isActive) {
        _reset();
        _ticker.start();
      }
    } else {
      _ticker.stop();
      _reset();
    }
  }

  void _tick(Duration elapsed) {
    if (!widget.playing || !_foreground) return;
    final previous = _lastFrame;
    _lastFrame = elapsed;
    if (previous == null) {
      _history.update(fraction: 0, sample: _sourceLevel());
      return;
    }
    final delta = (elapsed - previous).inMicroseconds;
    // TickerMode may suspend frames while an editor covers the board. Never
    // replay or fake historic peaks on returning to the screen.
    if (delta < 0 || delta > 180000) {
      _reset();
      _lastFrame = elapsed;
      _history.update(fraction: 0, sample: _sourceLevel());
      return;
    }
    final interval = _reduceMotion ? 80000 : 25000;
    _sinceSample += delta;
    if (_sinceSample >= interval) {
      _sinceSample %= interval;
      _history.update(fraction: _reduceMotion ? 0 : _sinceSample / interval,
        sample: _sourceLevel());
    } else if (!_reduceMotion) {
      _history.update(fraction: _sinceSample / interval);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion != reduced) {
      _reduceMotion = reduced;
      _reset();
    }
    _sync();
  }

  @override
  void didUpdateWidget(covariant _StudioSignalTrace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bankId != widget.bankId || oldWidget.playing != widget.playing ||
        oldWidget.signal != widget.signal) {
      _reset();
      _sync();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _history.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _StudioTracePainter(history: _history, playing: widget.playing),
  );
}

class _StudioTraceHistory extends ChangeNotifier {
  // 100 bounded samples = approximately 2.5 seconds at normal motion.
  static const capacity = 100;
  final _samples = List<double>.filled(capacity, 0);
  int _next = 0;
  double fraction = 0;

  double at(int index) => _samples[(_next + index) % capacity];

  void update({required double fraction, double? sample}) {
    if (sample != null) {
      _samples[_next] = sample;
      _next = (_next + 1) % capacity;
    }
    this.fraction = fraction.clamp(0.0, 1.0).toDouble();
    notifyListeners();
  }

  void reset() {
    _samples.fillRange(0, capacity, 0);
    _next = 0;
    fraction = 0;
    notifyListeners();
  }
}

class _StudioTracePainter extends CustomPainter {
  _StudioTracePainter({required this.history, required this.playing}) : super(repaint: history);
  final _StudioTraceHistory history;
  final bool playing;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 30 || size.height < 20) return;
    // Same measured source history drives the decorative rings. No new
    // listener, ticker, decoder, stereo inference or invented signal.
    _paintChambers(canvas, size);
    final left = size.width * .10;
    final right = size.width * .90;
    final bottom = size.height - 4;
    final height = math.min(15.0, size.height * .27);
    final band = Rect.fromLTRB(left, bottom - height - 1, right, bottom + 1);
    canvas.save();
    canvas.clipRect(band);
    canvas.drawLine(Offset(left, bottom), Offset(right, bottom),
      Paint()..color = const Color(0xff425563)..strokeWidth = .8);
    if (playing) {
      final count = _StudioTraceHistory.capacity;
      final step = (right - left) / (count - 2);
      final path = Path();
      double y = bottom;
      for (var i = 0; i < count; i++) {
        final x = right - (count - 1 - i + history.fraction) * step;
        y = bottom - height * history.at(i);
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      path.lineTo(right, y);
      canvas.drawPath(path, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.miter
        ..shader = const LinearGradient(
          colors: [Color(0x0082ddff), Color(0xff82ddff), Color(0xff82ddff), Color(0x0082ddff)],
          stops: [0, .08, .92, 1]).createShader(band));
    }
    canvas.restore();
  }

  void _paintChambers(Canvas canvas, Size size) {
    final r = math.min(28.0, math.max(0.0, (size.width - 120) / 4));
    if (r < 13) return;
    final level = playing ? history.at(_StudioTraceHistory.capacity - 1) : 0.0;
    final lit = (level * 24).round().clamp(0, 24);
    final y = (size.height - 30) / 2;
    final p = Paint();
    for (final c in [Offset(r + 3, y), Offset(size.width - r - 3, y)]) {
      final rect = Rect.fromCircle(center: c, radius: r);
      canvas.drawCircle(c, r, p..color = const Color(0xff050a0f));
      canvas.drawCircle(c, r - .5, p..style = PaintingStyle.stroke..strokeWidth = .8..color = const Color(0xff42515f));
      p.style = PaintingStyle.fill;
      canvas.drawCircle(c, r * .88, p..shader = const LinearGradient(
        begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Color(0xff657683), Color(0xff293743), Color(0xff111c24), Color(0xff53636f)]).createShader(rect));
      p.shader = null;
      canvas.drawCircle(c, r * .80, p..color = const Color(0xff101b24));
      canvas.drawCircle(c, r * .54, p..color = const Color(0xff53636f));
      canvas.drawCircle(c, r * .47, p..color = const Color(0xff0c151e));
      p.strokeWidth = math.max(1.4, r * .096);
      p.strokeCap = StrokeCap.round;
      for (var i = 0; i < 24; i++) {
        final angle = (i * 15 - 90) * math.pi / 180;
        final dir = Offset(math.cos(angle), math.sin(angle));
        p.color = i >= lit ? const Color(0xff314857) : i < 14
          ? const Color(0xff63e6ff) : i < 20 ? const Color(0xff92f3db) : const Color(0xffffd183);
        canvas.drawLine(c + dir * (r * .66), c + dir * (r * .78), p);
      }
      final glyph = Path()..moveTo(c.dx - r * .28, c.dy)
        ..lineTo(c.dx - r * .13, c.dy)..lineTo(c.dx - r * .04, c.dy - r * .21)
        ..lineTo(c.dx + r * .10, c.dy + r * .21)..lineTo(c.dx + r * .20, c.dy)
        ..lineTo(c.dx + r * .28, c.dy);
      canvas.drawPath(glyph, p..style = PaintingStyle.stroke..strokeWidth = 1.1
        ..color = const Color(0xff80c6dc));
      p.style = PaintingStyle.fill;
    }
  }

  @override
  bool shouldRepaint(covariant _StudioTracePainter oldDelegate) =>
    oldDelegate.history != history || oldDelegate.playing != playing;
}

// Cycle the nine musical symbols by the pad's bank-local number.
const _studioGlyphColour = Color(0xff36453d);
Widget _studioPadGlyph(int number) {
  final slot = (number - 1) % 9;
  // Draw the double note and drum to match the compact musical glyph set.
  if (slot == 1 || slot == 2) {
    return CustomPaint(
      size: const Size.square(24),
      painter: _StudioMusicGlyphPainter(drum: slot == 2),
    );
  }
  final icon = switch (slot) {
    0 => Icons.music_note,
    3 => Icons.speaker,
    4 => Icons.graphic_eq,
    5 => Icons.album,
    6 => Icons.mic,
    7 => Icons.piano,
    _ => Icons.headphones,
  };
  return Icon(icon, size: 24, color: _studioGlyphColour);
}

class _StudioMusicGlyphPainter extends CustomPainter {
  const _StudioMusicGlyphPainter({required this.drum});
  final bool drum;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final ink = Paint()..color = _studioGlyphColour
      ..strokeWidth = 1.7..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round..style = PaintingStyle.stroke;
    if (drum) {
      // Elliptical drum head, shell and two crossing drumsticks.
      canvas.drawOval(const Rect.fromLTWH(3, 8, 18, 6), ink);
      final shell = Path()..moveTo(3, 11)..lineTo(3, 18)
        ..cubicTo(3, 22, 21, 22, 21, 18)..lineTo(21, 11);
      canvas.drawPath(shell, ink);
      canvas.drawLine(const Offset(7, 14), const Offset(7, 19.5), ink);
      canvas.drawLine(const Offset(17, 14), const Offset(17, 19.5), ink);
      canvas.drawLine(const Offset(4, 2), const Offset(14, 9), ink);
      canvas.drawLine(const Offset(20, 2), const Offset(10, 9), ink);
    } else {
      ink.style = PaintingStyle.fill;
      canvas.drawOval(const Rect.fromLTWH(2, 15, 7, 5.5), ink);
      canvas.drawOval(const Rect.fromLTWH(13, 12, 7, 5.5), ink);
      final notes = Path()..moveTo(7, 17.5)..lineTo(7, 5)
        ..lineTo(20, 2)..lineTo(20, 14.5)..lineTo(18, 14.5)
        ..lineTo(18, 7)..lineTo(9, 9)..lineTo(9, 17.5)..close();
      canvas.drawPath(notes, ink);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StudioMusicGlyphPainter oldDelegate) =>
      oldDelegate.drum != drum;
}

/// Entire cell is clickable in the shared FrostPad. Only the round actuator
/// itself and its fitted LED ring are painted here; labels keep their own row.
class StudioPadFace extends StatelessWidget {
  const StudioPadFace({super.key, required this.number, required this.assigned,
    required this.playing, required this.travel, required this.light,
    required this.label, required this.loop, this.pulse});
  final int number;
  final bool assigned, playing, loop;
  final double travel;
  final Color light;
  final Widget label;
  final Animation<double>? pulse;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 1, 2, 2),
    child: MediaQuery.withNoTextScaling(child: Column(children: [
      SizedBox(height: 14, child: Stack(fit: StackFit.expand, children: [
        Center(child: Text('P${number.toString().padLeft(2, '0')}', maxLines: 1,
          style: const TextStyle(fontFamily: 'monospace', color: Color(0xffbdcce4),
            fontSize: 10, letterSpacing: .8, height: 1.1))),
        if (loop) const Positioned(right: 0, top: 1, child: Icon(Icons.repeat, size: 10, color: Color(0xffbdcce4))),
      ])),
      const SizedBox(height: 4),
      Expanded(child: Center(child: AspectRatio(aspectRatio: 1,
        child: RepaintBoundary(child: CustomPaint(
          painter: _StudioDiscPainter(assigned: assigned, playing: playing,
            travel: travel, light: light, pulse: pulse),
          // Only the printed glyph follows the cap's physical press.
          // The LED ring, pad ID and song label stay stationary.
          child: Center(child: assigned
            ? ExcludeSemantics(child: Transform.translate(
                offset: Offset(0, .6 * travel),
                child: Transform.scale(scale: 1 - .035 * travel,
                  child: FittedBox(fit: BoxFit.scaleDown,
                    child: Padding(padding: const EdgeInsets.all(14),
                      child: _studioPadGlyph(number))))))
            : const SizedBox.shrink()),
        )),
      ))),
      const SizedBox(height: 5),
      SizedBox(height: 17, width: double.infinity,
        child: assigned ? Center(child: label) : const SizedBox.shrink()),
    ])),
  );
}

class _StudioDiscPainter extends CustomPainter {
  _StudioDiscPainter({required this.assigned, required this.playing,
    required this.travel, required this.light, this.pulse}) : super(repaint: pulse);
  final bool assigned, playing;
  final double travel;
  final Color light;
  final Animation<double>? pulse;

  @override
  void paint(Canvas canvas, Size size) {
    final r = math.min(size.width, size.height) / 2 - 2;
    if (r < 4) return;
    final c = size.center(Offset.zero);
    final outer = Rect.fromCircle(center: c, radius: r);
    final p = Paint();
    canvas.drawCircle(c.translate(0, 1.5), r, Paint()
      ..color = const Color(0xff101820)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5));
    canvas.drawCircle(c, r, p..shader = const LinearGradient(
      begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xff444c4e), Color(0xff1b2022), Color(0xff11191d)],
      stops: [0, .46, 1]).createShader(outer));
    p.shader = null;
    canvas.drawCircle(c, r - .5, p..color = const Color(0xff555e61)
      ..style = PaintingStyle.stroke..strokeWidth = .7);
    p.style = PaintingStyle.fill;
    final ringOuter = r * .82;
    final buttonR = r * .70;
    canvas.save();
    canvas.clipPath(Path()..addOval(outer));
    canvas.drawCircle(c, ringOuter, p..color = const Color(0xff29332e));
    if (playing) {
      final intensity = .65 + .35 * Curves.easeInOut.transform(pulse?.value ?? 1.0);
      final active = Color.lerp(const Color(0xff303b36), light, intensity)!;
      // The light pipe is a fitted annulus: keep its illumination and
      // highlights outside the opaque actuator, without a blurred halo.
      canvas.save();
      canvas.clipPath(Path()
        ..fillType = PathFillType.evenOdd
        ..addOval(Rect.fromCircle(center: c, radius: ringOuter))
        ..addOval(Rect.fromCircle(center: c, radius: buttonR)));
      canvas.drawCircle(c, ringOuter, p..color = active);
      canvas.drawCircle(c, ringOuter - r * .025, Paint()
        ..style = PaintingStyle.stroke..strokeWidth = r * .025
        ..color = Color.lerp(active, Colors.white, .23)!);
      canvas.restore();
    } else {
      canvas.drawCircle(c, ringOuter - .5, p..color = const Color(0xff303b36));
    }
    // Fixed inner socket keeps the LED's inner edge exactly the same.
    // Only the assigned ivory actuator recedes into this socket on a touch.
    // Empty dark caps and the exterior hardware never move or flash.
    final press = assigned ? travel.clamp(0.0, 1.0).toDouble() : 0.0;
    final socket = Rect.fromCircle(center: c, radius: buttonR);
    canvas.drawCircle(c, buttonR, p..color = const Color(0xff141a1d));
    canvas.save();
    canvas.clipPath(Path()..addOval(socket));
    final capRadius = buttonR * (1 - .045 * press);
    final center = c.translate(0, math.min(.6, buttonR * .025) * press);
    final cap = Rect.fromCircle(center: center, radius: capRadius);
    // Keep the playing cap crisp and opaque; only the LED pulses.
    final colors = assigned
      ? [Color.lerp(playing ? const Color(0xfff8f9f4) : const Color(0xffe3e5dd),
           const Color(0xffa3aaa1), press)!,
         Color.lerp(playing ? const Color(0xffeceee8) : const Color(0xffc4c7bd),
           const Color(0xffb4b9af), press)!,
         Color.lerp(playing ? const Color(0xffd1d5cc) : const Color(0xffadafa5),
           const Color(0xffd0d4c9), press)!]
      : const [Color(0xff777f81), Color(0xff505a5e), Color(0xff394448)];
    canvas.drawCircle(center, capRadius, p..shader = LinearGradient(
      begin: Alignment.lerp(Alignment.topLeft, Alignment.topCenter, press)!,
      end: Alignment.lerp(Alignment.bottomRight, Alignment.bottomCenter, press)!, colors: colors,
      stops: const [0, .55, 1]).createShader(cap));
    p.shader = null;
    canvas.drawCircle(center, capRadius - .35, p..style = PaintingStyle.stroke
      ..strokeWidth = .7..color = assigned
        ? (playing ? const Color(0xff59605b) : const Color(0xffb4b8af))
        : const Color(0xff606c70));
    canvas.drawCircle(center, capRadius * .72, p..strokeWidth = .5
      ..color = const Color(0x22ffffff));
    if (press > 0) {
      // Inset shade inside the cap, not a shadow or ripple over the LED ring.
      canvas.save();
      canvas.clipPath(Path()..addOval(cap));
      canvas.drawArc(cap.deflate(.25), math.pi * 1.08, math.pi * .84, false,
        Paint()..style = PaintingStyle.stroke..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xff303b33).withValues(alpha: .62 * press)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1));
      canvas.restore();
    }
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StudioDiscPainter oldDelegate) =>
    oldDelegate.assigned != assigned || oldDelegate.playing != playing ||
    oldDelegate.travel != travel || oldDelegate.light != light || oldDelegate.pulse != pulse;
}
