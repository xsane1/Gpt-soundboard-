import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';

// Display data comes only from a successful Google Play-backed verification.
class PremiumMembership {
  const PremiumMembership({required this.planId, required this.expiresAt,
    required this.autoRenew, required this.state});
  final String planId, state;
  final int expiresAt;
  final bool autoRenew;
  String get planName => planId == SubscriptionAccess.yearly ? 'Yearly membership' : 'Monthly membership';
  bool get gracePeriod => state == 'SUBSCRIPTION_STATE_IN_GRACE_PERIOD';
  DateTime get expiryLocal => DateTime.fromMillisecondsSinceEpoch(expiresAt);
  String get renewalLabel => gracePeriod ? 'Payment needs attention' : autoRenew ? 'Auto-renew on' : 'Auto-renew off';

  static PremiumMembership? fromServer(Map<String, dynamic>? data) {
    final plan = data?['basePlanId'];
    final expiry = data?['expiresAt'];
    final renew = data?['autoRenew'];
    final state = data?['state'];
    if (plan is! String || (plan != SubscriptionAccess.monthly && plan != SubscriptionAccess.yearly) ||
        expiry is! int || expiry <= 0 || renew is! bool || state is! String ||
        !const {'SUBSCRIPTION_STATE_ACTIVE','SUBSCRIPTION_STATE_IN_GRACE_PERIOD',
          'SUBSCRIPTION_STATE_CANCELED'}.contains(state)) return null;
    return PremiumMembership(planId: plan, expiresAt: expiry, autoRenew: renew, state: state);
  }
}

// A verified subscription is independent of temporary rewarded-ad access.
// Do not persist a mutable "isSubscribed" flag or trust a local purchase callback.
class SubscriptionAccess extends ChangeNotifier {
  static const productId = 'soundboardx_premium';
  static const monthly = 'monthly';
  static const yearly = 'yearly';
  static const _verifyUrl = String.fromEnvironment('SUBSCRIPTION_VERIFY_URL');
  static const _maxLease = Duration(hours: 6);
  static const _refreshInterval = Duration(minutes: 10);
  final _store = InAppPurchase.instance;
  final _clock = Stopwatch()..start();
  final plans = <String, GooglePlayProductDetails>{};
  StreamSubscription<List<PurchaseDetails>>? _updates;
  Timer? _periodic, _purchaseTimeout;
  int _validUntil = 0, _clockAnchor = 0, _lastExpiryRefresh = -60000;
  bool _everVerified = false, _nativeClockReady = false;
  PremiumMembership? _membership;
  bool _lastActive = false, _disposed = false, _again = false, _initialChecking = false;
  Future<void>? _refreshing;
  bool loadingPlans = false, checkingOwned = false, purchasing = false;
  String? status;

  static Uri? get endpoint {
    final uri = Uri.tryParse(_verifyUrl);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty &&
        uri.userInfo.isEmpty && uri.fragment.isEmpty && !uri.hasQuery &&
        uri.path == '/v1/subscriptions/verify' ? uri : null;
  }
  bool get configured => Platform.isAndroid && endpoint != null;
  int get _nowMs => _clockAnchor + _clock.elapsedMilliseconds;
  bool get active => _membership != null && _nowMs < _validUntil;
  PremiumMembership? get membership => active ? _membership : null;

  // Android elapsedRealtime includes deep sleep and cannot be lengthened by
  // changing the calendar clock. Keep a monotonic fallback for a transient
  // channel failure; on resume we synchronize before refreshing Play.
  Future<void> _syncDeviceClock() async {
    try {
      final info = await const MethodChannel('audioxpert/soundboard_support')
          .invokeMapMethod<String, dynamic>('getPremiumClock')
          .timeout(const Duration(seconds: 1));
      final elapsed = info?['elapsed'];
      if (elapsed is! int || elapsed < 0 || _disposed) return;
      final previous = _nowMs;
      if (!_nativeClockReady) {
        // A first synchronization changes the time coordinate, not the lease.
        if (_validUntil > 0) _validUntil += elapsed - previous;
        if (_lastExpiryRefresh >= 0) _lastExpiryRefresh += elapsed - previous;
        _clockAnchor = elapsed;
        _nativeClockReady = true;
      } else {
        _clockAnchor = math.max(previous, elapsed);
      }
      _clock..reset()..start();
      tick();
    } catch (_) {}
  }
  // Only the short initial Play lookup and an actual owned-purchase check can
  // temporarily suppress free ad requests. Ordinary rewards never call the backend.
  bool get adFree => active || _initialChecking || (checkingOwned && !_everVerified);
  void _emit() {
    if (_disposed) return;
    _lastActive = active;
    notifyListeners();
  }
  void tick() {
    final wasActive = _lastActive;
    final isActive = active;
    if (wasActive && !isActive) {
      status = 'Premium access ended or needs re-verification.';
      // Ads become eligible immediately. A failed/slow renewal check must
      // never hold an expired ad-free flag open.
      _emit();
    } else if (wasActive != isActive) {
      _emit();
    }
    if (_disposed || !configured || _refreshing != null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    final now = _nowMs;
    // Refresh near expiry, plus one prompt recheck when access ends. No
    // high-frequency polling or per-ad network verification.
    if ((wasActive && !isActive) || (isActive && _validUntil - now <= 30000 &&
        now - _lastExpiryRefresh >= 30000)) {
      _lastExpiryRefresh = now;
      unawaited(refresh());
    }
  }
  void start() {
    if (!configured || _updates != null) return;
    _updates = _store.purchaseStream.listen(_onPurchases, onError: (Object _) {
      purchasing = false;
      status = 'Google Play purchase connection unavailable.';
      _emit();
    });
    _initialChecking = true;
    unawaited(refresh());
    _periodic = Timer.periodic(_refreshInterval, (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(refresh());
      }
    });
  }
  void _onPurchases(List<PurchaseDetails> purchases) {
    for (final p in purchases.where((p) => p.productID == productId)) {
      if (p.status == PurchaseStatus.pending) {
        purchasing = false;
        status = 'Payment pending. Premium starts only after confirmation.';
        _emit();
      } else if (p.status == PurchaseStatus.purchased || p.status == PurchaseStatus.restored) {
        purchasing = false;
        status = 'Verifying your subscription…';
        _emit();
        // Query the purchases owned by the current Play account; a local callback
        // alone is not sufficient to unlock or acknowledge a purchase.
        unawaited(refresh(again: true));
        // Billing may need a moment to update queryPastPurchases after checkout.
        unawaited(Future<void>.delayed(const Duration(seconds: 3), () {
          if (!_disposed && !active) unawaited(refresh(again: true));
        }));
      } else {
        purchasing = false;
        status = p.status == PurchaseStatus.canceled ? 'Purchase cancelled.' : 'Purchase could not be completed.';
        _emit();
      }
    }
  }

  Future<void> loadPlans() async {
    if (!configured || loadingPlans || _disposed) return;
    loadingPlans = true;
    plans.clear();
    _emit();
    try {
      if (!await _store.isAvailable().timeout(const Duration(seconds: 5))) {
        status = 'Google Play billing is unavailable.';
        return;
      }
      final result = await _store.queryProductDetails({productId}).timeout(const Duration(seconds: 8));
      if (result.error != null) {
        status = 'Plans could not be loaded from Google Play.';
        return;
      }
      for (final p in result.productDetails.whereType<GooglePlayProductDetails>()) {
        final offers = p.productDetails.subscriptionOfferDetails;
        final i = p.subscriptionIndex;
        if (offers == null || i == null || i < 0 || i >= offers.length) continue;
        final offer = offers[i];
        if (offer.offerId == null && (offer.basePlanId == monthly || offer.basePlanId == yearly)) {
          plans[offer.basePlanId] = p;
        }
      }
      status = plans.isEmpty ? 'Subscription plans are not available on this Google Play account yet.' : null;
    } catch (_) {
      status = 'Plans could not be loaded. Try again.';
    } finally {
      loadingPlans = false;
      _emit();
    }
  }

  Future<void> buy(String basePlan) async {
    if (!configured || purchasing || active || checkingOwned || _disposed) return;
    final p = plans[basePlan];
    if (p == null) return;
    purchasing = true;
    status = 'Checking subscription service…';
    _emit();
    try {
      // This preflight applies ONLY to paid checkout, never to ad requests.
      final url = endpoint!.replace(path: '/health');
      final response = await _request(url);
      if (response?['ready'] != true) {
        purchasing = false;
        status = 'Subscription service unavailable. No payment was taken.';
        _emit();
        return;
      }
      final launched = await _store.buyNonConsumable(
        purchaseParam: GooglePlayPurchaseParam(productDetails: p, offerToken: p.offerToken));
      if (!launched) {
        purchasing = false;
        status = 'Google Play could not open checkout.';
      } else if (purchasing) {
        status = 'Complete the purchase in Google Play.';
        _purchaseTimeout?.cancel();
        _purchaseTimeout = Timer(const Duration(minutes: 2), () {
          purchasing = false;
          _emit();
          unawaited(refresh());
        });
      }
      _emit();
    } catch (_) {
      purchasing = false;
      status = 'Could not open checkout. Try again.';
      _emit();
    }
  }

  Future<void> refresh({bool again = false}) {
    if (!configured || _disposed) return Future<void>.value();
    final current = _refreshing;
    if (current != null) {
      if (again) _again = true;
      return current;
    }
    final task = _refresh();
    _refreshing = task;
    return task.whenComplete(() {
      _refreshing = null;
      if (_again && !_disposed) {
        _again = false;
        unawaited(refresh());
      }
    });
  }
  Future<void> _refresh() async {
    try {
      await _syncDeviceClock();
      if (_disposed) return;
      final addition = _store.getPlatformAddition<InAppPurchaseAndroidPlatformAddition>();
      // A short local Play lookup before the first ad request avoids an ad flash
      // for known paid subscribers. Free users never wait for our backend.
      final result = await addition.queryPastPurchases().timeout(
        Duration(seconds: _initialChecking ? 4 : 8));
      if (result.error != null || _disposed) return;
      final purchases = result.pastPurchases.where((p) => p.productID == productId &&
          (p.status == PurchaseStatus.purchased || p.status == PurchaseStatus.restored)).toList();
      if (purchases.isEmpty) {
        _validUntil = 0;
        _membership = null;
        if (!purchasing) status = result.pastPurchases.any((p) =>
          p.productID == productId && p.status == PurchaseStatus.pending)
          ? 'Payment pending. Premium starts after confirmation.' : null;
        _emit();
        return;
      }
      checkingOwned = true;
      _initialChecking = false;
      _emit();
      // Only Google-issued purchase tokens are sent, via TLS; never audio or settings.
      var confirmed = 0;
      PremiumMembership? confirmedMembership;
      var unavailable = false;
      for (final p in purchases) {
        final token = p.verificationData.serverVerificationData;
        if (token.isEmpty) continue;
        final start = _nowMs;
        final result = await _request(endpoint!, body: {'purchaseToken': token});
        if (_disposed) return;
        final remaining = result?['remainingMs'];
        if (result?['active'] == false) continue;
        final membership = PremiumMembership.fromServer(result);
        if (result?['active'] != true || remaining is! int || remaining <= 0 ||
            remaining > _maxLease.inMilliseconds || membership == null) {
          unavailable = true;
          continue;
        }
        final until = start + remaining;
        if (until > confirmed || (until == confirmed &&
            membership.expiresAt > (confirmedMembership?.expiresAt ?? 0))) {
          confirmed = until;
          confirmedMembership = membership;
        }
        // The backend acknowledges new verified purchases through the Play
        // Developer API. No local callback/ack can grant entitlement.
      }
      if (confirmed > _nowMs && confirmedMembership != null) {
        _validUntil = confirmed;
        _membership = confirmedMembership;
        _everVerified = true;
        status = 'Premium subscription active.';
        purchasing = false;
        _purchaseTimeout?.cancel();
      } else if (!unavailable) {
        _validUntil = 0;
        _membership = null;
        status = 'No active subscription found.';
      } else {
        status = 'Could not verify subscription. Try Restore purchases again.';
      }
    } catch (_) {
      status = 'Subscription check unavailable. Try again when connected.';
    } finally {
      checkingOwned = false;
      _initialChecking = false;
      _emit();
    }
  }

  Future<Map<String, dynamic>?> _request(Uri url, {Map<String, dynamic>? body}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await (body == null ? client.getUrl(url) : client.postUrl(url))
          .timeout(const Duration(seconds: 6));
      request.followRedirects = false;
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(const Duration(seconds: 18));
      if (response.statusCode != 200) return null;
      final data = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 3));
      if (data.length > 4096) return null;
      final parsed = jsonDecode(data);
      return parsed is Map<String, dynamic> ? parsed : null;
    } catch (_) {
      return null;
    } finally { client.close(force: true); }
  }

  @override void dispose() {
    _disposed = true;
    _periodic?.cancel();
    _purchaseTimeout?.cancel();
    unawaited(_updates?.cancel() ?? Future<void>.value());
    super.dispose();
  }
}

// The paid-member experience is intentionally distinct from the free
// rewarded unlock card: graphite chassis, warm metallic accents, no buy CTA.
class PremiumMembershipCard extends StatelessWidget {
  const PremiumMembershipCard({super.key, required this.subscription,
    required this.onTools, required this.onDetails, this.detailsLabel = 'Membership details'});
  final SubscriptionAccess subscription;
  final VoidCallback onTools, onDetails;
  final String detailsLabel;
  static const _gold = Color(0xffe8c77d);
  static const _ink = Color(0xfff6f3e9);
  static const _muted = Color(0xffbcb9b1);

  @override Widget build(BuildContext context) {
    final member = subscription.membership;
    if (member == null) return const SizedBox.shrink();
    final expiry = member.expiryLocal;
    final localizations = MaterialLocalizations.of(context);
    final date = localizations.formatMediumDate(expiry);
    final time = localizations.formatTimeOfDay(TimeOfDay.fromDateTime(expiry),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
    final stateText = member.gracePeriod ? 'GRACE PERIOD' : 'ACTIVE';
    final stateColor = member.gracePeriod ? const Color(0xffffc36c) : const Color(0xff92e5b2);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xff8a754c)),
        gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [Color(0xff35332f), Color(0xff191b1b), Color(0xff27231d)]),
        boxShadow: const [BoxShadow(color: Color(0x26000000), blurRadius: 12, offset: Offset(0, 4))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(width: 43, height: 43, decoration: BoxDecoration(
            color: const Color(0xff332d21), borderRadius: BorderRadius.circular(13),
            border: Border.all(color: const Color(0xffa58a52))),
            child: const Icon(Icons.workspace_premium_rounded, size: 28, color: _gold)),
          const SizedBox(width: 11),
          const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('SOUNDBOARD X', style: TextStyle(color: _gold, fontSize: 10, letterSpacing: 1.2, fontWeight: FontWeight.w700)),
            SizedBox(height: 3),
            Text('Premium Member', style: TextStyle(color: _ink, fontSize: 20, height: 1.15, fontWeight: FontWeight.w800)),
          ])),
        ]),
        const SizedBox(height: 14),
        Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8, runSpacing: 7, children: [
            Text(member.planName, style: const TextStyle(color: _ink, fontSize: 16, fontWeight: FontWeight.w700)),
            Container(padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(color: stateColor.withAlpha(24), borderRadius: BorderRadius.circular(6)),
              child: Text(stateText, style: TextStyle(color: stateColor, fontSize: 10, letterSpacing: .5, fontWeight: FontWeight.w800))),
          ]),
        const SizedBox(height: 12),
        const Wrap(spacing: 10, runSpacing: 7, children: [
          _PaidBenefit(Icons.block, 'Ad-free'),
          _PaidBenefit(Icons.palette_outlined, 'All themes'),
          _PaidBenefit(Icons.tune, 'Pitch · EQ · Speed'),
        ]),
        const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Divider(height: 1, color: Color(0xff545047))),
        _MembershipRow(label: member.autoRenew && !member.gracePeriod ? 'Current period ends' : 'Access valid until',
          value: '$date · $time'),
        const SizedBox(height: 9),
        _MembershipRow(label: 'Renewal', value: member.renewalLabel),
        const SizedBox(height: 9),
        const _MembershipRow(label: 'Billing', value: 'Google Play'),
        if (member.gracePeriod) const Padding(padding: EdgeInsets.only(top: 9),
          child: Text('Update your payment method in Google Play to keep Premium.',
            style: TextStyle(color: Color(0xffffc36c), fontSize: 12))),
        const SizedBox(height: 15),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: _gold, foregroundColor: const Color(0xff211c13),
            minimumSize: const Size(0, 46), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
          onPressed: onTools, icon: const Icon(Icons.tune, size: 18),
          label: const Text('Open Premium Tools', style: TextStyle(fontWeight: FontWeight.w800))),
        const SizedBox(height: 7),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(foregroundColor: _gold, side: const BorderSide(color: Color(0xff8a754c)),
            minimumSize: const Size(0, 44), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
          onPressed: onDetails, icon: const Icon(Icons.manage_accounts_outlined, size: 18),
          label: Text(detailsLabel)),
      ]),
    );
  }
}

class _PaidBenefit extends StatelessWidget {
  const _PaidBenefit(this.icon, this.label);
  final IconData icon;
  final String label;
  @override Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
    Icon(icon, size: 14, color: PremiumMembershipCard._gold),
    const SizedBox(width: 4),
    Text(label, style: const TextStyle(color: PremiumMembershipCard._muted, fontSize: 12, fontWeight: FontWeight.w600)),
  ]);
}

class _MembershipRow extends StatelessWidget {
  const _MembershipRow({required this.label, required this.value});
  final String label, value;
  @override Widget build(BuildContext context) => LayoutBuilder(builder: (_, constraints) {
    final labelWidget = Text(label, style: const TextStyle(color: PremiumMembershipCard._muted, fontSize: 12));
    final valueWidget = Text(value, style: const TextStyle(color: PremiumMembershipCard._ink, fontSize: 13, fontWeight: FontWeight.w700),
      textAlign: constraints.maxWidth < 240 ? TextAlign.start : TextAlign.end);
    return constraints.maxWidth < 240
      ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [labelWidget, const SizedBox(height: 3), valueWidget])
      : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(flex: 2, child: labelWidget),
        const SizedBox(width: 8),
        Expanded(flex: 3, child: valueWidget),
      ]);
  });
}

enum PremiumEntry { rewarded, access }

class SubscriptionPlansDialog extends StatefulWidget {
  const SubscriptionPlansDialog({super.key, required this.subscription,
    required this.rewardedActive, required this.rewardedAvailable, required this.hours,
    required this.onManage, required this.onPrivacy});
  final SubscriptionAccess subscription;
  final bool rewardedActive, rewardedAvailable;
  final int hours;
  final VoidCallback onManage, onPrivacy;
  @override State<SubscriptionPlansDialog> createState() => _SubscriptionPlansDialogState();
}

class _SubscriptionPlansDialogState extends State<SubscriptionPlansDialog> {
  late bool _lastActive;
  @override void initState() {
    super.initState();
    _lastActive = widget.subscription.active;
    widget.subscription.addListener(_onMembershipChange);
    if (!_lastActive) _loadPlansAfterFrame();
  }
  void _loadPlansAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.subscription.active) unawaited(widget.subscription.loadPlans());
    });
  }
  void _onMembershipChange() {
    final active = widget.subscription.active;
    if (_lastActive && !active) _loadPlansAfterFrame();
    _lastActive = active;
  }
  @override void dispose() {
    widget.subscription.removeListener(_onMembershipChange);
    super.dispose();
  }
  @override Widget build(BuildContext context) {
    final s = widget.subscription;
    return AnimatedBuilder(animation: s, builder: (context, _) {
      if (s.active) {
        // A paying member never sees the purchase/upsell UI.
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(padding: const EdgeInsets.all(13),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  const Expanded(child: Text('Your subscription', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800))),
                  IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                ]),
                PremiumMembershipCard(subscription: s,
                  onTools: () => Navigator.pop(context, PremiumEntry.access),
                  onDetails: widget.onManage, detailsLabel: 'Manage subscription'),
                const SizedBox(height: 7),
                TextButton.icon(onPressed: s.checkingOwned ? null : () => unawaited(s.refresh(again: true)),
                  icon: s.checkingOwned ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
                  label: const Text('Refresh membership')),
                if (!s.checkingOwned && s.status != null &&
                    (s.status!.contains('unavailable') || s.status!.contains('Could not verify')))
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Text('Your last verified access is still active. Reconnect to refresh membership details.',
                      style: Theme.of(context).textTheme.bodySmall)),
                TextButton(onPressed: widget.onPrivacy, child: const Text('Privacy policy')),
              ]))),
        );
      }
      return AlertDialog(
      title: const Text('Soundboard X Premium'),
      content: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('No banner or rewarded ads. All premium themes, pitch, speed and EQ.'),
          const SizedBox(height: 14),
          ...[
            for (final plan in const [(SubscriptionAccess.monthly, 'Monthly', '₹29 / month', 'month'),
                (SubscriptionAccess.yearly, 'Yearly', '₹199 / year', 'year')])
              Padding(padding: const EdgeInsets.only(bottom: 8), child: Card(
                margin: EdgeInsets.zero, child: ListTile(
                  title: Text(plan.$2, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(s.plans[plan.$1] == null ? '${plan.$3} · planned'
                    : '${s.plans[plan.$1]!.price} / ${plan.$4} · auto-renews'),
                  trailing: FilledButton(
                    onPressed: s.purchasing || s.checkingOwned || !s.plans.containsKey(plan.$1)
                      ? null : () => s.buy(plan.$1),
                    child: const Text('Subscribe')),
                ))),
            if (s.configured) ...[
              TextButton(onPressed: s.loadingPlans || s.purchasing || s.checkingOwned
                ? null : () { unawaited(s.refresh(again: true)); unawaited(s.loadPlans()); },
                child: const Text('Restore purchases / refresh')),
              TextButton(onPressed: widget.onManage, child: const Text('Manage in Google Play')),
              const Text('Payment is charged through Google Play. Renews automatically until cancelled. Manage or cancel anytime in Google Play.',
                style: TextStyle(fontSize: 12)),
            ] else const Text('Paid subscriptions are not available in this test build yet.',
              style: TextStyle(fontSize: 12)),
            if (s.loadingPlans || s.checkingOwned || s.purchasing)
              const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: LinearProgressIndicator()),
            if (s.status != null) Text(s.status!, style: const TextStyle(fontSize: 12)),
            const Divider(height: 24),
            if (widget.rewardedActive)
              OutlinedButton(onPressed: () => Navigator.pop(context, PremiumEntry.access),
                child: const Text('Continue with temporary premium'))
            else if (widget.rewardedAvailable)
              OutlinedButton(onPressed: s.checkingOwned || s.purchasing
                ? null : () => Navigator.pop(context, PremiumEntry.rewarded),
                child: Text('Watch ad · ${widget.hours} hours')),
            const Text('Rewarded access is temporary. Banner ads remain on the free plan.',
              style: TextStyle(fontSize: 12)),
          ],
          TextButton(onPressed: widget.onPrivacy, child: const Text('Privacy policy')),
        ],
      )),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
    });
  }
}
