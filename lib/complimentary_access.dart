import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'complimentary_grant.dart';

/// A separate complimentary grant, never a Play purchase or SDK login.
class ComplimentaryAccess extends ChangeNotifier {
  ComplimentaryAccess(this._publicKey);
  final String _publicKey;
  final _clock = Stopwatch()..start();
  String? _code;
  int _deadline = 0, _nextCheck = 0, _nextAttempt = 0, _generation = 0;
  bool _busy = false, _disposed = false, _lastActive = false;
  bool get active => _clock.elapsedMilliseconds < _deadline;
  bool get busy => _busy;

  Future<int> _lookup(String code) async {
    // Documented public GET-or-create endpoint. Do not use Purchases.logIn:
    // it can alias a real customer's ID to the shared complimentary customer.
    // HTTPS transport authentication, not the paid SDK signature check.
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(Uri.https('api.revenuecat.com', '/v1/subscribers/$code'))
          .timeout(const Duration(seconds: 10));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_publicKey');
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache, no-store');
      final response = await request.close().timeout(const Duration(seconds: 12));
      if (response.statusCode == 201 || response.statusCode == 404) return 0;
      if (response.statusCode != 200) throw const FormatException('Lookup unavailable');
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 8))) {
        if (bytes.length + chunk.length > 262144) throw const FormatException('Response too large');
        bytes.addAll(chunk);
      }
      return ComplimentaryGrant.grantDuration(jsonDecode(utf8.decode(bytes)), code);
    } finally {
      client.close(force: true);
    }
  }

  Future<String?> activate(String input) async {
    final code = input.trim();
    if (_disposed || _busy) return 'Please wait for the current check.';
    if (!ComplimentaryGrant.codePattern.hasMatch(code)) return 'Enter a valid complimentary access code.';
    if (!_publicKey.startsWith('goog_')) return 'Access verification is unavailable.';
    if (_clock.elapsedMilliseconds < _nextAttempt) return 'Please wait 15 seconds and try again.';
    _nextAttempt = _clock.elapsedMilliseconds + 15000;
    return _verify(code, initial: true);
  }

  Future<String?> _verify(String code, {required bool initial}) async {
    if (_disposed || _busy) return 'Please wait for the current check.';
    _busy = true;
    final generation = _generation;
    final start = _clock.elapsedMilliseconds;
    try {
      final duration = await _lookup(code);
      if (_disposed || generation != _generation) return 'Access check cancelled.';
      final end = start + duration;
      if (duration <= 0 || end <= _clock.elapsedMilliseconds) {
        if (!initial || _code == code) { _code = null; _deadline = 0; }
        return 'No active complimentary grant for this code.';
      }
      _code = code;
      _deadline = end;
      _nextCheck = math.min(start + 5 * 60 * 1000, end);
      return null;
    } catch (_) {
      // A network failure does not renew an existing lease.
      _nextCheck = _clock.elapsedMilliseconds + 30000;
      return 'Access verification unavailable. Check your connection and try again.';
    } finally {
      _busy = false;
      if (!_disposed) { _lastActive = active; notifyListeners(); }
    }
  }

  void tick({required bool foreground}) {
    if (_disposed) return;
    if (_lastActive != active) { _lastActive = active; notifyListeners(); }
    if (foreground && _code != null && !_busy && _clock.elapsedMilliseconds >= _nextCheck) {
      unawaited(refresh());
    }
  }

  Future<void> refresh() async {
    final code = _code;
    if (!_disposed && code != null && !_busy) await _verify(code, initial: false);
  }

  void end() {
    _generation++;
    _code = null;
    _deadline = 0;
    _lastActive = false;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _code = null;
    _deadline = 0;
    super.dispose();
  }
}
