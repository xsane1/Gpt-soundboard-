import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';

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
  int _validUntil = 0;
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
  bool get active => _clock.elapsedMilliseconds < _validUntil;
  // Only the short initial Play lookup and an actual owned-purchase check can
  // temporarily suppress free ad requests. Ordinary rewards never call the backend.
  bool get adFree => active || checkingOwned || _initialChecking;
  void _emit() {
    if (_disposed) return;
    _lastActive = active;
    notifyListeners();
  }
  void tick() {
    if (_lastActive != active) _emit();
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
      var unavailable = false;
      for (final p in purchases) {
        final token = p.verificationData.serverVerificationData;
        if (token.isEmpty) continue;
        final start = _clock.elapsedMilliseconds;
        final result = await _request(endpoint!, body: {'purchaseToken': token});
        if (_disposed) return;
        final remaining = result?['remainingMs'];
        if (result?['active'] == false) continue;
        if (result?['active'] != true || remaining is! int || remaining <= 0 ||
            remaining > _maxLease.inMilliseconds) {
          unavailable = true;
          continue;
        }
        final until = start + remaining;
        if (until > confirmed) confirmed = until;
        // The backend acknowledges new verified purchases through the Play
        // Developer API. No local callback/ack can grant entitlement.
      }
      if (confirmed > _clock.elapsedMilliseconds) {
        _validUntil = confirmed;
        status = 'Premium subscription active.';
        purchasing = false;
        _purchaseTimeout?.cancel();
      } else if (!unavailable) {
        _validUntil = 0;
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
  @override void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.subscription.loadPlans());
    });
  }
  @override Widget build(BuildContext context) {
    final s = widget.subscription;
    return AnimatedBuilder(animation: s, builder: (context, _) => AlertDialog(
      title: const Text('Soundboard X Premium'),
      content: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('No banner or rewarded ads. All premium themes, pitch, speed and EQ.'),
          const SizedBox(height: 14),
          if (s.active) ...[
            const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.verified),
              title: Text('Premium subscription active'), subtitle: Text('All paid benefits are unlocked.')),
            FilledButton(onPressed: () => Navigator.pop(context, PremiumEntry.access),
              child: const Text('Open Premium Tools')),
            TextButton(onPressed: widget.onManage, child: const Text('Manage subscription')),
          ] else ...[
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
    ));
  }
}
