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
import 'pad_effects.dart';
export 'pad_effects.dart';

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
          .timeout(const Duration(seconds: 9)) == true;
    } catch (_) { return false; }
  }

  static Future<int?> grantFallback(int boot) async {
    try {
      return await _channel.invokeMethod<int>('grantPremiumFallback', {'boot': boot})
          .timeout(const Duration(seconds: 5));
    } catch (_) { return null; }
  }

  static Future<bool> save(int until, int rewardCount, int boot) async {
    try {
      return await _channel.invokeMethod<bool>('savePremiumAccess', {
        'until': until, 'rewardCount': rewardCount, 'boot': boot,
      }).timeout(const Duration(seconds: 2)) == true;
    } catch (_) { return false; }
  }
}

class PremiumAudio {
  static const channel = MethodChannel('audioxpert/soundboard_support');
  final sessions = <AudioPlayer, int>{};
  final scales = <AudioPlayer, double>{};
  final _eqValues = <AudioPlayer, EqBands>{};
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
          final values = effects.eq;
          final result = live && sessions[player] == id && _eqValues[player] == values
            ? scaleFor(player) : await channel.invokeMethod<double>('setPremiumEq', {
              'session': id, 'bands': effects.gains,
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
  static String? lastFailure;
  // Set only for an actual SDK load/show failure during an explicit watch.
  static bool technicalFailure = false;
  static bool offlineFailure = false;
  static bool _retryableLoadFailure = false;
  static void _offline() {
    offlineFailure = true;
    technicalFailure = false;
    _failure('Internet unavailable. Reconnect and try again.', 'No validated internet');
  }

  // Only wait briefly for an explicit tap, never issue SDK requests offline.
  static Future<bool> _awaitInternet(bool Function() allowed) async {
    final clock = Stopwatch()..start();
    while (allowed() && _foreground()) {
      if (await AdDelivery.validatedInternet()) return allowed() && _foreground();
      if (clock.elapsedMilliseconds >= 6000) return false;
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    return false;
  }
  static void _failure(String message, String detail) {
    lastFailure = message;
    debugPrint('[Rewarded ad] $detail');
  }
  static int _watchGeneration = 0;
  static void cancelPendingShow() {
    if (!_showing) _watchGeneration++;
  }
  static bool _foreground() => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  static void _logResponse(ResponseInfo? info, int elapsedMs, String outcome) {
    debugPrint('[Rewarded ad] $outcome in ${elapsedMs}ms');
    if (info == null) return;
    for (final adapter in info.adapterResponses ?? const <AdapterResponseInfo>[]) {
      debugPrint('[Rewarded mediation] ${adapter.adapterClassName}: '
          '${adapter.latencyMillis}ms, code=${adapter.adError?.code ?? "none"}');
    }
  }

  // Keep a fresh, single-use cached ad on brief background visits;
  // invalidate pending loads so they cannot show after leaving.
  static void suspendPendingLoad() {
    _generation++;
  }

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
    bool networkFailure = false;
    RewardedAd? candidate;
    try {
      if (!await ConsentInformation.instance.canRequestAds() || !valid()) return;
      if (!await AdDelivery.validatedInternet()) { if (valid()) _offline(); return; }
      if (!valid()) return;
      final remaining = await AdDelivery.reward.waitMs();
      if (!valid()) return;
      if (remaining == null || remaining > 0) {
        _failure('Ad temporarily unavailable.', remaining == null ? 'Request budget clock unavailable' : 'Request cooldown: ${remaining}ms');
        return;
      }
      if (!await AdDelivery.initialize() || !valid()) {
        _failure('Ad service not ready. Please try again.', 'SDK initialization unavailable or cancelled');
        return;
      }
      if (!await ConsentInformation.instance.canRequestAds() || !valid()) return;
      if (!await AdDelivery.validatedInternet()) { if (valid()) _offline(); return; }
      if (!valid() || !await AdDelivery.reward.reserve() || !valid()) return;
      requested = true;
      offlineFailure = false;
      technicalFailure = false;
      _retryableLoadFailure = false;
      final loaded = Completer<RewardedAd?>();
      final loadClock = Stopwatch()..start();
      // Bound the entire SDK load wait, including callback failure. Dispose
      // late completions rather than letting a timed-out request show an ad.
      unawaited(RewardedAd.load(adUnitId: id, request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (value) {
            if (loaded.isCompleted) { unawaited(value.dispose()); }
            else {
              _logResponse(value.responseInfo, loadClock.elapsedMilliseconds, 'SDK load succeeded');
              loaded.complete(value);
            }
          },
          onAdFailedToLoad: (error) {
            if (!loaded.isCompleted) {
              // Network-error code is excluded; native grant also requires validated internet.
              networkFailure = error.code == 2;
              if (_watching && valid() && !networkFailure) {
                technicalFailure = true;
                // One further attempt only for quick internal/no-fill errors.
                _retryableLoadFailure = (error.code == 0 || error.code == 3) &&
                    loadClock.elapsedMilliseconds <= 5000;
              }
              _logResponse(error.responseInfo, loadClock.elapsedMilliseconds, 'SDK load failed');
              _failure('Ad unavailable (${error.code}).', 'Load error ${error.domain}/${error.code}');
              loaded.complete(null);
            }
          },
        )).catchError((Object error) {
          if (!loaded.isCompleted) {
            loaded.complete(null);
          }
        }));
      candidate = await loaded.future.timeout(const Duration(seconds: 30), onTimeout: () {
        if (!loaded.isCompleted) {
          if (_watching && valid()) technicalFailure = true;
          _logResponse(null, loadClock.elapsedMilliseconds, 'SDK load timed out');
          _failure('Ad loading timed out.', 'SDK load exceeded 30 seconds');
          loaded.complete(null);
        }
        return null;
      });
      if (candidate == null) {
        // A disconnected radio is not a failed ad auction. Keep the
        // already persisted 15s reservation, but do not add a 30–300s backoff.
        if (networkFailure || !await AdDelivery.validatedInternet()) {
          _offline();
        } else {
          await AdDelivery.reward.failed();
        }
        return;
      }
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
      if (requested) {
        if (!await AdDelivery.validatedInternet()) _offline();
        else await AdDelivery.reward.failed();
      }
    } finally {
      if (candidate != null) await candidate.dispose();
    }
  }

  static Future<bool> watch(bool Function() canShow, {Future<bool> Function()? beforeShow,
      required Future<bool> Function() onEarned}) async {
    lastFailure = null;
    technicalFailure = false;
    offlineFailure = false;
    _retryableLoadFailure = false;
    if (!available || !canShow() || _watching || _showing || !_foreground()) {
      _failure('Ad temporarily unavailable.', 'Watch entry gate rejected');
      return false;
    }
    _watching = true;
    final generation = ++_watchGeneration;
    bool valid() => generation == _watchGeneration && canShow();
    RewardedAd? ad;
    Future<bool>? grant;
    bool failedToShow = false;
    bool displayed = false;
    final watchClock = Stopwatch()..start();
    try {
      if (!await ConsentInformation.instance.canRequestAds()) return false;
      // Reuse any load started from the unlock dialog. A short remaining
      // cooldown is awaited only during this explicit, cancellable watch
      // session; long backoffs are still reported without new requests.
      final pending = _loading;
      if (pending != null) await pending;
      if (!await _awaitInternet(valid)) { if (valid()) _offline(); return false; }
      offlineFailure = false;
      Future<bool> loadAfterGate(int maxWaitMs) async {
        final wait = await AdDelivery.reward.waitMs();
        if (wait == null || wait > maxWaitMs) return false;
        final deadline = Stopwatch()..start();
        while (deadline.elapsedMilliseconds < wait) {
          if (!valid() || !_foreground()) return false;
          await Future<void>.delayed(Duration(milliseconds:
            math.min(250, wait - deadline.elapsedMilliseconds).clamp(1, 250).toInt()));
        }
        if (!valid() || !_foreground()) return false;
        if (!await AdDelivery.validatedInternet()) {
          if (valid()) _offline();
          return false;
        }
        if (!valid() || !_foreground()) return false;
        await preload(valid);
        return _fresh;
      }

      // Count a pending warm load that fails during this tap as the first
      // attempt. Preserve the courtesy pass after genuine terminal failures.
      if (!_fresh && !technicalFailure && valid() && _foreground()) {
        await loadAfterGate(10000);
      }
      if (!_fresh && technicalFailure && _retryableLoadFailure &&
          watchClock.elapsedMilliseconds <= 15000 && valid() && _foreground()) {
        _retryableLoadFailure = false;
        await loadAfterGate(10000);
      }
      if (!_fresh || _showing || !valid() || !_foreground()) {
        if (lastFailure == null) _failure('Ad not ready. Please try again.', 'No fresh ad or session cancelled');
        return false;
      }
      if (!await ConsentInformation.instance.canRequestAds() || !valid() || !_fresh || _showing || !_foreground()) return false;
      if (!await AdDelivery.validatedInternet()) { if (valid()) _offline(); return false; }
      if (!valid()) return false;
      if (beforeShow != null && !await beforeShow()) return false;
      if (!valid() || !_fresh || _showing || !_foreground()) return false;
      if (!await ConsentInformation.instance.canRequestAds() || !valid() || !_fresh || _showing || !_foreground()) return false;
      if (!await AdDelivery.validatedInternet()) { if (valid()) _offline(); return false; }
      if (!valid() || !_fresh || !_foreground()) return false;
      ad = _cached;
      _cached = null;
      _cachedAt = null;
      _cacheAge..stop()..reset();
      _cacheExpiry?.cancel();
      _cacheExpiry = null;
      if (ad == null) return false;
      technicalFailure = false;
      _showing = true;
      final dismissed = Completer<void>();
      final rewardArrived = Completer<void>();
      ad.fullScreenContentCallback = FullScreenContentCallback<RewardedAd>(
        onAdShowedFullScreenContent: (_) {
          displayed = true;
          technicalFailure = false;
          debugPrint('[Rewarded ad] Fullscreen displayed');
        },
        onAdImpression: (_) => debugPrint('[Rewarded ad] Impression recorded'),
        onAdDismissedFullScreenContent: (_) {
          technicalFailure = false;
          if (!dismissed.isCompleted) dismissed.complete();
        },
        onAdFailedToShowFullScreenContent: (_, error) {
          _failure('Ad could not open (${error.code}).', 'Show error ${error.domain}/${error.code}');
          failedToShow = true;
          technicalFailure = !displayed && grant == null && valid();
          if (!dismissed.isCompleted) dismissed.complete();
        },
      );
      // The official reward callback alone earns time. Persist immediately
      // (once), rather than relying on dismissal order or an ad click.
      await ad.show(onUserEarnedReward: (_, reward) {
        technicalFailure = false;
        grant ??= Future<bool>.sync(onEarned).catchError((Object _) => false);
        if (!rewardArrived.isCompleted) rewardArrived.complete();
      });
      await dismissed.future;
      if (failedToShow) {
        if (!await AdDelivery.validatedInternet()) _offline();
        else await AdDelivery.reward.failed();
      }
      // Some mediated SDKs deliver the reward just after dismissal.
      if (grant == null && !failedToShow) {
        await rewardArrived.future.timeout(const Duration(seconds: 3), onTimeout: () {});
      }
      final granted = await (grant ?? Future<bool>.value(false));
      if (!granted && lastFailure == null) {
        _failure(grant == null ? 'Ad not completed.' : 'Premium reward could not be saved.', grant == null ? 'Reward callback missing' : 'Reward persistence rejected');
      }
      return granted;
    } catch (_) {
      if (grant != null) return await grant!;
      if (ad != null && !failedToShow) {
        if (!await AdDelivery.validatedInternet()) _offline();
        else await AdDelivery.reward.failed();
      }
      return false;
    } finally {
      if (!valid() || !_foreground() || displayed || grant != null) technicalFailure = false;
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
  const PremiumAccessStatus({super.key, required this.expires, required this.metal, this.subscribed = false, this.complimentary = false});
  final DateTime expires;
  final bool metal, subscribed, complimentary;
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
        Flexible(child: Text(widget.subscribed ? (widget.complimentary ? 'Complimentary Premium · Ad-free' : 'Premium Member · Ad-free')
            : 'Premium Access · ${premiumRemaining(widget.expires)}',
          maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: color))),
      ],
    ) : const SizedBox.shrink()));
  }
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
    this.subscribed = false, this.complimentary = false, this.paidActive, this.paidPlan,
    this.paidExpiry, this.onManage});
  final PremiumAppearance initial;
  final DateTime expires;
  final int rewardCount;
  final Future<DateTime?> Function() onExtend;
  final bool subscribed, complimentary;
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
        child: OrchidPanel(selected: selected, margin: EdgeInsets.zero, radius: 11,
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
    final remainingLabel = paid ? (widget.complimentary ? 'Complimentary Premium' : 'Premium Member') : active ? premiumRemaining(expires).replaceFirst(' remaining', '') : 'Expired';
    final periodEnd = widget.paidExpiry?.call();
    final paidDetail = widget.complimentary ? 'Complimentary access · Ad-free' : periodEnd == null ? 'Subscription active · Ad-free'
      : '${widget.paidPlan?.call() ?? 'Subscription'} · Period ends ${MaterialLocalizations.of(context).formatMediumDate(periodEnd)}';
    return PopScope(canPop: !loading, child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(mainAxisSize: MainAxisSize.max, children: [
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
              Expanded(child: SingleChildScrollView(child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (active && !paid) Container(
                  margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    gradient: _palette.panelGradient,
                    borderRadius: BorderRadius.circular(12),
                    border: const OrchidCopperBorder()),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(rewardCount == 0 ? 'UNLOCK FULL PREMIUM PASS' : 'EXTEND PREMIUM ACCESS', style: TextStyle(
                          color: _accent, fontSize: 11, letterSpacing: .7,
                          fontWeight: FontWeight.w800, fontStyle: FontStyle.normal)),
                        const SizedBox(height: 4),
                        Text(limitReached ? 'Extension limit reached' : rewardCount == 0 ? '${PremiumReward.hoursPerAd}-Hour Pass' : '${PremiumReward.hoursPerAd} More Hours',
                          style: TextStyle(color: _accent, fontSize: 22,
                            fontWeight: FontWeight.w800, fontStyle: FontStyle.normal)),
                      ])),
                      Icon(limitReached ? Icons.check_circle_outline : Icons.schedule,
                        size: 28, color: _accent),
                    ]),
                    const SizedBox(height: 7),
                    Text(limitReached ? 'All extensions used. Enjoy your remaining access. A new cycle starts after expiry.'
                      : rewardCount == 0 ? 'Watch an optional ad to replace your complimentary pass with ${PremiumReward.hoursPerAd} hours of Premium access.' : 'Watch an optional rewarded ad session to extend your Premium access by ${PremiumReward.hoursPerAd} hours. May include two videos.',
                      style: TextStyle(color: _ink, fontSize: 13, height: 1.4,
                        fontStyle: FontStyle.normal)),
                    if (!limitReached) ...[
                      const SizedBox(height: 6),
                      Text(rewardCount == 0 ? 'Complimentary access · Banner ads remain.' : '${PremiumReward.maxAds - rewardCount} ${PremiumReward.maxAds - rewardCount == 1 ? 'extension' : 'extensions'} remaining · Up to ${PremiumReward.maxHours} hours per access period. Banner ads remain.',
                        style: TextStyle(color: _muted, fontSize: 12,
                          height: 1.35, fontStyle: FontStyle.normal)),
                    ],
                    const SizedBox(height: 10),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(9),
                        border: OrchidCopperBorder(side: BorderSide(color: loading || limitReached
                          ? _palette.line.withValues(alpha: .55) : _accent)),
                        gradient: loading || limitReached ? _palette.panelGradient : _palette.actionGradient),
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.transparent,
                          disabledBackgroundColor: Colors.transparent,
                          foregroundColor: _palette.onPrimary,
                          disabledForegroundColor: _muted,
                          shadowColor: Colors.transparent,
                          minimumSize: const Size(0, 46),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          textStyle: const TextStyle(fontSize: 15,
                            fontWeight: FontWeight.w900, fontStyle: FontStyle.normal),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9))),
                        onPressed: loading || limitReached ? null : extend,
                        child: loading
                          ? Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                              SizedBox(width: 16, height: 16, child: CircularProgressIndicator(
                                strokeWidth: 2, color: _muted)),
                              const SizedBox(width: 8),
                              const Flexible(child: Text('Loading ad…', textAlign: TextAlign.center)),
                            ])
                          : Text(limitReached ? 'All rewards used' : rewardCount == 0 ? 'Watch Ad & Unlock' : 'Watch Ad & Extend Access',
                              textAlign: TextAlign.center),
                      ),
                    ),
                  ]),
                ),
                ClipRRect(borderRadius: BorderRadius.circular(14), child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: const OrchidCopperBorder(),
                    borderRadius: BorderRadius.circular(14),
                    gradient: LinearGradient(
                    begin: Alignment.topLeft, end: Alignment.bottomRight,
                    colors: [_palette.panelAlt, _palette.panel, _palette.surface])),
                  child: Padding(padding: const EdgeInsets.all(16), child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(paid ? (widget.complimentary ? '● COMPLIMENTARY ACCESS' : '● SUBSCRIPTION ACTIVE') : active ? (rewardCount == 0 ? '● COMPLIMENTARY ACCESS' : '● PREMIUM ACTIVE') : 'PREMIUM EXPIRED',
                          style: TextStyle(color: _accent, fontSize: 10,
                            letterSpacing: 1.3, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 6),
                        Text(remainingLabel, style: TextStyle(color: _ink,
                          fontSize: paid ? 24 : 30, fontWeight: FontWeight.w800, height: 1.15)),
                        Text(paid ? paidDetail : 'Premium access remaining', style: TextStyle(color: _muted, fontSize: 11)),
                        const SizedBox(height: 12),
                        if (!paid) ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(
                          value: fraction, minHeight: 4, color: _accent,
                          backgroundColor: _palette.line)),
                        if (paid && !widget.complimentary) TextButton(onPressed: widget.onManage,
                          child: Text('Manage subscription', style: TextStyle(color: _accent))),
                        const SizedBox(height: 9),
                        Wrap(spacing: 12, runSpacing: 4, children: [
                          for (final name in const ['Pitch', 'Speed', 'EQ', 'Themes'])
                            Text('✓ $name', style: TextStyle(color: _muted, fontSize: 11)),
                        ]),
                      ])),
                )),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft, end: Alignment.bottomRight,
                      colors: [Color(0xff234943), Color(0xff1a3633), Color(0xff192e2d)],
                      stops: [0, .55, 1]),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xff4c9c91))),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                      const Icon(Icons.tune_rounded, color: Color(0xffa2ead9), size: 18),
                      const SizedBox(width: 6),
                      Expanded(child: Text('To Access Premium Audio Tools',
                        style: TextStyle(color: const Color(0xffa2ead9), fontSize: 14,
                          fontWeight: FontWeight.w700, fontStyle: FontStyle.normal))),
                    ]),
                    const SizedBox(height: 4),
                    Text.rich(TextSpan(
                      text: 'Long-press a loaded pad to access ',
                      children: const [
                        TextSpan(text: 'Pitch, Speed & EQ.',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      ],
                    ), style: const TextStyle(color: Color(0xffe2f0ed), fontSize: 13, height: 1.3,
                      fontStyle: FontStyle.normal)),
                  ]),
                ),
                const SizedBox(height: 15),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft, end: Alignment.bottomRight,
                      colors: [_palette.panel, _palette.surface]),
                    borderRadius: BorderRadius.circular(14),
                    border: const OrchidCopperBorder()),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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
                  ]),
                ),

              ]))),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: loading ? null : () => Navigator.pop(context),
                  style: OutlinedButton.styleFrom(foregroundColor: _muted, minimumSize: const Size(0, 46),
                    shape: OrchidCopperShape(borderRadius: BorderRadius.circular(10))),
                  child: const Text('Cancel'))),
                const SizedBox(width: 9),
                Expanded(flex: 2, child: OrchidAction(
                  onPressed: loading || !active || !PremiumAppearance.exclusiveSkins.contains(skin) ?
                    null : () => Navigator.pop(context, PremiumAppearance(skin)),
                  label: 'Apply Theme')),
              ]),
            ]),
    ));
  }
}

class PadEffectsDialog extends StatefulWidget {
  const PadEffectsDialog({super.key, required this.initial, this.onChanged,
    this.live = false, this.onRestart, this.canExtend, this.onExtend});
  final bool Function()? canExtend;
  final Future<DateTime?> Function()? onExtend;
  final PadEffects initial;
  final ValueChanged<PadEffects>? onChanged;
  final Future<void> Function(PadEffects)? onRestart;
  final bool live;
  @override State<PadEffectsDialog> createState() => _PadEffectsDialogState();
}
class _PadEffectsDialogState extends State<PadEffectsDialog> {
  late double pitch = widget.initial.pitch, speed = widget.initial.speed;
  late List<double> gains = widget.initial.gains;
  PadEffects get current => PadEffects.withGains(pitch: pitch, speed: speed, gains: gains);
  String _bandLabel(int band) {
    final hz = PadEffects.frequencies[band];
    return hz < 1000 ? '$hz' : '${hz / 1000 == hz ~/ 1000 ? hz ~/ 1000 : hz / 1000}k';
  }

  String _bandName(int band) {
    final hz = PadEffects.frequencies[band];
    return hz < 1000 ? '$hz Hz' : '${_bandLabel(band)}Hz';
  }

  void _changeBand(int band, double value) => changeEffects(() => gains[band] = value);
  bool restarting = false, extending = false;
  Future<DateTime?> _extendAccess() async {
    if (restarting || extending || widget.onExtend == null || !(widget.canExtend?.call() ?? false)) return null;
    setState(() => extending = true);
    try { return await widget.onExtend!(); }
    finally { if (mounted) setState(() => extending = false); }
  }
  Future<void> restart() async {
    if (restarting || extending || widget.onRestart == null) return;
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
    if (restarting || extending) return;
    setState(change);
    widget.onChanged?.call(current);
  }
  // Match the copper secondary design independently of the board skin.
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
      decoration: _palette.panelDecoration(radius: 13),
      child: child,
    );

  Widget _readout(double value, String unit, {double size = 15}) =>
    Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: _palette.panelAlt, borderRadius: BorderRadius.circular(6),
        border: OrchidCopperBorder(side: BorderSide(color: _border, width: 1.2)),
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
      // Restart temporarily locks edits, but the hardware look must not flash
      // dark or change its colour while the sound prepares.
      disabledActiveTrackColor: fader ? _border : _accent,
      disabledInactiveTrackColor: _border,
      thumbColor: _accent,
      disabledThumbColor: _accent,
      overlayColor: _accent.withAlpha(34),
      thumbShape: fader ? const _EffectsFaderThumb() : const RoundSliderThumbShape(
        enabledThumbRadius: 8, disabledThumbRadius: 8, elevation: 3),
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
          onChanged: restarting || extending ? null : change,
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
        disabledForegroundColor: _accent,
        backgroundColor: _palette.panelAlt,
        disabledBackgroundColor: _palette.panelAlt,
        side: BorderSide(color: _border),
        minimumSize: const Size(0, 52),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        shape: OrchidCopperShape(borderRadius: BorderRadius.circular(11)),
      ),
      onPressed: restarting || extending ? null : restart,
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
          border: OrchidCopperBorder(side: BorderSide(color: _border, width: 1.2)),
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
                      border: OrchidCopperBorder(side: BorderSide(color: _border, width: 1.2)),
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
                          onChanged: restarting || extending ? null : change,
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

  // Compact hardware-style vertical sliders with a shared dB scale.
  // On phones too narrow for all seven touch targets, use two balanced rows.
  Widget _eqFader(BuildContext context, int band) {
    final value = gains[band];
    return Expanded(child: Column(children: [
      FittedBox(fit: BoxFit.scaleDown, child: Text(_bandLabel(band),
        maxLines: 1, style: _type(12, weight: FontWeight.w800))),
      const SizedBox(height: 5),
      FittedBox(fit: BoxFit.scaleDown, child: Text('${value > 0 ? '+' : ''}${value.toStringAsFixed(1)}',
        maxLines: 1, style: _type(11, color: _accent, numeric: true, weight: FontWeight.w700))),
      const SizedBox(height: 4),
      SizedBox(height: 144, child: Stack(alignment: Alignment.center, children: [
        IgnorePointer(child: Container(
          width: 10, height: 112,
          decoration: BoxDecoration(
            color: _palette.panelAlt, borderRadius: BorderRadius.circular(5),
            border: OrchidCopperBorder(side: BorderSide(color: _border, width: 1.2)),
          ),
        )),
        IgnorePointer(child: Container(width: 29, height: 1, color: _accent)),
        SizedBox(width: 48, height: 144, child: Directionality(
          textDirection: TextDirection.ltr,
          child: RotatedBox(quarterTurns: 3,
            child: SliderTheme(data: _sliderStyle(context, fader: true),
              child: Slider(
                value: value, min: -9, max: 9,
                semanticFormatterCallback: (v) => '${_bandName(band)}, ${_formatted(v, 'dB')}',
                // Keep half-dB steps without animating between discrete ticks.
                onChanged: restarting || extending ? null : (v) {
                  final next = (v * 2).round() / 2;
                  if (next != gains[band]) _changeBand(band, next);
                },
              ),
            ),
          ),
        )),
      ])),
    ]));
  }

  Widget _equalizer(BuildContext context) => _panel(
    padding: const EdgeInsets.all(10),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Icon(Icons.graphic_eq_rounded, color: _accent, size: 20),
        const SizedBox(width: 7),
        Expanded(child: Text('7-band EQ', style: _type(16, weight: FontWeight.w800))),
        Text('±9 dB', style: _type(12, color: _muted, numeric: true)),
      ]),
      const SizedBox(height: 5),
      Text('Frequency (Hz)', style: _type(11, color: _muted)),
      const SizedBox(height: 8),
      LayoutBuilder(builder: (context, limits) {
        // One bank of seven. Only exceptionally narrow windows or enlarged
        // text need sideways scrolling to keep the handles usable.
        final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
        final width = math.max(limits.maxWidth, math.max(34.0, 29.0 * scale) * gains.length);
        final row = SizedBox(width: width, child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [for (var i = 0; i < gains.length; i++) _eqFader(context, i)],
        ));
        if (width <= limits.maxWidth) return row;
        return SingleChildScrollView(scrollDirection: Axis.horizontal, child: row);
      }),
    ]),
  );

  Widget _preset(String name, IconData icon, VoidCallback action) =>
    OutlinedButton.icon(
      onPressed: restarting || extending ? null : () => changeEffects(action),
      style: OutlinedButton.styleFrom(
        foregroundColor: _accent, disabledForegroundColor: _accent,
        backgroundColor: _surface, disabledBackgroundColor: _surface,
        side: BorderSide(color: _border),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
        minimumSize: const Size(0, 40),
        shape: OrchidCopperShape(borderRadius: BorderRadius.circular(8)),
      ),
      icon: Icon(icon, size: 16),
      label: Text(name, style: _type(12, color: _ink,
        weight: FontWeight.w600)),
    );

  Widget _actions() => Row(children: [
    Expanded(child: OutlinedButton(
      onPressed: () => Navigator.pop(context),
      style: OutlinedButton.styleFrom(
        foregroundColor: _muted, minimumSize: const Size(0, 48),
        side: BorderSide(color: _border),
        shape: OrchidCopperShape(borderRadius: BorderRadius.circular(10)),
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
          shape: OrchidCopperShape(borderRadius: BorderRadius.circular(10)),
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
      shape: OrchidCopperShape(borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: _border, width: 1.3)),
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
                    border: OrchidCopperBorder(side: BorderSide(color: _border, width: 1.2)),
                  ),
                  child: Icon(Icons.tune_rounded, color: _accent, size: 23),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text('Pitch, Speed & EQ',
                  style: _type(22, weight: FontWeight.w800, height: 1.1))),
              ]),
              const SizedBox(height: 13),
              if (widget.canExtend != null && widget.onExtend != null)
                _EffectsExtensionStrip(eligible: widget.canExtend!, onExtend: _extendAccess,
                  blocked: restarting),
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
                    _preset('Dialogue EQ', Icons.graphic_eq_rounded, () { gains = [-1.0, -1.0, -1.0, 1.0, 3.0, 2.0, 0.0]; }),
                    _preset('Reset', Icons.restart_alt_rounded,
                      () { pitch = 0; speed = 1; gains = List<double>.filled(7, 0); }),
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

// A single subtle teal sweep, limited to the extension button background.
// No ad request is made by the animation or by opening the effects editor.
class _EffectsExtensionStrip extends StatefulWidget {
  const _EffectsExtensionStrip({required this.eligible, required this.onExtend, required this.blocked});
  final bool Function() eligible;
  final Future<DateTime?> Function() onExtend;
  final bool blocked;
  @override State<_EffectsExtensionStrip> createState() => _EffectsExtensionStripState();
}
class _EffectsExtensionStripState extends State<_EffectsExtensionStrip>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _sweep = AnimationController(vsync: this,
    duration: const Duration(seconds: 5));
  Timer? _poll;
  bool _visible = false, _busy = false, _routeVisible = false, _foreground = true;
  String? _feedback;
  @override void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _visible = widget.eligible();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    _poll = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_foreground || _busy) return;
      final next = widget.eligible();
      if (next != _visible) {
        setState(() => _visible = next);
        _syncAnimation();
      }
    });
  }
  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _routeVisible = TickerMode.of(context) && (ModalRoute.of(context)?.isCurrent ?? true) &&
        !MediaQuery.of(context).disableAnimations;
    _syncAnimation();
  }
  @override void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncAnimation();
  }
  void _syncAnimation() {
    if (_visible && !_busy && _foreground && _routeVisible) {
      if (!_sweep.isAnimating) _sweep.repeat();
    } else if (_sweep.isAnimating) {
      _sweep.stop();
    }
  }
  Future<void> _tap() async {
    if (_busy || widget.blocked || !widget.eligible()) return;
    setState(() { _busy = true; _feedback = null; });
    _syncAnimation();
    DateTime? result;
    try {
      if (!await AdDelivery.validatedInternet()) {
        if (mounted) _feedback = 'Connect to the internet to watch an ad.';
        return;
      }
      if (!mounted || !widget.eligible() || ModalRoute.of(context)?.isCurrent != true) return;
      result = await widget.onExtend();
      if (mounted) _feedback = result != null ? 'Premium extended.' :
          'Extension not completed. Existing access remains.';
    } catch (_) {
      if (mounted) _feedback = 'Extension unavailable. Existing access remains.';
    } finally {
      if (mounted) {
        setState(() { _busy = false; _visible = widget.eligible(); });
        _syncAnimation();
      }
    }
  }
  @override void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _sweep.dispose();
    super.dispose();
  }
  @override Widget build(BuildContext context) {
    if (!_visible && !_busy) return const SizedBox.shrink();
    const teal = Color(0xff8edbc5);
    return Padding(padding: const EdgeInsets.only(bottom: 10), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Material(color: const Color(0xff193632), borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias, child: Stack(children: [
            Positioned.fill(child: IgnorePointer(child: RepaintBoundary(
              child: CustomPaint(painter: _EffectsExtensionSweep(_sweep))))),
            InkWell(onTap: _busy || widget.blocked ? null : _tap,
              child: Container(
                constraints: const BoxConstraints(minHeight: 54),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xff427b6e))),
                child: Row(children: [
                  if (_busy)
                    const SizedBox(width: 21, height: 21, child: CircularProgressIndicator(
                      strokeWidth: 2, color: teal))
                  else const Icon(Icons.timer_outlined, size: 22, color: teal),
                  const SizedBox(width: 9),
                  const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Need more time?', style: TextStyle(fontFamily: 'Roboto',
                        fontStyle: FontStyle.normal, fontSize: 13, fontWeight: FontWeight.w600,
                        color: Color(0xffa9e9d7), height: 1.2)),
                      SizedBox(height: 3),
                      Text('Extend by 2h per ad in Settings · Up to 8h',
                        style: TextStyle(fontFamily: 'Roboto', fontStyle: FontStyle.normal,
                          fontSize: 11, color: Color(0xffc0dcd4), height: 1.35)),
                    ])),
                  const SizedBox(width: 4),
                  const Icon(Icons.chevron_right_rounded, size: 21, color: teal),
                ]))),
          ])),
        if (_busy || _feedback != null)
          Padding(padding: const EdgeInsets.only(top: 5, left: 2, right: 2),
            child: Text(_busy ? 'Loading rewarded ad…' : _feedback!,
              style: const TextStyle(fontFamily: 'Roboto', fontSize: 11,
                fontStyle: FontStyle.normal, color: Color(0xffc0dcd4)))),
      ]));
  }
}
class _EffectsExtensionSweep extends CustomPainter {
  _EffectsExtensionSweep(this.sweep) : super(repaint: sweep);
  final Animation<double> sweep;
  @override void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final phase = ((sweep.value - .15) / .55).clamp(0.0, 1.0).toDouble();
    final center = size.width * (-.6 + 2.2 * Curves.easeInOut.transform(phase));
    final reflection = Rect.fromLTWH(center - size.width * .35, 0,
      size.width * .7, size.height);
    final shader = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0x007df0c7), Color(0x097df0c7), Color(0x247df0c7),
        Color(0x097df0c7), Color(0x007df0c7)],
      stops: [0, .28, .5, .72, 1]).createShader(reflection);
    canvas.drawRect(rect, Paint()..shader = shader);
  }
  @override bool shouldRepaint(covariant _EffectsExtensionSweep oldDelegate) => oldDelegate.sweep != sweep;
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
    // The physical fader cap retains its metal finish during the brief
    // restart lock, just like a real mixer knob.
    const metal = LinearGradient(
      begin: Alignment.centerLeft, end: Alignment.centerRight,
      colors: [Color(0xff73767a), Color(0xffe9e8e3), Color(0xff939497)],
      stops: const [0, .46, 1],
    );
    canvas.drawRRect(cap, Paint()..shader = metal.createShader(rect));
    canvas.drawRRect(cap, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = const Color(0xff111214));
    // The copper reference stripe marks the exact gain value.
    canvas.drawLine(Offset(center.dx, rect.top + 4), Offset(center.dx, rect.bottom - 4),
      Paint()
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = const Color(0xff94532d));
  }
}
