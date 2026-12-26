import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';

// Never wait for telemetry in an ad, audio or entitlement callback.
// Native collection is disabled until the user opts in.
class RewardAnalytics {
  static const _channel = MethodChannel('soundboard/reward_analytics');
  static bool _enabled = false;
  static Future<bool> readEnabled() async {
    if (!Platform.isAndroid) return false;
    try { _enabled = await _channel.invokeMethod<bool>('enabled') == true; }
    catch (_) { _enabled = false; }
    return _enabled;
  }

  static Future<bool> setEnabled(bool enabled) async {
    if (!Platform.isAndroid) return false;
    if (!enabled) _enabled = false;
    try {
      final saved = await _channel.invokeMethod<bool>('setEnabled', enabled) == true;
      if (saved) _enabled = enabled;
      return saved;
    } catch (_) { return false; }
  }

  static void log(String event, {String? source, int? code}) {
    if (!_enabled || !Platform.isAndroid) return;
    unawaited(_send(event, source, code));
  }

  static Future<void> _send(String event, String? source, int? code) async {
    try {
      await _channel.invokeMethod<void>('event', <String, Object>{
        'name': event, if (source != null) 'source': source,
        if (code != null) 'code': code,
      });
    } catch (_) {} // Diagnostics must never affect the user's reward.
  }
}
