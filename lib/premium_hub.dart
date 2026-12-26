import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'orchid_ui.dart';
import 'premium_tools.dart';
import 'subscription_access.dart';

// Boxless gold crown. Isolate the tiny shine repaint from the audio board.
class PremiumCrownKey extends StatefulWidget {
  const PremiumCrownKey({super.key, required this.skin, required this.height,
    this.dark = false, this.onTap});
  final int skin;
  final double height;
  final bool dark;
  final VoidCallback? onTap;
  @override State<PremiumCrownKey> createState() => _PremiumCrownKeyState();
}
class _PremiumCrownKeyState extends State<PremiumCrownKey> with SingleTickerProviderStateMixin {
  late final AnimationController _shine = AnimationController(vsync: this,
    duration: const Duration(seconds: 5));
  void _syncShine() {
    final animate = widget.onTap != null && TickerMode.of(context) &&
      !MediaQuery.disableAnimationsOf(context);
    if (animate && !_shine.isAnimating) _shine.repeat();
    if (!animate && _shine.isAnimating) { _shine.stop(); _shine.value = 0; }
  }
  @override void didChangeDependencies() { super.didChangeDependencies(); _syncShine(); }
  @override void didUpdateWidget(covariant PremiumCrownKey oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.onTap == null) != (widget.onTap == null)) _syncShine();
  }
  @override void dispose() { _shine.dispose(); super.dispose(); }
  @override Widget build(BuildContext context) => Semantics(
    button: true, enabled: widget.onTap != null, label: 'Premium access',
    onTap: widget.onTap, excludeSemantics: true,
    child: Tooltip(message: 'Premium access', child: GestureDetector(
      behavior: HitTestBehavior.opaque, onTap: widget.onTap,
      child: SizedBox(width: 30, height: widget.height, child: Center(
        child: RepaintBoundary(child: CustomPaint(
          size: Size(widget.height < 23 ? 23 : 27, widget.height < 23 ? 20 : 23),
          painter: _CrownPainter(shine: _shine, enabled: widget.onTap != null),
        )),
      )),
    )));
}
class _CrownPainter extends CustomPainter {
  _CrownPainter({this.shine, this.enabled = true}) : super(repaint: shine);
  final Animation<double>? shine;
  final bool enabled;
  @override void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 36, size.height / 32);
    final body = Path()..moveTo(4, 8)..lineTo(11, 13)..lineTo(18, 3)
      ..lineTo(25, 13)..lineTo(32, 8)..lineTo(28, 24)..lineTo(8, 24)..close();
    final band = RRect.fromRectAndRadius(const Rect.fromLTWH(8, 25, 20, 3), const Radius.circular(1.2));
    final clip = Path()..addPath(body, Offset.zero)..addRRect(band);
    final paint = Paint()..isAntiAlias = true;
    final shadow = Paint()..color = const Color(0x603d230b)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, .65);
    canvas.drawPath(body.shift(const Offset(0, 1)), shadow);
    canvas.drawRRect(band.shift(const Offset(0, 1)), shadow);
    paint.shader = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xfffff4bd), Color(0xffffd76a), Color(0xffe9a52e), Color(0xffa86312), Color(0xfff6c854)],
      stops: [0, .25, .53, .78, 1]).createShader(const Rect.fromLTWH(4, 3, 28, 25));
    canvas.drawPath(body, paint);
    paint.shader = null;
    paint.color = const Color(0x44fff4ca);
    canvas.drawPath(Path()..moveTo(18, 4)..lineTo(17, 23)..lineTo(8, 23)
      ..lineTo(4, 8)..lineTo(11, 13)..close(), paint);
    paint.color = const Color(0xff986018);
    paint.style = PaintingStyle.stroke; paint.strokeWidth = .85;
    paint.strokeJoin = StrokeJoin.round;
    canvas.drawPath(body, paint);
    paint.color = const Color(0xaafff0a5); paint.strokeWidth = .65;
    canvas.drawPath(Path()..moveTo(5, 10)..lineTo(9, 22)..lineTo(27, 22)..lineTo(31, 10), paint);
    paint.style = PaintingStyle.fill;
    paint.shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Color(0xffffe6a1), Color(0xffe6ac37), Color(0xff87500d)])
      .createShader(const Rect.fromLTWH(8, 25, 20, 3));
    canvas.drawRRect(band, paint); paint.shader = null;
    paint.color = const Color(0xff986018); paint.style = PaintingStyle.stroke; paint.strokeWidth = .6;
    canvas.drawRRect(band, paint);
    for (final point in const [Offset(4, 7), Offset(18, 3), Offset(32, 7)]) {
      paint.style = PaintingStyle.fill; paint.color = const Color(0xffffdd7c);
      canvas.drawCircle(point, point.dx == 18 ? 2.4 : 2, paint);
      paint.style = PaintingStyle.stroke; paint.color = const Color(0xffa66d14);
      canvas.drawCircle(point, point.dx == 18 ? 2.4 : 2, paint);
    }
    final t = shine?.value ?? 0;
    if (enabled && t > .12 && t < .40) {
      final x = -15 + ((t - .12) / .28) * 65;
      canvas.save(); canvas.clipPath(clip);
      paint.style = PaintingStyle.fill;
      paint.shader = LinearGradient(begin: Alignment.centerLeft, end: Alignment.centerRight,
        colors: const [Color(0x00ffffff), Color(0xd9fffde9), Color(0x00ffffff)])
        .createShader(Rect.fromLTWH(x, 0, 10, 32));
      canvas.drawRect(Rect.fromLTWH(x, 0, 10, 32), paint);
      paint.shader = null; canvas.restore();
    }
    canvas.restore();
  }
  @override bool shouldRepaint(covariant _CrownPainter oldDelegate) =>
    oldDelegate.shine != shine || oldDelegate.enabled != enabled;
}

class PremiumHubPage extends StatefulWidget {
  const PremiumHubPage({super.key, required this.subscription, required this.availability,
    required this.rewardActive, required this.rewardCount, required this.remaining,
    required this.restoring, required this.online, required this.canReward,
    required this.onUnlock, required this.onExtend, required this.onRestoreTime,
    required this.onTools, required this.onManage});
  final SubscriptionAccess subscription;
  final ValueListenable<int> availability;
  final bool Function() rewardActive, restoring, online, canReward;
  final int Function() rewardCount, remaining;
  final Future<bool?> Function(bool Function()) onUnlock;
  final Future<DateTime?> Function(bool Function()) onExtend;
  final Future<void> Function() onRestoreTime, onTools;
  final VoidCallback onManage;
  @override State<PremiumHubPage> createState() => _PremiumHubPageState();
}
class _PremiumHubPageState extends State<PremiumHubPage> {
  bool hindi = false, busy = false;
  Timer? _tick;
  String? _notice;
  String tr(String en, String hi) => hindi ? hi : en;
  @override void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) { if (mounted) setState(() {}); });
  }
  @override void dispose() { _tick?.cancel(); super.dispose(); }
  bool get _current => mounted && ModalRoute.of(context)?.isCurrent == true;
  bool get _billingBusy => widget.subscription.purchasing || widget.subscription.checkingOwnedVisibly;
  Future<void> _reward() async {
    if (busy || _billingBusy || !_current || !widget.canReward()) return;
    final extending = widget.rewardActive();
    if (extending && widget.rewardCount() >= PremiumReward.maxAds) return;
    setState(() { busy = true; _notice = null; });
    try {
      final success = extending
        ? await widget.onExtend(() => _current) != null
        : await widget.onUnlock(() => _current);
      if (mounted && success == false) _notice = 'retry';
    } catch (_) {
      if (mounted) _notice = 'retry';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }
  Future<void> _restoreTime() async {
    if (busy || _billingBusy) return;
    setState(() { busy = true; _notice = null; });
    try { await widget.onRestoreTime(); }
    catch (_) { if (mounted) _notice = 'retry'; }
    finally { if (mounted) setState(() => busy = false); }
  }
  TextStyle _style(Color color, double size, [FontWeight weight = FontWeight.w400]) =>
    TextStyle(fontFamily: 'Roboto', fontFamilyFallback: const ['Noto Sans Devanagari'],
      fontStyle: FontStyle.normal, color: color, fontSize: size, fontWeight: weight, height: 1.28);
  Widget _line(IconData icon, String text, Color color) => Padding(
    padding: const EdgeInsets.only(bottom: 5), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, color: color, size: 18), const SizedBox(width: 7),
      Expanded(child: Text(text, style: _style(const Color(0xfff5eee9), 13))),
    ]));
  Widget _language(bool value, String label) => Expanded(child: InkWell(
    onTap: () => setState(() => hindi = value),
    borderRadius: BorderRadius.circular(7), child: Container(
      alignment: Alignment.center, padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      decoration: BoxDecoration(color: hindi == value ? const Color(0xffe6ad83) : Colors.transparent,
        borderRadius: BorderRadius.circular(7)),
      child: Text(label, style: _style(hindi == value ? const Color(0xff28180f) : const Color(0xfff5eee9), 12, FontWeight.w600)),
    )));
  Widget _temporary(BuildContext context) {
    final p = OrchidPalette.of(context);
    final paid = widget.subscription.active || widget.subscription.review.active;
    final active = widget.rewardActive() && !paid;
    final count = widget.rewardCount(), mins = widget.remaining();
    final restoring = widget.restoring() && !paid && !active;
    final maxed = active && count >= PremiumReward.maxAds;
    final canWatch = !paid && !restoring && !maxed && widget.canReward() && !busy && !_billingBusy;
    const teal = Color(0xff8edbc5);
    return Container(padding: const EdgeInsets.all(11), decoration: p.panelDecoration(radius: 15),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Container(width: 40, height: 40, decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [Color(0xff11887b), Color(0xff075f56)]),
            borderRadius: BorderRadius.circular(12)), child: const Icon(Icons.timer_outlined, color: Colors.white, size: 27)),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Temporary Premium', 'टेम्पररी प्रीमियम'), style: _style(p.ink, 18, FontWeight.w700)),
            Text(tr('No subscription needed.', 'पैसे देने की जरूरत नहीं।'), style: _style(p.muted, 12)),
          ])),
        ]),
        const SizedBox(height: 8),
        if (active) ...[
          Container(padding: const EdgeInsets.all(8), decoration: BoxDecoration(
            color: const Color(0xff193632), borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xff386b61))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(count == 0 ? tr('Complimentary access', 'फ्री प्रीमियम') : tr('Premium active', 'प्रीमियम चालू है'), style: _style(teal, 12, FontWeight.w600))),
                Text('${mins ~/ 60}h ${(mins % 60).toString().padLeft(2, '0')}m', style: _style(teal, 19, FontWeight.w700)),
              ]),
              const SizedBox(height: 4),
              LinearProgressIndicator(value: (mins / (PremiumReward.maxHours * 60)).clamp(0.0, 1.0).toDouble(),
                color: teal, backgroundColor: const Color(0xff304f49)),
              const SizedBox(height: 4),
              Text(maxed ? tr('Maximum extensions reached for this access period.', 'इस बार समय बढ़ाने की लिमिट पूरी हो गई है।') :
                count == 0 ? tr('Watch an ad for a full 2-hour pass.', 'ऐड देखकर पूरे 2 घंटे पाएं।') :
                tr('${PremiumReward.maxAds - count} extensions left.', 'समय ${PremiumReward.maxAds - count} बार और बढ़ा सकते हैं।'),
                style: _style(teal, 12)),
            ])),
          const SizedBox(height: 8),
        ],
        if (!paid) ...[
          Text(tr('How it works', 'कैसे इस्तेमाल करें'), style: _style(p.ink, 13, FontWeight.w700)),
          const SizedBox(height: 5),
          _line(Icons.play_circle_outline, tr('Watch the full ad session to unlock 2 hours.', 'नीचे बटन दबाएं और पूरा ऐड देखें। 2 घंटे का प्रीमियम मिलेगा।'), teal),
          _line(Icons.tune_rounded, tr('Use Pitch, Speed, EQ and all Premium themes.', 'Pitch, Speed, EQ और सभी प्रीमियम थीम इस्तेमाल करें।'), teal),
          _line(Icons.timer_outlined, tr('Watch another ad to add 2 hours, up to 8 hours per access period.', 'फिर ऐड देखकर 2 घंटे और बढ़ाएं। एक बार में कुल 8 घंटे तक।'), teal),
        ],
        if (paid)
          Text(tr('You already have ad-free Premium. No ad is needed.', 'आपका बिना ऐड वाला प्रीमियम चालू है। ऐड देखने की जरूरत नहीं।'), style: _style(teal, 13))
        else if (restoring)
          FilledButton(onPressed: busy || _billingBusy ? null : _restoreTime,
            child: Text(tr('Restore saved Premium time', 'पहले का प्रीमियम समय वापस पाएं')))
        else if (!maxed) ...[
          if (!canWatch && !busy)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(widget.online()
              ? tr('Rewarded ads currently unavailable.', 'अभी ऐड उपलब्ध नहीं हैं।')
              : tr('Connect to the internet to watch an ad.', 'ऐड देखने के लिए इंटरनेट चालू करें।'), style: _style(p.muted, 12))),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xff08756a),
              foregroundColor: Colors.white, minimumSize: const Size(0, 48),
              disabledBackgroundColor: const Color(0xff284742), disabledForegroundColor: const Color(0xffa8c1bb)),
            onPressed: canWatch ? _reward : null,
            icon: busy ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2, color: teal))
              : const Icon(Icons.play_arrow_rounded, size: 21),
            label: Text(busy ? tr('Loading rewarded ad…', 'ऐड लोड हो रहा है…') : active && count > 0
              ? tr('Watch Ad & Extend 2h', 'ऐड देखें और 2 घंटे बढ़ाएं')
              : tr('Watch Ad & Unlock 2h', 'ऐड देखें और 2 घंटे पाएं'),
              textAlign: TextAlign.center, style: const TextStyle(fontFamily: 'Roboto', fontStyle: FontStyle.normal, fontWeight: FontWeight.w700))),
        ],
        if (active || paid) ...[
          const SizedBox(height: 8),
          OutlinedButton(onPressed: busy || _billingBusy ? null : () async { await widget.onTools(); },
            child: Text(tr('Open Premium Tools', 'प्रीमियम टूल्स खोलें'))),
        ],
        if (_notice != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(
          tr('Ad not completed or unavailable. Please try again. Existing access remains.', 'ऐड पूरा नहीं हुआ या उपलब्ध नहीं है। फिर कोशिश करें। पहले का एक्सेस बना रहेगा।'), style: _style(p.muted, 12))),
        if (!paid) ...[
          const SizedBox(height: 5),
          Text(tr('An ad session may include 2 videos. Banner ads remain.', 'एक ऐड सेशन में 2 वीडियो भी हो सकते हैं। बैनर ऐड दिखेंगे।'), style: _style(p.muted, 11)),
        ],
      ]));
  }
  @override Widget build(BuildContext context) {
    final p = OrchidPalette.of(context);
    final s = widget.subscription;
    return AnimatedBuilder(animation: Listenable.merge([s, widget.availability]), builder: (context, _) =>
      Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(8, 5, 10, 5), child: Row(children: [
          IconButton(tooltip: tr('Back', 'वापस'), onPressed: () => Navigator.pop(context), icon: const Icon(Icons.arrow_back)),
          CustomPaint(size: const Size(23, 21), painter: _CrownPainter()),
          const SizedBox(width: 7),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Premium Access', 'प्रीमियम'), style: _style(p.ink, 18, FontWeight.w700)),
            Text('Soundboard X', style: _style(p.muted, 11)),
          ])),
          Container(width: 111, padding: const EdgeInsets.all(2), decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9), border: Border.all(color: p.line)),
            child: Row(children: [_language(false, 'English'), _language(true, 'हिंदी')])),
        ])),
        // Natural-height content fits ordinary phones without scrolling. Keep
        // overflow access on unusually short windows or larger accessibility text.
        Expanded(child: SingleChildScrollView(physics: const ClampingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _temporary(context),
          const SizedBox(height: 8),
          if (s.active || s.review.active)
            Container(padding: const EdgeInsets.all(14), decoration: p.panelDecoration(radius: 15),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(tr('Premium Subscription', 'प्रीमियम सब्सक्रिप्शन'), style: _style(p.ink, 18, FontWeight.w700)),
                const SizedBox(height: 8),
                Text(s.active ? tr('Premium subscription active · No ads', 'प्रीमियम सब्सक्रिप्शन चालू है · कोई ऐड नहीं') :
                  tr('Complimentary Premium active · No ads', 'फ्री प्रीमियम चालू है · कोई ऐड नहीं'), style: _style(p.muted, 13)),
                if (s.active) TextButton(onPressed: busy ? null : widget.onManage,
                  child: Text(tr('Manage in Google Play', 'Google Play में मैनेज करें'))),
              ]))
          else SettingsSubscriptionPlans(subscription: s, onManage: widget.onManage,
            hindi: hindi, hub: true, interactionBlocked: busy),
        ]))),
      ]));
  }
}
