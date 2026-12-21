import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

// All hardware details are vector-painted; no bitmap textures or asset decoding.
class MetalChassisPainter extends CustomPainter {
  const MetalChassisPainter();

  @override
  void paint(Canvas canvas, Size size) {
    // Keep the metal chassis smooth without an extra inner outline.
    if (size.width < 12 || size.height < 12) return;
    // Match the existing hardware with one screw on each lower side rail.
    // Stay above the rounded bottom corners and outside the ad content.
    for (final y in <double>[5, 85, 132, if (size.height >= 180) size.height - 20]) {
      if (y + 4 >= size.height || size.width < 100) continue;
      // Inset the two rows flanking the bank controls, leaving a clear gap.
      final sideInset = (y == 85 || y == 132) ? 6.0 : 3.5;
      for (final x in <double>[sideInset, size.width - sideInset]) {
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
      padding: EdgeInsets.fromLTRB(3, 2 + 2 * travel, 3, !lcd && signal != null ? 7 : 3),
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
    p.shader = lcd
      ? (signal != null
          ? const LinearGradient(begin: Alignment.centerLeft, end: Alignment.centerRight,
              colors: [Color(0xff183e21), Color(0xff193522), Color(0xff193522), Color(0xff183e21)],
              stops: [0, .24, .76, 1]).createShader(face)
          : const RadialGradient(radius: 1.4,
              colors: [Color(0xff315a38), Color(0xff244831), Color(0xff132e20)],
              stops: [0, .55, 1]).createShader(face))
      : LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: enabled ? const [Color(0xff3e4246), Color(0xff24272a), Color(0xff292c2f), Color(0xff1b1e21)] :
            const [Color(0xff3d4144), Color(0xff292d30)]).createShader(face);
    canvas.drawRRect(rr, p);
    p.shader = null;
    // Active bank: edge-lit LCD glass. Keep the central text area dark.
    if (lcd && signal != null) {
      canvas.save();
      canvas.clipRRect(rr);
      final edgeWidth = face.width * .29;
      final left = Rect.fromLTWH(face.left, face.top, edgeWidth, face.height);
      final right = Rect.fromLTWH(face.right - edgeWidth, face.top, edgeWidth, face.height);
      const edgeColors = [
        Color(0xffbaff9a), Color(0xff6dfc49), Color(0xff2acb35),
        Color(0xff1f8f2c), Color(0x001a4827),
      ];
      const edgeStops = [0.0, .08, .25, .43, 1.0];
      p.shader = const LinearGradient(begin: Alignment.centerLeft, end: Alignment.centerRight,
        colors: edgeColors, stops: edgeStops).createShader(left);
      canvas.drawRect(left, p);
      p.shader = const LinearGradient(begin: Alignment.centerRight, end: Alignment.centerLeft,
        colors: edgeColors, stops: edgeStops).createShader(right);
      canvas.drawRect(right, p);
      p.shader = null;
      canvas.restore();
    }
    p.style = PaintingStyle.stroke;
    p.strokeWidth = .65;
    p.shader = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xff8b9093), Color(0xff34383b), Color(0xff16191b)]).createShader(face);
    canvas.drawRRect(rr.deflate(.25), p);
    p.shader = null;
    p.style = PaintingStyle.fill;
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


typedef MeterTrack = ({String path, int positionMs, double volume, int bankId});

/// Local source-level indicator. No microphone, audio output capture or
/// random animation; the playback clock indexes actual decoded PCM windows.
class MetalLevelMeter extends StatefulWidget {
  const MetalLevelMeter({super.key, required this.running, required this.tracks, this.flight = false, this.bankId, this.onBankSignal, this.signalOnly = false, this.bankTrace = false});
  final bool flight;
  final bool running;
  final bool signalOnly;
  // Only Round Pads Pro displays an unsmoothed relative signal trace.
  final bool bankTrace;
  final List<MeterTrack> Function() tracks;
  final int? bankId;
  final void Function(int bankId, double? amplitude)? onBankSignal;
  @override
  State<MetalLevelMeter> createState() => _MetalLevelMeterState();
}

class _MetalLevelMeterState extends State<MetalLevelMeter> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const _channel = MethodChannel('audioxpert/soundboard_support');
  int get _binMs => widget.flight ? 25 : 50;
  int get _windowMs => _binMs * 160;
  int get _retryMs => widget.flight ? 1500 : 5000;
  final _windows = <(String, int), List<double>>{};
  final _failed = <(String, int), DateTime>{};
  final _level = ValueNotifier<int>(0);
  final _flightLevel = ValueNotifier<double>(0);
  late final Ticker _flightTicker;
  Duration _lastFrame = Duration.zero;
  double _flightTarget = 0;
  double _flightEnvelope = 0;
  double? _bankEnvelope;
  static const _flightThresholds = [-40.0, -32.0, -26.0, -21.0, -17.0, -14.0, -11.0, -8.5, -6.0, -4.0, -2.0, -.5];
  Timer? _timer;
  bool _busy = false;
  bool _foreground = true;
  double _envelope = 0;
  String? _source;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _flightTicker = createTicker(_animateFlight);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    _sync();
  }
  @override
  void didUpdateWidget(covariant MetalLevelMeter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.flight != widget.flight || oldWidget.signalOnly != widget.signalOnly ||
        oldWidget.bankTrace != widget.bankTrace) {
      _timer?.cancel(); _timer = null;
      _windows.clear(); _failed.clear(); _envelope = 0; _source = null; _level.value = 0;
      _resetFlight();
    }
    if (oldWidget.bankId != widget.bankId) _publishBankSignal(null);
    _sync();
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }
  @override
  void didHaveMemoryPressure() {
    _windows.clear();
    _failed.clear();
  }
  void _resetFlight() {
    _flightTicker.stop();
    _lastFrame = Duration.zero;
    _flightTarget = 0;
    _flightEnvelope = 0;
    _flightLevel.value = 0;
    _publishBankSignal(null);
  }

  // Reuse the same decoded PCM windows as the L/R meter; no extra decoder.
  // Keep the displayed bank separate even when other banks play in MIX mode.
  void _publishBankSignal(double? amplitude) {
    final id = widget.bankId;
    if (!widget.flight || id == null) return;
    if (amplitude == null || widget.bankTrace) {
      // A level-history trace needs actual successive RMS values, not
      // the peak-hold smoothing used by the other skins' LED meters.
      _bankEnvelope = amplitude;
    } else {
      final previous = _bankEnvelope ?? amplitude;
      _bankEnvelope = previous + (amplitude - previous) *
          (amplitude >= previous ? .65 : .27);
    }
    widget.onBankSignal?.call(id, _bankEnvelope);
  }

  // Follow decoded source PCM, interpolating LED brightness at display refresh
  // rate. Fast attack preserves transients; slower release avoids flicker.
  void _animateFlight(Duration elapsed) {
    if (!widget.flight || !_foreground || !widget.running) return;
    final dt = ((elapsed - _lastFrame).inMicroseconds / 1000000).clamp(0.0, .05).toDouble();
    _lastFrame = elapsed;
    if (dt <= 0) return;
    final tau = _flightTarget > _flightEnvelope ? .022 : .095;
    _flightEnvelope += (_flightTarget - _flightEnvelope) * (1 - math.exp(-dt / tau));
    final db = _flightEnvelope > .0001 ? 20 * math.log(_flightEnvelope) / math.ln10 : -80.0;
    double level = 0;
    if (db >= _flightThresholds.last) {
      level = 12;
    } else if (db > -48) {
      if (db < _flightThresholds.first) {
        level = (db + 48) / 8;
      } else {
        for (var i = 0; i < _flightThresholds.length - 1; i++) {
          if (db < _flightThresholds[i + 1]) {
            level = i + 1 + (db - _flightThresholds[i]) / (_flightThresholds[i + 1] - _flightThresholds[i]);
            break;
          }
        }
      }
    }
    if (level == 0 || (level - _flightLevel.value).abs() >= .005) _flightLevel.value = level;
  }

  void _sync() {
    if (widget.running && _foreground) {
      if (widget.flight && !widget.signalOnly && !_flightTicker.isActive) {
        _lastFrame = Duration.zero;
        _flightTicker.start();
      }
      if (_timer == null) {
        _timer = Timer.periodic(Duration(milliseconds: _binMs), (_) => _tick());
        _tick();
      }
    } else {
      _timer?.cancel();
      _timer = null;
      _envelope = 0;
      _source = null;
      _level.value = 0;
      _resetFlight();
    }
  }
  Future<void> _load((String, int) key) async {
    if (_busy || _windows.containsKey(key)) return;
    final failedAt = _failed[key];
    if (failedAt != null && DateTime.now().difference(failedAt).inMilliseconds < _retryMs) return;
    _busy = true;
    final flight = widget.flight;
    final trace = widget.bankTrace;
    try {
      final raw = await _channel.invokeListMethod<num>('readMeter',
        {'path': key.$1, 'startMs': key.$2, 'fast': flight, 'rmsOnly': trace})
          .timeout(const Duration(seconds: 5));
      if (!mounted || widget.flight != flight || widget.bankTrace != trace) return;
      if (raw == null || raw.length != 160) {
        _failed[key] = DateTime.now();
      } else {
        _failed.remove(key);
        _windows[key] = raw.map((n) => n.isFinite ? n.toDouble().clamp(0.0, 1.0).toDouble() : 0.0).toList(growable: false);
        while (_windows.length > 24) { _windows.remove(_windows.keys.first); }
      }
    } catch (_) {
      if (mounted && widget.flight == flight && widget.bankTrace == trace) _failed[key] = DateTime.now();
    } finally {
      _busy = false;
      if (mounted) {
        while (_failed.length > 24) { _failed.remove(_failed.keys.first); }
      }
    }
  }
  void _tick() {
    if (!mounted || !_foreground || !widget.running) return;
    final tracks = widget.tracks();
    if (tracks.isEmpty) {
      _envelope = 0;
      _level.value = 0;
      _source = null;
      _flightTarget = 0;
      _flightEnvelope = 0;
      _flightLevel.value = 0;
      _publishBankSignal(null);
      return;
    }
    // Keep the global meter's established strongest-source response.
    // The selected bank gets a combined energy estimate from its own
    // available PCM envelopes, not a claim to measure the master output.
    // Newer pads retain decoding priority.
    if (_source != tracks.first.path) {
      _source = tracks.first.path;
      _envelope = 0;
    }
    double amplitude = 0;
    double bankEnergy = 0;
    int bankSampleCount = 0;
    (String, int)? missing;
    (String, int)? ahead;
    for (final track in tracks) {
      final start = (track.positionMs ~/ _windowMs) * _windowMs;
      final key = (track.path, start);
      final samples = _windows[key];
      if (samples == null) {
        final retry = _failed[key];
        if (retry == null || DateTime.now().difference(retry).inMilliseconds >= _retryMs) missing ??= key;
      } else {
        final index = ((track.positionMs - start) ~/ _binMs).clamp(0, 159).toInt();
        final sample = samples[index] * track.volume;
        amplitude = math.max(amplitude, sample);
        if (widget.flight && track.bankId == widget.bankId) {
          // Independent source energy: sqrt(sum of squared amplitudes).
          // Include the current pad gain, exclude every other bank.
          bankEnergy += sample * sample;
          bankSampleCount++;
        }
        if (track.positionMs - start >= (widget.flight ? 1750 : 5500) && !_windows.containsKey((track.path, start + _windowMs))) {
          final next = (track.path, start + _windowMs);
          final retry = _failed[next];
          if (retry == null || DateTime.now().difference(retry).inMilliseconds >= _retryMs) ahead ??= next;
        }
      }
    }
    final request = missing ?? ahead;
    if (request != null && !_busy) unawaited(_load(request));
    if (widget.flight) {
      _flightTarget = amplitude.clamp(0.0, 1.0).toDouble();
      // Averaging energy for the relative trace preserves dynamics with
      // multiple overlapping pads instead of hard-clipping the sum at 1.
      // The Flight Case and Percussion LED meters retain their old response.
      final bankAmplitude = bankSampleCount > 0
          ? math.sqrt(widget.bankTrace ? bankEnergy / bankSampleCount : bankEnergy)
              .clamp(0.0, 1.0).toDouble()
          : null;
      _publishBankSignal(bankAmplitude);
      return;
    }
    // Keep the original Analog Pro response unchanged.
    _envelope = amplitude >= _envelope ? amplitude : math.max(amplitude, _envelope * .62);
    final db = _envelope > 0.0001 ? 20 * math.log(_envelope) / math.ln10 : -80.0;
    const thresholds = [-36, -30, -24, -20, -16, -13, -10, -8, -6, -4, -2, -.5];
    _level.value = thresholds.where((threshold) => db >= threshold).length;
  }
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _flightTicker.dispose();
    _flightLevel.dispose();
    _level.dispose();
    _windows.clear();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => widget.signalOnly ? const SizedBox.shrink() : RepaintBoundary(
    child: widget.flight ? Semantics(label: 'Two synchronized source audio level dots', child: Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(width: 31, height: 76, child: CustomPaint(painter: _FlightDotPainter(_flightLevel))),
      const SizedBox(height: 3),
      const SizedBox(width: 31, child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [Text('L', style: TextStyle(fontSize: 8, height: 1, color: Color(0xffcccccc))), Text('R', style: TextStyle(fontSize: 8, height: 1, color: Color(0xffcccccc)))])),
    ])) : Semantics(label: 'Source audio level meter', child: Column(
      mainAxisSize: MainAxisSize.min, children: [
        SizedBox(height: 13, width: double.infinity,
          child: CustomPaint(painter: _MetalMeterPainter(_level))),
        const SizedBox(height: 2),
        const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('−30', style: TextStyle(fontSize: 7, color: Color(0xfff1f3f4), height: 1)),
          Text('−20', style: TextStyle(fontSize: 7, color: Color(0xfff1f3f4), height: 1)),
          Text('−10', style: TextStyle(fontSize: 7, color: Color(0xfff1f3f4), height: 1)),
          Text('0 dBFS', style: TextStyle(fontSize: 7, color: Color(0xfff1f3f4), height: 1)),
        ]),
      ],
    )),
  );
}

class _MetalMeterPainter extends CustomPainter {
  _MetalMeterPainter(this.level) : super(repaint: level);
  final ValueNotifier<int> level;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 30 || size.height < 8) return;
    final p = Paint()..isAntiAlias = true;
    final rect = Offset.zero & size;
    canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(3)), p..color = const Color(0xff111513));
    final w = (size.width - 6 - 11 * 1.5) / 12;
    for (var i = 0; i < 12; i++) {
      final led = Rect.fromLTWH(3 + i * (w + 1.5), 3, w, size.height - 6);
      final on = i < level.value;
      final base = i == 11 ? const Color(0xff421f20) : i >= 8 ? const Color(0xff403a17) : const Color(0xff173720);
      final colors = i == 11 ? const [Color(0xffffaba0), Color(0xffff3c2e), Color(0xffb51c13)]
        : i >= 8 ? const [Color(0xfffff7a4), Color(0xfff8d42d), Color(0xffb88a10)]
        : const [Color(0xffb3ff9b), Color(0xff4fe944), Color(0xff23a629)];
      p.color = base;
      p.shader = on ? LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: colors).createShader(led) : null;
      canvas.drawRRect(RRect.fromRectAndRadius(led, const Radius.circular(1)), p);
      p.shader = null;
    }
  }
  @override
  bool shouldRepaint(covariant _MetalMeterPainter oldDelegate) => oldDelegate.level != level;
}

class _FlightDotPainter extends CustomPainter {
  _FlightDotPainter(this.level):super(repaint:level);
  final ValueNotifier<double> level;
  @override void paint(Canvas c, Size size){
    final p=Paint();
    c.drawRRect(RRect.fromRectAndRadius(Offset.zero & size,const Radius.circular(2)),p..color=const Color(0xff080a09));
    for(final x in [3.0,18.0]){
      for(int i=0;i<12;i++){
        final r=Rect.fromLTWH(x,3.0+(11-i)*6.0,10,4);
        final distance = level.value - (i + 1);
        final main = math.max(0.0, 1.0 - distance.abs());
        final trail = distance > 0 ? .32 * math.exp(-distance * .42) : 0.0;
        final intensity = level.value > 0 ? math.max(main, trail).clamp(0.0, 1.0).toDouble() : 0.0;
        final colors=i>=10?const [Color(0xffffaf9a),Color(0xffef3022)]:i>=8?const [Color(0xfffff5a1),Color(0xfff6c525)]:const [Color(0xffc1ffac),Color(0xff5ae73b),Color(0xff22952c)];
        final base=i>=10?const Color(0xff351918):i>=8?const Color(0xff332a13):const Color(0xff17281b);
        p.color=base;
        p.shader = intensity > .005 ? LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: colors.map((color) => Color.lerp(base, color, intensity)!).toList(growable: false)).createShader(r) : null;
        c.drawRRect(RRect.fromRectAndRadius(r,const Radius.circular(1)),p);
        p.shader=null;
      }
    }
  }
  @override bool shouldRepaint(covariant _FlightDotPainter oldDelegate)=>oldDelegate.level!=level;
}
