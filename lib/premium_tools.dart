import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:just_audio/just_audio.dart';

class PadEffects {
  const PadEffects({this.pitch = 0, this.speed = 1, this.bass = 0, this.mid = 0, this.treble = 0});
  final double pitch, speed, bass, mid, treble;
  bool get hasEq => bass != 0 || mid != 0 || treble != 0;
  bool get isDefault => !hasEq && pitch == 0 && speed == 1;
  static double number(dynamic n, double fallback, double low, double high) =>
    n is num && n.isFinite ? n.toDouble().clamp(low, high).toDouble() : fallback;
  factory PadEffects.fromJson(dynamic data) {
    if (data is! Map) return const PadEffects();
    return PadEffects(pitch: number(data['pitch'], 0, -12, 12),
      speed: number(data['speed'], 1, .5, 2), bass: number(data['bass'], 0, -6, 6),
      mid: number(data['mid'], 0, -6, 6), treble: number(data['treble'], 0, -6, 6));
  }
  Map<String, dynamic> toJson() => {'pitch': pitch, 'speed': speed, 'bass': bass, 'mid': mid, 'treble': treble};
}

class PremiumAudio {
  static const channel = MethodChannel('audioxpert/soundboard_support');
  final sessions = <AudioPlayer, int>{};
  final scales = <AudioPlayer, double>{};
  double scaleFor(AudioPlayer player) => scales[player] ?? 1;
  Future<void> release(AudioPlayer player) async {
    final id = sessions.remove(player);
    scales.remove(player);
    if (id != null) {
      try { await channel.invokeMethod<void>('releasePremiumEq', {'session': id}).timeout(const Duration(seconds: 2)); } catch (_) {}
    }
  }
  Future<void> releaseAll() async {
    for (final player in sessions.keys.toList()) { await release(player); }
  }
  Future<({bool ok, double volumeScale})> apply(AudioPlayer player, PadEffects effects) async {
    var ok = true;
    await release(player);
    try {
      if (player.speed != effects.speed) await player.setSpeed(effects.speed).timeout(const Duration(seconds: 3));
      final factor = math.pow(2, effects.pitch / 12).toDouble();
      if (player.pitch != factor) await player.setPitch(factor).timeout(const Duration(seconds: 3));
    } catch (_) {
      ok = false;
      try { await player.setSpeed(1); await player.setPitch(1); } catch (_) {}
    }
    if (effects.hasEq && Platform.isAndroid) {
      final id = player.androidAudioSessionId;
      if (id == null || id <= 0) { ok = false; }
      else {
        try {
          final result = await channel.invokeMethod<bool>('setPremiumEq', {
            'session': id, 'bass': effects.bass, 'mid': effects.mid, 'treble': effects.treble,
          }).timeout(const Duration(seconds: 3));
          if (result == true) {
            sessions[player] = id;
            final boost = math.max(0.0, math.max(effects.bass, math.max(effects.mid, effects.treble)));
            scales[player] = math.pow(10, -boost / 20).toDouble();
          } else { ok = false; }
        } catch (_) { ok = false; }
      }
    }
    return (ok: ok, volumeScale: scaleFor(player));
  }
}

class PremiumReward {
  static const id = String.fromEnvironment('ADMOB_REWARDED_ID');
  static bool get available => Platform.isAndroid && id.isNotEmpty;
  static Future<bool> watch(bool Function() canShow) async {
    if (!available || !canShow()) return false;
    RewardedAd? ad;
    try {
      if (!await ConsentInformation.instance.canRequestAds()) return false;
      await MobileAds.instance.initialize().timeout(const Duration(seconds: 15));
      if (!canShow()) return false;
      final loaded = Completer<RewardedAd?>();
      await RewardedAd.load(adUnitId: id, request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (value) { if (loaded.isCompleted) { unawaited(value.dispose()); } else { loaded.complete(value); } },
          onAdFailedToLoad: (_) { if (!loaded.isCompleted) loaded.complete(null); },
        ));
      ad = await loaded.future.timeout(const Duration(seconds: 20), onTimeout: () {
        if (!loaded.isCompleted) loaded.complete(null);
        return null;
      });
      if (ad == null || !canShow() || !await ConsentInformation.instance.canRequestAds() || !canShow()) return false;
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return false;
      final dismissed = Completer<bool>();
      var earned = false;
      ad.fullScreenContentCallback = FullScreenContentCallback<RewardedAd>(
        onAdDismissedFullScreenContent: (_) { if (!dismissed.isCompleted) dismissed.complete(earned); },
        onAdFailedToShowFullScreenContent: (_, error) { if (!dismissed.isCompleted) dismissed.complete(false); },
      );
      await ad.show(onUserEarnedReward: (_, reward) { earned = true; });
      return await dismissed.future;
    } catch (_) { return false; }
    finally { if (ad != null) await ad.dispose(); }
  }
}

class PremiumAppearance {
  const PremiumAppearance(this.skin);
  final int skin;
  static const int metalSkin = 2;
  static int readSkin(dynamic value) => value is int ? value.clamp(0, 4).toInt() : 0;
  static const names = ['Standard', 'RGB Neon', 'Metal Console', 'Studio Console', 'Carbon Black'];
  static List<Color> chassis(int skin, bool dark) => switch (skin) {
    1 => dark ? const [Color(0xff20203c), Color(0xff392153), Color(0xff153c48)] : const [Color(0xffeadbff), Color(0xffc8dfff), Color(0xffd4f1f1)],
    2 => const [Color(0xffa2a6a9), Color(0xff62676c), Color(0xff42474b), Color(0xff565b60), Color(0xff888d91)],
    3 => dark ? const [Color(0xff263e41), Color(0xff16282d), Color(0xff344a4b)] : const [Color(0xffdcebe9), Color(0xffaabfc2), Color(0xffe7eeee)],
    _ => dark ? const [Color(0xff292929), Color(0xff101010), Color(0xff242424)] : const [Color(0xffb4b8be), Color(0xff818892), Color(0xffc6c9cf)],
  };
  static Color padLight(int skin, Color original) => skin == 2 ? Color.lerp(original, Colors.white, .15)! : original;
  static Color padTint(int skin, Color original, bool dark) => switch (skin) {
    1 => original,
    2 => Color.lerp(original, const Color(0xffaab5c6), .65)!,
    3 => Color.lerp(original, const Color(0xff7ab4ae), .5)!,
    4 => Color.lerp(original, dark ? const Color(0xff363636) : const Color(0xffa5a5a5), .7)!,
    _ => original,
  };
}

String premiumRemaining(DateTime expires) {
  final seconds = expires.difference(DateTime.now()).inSeconds;
  if (seconds <= 0) return 'Expired';
  final minutes = (seconds + 59) ~/ 60;
  return '${minutes ~/ 60}h ${(minutes % 60).toString().padLeft(2, '0')}m remaining';
}

class PremiumAccessStatus extends StatefulWidget {
  const PremiumAccessStatus({super.key, required this.expires, required this.metal});
  final DateTime expires;
  final bool metal;
  @override State<PremiumAccessStatus> createState() => _PremiumAccessStatusState();
}
class _PremiumAccessStatusState extends State<PremiumAccessStatus> {
  Timer? timer;
  @override void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) setState(() {});
    });
  }
  @override void dispose() { timer?.cancel(); super.dispose(); }
  @override Widget build(BuildContext context) {
    final active = widget.expires.isAfter(DateTime.now());
    return SizedBox(height: 22, child: Center(child: active ? Text(
      'Premium Access · ${premiumRemaining(widget.expires)}',
      maxLines: 1, overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600,
        color: widget.metal || Theme.of(context).brightness == Brightness.dark
          ? const Color(0xffe2e9ef) : const Color(0xff38475f)),
    ) : const SizedBox.shrink()));
  }
}

class PremiumAppearanceDialog extends StatefulWidget {
  const PremiumAppearanceDialog({super.key, required this.initial, required this.expires,
    required this.extensionHours, required this.extended, required this.onExtend});
  final PremiumAppearance initial;
  final DateTime expires;
  final int extensionHours;
  final bool extended;
  final Future<DateTime?> Function(int hours) onExtend;
  @override State<PremiumAppearanceDialog> createState() => _PremiumAppearanceDialogState();
}
class _PremiumAppearanceDialogState extends State<PremiumAppearanceDialog> {
  late int skin = widget.initial.skin;
  late DateTime expires = widget.expires;
  late bool extended = widget.extended;
  bool loading = false;
  Timer? timer;
  @override void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted && !loading) setState(() {});
    });
  }
  @override void dispose() { timer?.cancel(); super.dispose(); }

  Future<void> extend() async {
    if (loading || extended || !expires.isAfter(DateTime.now())) return;
    setState(() => loading = true);
    try {
      final until = await widget.onExtend(widget.extensionHours);
      if (mounted && until != null) setState(() { expires = until; extended = true; });
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override Widget build(BuildContext context) {
    final active = expires.isAfter(DateTime.now());
    return PopScope(canPop: !loading, child: AlertDialog(
      title: const Text('Premium Tools'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Unlocked until ${TimeOfDay.fromDateTime(expires).format(context)}'),
          const SizedBox(height: 16),
          const Text('Premium theme'),
          DropdownButton<int>(isExpanded: true, value: skin,
            items: List.generate(PremiumAppearance.names.length, (i) => DropdownMenuItem(value: i, child: Text(PremiumAppearance.names[i]))),
            onChanged: loading || !active ? null : (v) => setState(() => skin = v ?? 0)),
          const SizedBox(height: 12),
          const Text('All themes keep the standard pad size, spacing and all 50 pads per bank. Hold an assigned pad to set independent pitch, speed and EQ.'),
          const Divider(height: 26),
          Row(children: [
            const Icon(Icons.workspace_premium_outlined, size: 19),
            const SizedBox(width: 8),
            Expanded(child: Text(active ? 'Premium Access · ${premiumRemaining(expires)}' : 'Premium access expired',
              style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
          if (active && !extended) ...[
            const SizedBox(height: 8),
            Text('Watch one optional rewarded ad to add ${widget.extensionHours} hours to your remaining access. Banner ads remain.'),
            const SizedBox(height: 8),
            SizedBox(width: double.infinity, child: OutlinedButton.icon(
              onPressed: loading ? null : extend,
              icon: loading ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.play_circle_outline),
              label: Text(loading ? 'Loading ad…' : 'Watch Ad · +${widget.extensionHours} Hours'))),
          ] else if (active) const Padding(padding: EdgeInsets.only(top: 8),
            child: Text('Extension used · Enjoy your remaining access.')),
        ])),
      actions: [TextButton(onPressed: loading ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: loading || !active ? null : () => Navigator.pop(context, PremiumAppearance(skin)), child: const Text('Save'))]));
  }
}

class PadEffectsDialog extends StatefulWidget {
  const PadEffectsDialog({super.key, required this.initial});
  final PadEffects initial;
  @override State<PadEffectsDialog> createState() => _PadEffectsDialogState();
}
class _PadEffectsDialogState extends State<PadEffectsDialog> {
  late double pitch = widget.initial.pitch, speed = widget.initial.speed,
    bass = widget.initial.bass, mid = widget.initial.mid, treble = widget.initial.treble;
  Widget control(String name, double value, double min, double max, int divisions, String unit, ValueChanged<double> change) =>
    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('$name  ${value.toStringAsFixed(unit == '×' ? 2 : 1)} $unit'),
      Slider(value: value, min: min, max: max, divisions: divisions, onChanged: change),
    ]);
  @override Widget build(BuildContext context) => AlertDialog(
    title: const Text('Pitch, Speed & EQ'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      control('Pitch', pitch, -12, 12, 48, 'ST', (v) => setState(() => pitch = v)),
      control('Speed', speed, .5, 2, 30, '×', (v) => setState(() => speed = v)),
      const Divider(),
      const Text('3-band EQ · ±6 dB'),
      control('Bass', bass, -6, 6, 24, 'dB', (v) => setState(() => bass = v)),
      control('Mid', mid, -6, 6, 24, 'dB', (v) => setState(() => mid = v)),
      control('Treble', treble, -6, 6, 24, 'dB', (v) => setState(() => treble = v)),
      Wrap(spacing: 5, children: [
        TextButton(onPressed: () => setState(() { pitch = -4; }), child: const Text('Deep voice')),
        TextButton(onPressed: () => setState(() { bass = 0; mid = 3; treble = 1; }), child: const Text('Dialogue EQ')),
        TextButton(onPressed: () => setState(() { pitch = 0; speed = 1; bass = 0; mid = 0; treble = 0; }), child: const Text('Reset')),
      ]),
      const Text('Pitch and speed are independent. EQ uses supported device bands; boosts reduce output headroom. Save the effects and pad settings to apply changes, including during playback.', style: TextStyle(fontSize: 12)),
    ])),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(context, PadEffects(pitch: pitch, speed: speed, bass: bass, mid: mid, treble: treble)), child: const Text('Save'))]);
}
