import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:just_audio/just_audio.dart';
import 'orchid_ui.dart';
import 'ad_delivery.dart';

// In-process Premium expiry is expressed in Android elapsed-realtime
// milliseconds, never the adjustable wall clock. The native record also
// stores a trusted UTC expiry so it can be rebased after a phone reboot.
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
        // A process cannot survive a reboot. Keep an existing same-boot
        // anchor on transient bridge failures, but never invent one.
        return available;
      }
      _anchor = boot == id ? math.max(nowMs, elapsed) : elapsed;
      boot = id;
      _watch..reset()..start();
      available = true;
      return true;
    } catch (_) { return available; }
  }
}

class PremiumAccessStore {
  static const _channel = MethodChannel('audioxpert/soundboard_support');

  static Future<Map<String, dynamic>?> read() async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>('readPremiumAccess')
          .timeout(const Duration(seconds: 6));
    } catch (_) { return null; }
  }

  static Future<bool> prepare(int boot) async {
    try {
      return await _channel.invokeMethod<bool>('preparePremiumTime', {'boot': boot})
          .timeout(const Duration(seconds: 6)) == true;
    } catch (_) { return false; }
  }

  static Future<bool> save(int until, int rewardCount, int boot) async {
    try {
      return await _channel.invokeMethod<bool>('savePremiumAccess', {
        'until': until, 'rewardCount': rewardCount, 'boot': boot,
      }).timeout(const Duration(seconds: 2)) == true;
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
      speed: number(data['speed'], 1, .5, 2), bass: number(data['bass'], 0, -9, 9),
      mid: number(data['mid'], 0, -9, 9), treble: number(data['treble'], 0, -9, 9));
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
            // Smooth per-player PCM EQ preserves the pad's volume setting.
            scales[player] = result;
          } else { ok = false; await release(player); }
        } catch (_) { ok = false; await release(player); }
      }
    }
    return (ok: ok, volumeScale: scaleFor(player));
  }
}

class PremiumReward {
  static const int hoursPerAd = 2;
  static const int maxAds = 4;
  static const int maxHours = hoursPerAd * maxAds;
  static const id = String.fromEnvironment('ADMOB_REWARDED_ID');
  static bool get available => Platform.isAndroid && id.isNotEmpty;
  static RewardedAd? _cached;
  static DateTime? _cachedAt;
  static final _cacheAge = Stopwatch();
  static Timer? _cacheExpiry;
  static Future<void>? _loading;
  static int _generation = 0;
  static bool _showing = false, _watching = false;
  static int _watchGeneration = 0;
  static void cancelPendingShow() {
    if (!_showing) _watchGeneration++;
  }
  static bool _foreground() => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  static void clear() {
    _generation++;
    final ad = _cached;
    _cached = null;
    _cachedAt = null;
    _cacheAge..stop()..reset();
    _cacheExpiry?.cancel();
    _cacheExpiry = null;
    if (ad != null) unawaited(ad.dispose());
  }

  // One cached ad, never older than 45 minutes. Check both monotonic and
  // calendar age so adjusting the clock cannot ordinarily reuse stale ads.
  static bool get _fresh {
    final loaded = _cachedAt;
    if (_cached == null || loaded == null) return false;
    final age = DateTime.now().difference(loaded);
    const life = Duration(minutes: 45);
    return !age.isNegative && age < life && _cacheAge.elapsed < life;
  }
  static bool get readyToShow => _fresh && !_showing;
  static Future<int?> retryAfterMs() => AdDelivery.reward.waitMs();

  static Future<void> preload(bool Function() allowed) async {
    if (!available || !allowed() || !_foreground() || _showing || _fresh) return;
    final pending = _loading;
    if (pending != null) { await pending; return; }
    if (_cached != null) clear();
    final generation = _generation;
    final task = _load(allowed, generation);
    _loading = task;
    try { await task; }
    finally { if (identical(_loading, task)) _loading = null; }
  }

  static Future<void> _load(bool Function() allowed, int generation) async {
    bool valid() => generation == _generation && allowed() && _foreground();
    bool requested = false;
    RewardedAd? candidate;
    try {
      if (!await ConsentInformation.instance.canRequestAds() || !valid()) return;
      if ((await AdDelivery.reward.waitMs()) != 0 || !valid()) return;
      if (!await AdDelivery.initialize() || !valid()) return;
      if (!await ConsentInformation.instance.canRequestAds() || !valid()) return;
      if (!await AdDelivery.reward.reserve() || !valid()) return;
      requested = true;
      final loaded = Completer<RewardedAd?>();
      // Bound the entire SDK load wait, including callback failure. Dispose
      // late completions rather than letting a timed-out request show an ad.
      unawaited(RewardedAd.load(adUnitId: id, request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (value) {
            if (loaded.isCompleted) { unawaited(value.dispose()); }
            else {
              loaded.complete(value);
            }
          },
          onAdFailedToLoad: (error) {
            if (!loaded.isCompleted) {
              loaded.complete(null);
            }
          },
        )).catchError((Object error) {
          if (!loaded.isCompleted) {
            loaded.complete(null);
          }
        }));
      candidate = await loaded.future.timeout(const Duration(seconds: 15), onTimeout: () {
        if (!loaded.isCompleted) {
          loaded.complete(null);
        }
        return null;
      });
      if (candidate == null) { await AdDelivery.reward.failed(); return; }
      await AdDelivery.reward.succeeded();
      requested = false;
      if (!valid() || !await ConsentInformation.instance.canRequestAds() || !valid()) return;
      _cached = candidate;
      candidate = null;
      _cachedAt = DateTime.now();
      _cacheAge..reset()..start();
      _cacheExpiry?.cancel();
      _cacheExpiry = Timer(const Duration(minutes: 45), clear);
    } catch (_) {
      if (requested) await AdDelivery.reward.failed();
    } finally {
      if (candidate != null) await candidate.dispose();
    }
  }

  static Future<bool> watch(bool Function() canShow, {Future<bool> Function()? beforeShow,
      required Future<bool> Function() onEarned}) async {
    if (!available || !canShow() || _watching || _showing || !_foreground()) return false;
    _watching = true;
    final generation = ++_watchGeneration;
    bool valid() => generation == _watchGeneration && canShow();
    RewardedAd? ad;
    Future<bool>? grant;
    bool failedToShow = false;
    try {
      if (!await ConsentInformation.instance.canRequestAds()) return false;
      // Never bypass the failure cooldown, even after another explicit tap.
      await preload(valid);
      if (!_fresh || _showing || !valid() || !_foreground()) return false;
      if (!await ConsentInformation.instance.canRequestAds() || !valid() || !_fresh || _showing || !_foreground()) return false;
      if (beforeShow != null && !await beforeShow()) return false;
      if (!valid() || !_fresh || _showing || !_foreground()) return false;
      if (!await ConsentInformation.instance.canRequestAds() || !valid() || !_fresh || _showing || !_foreground()) return false;
      ad = _cached;
      _cached = null;
      _cachedAt = null;
      _cacheAge..stop()..reset();
      _cacheExpiry?.cancel();
      _cacheExpiry = null;
      if (ad == null) return false;
      _showing = true;
      final dismissed = Completer<void>();
      final rewardArrived = Completer<void>();
      ad.fullScreenContentCallback = FullScreenContentCallback<RewardedAd>(
        onAdDismissedFullScreenContent: (_) {
          if (!dismissed.isCompleted) dismissed.complete();
        },
        onAdFailedToShowFullScreenContent: (_, error) {
          failedToShow = true;
          unawaited(AdDelivery.reward.failed());
          if (!dismissed.isCompleted) dismissed.complete();
        },
      );
      // The official reward callback alone earns time. Persist immediately
      // (once), rather than relying on dismissal order or an ad click.
      await ad.show(onUserEarnedReward: (_, reward) {
        grant ??= Future<bool>.sync(onEarned).catchError((Object _) => false);
        if (!rewardArrived.isCompleted) rewardArrived.complete();
      });
      await dismissed.future;
      // Some mediated SDKs deliver the reward just after dismissal.
      if (grant == null && !failedToShow) {
        await rewardArrived.future.timeout(const Duration(seconds: 3), onTimeout: () {});
      }
      return await (grant ?? Future<bool>.value(false));
    } catch (_) {
      if (grant != null) return await grant!;
      if (ad != null && !failedToShow) unawaited(AdDelivery.reward.failed());
      return false;
    } finally {
      _watching = false;
      if (ad != null) {
        _showing = false;
        await ad.dispose();
      }
    }
  }
}

class PremiumAppearance {
  const PremiumAppearance(this.skin);
  final int skin;
  static const int metalSkin = 2;
  static const int flightSkin = 1;
  static const int studioSkin = 3;
  static const int percussionSkin = 4;
  // Keep the saved skin ID, with its fixed dark percussion chassis.
  static bool usesDarkBoard(int skin) => skin == percussionSkin;
  static int readSkin(dynamic value) => value is int ? value.clamp(0, 4).toInt() : 0;
  static const names = ['Standard', 'Flight Case Pro', 'Analog Pro', 'Round Pads Pro', 'Percussion Pro'];
  static const exclusiveSkins = [1, 2, 3, 4];
  static List<Color> chassis(int skin, bool dark) => switch (skin) {
    1 => const [Color(0xffaa1922), Color(0xffd62d36), Color(0xff8e1218)],
    2 => const [Color(0xffa2a6a9), Color(0xff62676c), Color(0xff42474b), Color(0xff565b60), Color(0xff888d91)],
    3 => const [Color(0xff254988), Color(0xff254988)],
    4 => const [Color(0xff252627), Color(0xff101112), Color(0xff1d1e1f)],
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
  const PremiumAccessStatus({super.key, required this.expires, required this.metal, this.subscribed = false});
  final DateTime expires;
  final bool metal, subscribed;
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
    final active = widget.subscribed || widget.expires.isAfter(PremiumClock.now());
    final dark = widget.metal || Theme.of(context).brightness == Brightness.dark;
    final color = widget.subscribed
      ? (dark ? const Color(0xffe8c77d) : const Color(0xff76531a))
      : (dark ? const Color(0xffe2e9ef) : const Color(0xff38475f));
    return SizedBox(height: 22, child: Center(child: active ? Row(
      mainAxisSize: MainAxisSize.min, children: [
        if (widget.subscribed) ...[
          Icon(Icons.workspace_premium_rounded, color: color, size: 14),
          const SizedBox(width: 4),
        ],
        Flexible(child: Text(widget.subscribed ? 'Premium Member · Ad-free'
            : 'Premium Access · ${premiumRemaining(widget.expires)}',
          maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: color))),
      ],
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
    if (skin == PremiumAppearance.studioSkin) {
      return Container(width: 83, height: 51, padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(gradient: LinearGradient(colors: PremiumAppearance.chassis(skin, false)),
          border: Border.all(color: const Color(0xff1c3460)), borderRadius: BorderRadius.circular(6)),
        child: Column(children: [
          Container(height: 8, width: double.infinity, alignment: Alignment.center,
            decoration: BoxDecoration(color: const Color(0xff242b35), borderRadius: BorderRadius.circular(2)),
            child: const Text('SOUNDBOARD X', maxLines: 1, textScaler: TextScaler.noScaling,
              style: TextStyle(color: Color(0xffedf1e9), fontSize: 5, height: 1))),
          const SizedBox(height: 2),
          Container(height: 8, width: double.infinity, decoration: BoxDecoration(color: const Color(0xff0b141a), borderRadius: BorderRadius.circular(2)),
            child: const Stack(children: [
              Center(child: Text('BANK 02', textScaler: TextScaler.noScaling, style: TextStyle(color: Color(0xffedf5fb), fontSize: 5, height: 1))),
              Positioned(left: 6, right: 6, bottom: .5, height: 1, child: ColoredBox(color: Color(0xff82ddff))),
            ])),
          const SizedBox(height: 3),
          Expanded(child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            for (var i = 0; i < 3; i++) Container(width: 15, height: 15,
              decoration: BoxDecoration(shape: BoxShape.circle, color: const Color(0xffb6bdad),
                border: Border.all(color: i == 1 ? const Color(0xff7cfcc1) : const Color(0xff303b36), width: 2))),
          ])),
        ]));
    }
    if (skin == PremiumAppearance.percussionSkin) {
      return Container(width: 83, height: 51, padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: const Color(0xff171819),
          border: Border.all(color: const Color(0xff111615)), borderRadius: BorderRadius.circular(6)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('SOUNDBOARD X', maxLines: 1, textAlign: TextAlign.left,
            textScaler: TextScaler.noScaling, style: TextStyle(fontSize: 5, height: 1,
              fontStyle: FontStyle.italic, color: Color(0xffe8eae6), fontWeight: FontWeight.w800)),
          const SizedBox(height: 2),
          Expanded(child: Container(padding: const EdgeInsets.all(1), color: const Color(0xffa9382c),
            child: Column(children: [
              for (var row = 0; row < 2; row++) ...[
                Expanded(child: Row(children: [
                  for (var col = 0; col < 3; col++) ...[
                    Expanded(child: Container(decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0xff404341), Color(0xff242726)]),
                      borderRadius: BorderRadius.circular(1),
                      border: Border.all(color: const Color(0xff111615), width: .5)),
                      child: row == 0 && col == 1 ? const Align(alignment: Alignment.bottomRight,
                        child: SizedBox(width: 5, height: 1.5, child: ColoredBox(color: Color(0xff6ee2b8)))) : null)),
                    if (col < 2) const SizedBox(width: 1),
                  ],
                ])),
                if (row == 0) const SizedBox(height: 1),
              ],
            ]))),
          const SizedBox(height: 2),
          Row(children: [
            Expanded(flex: 3, child: Column(children: [
              Container(height: 7, width: double.infinity, alignment: Alignment.centerLeft,
                padding: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(color: const Color(0xffaebb72),
                  border: Border.all(color: const Color(0xff101615)), borderRadius: BorderRadius.circular(1)),
                child: const Text('BANK 02', maxLines: 1, textScaler: TextScaler.noScaling,
                  style: TextStyle(color: Color(0xff354321), fontFamily: 'monospace', fontSize: 5, height: 1))),
              const SizedBox(height: 1),
              Container(height: 2, color: const Color(0xff090c09),
                child: Row(children: [
                  for (var i = 0; i < 12; i++) Expanded(child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: .3),
                    child: ColoredBox(color: i < 7 ? const Color(0xff91d75b)
                      : i < 10 ? const Color(0xff19351f) : const Color(0xff342d19)),
                  )),
                ])),
            ])),
            const SizedBox(width: 2),
            Expanded(flex: 2, child: Column(children: [
              for (var i = 0; i < 2; i++) ...[
                Row(children: [for (var j = 0; j < 2; j++) ...[
                  Expanded(child: Container(height: 3, decoration: BoxDecoration(
                    color: const Color(0xff414744), borderRadius: BorderRadius.circular(1)))),
                  if (j == 0) const SizedBox(width: 1),
                ]]),
                const SizedBox(height: 1),
              ],
              const SizedBox(height: 1, width: double.infinity, child: ColoredBox(color: Color(0xffa9422e))),
            ])),
          ]),
        ]));
    }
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
    required this.rewardCount, required this.onExtend,
    this.subscribed = false, this.paidActive, this.paidPlan,
    this.paidExpiry, this.onManage});
  final PremiumAppearance initial;
  final DateTime expires;
  final int rewardCount;
  final Future<DateTime?> Function() onExtend;
  final bool subscribed;
  final bool Function()? paidActive;
  final String? Function()? paidPlan;
  final DateTime? Function()? paidExpiry;
  final VoidCallback? onManage;
  @override State<PremiumAppearanceDialog> createState() => _PremiumAppearanceDialogState();
}
class _PremiumAppearanceDialogState extends State<PremiumAppearanceDialog> {
  late int skin = widget.initial.skin;
  late DateTime expires = widget.expires;
  late int rewardCount = widget.rewardCount;
  bool get limitReached => rewardCount >= PremiumReward.maxAds;
  bool loading = false;
  Timer? timer;
  OrchidPalette get _palette => OrchidPalette.of(context);
  Color get _ink => _palette.ink;
  Color get _muted => _palette.muted;
  Color get _accent => _palette.primary;
  static const _descriptions = [
    '', 'Vibrant RGB lighting', 'Realistic satin metal',
    'Classic professional hardware', 'Rubber pads · Bottom LCD',
  ];
  @override void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted && !loading) setState(() {});
    });
  }
  @override void dispose() { timer?.cancel(); super.dispose(); }

  Future<void> extend() async {
    if (loading || limitReached || !expires.isAfter(PremiumClock.now())) return;
    setState(() => loading = true);
    try {
      final until = await widget.onExtend();
      if (mounted && until != null) setState(() { expires = until; rewardCount++; });
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Widget themeTile(int value, bool active) {
    final selected = skin == value;
    return Padding(padding: const EdgeInsets.only(bottom: 6),
      child: Semantics(selected: selected, button: true,
        child: Material(
          color: selected ? _palette.panelAlt : _palette.panel,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11),
            side: BorderSide(color: selected ? _accent : _palette.line)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(onTap: loading || !active ? null : () => setState(() => skin = value),
            child: Padding(padding: const EdgeInsets.all(8), child: Row(children: [
              _PremiumThemeThumbnail(skin: value, dark: PremiumAppearance.usesDarkBoard(value)),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(PremiumAppearance.names[value], style: TextStyle(color: _ink,
                  fontSize: 13, fontWeight: FontWeight.w700, fontStyle: FontStyle.normal)),
                const SizedBox(height: 3),
                Text(_descriptions[value], style: TextStyle(color: _muted, fontSize: 11)),
              ])),
              const SizedBox(width: 6),
              Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 20, color: selected ? _accent : _muted),
            ]))),
        )));
  }

  @override Widget build(BuildContext context) {
    final paid = widget.subscribed && (widget.paidActive?.call() ?? false);
    final active = widget.subscribed ? paid : expires.isAfter(PremiumClock.now());
    final remaining = expires.difference(PremiumClock.now());
    final fraction = (remaining.inSeconds / (PremiumReward.maxHours * 3600))
      .clamp(0.0, 1.0).toDouble();
    final remainingLabel = paid ? 'Premium Member' : active ? premiumRemaining(expires).replaceFirst(' remaining', '') : 'Expired';
    final periodEnd = widget.paidExpiry?.call();
    final paidDetail = periodEnd == null ? 'Subscription active · Ad-free'
      : '${widget.paidPlan?.call() ?? 'Subscription'} · Period ends ${MaterialLocalizations.of(context).formatMediumDate(periodEnd)}';
    return PopScope(canPop: !loading, child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        backgroundColor: _palette.surface,
        clipBehavior: Clip.antiAlias,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(23),
          side: BorderSide(color: _palette.line)),
        child: OrchidSurface(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(padding: const EdgeInsets.all(15),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('SOUNDBOARD X', style: TextStyle(color: _muted, fontSize: 10,
                    letterSpacing: 1.4, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text('Premium Tools', style: TextStyle(color: _ink, fontSize: 23,
                    fontWeight: FontWeight.w800, fontStyle: FontStyle.normal)),
                ])),
                IconButton(tooltip: 'Close', onPressed: loading ? null : () => Navigator.pop(context),
                  icon: Icon(Icons.close, color: _muted)),
              ]),
              const SizedBox(height: 10),
              Flexible(child: SingleChildScrollView(child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (active && !paid) Container(
                  margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: const Color(0xff1c1c1c),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xffffc400), width: 1.5)),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('EXTEND PREMIUM ACCESS', style: TextStyle(
                          color: Color(0xffffd700), fontSize: 11, letterSpacing: .7,
                          fontWeight: FontWeight.w800, fontStyle: FontStyle.normal)),
                        const SizedBox(height: 4),
                        Text(limitReached ? 'Extension limit reached' : '${PremiumReward.hoursPerAd} More Hours',
                          style: const TextStyle(color: Color(0xffffd700), fontSize: 22,
                            fontWeight: FontWeight.w800, fontStyle: FontStyle.normal)),
                      ])),
                      Icon(limitReached ? Icons.check_circle_outline : Icons.schedule,
                        size: 28, color: const Color(0xffffd700)),
                    ]),
                    const SizedBox(height: 7),
                    Text(limitReached ? 'All extensions used. Enjoy your remaining access. A new cycle starts after expiry.'
                      : 'Watch an optional rewarded ad session to extend your Premium access by ${PremiumReward.hoursPerAd} hours. May include two videos.',
                      style: const TextStyle(color: Colors.white, fontSize: 13, height: 1.4,
                        fontStyle: FontStyle.normal)),
                    if (!limitReached) ...[
                      const SizedBox(height: 6),
                      Text('${PremiumReward.maxAds - rewardCount} ${PremiumReward.maxAds - rewardCount == 1 ? 'extension' : 'extensions'} remaining · Up to ${PremiumReward.maxHours} hours per access period. Banner ads remain.',
                        style: const TextStyle(color: Color(0xffcccccc), fontSize: 12,
                          height: 1.35, fontStyle: FontStyle.normal)),
                    ],
                    const SizedBox(height: 10),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: loading || limitReached
                          ? const Color(0xff686050) : const Color(0xffffe56a)),
                        gradient: loading || limitReached
                          ? const LinearGradient(colors: [Color(0xff45413a), Color(0xff302d28)],
                              begin: Alignment.topCenter, end: Alignment.bottomCenter)
                          : const LinearGradient(
                              begin: Alignment.topCenter, end: Alignment.bottomCenter,
                              colors: [Color(0xffffed73), Color(0xffffd700), Color(0xffedaa00)],
                              stops: [0, .45, 1])),
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.transparent,
                          disabledBackgroundColor: Colors.transparent,
                          foregroundColor: const Color(0xff151515),
                          disabledForegroundColor: const Color(0xffded6bf),
                          shadowColor: Colors.transparent,
                          minimumSize: const Size(0, 46),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          textStyle: const TextStyle(fontSize: 15,
                            fontWeight: FontWeight.w900, fontStyle: FontStyle.normal),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9))),
                        onPressed: loading || limitReached ? null : extend,
                        child: loading
                          ? const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                              SizedBox(width: 16, height: 16, child: CircularProgressIndicator(
                                strokeWidth: 2, color: Color(0xffded6bf))),
                              SizedBox(width: 8),
                              Flexible(child: Text('Loading ad…', textAlign: TextAlign.center)),
                            ])
                          : Text(limitReached ? 'All rewards used' : 'Watch Ad & Extend Access',
                              textAlign: TextAlign.center),
                      ),
                    ),
                  ]),
                ),
                ClipRRect(borderRadius: BorderRadius.circular(14), child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: paid ? Border.all(color: const Color(0xff947b4b)) : null,
                    borderRadius: BorderRadius.circular(14),
                    gradient: LinearGradient(
                    begin: Alignment.topLeft, end: Alignment.bottomRight,
                    colors: paid ? const [Color(0xff35332f), Color(0xff191b1b), Color(0xff2b251a)]
                      : [_palette.panelAlt, _palette.panel, _palette.surface])),
                  child: Stack(children: [
                    const Positioned.fill(child: CustomPaint(painter: _PremiumContourPainter())),
                    Padding(padding: const EdgeInsets.all(16), child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(paid ? '● SUBSCRIPTION ACTIVE' : active ? '● PREMIUM ACTIVE' : 'PREMIUM EXPIRED',
                          style: TextStyle(color: paid ? const Color(0xffe8c77d) : _accent, fontSize: 10,
                            letterSpacing: 1.3, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 6),
                        Text(remainingLabel, style: TextStyle(color: paid ? const Color(0xfff5e5bf) : _ink,
                          fontSize: paid ? 24 : 30, fontWeight: FontWeight.w800, height: 1.15)),
                        Text(paid ? paidDetail : 'Premium access remaining', style: TextStyle(color: paid ? const Color(0xffe2e7fa) : _muted, fontSize: 11)),
                        const SizedBox(height: 12),
                        if (!paid) ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(
                          value: fraction, minHeight: 4, color: _accent,
                          backgroundColor: _palette.line)),
                        if (paid) TextButton(onPressed: widget.onManage,
                          child: const Text('Manage subscription', style: TextStyle(color: Color(0xffe8c77d)))),
                        const SizedBox(height: 9),
                        Wrap(spacing: 12, runSpacing: 4, children: [
                          for (final name in const ['Pitch', 'Speed', 'EQ', 'Themes'])
                            Text('✓ $name', style: TextStyle(color: paid ? const Color(0xffe8ecff) : _muted, fontSize: 11)),
                        ]),
                      ])),
                  ]),
                )),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: _palette.panelAlt,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: _accent.withValues(alpha: .55)),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                      Icon(Icons.tune_rounded, color: _accent, size: 18),
                      const SizedBox(width: 6),
                      Expanded(child: Text('To Access Premium Audio Tools',
                        style: TextStyle(color: _accent, fontSize: 14,
                          fontWeight: FontWeight.w700, fontStyle: FontStyle.normal))),
                    ]),
                    const SizedBox(height: 4),
                    Text.rich(TextSpan(
                      text: 'Long-press a loaded pad to access ',
                      children: const [
                        TextSpan(text: 'Pitch, Speed & EQ.',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      ],
                    ), style: TextStyle(color: _ink, fontSize: 13, height: 1.3,
                      fontStyle: FontStyle.normal)),
                  ]),
                ),
                const SizedBox(height: 15),
                Row(children: [
                  Expanded(child: Text('Choose your theme', style: TextStyle(color: _ink,
                    fontSize: 14, fontWeight: FontWeight.w700))),
                  Text('4 styles', style: TextStyle(color: _muted, fontSize: 11)),
                ]),
                const SizedBox(height: 9),
                for (final value in PremiumAppearance.exclusiveSkins) themeTile(value, active),
                Padding(padding: const EdgeInsets.symmetric(vertical: 5),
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
                  style: FilledButton.styleFrom(backgroundColor: _accent,
                    foregroundColor: _palette.onPrimary, minimumSize: const Size(0, 46),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                  child: const Text('Apply Theme', style: TextStyle(fontWeight: FontWeight.w800)))),
              ]),
            ]),
          ))),
    ));
  }
}

class PadEffectsDialog extends StatefulWidget {
  const PadEffectsDialog({super.key, required this.initial, this.onChanged,
    this.live = false, this.onRestart});
  final PadEffects initial;
  final ValueChanged<PadEffects>? onChanged;
  final Future<void> Function(PadEffects)? onRestart;
  final bool live;
  @override State<PadEffectsDialog> createState() => _PadEffectsDialogState();
}
class _PadEffectsDialogState extends State<PadEffectsDialog> {
  late double pitch = widget.initial.pitch, speed = widget.initial.speed,
    bass = widget.initial.bass, mid = widget.initial.mid, treble = widget.initial.treble;
  PadEffects get current => PadEffects(pitch: pitch, speed: speed, bass: bass, mid: mid, treble: treble);
  bool restarting = false;
  Future<void> restart() async {
    if (restarting || widget.onRestart == null) return;
    final draft = current;
    setState(() => restarting = true);
    try {
      await widget.onRestart!(draft);
    } catch (_) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Could not restart this sound.')));
    } finally {
      if (mounted) setState(() => restarting = false);
    }
  }
  void changeEffects(VoidCallback change) {
    if (restarting) return;
    setState(change);
    widget.onChanged?.call(current);
  }
  // Match the secondary-page Orchid design independently of the board skin.
  OrchidPalette get _palette => OrchidPalette.of(context);
  Color get _background => _palette.surface;
  Color get _surface => _palette.panel;
  Color get _border => _palette.line;
  Color get _ink => _palette.ink;
  Color get _muted => _palette.muted;
  Color get _accent => _palette.primary;

  TextStyle _type(double size, {Color? color,
    FontWeight weight = FontWeight.w500, double height = 1.2,
    bool numeric = false}) => TextStyle(
      fontFamily: 'sans-serif', fontStyle: FontStyle.normal,
      fontSize: size, color: color ?? _ink, fontWeight: weight, height: height,
      fontFeatures: numeric ? const [FontFeature.tabularFigures()] : null,
    );

  String _formatted(double v, String unit) {
    if (unit == '×') return '${v.toStringAsFixed(2)}×';
    return '${v > 0 ? '+' : ''}${v.toStringAsFixed(1)} $unit';
  }

  Widget _panel({required Widget child, EdgeInsets padding = const EdgeInsets.all(12)}) =>
    Container(
      padding: padding,
      decoration: BoxDecoration(
        color: _surface, borderRadius: BorderRadius.circular(13),
        border: Border.all(color: _border),
        gradient: _palette.panelGradient,
      ),
      child: child,
    );

  Widget _readout(double value, String unit, {double size = 15}) =>
    Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: _palette.panelAlt, borderRadius: BorderRadius.circular(6),
        border: Border.all(color: _border),
      ),
      child: Text(_formatted(value, unit),
        maxLines: 1, style: _type(size, color: _accent,
          weight: FontWeight.w800, numeric: true)),
    );

  SliderThemeData _sliderStyle(BuildContext context, {bool fader = false}) =>
    SliderTheme.of(context).copyWith(
      trackHeight: 5,
      trackShape: const RoundedRectSliderTrackShape(),
      activeTrackColor: fader ? _border : _accent,
      inactiveTrackColor: _border,
      disabledActiveTrackColor: const Color(0xff4a4b50),
      disabledInactiveTrackColor: const Color(0xff303136),
      thumbColor: _accent,
      disabledThumbColor: const Color(0xff737478),
      overlayColor: _accent.withAlpha(34),
      thumbShape: fader ? const _EffectsFaderThumb() : const RoundSliderThumbShape(enabledThumbRadius: 8, elevation: 3),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 17),
      tickMarkShape: SliderTickMarkShape.noTickMark,
      showValueIndicator: ShowValueIndicator.never,
    );

  Widget _horizontalControl(BuildContext context, String name, IconData icon,
    double value, double min, double max, int divisions, String unit,
    String low, String high, ValueChanged<double> change) =>
    Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Icon(icon, size: 19, color: _muted),
        const SizedBox(width: 7),
        Expanded(child: Text(name, style: _type(14, weight: FontWeight.w700))),
        _readout(value, unit),
      ]),
      SliderTheme(
        data: _sliderStyle(context),
        child: Slider(
          value: value, min: min, max: max, divisions: divisions,
          semanticFormatterCallback: (v) => '$name, ${_formatted(v, unit)}',
          onChanged: restarting ? null : change,
        ),
      ),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(low, style: _type(10, color: _muted, numeric: true)),
        Text(high, style: _type(10, color: _muted, numeric: true)),
      ]),
    ]);

  Widget _restartControl() => SizedBox(
    width: double.infinity,
    child: OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: _accent,
        disabledForegroundColor: _muted,
        backgroundColor: _palette.panelAlt,
        side: BorderSide(color: _border),
        minimumSize: const Size(0, 52),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
      ),
      onPressed: restarting ? null : restart,
      child: Row(children: [
        Container(
          width: 34, height: 34,
          decoration: BoxDecoration(
            color: _surface,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Center(child: restarting
            ? SizedBox(width: 18, height: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: _accent))
            : Icon(Icons.restart_alt_rounded, size: 23, color: _accent)),
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(restarting ? 'Restarting…' : 'Restart',
          style: _type(15, weight: FontWeight.w800))),
        const Icon(Icons.play_arrow_rounded, size: 21),
      ]),
    ),
  );

  Widget _verticalFader(BuildContext context, String label, double value,
    ValueChanged<double> change, {
    double min = -9, double max = 9, int divisions = 36,
    String unit = 'dB', double neutral = 0,
    List<String> marks = const ['+9', '0', '−9'],
  }) {
    // Match the reference mark to the actual slider position (unity speed
    // is 1.00×, not the midpoint of the 0.50×–2.00× range).
    final referenceAlignment = 1 - 2 * (neutral - min) / (max - min);
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 9),
        decoration: BoxDecoration(
          color: _palette.panel,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _border),
        ),
        child: Column(children: [
          Text(label, style: _type(13, weight: FontWeight.w700)),
          const SizedBox(height: 6),
          FittedBox(fit: BoxFit.scaleDown, child: _readout(value, unit, size: 12)),
          const SizedBox(height: 6),
          SizedBox(height: 144, child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // Keep the top, neutral and bottom scale marks visible.
              SizedBox(width: unit == '×' ? 34 : (unit == 'ST' ? 25 : 18),
                height: 122, child: Stack(children: [
                  for (var i = 0; i < marks.length; i++)
                    Align(
                      alignment: Alignment(0, i == 0 ? -1 : (i == 1 ? referenceAlignment : 1)),
                      child: Text(marks[i], style: _type(10,
                        color: i == 1 ? _accent : _muted, numeric: true)),
                    ),
                ])),

              const SizedBox(width: 1),
              SizedBox(width: 44, height: 144, child: Stack(
                alignment: Alignment.center, children: [
                  IgnorePointer(child: Container(
                    width: 10, height: 112,
                    decoration: BoxDecoration(
                      color: _palette.panelAlt,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: _border),
                    ),
                  )),
                  IgnorePointer(child: SizedBox(
                    width: 33, height: 110,
                    child: Align(
                      alignment: Alignment(0, referenceAlignment),
                      child: Container(width: 33, height: 1,
                        color: _accent),
                    ),
                  )),
                  Directionality(textDirection: TextDirection.ltr,
                    child: RotatedBox(quarterTurns: 3,
                      child: SliderTheme(data: _sliderStyle(context, fader: true),
                        child: Slider(
                          value: value, min: min, max: max, divisions: divisions,
                          semanticFormatterCallback: (v) => '$label, ${_formatted(v, unit)}',
                          onChanged: restarting ? null : change,
                        ),
                      ),
                    ),
                  ),
                ],
              )),
            ],
          )),
        ]),
      ),
    );
  }

  Widget _pitchAndSpeed(BuildContext context) => _panel(
    padding: const EdgeInsets.all(10),
    child: LayoutBuilder(builder: (context, limits) {
      // Use the same accessibility fallback as the EQ section.
      if (limits.maxWidth < 190 || MediaQuery.textScalerOf(context).scale(1) > 1.25) {
        return Column(children: [
          _horizontalControl(context, 'Pitch', Icons.music_note_rounded,
            pitch, -12, 12, 48, 'ST', '−12 ST', '+12 ST',
            (v) => changeEffects(() => pitch = v)),
          const SizedBox(height: 8),
          _horizontalControl(context, 'Speed', Icons.speed_rounded,
            speed, .5, 2, 30, '×', '0.50×', '2.00×',
            (v) => changeEffects(() => speed = v)),
        ]);
      }
      return Row(children: [
        _verticalFader(context, 'Pitch', pitch,
          (v) => changeEffects(() => pitch = v),
          min: -12, max: 12, divisions: 48, unit: 'ST',
          marks: const ['+12', '0', '−12']),
        const SizedBox(width: 6),
        _verticalFader(context, 'Speed', speed,
          (v) => changeEffects(() => speed = v),
          min: .5, max: 2, divisions: 30, unit: '×',
          neutral: 1, marks: const ['2.00', '1.00', '0.50']),
      ]);
    }),
  );

  Widget _equalizer(BuildContext context) => _panel(
    padding: const EdgeInsets.all(10),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Icon(Icons.graphic_eq_rounded, color: _accent, size: 20),
        const SizedBox(width: 7),
        Expanded(child: Text('3-band EQ', style: _type(16, weight: FontWeight.w800))),
        Text('±9 dB', style: _type(12, color: _muted, numeric: true)),
      ]),
      const SizedBox(height: 10),
      LayoutBuilder(builder: (context, limits) {
        // Preserve accessible sliders even in a narrow window or at
        // enlarged text sizes; no fader labels are allowed to collide.
        if (limits.maxWidth < 245 || MediaQuery.textScalerOf(context).scale(1) > 1.25) {
          return Column(children: [
            _horizontalControl(context, 'Bass', Icons.equalizer, bass, -9, 9, 36, 'dB',
              '−9 dB', '+9 dB', (v) => changeEffects(() => bass = v)),
            const SizedBox(height: 8),
            _horizontalControl(context, 'Mid', Icons.equalizer, mid, -9, 9, 36, 'dB',
              '−9 dB', '+9 dB', (v) => changeEffects(() => mid = v)),
            const SizedBox(height: 8),
            _horizontalControl(context, 'Treble', Icons.equalizer, treble, -9, 9, 36, 'dB',
              '−9 dB', '+9 dB', (v) => changeEffects(() => treble = v)),
          ]);
        }
        return Row(children: [
          _verticalFader(context, 'Bass', bass, (v) => changeEffects(() => bass = v)),
          const SizedBox(width: 6),
          _verticalFader(context, 'Mid', mid, (v) => changeEffects(() => mid = v)),
          const SizedBox(width: 6),
          _verticalFader(context, 'Treble', treble, (v) => changeEffects(() => treble = v)),
        ]);
      }),
    ]),
  );

  Widget _preset(String name, IconData icon, VoidCallback action) =>
    OutlinedButton.icon(
      onPressed: restarting ? null : () => changeEffects(action),
      style: OutlinedButton.styleFrom(
        foregroundColor: _accent, disabledForegroundColor: _muted,
        backgroundColor: _surface,
        side: BorderSide(color: _border),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
        minimumSize: const Size(0, 40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      icon: Icon(icon, size: 16),
      label: Text(name, style: _type(12, color: restarting ? _muted : _ink,
        weight: FontWeight.w600)),
    );

  Widget _actions() => Row(children: [
    Expanded(child: OutlinedButton(
      onPressed: () => Navigator.pop(context),
      style: OutlinedButton.styleFrom(
        foregroundColor: _muted, minimumSize: const Size(0, 48),
        side: BorderSide(color: _border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: Text('Cancel', style: _type(14, color: _muted, weight: FontWeight.w700)),
    )),
    const SizedBox(width: 9),
    Expanded(flex: 2, child: Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10), gradient: _palette.actionGradient,
        boxShadow: [BoxShadow(color: _palette.shadow, blurRadius: 10, offset: const Offset(0, 3))],
      ),
      child: FilledButton.icon(
        onPressed: () => Navigator.pop(context, current),
        style: FilledButton.styleFrom(
          backgroundColor: Colors.transparent, foregroundColor: _palette.onPrimary,
          shadowColor: Colors.transparent, elevation: 0,
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 9),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        icon: const Icon(Icons.check_rounded, size: 20),
        label: Text('Save', style: _type(15, color: _palette.onPrimary, weight: FontWeight.w800)),
      ),
    )),
  ]);

  @override Widget build(BuildContext context) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      backgroundColor: _background, surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: _border)),
      child: OrchidSurface(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(13, 13, 13, 11),
          child: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Container(
                  width: 39, height: 39,
                  decoration: BoxDecoration(
                    color: _palette.panelAlt, borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: _border),
                  ),
                  child: Icon(Icons.tune_rounded, color: _accent, size: 23),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text('Pitch, Speed & EQ',
                  style: _type(22, weight: FontWeight.w800, height: 1.1))),
              ]),
              const SizedBox(height: 13),
              Flexible(child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (widget.onRestart != null) ...[
                    _restartControl(),
                    const SizedBox(height: 10),
                  ],
                  _pitchAndSpeed(context),
                  const SizedBox(height: 10),
                  _equalizer(context),
                  const SizedBox(height: 8),
                  Wrap(spacing: 6, runSpacing: 4, alignment: WrapAlignment.center, children: [
                    _preset('Deep voice', Icons.record_voice_over_outlined, () { pitch = -4; }),
                    _preset('Dialogue EQ', Icons.graphic_eq_rounded, () { bass = 0; mid = 3; treble = 1; }),
                    _preset('Reset', Icons.restart_alt_rounded,
                      () { pitch = 0; speed = 1; bass = 0; mid = 0; treble = 0; }),
                  ]),
                  const SizedBox(height: 5),
                  Text(widget.onRestart != null
                    ? 'Restart uses your current settings. Playback ends normally. Save effects and then save the pad to keep changes. Cancel restores previous settings.'
                    : widget.live
                      ? 'Changes apply while this pad plays. Cancel restores previous settings.'
                      : 'Pitch and speed are independent. EQ uses smooth per-pad processing with peak protection.',
                    style: _type(11, color: _muted, height: 1.4)),
                ]),
              )),
              const SizedBox(height: 10),
              Divider(height: 1, color: _border),
              const SizedBox(height: 10),
              _actions(),
            ],
          ),
        ),
      )),
  );
}

// Painted as a horizontal slider thumb, then rotated with the native
// Slider. The finished handle resembles a compact brushed-metal mixer fader.
class _EffectsFaderThumb extends SliderComponentShape {
  const _EffectsFaderThumb();

  @override Size getPreferredSize(bool isEnabled, bool isDiscrete) => const Size(20, 30);

  @override
  void paint(PaintingContext context, Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;
    final rect = Rect.fromCenter(center: center, width: 19, height: 30);
    final cap = RRect.fromRectAndRadius(rect, const Radius.circular(4));
    canvas.drawRRect(cap.shift(const Offset(1.5, 1)), Paint()..color = const Color(0xaa000000));
    final enabled = enableAnimation.value;
    final metal = LinearGradient(
      begin: Alignment.centerLeft, end: Alignment.centerRight,
      colors: [
        Color.lerp(const Color(0xff414246), const Color(0xff73767a), enabled)!,
        Color.lerp(const Color(0xff737478), const Color(0xffe9e8e3), enabled)!,
        Color.lerp(const Color(0xff48494e), const Color(0xff939497), enabled)!,
      ],
      stops: const [0, .46, 1],
    );
    canvas.drawRRect(cap, Paint()..shader = metal.createShader(rect));
    canvas.drawRRect(cap, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = const Color(0xff111214));
    // The orchid reference stripe marks the exact gain value.
    canvas.drawLine(Offset(center.dx, rect.top + 4), Offset(center.dx, rect.bottom - 4),
      Paint()
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = Color.lerp(const Color(0xff8b8c90), const Color(0xff62478f), enabled)!);
  }
}
