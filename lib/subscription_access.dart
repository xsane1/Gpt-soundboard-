import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'orchid_ui.dart';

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

// Soundboard X membership UI. The hardware-style plate is an original
// jet black / vivid polished yellow gold design; the account information is real,
// verified subscription data, not decorative card numbers or fake prices.
class PremiumMembershipCard extends StatelessWidget {
  const PremiumMembershipCard({super.key, required this.subscription,
    required this.onTools, required this.onDetails, this.detailsLabel = 'Membership details',
    this.compact = true});
  final SubscriptionAccess subscription;
  final VoidCallback onTools, onDetails;
  final String detailsLabel;
  final bool compact;

  static const _gold = Color(0xffffd700);
  static const _ink = Color(0xfff7f7fa);
  static const _muted = Color(0xffb8b8bf);
  static const _panel = Color(0xff17171a);
  static const _line = Color(0xff303035);

  @override Widget build(BuildContext context) {
    final member = subscription.membership;
    if (member == null) return const SizedBox.shrink();
    final localizations = MaterialLocalizations.of(context);
    final expiry = member.expiryLocal;
    final date = localizations.formatMediumDate(expiry);
    final time = localizations.formatTimeOfDay(TimeOfDay.fromDateTime(expiry),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _MembershipPlate(member: member, compact: compact),
      SizedBox(height: compact ? 10 : 16),
      if (!compact) ...[
        const Text('Included with your membership', style: TextStyle(color: _ink,
          fontSize: 15, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        LayoutBuilder(builder: (context, constraints) {
          final w = constraints.maxWidth < 260 ? constraints.maxWidth : (constraints.maxWidth - 9) / 2;
          return Wrap(spacing: 9, runSpacing: 9, children: [
            for (final item in const [
              (Icons.block_rounded, 'Ad-free', 'No ads'),
              (Icons.palette_outlined, 'Premium themes', 'All designs'),
              (Icons.tune_rounded, 'Equalizer', 'Live audio control'),
              (Icons.graphic_eq_rounded, 'Pitch & speed', 'Unlocked'),
            ])
              SizedBox(width: w, child: _MembershipBenefitTile(icon: item.$1,
                title: item.$2, description: item.$3)),
          ]);
        }),
        const SizedBox(height: 16),
      ],
      Container(
        padding: EdgeInsets.symmetric(horizontal: 13, vertical: compact ? 11 : 13),
        decoration: BoxDecoration(color: _panel, borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _line)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (!compact) ...[
            const Text('Subscription details', style: TextStyle(color: _ink,
              fontWeight: FontWeight.w700, fontSize: 15)),
            const SizedBox(height: 13),
          ],
          _MembershipInfoRow(icon: Icons.calendar_today_outlined,
            label: member.autoRenew && !member.gracePeriod ? 'Current period ends' : 'Access valid until',
            value: '$date · $time'),
          if (!compact) ...[
            const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Divider(color: _line, height: 1)),
            const _MembershipInfoRow(icon: Icons.account_balance_wallet_outlined,
              label: 'Billing', value: 'Google Play'),
          ],
          if (member.gracePeriod) const Padding(padding: EdgeInsets.only(top: 10),
            child: Text('Update your payment method in Google Play to keep Premium.',
              style: TextStyle(color: Color(0xffffbf47), fontSize: 12, height: 1.4))),
        ]),
      ),
      SizedBox(height: compact ? 11 : 17),
      // Static metallic reflection, not a running animation; a real Material
      // button retains its focus, ripple and accessibility behavior.
      Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xffffdc22), width: .8),
          gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [Color(0xfffff6a9), Color(0xffffd700), Color(0xffb8860b), Color(0xffffeb4d), Color(0xffe4b400)],
            stops: [0, .28, .55, .76, 1]),
          boxShadow: const [BoxShadow(color: Color(0x45d4a900), blurRadius: 9, offset: Offset(0, 2))]),
        child: FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: Colors.transparent, foregroundColor: const Color(0xff0a0a0a),
            shadowColor: Colors.transparent, elevation: 0,
            minimumSize: const Size(0, 48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
          onPressed: onTools, icon: const Icon(Icons.tune_rounded, size: 19),
          label: const Text('Open Premium Tools'))),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        style: OutlinedButton.styleFrom(foregroundColor: _ink, side: const BorderSide(color: Color(0xffd4a900)),
          backgroundColor: _panel, minimumSize: const Size(0, 46),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
        onPressed: onDetails, icon: const Icon(Icons.manage_accounts_outlined, size: 19, color: _gold),
        label: Text(detailsLabel, style: const TextStyle(fontWeight: FontWeight.w600))),
    ]);
  }
}

// Matte-metal membership plate, with a restrained machined edge and the
// actual membership status shown as a small indicator instead of a fake ID.
class _MembershipPlate extends StatelessWidget {
  const _MembershipPlate({required this.member, required this.compact});
  final PremiumMembership member;
  final bool compact;
  @override Widget build(BuildContext context) {
    const gold = PremiumMembershipCard._gold;
    const ink = PremiumMembershipCard._ink;
    final indicator = member.gracePeriod ? const Color(0xffffbf47) : const Color(0xff93edaa);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(21),
        gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [Color(0xfffff1a3), Color(0xffffd700), Color(0xffa97700), Color(0xffffe741), Color(0xffb58200)],
          stops: [0, .23, .46, .68, 1]),
        boxShadow: const [BoxShadow(color: Color(0x42000000), offset: Offset(0, 5), blurRadius: 12)]),
      padding: const EdgeInsets.all(1.1),
      child: ClipRRect(borderRadius: BorderRadius.circular(20), child: Stack(children: [
        const Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: _MembershipMetalPainter()))),
        Padding(padding: EdgeInsets.all(compact ? 14 : 18), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 8, spacing: 12, children: [
                const Text('SOUNDBOARD X', style: TextStyle(color: gold, fontSize: 11,
                  fontWeight: FontWeight.w800, letterSpacing: 1.4)),
                Container(
                  decoration: BoxDecoration(color: member.gracePeriod ? const Color(0xff35250c) : const Color(0xff15291d),
                    borderRadius: BorderRadius.circular(20), border: Border.all(color: indicator.withAlpha(75))),
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(width: 7, height: 7, decoration: BoxDecoration(
                      shape: BoxShape.circle, color: indicator,
                      boxShadow: [BoxShadow(color: indicator.withAlpha(65), blurRadius: 6)])),
                    const SizedBox(width: 6),
                    Text(member.gracePeriod ? 'GRACE PERIOD' : 'ACTIVE',
                      style: TextStyle(color: indicator, fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: .4)),
                  ])),
              ]),
            SizedBox(height: compact ? 17 : 24),
            Row(children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Premium', style: TextStyle(color: ink, fontSize: compact ? 29 : 36,
                  height: 1.02, fontWeight: FontWeight.w800, letterSpacing: -.8)),
                const SizedBox(height: 8),
                Text(member.planName, style: const TextStyle(color: gold, fontSize: 15,
                  fontWeight: FontWeight.w600, height: 1.2)),
              ])),
              const SizedBox(width: 10),
              _MembershipMedallion(size: compact ? 62 : 76),
            ]),
            SizedBox(height: compact ? 16 : 21),
            Container(height: 1, decoration: const BoxDecoration(gradient: LinearGradient(
              colors: [Color(0xffa87e00), Color(0xffffdc22), Color(0x00a87e00)]))),
            const SizedBox(height: 12),
            Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              const Icon(Icons.verified_rounded, size: 19, color: gold),
              const SizedBox(width: 8),
              const Expanded(child: Text('Ad-free · All premium tools unlocked',
                style: TextStyle(color: ink, fontSize: 12, fontWeight: FontWeight.w600, height: 1.4))),
            ]),
          ],
        )),
      ])),
    );
  }
}

// A quiet brushed surface; no animation, large image, or repeated visual asset.
class _MembershipMetalPainter extends CustomPainter {
  const _MembershipMetalPainter();
  @override void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final base = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xff222225), Color(0xff121214), Color(0xff080809), Color(0xff161618)],
      stops: [0, .35, .65, 1]).createShader(rect);
    canvas.drawRect(rect, Paint()..shader = base);
    final brush = Paint()..strokeWidth = .5;
    for (double y = 0; y < size.height; y += 2.7) {
      final alpha = 3 + (y.toInt() % 4);
      brush.color = const Color(0xffffffff).withAlpha(alpha);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), brush);
    }
    final sheen = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0x20fff5cd), Color(0x00fff5cd)], stops: [0, .78]).createShader(rect);
    canvas.drawRect(rect, Paint()..shader = sheen);
  }
  @override bool shouldRepaint(covariant _MembershipMetalPainter oldDelegate) => false;
}

class _MembershipMedallion extends StatelessWidget {
  const _MembershipMedallion({required this.size});
  final double size;
  @override Widget build(BuildContext context) => Container(
    width: size, height: size, padding: const EdgeInsets.all(1.5),
    decoration: BoxDecoration(shape: BoxShape.circle,
      gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Color(0xfffff7bb), Color(0xffa97800), Color(0xffffd700), Color(0xffb8860b)]),
      boxShadow: const [BoxShadow(color: Color(0x50000000), offset: Offset(0, 4), blurRadius: 6)]),
    child: Container(decoration: const BoxDecoration(shape: BoxShape.circle,
      gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Color(0xff222224), Color(0xff080809)])),
      padding: const EdgeInsets.all(5),
      child: Container(decoration: BoxDecoration(shape: BoxShape.circle,
        border: Border.all(color: const Color(0xffffd700), width: .8)),
        child: ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Color(0xfffff8bb), Color(0xffffd700), Color(0xffb8860b), Color(0xffffe23b)],
            stops: [0, .38, .67, 1]).createShader(bounds),
          child: Icon(Icons.workspace_premium_rounded, size: size * .50, color: Colors.white)))));
}

class _MembershipBenefitTile extends StatelessWidget {
  const _MembershipBenefitTile({required this.icon, required this.title, required this.description});
  final IconData icon;
  final String title, description;
  @override Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(11),
    decoration: BoxDecoration(color: PremiumMembershipCard._panel,
      border: Border.all(color: PremiumMembershipCard._line), borderRadius: BorderRadius.circular(13)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(width: 34, height: 34, decoration: BoxDecoration(
        color: const Color(0xff292100), borderRadius: BorderRadius.circular(10)),
        child: Icon(icon, size: 19, color: PremiumMembershipCard._gold)),
      const SizedBox(height: 9),
      Text(title, style: const TextStyle(color: PremiumMembershipCard._ink,
        fontSize: 13, fontWeight: FontWeight.w700, height: 1.2)),
      const SizedBox(height: 3),
      Text(description, style: const TextStyle(color: PremiumMembershipCard._muted,
        fontSize: 11, height: 1.3)),
    ]),
  );
}

class _MembershipInfoRow extends StatelessWidget {
  const _MembershipInfoRow({required this.icon, required this.label, required this.value,
    this.valueColor = PremiumMembershipCard._ink});
  final IconData icon;
  final String label, value;
  final Color valueColor;
  @override Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
    Container(width: 33, height: 33,
      decoration: BoxDecoration(color: const Color(0xff232326), borderRadius: BorderRadius.circular(9)),
      child: Icon(icon, size: 17, color: PremiumMembershipCard._gold)),
    const SizedBox(width: 10),
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(color: PremiumMembershipCard._muted, fontSize: 11, height: 1.2)),
      const SizedBox(height: 4),
      Text(value, style: TextStyle(color: valueColor, fontSize: 13,
        fontWeight: FontWeight.w700, height: 1.3)),
    ])),
  ]);
}

// Compact paid plans for the common Settings sheet in every board theme.
// Prices come from the queried Play base plan, never a guessed/test price.
class SettingsSubscriptionPlans extends StatefulWidget {
  const SettingsSubscriptionPlans({super.key, required this.subscription, required this.onManage});
  final SubscriptionAccess subscription;
  final VoidCallback onManage;
  @override State<SettingsSubscriptionPlans> createState() => _SettingsSubscriptionPlansState();
}

class _SettingsSubscriptionPlansState extends State<SettingsSubscriptionPlans> {
  OrchidPalette get _palette => OrchidPalette.of(context);
  Color get _accent => _palette.primary;
  Color get _ink => _palette.ink;
  Color get _muted => _palette.muted;
  Color get _line => _palette.line;

  bool _requestedPlans = false;

  @override void initState() {
    super.initState();
    widget.subscription.addListener(_maybeLoadPlans);
    _maybeLoadPlans();
  }

  // If Settings opens while Play is verifying an existing purchase, wait
  // for that check rather than interrupting it. Reuse already loaded prices.
  void _maybeLoadPlans() {
    final s = widget.subscription;
    if (!mounted || _requestedPlans || !s.configured || s.active ||
        s.checkingOwned || s.purchasing) return;
    _requestedPlans = true;
    if (s.loadingPlans || (s.plans.containsKey(SubscriptionAccess.monthly) &&
        s.plans.containsKey(SubscriptionAccess.yearly))) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || s.active) return;
      if (s.checkingOwned || s.purchasing) {
        _requestedPlans = false;
        return; // The next subscription state notification retries.
      }
      unawaited(s.loadPlans());
    });
  }

  @override void dispose() {
    widget.subscription.removeListener(_maybeLoadPlans);
    super.dispose();
  }

  Widget _plan(String id, String label, String period) {
    final s = widget.subscription;
    final plan = s.plans[id];
    final enabled = s.configured && plan != null && !s.active &&
        !s.loadingPlans && !s.checkingOwned && !s.purchasing;
    final yearly = id == SubscriptionAccess.yearly;
    final accent = yearly ? const Color(0xff66348b) : const Color(0xff294b83);
    final border = yearly ? const Color(0xffb49bcf) : const Color(0xff97add0);
    final tint = yearly ? const Color(0xffe7d5f4) : const Color(0xffdce7fa);
    final disabled = yearly ? const Color(0xffe0d0eb) : const Color(0xffd2dff2);
    final buttonGradient = LinearGradient(
      begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [yearly ? const Color(0xff8253a7) : const Color(0xff456eae), accent],
    );
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [yearly ? const Color(0xfffcf8ff) : const Color(0xfff9fbff), tint]),
        borderRadius: BorderRadius.circular(14), border: Border.all(color: border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Align(alignment: Alignment.centerLeft,
          child: Container(width: 40, height: 40,
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                colors: yearly
                  ? const [Color(0xff8d61b4), Color(0xff63378d)]
                  : const [Color(0xff5079b8), Color(0xff315a9e)]),
              borderRadius: BorderRadius.circular(11),
              boxShadow: const [BoxShadow(color: Color(0x18000000),
                offset: Offset(0, 2), blurRadius: 5)]),
            child: Icon(yearly ? Icons.workspace_premium_rounded : Icons.calendar_month_rounded,
              color: Colors.white, size: 24))),
        const SizedBox(height: 9),
        Text(label, style: TextStyle(color: accent, fontSize: 15, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
          child: Text(plan?.price ?? '—', maxLines: 1,
            style: TextStyle(color: accent, fontSize: 25, fontWeight: FontWeight.w800))),
        Text('per $period', style: TextStyle(color: _muted, fontSize: 11)),
        const SizedBox(height: 9),
        DecoratedBox(decoration: BoxDecoration(
          gradient: enabled ? buttonGradient : null,
          color: enabled ? null : disabled,
          borderRadius: BorderRadius.circular(9)),
          child: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.transparent, foregroundColor: Colors.white,
              disabledBackgroundColor: Colors.transparent, disabledForegroundColor: accent,
              shadowColor: Colors.transparent, elevation: 0,
              minimumSize: const Size(0, 42), padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
              textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
            onPressed: enabled ? () => unawaited(s.buy(id)) : null,
            child: Text(s.loadingPlans ? 'Loading…' : plan == null ? 'Unavailable' : 'Subscribe',
              textAlign: TextAlign.center))),
      ]),
    );
  }

  @override Widget build(BuildContext context) {
    final s = widget.subscription;
    final working = s.loadingPlans || s.checkingOwned || s.purchasing;
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        gradient: _palette.panelGradient,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: _line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.workspace_premium_outlined, color: _accent, size: 21),
          const SizedBox(width: 7),
          Expanded(child: Text('Premium Membership', style: TextStyle(color: _ink,
            fontSize: 17, fontWeight: FontWeight.w800))),
        ]),
        const SizedBox(height: 6),
        Text('All premium tools · No ads', style: TextStyle(color: _muted, fontSize: 12)),
        const SizedBox(height: 10),
        LayoutBuilder(builder: (context, limits) {
          final monthly = _plan(SubscriptionAccess.monthly, 'Monthly', 'month');
          final yearly = _plan(SubscriptionAccess.yearly, 'Yearly', 'year');
          if (limits.maxWidth < 240 || MediaQuery.textScalerOf(context).scale(1) > 1.25) {
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              monthly, const SizedBox(height: 8), yearly,
            ]);
          }
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: monthly), const SizedBox(width: 8), Expanded(child: yearly),
          ]);
        }),
        const SizedBox(height: 8),
        if (!s.configured)
          Text('Paid subscriptions are not available in this test build.',
            style: TextStyle(color: _muted, fontSize: 12))
        else ...[
          Text('Auto-renews until cancelled in Google Play.',
            style: TextStyle(color: _muted, fontSize: 11, height: 1.35)),
          Wrap(alignment: WrapAlignment.center, spacing: 2, runSpacing: 0, children: [
            TextButton.icon(onPressed: working ? null : () {
                unawaited(s.refresh(again: true));
                unawaited(s.loadPlans());
              },
              style: TextButton.styleFrom(foregroundColor: _accent, disabledForegroundColor: _muted,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                textStyle: const TextStyle(fontSize: 11)),
              icon: const Icon(Icons.refresh_rounded, size: 15),
              label: const Text('Restore purchases')),
            TextButton(onPressed: widget.onManage,
              style: TextButton.styleFrom(foregroundColor: _accent,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                textStyle: const TextStyle(fontSize: 11)),
              child: const Text('Manage in Google Play')),
          ]),
        ],
        if (working)
          Padding(padding: const EdgeInsets.symmetric(vertical: 5),
            child: LinearProgressIndicator(color: _accent, backgroundColor: _line)),
        if (s.configured && s.status != null)
          Padding(padding: const EdgeInsets.only(top: 4),
            child: Text(s.status!, style: TextStyle(color: _accent, fontSize: 12, height: 1.35))),
      ]),
    );
  }
}

// Paid membership details are separate from the direct Settings checkout.
class SubscriptionDetailsDialog extends StatelessWidget {
  const SubscriptionDetailsDialog({super.key, required this.subscription, required this.onManage});
  final SubscriptionAccess subscription;
  final VoidCallback onManage;

  @override Widget build(BuildContext context) {
    final s = subscription;
    return AnimatedBuilder(animation: s, builder: (context, _) {
      if (!s.active) {
        return AlertDialog(
          title: const Text('Membership not active'),
          content: const Text('Open Settings to choose a plan or restore purchases.'),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
        );
      }
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 15),
          backgroundColor: const Color(0xff080809),
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24),
            side: const BorderSide(color: Color(0xff3c3207))),
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 430),
            child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(15, 12, 15, 10),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  const Expanded(child: Text('Your membership', style: TextStyle(
                    color: PremiumMembershipCard._ink, fontSize: 20, fontWeight: FontWeight.w800))),
                  IconButton(tooltip: 'Close', style: IconButton.styleFrom(
                    backgroundColor: const Color(0xff232326), foregroundColor: PremiumMembershipCard._muted),
                    onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close, size: 21)),
                ]),
                const SizedBox(height: 12),
                PremiumMembershipCard(subscription: s, compact: false,
                  onTools: () => Navigator.pop(context, true),
                  onDetails: onManage, detailsLabel: 'Manage subscription'),
                const SizedBox(height: 8),
                Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 0, children: [
                  TextButton.icon(onPressed: s.checkingOwned ? null : () => unawaited(s.refresh(again: true)),
                    style: TextButton.styleFrom(foregroundColor: PremiumMembershipCard._muted,
                      disabledForegroundColor: const Color(0xff7c7c83)),
                    icon: s.checkingOwned ? const SizedBox(width: 15, height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2, color: PremiumMembershipCard._gold))
                      : const Icon(Icons.refresh, size: 17),
                    label: const Text('Refresh membership')),
                ]),
                if (!s.checkingOwned && s.status != null &&
                    (s.status!.contains('unavailable') || s.status!.contains('Could not verify')))
                  const Padding(padding: EdgeInsets.fromLTRB(7, 0, 7, 7),
                    child: Text('Your last verified access is still active. Reconnect to refresh membership details.',
                      textAlign: TextAlign.center, style: TextStyle(color: PremiumMembershipCard._muted, fontSize: 12))),
              ]))),
        );
    });
  }
}
