import '../lib/subscription_lease.dart';

void check(bool ok, String label) {
  if (!ok) throw StateError(label);
  print('PASS: $label');
}
void main() {
  const server = 1000000000;
  const minute = 60000;
  final lease = SubscriptionLease();
  check(lease.accept(requestMs: server, wallMs: server,
      elapsedMs: 0, expiresMs: server + minute), 'verified period accepted');
  check(lease.active(minute - 1), 'access remains before expiry');
  check(!lease.active(minute), 'access ends at exact expiry');
  check(lease.accept(requestMs: server, wallMs: server - minute,
      elapsedMs: minute, expiresMs: server + minute), 'same cached response handled');
  check(!lease.active(minute), 'clock rollback and cache cannot renew expired access');
  check(lease.accept(requestMs: server + minute, wallMs: server + minute,
      elapsedMs: minute, expiresMs: server + 100000000), 'new verified renewal accepted');
  check(lease.remaining(minute) == SubscriptionLease.maxOfflineMs, 'offline lease bounded');
  check(!lease.accept(requestMs: server, wallMs: server + minute,
      elapsedMs: minute, expiresMs: null), 'older asynchronous response ignored');
  check(lease.active(minute), 'old response does not revoke newer status');
  check(lease.accept(requestMs: server + minute + 1, wallMs: server + minute + 1,
      elapsedMs: minute + 1, expiresMs: null), 'server inactive status accepted');
  check(!lease.active(minute + 1), 'revoked or expired membership locks immediately');
  final cold = SubscriptionLease();
  check(!cold.accept(requestMs: server, wallMs: server + 3 * minute,
      elapsedMs: 0, expiresMs: server + 10 * minute), 'stale cached data cannot unlock on cold start');
  check(!cold.accept(requestMs: server, wallMs: server - 3 * minute,
      elapsedMs: 0, expiresMs: server + minute), 'suspicious clock rollback cannot unlock on cold start');
  check(cold.accept(requestMs: server, wallMs: server, elapsedMs: 0,
      expiresMs: server + 100000000), 'recent verified period accepted');
  cold.revoke();
  check(!cold.active(0), 'failed signature revokes access');
  check(!cold.active(SubscriptionLease.maxOfflineMs), 'offline access cannot persist indefinitely');
}
