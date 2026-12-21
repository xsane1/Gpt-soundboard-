import 'dart:math' as math;
import 'package:flutter/material.dart';

const _red = [Color(0xffe94a4c), Color(0xff96141b), Color(0xffd62d35), Color(0xff8e1218)];
const _rail = [Color(0xff700b11), Color(0xffec464c), Color(0xffa31820), Color(0xffd62e36), Color(0xff8b1017), Color(0xffe23e44), Color(0xff770b13)];
const _railStops = [0.0, .15, .28, .45, .55, .78, 1.0];

void _fill(Canvas c, Rect r, double radius, List<Color> colors, {Alignment begin = Alignment.topLeft, Alignment end = Alignment.bottomRight, List<double>? stops}) {
  if (r.width <= 0 || r.height <= 0) return;
  c.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(radius)), Paint()..shader = LinearGradient(begin: begin, end: end, colors: colors, stops: stops).createShader(r));
}
void _outline(Canvas c, Rect r, double radius, Color color, [double width = .8]) {
  if (r.width <= 0 || r.height <= 0) return;
  c.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(radius)), Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = width);
}
void _screw(Canvas c, Offset o, double r, {bool cross = true}) {
  final p = Paint();
  c.drawCircle(o.translate(0,.65), r+.25, p..color = const Color(0xff08090a));
  p.shader = const RadialGradient(center: Alignment(-.4,-.5), radius: 1.1, colors: [Color(0xff777b7d), Color(0xff303335), Color(0xff090b0c)], stops: [0,.4,1]).createShader(Rect.fromCircle(center:o,radius:r));
  c.drawCircle(o,r,p);
  p.shader = null;
  if (cross) {
    p.color = const Color(0xff090a0b); p.strokeWidth = math.max(.55,r*.28);
    c.drawLine(o.translate(-r*.55,-r*.48),o.translate(r*.55,r*.48),p);
    c.drawLine(o.translate(-r*.48,r*.55),o.translate(r*.48,-r*.55),p);
  }
}
void _corner(Canvas c, Offset o, double side, bool right, bool bottom, {bool mini = false}) {
  c.save(); c.translate(o.dx,o.dy); c.scale(right ? -1.0 : 1.0, bottom ? -1.0 : 1.0);
  c.scale(side/64);
  final path = Path()..moveTo(25,2)..lineTo(53,2)..quadraticBezierTo(61,2,60,12)..lineTo(59,17)..quadraticBezierTo(58,22,49,22)..lineTo(33,22)..quadraticBezierTo(22,22,22,33)..lineTo(22,49)..quadraticBezierTo(22,59,13,60)..lineTo(8,59)..quadraticBezierTo(2,58,2,50)..lineTo(2,25)..quadraticBezierTo(2,5,25,2)..close();
  c.drawPath(path,Paint()..shader=const LinearGradient(colors:[Color(0xff505355),Color(0xff292b2d),Color(0xff171819)]).createShader(const Rect.fromLTWH(0,0,64,64)));
  c.drawPath(path,Paint()..color=(mini ? const Color(0xff929698) : const Color(0xff646769))..style=PaintingStyle.stroke..strokeWidth=(mini ? 2 : 1));
  final o2=const Offset(16.5,16.5);
  c.drawCircle(o2,15.5,Paint()..shader=const RadialGradient(center:Alignment(-.45,-.55), radius:1.05, colors:[Color(0xff909395),Color(0xff4c4f51),Color(0xff252729),Color(0xff050607)],stops:[0,.18,.45,1]).createShader(Rect.fromCircle(center:o2,radius:15.5)));
  for(final pos in mini ? const [Offset(46,12),Offset(12,46)] : const [Offset(36,12),Offset(50,12),Offset(12,36),Offset(12,50)]) {
    _screw(c,pos,mini?5:4,cross:false);
  }
  c.restore();
}
void _corners(Canvas c, Rect r, double side, {bool mini=false}) {
  _corner(c,r.topLeft,side,false,false,mini:mini);
  _corner(c,r.topRight,side,true,false,mini:mini);
  _corner(c,r.bottomLeft,side,false,true,mini:mini);
  _corner(c,r.bottomRight,side,true,true,mini:mini);
}
void _frame(Canvas c, Rect r, {double radius=6, double width=4}) {
  _fill(c,r,radius,_red);
  _outline(c,r.deflate(.5),radius,const Color(0xffec6868),.65);
  _fill(c,r.deflate(width),math.max(1.0,radius-width),const [Color(0xff111313),Color(0xff1b1d1e)]);
}

class FlightChassisPainter extends CustomPainter {
  const FlightChassisPainter();
  @override void paint(Canvas c, Size size) {
    final r=Offset.zero & size;
    if(size.width<60 || size.height<60)return;
    c.save(); c.clipRRect(RRect.fromRectAndRadius(r,const Radius.circular(19)));
    c.drawRect(r,Paint()..color=const Color(0xffaa1922));
    final body=r.deflate(12);
    c.drawRRect(RRect.fromRectAndRadius(body,const Radius.circular(7)),Paint()..color=const Color(0xff303232));
    c.save(); c.clipRRect(RRect.fromRectAndRadius(body,const Radius.circular(7)));
    final dark=Paint()..color=const Color(0xff191b1b)..style=PaintingStyle.stroke..strokeWidth=1.1;
    final shine=Paint()..color=const Color(0xff565858)..style=PaintingStyle.stroke..strokeWidth=.6;
    for(double y=body.top;y<body.bottom;y+=24){
      for(double x=body.left;x<body.right;x+=14){
        final p=Path()..moveTo(x+7,y)..lineTo(x+14,y+4)..lineTo(x+14,y+12)..lineTo(x+7,y+16)..lineTo(x,y+12)..lineTo(x,y+4)..close()..moveTo(x,y+12)..lineTo(x+7,y+16)..lineTo(x+7,y+24)..moveTo(x+14,y+12)..lineTo(x+7,y+16);
        c.drawPath(p,dark);
        c.drawPath(Path()..moveTo(x+1,y+5)..lineTo(x+7,y+2)..lineTo(x+13,y+5),shine);
      }
    }
    c.restore();
    for(final x in [0.0,size.width-12]){
      _fill(c,Rect.fromLTWH(x,25,12,size.height-50),0,_rail,begin:Alignment.centerLeft,end:Alignment.centerRight,stops:_railStops);
      for(int i=1;i<=5;i++){_screw(c,Offset(x+6,25+(size.height-50)*i/6),2.4,cross:false);}
    }
    for(final y in [0.0,size.height-12]){
      _fill(c,Rect.fromLTWH(25,y,size.width-50,12),0,_rail,begin:Alignment.topCenter,end:Alignment.bottomCenter,stops:_railStops);
      for(int i=1;i<=3;i++){_screw(c,Offset(25+(size.width-50)*i/4,y+6),2.4,cross:false);}
    }
    _outline(c,body,7,const Color(0xff171818),1);
    _corners(c,r,44);
    c.restore();
  }
  @override bool shouldRepaint(covariant FlightChassisPainter oldDelegate)=>false;
}

class FlightWellPainter extends CustomPainter {
  const FlightWellPainter({this.foreground=false});
  final bool foreground;
  @override void paint(Canvas c, Size size) {
    final r=Offset.zero & size;
    if(size.width<20 || size.height<20)return;
    if(foreground){
      final inner=r.deflate(15);
      final strip=Rect.fromLTWH(inner.left,inner.bottom-6,inner.width,6);
      _fill(c,strip,0,const [Color(0x00000000),Color(0x99000000)],begin:Alignment.topCenter,end:Alignment.bottomCenter);
      return;
    }
    _frame(c,r,radius:8,width:7);
    _outline(c,r.deflate(7),4,const Color(0xff0b0c0c),2);
    for(final o in [const Offset(3.5,3.5),Offset(size.width-3.5,3.5),Offset(3.5,size.height-3.5),Offset(size.width-3.5,size.height-3.5)]){_screw(c,o,2.4);}
  }
  @override bool shouldRepaint(covariant FlightWellPainter oldDelegate)=>oldDelegate.foreground!=foreground;
}

class FlightFacePainter extends CustomPainter {
  FlightFacePainter({this.travel=0,this.playing=false,this.lcd=false,this.mount=false,this.pad=false,this.pulse}):super(repaint:pulse);
  final double travel;
  final bool playing,lcd,mount,pad;
  final Animation<double>? pulse;
  @override void paint(Canvas c, Size size){
    if(size.width<14 || size.height<14)return;
    final r=Offset.zero & size;
    final inset=mount?5.0:4.0;
    if(mount){
      _fill(c,r,5,const [Color(0xff474a4b),Color(0xff262829),Color(0xff202223)],stops:const [0,.4,1]);
      _outline(c,r.deflate(.5),5,const Color(0xff717476));
    }else{_frame(c,r);}
    final face=Rect.fromLTRB(inset+(mount?3:0),inset+travel*1.5,size.width-inset-(mount?3:0),size.height-inset);
    if(face.width>0 && face.height>0){
      final colors = lcd
          ? (playing ? const [Color(0xff4c201e), Color(0xff291313), Color(0xff1c1010)] : const [Color(0xff221719), Color(0xff100d0e), Color(0xff190d10)])
          : const [Color(0xff383a3b), Color(0xff292b2c), Color(0xff212324)];
      if (pad) {
        // Midnight Blue remains the same during playback. Only the fitted LED pulses.
        _fill(c, face, 3, const [Color(0xff475e78), Color(0xff2e415a), Color(0xff1d2d41)],
          stops: const [0, .55, 1]);
        _outline(c, face, 3, const Color(0xff142334));
        final cap = RRect.fromRectAndRadius(face, const Radius.circular(3));
        c.save();
        c.clipRRect(cap);
        c.drawLine(face.topLeft.translate(2, 1), face.topRight.translate(-2, 1),
          Paint()..color = const Color(0xff637b94)..strokeWidth = .75);
        final bevel = Rect.fromLTRB(face.left, face.bottom - 4, face.right, face.bottom);
        _fill(c, bevel, 0, const [Color(0x00080f1d), Color(0x66080f1d)],
          begin: Alignment.topCenter, end: Alignment.bottomCenter);
        // Centered half-width housing, flush with the cap's bottom edge.
        // Round the upper corners only; leave the bottom flat and no side glow.
        final slotHeight = math.min(7.0, face.height * .25);
        final slot = Rect.fromLTWH(face.left + face.width * .25, face.bottom - slotHeight,
          face.width * .50, slotHeight);
        final housing = RRect.fromRectAndCorners(slot,
          topLeft: const Radius.circular(5), topRight: const Radius.circular(5));
        c.drawRRect(housing, Paint()..shader = const LinearGradient(
          begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: [Color(0xff35404e), Color(0xff141b26)]).createShader(slot));
        c.drawRRect(housing.deflate(.35), Paint()..color = const Color(0xff101822)
          ..style = PaintingStyle.stroke..strokeWidth = .7);
        final lens = Rect.fromLTRB(slot.left + 1, slot.top + 1, slot.right - 1, slot.bottom);
        if (lens.width > 0 && lens.height > 0) {
          final intensity = playing ? .48 + .52 * Curves.easeInOut.transform(pulse?.value ?? 1.0) : 0.0;
          final lensColors = [
            Color.lerp(const Color(0xff553138), const Color(0xffffb19c), intensity)!,
            Color.lerp(const Color(0xff492b31), const Color(0xffff4b37), intensity)!,
            Color.lerp(const Color(0xff36212a), const Color(0xffdc2619), intensity)!,
            Color.lerp(const Color(0xff321d26), const Color(0xffb91c13), intensity)!,
          ];
          c.drawRRect(RRect.fromRectAndCorners(lens,
            topLeft: const Radius.circular(3), topRight: const Radius.circular(3)),
            Paint()..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
              colors: lensColors, stops: const [0, .4, .85, 1]).createShader(lens));
        }
        c.restore();
      } else {
        _fill(c,face,3,colors);
        _outline(c,face,3,const Color(0xff0b0c0c));
        if(!lcd)c.drawLine(face.topLeft.translate(2,1),face.topRight.translate(-2,1),
          Paint()..color=const Color(0x447c8081)..strokeWidth=1);
      }
    }
    if(mount){
      for(final o in [const Offset(4.5,4.5),Offset(size.width-4.5,4.5),Offset(4.5,size.height-4.5),Offset(size.width-4.5,size.height-4.5)]){_screw(c,o,2.8);}
    }else{_corners(c,r,13,mini:true);}
  }
  @override bool shouldRepaint(covariant FlightFacePainter oldDelegate)=>oldDelegate.travel!=travel||oldDelegate.playing!=playing||oldDelegate.lcd!=lcd||oldDelegate.mount!=mount||oldDelegate.pad!=pad||oldDelegate.pulse!=pulse;
}

class FlightKeyFace extends StatelessWidget {
  const FlightKeyFace({super.key, required this.child, this.travel=0, this.playing=false,
    this.lcd=false, this.mount=false, this.bankSignal});
  final Widget child;
  final double travel;
  final bool playing,lcd,mount;
  final double? Function()? bankSignal;

  @override
  Widget build(BuildContext context) {
    // Only the central Flight Case bank screen gets Twin Pulse Chambers.
    // The physical frame, pad faces, arrow caps and utility keys stay intact.
    if (lcd) {
      return CustomPaint(
        painter: FlightFacePainter(travel: travel, lcd: true, mount: mount),
        child: Stack(fit: StackFit.expand, children: [
          Positioned.fill(child: RepaintBoundary(child: _FlightBankLights(
            playing: playing, travel: travel, mount: mount, bankSignal: bankSignal))),
          Padding(padding: EdgeInsets.fromLTRB(17, 5 + travel * 1.5, 17, 5),
            child: Center(child: child)),
        ]),
      );
    }
    return CustomPaint(
      painter: FlightFacePainter(travel: travel, playing: playing, mount: mount),
      child: Padding(padding: EdgeInsets.fromLTRB(mount ? 9 : 6, 5 + travel * 1.5, mount ? 9 : 6, 5),
        child: Center(child: child)),
    );
  }
}

class _FlightBankLights extends StatefulWidget {
  const _FlightBankLights({required this.playing, required this.travel, required this.mount, this.bankSignal});
  final bool playing, mount;
  final double travel;
  final double? Function()? bankSignal;

  @override
  State<_FlightBankLights> createState() => _FlightBankLightsState();
}

class _FlightBankLightsState extends State<_FlightBankLights>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _phase;
  late final AnimationController _reveal;
  bool _reduceMotion = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _phase = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));
    _reveal = AnimationController(vsync: this, duration: const Duration(milliseconds: 200))
      ..addStatusListener(_onRevealStatus);
  }

  void _onRevealStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.playing) {
      _phase.stop();
      _phase.value = 0;
    }
  }

  void _sync() {
    if (!_foreground || _reduceMotion) {
      _phase.stop();
      _phase.value = .25;
      _reveal.stop();
      _reveal.value = widget.playing ? 1 : 0;
      return;
    }
    if (widget.playing) {
      if (!_phase.isAnimating) _phase.repeat();
      if (_reveal.status != AnimationStatus.completed &&
          _reveal.status != AnimationStatus.forward) {
        _reveal.forward();
      }
    } else if (_reveal.status != AnimationStatus.dismissed) {
      if (_reveal.status != AnimationStatus.reverse) _reveal.reverse();
    } else {
      _phase.stop();
      _phase.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _sync();
  }

  @override
  void didUpdateWidget(covariant _FlightBankLights oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playing != widget.playing) _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _reveal.removeStatusListener(_onRevealStatus);
    _reveal.dispose();
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _TwinPulseBankPainter(travel: widget.travel, mount: widget.mount,
      phase: _phase, reveal: _reveal, bankSignal: widget.bankSignal),
  );
}

/// Twin Pulse Chambers: red standby lenses, smoked blue playing display,
/// and three inward-moving light waves per side with a 600 ms stagger.
/// Repaints only the inset screen; no layout or audio work on animation frames.
class _TwinPulseBankPainter extends CustomPainter {
  _TwinPulseBankPainter({required this.travel, required this.mount,
    required this.phase, required this.reveal, this.bankSignal})
      : super(repaint: Listenable.merge([phase, reveal]));

  final double travel;
  final bool mount;
  final Animation<double> phase, reveal;
  final double? Function()? bankSignal;

  @override
  void paint(Canvas canvas, Size size) {
    final inset = mount ? 5.0 : 4.0;
    final face = Rect.fromLTRB(inset + (mount ? 3 : 0), inset + travel * 1.5,
      size.width - inset - (mount ? 3 : 0), size.height - inset);
    if (face.width < 20 || face.height < 12) return;
    final active = Curves.easeInOut.transform(reveal.value);
    final colors = [
      Color.lerp(const Color(0xff242125), const Color(0xff192532), active)!,
      Color.lerp(const Color(0xff130e11), const Color(0xff101a25), active)!,
      Color.lerp(const Color(0xff201619), const Color(0xff0a121c), active)!,
    ];
    final clip = RRect.fromRectAndRadius(face, const Radius.circular(3));
    canvas.save();
    canvas.clipRRect(clip);
    _fill(canvas, face, 3, colors, begin: Alignment.topLeft, end: Alignment.bottomRight);
    final chamberWidth = math.min(50.0, face.width * .27);
    // Exact same mirrored geometry and phase on both sides.
    final signal = bankSignal?.call();
    // Subtle source-level brightness only; retain the approved pulse rhythm.
    final modulation = signal == null ? 1.0 : .78 + .22 * math.sqrt(signal.clamp(0.0, 1.0));
    final corePulse = .55 + .45 * (.5 - .5 * math.cos(phase.value * 2 * math.pi));
    for (final mirror in [false, true]) {
      canvas.save();
      canvas.translate(mirror ? face.right : face.left, face.top);
      if (mirror) canvas.scale(-1, 1);
      final h = face.height;
      if (active < 1) {
        final lens = Rect.fromLTWH(7, h * .20, 2.5, h * .60);
        canvas.drawRRect(RRect.fromRectAndRadius(lens, const Radius.circular(1.5)),
          Paint()..color = const Color(0xffa52e34).withValues(alpha: .23 * (1 - active))
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
        canvas.drawRRect(RRect.fromRectAndRadius(lens, const Radius.circular(1.5)),
          Paint()..color = const Color(0xff83343c).withValues(alpha: 1 - active));
      }
      if (active > 0) {
        final field = Rect.fromLTWH(0, 0, math.min(face.width * .48, 105.0), h);
        canvas.drawRect(field, Paint()..shader = RadialGradient(
          center: Alignment.centerLeft, radius: 1.0,
          colors: [const Color(0xff245174).withValues(alpha: .95 * active),
            const Color(0xff15334b).withValues(alpha: .55 * active), const Color(0x0015334b)],
          stops: const [0, .40, 1],
        ).createShader(field));
        canvas.clipRect(Rect.fromLTWH(0, 3, chamberWidth, h - 6));
        final brightness = active * modulation * corePulse;
        final lens = Rect.fromLTWH(6, h * .16, 4, h * .68);
        final capsule = RRect.fromRectAndRadius(lens, const Radius.circular(2));
        canvas.drawRRect(capsule, Paint()
          ..color = const Color(0xff36a6e1).withValues(alpha: .68 * brightness)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8));
        canvas.drawRRect(capsule, Paint()
          ..color = const Color(0xff7ce5ff).withValues(alpha: .85 * brightness)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5));
        canvas.drawRRect(capsule, Paint()
          ..color = const Color(0xffd2f9ff).withValues(alpha: brightness));
        for (var i = 0; i < 3; i++) {
          final t = (phase.value + 1 - i / 3) % 1;
          final waveAlpha = (t < .25 ? t / .25 : (1 - t) / .75) * .9 * active * modulation;
          final distance = 8 + (chamberWidth - 17) * Curves.easeOut.transform(t);
          final span = h * (.28 + .38 * t);
          final wave = Path()
            ..moveTo(distance, (h - span) / 2)
            ..quadraticBezierTo(distance + 9, h / 2, distance, (h + span) / 2);
          canvas.drawPath(wave, Paint()..style = PaintingStyle.stroke..strokeWidth = 2.2
            ..strokeCap = StrokeCap.round
            ..color = const Color(0xff3ab6ec).withValues(alpha: waveAlpha * .7)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2));
          canvas.drawPath(wave, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.2
            ..strokeCap = StrokeCap.round
            ..color = const Color(0xffa5e9ff).withValues(alpha: waveAlpha));
        }
      }
      canvas.restore();
    }
    _outline(canvas, face, 3, const Color(0xff0b0c0c));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TwinPulseBankPainter oldDelegate) =>
      oldDelegate.travel != travel || oldDelegate.mount != mount ||
      oldDelegate.phase != phase || oldDelegate.reveal != reveal ||
      oldDelegate.bankSignal != bankSignal;
}

class FlightMeterMount extends StatelessWidget {
  const FlightMeterMount({super.key,required this.child});
  final Widget child;
  @override Widget build(BuildContext context)=>CustomPaint(painter:const _FlightMeterMountPainter(),child:Padding(padding:const EdgeInsets.fromLTRB(8,7,8,7),child:child));
}
class _FlightMeterMountPainter extends CustomPainter {
  const _FlightMeterMountPainter();
  @override void paint(Canvas c, Size size){
    final r=Offset.zero & size;
    _fill(c,r,5,const [Color(0xff474a4b),Color(0xff262829),Color(0xff202223)]);
    _outline(c,r.deflate(.5),5,const Color(0xff717476));
    for(final o in [const Offset(5,5),Offset(size.width-5,5),Offset(5,size.height-5),Offset(size.width-5,size.height-5)]){_screw(c,o,2.8);}
  }
  @override bool shouldRepaint(covariant _FlightMeterMountPainter oldDelegate)=>false;
}
