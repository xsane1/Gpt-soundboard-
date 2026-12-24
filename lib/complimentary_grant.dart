import 'dart:math' as math;

class ComplimentaryGrant {
  static const entitlement = 'soundboardx_review_access';
  static const maxLeaseMs = 15 * 60 * 1000;
  static final codePattern = RegExp(r'^sx-review-[0-9a-f]{32}$');
  /// Accept only the separate unlinked entitlement on the exact customer.
  /// A null expiration denotes a lifetime promotional grant. The local lease
  /// is always bounded, and is never saved to disk.
  static int grantDuration(Object? value, String code) {
    if (value is! Map) return 0;
    final now = value['request_date_ms'];
    final subscriber = value['subscriber'];
    if (now is! int || now <= 0 || subscriber is! Map ||
        subscriber['original_app_user_id'] != code) return 0;
    final grants = subscriber['entitlements'];
    if (grants is! Map) return 0;
    final grant = grants[entitlement];
    if (grant is! Map || !grant.containsKey('expires_date')) return 0;
    final expiry = grant['expires_date'];
    if (expiry == null) return maxLeaseMs;
    if (expiry is! String) return 0;
    final date = DateTime.tryParse(expiry);
    if (date == null) return 0;
    return math.max(0, math.min(maxLeaseMs, date.millisecondsSinceEpoch - now)).toInt();
  }

}
