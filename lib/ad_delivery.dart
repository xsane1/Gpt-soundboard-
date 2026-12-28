import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:shared_preferences/shared_preferences.dart';

// One request budget per ad FORMAT for this installation, not per page.
// Android's monotonic elapsed time survives force-close. After a reboot,
// conservatively wait the original cooldown from boot (no wall-clock edits
// can manufacture an early request). Record reservation before calling SDK.
class AdRequestGate {
  AdRequestGate(this._format, this._gapMs, this._failureDelaysMs);
  final String _format;
  final int _gapMs;
  final List<int> _failureDelaysMs;
  static const _channel = MethodChannel('audioxpert/soundboard_support');
  Future<void> _tail = Future<void>.value();

  String get _key => 'ad_request_gate_v1_$_format';

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<({SharedPreferences prefs, int boot, int now, int remaining, int failures})> _read() async {
    final prefs = await SharedPreferences.getInstance();
    final clock = await _channel.invokeMapMethod<String, dynamic>('getPremiumClock')
        .timeout(const Duration(seconds: 2));
    final boot = clock?['boot'], now = clock?['elapsed'];
    if (boot is! int || now is! int || boot < 0 || now < 0) {
      throw StateError('Monotonic ad clock unavailable');
    }
    final raw = prefs.getString(_key);
    final values = raw?.split(':').map(int.tryParse).toList();
    int remaining = 0, failures = 0;
    if (values != null && values.length == 4 && values.every((v) => v != null)) {
      final savedBoot = values[0]!, deadline = values[1]!, duration = values[2]!;
      if (savedBoot >= 0 && deadline >= 0 && duration >= 0 && duration <= 300000) {
        // Shorten legacy multi-minute penalties after upgrading without
        // bypassing the minimum fresh-request interval.
        final cap = math.max(_gapMs, _failureDelaysMs.last);
        final effective = math.min(duration, cap);
        remaining = ((savedBoot == boot ? deadline - duration + effective : effective) - now)
            .clamp(0, effective).toInt();
        failures = values[3]!.clamp(0, _failureDelaysMs.length).toInt();
      }
    }
    return (prefs: prefs, boot: boot, now: now, remaining: remaining, failures: failures);
  }

  Future<bool> _save(SharedPreferences prefs, int boot, int now, int delay, int failures) =>
      prefs.setString(_key, '$boot:${now + delay}:$delay:$failures');

  // Null means the budget could not be read. Don't issue unthrottled ads.
  Future<int?> waitMs() => _serial(() async {
    try { return (await _read()).remaining; }
    catch (_) { return null; }
  });

  Future<bool> reserve() => _serial(() async {
    try {
      final state = await _read();
      if (state.remaining > 0) return false;
      return await _save(state.prefs, state.boot, state.now, _gapMs, state.failures);
    } catch (_) { return false; }
  });

  Future<void> succeeded({bool extendFromDisplay = false}) => _serial(() async {
    try {
      final state = await _read();
      final delay = extendFromDisplay ? math.max(state.remaining, _gapMs) : state.remaining;
      await _save(state.prefs, state.boot, state.now, delay, 0);
    } catch (_) {}
  });

  Future<void> failed() => _serial(() async {
    try {
      final state = await _read();
      final failures = math.min(state.failures + 1, _failureDelaysMs.length);
      final delay = math.max(state.remaining, _failureDelaysMs[failures - 1]);
      await _save(state.prefs, state.boot, state.now, delay, failures);
    } catch (_) {}
  });
}

class AdDelivery {
  static const _networkChannel = MethodChannel('audioxpert/soundboard_support');
  // A radio reconnect is not necessarily usable internet yet.
  static Future<bool> validatedInternet() async {
    try {
      return await _networkChannel.invokeMethod<bool>('hasValidatedInternet')
          .timeout(const Duration(seconds: 2)) == true;
    } catch (_) { return false; }
  }

  // SDK manages refresh of an already visible banner. These limits apply
  // only to fresh requests/reopening an editor, not SDK-managed refreshes.
  // Keep the recommended 60s between fresh banner requests on quick
  // revisits. No additional failure penalty; the SDK owns visible refresh.
  static final banner = AdRequestGate('banner', 60000, const [0]);
  static final reward = AdRequestGate('reward', 10000, const [10000, 20000, 30000]);
  static Future<InitializationStatus>? _initialization;

  // Share the initialization across both ad formats. No ad load here, and
  // always check UMP before invoking the SDK.
  static Future<bool> initialize() async {
    try {
      if (!await ConsentInformation.instance.canRequestAds()) return false;
      final task = _initialization ??= MobileAds.instance.initialize();
      // Mediation initialization may take up to 30 seconds; leave callback margin.
      await task.timeout(const Duration(seconds: 35));
      return true;
    } on TimeoutException {
      // The SDK may still finish; don't restart initialization in parallel.
      return false;
    } catch (_) {
      _initialization = null;
      return false;
    }
  }
}
