import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'orchid_ui.dart';

// Passive, process-local diagnostics. Never requests an ad, modifies consent,
// changes test-device mode, or stores credentials. Off unless explicitly
// enabled by the internal-test workflow's compile-time flag.
class AdDiagnostics {
  static const enabled = bool.fromEnvironment('ENABLE_AD_DIAGNOSTICS');
  // Both flags must be enabled by the isolated internal build.
  static const sampleRewarded = enabled && bool.fromEnvironment('USE_SAMPLE_REWARDED_AD');
  static const sampleRewardedId = 'ca-app-pub-3940256099942544/5224354917';
  static final changes = ValueNotifier<int>(0);
  static Map<String, String> _adapters = {};
  static String _sdk = 'Waiting for normal SDK initialization';
  static final List<({DateTime at, String format, String detail})> _events = [];

  static void _notify() => changes.value++;

  static String _network(String name) {
    final s = name.toLowerCase();
    if (s.contains('unity')) return 'Unity Ads';
    if (s.contains('vungle') || s.contains('liftoff')) return 'Liftoff Monetize';
    if (s.contains('admob') || s.contains('google.android.gms.ads') ||
        s.contains('google.android.libraries.ads') ||
        s.contains('google ads')) return 'AdMob / Google';
    return name;
  }

  static void initialized(InitializationStatus status) {
    if (!enabled) return;
    try {
      _sdk = 'Initialization returned';
      _adapters = {
        for (final e in status.adapterStatuses.entries) e.key: e.value.state.name,
      };
      _notify();
    } catch (_) {}
  }

  static void initializationIssue(String note) {
    if (!enabled) return;
    try {
      _sdk = note;
      _notify();
    } catch (_) {}
  }

  static void event(String format, String detail) {
    if (!enabled) return;
    try {
      _events.insert(0, (at: DateTime.now(), format: format, detail: detail));
      if (_events.length > 20) _events.removeLast();
      _notify();
    } catch (_) {}
  }

  // Retain useful SDK error text, but not URL paths, queries or raw credentials.
  static String _message(String text) {
    final safe = text
        .replaceAllMapped(RegExp(r'https?://[^\s]+', caseSensitive: false), (match) {
          final uri = Uri.tryParse(match.group(0)!);
          return uri != null && uri.host.isNotEmpty
              ? uri.scheme + '://' + uri.host + '/[details omitted]' : '[URL omitted]';
        })
        .replaceAll(RegExp(r'(?:Bearer\s+|(?:api[_-]?key|token|authorization|password|signature)\s*[:=]\s*)[^\s,;]+', caseSensitive: false), '[credential omitted]')
        .trim();
    if (safe.isEmpty) return 'No SDK message reported';
    return safe.length > 1500 ? safe.substring(0, 1500) + '…' : safe;
  }

  static String _responseDetails(ResponseInfo? response) {
    if (response == null) return '\nResponse info: not reported';
    final responseId = response.responseId;
    final adapters = response.adapterResponses ?? <AdapterResponseInfo>[];
    final details = <String>[
      'Response ID: ' + (responseId == null || responseId.isEmpty ? 'not reported' : 'present'),
      'Adapter responses: ' + adapters.length.toString(),
    ];
    for (final adapter in adapters.take(8)) {
      final name = adapter.adSourceName.isNotEmpty
          ? adapter.adSourceName : _network(adapter.adapterClassName);
      final error = adapter.adError;
      final result = error == null ? 'no error reported' :
          '${error.domain} / ${error.code}: ${_message(error.message)}';
      details.add('  $name: $result');
    }
    return '\n' + details.join('\n');
  }

  static void loaded(String format, ResponseInfo? response) {
    if (!enabled) return;
    try {
      final adapter = response?.loadedAdapterResponseInfo;
      final adapterClass = adapter?.adapterClassName ?? response?.mediationAdapterClassName;
      final source = adapter?.adSourceName;
      final name = source != null && source.isNotEmpty ? source :
          adapterClass != null && adapterClass.isNotEmpty ? _network(adapterClass) :
          'Source not reported';
      event(format, 'Loaded · $name' +
          (adapterClass != null && adapterClass.isNotEmpty ? '\n$adapterClass' : '') +
          _responseDetails(response));
    } catch (_) {}
  }

  static void failed(String format, Object error, {String stage = 'Load failed'}) {
    if (!enabled) return;
    try {
      if (error is LoadAdError) {
        event(format, '$stage · ' + error.domain + ' / ' + error.code.toString() +
            '\nSDK message: ${_message(error.message)}' +
            _responseDetails(error.responseInfo));
      } else if (error is AdError) {
        event(format, '$stage · ' + error.domain + ' / ' + error.code.toString() +
            '\nSDK message: ${_message(error.message)}');
      } else {
        event(format, '$stage · ' + (error is String ? error : error.runtimeType.toString()));
      }
    } catch (_) {}
  }

  static Future<void> show(BuildContext context) async {
    if (!enabled) return;
    await showOrchidDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Ad Diagnostics'),
        content: SizedBox(
          width: 420,
          child: AnimatedBuilder(
            animation: changes,
            builder: (context, _) => SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Internal test only · Live session'),
                  if (sampleRewarded) ...[
                    const SizedBox(height: 8),
                    const Text('Rewarded: Google sample ad unit (not mediation). Do not publish this build.',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    const Text('Banner configuration is unchanged. Do not click banner ads.'),
                  ] else ...[
                    const SizedBox(height: 8),
                    const Text('Rewarded: configured ad unit · test device only',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    const Text('Check test mode separately for each ad network. A successful load does not confirm test mode. Do not click real ads.'),
                  ],
                  const SizedBox(height: 8),
                  const Text('Shows ordinary ad requests; no extra requests are sent. A loaded ad does not confirm test mode. Do not click ads unless test mode is verified.'),
                  const Divider(),
                  Text('SDK: $_sdk', style: const TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  for (final network in ['AdMob / Google', 'Unity Ads', 'Liftoff Monetize'])
                    _networkStatus(network),
                  const Divider(),
                  const Text('Recent ad events', style: TextStyle(fontWeight: FontWeight.bold)),
                  if (_events.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('No ad callbacks yet. Open a pad editor for banner ads, or Settings for normal rewarded preloading. Premium access, consent and cooldowns still apply.'),
                    ),
                  for (final e in _events)
                    OrchidPanel(child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(e.format + ' · ' + _clock(e.at),
                              style: const TextStyle(fontWeight: FontWeight.bold)),
                          const SizedBox(height: 4),
                          SelectableText(e.detail),
                        ],
                      ),
                    )),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close')),
        ],
      ),
    );
  }

  static String _clock(DateTime dt) =>
      [dt.hour, dt.minute, dt.second].map((v) => v.toString().padLeft(2, '0')).join(':');

  static Widget _networkStatus(String network) {
    final entries = _adapters.entries.where((e) => _network(e.key) == network).toList();
    return OrchidPanel(child: Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(network, style: const TextStyle(fontWeight: FontWeight.bold)),
          if (entries.isEmpty)
            const Text('Not reported by SDK yet')
          else
            for (final e in entries) ...[
              Text(e.value),
              Text(e.key, style: const TextStyle(fontSize: 10)),
            ],
        ],
      ),
    ));
  }
}
