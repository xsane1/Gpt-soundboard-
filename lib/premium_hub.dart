import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'orchid_ui.dart';
import 'premium_tools.dart';
import 'subscription_access.dart';

// Header-only control. No pad or transport layout is owned by this widget.
class PremiumCrownKey extends StatelessWidget {
  const PremiumCrownKey({super.key, required this.skin, required this.height,
    this.dark = false, this.onTap});
  final int skin;
  final double height;
  final bool dark;
  final VoidCallback? onTap;
  @override Widget build(BuildContext context) {
    final colors = switch (skin) {
      1 => const [Color(0xff343637), Color(0xff161719)],
      2 => const [Color(0xffb2b7ba), Color(0xff62676c)],
      3 => const [Color(0xff343e47), Color(0xff151c23)],
      4 => const [Color(0xff414744), Color(0xff2b302e)],
      _ => dark ? const [Color(0xff494653), Color(0xff252330)]
          : const [Color(0xfff7f8fc), Color(0xffcdd3e0)],
    };
    final rim = skin == 0 ? (dark ? const Color(0xff817291) : Colors.white)
      : skin == 2 ? const Color(0xffc5c9cb) : const Color(0xff54595d);
    final gold = skin == 2 || (skin == 0 && !dark)
      ? const Color(0xff805619) : const Color(0xffe8c77d);
    return Semantics(button: true, enabled: onTap != null, label: 'Premium access',
      child: Tooltip(message: 'Premium access', child: Material(color: Colors.transparent,
        child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(5),
          child: Container(width: 36, height: height, alignment: Alignment.center,
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: colors),
              borderRadius: BorderRadius.circular(skin == 0 ? 7 : 5),
              border: Border.all(color: rim), boxShadow: const [
                BoxShadow(color: Color(0x44000000), offset: Offset(0, 1), blurRadius: 1),
              ]),
            child: CustomPaint(size: Size(height < 23 ? 16 : 19, height < 23 ? 15 : 17),
              painter: _CrownPainter(onTap == null ? gold.withAlpha(115) : gold)),
          )))));
  }
}
class _CrownPainter extends CustomPainter {
  const _CrownPainter(this.color);
  final Color color;
  @override void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()..color = color..style = PaintingStyle.fill;
    final path = Path()..moveTo(2, 6)..lineTo(7, 10)..lineTo(12, 3)
      ..lineTo(17, 10)..lineTo(22, 6)..lineTo(19, 18)..lineTo(5, 18)..close();
    canvas.drawPath(path, paint);
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(5, 20, 14, 2), const Radius.circular(1)), paint);
    canvas.restore();
  }
  @override bool shouldRepaint(covariant _CrownPainter oldDelegate) => oldDelegate.color != color;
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
      fontStyle: FontStyle.normal, color: color, fontSize: size, fontWeight: weight, height: 1.4);
  Widget _line(IconData icon, String text, Color color) => Padding(
    padding: const EdgeInsets.only(bottom: 8), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, color: color, size: 19), const SizedBox(width: 9),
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
    return Container(padding: const EdgeInsets.all(14), decoration: p.panelDecoration(radius: 15),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Container(width: 46, height: 46, decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [Color(0xff11887b), Color(0xff075f56)]),
            borderRadius: BorderRadius.circular(12)), child: const Icon(Icons.timer_outlined, color: Colors.white, size: 27)),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Temporary Premium', 'टेम्पररी प्रीमियम'), style: _style(p.ink, 18, FontWeight.w700)),
            Text(tr('Enjoy Premium without a subscription.', 'बिना पैसे दिए प्रीमियम इस्तेमाल करें।'), style: _style(p.muted, 12)),
          ])),
        ]),
        const SizedBox(height: 12),
        if (active) ...[
          Container(padding: const EdgeInsets.all(11), decoration: BoxDecoration(
            color: const Color(0xff193632), borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xff386b61))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(count == 0 ? tr('Complimentary Premium Active', 'फ्री प्रीमियम चालू है') : tr('Premium Active', 'प्रीमियम चालू है'), style: _style(teal, 13, FontWeight.w600)),
              Text('${mins ~/ 60}h ${(mins % 60).toString().padLeft(2, '0')}m', style: _style(teal, 25, FontWeight.w700)),
              Text(tr('Time remaining', 'समय बाकी है'), style: _style(p.muted, 12)),
              const SizedBox(height: 7),
              LinearProgressIndicator(value: (mins / (PremiumReward.maxHours * 60)).clamp(0.0, 1.0).toDouble(),
                color: teal, backgroundColor: const Color(0xff304f49)),
              const SizedBox(height: 7),
              Text(maxed ? tr('Maximum extensions reached for this access period.', 'इस बार समय बढ़ाने की लिमिट पूरी हो गई है।') :
                count == 0 ? tr('Watch an ad for a full 2-hour pass.', 'ऐड देखकर पूरे 2 घंटे पाएं।') :
                tr('${PremiumReward.maxAds - count} extensions left.', 'समय ${PremiumReward.maxAds - count} बार और बढ़ा सकते हैं।'),
                style: _style(teal, 12)),
            ])),
          const SizedBox(height: 13),
        ],
        _line(Icons.play_circle_outline, tr('Get 2 hours of Premium per ad session.', 'एक ऐड सेशन देखकर 2 घंटे का प्रीमियम पाएं।'), teal),
        _line(Icons.timer_outlined, tr('Extend your access up to 8 hours.', 'और ऐड देखकर समय 8 घंटे तक बढ़ा सकते हैं।'), teal),
        _line(Icons.tune_rounded, tr('Unlock Pitch, Speed & EQ.', 'Pitch, Speed और EQ इस्तेमाल करें।'), teal),
        _line(Icons.palette_outlined, tr('Access all Premium themes.', 'सभी प्रीमियम थीम इस्तेमाल करें।'), teal),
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
        const SizedBox(height: 9),
        Text(tr('An ad session may include two videos. Banner ads will remain.', 'एक ऐड सेशन में 2 वीडियो भी हो सकते हैं। बैनर ऐड पहले की तरह दिखेंगे।'),
          style: _style(p.muted, 11)),
      ]));
  }
  @override Widget build(BuildContext context) {
    final p = OrchidPalette.of(context);
    final s = widget.subscription;
    return AnimatedBuilder(animation: Listenable.merge([s, widget.availability]), builder: (context, _) =>
      Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(8, 12, 10, 10), child: Row(children: [
          IconButton(tooltip: tr('Back', 'वापस'), onPressed: () => Navigator.pop(context), icon: const Icon(Icons.arrow_back)),
          CustomPaint(size: const Size(23, 21), painter: _CrownPainter(p.primary)),
          const SizedBox(width: 7),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Premium Access', 'प्रीमियम'), style: _style(p.ink, 18, FontWeight.w700)),
            Text('Soundboard X', style: _style(p.muted, 11)),
          ])),
          Container(width: 111, padding: const EdgeInsets.all(2), decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9), border: Border.all(color: p.line)),
            child: Row(children: [_language(false, 'English'), _language(true, 'हिंदी')])),
        ])),
        Expanded(child: ListView(padding: const EdgeInsets.fromLTRB(13, 4, 13, 20), children: [
          _temporary(context),
          const SizedBox(height: 15),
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
        ])),
      ]));
  }
}
