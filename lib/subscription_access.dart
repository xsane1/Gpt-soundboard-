import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'orchid_ui.dart';
import 'subscription_lease.dart';
import 'complimentary_access.dart';

// Paid access is distinct from the rewarded-ad timer. The Google Play
// purchase callback itself does not grant Premium.
class PremiumMembership {
  const PremiumMembership({required this.planId, required this.expiresAt,
    required this.autoRenew, required this.gracePeriod});
  final String planId;
  final int expiresAt;
  final bool autoRenew, gracePeriod;
  String get planName => planId == SubscriptionAccess.yearly ? 'Yearly membership' : 'Monthly membership';
  DateTime get expiryLocal => DateTime.fromMillisecondsSinceEpoch(expiresAt);
  String get renewalLabel => gracePeriod ? 'Payment needs attention' : autoRenew ? 'Auto-renew on' : 'Auto-renew off';
}

class SubscriptionPlan {
  const SubscriptionPlan(this.option, this.price);
  final SubscriptionOption option;
  final String price;
}

class SubscriptionAccess extends ChangeNotifier {
  static const productId = 'soundboardx_premium';
  static const monthly = 'monthly';
  static const yearly = 'yearly';
  static const entitlementId = 'soundboardx_premium';
  // Android PUBLIC SDK key only. Never embed a RevenueCat secret API key.
  static const _apiKey = String.fromEnvironment('REVENUECAT_ANDROID_API_KEY');
  static const _refreshInterval = Duration(minutes: 10);
  final review = ComplimentaryAccess(_apiKey);
  SubscriptionAccess() { review.addListener(_emit); }
  final _lease = SubscriptionLease();
  final _clock = Stopwatch()..start();
  final plans = <String, SubscriptionPlan>{};
  Timer? _periodic, _initialTimeout;
  Future<bool>? _setup;
  Future<void>? _refreshing;
  PremiumMembership? _membership;
  int _clockAnchor = 0, _lastExpiryRefresh = -60000;
  bool _nativeClockReady = false, _sdkReady = false, _disposed = false;
  bool _lastActive = false, _initialChecking = false, _again = false;
  bool _backgroundRefresh = false;
  bool loadingPlans = false, checkingOwned = false, purchasing = false;
  bool get plansIncomplete => configured && (!plans.containsKey(monthly) || !plans.containsKey(yearly));
  // Keep the verification lock, but don't show progress for routine checks.
  bool get checkingOwnedVisibly => checkingOwned && !_backgroundRefresh;
  String? status;

  bool get configured => Platform.isAndroid && RegExp(r'^goog_[A-Za-z0-9_-]+$').hasMatch(_apiKey);
  int get _nowMs => _clockAnchor + _clock.elapsedMilliseconds;
  bool get active => _membership != null && _lease.active(_nowMs);
  PremiumMembership? get membership => active ? _membership : null;
  // Startup waits at most four seconds, never the whole network timeout.
  bool get adFree => active || review.active || _initialChecking;

  void _emit() {
    if (_disposed) return;
    _lastActive = active;
    notifyListeners();
  }

  // Android elapsedRealtime is monotonic, including deep sleep. Maintain the
  // same coordinate even when the first native clock query fails.
  int? _nativeOffset;
  Future<void> _syncDeviceClock() async {
    try {
      final info = await const MethodChannel('audioxpert/soundboard_support')
          .invokeMapMethod<String, dynamic>('getPremiumClock')
          .timeout(const Duration(seconds: 1));
      final elapsed = info?['elapsed'];
      if (elapsed is! int || elapsed < 0 || _disposed) return;
      final previous = _nowMs;
      if (!_nativeClockReady) {
        _nativeOffset = elapsed - previous;
        _nativeClockReady = true;
      }
      _clockAnchor = math.max(previous, elapsed - _nativeOffset!);
      _clock..reset()..start();
    } catch (_) {}
  }

  void start() {
    if (!configured || _periodic != null || _disposed) return;
    _initialChecking = true;
    _initialTimeout = Timer(const Duration(seconds: 4), () {
      _initialChecking = false;
      _emit();
    });
    unawaited(refresh());
    _periodic = Timer.periodic(_refreshInterval, (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(refresh(silent: true));
      }
    });
  }

  Future<bool> _ensureSdk() {
    if (!configured || _disposed) return Future.value(false);
    if (_sdkReady) return Future.value(true);
    final pending = _setup;
    if (pending != null) return pending;
    late final Future<bool> task;
    task = _configure().then((ready) {
      if (!ready && identical(_setup, task)) _setup = null;
      return ready;
    });
    return _setup = task;
  }

  Future<bool> _configure() async {
    try {
      await _syncDeviceClock();
      if (_disposed) return false;
      await Purchases.setLogLevel(LogLevel.error);
      await Purchases.configure(PurchasesConfiguration(_apiKey)
        ..entitlementVerificationMode = EntitlementVerificationMode.informational);
      if (_disposed) return false;
      _sdkReady = true;
      Purchases.addCustomerInfoUpdateListener(_customerInfoUpdated);
      return true;
    } catch (_) {
      status = 'Subscription service unavailable. Reconnect and try again.';
      return false;
    }
  }

  void _customerInfoUpdated(CustomerInfo info) {
    if (_disposed) return;
    _apply(info, quiet: _backgroundRefresh);
    _emit();
  }

  static PremiumMembership? _verifiedMembership(CustomerInfo info) {
    final e = info.entitlements.active[entitlementId];
    if (e == null || !e.isActive || e.verification != VerificationResult.verified ||
        e.store != Store.playStore) return null;
    // Google Play subscription identifier plus base plan must match exactly.
    final plan = e.productPlanIdentifier ??
        (e.productIdentifier.startsWith('$productId:') ? e.productIdentifier.split(':').last : null);
    if (e.productIdentifier != productId &&
        e.productIdentifier != '$productId:$plan') return null;
    if (plan != monthly && plan != yearly) return null;
    final expiry = DateTime.tryParse(e.expirationDate ?? '');
    if (expiry == null) return null; // No lifetime access in this app.
    return PremiumMembership(planId: plan!, expiresAt: expiry.millisecondsSinceEpoch,
        autoRenew: e.willRenew, gracePeriod: e.billingIssueDetectedAt != null);
  }

  bool _apply(CustomerInfo info, {bool quiet = false}) {
    if (_disposed) return false;
    final wasActive = active;
    if (info.entitlements.verification == VerificationResult.failed) {
      _lease.revoke();
      _membership = null;
      status = 'Could not verify subscription. Please reconnect and restore purchases.';
      return false;
    }
    // Do not grant new access based on unsigned or device-only offline data.
    // A previously verified lease may continue until its original deadline.
    if (info.entitlements.verification != VerificationResult.verified) return active;
    final request = DateTime.tryParse(info.requestDate);
    if (request == null) return active;
    final member = _verifiedMembership(info);
    if (!_lease.accept(requestMs: request.millisecondsSinceEpoch,
        wallMs: DateTime.now().millisecondsSinceEpoch, elapsedMs: _nowMs,
        expiresMs: member?.expiresAt)) return active;
    _membership = member;
    // A successful verified check can clear an earlier verification error,
    // but leave unrelated purchase/restore feedback alone during quiet checks.
    final previousVerificationError =
        (status?.startsWith('Subscription check unavailable.') ?? false) ||
        (status?.startsWith('Could not verify subscription.') ?? false);
    if (active) {
      if (!quiet || !wasActive || previousVerificationError) {
        status = 'Premium subscription active.';
      }
    } else if (!purchasing && (!quiet || wasActive || previousVerificationError)) {
      status = 'No active subscription found.';
    }
    return active;
  }

  void tick() {
    review.tick(foreground: WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
    final wasActive = _lastActive;
    final isActive = active;
    if (wasActive && !isActive) {
      status = 'Premium access ended or needs re-verification.';
      _emit();
    } else if (wasActive != isActive) {
      _emit();
    }
    if (_disposed || !configured || _refreshing != null || purchasing || checkingOwned ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    final now = _nowMs;
    if ((wasActive && !isActive) || (isActive && _lease.remaining(now) <= 30000 &&
        now - _lastExpiryRefresh >= 30000)) {
      _lastExpiryRefresh = now;
      unawaited(refresh(silent: true));
    }
  }

  Future<void> refresh({bool again = false, bool silent = false}) {
    if (!configured || _disposed || purchasing || (checkingOwned && _refreshing == null)) return Future.value();
    final current = _refreshing;
    if (current != null) {
      if (again) {
        _again = true;
        // An explicit refresh may show progress even if it joins a silent check.
        if (!silent && _backgroundRefresh) {
          _backgroundRefresh = false;
          _emit();
        }
      }
      return current;
    }
    final task = _refresh(silent: silent);
    _refreshing = task;
    return task.whenComplete(() {
      _refreshing = null;
      if (_again && !_disposed) {
        _again = false;
        unawaited(refresh());
      }
    });
  }

  Future<void> _refresh({required bool silent}) async {
    checkingOwned = true;
    _backgroundRefresh = silent;
    if (!silent) _emit();
    try {
      if (!await _ensureSdk().timeout(const Duration(seconds: 10))) return;
      await _syncDeviceClock();
      if (_disposed) return;
      await Purchases.invalidateCustomerInfoCache().timeout(const Duration(seconds: 5));
      final info = await Purchases.getCustomerInfo().timeout(const Duration(seconds: 12));
      _apply(info, quiet: _backgroundRefresh);
    } catch (_) {
      if (!_disposed && !_backgroundRefresh) status = active
          ? 'Subscription check unavailable. Last verified access is still active.'
          : 'Subscription check unavailable. Reconnect and try Restore purchases.';
    } finally {
      checkingOwned = false;
      _backgroundRefresh = false;
      _initialChecking = false;
      _initialTimeout?.cancel();
      _emit();
    }
  }

  Future<void> loadPlans() async {
    if (!configured || loadingPlans || _disposed || purchasing || active) return;
    loadingPlans = true;
    _emit();
    try {
      if (!await _ensureSdk().timeout(const Duration(seconds: 10))) return;
      final offerings = await Purchases.getOfferings().timeout(const Duration(seconds: 12));
      if (_disposed) return;
      final updated = <String, SubscriptionPlan>{};
      for (final p in offerings.current?.availablePackages ?? <Package>[]) {
        final id = p.storeProduct.identifier;
        String? plan;
        if (id == '$productId:$monthly' && p.packageType == PackageType.monthly) plan = monthly;
        if (id == '$productId:$yearly' && p.packageType == PackageType.annual) plan = yearly;
        if (plan == null) continue;
        // Purchase the actual auto-renewing base plan, not an automatically
        // selected trial or discount whose terms are not shown in this UI.
        for (final option in p.storeProduct.subscriptionOptions ?? <SubscriptionOption>[]) {
          if (!option.isBasePlan || option.isPrepaid || option.storeProductId != id) continue;
          final phase = option.fullPricePhase;
          if (phase == null || phase.recurrenceMode != RecurrenceMode.infiniteRecurring) continue;
          updated[plan] = SubscriptionPlan(option, phase.price.formatted);
          break;
        }
      }
      plans..clear()..addAll(updated);
      if (!active) status = plans.isEmpty
          ? 'Subscription plans are not available yet. Check Google Play and try again.' : null;
    } catch (_) {
      status = 'Plans could not be loaded. Try again.';
    } finally {
      loadingPlans = false;
      _emit();
    }
  }

  // A user may tap a purchase/restore button while a quiet refresh is
  // running. Join that check first, without racing billing or opening a
  // checkout after the app has lost focus again.
  Future<bool> _finishBackgroundRefresh() async {
    final current = _refreshing;
    if (!_backgroundRefresh || current == null) return false;
    _backgroundRefresh = false;
    _emit();
    await current;
    return !_disposed &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  Future<void> buy(String basePlan) async {
    if (!configured || purchasing || active || _disposed) return;
    if (checkingOwned && !await _finishBackgroundRefresh()) return;
    if (!configured || purchasing || active || checkingOwned || _disposed) return;
    final p = plans[basePlan];
    if (p == null) return;
    purchasing = true;
    status = 'Opening Google Play checkout…';
    _emit();
    try {
      if (!await _ensureSdk()) return;
      if (_disposed) return;
      // RevenueCat performs billing and server-side verification. Leave
      // the checkout future untimed: it can legitimately take user time.
      final result = await Purchases.purchase(PurchaseParams.subscriptionOption(p.option));
      if (_disposed) return;
      if (!_apply(result.customerInfo)) {
        status = 'Payment received. Checking subscription…';
        _emit();
        for (final seconds in [2, 4, 6]) {
          await Future<void>.delayed(Duration(seconds: seconds));
          if (_disposed || active) break;
          try {
            await Purchases.invalidateCustomerInfoCache().timeout(const Duration(seconds: 5));
            final info = await Purchases.getCustomerInfo().timeout(const Duration(seconds: 10));
            if (_apply(info)) break;
          } catch (_) {}
        }
        if (!_disposed && !active) {
          status = 'Payment verification pending. Please try Restore purchases. Do not pay again.';
        }
      }
    } on PlatformException catch (e) {
      final error = PurchasesErrorHelper.getErrorCode(e);
      status = error == PurchasesErrorCode.purchaseCancelledError ? 'Purchase cancelled.' :
          error.name == 'paymentPendingError' ? 'Payment pending. Premium starts after confirmation.' :
          'Purchase not confirmed. Try Restore purchases before paying again.';
    } catch (_) {
      status = 'Purchase not confirmed. Try Restore purchases before paying again.';
    } finally {
      purchasing = false;
      _emit();
    }
  }

  // Restore is user-initiated. Automatic resume/periodic refresh never
  // invokes restorePurchases, which can trigger store account interaction.
  Future<void> restore() async {
    if (!configured || purchasing || _disposed) return;
    if (checkingOwned && !await _finishBackgroundRefresh()) return;
    if (!configured || purchasing || checkingOwned || _disposed) return;
    checkingOwned = true;
    status = 'Restoring purchases…';
    _emit();
    try {
      if (!await _ensureSdk().timeout(const Duration(seconds: 10))) return;
      await _syncDeviceClock();
      if (_disposed) return;
      final info = await Purchases.restorePurchases();
      if (_disposed) return;
      if (!_apply(info)) {
        await Purchases.invalidateCustomerInfoCache().timeout(const Duration(seconds: 5));
        final refreshed = await Purchases.getCustomerInfo().timeout(const Duration(seconds: 12));
        if (!_apply(refreshed)) status = 'No verified active subscription found.';
      }
      if (active) status = 'Purchases restored. Premium subscription active.';
    } catch (_) {
      status = 'Restore unavailable. Check your connection and Google Play account.';
    } finally {
      checkingOwned = false;
      _emit();
    }
  }

  @override void dispose() {
    _disposed = true;
    _periodic?.cancel();
    _initialTimeout?.cancel();
    if (_sdkReady) Purchases.removeCustomerInfoUpdateListener(_customerInfoUpdated);
    review.removeListener(_emit);
    review.dispose();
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
    final palette = OrchidPalette.of(context);
    final localizations = MaterialLocalizations.of(context);
    final expiry = member.expiryLocal;
    final date = localizations.formatMediumDate(expiry);
    final time = localizations.formatTimeOfDay(TimeOfDay.fromDateTime(expiry),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));

    final toolsButton = Container(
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
          label: const Text('Open Premium Tools')));

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _MembershipPlate(member: member, compact: compact),
      SizedBox(height: compact ? 10 : 16),
      if (!compact) ...[
        toolsButton,
        const SizedBox(height: 18),
        const Text('Included with your membership', style: TextStyle(color: _ink,
          fontSize: 15, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        LayoutBuilder(builder: (context, constraints) {
          final largeText = MediaQuery.textScalerOf(context).scale(12) > 15;
          final w = constraints.maxWidth < 290 || largeText
              ? constraints.maxWidth : (constraints.maxWidth - 9) / 2;
          return Wrap(spacing: 9, runSpacing: 9, children: [
            for (final item in const [
              (_BenefitGlyph.adFree, 'Ad-free', 'No ads'),
              (_BenefitGlyph.themes, 'Premium themes', 'All designs'),
              (_BenefitGlyph.equalizer, 'Equalizer', 'Live audio control'),
              (_BenefitGlyph.pitchSpeed, 'Pitch & speed', 'Unlocked'),
            ])
              SizedBox(width: w, child: _MembershipBenefitTile(icon: item.$1,
                title: item.$2, description: item.$3)),
          ]);
        }),
        const SizedBox(height: 16),
      ],
      Container(
        padding: EdgeInsets.symmetric(horizontal: 13, vertical: compact ? 11 : 13),
        decoration: compact
          ? BoxDecoration(color: _panel, borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _line))
          : palette.panelDecoration(radius: 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (!compact) ...[
            const Text('Subscription details', style: TextStyle(color: _ink,
              fontWeight: FontWeight.w700, fontSize: 15)),
            const SizedBox(height: 13),
          ],
          _MembershipInfoRow(icon: Icons.calendar_today_outlined,
            label: member.autoRenew && !member.gracePeriod ? 'Current period ends' : 'Access valid until',
            value: '$date · $time'),
          if (member.gracePeriod) const Padding(padding: EdgeInsets.only(top: 10),
            child: Text('Update your payment method in Google Play to keep Premium.',
              style: TextStyle(color: Color(0xffffbf47), fontSize: 12, height: 1.4))),
        ]),
      ),
      if (compact) ...[
        const SizedBox(height: 11),
        toolsButton,
        const SizedBox(height: 8),
      ] else const SizedBox(height: 12),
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
        const Positioned.fill(child: _MembershipSweep()),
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

// Only the card background repaints. No texture lines, image or blur.
class _MembershipSweep extends StatefulWidget {
  const _MembershipSweep();
  @override State<_MembershipSweep> createState() => _MembershipSweepState();
}

class _MembershipSweepState extends State<_MembershipSweep>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _sweep = AnimationController(
    vsync: this, duration: const Duration(seconds: 7));
  bool _routeVisible = false;
  bool _foreground = true;

  @override void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override void didChangeDependencies() {
    super.didChangeDependencies();
    _routeVisible = TickerMode.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true) &&
        !MediaQuery.of(context).disableAnimations;
    _syncAnimation();
  }

  @override void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncAnimation();
  }

  void _syncAnimation() {
    if (_routeVisible && _foreground) {
      if (!_sweep.isAnimating) _sweep.repeat();
    } else if (_sweep.isAnimating) {
      _sweep.stop();
    }
  }

  @override void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sweep.dispose();
    super.dispose();
  }

  @override Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(painter: _MembershipMetalPainter(_sweep)),
  );
}

class _MembershipMetalPainter extends CustomPainter {
  _MembershipMetalPainter(this.sweep) : super(repaint: sweep);
  final Animation<double> sweep;
  @override void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final base = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xff222225), Color(0xff121214), Color(0xff080809), Color(0xff161618)],
      stops: [0, .35, .65, 1]).createShader(rect);
    canvas.drawRect(rect, Paint()..shader = base);
    final center = size.width * (-1.5 + 4 * sweep.value);
    final reflection = Rect.fromLTWH(center - size.width * .55, 0,
        size.width * 1.1, size.height);
    final gold = const LinearGradient(
      begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0x008d6018), Color(0x298d6018), Color(0x4aedc45d),
        Color(0x20a57322), Color(0x00a57322)],
      stops: [0, .28, .5, .72, 1],
    ).createShader(reflection);
    canvas.drawRect(rect, Paint()..shader = gold);
  }
  @override bool shouldRepaint(covariant _MembershipMetalPainter oldDelegate) =>
      oldDelegate.sweep != sweep;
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
        child: Center(child: SizedBox.square(dimension: size * .69,
          child: const CustomPaint(painter: _MembershipCrownPainter()))))));
}

// Static metallic crown, inside the unchanged circular medallion.
class _MembershipCrownPainter extends CustomPainter {
  const _MembershipCrownPainter();
  @override void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 64, size.height / 64);
    final gold = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xfffff5b3), Color(0xffffd700), Color(0xffb8860b), Color(0xffffe76a)],
      stops: [0, .3, .65, 1]).createShader(const Rect.fromLTWH(0, 0, 64, 64));
    final fill = Paint()..shader = gold;
    final crown = Path()..moveTo(5, 18)..lineTo(19, 31)..lineTo(32, 9)
      ..lineTo(45, 31)..lineTo(59, 18)..lineTo(51, 48)..lineTo(13, 48)..close();
    canvas.drawPath(crown, fill);
    canvas.drawPath(crown, Paint()..color = const Color(0xffffe685)
      ..style = PaintingStyle.stroke..strokeWidth = .7..strokeJoin = StrokeJoin.round);
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(13, 52, 38, 5),
      const Radius.circular(2)), fill);
    for (final point in const [Offset(5, 16), Offset(32, 7), Offset(59, 16)]) {
      canvas.drawCircle(point, 3.5, fill);
    }
    canvas.drawPath(Path()..moveTo(32, 31)..lineTo(37, 38)..lineTo(32, 45)
      ..lineTo(27, 38)..close(), Paint()..color = const Color(0xff382700));
    canvas.restore();
  }
  @override bool shouldRepaint(covariant _MembershipCrownPainter oldDelegate) => false;
}

enum _BenefitGlyph { adFree, themes, equalizer, pitchSpeed }

class _MembershipBenefitPainter extends CustomPainter {
  const _MembershipBenefitPainter(this.glyph);
  final _BenefitGlyph glyph;
  @override void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 28, size.height / 28);
    final stroke = Paint()..color = const Color(0xffffd700)
      ..style = PaintingStyle.stroke..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = const Color(0xffffd700);
    void line(double x1, double y1, double x2, double y2) =>
      canvas.drawLine(Offset(x1, y1), Offset(x2, y2), stroke);
    void rounded(double x, double y, double w, double h, double r, Paint paint) =>
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h),
        Radius.circular(r)), paint);
    switch (glyph) {
      case _BenefitGlyph.adFree:
        canvas.drawPath(Path()..moveTo(14, 2.5)..lineTo(24, 6)..lineTo(24, 14)
          ..cubicTo(24, 19.7, 18.8, 23.2, 14, 25.5)
          ..cubicTo(9.2, 23.2, 4, 19.7, 4, 14)..lineTo(4, 6)..close(), stroke);
        rounded(7.5, 10, 13, 8, 1.5, stroke);
        line(10, 15, 11.5, 12); line(11.5, 12, 13, 15); line(10.7, 14, 12.3, 14);
        canvas.drawPath(Path()..moveTo(15, 12)..lineTo(15, 15)..lineTo(16.5, 15)
          ..quadraticBezierTo(20, 13.5, 16.5, 12)..close(), stroke);
        stroke.strokeWidth = 2.4;
        line(6, 22, 23, 5);
        break;
      case _BenefitGlyph.themes:
        rounded(3.5, 3.5, 21, 21, 4, stroke);
        const shades = [Color(0xffffda65), Color(0xffd5a832),
          Color(0xff9e7623), Color(0xfff4c94d)];
        for (var i = 0; i < 4; i++) {
          fill.color = shades[i];
          rounded(7.0 + (i % 2) * 8, 7.0 + (i ~/ 2) * 8, 6, 6, 1.5, fill);
        }
        break;
      case _BenefitGlyph.equalizer:
        for (final x in [6.0, 14.0, 22.0]) { line(x, 3, x, 25); }
        rounded(2.5, 8, 7, 5, 1.3, fill);
        rounded(10.5, 16, 7, 5, 1.3, fill);
        rounded(18.5, 5, 7, 5, 1.3, fill);
        break;
      case _BenefitGlyph.pitchSpeed:
        canvas.drawArc(const Rect.fromLTWH(3, 3, 22, 22),
          math.pi * .83, math.pi * 1.34, false, stroke);
        line(14, 6, 14, 8); line(5.5, 12, 7.5, 13); line(22.5, 12, 20.5, 13);
        line(14, 18, 20, 11);
        canvas.drawCircle(const Offset(14, 18), 2, fill);
        line(8, 24, 20, 24); line(3, 24, 5, 24); line(23, 24, 25, 24);
        break;
    }
    canvas.restore();
  }
  @override bool shouldRepaint(covariant _MembershipBenefitPainter oldDelegate) =>
      oldDelegate.glyph != glyph;
}

class _MembershipBenefitTile extends StatelessWidget {
  const _MembershipBenefitTile({required this.icon, required this.title, required this.description});
  final _BenefitGlyph icon;
  final String title, description;
  @override Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: 66),
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 10),
    decoration: OrchidPalette.of(context).panelDecoration(radius: 12),
    child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      Container(width: 36, height: 36, decoration: BoxDecoration(
        gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [Color(0xff41330c), Color(0xff211c0e)]),
        border: Border.all(color: const Color(0x50aa8506)),
        borderRadius: BorderRadius.circular(9)),
        child: Center(child: SizedBox.square(dimension: 25,
          child: CustomPaint(painter: _MembershipBenefitPainter(icon))))),
      const SizedBox(width: 9),
      Expanded(child: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(color: PremiumMembershipCard._ink,
            fontSize: 12, fontWeight: FontWeight.w700, height: 1.2)),
          const SizedBox(height: 4),
          Text(description, style: const TextStyle(color: PremiumMembershipCard._muted,
            fontSize: 10, height: 1.25)),
        ])),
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
  const SettingsSubscriptionPlans({super.key, required this.subscription, required this.onManage,
    this.hindi = false, this.hub = false, this.interactionBlocked = false});
  final SubscriptionAccess subscription;
  final VoidCallback onManage;
  final bool hindi, hub, interactionBlocked;
  @override State<SettingsSubscriptionPlans> createState() => _SettingsSubscriptionPlansState();
}

class _SettingsSubscriptionPlansState extends State<SettingsSubscriptionPlans> {
  OrchidPalette get _palette => OrchidPalette.of(context);
  Color get _accent => _palette.primary;
  Color get _ink => _palette.ink;
  Color get _muted => _palette.muted;
  Color get _line => _palette.line;

  bool _requestedPlans = false;
  String tr(String en, String hi) => widget.hindi ? hi : en;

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
    final enabled = !widget.interactionBlocked && s.configured && plan != null && !s.active &&
        !s.loadingPlans && !s.checkingOwnedVisibly && !s.purchasing;
    final yearly = id == SubscriptionAccess.yearly;
    // Distinguish the plans without returning to pale purple/blue panels.
    final accent = yearly ? const Color(0xffe6ad83) : const Color(0xffcbd5dc);
    final border = yearly ? const Color(0xffad7959) : const Color(0xff7f8d98);
    final tint = yearly ? const Color(0xff241e1b) : const Color(0xff20262b);
    final disabled = yearly ? const Color(0xff46372e) : const Color(0xff39434b);
    final buttonGradient = yearly ? _palette.actionGradient : const LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Color(0xffe0e7ec), Color(0xffa0aeb8)],
    );
    final onButton = yearly ? _palette.onPrimary : const Color(0xff1c252c);
    return Container(
      padding: EdgeInsets.all(widget.hub ? 8 : 10),
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [yearly ? const Color(0xff392d27) : const Color(0xff343b41), tint]),
        borderRadius: BorderRadius.circular(14), border: OrchidCopperBorder(side: BorderSide(color: border, width: 1.2)),
        boxShadow: [BoxShadow(color: _palette.shadow, offset: const Offset(0, 2), blurRadius: 2)]),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!widget.hub) ...[
        Align(alignment: Alignment.centerLeft,
          child: Container(width: 40, height: 40,
            decoration: BoxDecoration(
              gradient: buttonGradient,
              borderRadius: BorderRadius.circular(11),
              boxShadow: const [BoxShadow(color: Color(0x18000000),
                offset: Offset(0, 2), blurRadius: 5)]),
            child: Icon(yearly ? Icons.workspace_premium_rounded : Icons.calendar_month_rounded,
              color: onButton, size: 24))),
        const SizedBox(height: 9),
        ],
        if (widget.hub)
          Row(children: [Icon(yearly ? Icons.workspace_premium_rounded : Icons.calendar_month_rounded, size: 17, color: accent),
            const SizedBox(width: 4), Expanded(child: Text(label, style: TextStyle(color: accent, fontSize: 13, fontWeight: FontWeight.w800)))])
        else Text(label, style: TextStyle(color: accent, fontSize: 15, fontWeight: FontWeight.w800)),
        SizedBox(height: widget.hub ? 3 : 6),
        FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
          child: Text(plan?.price ?? '—', maxLines: 1,
            style: TextStyle(color: accent, fontSize: widget.hub ? 21 : 25, fontWeight: FontWeight.w800))),
        Text(tr('per $period', yearly ? 'हर साल' : 'हर महीने'), style: TextStyle(color: _muted, fontSize: 11)),
        SizedBox(height: widget.hub ? 5 : 9),
        DecoratedBox(decoration: BoxDecoration(
          gradient: enabled ? buttonGradient : null,
          color: enabled ? null : disabled,
          borderRadius: BorderRadius.circular(9)),
          child: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.transparent, foregroundColor: onButton,
              disabledBackgroundColor: Colors.transparent, disabledForegroundColor: accent,
              shadowColor: Colors.transparent, elevation: 0,
              minimumSize: const Size(0, 42), padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
              textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
            onPressed: enabled ? () => unawaited(s.buy(id)) : null,
            child: Text(s.loadingPlans ? tr('Loading…', 'लोड हो रहा है…') : plan == null ? tr('Unavailable', 'अभी उपलब्ध नहीं') : tr('Subscribe', 'सब्सक्राइब करें'),
              textAlign: TextAlign.center))),
      ]),
    );
  }

  @override Widget build(BuildContext context) {
    final s = widget.subscription;
    final working = s.loadingPlans || s.checkingOwnedVisibly || s.purchasing;
    return Container(
      padding: EdgeInsets.all(widget.hub ? 9 : 13),
      decoration: BoxDecoration(
        gradient: _palette.panelGradient,
        borderRadius: BorderRadius.circular(15),
        border: OrchidCopperBorder(side: BorderSide(color: _line, width: 1.2)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.workspace_premium_outlined, color: _accent, size: 21),
          const SizedBox(width: 7),
          Expanded(child: Text(widget.hub ? tr('Premium Subscription', 'प्रीमियम सब्सक्रिप्शन') : 'Premium Membership', style: TextStyle(color: _ink,
            fontSize: 17, fontWeight: FontWeight.w800))),
        ]),
        const SizedBox(height: 6),
        Text(widget.hub
          ? tr('All Premium themes & tools · No ads', 'सभी प्रीमियम थीम और टूल्स · कोई ऐड नहीं')
          : tr('All premium tools · No ads', 'सभी प्रीमियम टूल्स · कोई ऐड नहीं'),
          style: TextStyle(color: _muted, fontSize: 12)),
        SizedBox(height: widget.hub ? 6 : 10),
        LayoutBuilder(builder: (context, limits) {
          final monthly = _plan(SubscriptionAccess.monthly, tr('Monthly', 'महीने का प्लान'), 'month');
          final yearly = _plan(SubscriptionAccess.yearly, tr('Yearly', 'सालाना प्लान'), 'year');
          if (limits.maxWidth < 240 || MediaQuery.textScalerOf(context).scale(1) > 1.25) {
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              monthly, const SizedBox(height: 8), yearly,
            ]);
          }
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: monthly), const SizedBox(width: 8), Expanded(child: yearly),
          ]);
        }),
        SizedBox(height: widget.hub ? 5 : 8),
        if (!s.configured)
          Text(tr('Paid subscriptions are not available in this test build.', 'इस बिल्ड में पेड सब्सक्रिप्शन उपलब्ध नहीं है।'),
            style: TextStyle(color: _muted, fontSize: 12))
        else ...[
          Text(tr('Auto-renews until cancelled in Google Play.', 'Google Play में बंद करने तक सब्सक्रिप्शन अपने आप रिन्यू होगा।'),
            style: TextStyle(color: _muted, fontSize: 11, height: 1.35)),
          Wrap(alignment: WrapAlignment.center, spacing: 2, runSpacing: 0, children: [
            TextButton.icon(onPressed: working || widget.interactionBlocked ? null : () {
                unawaited(s.restore().whenComplete(() {
                  if (!s.active) unawaited(s.loadPlans());
                }));
              },
              style: TextButton.styleFrom(foregroundColor: _accent, disabledForegroundColor: _muted,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                textStyle: const TextStyle(fontSize: 11)),
              icon: const Icon(Icons.refresh_rounded, size: 15),
              label: Text(widget.hub ? tr('Restore purchases', 'पुरानी खरीद वापस पाएं') : tr('Restore purchases', 'पुराना सब्सक्रिप्शन वापस पाएं'))),
            TextButton(onPressed: widget.interactionBlocked ? null : widget.onManage,
              style: TextButton.styleFrom(foregroundColor: _accent,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                textStyle: const TextStyle(fontSize: 11)),
              child: Text(widget.hub ? tr('Manage plan', 'प्लान मैनेज करें') : tr('Manage in Google Play', 'Google Play में मैनेज करें'))),
          ]),
        ],
        if (working)
          Padding(padding: const EdgeInsets.symmetric(vertical: 5),
            child: LinearProgressIndicator(color: _accent, backgroundColor: _line)),
        if (s.configured && s.status != null)
          Padding(padding: const EdgeInsets.only(top: 4),
            child: Text(widget.hindi ? _hindiSubscriptionStatus(s.status!) : s.status!, style: TextStyle(color: _accent, fontSize: 12, height: 1.35))),
      ]),
    );
  }
}

String _hindiSubscriptionStatus(String status) => const <String, String>{
  'Subscription service unavailable. Reconnect and try again.': 'सब्सक्रिप्शन सेवा अभी उपलब्ध नहीं है। इंटरनेट चेक करके फिर कोशिश करें।',
  'Could not verify subscription. Please reconnect and restore purchases.': 'सब्सक्रिप्शन चेक नहीं हो पाया। इंटरनेट जोड़कर पुराना सब्सक्रिप्शन वापस पाएं।',
  'Premium subscription active.': 'प्रीमियम सब्सक्रिप्शन चालू है।',
  'No active subscription found.': 'कोई चालू सब्सक्रिप्शन नहीं मिला।',
  'Premium access ended or needs re-verification.': 'प्रीमियम खत्म हो गया है या फिर से चेक करना होगा।',
  'Subscription check unavailable. Last verified access is still active.': 'अभी सब्सक्रिप्शन चेक नहीं हो पाया। पहले से मिला एक्सेस चालू है।',
  'Subscription check unavailable. Reconnect and try Restore purchases.': 'इंटरनेट जोड़कर पुराना सब्सक्रिप्शन वापस पाने की कोशिश करें।',
  'Subscription plans are not available yet. Check Google Play and try again.': 'प्लान अभी उपलब्ध नहीं हैं। Google Play चेक करके फिर कोशिश करें।',
  'Plans could not be loaded. Try again.': 'प्लान लोड नहीं हुए। फिर कोशिश करें।',
  'Opening Google Play checkout…': 'Google Play पेमेंट खुल रहा है…',
  'Payment received. Checking subscription…': 'पेमेंट मिल गया। सब्सक्रिप्शन चेक हो रहा है…',
  'Payment verification pending. Please try Restore purchases. Do not pay again.': 'पेमेंट चेक होना बाकी है। पुराना सब्सक्रिप्शन वापस पाने की कोशिश करें। दोबारा पैसे न दें।',
  'Purchase cancelled.': 'खरीद रद्द हो गई।',
  'Payment pending. Premium starts after confirmation.': 'पेमेंट बाकी है। कन्फर्म होने पर प्रीमियम चालू होगा।',
  'Purchase not confirmed. Try Restore purchases before paying again.': 'खरीद कन्फर्म नहीं हुई। दोबारा पैसे देने से पहले पुराना सब्सक्रिप्शन वापस पाने की कोशिश करें।',
  'Restoring purchases…': 'पुराना सब्सक्रिप्शन चेक हो रहा है…',
  'No verified active subscription found.': 'कोई कन्फर्म चालू सब्सक्रिप्शन नहीं मिला।',
  'Purchases restored. Premium subscription active.': 'पुराना सब्सक्रिप्शन मिल गया। प्रीमियम चालू है।',
  'Restore unavailable. Check your connection and Google Play account.': 'सब्सक्रिप्शन वापस नहीं मिला। इंटरनेट और Google Play अकाउंट चेक करें।',
}[status] ?? status;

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
        final palette = OrchidPalette.of(context);
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  const Expanded(child: Text('Your membership', style: TextStyle(
                    color: PremiumMembershipCard._ink, fontSize: 20, fontWeight: FontWeight.w800))),
                  IconButton(tooltip: 'Close', style: IconButton.styleFrom(
                    backgroundColor: palette.panelAlt, foregroundColor: palette.muted),
                    onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close, size: 21)),
                ]),
                const SizedBox(height: 12),
                PremiumMembershipCard(subscription: s, compact: false,
                  onTools: () => Navigator.pop(context, true),
                  onDetails: onManage, detailsLabel: 'Manage subscription'),
                const SizedBox(height: 8),
                Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 0, children: [
                  TextButton.icon(onPressed: s.checkingOwnedVisibly ? null : () => unawaited(s.refresh(again: true)),
                    style: TextButton.styleFrom(foregroundColor: PremiumMembershipCard._muted,
                      disabledForegroundColor: const Color(0xff7c7c83)),
                    icon: s.checkingOwnedVisibly ? const SizedBox(width: 15, height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2, color: PremiumMembershipCard._gold))
                      : const Icon(Icons.refresh, size: 17),
                    label: const Text('Refresh membership')),
                ]),
                if (!s.checkingOwnedVisibly && s.status != null &&
                    (s.status!.contains('unavailable') || s.status!.contains('Could not verify')))
                  const Padding(padding: EdgeInsets.fromLTRB(7, 0, 7, 7),
                    child: Text('Your last verified access is still active. Reconnect to refresh membership details.',
                      textAlign: TextAlign.center, style: TextStyle(color: PremiumMembershipCard._muted, fontSize: 12))),
              ]),
        );
    });
  }
}
