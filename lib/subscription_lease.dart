import 'dart:math' as math;

// A server-confirmed period is bounded by both the actual expiry and a short
// offline lease. Re-reading the same SDK cache cannot renew the lease.
class SubscriptionLease {
  static const maxOfflineMs = 6 * 60 * 60 * 1000;
  static const maxInitialCacheAgeMs = 2 * 60 * 1000;
  int? _lastRequest;
  int _deadline = 0;
  bool get hasSnapshot => _lastRequest != null;
  bool active(int elapsed) => elapsed < _deadline;
  int remaining(int elapsed) => math.max(0, _deadline - elapsed);

  // An older asynchronous result must not overwrite a newer server result.
  bool accept({required int requestMs, required int wallMs,
      required int elapsedMs, required int? expiresMs}) {
    final old = _lastRequest;
    if (old != null && requestMs < old) return false;
    final age = wallMs - requestMs;
    // On a cold start, demand a recent response, not an old persisted flag.
    if (age < -maxInitialCacheAgeMs ||
        (old == null && age > maxInitialCacheAgeMs)) return false;
    final int duration = expiresMs == null ? 0 :
        math.max(0, math.min(expiresMs - requestMs, maxOfflineMs) - math.max(age, 0)).toInt();
    final nextDeadline = elapsedMs + duration;
    _deadline = old == requestMs ? math.min(_deadline, nextDeadline) : nextDeadline;
    _lastRequest = requestMs;
    return true;
  }
  // Never trust a failed cryptographic verification.
  void revoke() => _deadline = 0;
}
