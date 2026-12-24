import '../lib/complimentary_grant.dart';

void main() {
  const code = 'sx-review-0123456789abcdef0123456789abcdef';
  const now = 1798156800000;
  Map<String, dynamic> response(Object? expiry, {String id = code, String entitlement = ComplimentaryGrant.entitlement}) => {
    'request_date_ms': now,
    'subscriber': {'original_app_user_id': id, 'entitlements': {entitlement: {'expires_date': expiry}}}
  };
  void check(bool ok, String label) { if (!ok) throw StateError(label); }
  int grant(Object? data) => ComplimentaryGrant.grantDuration(data, code);
  check(ComplimentaryGrant.codePattern.hasMatch(code), 'valid code format');
  check(!ComplimentaryGrant.codePattern.hasMatch('short'), 'reject malformed code');
  check(grant(response(null)) == ComplimentaryGrant.maxLeaseMs, 'bounded lifetime grant');
  check(grant(response(null, id: 'different')) == 0, 'reject wrong customer');
  check(grant(response(null, entitlement: 'soundboardx_premium')) == 0, 'reject paid grant');
  check(grant(response(DateTime.fromMillisecondsSinceEpoch(now-1, isUtc:true).toIso8601String())) == 0, 'expired');
  check(grant(response(DateTime.fromMillisecondsSinceEpoch(now+60000, isUtc:true).toIso8601String())) == 60000, 'finite expiry');
  check(grant(response(DateTime.fromMillisecondsSinceEpoch(now+86400000, isUtc:true).toIso8601String())) == ComplimentaryGrant.maxLeaseMs, 'cap finite grant');
  check(grant(response('invalid')) == 0, 'invalid expiry');
  check(grant({'subscriber':{}}) == 0, 'malformed response');
  final missingExpiry = response(null);
  (missingExpiry['subscriber']['entitlements'][ComplimentaryGrant.entitlement] as Map).clear();
  check(grant(missingExpiry) == 0, 'missing expiry field');
  print('Complimentary grant checks passed.');
}
