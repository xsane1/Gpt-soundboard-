import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:just_audio/just_audio.dart';

// Premium expiry is expressed in Android elapsed-realtime milliseconds,
 // never in the adjustable wall-clock epoch. Same-boot force-close/reopen
 // preserves expiry; a reboot or untrusted boot identifier invalidates it.
class PremiumClock {
  static const _channel = MethodChannel('audioxpert/soundboard_support');
  static final _watch = Stopwatch();
  static int _anchor = 0;
  static int boot = -1;
  static bool available = false;
  static Future<bool>? _pending;
  static int get nowMs => _anchor + _watch.elapsedMilliseconds;
  static DateTime now() => DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true);
  static Future<bool> sync() async {
    final pending = _pending;
    if (pending != null) return pending;
    final task = _read();
    _pending = task;
    try { return await task; }
    finally { if (identical(_pending, task)) _pending = null; }
  }
  static Future<bool> _read() async {
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>('getPremiumClock')
          .timeout(const Duration(seconds: 2));
      final elapsed = value?['elapsed'];
      final id = value?['boot'];
      if (elapsed is! int || elapsed < 0 || id is! int || id < 0) {
        available = false;
        return false;
      }
      _anchor = boot == id ? math.max(nowMs, elapsed) : elapsed;
      boot = id;
      _watch..reset()..start();
      available = true;
      return true;
    } catch (_) { available = false; return false; }
  }
}

class PremiumSecurity {
  static const _channel = MethodChannel('audioxpert/soundboard_support');

  static Future<bool> ready() async {
    try {
      return await _channel.invokeMethod<bool>('premiumSecurityReady')
          .timeout(const Duration(seconds: 8)) == true;
    } catch (_) { return false; }
  }

  static Future<Map<String, dynamic>?> read() async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>('readPremiumAccess')
          .timeout(const Duration(seconds: 8));
    } catch (_) { return null; }
  }

  static Future<bool> save(int until, bool extended, int boot) async {
    try {
      return await _channel.invokeMethod<bool>('savePremiumAccess', {
        'until': until, 'extended': extended, 'boot': boot,
      }).timeout(const Duration(seconds: 8)) == true;
    } catch (_) { return false; }
  }
}

class PadEffects {
  const PadEffects({this.pitch = 0, this.speed = 1, this.bass = 0, this.mid = 0, this.treble = 0});
  final double pitch, speed, bass, mid, treble;
  bool get hasEq => bass != 0 || mid != 0 || treble != 0;
  bool get isDefault => !hasEq && pitch == 0 && speed == 1;
  static double number(dynamic n, double fallback, double low, double high) =>
    n is num && n.isFinite ? n.toDouble().clamp(low, high).toDouble() : fallback;
  factory PadEffects.fromJson(dynamic data) {
    if (data is! Map) return const PadEffects();
    return PadEffects(pitch: number(data['pitch'], 0, -12, 12),
      speed: number(data['speed'], 1, .5, 2), bass: number(data['bass'], 0, -6, 6),
      mid: number(data['mid'], 0, -6, 6), treble: number(data['treble'], 0, -6, 6));
  }
  Map<String, dynamic> toJson() => {'pitch': pitch, 'speed': speed, 'bass': bass, 'mid': mid, 'treble': treble};
}

class PremiumAudio {
  static const channel = MethodChannel('audioxpert/soundboard_support');
  final sessions = <AudioPlayer, int>{};
  final scales = <AudioPlayer, double>{};
  final _eqValues = <AudioPlayer, (double, double, double)>{};
  double scaleFor(AudioPlayer player) => scales[player] ?? 1;
  Future<void> release(AudioPlayer player) async {
    final id = sessions.remove(player);
    scales.remove(player);
    _eqValues.remove(player);
    if (id != null) {
      try { await channel.invokeMethod<void>('releasePremiumEq', {'session': id}).timeout(const Duration(seconds: 2)); } catch (_) {}
    }
  }
  Future<void> releaseAll() async {
    for (final player in sessions.keys.toList()) { await release(player); }
  }
  Future<({bool ok, double volumeScale})> apply(AudioPlayer player, PadEffects effects, {bool live = false}) async {
    var ok = true;
    final session = player.androidAudioSessionId;
    if (!live || (sessions.containsKey(player) && sessions[player] != session)) await release(player);
    try {
      if (player.speed != effects.speed) await player.setSpeed(effects.speed).timeout(const Duration(seconds: 3));
      final factor = math.pow(2, effects.pitch / 12).toDouble();
      if (player.pitch != factor) await player.setPitch(factor).timeout(const Duration(seconds: 3));
    } catch (_) {
      ok = false;
      if (!live) { try { await player.setSpeed(1); await player.setPitch(1); } catch (_) {} }
    }
    if ((effects.hasEq || (live && sessions.containsKey(player))) && Platform.isAndroid) {
      final id = player.androidAudioSessionId;
      if (id == null || id <= 0) { ok = false; }
      else {
        try {
          final values = (effects.bass, effects.mid, effects.treble);
          final result = live && sessions[player] == id && _eqValues[player] == values
            ? scaleFor(player) : await channel.invokeMethod<double>('setPremiumEq', {
              'session': id, 'bass': effects.bass, 'mid': effects.mid, 'treble': effects.treble,
            }).timeout(const Duration(seconds: 3));
          if (result != null && result.isFinite && result > 0 && result <= 1) {
            sessions[player] = id;
            _eqValues[player] = values;
            // Native DSP returns unity; the legacy compatibility path can
            // request conservative headroom when no limiter is available.
            scales[player] = result;
          } else { ok = false; await release(player); }
        } catch (_) { ok = false; await release(player); }
      }
    }
    return (ok: ok, volumeScale: scaleFor(player));
  }
}

class PremiumReward {
  static const id = String.fromEnvironment('ADMOB_REWARDED_ID');
  static bool get available => Platform.isAndroid && id.isNotEmpty;
  static RewardedAd? _cached;
  static DateTime? _cachedAt;
  static Future<void>? _loading;
  static int _generation = 0;
  static bool _showing = false;
  static DateTime? _lastFailure;
  static bool _foreground() => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  static void clear() {
    _generation++;
    final ad = _cached;
    _cached = null;
    _cachedAt = null;
    if (ad != null) unawaited(ad.dispose());
  }

  static bool get _fresh => _cached != null && _cachedAt != null &&
      DateTime.now().difference(_cachedAt!) < const Duration(minutes: 45);

  static Future<void> preload(bool Function() allowed, {bool explicit = false}) async {
    if (!available || !allowed() || !_foreground() || _showing || _fresh) return;
    final pending = _loading;
    if (pending != null) { await pending; return; }
    if (!explicit && _lastFailure != null &&
        DateTime.now().difference(_lastFailure!) < const Duration(seconds: 30)) return;
    if (_cached != null) clear();
    final generation = _generation;
    final task = _load(allowed, generation);
    _loading = task;
    try { await task; }
    finally { if (identical(_loading, task)) _loading = null; }
  }

  static Future<void> _load(bool Function() allowed, int generation) async {
    bool valid() => generation == _generation && allowed() && _foreground();
    try {
      if (!await ConsentInformation.instance.canRequestAds() || !valid()) return;
      await MobileAds.instance.initialize().timeout(const Duration(seconds: 15));
      if (!valid()) return;
      final loaded = Completer<RewardedAd?>();
      await RewardedAd.load(adUnitId: id, request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (value) {
            if (loaded.isCompleted) { unawaited(value.dispose()); }
            else { loaded.complete(value); }
          },
          onAdFailedToLoad: (_) { if (!loaded.isCompleted) loaded.complete(null); },
        ));
      final ad = await loaded.future.timeout(const Duration(seconds: 20), onTimeout: () {
        if (!loaded.isCompleted) loaded.complete(null);
        return null;
      });
      if (ad == null) { _lastFailure = DateTime.now(); return; }
      if (!valid() || !await ConsentInformation.instance.canRequestAds() || !valid()) {
        await ad.dispose(); return;
      }
      _cached = ad;
      _cachedAt = DateTime.now();
      _lastFailure = null;
    } catch (_) { _lastFailure = DateTime.now(); }
  }

  static Future<bool> watch(bool Function() canShow, {String? customData}) async {
    if (!available || !canShow() || _showing || !_foreground()) return false;
    RewardedAd? ad;
    try {
      if (!await ConsentInformation.instance.canRequestAds()) return false;
      await preload(canShow, explicit: true);
      if (!_fresh || _showing || !canShow() || !_foreground()) return false;
      if (!await ConsentInformation.instance.canRequestAds() || !canShow() || !_fresh || _showing || !_foreground()) return false;
      ad = _cached;
      _cached = null;
      _cachedAt = null;
      if (ad == null) return false;
      _showing = true;
      final dismissed = Completer<bool>();
      var earned = false;
      ad.fullScreenContentCallback = FullScreenContentCallback<RewardedAd>(
        onAdDismissedFullScreenContent: (_) { if (!dismissed.isCompleted) dismissed.complete(earned); },
        onAdFailedToShowFullScreenContent: (_, error) { if (!dismissed.isCompleted) dismissed.complete(false); },
      );
      if (customData != null) {
        await ad.setServerSideOptions(ServerSideVerificationOptions(customData: customData));
        if (!canShow() || !_foreground()) return false;
      }
      await ad.show(onUserEarnedReward: (_, reward) { earned = true; });
      return await dismissed.future;
    } catch (_) { return false; }
    finally {
      if (ad != null) {
        _showing = false;
        await ad.dispose();
      }
    }
  }
}

// This path stays disabled in all existing builds until a Play-distributed test.
class PremiumServer {
  static const enabled = bool.fromEnvironment('PREMIUM_SERVER_ENABLED');
  static const internalTest = bool.fromEnvironment('PREMIUM_INTEGRITY_TEST');
  static const _channel = MethodChannel('audioxpert/soundboard_support');
  static const _host = 'dawn-bird-cc6b.aslammohammad565.workers.dev';
  static bool _busy = false;

  static Future<Map<String, dynamic>?> _post(String path, Map<String, dynamic> data) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.postUrl(Uri.https(_host, path)).timeout(const Duration(seconds: 10));
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(data));
      final response = await request.close().timeout(const Duration(seconds: 25));
      if (response.statusCode != 200) return null;
      final result = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
      if (result.length > 4096) return null;
      final decoded = jsonDecode(result);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) { return null; }
    finally { client.close(force: true); }
  }

  static ({int until, bool extended})? _grant(Map<String, dynamic>? value, int start, int boot) {
    final remaining = value?['remainingMs'];
    final extended = value?['extended'];
    if (remaining is! int || remaining <= 0 || remaining > const Duration(hours: 48).inMilliseconds ||
        extended is! bool || !PremiumClock.available || PremiumClock.boot != boot ||
        start + remaining <= PremiumClock.nowMs) return null;
    return (until: start + remaining, extended: extended);
  }

  static Future<String> runIntegrityTest() async {
    if (!internalTest || _busy) return 'Test unavailable.';
    _busy = true;
    try {
      final proof = await _channel.invokeMapMethod<String, dynamic>('requestPremiumIntegrity', {'action': 'unlock'})
          .timeout(const Duration(seconds: 65));
      if (proof == null) return 'Google token unavailable. Check Play Store installation and internet.';
      final result = await _post('/v1/internal-integrity-test', proof);
      if (result?['passed'] == true && result?['premiumGrants'] == false) return 'PASS: Original Play app verified. No premium granted.';
      if (result?['passed'] == false) return 'FAIL: Google integrity verdict did not meet requirements.';
      return 'Test unavailable. Check backend or internet.';
    } catch (_) { return 'Integrity test unavailable.'; }
    finally { _busy = false; }
  }

  static Future<({int until, bool extended})?> recover() async {
    if (!enabled || !PremiumClock.available) return null;
    try {
      final secret = await _channel.invokeMethod<String>('premiumServerInstallation')
          .timeout(const Duration(seconds: 5));
      if (secret == null) return null;
      final start = PremiumClock.nowMs, boot = PremiumClock.boot;
      return _grant(await _post('/v1/access', {'installationSecret': secret}), start, boot);
    } catch (_) { return null; }
  }

  static Future<({int until, bool extended})?> watch(String action, bool Function() allowed) async {
    if (!enabled || _busy || !allowed()) return null;
    _busy = true;
    try {
      final proof = await _channel.invokeMapMethod<String, dynamic>('requestPremiumIntegrity', {'action': action})
          .timeout(const Duration(seconds: 65));
      if (proof == null || !allowed()) return null;
      final session = proof['sessionId'], secret = proof['installationSecret'];
      if (session is! String || secret is! String || proof['integrityToken'] is! String) return null;
      final created = await _post('/v1/session', {...proof, 'action': action});
      if (created?['sessionId'] != session || !allowed()) return null;
      final earned = await PremiumReward.watch(allowed, customData: session);
      // The SDK callback is only a cue to poll; it never grants premium.
      for (final delay in (earned ? [0, 1, 2, 4, 8] : [0])) {
        if (delay != 0) await Future<void>.delayed(Duration(seconds: delay));
        if (!allowed()) return null;
        final start = PremiumClock.nowMs, boot = PremiumClock.boot;
        final status = await _post('/v1/status', {'installationSecret': secret, 'sessionId': session});
        if (status?['state'] == 'granted') return _grant(status, start, boot);
        if (status?['state'] == 'expired') break;
      }
      return null;
    } catch (_) { return null; }
    finally { _busy = false; }
  }
}

class PremiumAppearance {
  const PremiumAppearance(this.skin);
  final int skin;
  static const int metalSkin = 2;
  static const int flightSkin = 1;
  static int readSkin(dynamic value) => value is int ? value.clamp(0, 4).toInt() : 0;
  static const names = ['Standard', 'Flight Case Pro', 'Analog Pro', 'Studio Console', 'Carbon Black'];
  static const exclusiveSkins = [1, 2, 3, 4];
  static List<Color> chassis(int skin, bool dark) => switch (skin) {
    1 => const [Color(0xffaa1922), Color(0xffd62d36), Color(0xff8e1218)],
    2 => const [Color(0xffa2a6a9), Color(0xff62676c), Color(0xff42474b), Color(0xff565b60), Color(0xff888d91)],
    3 => dark ? const [Color(0xff263e41), Color(0xff16282d), Color(0xff344a4b)] : const [Color(0xffdcebe9), Color(0xffaabfc2), Color(0xffe7eeee)],
    _ => dark ? const [Color(0xff292929), Color(0xff101010), Color(0xff242424)] : const [Color(0xffb4b8be), Color(0xff818892), Color(0xffc6c9cf)],
  };
  static Color padLight(int skin, Color original) => skin == 2 ? Color.lerp(original, Colors.white, .15)! : original;
  static Color padTint(int skin, Color original, bool dark) => switch (skin) {
    1 => original,
    2 => Color.lerp(original, const Color(0xffaab5c6), .65)!,
    3 => Color.lerp(original, const Color(0xff7ab4ae), .5)!,
    4 => Color.lerp(original, dark ? const Color(0xff363636) : const Color(0xffa5a5a5), .7)!,
    _ => original,
  };
}

String premiumRemaining(DateTime expires) {
  final seconds = expires.difference(PremiumClock.now()).inSeconds;
  if (seconds <= 0) return 'Expired';
  final minutes = (seconds + 59) ~/ 60;
  return '${minutes ~/ 60}h ${(minutes % 60).toString().padLeft(2, '0')}m remaining';
}

class PremiumAccessStatus extends StatefulWidget {
  const PremiumAccessStatus({super.key, required this.expires, required this.metal});
  final DateTime expires;
  final bool metal;
  @override State<PremiumAccessStatus> createState() => _PremiumAccessStatusState();
}
class _PremiumAccessStatusState extends State<PremiumAccessStatus> {
  Timer? timer;
  @override void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) setState(() {});
    });
  }
  @override void dispose() { timer?.cancel(); super.dispose(); }
  @override Widget build(BuildContext context) {
    final active = widget.expires.isAfter(PremiumClock.now());
    return SizedBox(height: 22, child: Center(child: active ? Text(
      'Premium Access · ${premiumRemaining(widget.expires)}',
      maxLines: 1, overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600,
        color: widget.metal || Theme.of(context).brightness == Brightness.dark
          ? const Color(0xffe2e9ef) : const Color(0xff38475f)),
    ) : const SizedBox.shrink()));
  }
}

class _PremiumContourPainter extends CustomPainter {
  const _PremiumContourPainter();
  @override void paint(Canvas canvas, Size size) {
    final p = Paint()..color = const Color(0x45eee5ff)
      ..style = PaintingStyle.stroke..strokeWidth = .75;
    for (var i = 0; i < 13; i++) {
      final x = i * 9.0;
      final path = Path()..moveTo(size.width * .67 + x, -20)
        ..cubicTo(size.width * .12 + x, size.height * .22,
          size.width * .79 + x, size.height * .55,
          x - 30, size.height + 24);
      canvas.drawPath(path, p);
    }
  }
  @override bool shouldRepaint(covariant _PremiumContourPainter oldDelegate) => false;
}

class _PremiumThemeThumbnail extends StatelessWidget {
  const _PremiumThemeThumbnail({required this.skin, required this.dark});
  final int skin;
  final bool dark;
  @override Widget build(BuildContext context) {
    final metal = skin == PremiumAppearance.metalSkin;
    final flight = skin == PremiumAppearance.flightSkin;
    final chassis = PremiumAppearance.chassis(skin, dark);
    final pad = flight ? const Color(0xff2e415a) : metal ? const Color(0xff333639)
      : PremiumAppearance.padTint(skin, dark ? const Color(0xff34323c) : const Color(0xffc4b5dc), dark);
    final ink = metal || flight || dark ? const Color(0xffedf0f4) : const Color(0xff333545);
    final lcd = flight ? const Color(0xff291313) : metal ? const Color(0xff244831)
      : dark ? const Color(0xff232a34) : const Color(0xff55516a);
    return Container(width: 83, height: 51, padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: chassis),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: metal ? const Color(0xffb6babe) : const Color(0x807c8aa3))),
      child: Column(children: [
        Row(children: [
          Expanded(child: Text('/// SOUNDBOARD X', maxLines: 1,
            style: TextStyle(fontSize: 5, height: 1, color: ink, fontWeight: FontWeight.w700))),
          for (var i = 0; i < 3; i++)
            Container(width: 8, height: 5, margin: const EdgeInsets.only(left: 2),
              decoration: BoxDecoration(color: flight ? const Color(0xff292b2c) : pad, borderRadius: BorderRadius.circular(1),
                border: Border.all(color: const Color(0xff525966), width: .5))),
        ]),
        const SizedBox(height: 2),
        Container(height: 8, alignment: Alignment.center,
          decoration: BoxDecoration(color: lcd, borderRadius: BorderRadius.circular(1)),
          child: Text('DEFAULT SOUNDS', maxLines: 1, style: TextStyle(fontSize: 5,
            height: 1, fontFamily: 'Roboto', color: metal ? const Color(0xffc8ffb0) : Colors.white))),
        const SizedBox(height: 3),
        Expanded(child: Column(children: [
          for (var row = 0; row < 2; row++) ...[
            Expanded(child: Row(children: [
              for (var col = 0; col < 3; col++) ...[
                Expanded(child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                      colors: [Color.lerp(pad, Colors.white, .12)!, pad]),
                    borderRadius: BorderRadius.circular(2),
                    border: Border.all(color: flight ? const Color(0xffe34147) : const Color(0x99636a75), width: .5)),
                  child: row == 0 && col == 0 ? Align(alignment: Alignment.bottomCenter,
                    child: Container(width: 10, height: 1, margin: const EdgeInsets.only(bottom: 1),
                      color: flight ? const Color(0xffff4937) : const Color(0xff89f4af))) : null)),
                if (col != 2) const SizedBox(width: 2),
              ],
            ])),
            if (row == 0) const SizedBox(height: 2),
          ],
        ])),
      ]));
  }
}

class PremiumAppearanceDialog extends StatefulWidget {
  const PremiumAppearanceDialog({super.key, required this.initial, required this.expires,
    required this.extensionHours, required this.extended, required this.onExtend,
    required this.initialHours});
  final PremiumAppearance initial;
  final DateTime expires;
  final int initialHours, extensionHours;
  final bool extended;
  final Future<DateTime?> Function(int hours) onExtend;
  @override State<PremiumAppearanceDialog> createState() => _PremiumAppearanceDialogState();
}
class _PremiumAppearanceDialogState extends State<PremiumAppearanceDialog> {
  late int skin = widget.initial.skin;
  late DateTime expires = widget.expires;
  late bool extended = widget.extended;
  bool loading = false;
  Timer? timer;
  static const _ink = Color(0xfff4f6ff);
  static const _muted = Color(0xffa5b1c7);
  static const _cyan = Color(0xff6de9f3);
  static const _descriptions = [
    '', 'Vibrant RGB lighting', 'Realistic satin metal',
    'Classic professional hardware', 'Stealth charcoal finish',
  ];
  @override void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted && !loading) setState(() {});
    });
  }
  @override void dispose() { timer?.cancel(); super.dispose(); }

  Future<void> extend() async {
    if (loading || extended || !expires.isAfter(PremiumClock.now())) return;
    setState(() => loading = true);
    try {
      final until = await widget.onExtend(widget.extensionHours);
      if (mounted && until != null) setState(() { expires = until; extended = true; });
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Widget themeTile(int value, bool active, bool dark) {
    final selected = skin == value;
    return Padding(padding: const EdgeInsets.only(bottom: 6),
      child: Semantics(selected: selected, button: true,
        child: Material(
          color: selected ? const Color(0xff1b3046) : const Color(0xff1a202d),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11),
            side: BorderSide(color: selected ? const Color(0xff83ccf8) : const Color(0xff30394a))),
          clipBehavior: Clip.antiAlias,
          child: InkWell(onTap: loading || !active ? null : () => setState(() => skin = value),
            child: Padding(padding: const EdgeInsets.all(8), child: Row(children: [
              _PremiumThemeThumbnail(skin: value, dark: dark),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(PremiumAppearance.names[value], style: const TextStyle(color: _ink,
                  fontSize: 13, fontWeight: FontWeight.w700, fontStyle: FontStyle.normal)),
                const SizedBox(height: 3),
                Text(_descriptions[value], style: const TextStyle(color: _muted, fontSize: 11)),
              ])),
              const SizedBox(width: 6),
              Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 20, color: selected ? const Color(0xff8bd6ff) : const Color(0xff646f84)),
            ]))),
        )));
  }

  @override Widget build(BuildContext context) {
    final active = expires.isAfter(PremiumClock.now());
    final dark = Theme.of(context).brightness == Brightness.dark;
    final remaining = expires.difference(PremiumClock.now());
    final fraction = (remaining.inSeconds / ((widget.initialHours + widget.extensionHours) * 3600))
      .clamp(0.0, 1.0).toDouble();
    final remainingLabel = active ? premiumRemaining(expires).replaceFirst(' remaining', '') : 'Expired';
    final base = ThemeData.dark(useMaterial3: true);
    return PopScope(canPop: !loading, child: Theme(
      data: base.copyWith(textTheme: base.textTheme.apply(fontFamily: 'Roboto'),
        colorScheme: base.colorScheme.copyWith(primary: _cyan, surface: const Color(0xff111620))),
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        backgroundColor: const Color(0xff111620),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(23),
          side: const BorderSide(color: Color(0xff353d51))),
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(padding: const EdgeInsets.all(15),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('SOUNDBOARD X', style: TextStyle(color: _muted, fontSize: 10,
                    letterSpacing: 1.4, fontWeight: FontWeight.w700)),
                  SizedBox(height: 4),
                  Text('Premium Tools', style: TextStyle(color: _ink, fontSize: 23,
                    fontWeight: FontWeight.w800, fontStyle: FontStyle.normal)),
                ])),
                IconButton(tooltip: 'Close', onPressed: loading ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.close, color: _muted)),
              ]),
              const SizedBox(height: 10),
              Flexible(child: SingleChildScrollView(child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (active) Container(
                  margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(colors: [Color(0xff20283a), Color(0xff24213e)]),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xff43435e))),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('EXTEND ACCESS', style: TextStyle(color: Color(0xffb2a4f2),
                          fontSize: 10, letterSpacing: 1, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 4),
                        Text(extended ? 'Extension added' : '+${widget.extensionHours} Hours',
                          style: const TextStyle(color: _ink, fontSize: 22, fontWeight: FontWeight.w800)),
                      ])),
                      Icon(extended ? Icons.check_circle_outline : Icons.schedule,
                        size: 28, color: const Color(0xffb6b5ed)),
                    ]),
                    const SizedBox(height: 7),
                    Text(extended ? 'Enjoy your remaining premium access.'
                      : 'Watch one optional rewarded ad to add ${widget.extensionHours} hours to your remaining access. Banner ads remain.',
                      style: const TextStyle(color: Color(0xffc3c9dc), fontSize: 12, height: 1.4)),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: const Color(0xff6153a8),
                        foregroundColor: Colors.white, minimumSize: const Size(0, 44),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9))),
                      onPressed: loading || extended ? null : extend,
                      icon: loading ? const SizedBox(width: 16, height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2)) :
                        Icon(extended ? Icons.check : Icons.play_circle_outline, size: 18),
                      label: Text(loading ? 'Loading ad…' : extended ? 'Extension redeemed' :
                        'Watch Ad · +${widget.extensionHours} Hours')),
                  ]),
                ),
                ClipRRect(borderRadius: BorderRadius.circular(14), child: DecoratedBox(
                  decoration: const BoxDecoration(gradient: LinearGradient(
                    begin: Alignment.topLeft, end: Alignment.bottomRight,
                    colors: [Color(0xff075bb5), Color(0xff4936bc), Color(0xff8639b5)])),
                  child: Stack(children: [
                    const Positioned.fill(child: CustomPaint(painter: _PremiumContourPainter())),
                    Padding(padding: const EdgeInsets.all(16), child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(active ? '● PREMIUM ACTIVE' : 'PREMIUM EXPIRED',
                          style: const TextStyle(color: Color(0xffaaf7e6), fontSize: 10,
                            letterSpacing: 1.3, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 6),
                        Text(remainingLabel, style: const TextStyle(color: Colors.white,
                          fontSize: 30, fontWeight: FontWeight.w800, height: 1.15)),
                        const Text('Premium access remaining', style: TextStyle(color: Color(0xffe2e7fa), fontSize: 11)),
                        const SizedBox(height: 12),
                        ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(
                          value: fraction, minHeight: 4, color: const Color(0xff98f2ed),
                          backgroundColor: const Color(0x35ffffff))),
                        const SizedBox(height: 9),
                        Wrap(spacing: 12, runSpacing: 4, children: [
                          for (final name in const ['Pitch', 'Speed', 'EQ', 'Themes'])
                            Text('✓ $name', style: const TextStyle(color: Color(0xffe8ecff), fontSize: 11)),
                        ]),
                      ])),
                  ]),
                )),
                const SizedBox(height: 15),
                const Row(children: [
                  Expanded(child: Text('Choose your theme', style: TextStyle(color: _ink,
                    fontSize: 14, fontWeight: FontWeight.w700))),
                  Text('4 styles', style: TextStyle(color: _muted, fontSize: 11)),
                ]),
                const SizedBox(height: 9),
                for (final value in PremiumAppearance.exclusiveSkins) themeTile(value, active, dark),
                const Padding(padding: EdgeInsets.symmetric(vertical: 5),
                  child: Text('All 50 pads, sounds and banks stay unchanged.',
                    style: TextStyle(color: _muted, fontSize: 11))),

              ]))),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: loading ? null : () => Navigator.pop(context),
                  style: OutlinedButton.styleFrom(foregroundColor: _muted, minimumSize: const Size(0, 46),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                  child: const Text('Cancel'))),
                const SizedBox(width: 9),
                Expanded(flex: 2, child: FilledButton(
                  onPressed: loading || !active || !PremiumAppearance.exclusiveSkins.contains(skin) ?
                    null : () => Navigator.pop(context, PremiumAppearance(skin)),
                  style: FilledButton.styleFrom(backgroundColor: _cyan,
                    foregroundColor: const Color(0xff102a40), minimumSize: const Size(0, 46),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                  child: const Text('Apply Theme', style: TextStyle(fontWeight: FontWeight.w800)))),
              ]),
            ]),
          )),
      ),
    ));
  }
}

class PadEffectsDialog extends StatefulWidget {
  const PadEffectsDialog({super.key, required this.initial, this.onChanged, this.live = false});
  final PadEffects initial;
  final ValueChanged<PadEffects>? onChanged;
  final bool live;
  @override State<PadEffectsDialog> createState() => _PadEffectsDialogState();
}
class _PadEffectsDialogState extends State<PadEffectsDialog> {
  late double pitch = widget.initial.pitch, speed = widget.initial.speed,
    bass = widget.initial.bass, mid = widget.initial.mid, treble = widget.initial.treble;
  PadEffects get current => PadEffects(pitch: pitch, speed: speed, bass: bass, mid: mid, treble: treble);
  void changeEffects(VoidCallback change) {
    setState(change);
    widget.onChanged?.call(current);
  }
  Widget control(String name, double value, double min, double max, int divisions, String unit, ValueChanged<double> change) =>
    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('$name  ${value.toStringAsFixed(unit == '×' ? 2 : 1)} $unit'),
      Slider(value: value, min: min, max: max, divisions: divisions, onChanged: change),
    ]);
  @override Widget build(BuildContext context) => AlertDialog(
    title: const Text('Pitch, Speed & EQ'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      control('Pitch', pitch, -12, 12, 48, 'ST', (v) => changeEffects(() => pitch = v)),
      control('Speed', speed, .5, 2, 30, '×', (v) => changeEffects(() => speed = v)),
      const Divider(),
      const Text('3-band EQ · ±6 dB'),
      control('Bass', bass, -6, 6, 24, 'dB', (v) => changeEffects(() => bass = v)),
      control('Mid', mid, -6, 6, 24, 'dB', (v) => changeEffects(() => mid = v)),
      control('Treble', treble, -6, 6, 24, 'dB', (v) => changeEffects(() => treble = v)),
      Wrap(spacing: 5, children: [
        TextButton(onPressed: () => changeEffects(() { pitch = -4; }), child: const Text('Deep voice')),
        TextButton(onPressed: () => changeEffects(() { bass = 0; mid = 3; treble = 1; }), child: const Text('Dialogue EQ')),
        TextButton(onPressed: () => changeEffects(() { pitch = 0; speed = 1; bass = 0; mid = 0; treble = 0; }), child: const Text('Reset')),
      ]),
      Text(widget.live ? 'LIVE PREVIEW · Adjust the sliders to hear changes while this pad plays. Save the effects and pad settings to keep them. Cancel restores previous settings.' : 'Pitch and speed are independent. EQ uses native DSP where supported, with peak protection. Older devices may reduce gain to prevent clipping. Save the effects and pad settings to keep changes.', style: const TextStyle(fontSize: 12)),
    ])),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, current), child: const Text('Save'))]);
}
