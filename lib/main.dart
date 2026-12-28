import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable, compute;
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'factory_sounds.dart';
import 'privacy_policy.dart';
import 'audio_trim.dart';
import 'audio_library.dart';
import 'premium_tools.dart';
import 'premium_hub.dart';
import 'subscription_access.dart';
import 'metal_console.dart';
import 'flight_case.dart';
import 'studio_console.dart';
import 'percussion_deck.dart';
import 'sliding_label.dart';
import 'orchid_ui.dart';
import 'ad_delivery.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  // The native activity configures backwards-compatible edge-to-edge.
  // Explicitly keep Flutter in the same mode after the engine attaches.
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  // The hardware skin is independent of the fixed secondary-page palette.
  SystemChrome.setSystemUIOverlayStyle(_systemBars);
  runApp(const SoundPadApp());
}

// Android WindowCompat owns edge-to-edge window setup; Flutter owns icon contrast.
// SafeArea keeps the playable surface outside system bars and display cutouts.
const _systemBars = SystemUiOverlayStyle(
  statusBarIconBrightness: Brightness.dark,
  statusBarBrightness: Brightness.light,
  systemNavigationBarIconBrightness: Brightness.dark,
  systemNavigationBarContrastEnforced: false,
);

// Read the preference saved by existing free users on the Play Store.
const _legacyCharcoalThemeKey = 'soundboard_charcoal_theme';

const _percussionSystemBars = SystemUiOverlayStyle(
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarIconBrightness: Brightness.light,
  systemNavigationBarContrastEnforced: false,
);
bool _isCharcoal(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

const colors = <Color>[
  Color(0xffff55d8), Color(0xff9775ff), Color(0xff328aff),
  Color(0xff34d8ee), Color(0xff24e1a9), Color(0xffa7e96c),
  Color(0xffffcf66), Color(0xffff8296),
];
const idleColors = <Color>[
  Color(0xfff2b6e8), Color(0xffd7c8f5), Color(0xffb5d2f6),
  Color(0xffb7e7ee), Color(0xffb1e9d7), Color(0xffd9ecc1),
  Color(0xfff2dfba), Color(0xfff4c8d5),
];

const padsPerBank = 50;
const legacyPadsPerBank = 24;
const padPalette = [0,1,2,3,4,2,1,0,6,4,0,1,3,1,6,4,2,0,0,1,4,3,2,6];

// Restore the original free Charcoal hardware only. Modal routes continue
// to use the fixed charcoal and copper secondary palette.
final _originalCharcoalBoardTheme = ThemeData(
  useMaterial3: true,
  fontFamily: 'Roboto',
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xffb29be7),
    brightness: Brightness.dark,
    surface: const Color(0xff252330),
  ),
  scaffoldBackgroundColor: const Color(0xff111014),
);

// Percussion Pro uses its fixed hardware finish, not an app-wide appearance setting.
final _percussionChassisTheme = ThemeData(
  useMaterial3: true,
  fontFamily: 'Roboto',
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xffb29be7),
    brightness: Brightness.dark,
    surface: const Color(0xff202122),
  ),
  scaffoldBackgroundColor: const Color(0xff151617),
);

class SoundPadApp extends StatelessWidget {
  const SoundPadApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Soundboard X',
    theme: ThemeData(
      useMaterial3: true,
      fontFamily: 'Roboto',
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff8794b1)),
      scaffoldBackgroundColor: const Color(0xffe2e6ef),
    ),
    themeMode: ThemeMode.light,
    themeAnimationDuration: Duration.zero,
    builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
      value: _systemBars,
      child: child ?? const SizedBox.shrink(),
    ),
    home: const Board(),
  );
}

class Pad {
  Pad(this.colorIndex, {this.file, this.name = '', this.loop = false, this.volume = 1.0,
    this.trimStartMs = 0, this.trimEndMs, this.effects = const PadEffects()});
  int colorIndex;
  String? file;
  String name;
  bool loop;
  double volume;
  int trimStartMs;
  int? trimEndMs;
  PadEffects effects;
  Map<String, dynamic> toJson() => {
    'file': file, 'name': name, 'color': colorIndex, 'loop': loop, 'volume': volume,
    'trimStartMs': trimStartMs, 'trimEndMs': trimEndMs,
    if (!effects.isDefault) 'premiumEffects': effects.toJson(),
  };
  factory Pad.fromJson(Map<String, dynamic> data) => Pad(
    ((data['color'] as int?) ?? 0).clamp(0, colors.length - 1).toInt(),
    file: data['file'] as String?,
    name: (data['name'] as String?) ?? '',
    loop: (data['loop'] as bool?) ?? false,
    volume: ((data['volume'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0).toDouble(),
    trimStartMs: (data['trimStartMs'] as int?) ?? 0,
    trimEndMs: data['trimEndMs'] as int?,
    effects: PadEffects.fromJson(data['premiumEffects']),
  );
}

class PadBank {
  PadBank(this.id, this.name);
  final int id;
  String name;
  int padKey(int slot) => id * padsPerBank + slot;
}

final _safeAudioName = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.-]{0,159}$');
bool validBackupName(String name) =>
    _safeAudioName.hasMatch(name) && !name.contains('..');

// Parse the entire snapshot before changing any live state.
Map<String, dynamic> _decodeBoard(String encoded) {
  final data = jsonDecode(encoded) as Map<String, dynamic>;
  final entries = data['banks'] as List<dynamic>;
  if (entries.isEmpty) throw const FormatException('Empty board');
  final ids = <int>{};
  for (final entry in entries) {
    final item = Map<String, dynamic>.from(entry as Map);
    final id = item['id'] as int;
    if (id < 0 || id >= 1000000000 || !ids.add(id) ||
        (item['name'] as String).trim().isEmpty) {
      throw const FormatException('Invalid bank');
    }
    final list = item['pads'] as List<dynamic>;
    if (list.length != legacyPadsPerBank && list.length != padsPerBank) {
      throw const FormatException('Invalid pad count');
    }
    for (final value in list) {
      final pad = Pad.fromJson(Map<String, dynamic>.from(value as Map));
      if (pad.file != null && !validBackupName(pad.file!)) {
        throw const FormatException('Invalid audio path');
      }
    }
  }
  if (data['nextId'] != null && data['nextId'] is! int ||
      data['selected'] != null && data['selected'] is! int ||
      data['mix'] != null && data['mix'] is! bool) {
    throw const FormatException('Invalid board settings');
  }
  return data;
}


Set<String> _snapshotFilesFromData(Map<String, dynamic> data) {
  final files = <String>{};
  for (final bank in data['banks'] as List<dynamic>) {
    for (final pad in (bank as Map)['pads'] as List<dynamic>) {
      final file = (pad as Map)['file'];
      if (file is String) files.add(file);
    }
  }
  return files;
}

Set<String> _decodeSnapshotFiles(String encoded) =>
    _snapshotFilesFromData(_decodeBoard(encoded));

String _encodeBoardSnapshot(Map<String, dynamic> data) => jsonEncode(data);

Future<Map<String, dynamic>> _readBoardSnapshot(String encoded) async {
  if (encoded.length >= 131072) return await compute(_decodeBoard, encoded);
  return _decodeBoard(encoded);
}

class Board extends StatefulWidget {
  const Board({super.key});
  @override
  State<Board> createState() => _BoardState();
}

class _PreparedPad {
  const _PreparedPad(this.player, this.file, this.start, this.end, this.loop, this.volume);
  final AudioPlayer player;
  final String file;
  final int start;
  final int? end;
  final bool loop;
  final double volume;
  bool matches(Pad pad) => file == pad.file && start == pad.trimStartMs &&
      end == pad.trimEndMs && loop == pad.loop && volume == pad.volume;
}

// Manual audition session: only the dialog's explicit Restart button may
// initiate playback. Neither a completed sound nor a slider change can do so.
class _EffectPreviewSession {
  _EffectPreviewSession(this.index, this.epoch);
  final int index;
  int epoch;
  AudioPlayer? player;
  int? ticket;
}

class _BoardState extends State<Board> with WidgetsBindingObserver {
  final banks = <PadBank>[PadBank(0, 'Main')];
  final pads = <int, Pad>{for (var i = 0; i < padsPerBank; i++) i: Pad(padPalette[i % padPalette.length])};
  final players = <int, AudioPlayer>{};
  final loaded = <int, String?>{};
  final _prepared = <int, _PreparedPad>{};
  Timer? _warmTimer;
  bool _warming = false, _warmRequested = false;
  bool _startupWarm = false;
  int _warmGeneration = 0;
  int? _warmAnchor;
  bool get _canWarm => mounted && (ready || _startupWarm) && !mix && !editing && !stopping &&
      pending.isEmpty && (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed ||
      WidgetsBinding.instance.lifecycleState == null);

  int currentBankId = 0;
  final _flightBankSignal = ValueNotifier<(int, double?)?>(null);

  double? flightBankSignal() {
    final signal = _flightBankSignal.value;
    return signal != null && signal.$1 == currentBankId ? signal.$2 : null;
  }

  void updateFlightBankSignal(int bankId, double? amplitude) {
    if (mounted) _flightBankSignal.value = (bankId, amplitude);
  }
  int nextBankId = 1;
  bool factorySoundsInstalled = false;
  int get bankIndex => banks.indexWhere((bank) => bank.id == currentBankId);
  PadBank get currentBank => banks[bankIndex];
  final playerSubscriptions = <int, StreamSubscription<PlayerState>>{};
  _BoardSearchPlayback? _searchPlayback;
  final _padScroll = ScrollController();
  int _gridColumns = 3;
  double _gridStride = 0;

  AudioPlayer playerFor(int index, {AudioPlayer? prepared}) => players.putIfAbsent(index, () {
    final player = prepared ?? AudioPlayer();
    playerSubscriptions[index] = player.playerStateStream.listen((state) {
      if (!mounted || !identical(players[index], player) ||
          !pads.containsKey(index) || pending.containsKey(index)) return;
      final ticket = playTickets[index];
      if (ticket == null) return;
      final audibleIntent = state.playing &&
          state.processingState != ProcessingState.completed &&
          state.processingState != ProcessingState.idle &&
          !stopping && (mix || soloPad == index);
      // Rebuild on ready/buffering transitions as well, so the LED pulse
      // follows actual playback, not just the selection state.
      setState(() {
        if (audibleIntent) {
          active.add(index);
        } else {
          active.remove(index);
        }
      });
      _publishSearchPlayback();
      if (state.processingState == ProcessingState.completed) {
        releaseCompleted(index, player, ticket);
      }
    });
    return player;
  });

  // Keep at most two silent, streaming players ready in Solo mode.
  // Preparation is independent of the playback command queue, so an
  // unexpected tap never waits for a different pad to finish preloading.
  void _clearPrepared() {
    _warmTimer?.cancel();
    _warmTimer = null;
    _warmGeneration++;
    _warmRequested = false;
    _warmAnchor = null;
    for (final entry in _prepared.values) {
      unawaited(entry.player.dispose().catchError((Object _) {}));
    }
    _prepared.clear();
  }

  void _scheduleWarm([int? anchor]) {
    _warmTimer?.cancel();
    if (anchor != null) _warmAnchor = anchor;
    if (!_canWarm) return;
    if (_warming) { _warmRequested = true; return; }
    _warmRequested = false;
    _warmTimer = Timer(const Duration(milliseconds: 180), () {
      _warmTimer = null;
      if (_canWarm && !_warming) unawaited(_warmUpcoming());
    });
  }

  Future<void> _warmUpcoming() async {
    if (!_canWarm || _warming) return;
    _warming = true;
    final generation = _warmGeneration;
    final bankId = currentBankId;
    final base = bankId * padsPerBank;
    final anchor = _warmAnchor;
    final first = anchor != null && anchor ~/ padsPerBank == bankId
        ? (anchor % padsPerBank + 1) % padsPerBank : 0;
    bool valid() => _canWarm && generation == _warmGeneration && currentBankId == bankId;
    try {
      final targets = <int>[];
      for (var i = 0; i < padsPerBank && targets.length < 2; i++) {
        final index = base + (first + i) % padsPerBank;
        if (pads[index]?.file != null && !players.containsKey(index)) targets.add(index);
      }
      for (final index in _prepared.keys.toList()) {
        if (!valid()) break;
        final entry = _prepared[index];
        if (entry == null) continue;
        final pad = pads[index];
        if (!targets.contains(index) || pad == null || !entry.matches(pad)) {
          _prepared.remove(index);
          try { await entry.player.dispose(); } catch (_) {}
        }
      }
      for (final index in targets) {
        if (!valid()) break;
        if (_prepared.containsKey(index)) continue;
        final pad = pads[index];
        final file = pad?.file;
        if (pad == null || file == null || players.containsKey(index)) continue;
        final player = AudioPlayer();
        final entry = _PreparedPad(player, file, pad.trimStartMs, pad.trimEndMs, pad.loop, pad.volume);
        var keep = false;
        try {
          if (!await validateAudioFile(file) || !valid()) continue;
          await player.setVolume(0).timeout(const Duration(seconds: 4));
          await _prepareSource(player, entry.file, entry.start, entry.end);
          if (!valid()) continue;
          await player.setLoopMode(entry.loop ? LoopMode.one : LoopMode.off)
              .timeout(const Duration(seconds: 4));
          // Newly loaded sources already start at zero. Avoid a second
          // native seek unless the decoder reports a different position.
          if (player.position != Duration.zero) {
            await player.seek(Duration.zero).timeout(const Duration(seconds: 4));
          }
          final latest = pads[index];
          if (valid() && latest != null && entry.matches(latest) &&
              !players.containsKey(index) && player.processingState == ProcessingState.ready) {
            _prepared[index] = entry;
            keep = true;
          }
        } catch (_) {
          // A failed warm-up never blocks or disables normal playback.
        } finally {
          if (!keep) {
            try { await player.dispose(); } catch (_) {}
          }
        }
      }
    } catch (_) {
      // Optional preloading must not surface as an unhandled playback error.
    } finally {
      _warming = false;
      // A tap or bank change may have requested a new window during decoding.
      if (_warmRequested || (generation == _warmGeneration && _warmAnchor != anchor)) {
        _warmRequested = false;
        _scheduleWarm();
      }
    }
  }

  Future<void> _prepareSource(AudioPlayer player, String file, int start, int? end) async {
    if (start > 0 || end != null) {
      // Use the same indexed original-source duration as the trim editor,
      // including variable-bitrate MP3s; don't validate against a different
      // fast-seek timeline before loading the selected clip.
      final duration = await player.setAudioSource(trimOriginalSource(pathFor(file)))
          .timeout(const Duration(seconds: 12));
      final full = duration?.inMilliseconds;
      if (start < 0 || (end != null && end <= start) ||
          (full != null && (start >= full || (end != null && end > full)))) {
        throw StateError('Trim range is outside the audio duration.');
      }
      // Use exactly the same source and original-file bounds as the editor.
      await loadTrimClip(player, pathFor(file), start, end);
    } else {
      await player.setFilePath(pathFor(file), initialPosition: Duration.zero)
          .timeout(const Duration(seconds: 12));
    }
  }

  // A pending request is a ticket, not a count. New taps replace old requests.
  final pending = <int, int>{};
  final playTickets = <int, int>{};
  _EffectPreviewSession? _effectPreviewSession;
  int tapSerial = 0;
  int? soloPad;
  Future<void> playbackQueue = Future<void>.value();
  final busy = <int>{};
  final active = <int>{};
  SharedPreferences? prefs;
  Directory? audioDirectory;
  bool ready = false;
  bool editing = false;
  bool stopping = false;
  bool mix = false;
  bool keepScreenAwake = false;
  bool adsAllowed = false;
  // Consent and the remote switch are independent gates.
  bool remoteAdsEnabled = false;
  bool _remoteAdsResolved = false;
  final _padBannerPermission = ValueNotifier<bool>(false);
  late final _PadBannerCache _padBannerCache = _PadBannerCache(_padBannerPermission);
  void _syncPadBannerPermission() {
    _padBannerPermission.value = Platform.isAndroid && adsAllowed &&
        remoteAdsEnabled && !subscription.adFree;
  }
  // Wait for the activated Firebase/default decision before any reward request.
  bool rewardedEnabled = false;
  static const int premiumHours = PremiumReward.hoursPerAd;
  int premiumUntil = 0, premiumRewardCount = 0;
  bool premiumRewardBusy = false;
  bool premiumRestorePending = false, premiumAnchorPending = false;
  bool _premiumRestoreInFlight = false;
  final _premiumRestoreClock = Stopwatch()..start();
  int _premiumRestoreAfter = 0;
  bool premiumSession = false;
  int premiumSkin = 0;
  bool freeCharcoal = false;
  Timer? premiumTimer;
  final premiumAudio = PremiumAudio();
  final subscription = SubscriptionAccess();

  // Keep the user's pad gain separate from Android's media mute state.
  bool _mediaMuted = false;
  Timer? _mediaMuteTimer;
  bool _mediaMuteChecking = false;
  final _mediaGuarded = <AudioPlayer>{};
  // An unsaved Pad Settings gain is audible only for the edited pad.
  (int, double)? _padVolumeDraft;
  double _padGain(int index, Pad pad) {
    final draft = _padVolumeDraft;
    return draft != null && draft.$1 == index ? draft.$2 : pad.volume;
  }

  Future<bool> _readMediaMuted() async {
    if (!Platform.isAndroid) return false;
    try {
      final muted = await _supportChannel.invokeMethod<bool>('isMediaMuted')
          .timeout(const Duration(milliseconds: 200));
      if (muted != null) _mediaMuted = muted;
    } catch (_) {
      // Preserve the last known state if the platform query is unavailable.
    }
    return _mediaMuted;
  }

  Future<void> _applyMediaGain(AudioPlayer player, double gain, bool muted) async {
    final target = muted ? 0.0 : gain.clamp(0.0, 1.0).toDouble();
    if (muted || player.volume != target) {
      await player.setVolume(target).timeout(const Duration(seconds: 4));
    }
    if (muted) {
      _mediaGuarded.add(player);
    } else {
      _mediaGuarded.remove(player);
    }
  }

  void _watchMediaMute() {
    if (!Platform.isAndroid) return;
    _mediaMuteTimer ??= Timer.periodic(const Duration(milliseconds: 150), (_) {
      if (!mounted || stopping || (active.isEmpty && pending.isEmpty)) {
        _mediaMuteTimer?.cancel();
        _mediaMuteTimer = null;
        return;
      }
      if (!_mediaMuteChecking && pending.isEmpty) {
        unawaited(_syncMediaMute());
      }
    });
  }

  Future<void> _syncMediaMute() async {
    if (_mediaMuteChecking || !mounted) return;
    _mediaMuteChecking = true;
    try {
      final muted = await _readMediaMuted();
      if (!mounted || stopping || pending.isNotEmpty) return;
      final needsUpdate = active.any((index) {
        final p = players[index];
        return p != null && p.playing && (muted
          ? !_mediaGuarded.contains(p) || p.volume != 0
          : _mediaGuarded.contains(p));
      });
      if (!needsUpdate) return;
      await enqueuePlayback(() async {
        if (!mounted || stopping || pending.isNotEmpty) return;
        final currentMute = await _readMediaMuted();
        if (!mounted || stopping || pending.isNotEmpty) return;
        for (final index in active.toList()) {
          if (stopping || pending.isNotEmpty) break;
          final p = players[index];
          final pad = pads[index];
          if (p == null || pad == null || !p.playing) continue;
          if (currentMute ? !_mediaGuarded.contains(p) || p.volume != 0
              : _mediaGuarded.contains(p)) {
            await _applyMediaGain(p, _padGain(index, pad) * premiumAudio.scaleFor(p), currentMute);
          }
        }
      });
    } catch (_) {
      // Monitoring must not interrupt live playback.
    } finally {
      _mediaMuteChecking = false;
    }
  }

  bool get rewardTimeValid => PremiumClock.available && PremiumClock.nowMs < premiumUntil;
  bool get premiumTimeValid => subscription.active || subscription.review.active || rewardTimeValid;
  bool get audioIdle => active.isEmpty && pending.isEmpty && !stopping &&
      !players.values.any((p) => p.playing);
  // Expiry blocks new premium playback without stopping a song already playing.
  bool get premiumActive => premiumTimeValid;
  void refreshPremium() {
    if (!mounted) return;
    final preview = _effectPreviewSession;
    if (preview != null && !premiumTimeValid) {
      // No new preview can start after access expires. Keep repeat disabled
      // until the dialog's normal close/rollback path restores the pad.
      _effectPreviewSession = null;
    }
    final next = premiumTimeValid;
    if (next != premiumSession && !editing) setState(() => premiumSession = next);
  }
  // Rebase a saved UTC expiry after reboot. A missing time signal is
  // pending, NOT an expired grant: keep free audio usable and never ask
  // the user to watch a replacement ad while restoration is pending.
  Future<void> restorePremiumTimer({bool force = false}) async {
    if (!Platform.isAndroid || !mounted || premiumRewardBusy || _premiumRestoreInFlight ||
        (!force && _premiumRestoreClock.elapsedMilliseconds < _premiumRestoreAfter)) return;
    _premiumRestoreInFlight = true;
    _premiumRestoreAfter = _premiumRestoreClock.elapsedMilliseconds + 30000;
    try {
      final clockReady = await PremiumClock.sync();
      final data = clockReady ? await PremiumAccessStore.read() : null;
      if (!mounted || premiumRewardBusy) return;
      setState(() {
        final until = data?['until'];
        if (data?['status'] == 'active' && until is int &&
            data?['boot'] == PremiumClock.boot && until > PremiumClock.nowMs &&
            until - PremiumClock.nowMs <= const Duration(hours: 48).inMilliseconds) {
          premiumUntil = until;
          final count = data?['rewardCount'];
          // Fail closed on malformed eligibility; preserve earned time.
          premiumRewardCount = count is int && count >= 0 && count <= PremiumReward.maxAds
            ? count : PremiumReward.maxAds;
          premiumRestorePending = false;
          premiumAnchorPending = data?['needsAnchor'] == true;
        } else if (data?['status'] == 'none' ||
            (data?['status'] == 'active' && until is int && until <= PremiumClock.nowMs)) {
          premiumUntil = 0;
          premiumRewardCount = 0;
          premiumRestorePending = false;
          premiumAnchorPending = false;
        } else {
          // A temporary bridge/storage/time-signal error cannot erase
          // access we already know is valid in this process.
          premiumRestorePending = !rewardTimeValid;
          premiumAnchorPending = rewardTimeValid;
        }
        premiumSession = premiumTimeValid;
      });
    } finally {
      _premiumRestoreInFlight = false;
    }
  }

  Future<bool> storePremiumAccess(int until, int rewardCount) async {
    try {
      // Persist expiry and reward count together, so a restart
      // cannot reset the reward limit for the same access period.
      if (!PremiumClock.available || until <= PremiumClock.nowMs) return false;
      // Retry the same absolute deadline once after a transient write
      // failure; a retry never grants additional hours.
      final boot = PremiumClock.boot;
      if (!await PremiumAccessStore.save(until, rewardCount, boot) &&
          !await PremiumAccessStore.save(until, rewardCount, boot)) return false;
      if (!mounted) return false;
      setState(() {
        premiumUntil = until;
        premiumRewardCount = rewardCount;
        premiumRestorePending = false;
        premiumAnchorPending = false;
        premiumSession = true;
      });
      return true;
    } catch (_) { return false; }
  }

  // Playback is not an ad-availability gate. Confirm the user's choice
  // first, then stop sounds only once a rewarded ad is actually ready to show.
  Future<bool?> _watchPremiumReward(bool Function() allowed, {
    required Future<bool> Function() onEarned, bool showLoading = false,
    bool direct = false, VoidCallback? onAudioStopped}) async {
    if (!mounted || !allowed()) return false;
    if (!direct && !audioIdle) {
      final confirmed = await showOrchidDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Song is playing'),
          content: const Text('A song is currently playing. Watching an ad will stop all playing sounds. Do you want to watch the ad?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Watch ad')),
          ],
        ),
      );
      if (confirmed != true) return null;
    }
    if (!mounted || !allowed()) return false;
    bool cancelled = false, loadingClosed = false;
    ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? loading;
    if (showLoading && !PremiumReward.readyToShow) {
      final messenger = ScaffoldMessenger.of(context);
      messenger.clearSnackBars();
      messenger.removeCurrentSnackBar();
      final notice = messenger.showSnackBar(SnackBar(
        content: const Text('Loading rewarded ad…'),
        duration: const Duration(seconds: 85),
        action: SnackBarAction(label: 'Cancel', onPressed: () => cancelled = true),
      ));
      loading = notice;
      unawaited(notice.closed.then<void>((_) { loadingClosed = true; }));
    }
    void closeLoading() {
      final notice = loading;
      if (!cancelled && !loadingClosed && notice != null && mounted) {
        loadingClosed = true;
        notice.close();
      }
    }
    bool canShow() => !cancelled && mounted && allowed();
    try {
      final earned = await PremiumReward.watch(canShow, onEarned: onEarned, beforeShow: () async {
        closeLoading();
        if (!canShow()) return false;
        if (!audioIdle) {
          await stopAll();
          if (audioIdle) onAudioStopped?.call();
        }
        return audioIdle && canShow();
      });
      return cancelled ? null : earned;
    } finally {
      closeLoading();
    }
  }

  Future<DateTime?> extendPremium({bool Function()? stillAllowed, bool direct = false,
      VoidCallback? onAudioStopped}) async {
    bool entryActive() => mounted && !stopping && (stillAllowed?.call() ?? true);
    if (!entryActive()) return null;
    if (!mounted || subscription.adFree || premiumRewardBusy || _premiumRestoreInFlight ||
        !rewardTimeValid || premiumRewardCount >= PremiumReward.maxAds) return null;
    if (!rewardedEnabled || !adsAllowed || !PremiumReward.available) {
      message('Rewarded ads are unavailable. Your existing access remains.'); return null;
    }
    premiumRewardBusy = true;
    try {
      if (!await AdDelivery.validatedInternet()) {
        if (entryActive()) message('Connect to the internet to watch an ad.');
        return null;
      }
      if (!entryActive() || !await PremiumClock.sync() || !entryActive() || !rewardTimeValid || premiumRewardCount >= PremiumReward.maxAds) return null;
      if (!await PremiumAccessStore.prepare(PremiumClock.boot)) {
        if (mounted) message('Premium time could not be verified. Your existing access remains.');
        return null;
      }
      if (!entryActive() || !rewardTimeValid || premiumRewardCount >= PremiumReward.maxAds) return null;
      final previousUntil = premiumUntil;
      final previousCount = premiumRewardCount;
      bool allowed() => entryActive() && editing && rewardTimeValid &&
          rewardedEnabled && adsAllowed && !subscription.adFree &&
          premiumRewardCount == previousCount && previousCount < PremiumReward.maxAds && premiumUntil == previousUntil;
      int? grantedUntil;
      final earned = await _watchPremiumReward(allowed, showLoading: direct, direct: direct,
          onAudioStopped: onAudioStopped, onEarned: () async {
        if (!await PremiumClock.sync()) return false;
        final until = (previousCount == 0 ? PremiumClock.nowMs : math.max(previousUntil, PremiumClock.nowMs)) +
            Duration(hours: premiumHours).inMilliseconds;
        final saved = await storePremiumAccess(until, previousCount + 1);
        if (saved) grantedUntil = until;
        return saved;
      });
      if (!mounted || earned == null) return null;
      if (!earned || grantedUntil == null) {
        final wait = await PremiumReward.retryAfterMs();
        if (mounted) message(wait != null && wait > 0
          ? 'Extension unavailable or not earned. Try again in ${(wait / 1000).ceil()}s. Existing access remains.'
          : 'Extension unavailable or not earned. Your existing access remains.');
        return null;
      }
      return DateTime.fromMillisecondsSinceEpoch(grantedUntil!);
    } finally { premiumRewardBusy = false; }
  }

  Future<void> openMembershipDetails() async {
    if (!mounted || stopping) return;
    if (!subscription.active) {
      if (premiumTimeValid) await openPremium();
      else message('Open Settings to choose a subscription.');
      return;
    }
    final openTools = await showOrchidPage<bool>(context: context,
      builder: (_) => SubscriptionDetailsDialog(
        subscription: subscription,
        onManage: () => unawaited(openSupportLink('manage-subscription'))));
    if (mounted && openTools == true && premiumTimeValid) {
      await openPremium();
    }
  }

  void _subscriptionChanged() {
    if (!mounted) return;
    _syncPadBannerPermission();
    if (subscription.adFree) PremiumReward.clear();
    setState(() {
      premiumSession = premiumTimeValid;
    });
  }

  // A rewarded unlock requires an explicit Watch Ad choice in Settings or
  // the locked pad tools dialog. It never bypasses ad consent.
  // Null means the user cancelled the playing-song confirmation or left the editor.
  Future<bool?> unlockPremiumReward({bool Function()? stillAllowed,
      void Function(String)? onFailure, Future<int?>? preparedTime}) async {
    bool fail(String text) {
      debugPrint('[Rewarded unlock] $text');
      onFailure?.call(text);
      if (mounted) message(text);
      return false;
    }
    bool entryActive() => mounted && !stopping && (stillAllowed?.call() ?? true);
    if (!entryActive()) return null;
    if (premiumTimeValid) return true;
    if (premiumRestorePending || _premiumRestoreInFlight) {
      message('Your previous Premium access is being restored. No ad is needed.');
      if (premiumRestorePending) unawaited(restorePremiumTimer(force: true));
      return false;
    }
    if (premiumRewardBusy || subscription.adFree) return false;
    if (!rewardedEnabled || !adsAllowed || !PremiumReward.available) {
      message('Rewarded ads are unavailable. Free tools remain available.');
      return false;
    }
    premiumRewardBusy = true;
    try {
      // The connection may have been lost after the confirmation dialog.
      if (!await AdDelivery.validatedInternet()) {
        if (!entryActive()) return null;
        return fail('Connect to the internet to watch an ad.');
      }
      if (!entryActive()) return null;
      if (!await PremiumClock.sync() || !mounted) {
        return fail('Could not verify Premium time. Please try again.');
      }
      if (!entryActive()) return null;
      if (premiumTimeValid) return true;
      // Secure a trusted expiry anchor before showing an ad. A network
      // outage during/after the ad cannot prevent the time calculation.
      final warmedBoot = preparedTime == null ? null : await preparedTime;
      if (!entryActive()) return null;
      if (premiumTimeValid) return true;
      if (warmedBoot != PremiumClock.boot &&
          !await PremiumAccessStore.prepare(PremiumClock.boot)) {
        return fail('Premium time unavailable. Check your connection and retry.');
      }
      if (!entryActive()) return null;
      if (premiumTimeValid) return true;
      bool allowed() => entryActive() && editing && !rewardTimeValid &&
          !premiumRestorePending && !_premiumRestoreInFlight &&
          rewardedEnabled && adsAllowed && !subscription.adFree;
      final earned = await _watchPremiumReward(allowed, showLoading: true, onEarned: () async {
        if (!await PremiumClock.sync()) return false;
        final until = PremiumClock.nowMs + Duration(hours: premiumHours).inMilliseconds;
        return storePremiumAccess(until, 1);
      });
      if (!mounted) return false;
      if (premiumTimeValid) return true;
      if (!entryActive() || earned == null) return null;
      if (!earned) {
        // A separate, rate-limited courtesy pass only after a real SDK
        // failure. No grant on skip, cancel, consent/clock/cooldown blocks.
        if (PremiumReward.technicalFailure && allowed() &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
            await ConsentInformation.instance.canRequestAds() && allowed()) {
          final until = await PremiumAccessStore.grantFallback(PremiumClock.boot);
          if (mounted && until != null && until > PremiumClock.nowMs) {
            setState(() {
              premiumUntil = until;
              premiumRewardCount = 0;
              premiumRestorePending = false;
              premiumAnchorPending = false;
              premiumSession = true;
            });
            message('Ad unavailable. Enjoy 25 minutes of complimentary Premium access.');
            return true;
          }
        }
        final wait = await PremiumReward.retryAfterMs();
        final reason = PremiumReward.lastFailure ?? 'Ad not completed or unavailable.';
        return fail(!PremiumReward.offlineFailure && wait != null && wait > 0
          ? '$reason Retry in ${(wait / 1000).ceil()}s.' : reason);
      }
      return true;
    } finally {
      premiumRewardBusy = false;
    }
  }

  // Free board themes must be available without any entitlement or ad.
  Future<void> chooseFreeTheme() async {
    if (!mounted || stopping || !ready) return;
    final selected = await showOrchidPage<bool>(context: context,
      builder: (pageContext) => ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
        children: [
          Row(children: [
            const Expanded(child: Text('Free themes', style: TextStyle(
              fontSize: 23, fontWeight: FontWeight.w800))),
            IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(pageContext),
              icon: const Icon(Icons.close)),
          ]),
          const SizedBox(height: 12),
          for (final option in [false, true])
            ListTile(
              leading: Icon(option ? Icons.dark_mode_outlined : Icons.light_mode_outlined),
              title: Text(option ? 'Default Dark Theme' : 'Default Light Theme'),
              subtitle: const Text('Free'),
              selected: (!premiumSession || premiumSkin == 0) && freeCharcoal == option,
              trailing: Icon((!premiumSession || premiumSkin == 0) && freeCharcoal == option
                  ? Icons.radio_button_checked : Icons.radio_button_unchecked),
              onTap: () => Navigator.pop(pageContext, option),
            ),
          const SizedBox(height: 8),
        ],
      ));
    if (!mounted || selected == null || stopping) return;
    if (freeCharcoal == selected && premiumSkin == 0) return;
    setState(() {
      freeCharcoal = selected;
      premiumSkin = 0;
    });
    try {
      await save();
    } catch (_) {
      _rollbackBoard();
      message('Could not save theme preference.');
    }
  }

  // An already unlocked user goes straight to the tools page.
  Future<void> openPremiumHub() async {
    if (!mounted || !ready || editing || stopping) return;
    _clearPrepared();
    setState(() => editing = true);
    try {
      if (subscription.plansIncomplete || !adsAllowed) _requestNetworkRecovery();
      unawaited(_checkNetwork());
      await showOrchidPage<void>(context: context, builder: (_) => PremiumHubPage(
        subscription: subscription, availability: _adAvailability,
        rewardActive: () => rewardTimeValid,
        rewardCount: () => premiumRewardCount,
        remaining: () => rewardTimeValid
          ? math.max(0, (premiumUntil - PremiumClock.nowMs + 59999) ~/ 60000) : 0,
        restoring: () => premiumRestorePending || _premiumRestoreInFlight,
        online: () => _onlineForReward,
        canReward: () => _onlineForReward && rewardedEnabled && adsAllowed &&
          !subscription.adFree && PremiumReward.available && !premiumRewardBusy &&
          !_premiumRestoreInFlight && !premiumRestorePending,
        onUnlock: (allowed) => unlockPremiumReward(stillAllowed: allowed),
        onExtend: (allowed) => extendPremium(stillAllowed: allowed),
        onRestoreTime: () async { await restorePremiumTimer(force: true); },
        onTools: openPremium,
        onManage: () { unawaited(openSupportLink('manage-subscription')); },
      ));
    } finally {
      if (mounted) { setState(() => editing = false); _scheduleWarm(soloPad); }
    }
  }

  Future<void> openPremium() async {
    if (!mounted || stopping) return;
    if (!premiumTimeValid) {
      message('Premium access has ended. Open Settings to unlock again.');
      return;
    }
    await playbackQueue.catchError((Object _) {});
    if (!mounted || !premiumTimeValid || stopping) return;
    final complimentary = !subscription.active && subscription.review.active;
    final subscribed = subscription.active || complimentary;
    final result = await showOrchidPage<PremiumAppearance>(context: context,
      builder: (_) => PremiumAppearanceDialog(initial: PremiumAppearance(premiumSkin),
        expires: DateTime.fromMillisecondsSinceEpoch(premiumUntil),
        rewardCount: premiumRewardCount, onExtend: extendPremium,
        subscribed: subscribed, complimentary: complimentary,
        paidActive: () => complimentary ? subscription.review.active : subscription.active,
        paidPlan: () => subscription.membership?.planName,
        paidExpiry: () => subscription.membership?.expiryLocal,
        onManage: complimentary ? null : () {
          unawaited(openSupportLink('manage-subscription'));
        }));
    if (!mounted || result == null || !premiumTimeValid || stopping) return;
    setState(() { premiumSkin = result.skin; });
    try { await save(); } catch (_) { _rollbackBoard(); message('Could not save premium appearance.'); }
  }
  StreamSubscription<dynamic>? _remoteAdsSubscription;
  Timer? _networkMonitor;
  bool? _internetConnected;
  bool _networkChecking = false, _networkRecovering = false;
  bool _settingsOpen = false, _privacyFormOpen = false;
  bool _consentRefreshOk = false;
  Future<void>? _consentRefreshTask;
  int _networkEpoch = 0, _recoveryAttempts = 0, _recoverAfter = 0;
  final _networkClock = Stopwatch()..start();
  final _adAvailability = ValueNotifier<int>(0);
  VoidCallback? _warmOpenPadReward;
  bool get _onlineForReward => _internetConnected != false;

  void _notifyAdAvailability() {
    if (mounted) _adAvailability.value++;
  }

  bool get _networkForeground => mounted && Platform.isAndroid &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _requestNetworkRecovery() {
    _recoveryAttempts = 0;
    _recoverAfter = _networkClock.elapsedMilliseconds;
  }

  Future<void> _checkNetwork() async {
    if (!_networkForeground || _networkChecking) return;
    _networkChecking = true;
    try {
      final connected = await AdDelivery.validatedInternet();
      if (!_networkForeground) return;
      final previous = _internetConnected;
      if (previous != connected) {
        _internetConnected = connected;
        _padBannerCache.networkChanged(connected);
        _networkEpoch++;
        _notifyAdAvailability();
        if (!connected) {
          // Keep genuine rewarded callbacks alive; drop only unused cached ads.
          PremiumReward.clear();
          _consentRefreshOk = false;
        } else {
          _requestNetworkRecovery();
        }
      }
      if (connected && !_networkRecovering && !_privacyFormOpen &&
          !premiumRewardBusy && !subscription.purchasing &&
          _recoveryAttempts < 3 && _networkClock.elapsedMilliseconds >= _recoverAfter) {
        unawaited(_recoverNetwork(_networkEpoch));
      }
    } finally { _networkChecking = false; }
  }

  Future<void> _recoverNetwork(int epoch) async {
    if (_networkRecovering || !_networkForeground || _internetConnected != true) return;
    _networkRecovering = true;
    final attempt = ++_recoveryAttempts;
    bool current() => _networkForeground && _internetConnected == true && epoch == _networkEpoch;
    bool remoteOk = false;
    try {
      // Independent operations: Play billing is not a gate on consent or ads.
      final remoteWork = _supportChannel.invokeMethod<bool>('refreshRemoteAds')
          .timeout(const Duration(seconds: 15)).then<void>((ok) { remoteOk = ok == true; })
          .catchError((Object _) {});
      final billingWork = () async {
        await subscription.refresh(again: true, silent: true);
        if (current() && _settingsOpen && !subscription.active &&
            !subscription.purchasing && subscription.plansIncomplete) {
          await subscription.loadPlans();
        }
      }();
      final consentWork = () async {
        if (!_consentRefreshOk && current() && !_privacyFormOpen && !premiumRewardBusy) {
          await refreshAdConsent();
        } else if (current() && !_privacyFormOpen && !premiumRewardBusy) {
          await readAdConsent();
        }
      }();
      await Future.wait<void>([remoteWork, billingWork, consentWork]);
      if (current()) {
        if (premiumRestorePending || premiumAnchorPending) {
          unawaited(restorePremiumTimer(force: true));
        }
        if (adsAllowed && rewardedEnabled && !subscription.adFree) {
          _warmAdSdk();
          _warmOpenPadReward?.call();
          _warmSettingsReward();
        }
        _notifyAdAvailability();
        if (remoteOk && _consentRefreshOk &&
            (!_settingsOpen || subscription.active || !subscription.plansIncomplete)) {
          _recoveryAttempts = 3;
        }
      }
    } catch (_) {
      // A bounded retry below handles transient network/service failures.
    } finally {
      _networkRecovering = false;
      if (epoch == _networkEpoch) {
        _recoverAfter = _networkClock.elapsedMilliseconds + (attempt == 1 ? 15000 : 30000);
      }
    }
  }

  bool privacyRequired = false;
  int stopEpoch = 0;
  Future<void> saveQueue = Future<void>.value();
  String? _committedBoard;
  String? _previousBoard;
  Set<String> _committedFiles = <String>{};
  Set<String> _previousFiles = <String>{};
  bool _repairBoard = false;
  bool _storageError = false;

  File get _boardFile => File('${audioDirectory!.parent.path}/soundboard_state.json');
  File get _previousFile => File('${audioDirectory!.parent.path}/soundboard_state.previous.json');

  void _applyBoard(Map<String, dynamic> data) {
    final nextBanks = <PadBank>[];
    final nextPads = <int, Pad>{};
    var next = 1;
    for (final entry in data['banks'] as List<dynamic>) {
      final item = Map<String, dynamic>.from(entry as Map);
      final bank = PadBank(item['id'] as int, item['name'] as String);
      nextBanks.add(bank);
      final saved = item['pads'] as List<dynamic>;
      for (var slot = 0; slot < padsPerBank; slot++) {
        nextPads[bank.padKey(slot)] = slot < saved.length
            ? Pad.fromJson(Map<String, dynamic>.from(saved[slot] as Map))
            : Pad(padPalette[slot % padPalette.length]);
      }
      if (next <= bank.id) next = bank.id + 1;
    }
    final storedNext = data['nextId'] as int?;
    if (storedNext != null && storedNext > next) next = storedNext;
    final selected = data['selected'] as int?;
    banks..clear()..addAll(nextBanks);
    pads..clear()..addAll(nextPads);
    nextBankId = next;
    currentBankId = nextBanks.any((bank) => bank.id == selected)
        ? selected! : nextBanks.first.id;
    factorySoundsInstalled = data['factorySoundsInstalled'] == true;
    mix = (data['mix'] as bool?) ?? prefs?.getBool('mix') ?? false;
    premiumSkin = PremiumAppearance.readSkin(data['premiumSkin']);
    freeCharcoal = data['freeCharcoal'] is bool
        ? data['freeCharcoal'] as bool
        : (prefs?.getBool(_legacyCharcoalThemeKey) ?? false);
  }

  Future<void> _atomicWrite(File target, String encoded) async {
    final temp = File('${target.path}.tmp');
    // The temporary file is on the same filesystem; Android rename replaces
    // the destination atomically. The old state remains until that point.
    await temp.writeAsString(encoded, flush: true);
    await temp.rename(target.path);
  }

  Future<void> _commitBoard(String encoded) async {
    if (!_repairBoard && encoded == _committedBoard) return;
    final old = _committedBoard;
    final expired = _previousFiles;
    final nextFiles = encoded.length >= 131072
        ? await compute(_decodeSnapshotFiles, encoded)
        : _decodeSnapshotFiles(encoded);
    if (old != null) {
      await _atomicWrite(_previousFile, old);
      _previousBoard = old;
      _previousFiles = _committedFiles;
    } else {
      // On first save, a valid recovery copy also exists before publication.
      await _atomicWrite(_previousFile, encoded);
      _previousBoard = encoded;
      _previousFiles = nextFiles;
    }
    await _atomicWrite(_boardFile, encoded);
    _committedBoard = encoded;
    _committedFiles = nextFiles;
    _repairBoard = false;
    // Keep files referenced by either recovery generation. Only expired
    // references are reclaimed, never arbitrary unrecognized files.
    for (final name in expired.difference(_previousFiles).difference(_committedFiles)) {
      await deleteAudio(name);
    }
  }

  void _rollbackBoard() {
    final encoded = _committedBoard;
    if (encoded != null && mounted) {
      setState(() => _applyBoard(_decodeBoard(encoded)));
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _padBannerCache.start();
    subscription.addListener(_subscriptionChanged);
    subscription.start();
    initialize();
    premiumTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      subscription.tick();
      refreshPremium();
      if ((premiumRestorePending || premiumAnchorPending) && ready &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(restorePremiumTimer());
      }
    });
    if (Platform.isAndroid) {
      _startUpdateMonitor();
      _remoteAdsSubscription = const EventChannel('soundboard/remote_ads')
          .receiveBroadcastStream().listen((value) {
        if (!mounted) return;
        if (value is bool || value is Map) _remoteAdsResolved = true;
        if (value is bool && remoteAdsEnabled != value) {
          setState(() => remoteAdsEnabled = value);
        } else if (value is Map) {
          setState(() {
            remoteAdsEnabled = value['banner'] == true;
            rewardedEnabled = value['rewarded'] == true;
          });
          if (!rewardedEnabled) PremiumReward.clear();
        }
        _syncPadBannerPermission();
        _notifyAdAvailability();
        _warmAdSdk();
        _warmOpenPadReward?.call();
        _warmSettingsReward();
      }, onError: (Object _) {
        // Keep the last known decision, including OFF, if the channel fails.
      });

      _networkMonitor = Timer.periodic(const Duration(seconds: 3), (_) {
        unawaited(_checkNetwork());
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_checkNetwork());
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _padBannerCache.lifecycleChanged(state);
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      // A pending load must not pop up an ad after the user leaves the app.
      // An already showing ad still delivers its real reward callback.
      PremiumReward.cancelPendingShow();
      // Retain a fresh unused ad during a brief background visit.
      // Pending requests cannot show after leaving; expiry still applies.
      PremiumReward.suspendPendingLoad();
      // Release unused decoded images without affecting active audio or saved banks.
      PaintingBinding.instance.imageCache.clear();
      _clearPrepared();
      _releaseIdlePlayers();
    } else if (state == AppLifecycleState.resumed) {
      if (_updateStatus == 'downloading' || _updateStatus == 'ready' || _updateStatus == 'unknown') {
        _updateNextCheck = _updateClock.elapsedMilliseconds + 5000;
      }
      if (!_consentRefreshOk || !adsAllowed || _internetConnected != true) _requestNetworkRecovery();
      unawaited(_checkNetwork());
      unawaited(PremiumClock.sync().then((_) {
        if (!mounted) return;
        refreshPremium();
        if (premiumRestorePending || premiumAnchorPending) unawaited(restorePremiumTimer());
      }));
      unawaited(subscription.refresh(silent: true));
      unawaited(subscription.review.refresh());
      _warmAdSdk();
      _warmOpenPadReward?.call();
      _warmSettingsReward();
      _scheduleWarm(soloPad);
    }
  }

  @override
  void didHaveMemoryPressure() {
    _padBannerCache.memoryPressure();
    PremiumReward.clear();
    _clearPrepared();
    _releaseIdlePlayers(memoryPressure: true);
    PaintingBinding.instance.imageCache.clear();
    // These are derived metadata only. Do not interrupt playback or an import
    // that is comparing files while the device is under memory pressure.
    if (!editing && !stopping && pending.isEmpty && active.isEmpty && players.isEmpty) {
      verifiedAudioFiles.clear();
      _audioLengths.clear();
    }
  }

  void _warmAdSdk() {
    if (mounted && Platform.isAndroid && adsAllowed && (remoteAdsEnabled || rewardedEnabled) &&
        !subscription.adFree && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      unawaited(AdDelivery.initialize().then<void>((_) {}));
    }
  }

  void _warmSettingsReward() {
    bool allowed() => mounted && editing && (_settingsOpen || premiumRewardBusy) &&
        !stopping && _onlineForReward && rewardedEnabled && adsAllowed &&
        !subscription.adFree && !premiumRestorePending && !_premiumRestoreInFlight &&
        !premiumTimeValid && PremiumReward.available;
    if (_settingsOpen && allowed()) unawaited(PremiumReward.preload(allowed));
  }

  Future<void> readAdConsent() async {
    try {
      final info = ConsentInformation.instance;
      final allowed = await info.canRequestAds();
      final required = await info.getPrivacyOptionsRequirementStatus() ==
          PrivacyOptionsRequirementStatus.required;
      if (mounted) setState(() {
        adsAllowed = allowed;
        privacyRequired = required;
      });
      if (mounted) { _syncPadBannerPermission(); _notifyAdAvailability(); }
      if (!allowed) PremiumReward.clear();
      else {
        _warmAdSdk();
        _warmOpenPadReward?.call();
        _warmSettingsReward();
      }
    } catch (_) {
      if (mounted) {
        setState(() => adsAllowed = false);
        _syncPadBannerPermission();
        _notifyAdAvailability();
      }
      PremiumReward.clear();
    }
  }

  Future<void> refreshAdConsent() {
    if (!_networkForeground || _privacyFormOpen || premiumRewardBusy || _updateBusy) return Future.value();
    final pending = _consentRefreshTask;
    if (pending != null) return pending;
    late final Future<void> task;
    task = _refreshAdConsentOnce().whenComplete(() {
      if (identical(_consentRefreshTask, task)) _consentRefreshTask = null;
    });
    return _consentRefreshTask = task;
  }

  Future<void> _refreshAdConsentOnce() async {
    _consentRefreshOk = false;
    final epoch = _networkEpoch;
    try {
      final updated = Completer<bool>();
      ConsentInformation.instance.requestConsentInfoUpdate(
        ConsentRequestParameters(),
        () { if (!updated.isCompleted) updated.complete(true); },
        (error) { if (!updated.isCompleted) updated.complete(false); },
      );
      await readAdConsent();
      final ok = await updated.future.timeout(const Duration(seconds: 30), onTimeout: () => false);
      if (!mounted) return;
      if (ok) {
        await readAdConsent();
        if (!_networkForeground || _privacyFormOpen || premiumRewardBusy || epoch != _networkEpoch) return;
        final dismissed = Completer<void>();
        var formOk = true;
        await ConsentForm.loadAndShowConsentFormIfRequired((error) {
          formOk = error == null;
          if (!dismissed.isCompleted) dismissed.complete();
        });
        await dismissed.future;
        _consentRefreshOk = formOk && epoch == _networkEpoch;
      }
      await readAdConsent();
    } catch (_) {
      await readAdConsent();
    }
  }

  static const _playUpdateChannel = MethodChannel('soundboard/play_updates');
  final _updateClock = Stopwatch()..start();
  Timer? _updateTimer;
  bool _updateBusy = false;
  int _updateNextCheck = 5000, _updateVersion = 0;
  String _updateStatus = 'unknown';
  double? _updateProgress;
  bool get _updateForeground => mounted && Platform.isAndroid && ready &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool get _updateSafe => _updateForeground && audioIdle && !premiumRewardBusy &&
      !subscription.purchasing && !_privacyFormOpen && _consentRefreshTask == null &&
      ModalRoute.of(context)?.isCurrent == true;

  void _startUpdateMonitor() {
    _playUpdateChannel.setMethodCallHandler((call) async {
      if (!mounted || call.method != 'state' || call.arguments is! Map) return;
      final data = call.arguments as Map;
      final status = data['status'];
      if (status == 'ready' || status == 'downloading' || status == 'installing') {
        _updateStatus = status as String;
        final bytes = data['bytes'], total = data['total'];
        _updateProgress = bytes is num && total is num && total > 0
            ? (bytes / total).clamp(0.0, 1.0).toDouble() : null;
      }
      // Re-query Play on the next safe foreground tick, including after a failure.
      _updateNextCheck = _updateClock.elapsedMilliseconds;
    });
    _updateTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_updateForeground || _updateBusy || editing || !_updateSafe) return;
      unawaited(_checkPlayUpdate());
    });
  }

  String get _updateReminderKey => 'play_update_prompt_v1_${_updateVersion}_${_updateStatus}';
  bool _updateReminderDue() {
    final last = prefs?.getInt(_updateReminderKey);
    if (last == null) return true;
    final elapsed = DateTime.now().millisecondsSinceEpoch - last;
    return elapsed < 0 || elapsed >= const Duration(hours: 24).inMilliseconds;
  }

  Future<void> _checkPlayUpdate({bool manual = false}) async {
    if (!_updateForeground || _updateBusy || (!manual && (editing || !_updateSafe))) return;
    final now = _updateClock.elapsedMilliseconds;
    if (!manual && now < _updateNextCheck) return;
    _updateBusy = true;
    bool ownsEditing = false;
    try {
      if (!await AdDelivery.validatedInternet()) {
        _updateNextCheck = now + 60000;
        if (manual && mounted) message('Connect to the internet to check for updates.');
        return;
      }
      if (!_updateForeground) return;
      final data = await _playUpdateChannel.invokeMapMethod<String, dynamic>('check')
          .timeout(const Duration(seconds: 15));
      if (!_updateForeground) return;
      _updateStatus = data?['status'] as String? ?? 'unknown';
      _updateVersion = (data?['version'] as num?)?.toInt() ?? 0;
      final bytes = data?['bytes'], total = data?['total'];
      _updateProgress = bytes is num && total is num && total > 0
          ? (bytes / total).clamp(0.0, 1.0).toDouble() : null;
      _updateNextCheck = _updateClock.elapsedMilliseconds +
          (_updateStatus == 'downloading' || _updateStatus == 'installing' ? 15000 :
            _updateStatus == 'ready' || _updateStatus == 'available' ? 30000 : 21600000);

      if (_updateStatus == 'downloading' || _updateStatus == 'installing') {
        if (manual) {
          final progress = _updateProgress;
          message(_updateStatus == 'installing' ? 'Update installation is in progress.' :
              progress == null ? 'Update is downloading in the background.' :
              'Update downloading: ${(progress * 100).round()}%. You can keep using the app.');
        }
        return;
      }
      if (_updateStatus != 'available' && _updateStatus != 'ready' && _updateStatus != 'store') {
        if (manual) message(_updateStatus == 'none' ? 'You are up to date.' :
          'Google Play could not check for an update. Please try again.');
        return;
      }
      if (_updateStatus == 'store' && !manual) return;
      if (!_updateSafe || (!manual && editing)) {
        if (manual) message('Stop playback before updating. Your update will remain available.');
        return;
      }
      if (!manual && !_updateReminderDue()) return;
      final status = _updateStatus;
      // Remember prompts, including dismissal by Back, per release and stage.
      await prefs?.setInt(_updateReminderKey, DateTime.now().millisecondsSinceEpoch);
      if (!_updateSafe || (!manual && editing)) return;
      if (!editing) {
        setState(() => editing = true);
        ownsEditing = true;
        _clearPrepared();
      }
      final downloaded = status == 'ready';
      final store = status == 'store';
      final accepted = await showOrchidDialog<bool>(context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          icon: Icon(downloaded ? Icons.system_update_alt_rounded : Icons.download_rounded),
          title: Text(downloaded ? 'Update Ready' : 'Update Available'),
          content: Text(downloaded
            ? 'The update has downloaded. Restart Soundboard X to install it.'
            : store ? 'A newer version is available on Google Play.'
            : 'A new version of Soundboard X is available. You can keep using the app while it downloads.',
            style: const TextStyle(fontFamily: 'Roboto', fontStyle: FontStyle.normal,
              fontSize: 15, height: 1.4)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Later')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(downloaded ? 'Restart & Update' : store ? 'Open Play Store' : 'Update Now')),
          ],
        ));
      if (accepted != true || !_updateSafe) return;
      if (store) { await openSupportLink('play-store'); return; }
      if (downloaded) {
        // Drain pending board persistence before explicitly allowing restart.
        await saveQueue;
        if (!_updateSafe) return;
        final started = await _playUpdateChannel.invokeMethod<bool>('complete')
            .timeout(const Duration(seconds: 15));
        if (mounted && started != true) message('Could not install the update. Try again in Settings.');
      } else {
        final result = await _playUpdateChannel.invokeMethod<String>('start');
        if (!mounted) return;
        if (result == 'accepted') {
          _updateStatus = 'downloading';
          message('Update downloading. You can continue using Soundboard X.');
        } else if (result != 'cancelled') {
          message('Could not start the update. Try again in Settings.');
        }
      }
      _updateNextCheck = _updateClock.elapsedMilliseconds + 5000;
    } catch (_) {
      _updateNextCheck = _updateClock.elapsedMilliseconds + 60000;
      if (manual && mounted) message('Update unavailable. Check Google Play and try again.');
    } finally {
      _updateBusy = false;
      if (mounted && ownsEditing) {
        setState(() => editing = false);
        _scheduleWarm(soloPad);
      }
    }
  }

  static const _supportChannel = MethodChannel('audioxpert/soundboard_support');

  Future<void> openSupportLink(String target) async {
    try {
      final opened = await _supportChannel.invokeMethod<bool>('open', {'target': target});
      if (opened != true) message('No app available to open this link.');
    } catch (_) {
      message('Unable to open this link.');
    }
  }

  Future<void> showPrivacyPolicy() async {
    await showOrchidDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
          title: const Text('Privacy Policy'),
          content: SingleChildScrollView(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Soundboard X • AudioXpert', style: TextStyle(fontWeight: FontWeight.w700)),
              const Text('Updated $privacyPolicyUpdated', style: TextStyle(fontSize: 12)),
              for (final section in privacySections) ...[
                const SizedBox(height: 16),
                Text(section.$1, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 5),
                Text(section.$2),
              ],
              const SizedBox(height: 12),
              TextButton(onPressed: () => openSupportLink('app-privacy'), child: const Text('View online policy & provider privacy links')),
              TextButton(onPressed: () => openSupportLink('google-privacy'), child: const Text('Google Privacy Policy')),
              TextButton(onPressed: () => openSupportLink('google-partners'), child: const Text('Google partner data practices')),
              TextButton(onPressed: () => openSupportLink('email'), child: const Text('Contact AudioXpert')),
            ],
          )),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
        ));
  }

  // Copper-framed setting rows keep the ordinary tools visually distinct
  // from the single, vibrant premium card.
  Widget setupIcon(IconData icon, Color color) {
    const p = OrchidPalette();
    final accent = Color.lerp(p.primary, color, .08)!;
    return Container(
      width: 40, height: 40,
      decoration: BoxDecoration(
        gradient: p.actionGradient,
        border: OrchidCopperBorder(side: BorderSide(color: accent.withValues(alpha: .85))),
        borderRadius: BorderRadius.circular(11),
        boxShadow: [BoxShadow(color: p.shadow, offset: const Offset(0, 2), blurRadius: 2)],
      ),
      child: Icon(icon, color: p.onPrimary, size: 22),
    );
  }

  Widget setupHeading(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 18, 8, 6),
    child: Align(alignment: Alignment.centerLeft, child: Text(label,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
        letterSpacing: 1.15, color: const OrchidPalette().muted))),
  );

  Widget setupRow(BuildContext sheetContext, IconData icon,
      Color color, String title, String? detail, String action) => OrchidPanel(child: ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    leading: setupIcon(icon, color),
    title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
    subtitle: detail == null ? null : Text(detail, style: const TextStyle(fontSize: 12)),
    trailing: const Icon(Icons.chevron_right, size: 20),
    onTap: () => Navigator.pop(sheetContext, action),
  ));

  Widget connectRow(IconData icon, String title, String detail, Color color, String target) {
    return OrchidPanel(child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      leading: setupIcon(icon, color),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(detail, style: const TextStyle(fontSize: 12)),
      trailing: const Icon(Icons.open_in_new, size: 16),
      onTap: () => openSupportLink(target),
    ));
  }

  Widget premiumSetupCard(BuildContext sheetContext) {
    if (subscription.active) {
      return PremiumMembershipCard(subscription: subscription,
        onTools: () => Navigator.pop(sheetContext, 'premium-tools'),
        onDetails: () => Navigator.pop(sheetContext, 'subscription'));
    }
    if (subscription.review.active) {
      return OrchidPanel(child: ListTile(
        leading: const Icon(Icons.workspace_premium_rounded),
        title: const Text('Complimentary Premium Active'),
        subtitle: const Text('Ad-free · Open Premium Tools'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.pop(sheetContext, 'premium-tools'),
      ));
    }
    final unlocked = rewardTimeValid;
    final restoring = !unlocked && premiumRestorePending;
    final available = !restoring && !_premiumRestoreInFlight && _onlineForReward &&
        rewardedEnabled && adsAllowed && !subscription.adFree &&
        PremiumReward.available && !premiumRewardBusy;
    final p = OrchidPalette.of(sheetContext);
    final ink = p.ink;
    final muted = p.muted;
    const teal = Color(0xff075f56);
    const tealTint = Color(0xffd5eae6);
    const rewardGradient = LinearGradient(
      begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xff0f796e), teal],
    );
    final actionEnabled = restoring ? !_premiumRestoreInFlight : unlocked || available;
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(15),
        gradient: p.panelGradient,
        border: const OrchidCopperBorder(),
        boxShadow: [BoxShadow(color: p.shadow, offset: const Offset(0, 2), blurRadius: 2)],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(width: 44, height: 44,
            decoration: BoxDecoration(
              gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                colors: [Color(0xff11887b), Color(0xff08675c)]),
              borderRadius: BorderRadius.circular(12),
              boxShadow: const [BoxShadow(color: Color(0x18000000),
                offset: Offset(0, 2), blurRadius: 5)]),
            child: Icon(restoring ? Icons.restore_rounded : Icons.timer_outlined,
              color: Colors.white, size: 25)),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(unlocked ? (premiumRewardCount == 0 ? 'Complimentary Premium Active' : 'Temporary Premium Active') : restoring
              ? 'Restoring Premium Access' : 'Temporary Premium',
              style: TextStyle(color: ink, fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 3),
            Text(unlocked ? premiumRemaining(DateTime.fromMillisecondsSinceEpoch(premiumUntil))
              : restoring ? 'Connect to the internet to restore your saved time. No new ad needed.'
              : '$premiumHours-hour access per ad session (may include two videos) · Up to ${PremiumReward.maxHours}h per access period · Banner ads remain',
              style: TextStyle(color: muted, fontSize: 12)),
          ])),
        ]),
        if (unlocked && premiumRewardCount < PremiumReward.maxAds) ...[
          const SizedBox(height: 7),
          Text(premiumRewardCount == 0 ? 'Watch an optional ad for a full $premiumHours-hour Premium pass.' : 'Extend by $premiumHours hours per optional ad. ${PremiumReward.maxAds - premiumRewardCount} extensions left.',
            style: TextStyle(color: muted, fontSize: 11.5)),
        ] else if (!unlocked && !restoring && !available) ...[
          const SizedBox(height: 7),
          Text(_internetConnected == false ? 'Connect to the internet to watch an ad.' : _networkRecovering ? 'Checking rewarded ad availability…' : 'Rewarded ads are currently unavailable.',
            style: TextStyle(color: muted, fontSize: 12)),
        ],
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(10),
            gradient: actionEnabled ? rewardGradient : null,
            color: actionEnabled ? null : tealTint),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Colors.transparent,
              disabledBackgroundColor: Colors.transparent,
              foregroundColor: Colors.white, disabledForegroundColor: teal,
              shadowColor: Colors.transparent, elevation: 0,
              minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 9),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
            onPressed: restoring
              ? (_premiumRestoreInFlight ? null : () => unawaited(restorePremiumTimer(force: true)))
              : unlocked || available
                ? () => Navigator.pop(sheetContext, unlocked ? 'premium-tools' : 'premium-reward')
                : null,
            icon: Icon(unlocked ? Icons.tune_rounded : restoring ? Icons.refresh_rounded : Icons.play_arrow_rounded, size: 19),
            label: Text(unlocked ? 'Open Premium Tools' : restoring
              ? (_premiumRestoreInFlight ? 'Restoring…' : 'Retry Restore') : 'Watch Ad & Unlock ${premiumHours}h',
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800))),
        ),
      ]),
    );
  }

  Future<void> redeemComplimentaryAccess() async {
    if (!mounted || stopping || subscription.active || subscription.review.busy) return;
    var input = '';
    final code = await showOrchidDialog<String>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Redeem access code'),
      content: TextField(autofocus: true, obscureText: true, autocorrect: false,
        enableSuggestions: false, maxLength: 42,
        decoration: const InputDecoration(labelText: 'Complimentary access code'),
        onChanged: (value) => input = value),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, input), child: const Text('Activate')),
      ],
    ));
    if (!mounted || stopping || code == null) return;
    message('Verifying complimentary access…');
    final error = await subscription.review.activate(code);
    if (!mounted) return;
    message(error ?? 'Complimentary Premium unlocked. Open Settings to access Premium Tools.');
  }

  Future<void> openSetup() async {
    if (!ready || editing || stopping) return;
    _clearPrepared();
    setState(() => editing = true);
    try {
      Future<String?> showSettingsSheet() async {
        final premiumTicks = Stream<int>.periodic(const Duration(seconds: 5), (tick) => tick);
        _settingsOpen = true;
        _warmSettingsReward();
        if (subscription.plansIncomplete || !adsAllowed) _requestNetworkRecovery();
        unawaited(_checkNetwork());
        // Apply the two performance preferences inside this sheet. Never pop
        // and reopen the route just to toggle a switch, or reset its scroll.
        var displayedMix = mix;
        var displayedAwake = keepScreenAwake;
        var mixSaving = false, awakeSaving = false;
        Future<void>? pendingMix, pendingAwake;
        final action = await showOrchidSheet<String>(
          context: context,
          useSafeArea: true,
          showDragHandle: true,
          isScrollControlled: true,
          builder: (sheetContext) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * .86),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                    child: Align(alignment: Alignment.centerLeft, child: Text('Settings',
                      style: TextStyle(fontSize: 23, fontWeight: FontWeight.w800,
                        color: const OrchidPalette().ink)))),
                  StreamBuilder<int>(stream: premiumTicks, builder: (_, __) =>
                    AnimatedBuilder(animation: Listenable.merge([subscription, _adAvailability]), builder: (_, __) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        if (!subscription.active && !subscription.review.active) ...[
                          SettingsSubscriptionPlans(subscription: subscription,
                            onManage: () => unawaited(openSupportLink('manage-subscription'))),
                          const SizedBox(height: 10),
                        ],
                        premiumSetupCard(sheetContext),
                      ],
                    )),
                  ),
                  setupHeading('THEMES'),
                  setupRow(sheetContext, Icons.palette_outlined, const Color(0xff8051d2),
                    'Free themes', premiumSession && premiumSkin != 0
                        ? 'Default Light Theme · Default Dark Theme'
                        : (freeCharcoal ? 'Default Dark Theme' : 'Default Light Theme'),
                    'free-theme'),
                  setupHeading('PERFORMANCE'),
                  StatefulBuilder(builder: (performanceContext, redraw) =>
                    Column(mainAxisSize: MainAxisSize.min, children: [
                      SwitchListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        secondary: setupIcon(Icons.layers_outlined, const Color(0xff8051d2)),
                        title: const Text('Mix sounds', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: const Text('Play multiple pads together', style: TextStyle(fontSize: 12)),
                        value: displayedMix,
                        onChanged: mixSaving ? null : (value) {
                          if (mixSaving || !mounted) return;
                          redraw(() { displayedMix = value; mixSaving = true; });
                          pendingMix = () async {
                            try {
                              // Retain the original safe playback transition.
                              await stopAll();
                              if (!mounted) return;
                              setState(() => mix = value);
                              try { await save(); } catch (_) {
                                _rollbackBoard();
                                rethrow;
                              }
                            } catch (_) {
                              message('Could not save mix sounds preference.');
                            } finally {
                              if (mounted && performanceContext.mounted) {
                                redraw(() { displayedMix = mix; mixSaving = false; });
                              }
                            }
                          }();
                        },
                      ),
                      SwitchListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        secondary: setupIcon(Icons.screen_lock_portrait_outlined, const Color(0xff139b82)),
                        title: const Text('Keep screen awake', style: TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: const Text('Prevent screen timeout during performances', style: TextStyle(fontSize: 12)),
                        value: displayedAwake,
                        onChanged: !Platform.isAndroid || awakeSaving ? null : (value) {
                          if (awakeSaving || !mounted) return;
                          redraw(() { displayedAwake = value; awakeSaving = true; });
                          pendingAwake = () async {
                            try {
                              final saved = await _supportChannel.invokeMethod<bool>(
                                'setKeepScreenAwake', {'enabled': value});
                              if (!mounted) return;
                              if (saved == true) {
                                setState(() => keepScreenAwake = value);
                              } else {
                                message('Could not save screen awake preference.');
                              }
                            } catch (_) {
                              message('Could not save screen awake preference.');
                            } finally {
                              if (mounted && performanceContext.mounted) {
                                redraw(() { displayedAwake = keepScreenAwake; awakeSaving = false; });
                              }
                            }
                          }();
                        },
                      ),
                    ]),
                  ),
                  const Divider(height: 14),
                  setupHeading('AUDIO & STORAGE'),
                  setupRow(sheetContext, Icons.library_music_outlined, const Color(0xff3475cd),
                    'Bulk Audio Import', 'Fill empty pads in the current bank', 'bulk-import'),
                  setupRow(sheetContext, Icons.download_outlined, const Color(0xff288947),
                    'Create Backup', 'Export sounds, banks and settings as ZIP', 'backup-create'),
                  setupRow(sheetContext, Icons.upload_outlined, const Color(0xffc24d73),
                    'Restore Backup', 'Replace or merge from a Soundboard X ZIP', 'backup-restore'),
                  const Divider(height: 14),
                  setupHeading('CONNECT & SUPPORT'),
                  connectRow(Icons.camera_alt_outlined, 'Instagram', '@audio_xpert', const Color(0xffbc376e), 'instagram'),
                  connectRow(Icons.ondemand_video, 'YouTube', '@audioxpertt', const Color(0xffc83b42), 'youtube'),
                  connectRow(Icons.mail_outline, 'Email', 'audioxpert123@gmail.com', const Color(0xff365fba), 'email'),
                  if (Platform.isAndroid && subscription.configured && (!subscription.active || subscription.review.active))
                    setupRow(sheetContext, Icons.key_outlined, const Color(0xff65768b),
                      subscription.review.active ? 'End complimentary access' : 'Redeem access code',
                      null, subscription.review.active ? 'review-end' : 'review-redeem'),
                  const Divider(height: 14),
                  if (privacyRequired)
                    setupRow(sheetContext, Icons.tune, const Color(0xff65768b),
                      'Privacy choices', null, 'choices'),
                  setupRow(sheetContext, Icons.shield_outlined, const Color(0xff427f97),
                    'Privacy Policy', null, 'privacy'),
                  if (Platform.isAndroid)
                    setupRow(sheetContext, Icons.system_update_alt_rounded, const Color(0xff428b80),
                      'Check for Updates', 'Get the latest version from Google Play', 'check-update'),
                ]),
              ),
            ),
          ),
        );
        // If the user closes settings immediately after a toggle, complete
        // its existing persistence before leaving the editing session.
        await Future.wait<void>([
          if (pendingMix != null) pendingMix!,
          if (pendingAwake != null) pendingAwake!,
        ]);
        return action;
      }
      String? action;
      while (mounted && !stopping) {
        action = await showSettingsSheet();
        _settingsOpen = false;
        if (!mounted || stopping) return;
        if (action != 'premium-reward') break;
        final unlocked = await unlockPremiumReward();
        if (!mounted || stopping) return;
        if (unlocked == null) continue; // Back to Settings after cancelling the ad confirmation.
        if (!unlocked) return;
        action = 'premium-tools';
        break;
      }
      if (!mounted || stopping) return;
      if (action == 'free-theme') {
        await chooseFreeTheme();
      } else if (action == 'premium-tools') {
        await openPremium();
      } else if (action == 'review-redeem') {
        await redeemComplimentaryAccess();
      } else if (action == 'review-end') {
        subscription.review.end();
        message('Complimentary access ended.');
      } else if (action == 'subscription') {
        await openMembershipDetails();
      } else if (action == 'bulk-import') {
        await bulkImport();
      } else if (action == 'backup-create') {
        await createBackup();
      } else if (action == 'backup-restore') {
        await restoreBackup();
      } else if (action == 'check-update') {
        await _checkPlayUpdate(manual: true);
      } else if (action == 'privacy') {
        await showPrivacyPolicy();
      } else if (action == 'choices') {
        if (!Platform.isAndroid) return;
        final pendingConsent = _consentRefreshTask;
        if (pendingConsent != null) await pendingConsent;
        if (!mounted) return;
        _privacyFormOpen = true;
        try {
          setState(() => adsAllowed = false);
          _syncPadBannerPermission();
          PremiumReward.clear();
          final dismissed = Completer<void>();
          await ConsentForm.showPrivacyOptionsForm((error) {
            if (!dismissed.isCompleted) dismissed.complete();
          });
          await dismissed.future;
          await readAdConsent();
        } finally { _privacyFormOpen = false; }
      }
    } catch (_) {
      message('Could not open settings.');
      await readAdConsent();
    } finally {
      _settingsOpen = false;
      // Reuse a fresh explicitly requested ad across Settings reopens. It is
      // cleared on consent revocation, remote disable, paid access or disposal.
      if (mounted) { setState(() => editing = false); _scheduleWarm(soloPad); }
    }
  }

  Future<void> initialize() async {
    try {
      prefs = await SharedPreferences.getInstance();
      freeCharcoal = prefs!.getBool(_legacyCharcoalThemeKey) ?? false;
      premiumUntil = 0;
      premiumRewardCount = 0;
      await restorePremiumTimer(force: true);
      premiumSession = premiumTimeValid;
      if (Platform.isAndroid) {
        try {
          keepScreenAwake = await _supportChannel.invokeMethod<bool>('getKeepScreenAwake') ?? false;
        } catch (_) {}
      }
      final root = await getApplicationDocumentsDirectory();
      audioDirectory = await Directory('${root.path}/soundpad_audio').create(recursive: true);
      final primaryExists = await _boardFile.exists();
      final previousExists = await _previousFile.exists();
      final legacy = prefs!.getString('soundpad_banks_v1');
      final rawPads = prefs!.getString('pads_v1');
      String? bankData;
      Map<String, dynamic>? decodedBoard;
      Map<String, dynamic>? decodedPrevious;
      _committedBoard = null;
      _previousBoard = null;
      _committedFiles = <String>{};
      _previousFiles = <String>{};
      _repairBoard = false;
      if (previousExists) {
        try {
          final value = await _previousFile.readAsString();
          decodedPrevious = await _readBoardSnapshot(value);
          _previousBoard = value;
          _previousFiles = _snapshotFilesFromData(decodedPrevious);
        } catch (_) {}
      }
      if (primaryExists) {
        try {
          final value = await _boardFile.readAsString();
          decodedBoard = await _readBoardSnapshot(value);
          bankData = value;
        } catch (_) {}
      }
      if (bankData == null && (primaryExists || previousExists)) {
        bankData = _previousBoard;
        decodedBoard = decodedPrevious;
        if (bankData == null) {
          throw const FormatException('Saved board needs recovery');
        }
        _repairBoard = true;
        if (mounted) message('Recovered the previous saved board.');
      }
      if (bankData != null) {
        final data = decodedBoard!;
        _applyBoard(data);
        _committedBoard = bankData;
        _committedFiles = _snapshotFilesFromData(data);
      } else if (legacy != null) {
        final data = await _readBoardSnapshot(legacy);
        _applyBoard(data);
        _committedBoard = legacy;
        _committedFiles = _snapshotFilesFromData(data);
        _repairBoard = true;
      } else {
        banks..clear()..add(PadBank(0, 'Main'));
        pads..clear()..addAll({
          for (var i = 0; i < padsPerBank; i++) i: Pad(padPalette[i % padPalette.length]),
        });
        nextBankId = 1;
        currentBankId = 0;
        factorySoundsInstalled = false;
        mix = prefs!.getBool('mix') ?? false;
        if (rawPads != null) {
          final saved = jsonDecode(rawPads) as List<dynamic>;
          for (var i = 0; i < legacyPadsPerBank && i < saved.length; i++) {
            final pad = Pad.fromJson(Map<String, dynamic>.from(saved[i] as Map));
            if (pad.file != null && !validBackupName(pad.file!)) {
              throw const FormatException('Invalid legacy audio path');
            }
            pads[i] = pad;
          }
          final data = boardSnapshot();
          _committedBoard = jsonEncode(data);
          _committedFiles = _snapshotFilesFromData(data);
          _repairBoard = true;
        }
      }
      // Persist the original migrated state before optional starter installation.
      if (_committedBoard != null && _repairBoard) {
        await _commitBoard(_committedBoard!);
      }
      if (!factorySoundsInstalled) {
        try {
          await installFactorySounds(select: bankData == null && legacy == null && rawPads == null);
        } catch (_) {
          // Keep the user's board usable even if there is not enough storage.
          if (mounted) message('Could not install the starter sounds.');
        }
      }
      // Rename the original starter bank without changing custom bank names.
      for (final bank in banks) {
        if (bank.name != 'Factory Sounds') continue;
        final originalBank = List.generate(factorySoundNames.length + retiredFactorySoundNames.length, (slot) =>
          pads[bank.padKey(slot)]?.file == 'factory_v1_${bank.id}_$slot.wav').any((match) => match);
        if (!originalBank) continue;
        var name = 'Default Sounds';
        var suffix = 2;
        while (banks.any((other) => other.id != bank.id &&
            other.name.toLowerCase() == name.toLowerCase())) {
          name = 'Default Sounds ${suffix++}';
        }
        bank.name = name;
      }
      // Retire unused, unmodified factory assignments from P07–P16 only.
      // Preserve user-imported audio, copied sounds, and starter sounds that
      // the user renamed, recolored, trimmed, looped or adjusted.
      final retired = <String>[];
      for (final bank in banks) {
        for (var i = 0; i < retiredFactorySoundNames.length; i++) {
          final slot = factorySoundNames.length + i;
          final key = bank.padKey(slot);
          final pad = pads[key]!;
          final original = 'factory_v1_${bank.id}_$slot.wav';
          if (pad.file != original || pad.name != retiredFactorySoundNames[i] ||
              pad.colorIndex != padPalette[slot % padPalette.length] ||
              (pad.volume - .8).abs() > .000001 || pad.loop ||
              pad.trimStartMs != 0 || pad.trimEndMs != null || !pad.effects.isDefault) continue;
          pads[key] = Pad(padPalette[slot % padPalette.length]);
          retired.add(original);
        }
      }
      if (retired.isNotEmpty) {
        await save();
        for (final filename in retired) {
          if (!pads.values.any((pad) => pad.file == filename)) {
            await deleteAudio(filename);
          }
        }
      }
      await save();
      final missing = Set<String>.of(_committedFiles);
      await for (final entry in audioDirectory!.list(followLinks: false)) {
        if (entry is File) missing.remove(entry.uri.pathSegments.last);
      }
      // On a cold opening of the starter bank, prime the same two silent
      // streaming players before enabling the pads. Never decode all pads,
      // and do not extend startup indefinitely on a slow device.
      final firstLoaded = List.generate(padsPerBank, (slot) => currentBank.padKey(slot))
          .where((index) => pads[index]?.file != null).take(2).toList();
      final starterWindow = firstLoaded.isNotEmpty && firstLoaded.every((index) {
        final slot = index % padsPerBank;
        final pad = pads[index]!;
        return slot < factorySoundNames.length &&
            pad.file == 'factory_v1_${currentBankId}_$slot.wav' &&
            pad.trimStartMs == 0 && pad.trimEndMs == null;
      });
      if (mounted && !mix && starterWindow && !_warming) {
        _startupWarm = true;
        try {
          await _warmUpcoming().timeout(const Duration(milliseconds: 1200), onTimeout: () {});
        } finally {
          _startupWarm = false;
        }
      }
      if (mounted) {
        setState(() { ready = true; _storageError = false; });
        _scheduleWarm();
        if (missing.isNotEmpty) message('${missing.length} audio files are missing. Their pad assignments were preserved.');
      }
    } catch (_) {
      if (mounted) {
        setState(() { ready = false; _storageError = true; });
        message('Saved sounds could not be opened safely. No reset was performed.');
      }
    }
  }

  Future<void> installFactorySounds({required bool select}) async {
    final id = nextBankId;
    var name = 'Default Sounds';
    var suffix = 2;
    while (banks.any((bank) => bank.name.toLowerCase() == name.toLowerCase())) {
      name = 'Default Sounds ${suffix++}';
    }
    final bank = PadBank(id, name);
    final newPads = <int, Pad>{};
    final written = <String>[];
    try {
      for (var slot = 0; slot < padsPerBank; slot++) {
        final pad = Pad(padPalette[slot % padPalette.length]);
        if (slot < factorySoundNames.length) {
          final filename = 'factory_v1_${id}_$slot.wav';
          if (await File(pathFor(filename)).exists()) {
            // Never overwrite an existing file from an interrupted migration.
            if (!await validateAudioFile(filename)) {
              throw StateError('Existing starter sound requires recovery.');
            }
            pad.file = filename;
            pad.name = factorySoundNames[slot];
            pad.volume = .8;
            newPads[bank.padKey(slot)] = pad;
            continue;
          }
          written.add(filename);
          final bytes = await compute(factorySoundWav, slot);
          await File(pathFor(filename)).writeAsBytes(bytes, flush: true);
          // This exact PCM WAV was synthesized by our own generator, not
          // imported. Record its known length; all pre-existing and external
          // files still follow the native validation path.
          _audioLengths[filename] = bytes.length;
          verifiedAudioFiles.add(filename);
          pad.file = filename;
          pad.name = factorySoundNames[slot];
          pad.volume = .8;
        }
        newPads[bank.padKey(slot)] = pad;
      }
    } catch (_) {
      for (final filename in written) {
        await deleteAudio(filename);
      }
      rethrow;
    }
    nextBankId++;
    banks.add(bank);
    pads.addAll(newPads);
    factorySoundsInstalled = true;
    if (select) currentBankId = id;
  }

  Map<String, dynamic> boardSnapshot() => {
      'selected': currentBankId,
      'nextId': nextBankId,
      'factorySoundsInstalled': factorySoundsInstalled,
      'mix': mix,
      'premiumSkin': premiumSkin,
      'freeCharcoal': freeCharcoal,
      'banks': banks.map((bank) => {
        'id': bank.id,
        'name': bank.name,
        'pads': List.generate(padsPerBank, (slot) => pads[bank.padKey(slot)]!.toJson()),
      }).toList(),
    };

  int _selectionRevision = 0;

  Future<void> save({bool selectionOnly = false}) {
    final snapshot = boardSnapshot();
    final revision = ++_selectionRevision;
    final large = banks.length >= 24;
    saveQueue = saveQueue.catchError((Object _) {}).then((_) async {
      // Coalesce only obsolete bank selections, never edits or imports.
      if (selectionOnly && revision != _selectionRevision) return;
      final encoded = large
          ? await compute(_encodeBoardSnapshot, snapshot)
          : _encodeBoardSnapshot(snapshot);
      if (selectionOnly && revision != _selectionRevision) return;
      await _commitBoard(encoded);
    });
    return saveQueue;
  }

  // Backup contains only user-selected audio and the board state, not advertising data.
  Future<void> createBackup() async {
    try {
      await saveQueue.catchError((Object _) {});
      await save();
      final names = pads.values.map((pad) => pad.file).whereType<String>().toSet().toList();
      final date = DateTime.now().toIso8601String().substring(0, 10);
      final exported = await _supportChannel.invokeMethod<bool>('backupCreate', {
        'name': 'SoundboardX_Backup_$date.zip',
        'root': audioDirectory!.path,
        'manifest': jsonEncode({
          'format': 'soundboard-x-backup',
          'schema': 2,
          'board': boardSnapshot(),
        }),
        'files': names,
      });
      if (exported == true) message('Backup saved successfully.');
    } on PlatformException catch (e) {
      message(e.message ?? 'Could not create backup.');
    } catch (_) {
      message('Could not create backup. Check storage and try again.');
    }
  }

  Future<void> shareBank(PadBank bank) async {
    try {
      await saveQueue.catchError((Object _) {});
      await save();
      final bankPads = List.generate(padsPerBank, (slot) => pads[bank.padKey(slot)]!);
      final files = bankPads.map((pad) => pad.file).whereType<String>().toSet().toList();
      if (files.isEmpty) {
        message('This bank has no sounds to share.');
        return;
      }
      if (!mounted) return;
      final confirm = await showOrchidDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Share ${bank.name}?'),
          content: Text('Share ${files.length} audio files and their pad settings as a ZIP. '
            'The ZIP contains the original full audio files, including audio outside any trim range. '
            'Only share audio you have permission to distribute.\n\n'
            'The app message and Play Store link will also be copied. If WhatsApp does not attach them automatically, paste them into the caption or chat.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Share')),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
      final safe = bank.name.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
      final shortName = safe.isEmpty ? 'Bank' : safe.substring(0, math.min(safe.length, 48));
      final shareText = '🎵 Soundboard X – Professional Soundboard App\n\n'
          'Designed for Band, Banjo, DJ, Band Competitions & Live Performances.\n\n'
          '• Instant Audio Playback & Restart\n'
          '• Multiple Sound Banks\n'
          '• ZIP Import & Sharing\n'
          '• Backup & Restore\n\n'
          '📲 Download Soundboard X on Google Play Store:\n'
          'https://play.google.com/store/apps/details?id=com.soundboardx';
      await Clipboard.setData(ClipboardData(text: shareText));
      final opened = await _supportChannel.invokeMethod<bool>('backupShare', {
        'name': 'SoundboardX_${shortName}.zip',
        'root': audioDirectory!.path,
        'text': shareText,
        'manifest': jsonEncode({
          'format': 'soundboard-x-backup',
          'schema': 2,
          'kind': 'bank',
          'shareInfo': shareText,
          'board': {
            'selected': 0,
            'nextId': 1,
            'factorySoundsInstalled': false,
            'mix': mix,
            'banks': [{
              'id': 0,
              'name': bank.name,
              'pads': bankPads.map((pad) => pad.toJson()).toList(),
            }],
          },
        }),
        'files': files,
      });
      if (opened != true) message('Could not open bank sharing.');
    } on PlatformException catch (e) {
      message(e.message ?? 'Could not share bank.');
    } catch (_) {
      message('Could not share bank. Check available storage.');
    }
  }



  Future<void> restoreBackup() async {
    Directory? stage;
    final newFiles = <String>[];
    var committed = false;
    try {
      final root = audioDirectory!.parent;
      final work = await root.createTemp('soundboard_restore_');
      stage = work;
      final imported = await _supportChannel.invokeMethod<bool>('backupRestore', {
        'stage': work.path,
      });
      if (imported != true || !mounted) return;

      final manifest = jsonDecode(await File('${work.path}/manifest.json').readAsString());
      if (manifest is! Map<String, dynamic> ||
          manifest['format'] != 'soundboard-x-backup' ||
          (manifest['schema'] != 1 && manifest['schema'] != 2)) {
        throw const FormatException('Not a supported Soundboard X backup.');
      }
      final board = manifest['board'];
      if (board is! Map<String, dynamic>) throw const FormatException('Missing board settings.');
      final entries = board['banks'];
      final sharedBank = manifest['kind'] == 'bank';
      if (entries is! List || entries.isEmpty || entries.length > 256 ||
          board['mix'] is! bool || board['factorySoundsInstalled'] is! bool) {
        throw const FormatException('Invalid bank settings.');
      }

      if (sharedBank && entries.length != 1) {
        throw const FormatException('Invalid shared bank.');
      }
      final incomingBanks = <PadBank>[];
      final incomingPads = <int, Pad>{};
      final ids = <int>{};
      final names = <String>{};
      final files = <String>{};
      var largestId = 0;
      for (final entry in entries) {
        if (entry is! Map<String, dynamic>) throw const FormatException('Invalid bank.');
        final id = entry['id'];
        final name = entry['name'];
        final list = entry['pads'];
        if (id is! int || id < 0 || id >= 1000000000 || !ids.add(id) ||
            name is! String || name.trim().isEmpty || name.length > 128 ||
            !names.add(name.toLowerCase()) || list is! List ||
            list.length != (manifest['schema'] == 1 ? legacyPadsPerBank : padsPerBank)) {
          throw const FormatException('Invalid bank or pad count.');
        }
        if (id > largestId) largestId = id;
        final bank = PadBank(id, name);
        incomingBanks.add(bank);
        for (var slot = 0; slot < padsPerBank; slot++) {
          if (slot >= list.length) {
            incomingPads[bank.padKey(slot)] = Pad(padPalette[slot % padPalette.length]);
            continue;
          }
          final item = list[slot];
          if (item is! Map<String, dynamic>) throw const FormatException('Invalid pad.');
          final file = item['file'];
          final color = item['color'];
          final volume = item['volume'];
          final title = item['name'];
          final trimStart = item['trimStartMs'] ?? 0;
          final trimEnd = item['trimEndMs'];
          if (trimStart is! int || trimStart < 0 ||
              (trimEnd != null && (trimEnd is! int || trimEnd <= trimStart))) {
            throw const FormatException('Invalid audio trim settings.');
          }
          if (color is! int || color < 0 || color >= colors.length ||
              title is! String || title.length > 4096 || item['loop'] is! bool ||
              volume is! num || !volume.isFinite || volume < 0 || volume > 1 ||
              (file != null && (file is! String || !validBackupName(file) || !files.add(file)))) {
            throw const FormatException('Invalid pad settings.');
          }
          incomingPads[bank.padKey(slot)] = Pad.fromJson(item);
        }
      }
      final selected = board['selected'];
      final nextId = board['nextId'];
      if (selected is! int || !ids.contains(selected) ||
          nextId is! int || nextId <= largestId || nextId >= 1000000000) {
        throw const FormatException('Invalid bank selection.');
      }
      final extracted = Directory('${work.path}/audio');
      final actual = <String>{};
      await for (final file in extracted.list(followLinks: false)) {
        if (file is! File) throw const FormatException('Invalid audio entry.');
        actual.add(file.uri.pathSegments.last);
      }
      if (actual.length != files.length || !actual.containsAll(files)) {
        throw const FormatException('Backup audio files are missing or unexpected.');
      }

      if (!mounted) return;
      final mode = await showOrchidDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(sharedBank ? 'Import shared bank' : 'Restore backup'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('This backup contains ${incomingBanks.length} banks and ${files.length} sounds.'),
                const SizedBox(height: 12),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.layers_outlined),
                  title: const Text('Merge & Keep Existing'),
                  subtitle: const Text('Keep all current sounds and banks. Add backup banks as new banks.'),
                  onTap: () => Navigator.pop(ctx, 'merge'),
                ),
                if (!sharedBank) ...[
                  const Divider(),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.swap_horiz),
                  title: const Text('Replace Existing'),
                  subtitle: const Text('Replace all current banks, sounds and board settings with this backup.'),
                    onTap: () => Navigator.pop(ctx, 'replace'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ],
        ),
      );
      if (mode == null || !mounted) return;
      final merge = sharedBank || mode == 'merge';
      if (!merge) {
        final confirm = await showOrchidDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Replace existing banks?'),
            content: const Text('This removes your current bank and sound assignments. '
              'Create a backup first if you want to keep them.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Replace')),
            ],
          ),
        );
        if (confirm != true || !mounted) return;
      }

      // Assign fresh IDs and unique names to imported banks without changing
      // existing pads or their positions. Keep the restore format compatible.
      final resultBanks = <PadBank>[];
      final resultPads = <int, Pad>{};
      var resultNextId = nextId;
      final resultSelected = merge ? currentBankId : selected;
      final resultMix = merge ? mix : board['mix'] as bool;
      final resultFreeCharcoal = !merge && board['freeCharcoal'] is bool
          ? board['freeCharcoal'] as bool : freeCharcoal;
      final resultFactoryInstalled = merge
          ? factorySoundsInstalled || (board['factorySoundsInstalled'] as bool)
          : board['factorySoundsInstalled'] as bool;
      if (merge) {
        if (banks.length + incomingBanks.length > 256) {
          throw const FormatException('Merge would exceed the 256-bank backup limit.');
        }
        resultBanks.addAll(banks);
        resultPads.addAll(pads);
        resultNextId = nextBankId;
        for (final bank in banks) {
          if (resultNextId <= bank.id) resultNextId = bank.id + 1;
        }
        if (resultNextId < 0 || resultNextId + incomingBanks.length >= 1000000000) {
          throw const FormatException('No available bank IDs for this merge.');
        }
        final usedNames = banks.map((bank) => bank.name.toLowerCase()).toSet();
        for (final source in incomingBanks) {
          var name = source.name;
          var suffix = 2;
          while (usedNames.contains(name.toLowerCase())) {
            final ending = ' (${suffix++})';
            var base = source.name;
            while (base.length + ending.length > 128) {
              base = String.fromCharCodes(base.runes.take(base.runes.length - 1));
            }
            name = '$base$ending';
          }
          usedNames.add(name.toLowerCase());
          final bank = PadBank(resultNextId++, name);
          resultBanks.add(bank);
          for (var slot = 0; slot < padsPerBank; slot++) {
            resultPads[bank.padKey(slot)] = incomingPads[source.padKey(slot)]!;
          }
        }
      } else {
        resultBanks.addAll(incomingBanks);
        resultPads.addAll(incomingPads);
      }

      // Move verified files to fresh names. Current audio is untouched until
      // the new board has been saved successfully.
      final token = work.uri.pathSegments.where((s) => s.isNotEmpty).last
          .replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
      var counter = 0;
      for (final pad in incomingPads.values) {
        final original = pad.file;
        if (original == null) continue;
        final dot = original.lastIndexOf('.');
        final ext = dot > 0 ? original.substring(dot) : '';
        String name;
        do {
          name = 'restored_${token}_${counter++}$ext';
        } while (await File(pathFor(name)).exists());
        await File('${extracted.path}/$original').rename(pathFor(name));
        newFiles.add(name);
        await _flushAudio(name);
        if (!await validateAudioFile(name)) {
          throw const FormatException('Backup contains invalid or unsupported audio.');
        }
        pad.file = name;
      }

      await stopAll();
      await playbackQueue;
      for (final sub in playerSubscriptions.values.toList()) {
        await sub.cancel();
      }
      for (final player in players.values.toList()) {
        await player.dispose();
      }
      playerSubscriptions.clear();
      players.clear();
      loaded.clear();
      active.clear();
      pending.clear();
      playTickets.clear();
      soloPad = null;
      busy.clear();
      await saveQueue.catchError((Object _) {});
      final oldFiles = pads.values.map((pad) => pad.file).whereType<String>().toSet();
      final restored = jsonEncode({
        'selected': resultSelected,
        'nextId': resultNextId,
        'factorySoundsInstalled': resultFactoryInstalled,
        'mix': resultMix,
        'premiumSkin': merge ? premiumSkin : PremiumAppearance.readSkin(board['premiumSkin']),
        'freeCharcoal': resultFreeCharcoal,
        'banks': resultBanks.map((bank) => {
          'id': bank.id,
          'name': bank.name,
          'pads': List.generate(padsPerBank, (slot) => resultPads[bank.padKey(slot)]!.toJson()),
        }).toList(),
      });
      if (!mounted) return;
      verifiedAudioFiles.clear();
      _audioLengths.clear();
      await _commitBoard(restored);
      committed = true;
      if (mounted) {
        setState(() {
          banks..clear()..addAll(resultBanks);
          pads..clear()..addAll(resultPads);
          currentBankId = resultSelected;
          nextBankId = resultNextId;
          mix = resultMix;
          freeCharcoal = resultFreeCharcoal;
          if (!merge) {
            premiumSkin = PremiumAppearance.readSkin(board['premiumSkin']);
          }
          factorySoundsInstalled = resultFactoryInstalled;
        });
      }
      if (!merge) {
        for (final file in oldFiles) {
          if (!newFiles.contains(file)) await deleteAudio(file);
        }
      }
      message(merge
          ? 'Backup merged: ${incomingBanks.length} banks added. Existing sounds kept.'
          : 'Backup restored successfully.');
    } on FormatException catch (e) {
      message(e.message);
    } on PlatformException catch (e) {
      message(e.message ?? 'Invalid backup or unable to read ZIP.');
    } catch (_) {
      message('Restore could not be completed. Check the backup and available storage.');
    } finally {
      if (!committed) {
        for (final file in newFiles) {
          await deleteAudio(file);
        }
      }
      if (stage != null) {
        try { await stage.delete(recursive: true); } catch (_) {}
      }
    }
  }

  void message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String pathFor(String filename) => '${audioDirectory!.path}/$filename';

  Future<void> _copyAudioFromPath(String source, String filename) async {
    final file = File(source);
    if (Platform.isAndroid) {
      final size = await file.length();
      final available = await _supportChannel.invokeMethod<int>('availableAudioStorage');
      // Keep a small reserve for the board journal and Android bookkeeping.
      if (available != null && available < size + 16 * 1024 * 1024) {
        throw PlatformException(code: 'storage_full',
          message: 'Not enough phone storage. Free some space before importing.');
      }
    }
    await file.copy(pathFor(filename));
  }

  Future<void> _flushAudio(String filename) async {
    // Ensure copied bytes are flushed before a snapshot can reference them.
    final handle = await File(pathFor(filename)).open(mode: FileMode.append);
    try {
      await handle.flush();
    } finally {
      await handle.close();
    }
  }

  Future<void> deleteAudio(String? filename) async {
    if (filename == null || !validBackupName(filename)) return;
    // A failed mutation or a retained recovery generation must not lose audio.
    if (_committedFiles.contains(filename) || _previousFiles.contains(filename)) return;
    verifiedAudioFiles.remove(filename);
    _audioLengths.remove(filename);
    try {
      final f = File(pathFor(filename));
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  static const supportedAudioExtensions = <String>[
    'mp3', 'wav', 'm4a', 'aac', 'flac', 'ogg', 'opus', 'amr',
  ];
  final verifiedAudioFiles = <String>{};
  // Imported files are immutable; replacement always uses a fresh filename.
  final _audioLengths = <String, int>{};

  Future<int> _audioLength(String name) async {
    final cached = _audioLengths[name];
    if (cached != null) return cached;
    final stat = await File(pathFor(name)).stat();
    if (stat.type != FileSystemEntityType.file) return -1;
    return _audioLengths[name] = stat.size;
  }

  Future<bool> validateAudioFile(String filename) async {
    final file = File(pathFor(filename));
    if (!await file.exists()) return false;
    final size = await file.length();
    if (size == 0) return false;
    if (_audioLengths[filename] != size) verifiedAudioFiles.remove(filename);
    _audioLengths[filename] = size;
    final dot = filename.lastIndexOf('.');
    if (dot < 0 || !supportedAudioExtensions.contains(
        filename.substring(dot + 1).toLowerCase())) return false;
    if (verifiedAudioFiles.contains(filename)) return true;
    final valid = await _supportChannel.invokeMethod<bool>(
      'validateAudio', {'path': file.path},
    ).timeout(const Duration(seconds: 10));
    if (valid == true) verifiedAudioFiles.add(filename);
    return valid == true;
  }

  // Compare actual bytes, not filenames or user-edited pad labels.
  // Read in small chunks so long tracks do not need to fit in memory.
  Future<bool> sameAudioContent(File first, File second, int size) async {
    final left = await first.open();
    try {
      final right = await second.open();
      try {
        const chunkSize = 64 * 1024;
        var remaining = size;
        while (remaining > 0) {
          final count = remaining < chunkSize ? remaining : chunkSize;
          final a = await left.read(count);
          final b = await right.read(count);
          if (a.length != count || b.length != count) return false;
          for (var i = 0; i < count; i++) {
            if (a[i] != b[i]) return false;
          }
          remaining -= count;
        }
        return true;
      } finally {
        await right.close();
      }
    } finally {
      await left.close();
    }
  }

  Future<bool> confirmDuplicateAudio(String filename, int targetIndex) async {
    final candidate = File(pathFor(filename));
    final size = await candidate.length();
    _audioLengths[filename] = size;
    final matches = <(String, int, String)>[];
    final checked = <String, bool>{};
    final existingNames = pads.entries.where((entry) => entry.key != targetIndex)
        .map((entry) => entry.value.file).whereType<String>().toSet();
    // Warm file-size metadata in bounded batches; never open every song
    // again for each import. Exact byte comparison still decides duplicates.
    final uncached = existingNames.where((name) => !_audioLengths.containsKey(name)).toList();
    for (var offset = 0; offset < uncached.length; offset += 24) {
      await Future.wait(uncached.skip(offset).take(24).map(_audioLength));
      if (!mounted) return false;
    }
    for (final bank in banks) {
      for (var slot = 0; slot < padsPerBank; slot++) {
        final key = bank.padKey(slot);
        if (key == targetIndex) continue;
        final pad = pads[key];
        final existing = pad?.file;
        if (existing == null || pad == null) continue;
        var identicalAudio = checked[existing];
        if (identicalAudio == null) {
          final file = File(pathFor(existing));
          identicalAudio = await _audioLength(existing) == size &&
              await file.exists() &&
              await sameAudioContent(candidate, file, size);
          checked[existing] = identicalAudio;
        }
        if (identicalAudio) {
          matches.add((bank.name, slot + 1, pad.name));
        }
      }
    }
    if (!mounted) return false;
    if (matches.isEmpty) return true;
    return await showOrchidDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.library_music_outlined),
        title: const Text('Audio already added'),
        content: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('This audio is already assigned to:'),
            const SizedBox(height: 12),
            for (final match in matches)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '${match.$1} · P${match.$2.toString().padLeft(2, '0')}'
                  '${match.$3.isEmpty ? '' : ' — ${match.$3}'}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            const SizedBox(height: 8),
            const Text('Do you want to add the same audio to this pad as well?'),
          ],
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Add anyway'),
          ),
        ],
      ),
    ) == true;
  }

  // Called while the SET menu holds the editing lock.
  Future<void> bulkImport() async {
    final empty = List.generate(padsPerBank, currentBank.padKey)
        .where((index) => pads[index]?.file == null).toList();
    if (empty.isEmpty) {
      message('This bank is full. Select a bank with empty pads.');
      return;
    }
    final AudioPickerChoice choice;
    if (Platform.isAndroid) {
      final selected = await Navigator.of(context).push<AudioPickerChoice>(
        MaterialPageRoute(builder: (_) => AudioLibraryPicker(
          beforePreview: stopAll, bulkLimit: empty.length)),
      );
      if (selected == null || !mounted) return;
      choice = selected;
    } else {
      choice = const AudioPickerChoice.folder();
    }
    final sources = <(String, String, String?, String?)>[];
    if (choice.multiple.isNotEmpty) {
      for (final track in choice.multiple) {
        sources.add((track.name, track.name.split('.').last.toLowerCase(), null, track.uri));
      }
    } else {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom, allowedExtensions: supportedAudioExtensions,
        allowMultiple: true,
        withData: false,
      );
      if (result == null || !mounted) return;
      for (final file in result.files) {
        sources.add((file.name, (file.extension ?? '').toLowerCase(), file.path, null));
      }
    }
    if (!mounted || sources.isEmpty) return;
    final proceed = await showOrchidDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Import audio'),
      content: Text('${sources.length} selected • ${empty.length} empty pads in ${currentBank.name}. '
        'Songs will fill empty pads in order. Existing sounds will not be replaced.'
        '${sources.length > empty.length ? ' Import stops when this bank is full.' : ''}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Import')),
      ],
    ));
    if (proceed != true || !mounted) return;
    final progress = ValueNotifier<String>('Preparing audio files…');
    var cancelled = false;
    final progressRoute = DialogRoute<void>(context: context, barrierDismissible: false,
      builder: (ctx) => OrchidRouteTheme(builder: (ctx) => PopScope(canPop: false, child: AlertDialog(
        title: const Text('Importing audio'),
        content: ValueListenableBuilder<String>(valueListenable: progress,
          builder: (_, value, _) => Column(mainAxisSize: MainAxisSize.min, children: [
            const LinearProgressIndicator(), const SizedBox(height: 16), Text(value),
          ])),
        actions: [TextButton(onPressed: () {
          cancelled = true;
          progress.value = 'Stopping after the current file…';
        }, child: const Text('Stop import'))],
      ))));
    final navigator = Navigator.of(context);
    unawaited(navigator.push(progressRoute));
    var added = 0;
    var skipped = 0;
    var failed = 0;
    var storageFull = false;
    try {
      for (var i = 0; i < sources.length && added < empty.length && !cancelled && mounted; i++) {
        final source = sources[i];
        final index = empty[added];
        progress.value = '${i + 1} / ${sources.length} — ${source.$1}';
        String? copied;
        try {
          if (!supportedAudioExtensions.contains(source.$2) ||
              (source.$3 == null && source.$4 == null)) {
            failed++;
            continue;
          }
          copied = 'pad_${index}_${DateTime.now().microsecondsSinceEpoch}.${source.$2}';
          if (source.$4 != null) {
            final success = await _supportChannel.invokeMethod<bool>('copyLibraryAudio', {
              'uri': source.$4, 'destination': pathFor(copied),
            });
            if (success != true) throw StateError('Unable to copy audio.');
          } else {
            await _copyAudioFromPath(source.$3!, copied);
          }
          await _flushAudio(copied);
          if (!await validateAudioFile(copied)) { failed++; continue; }
          if (!mounted || cancelled) break;
          if (!await confirmDuplicateAudio(copied, index)) { skipped++; continue; }
          if (!mounted || cancelled) break;
          final pad = pads[index]!;
          final oldName = pad.name;
          final oldStart = pad.trimStartMs;
          final oldEnd = pad.trimEndMs;
          setState(() {
            pad.file = copied;
            pad.name = source.$1.replaceFirst(RegExp(r'\.[^.]+$'), '');
            pad.trimStartMs = 0;
            pad.trimEndMs = null;
          });
          try {
            await save();
          } catch (_) {
            if (mounted) setState(() {
              pad.file = null; pad.name = oldName;
              pad.trimStartMs = oldStart; pad.trimEndMs = oldEnd;
            });
            rethrow;
          }
          copied = null;
          added++;
        } on PlatformException catch (error) {
          failed++;
          if (error.code == 'storage_full') {
            storageFull = true;
            break;
          }
        } catch (_) {
          failed++;
        } finally {
          await deleteAudio(copied);
        }
      }
    } finally {
      if (navigator.mounted && progressRoute.isActive) navigator.removeRoute(progressRoute);
      // Let the dialog detach its listener before disposing the notifier.
      WidgetsBinding.instance.addPostFrameCallback((_) => progress.dispose());
    }
    if (mounted) {
      final remaining = sources.length - added - skipped - failed;
      message('Imported $added • Skipped $skipped • Failed $failed'
        '${remaining > 0 ? ' • Not imported $remaining' : ''}'
        '${storageFull ? ' • Storage full. Free space to continue.' : ''}');
    }
  }

  Future<void> assign(int index) async {
    if (!ready || editing || stopping || busy.contains(index)) return;
    _clearPrepared();
    setState(() { editing = true; busy.add(index); });
    String? copied;
    try {
      final AudioPickerChoice choice;
      if (Platform.isAndroid) {
        final selected = await Navigator.of(context).push<AudioPickerChoice>(
          MaterialPageRoute(builder: (_) => AudioLibraryPicker(beforePreview: stopAll)),
        );
        if (selected == null || !mounted) return;
        choice = selected;
      } else {
        choice = const AudioPickerChoice.folder();
      }
      final libraryAudio = choice.audio;
      String pickedName;
      String ext;
      String? sourcePath;
      if (libraryAudio != null) {
        pickedName = libraryAudio.name;
        ext = pickedName.split('.').last.toLowerCase();
      } else {
        final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: supportedAudioExtensions,
          allowMultiple: false,
          withData: false,
        );
        if (result == null || result.files.single.path == null) return;
        final picked = result.files.single;
        pickedName = picked.name;
        ext = (picked.extension ?? '').toLowerCase();
        sourcePath = picked.path;
      }
      if (!supportedAudioExtensions.contains(ext)) {
        message('Select an audio file, not an image or video.');
        return;
      }
      copied = 'pad_${index}_${DateTime.now().microsecondsSinceEpoch}.$ext';
      if (libraryAudio != null) {
        final success = await _supportChannel.invokeMethod<bool>('copyLibraryAudio', {
          'uri': libraryAudio.uri, 'destination': pathFor(copied),
        });
        if (success != true) throw StateError('Unable to copy audio.');
      } else {
        await _copyAudioFromPath(sourcePath!, copied);
      }
      await _flushAudio(copied);
      if (!await validateAudioFile(copied)) {
        message('Invalid or unsupported audio file. Your existing sound has not changed.');
        return;
      }
      if (!mounted) return;
      if (!await confirmDuplicateAudio(copied, index) || !mounted) return;
      // Only a verified audio file can replace the previous assignment.
      // Import does not load or play a source in just_audio.
      await playbackQueue.catchError((Object _) {});
      if (!mounted) return;
      await enqueuePlayback(() => halt(index));
      if (!mounted) return;
      final pad = pads[index]!;
      final oldFile = pad.file;
      final oldName = pad.name;
      final oldStart = pad.trimStartMs;
      final oldEnd = pad.trimEndMs;
      final name = pickedName.replaceFirst(RegExp(r'\.[^.]+$'), '');
      setState(() {
        pad.file = copied;
        pad.name = name;
        pad.trimStartMs = 0;
        pad.trimEndMs = null;
      });
      try {
        await save();
      } catch (_) {
        if (mounted) setState(() {
          pad.file = oldFile; pad.name = oldName;
          pad.trimStartMs = oldStart; pad.trimEndMs = oldEnd;
        });
        rethrow;
      }
      copied = null;
      await deleteAudio(oldFile);
    } on PlatformException catch (error) {
      message(error.code == 'storage_full'
          ? 'Not enough phone storage. Existing sounds were kept.'
          : 'Unable to import this audio file. Select a supported audio format.');
    } catch (_) {
      message('Unable to import this audio file. Select a supported audio format.');
    } finally {
      await deleteAudio(copied);
      if (mounted) { setState(() { editing = false; busy.remove(index); }); _scheduleWarm(soloPad); }
    }
  }

  // Release native decoders when a pad is stopped. A finished player must
  // not keep its playing flag or native audio resources indefinitely.
  Future<void> halt(int index) async {
    final preview = _effectPreviewSession;
    if (preview != null && preview.index == index) {
      preview.player = null;
      preview.ticket = null;
    }
    playTickets.remove(index);
    if (mounted && active.contains(index)) setState(() => active.remove(index));
    _publishSearchPlayback();
    final player = players[index];
    loaded.remove(index);
    if (player == null) return;
    await premiumAudio.release(player);
    try {
      if (player.playing || player.processingState != ProcessingState.idle) {
        await player.stop().timeout(const Duration(seconds: 4));
      }
    } catch (_) {
      // Release the decoder even if native stop fails.
    } finally {
      await discardPlayer(index, player);
    }
  }

  Future<void> discardPlayer(int index, AudioPlayer player) async {
    if (!identical(players[index], player)) return;
    final preview = _effectPreviewSession;
    if (preview != null && identical(preview.player, player)) {
      preview.player = null;
      preview.ticket = null;
    }
    players.remove(index);
    _mediaGuarded.remove(player);
    await premiumAudio.release(player);
    loaded.remove(index);
    playTickets.remove(index);
    if (mounted && active.contains(index)) setState(() => active.remove(index));
    _publishSearchPlayback();
    try {
      await playerSubscriptions.remove(index)?.cancel().timeout(const Duration(seconds: 2));
    } catch (_) {}
    try {
      await player.dispose().timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  bool _idleCleanupQueued = false;
  bool get _boardHidden {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == AppLifecycleState.hidden || state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
  }

  // Dispose only unused, non-playing board decoders. Never interrupt an
  // active pad, pending tap, preview or import; serialize with playback.
  void _releaseIdlePlayers({bool memoryPressure = false}) {
    if (_idleCleanupQueued || players.isEmpty || editing || stopping) return;
    _idleCleanupQueued = true;
    unawaited(enqueuePlayback(() async {
      if (!mounted || editing || stopping || (!memoryPressure && !_boardHidden)) return;
      for (final entry in players.entries.toList()) {
        if (!mounted || editing || stopping || (!memoryPressure && !_boardHidden)) break;
        final index = entry.key, player = entry.value;
        if (!identical(players[index], player) || player.playing ||
            active.contains(index) || pending.containsKey(index) ||
            playTickets.containsKey(index) || _effectPreviewSession?.index == index) continue;
        await halt(index);
      }
    }).catchError((Object _) {}).whenComplete(() { _idleCleanupQueued = false; }));
  }

  Future<void> enqueuePlayback(Future<void> Function() command) {
    playbackQueue = playbackQueue.catchError((Object _) {}).then((_) async {
      if (mounted) await command();
    });
    return playbackQueue;
  }

  bool _effectPreviewOpen(_EffectPreviewSession preview) =>
      identical(_effectPreviewSession, preview) && mounted && editing &&
      !stopping && stopEpoch == preview.epoch && premiumTimeValid;

  bool _ownsEffectPreview(_EffectPreviewSession preview) =>
      mounted && !stopping && editing && stopEpoch == preview.epoch &&
      preview.player != null && preview.ticket != null &&
      identical(players[preview.index], preview.player) &&
      playTickets[preview.index] == preview.ticket &&
      !pending.containsKey(preview.index) && (mix || soloPad == preview.index);

  // A playing pad continues from its current position, but the EQ editor
  // temporarily disables native repeat. Opening the editor never plays audio.
  Future<void> _beginEffectPreview(_EffectPreviewSession preview) async {
    _effectPreviewSession = preview;
    if (!_ownsEffectPreview(preview)) return;
    try {
      await enqueuePlayback(() async {
        if (!_effectPreviewOpen(preview) || !_ownsEffectPreview(preview)) return;
        final player = preview.player!;
        if (player.loopMode != LoopMode.off) {
          await player.setLoopMode(LoopMode.off).timeout(const Duration(seconds: 4));
        }
        if (player.processingState == ProcessingState.completed && player.playing) {
          await player.pause().timeout(const Duration(seconds: 4));
        }
      });
    } catch (_) {
      // If repeat cannot be disabled, stop rather than auto-repeat.
      if (_ownsEffectPreview(preview)) {
        await enqueuePlayback(() async {
          if (_ownsEffectPreview(preview)) await halt(preview.index);
        }).catchError((Object _) {});
      }
    }
  }

  // Dialog dismissal revokes all future preview-start requests. Restore
  // normal pad repeat only after its draft effects have been committed or
  // reverted by the caller. A completed preview remains stopped.
  Future<void> _finishEffectPreview(_EffectPreviewSession preview) async {
    if (identical(_effectPreviewSession, preview)) _effectPreviewSession = null;
    try {
      await enqueuePlayback(() async {
        if (!_ownsEffectPreview(preview)) return;
        final player = preview.player!;
        if (player.processingState == ProcessingState.completed || !player.playing) {
          await halt(preview.index);
          return;
        }
        final savedMode = pads[preview.index]?.loop == true ? LoopMode.one : LoopMode.off;
        if (player.loopMode != savedMode) {
          try {
            await player.setLoopMode(savedMode).timeout(const Duration(seconds: 4));
          } catch (_) {
            if (_ownsEffectPreview(preview)) await halt(preview.index);
          }
        }
      });
    } catch (_) {}
  }

  void releaseCompleted(int index, AudioPlayer player, int ticket) {
    unawaited(enqueuePlayback(() async {
      if (!identical(players[index], player) ||
          playTickets[index] != ticket || pending.containsKey(index) ||
          player.processingState != ProcessingState.completed) return;
      final preview = _effectPreviewSession;
      if (preview != null && preview.index == index && preview.ticket == ticket &&
          identical(preview.player, player) && _effectPreviewOpen(preview)) {
        // Keep the completed clipped source ready for the user's next click.
        // Do NOT seek, play, or change the pitch/EQ settings on completion.
        try {
          if (player.playing) await player.pause().timeout(const Duration(seconds: 4));
        } catch (_) {
          if (_ownsEffectPreview(preview)) await halt(index);
        }
        return;
      }
      // Retain only the last Solo player while it is the selected pad.
      // Pause and rewind so the next tap can reuse the existing decoder.
      if (!mix && soloPad == index && index ~/ padsPerBank == currentBankId &&
          !editing && !stopping && !_boardHidden && loaded[index] == pads[index]?.file) {
        playTickets.remove(index);
        if (mounted && active.contains(index)) setState(() => active.remove(index));
        try {
          await _applyMediaGain(player, 0, true);
          await player.pause().timeout(const Duration(seconds: 4));
          await player.seek(Duration.zero).timeout(const Duration(seconds: 4));
        } catch (_) {
          await halt(index);
        }
      } else {
        await halt(index);
      }
    }).catchError((Object _) {}));
  }

  Future<void> stopAll() async {
    if (stopping) return;
    _clearPrepared();
    stopEpoch++;
    _effectPreviewSession = null;
    setState(() {
      stopping = true;
      soloPad = null;
      active.clear();
      pending.clear();
      playTickets.clear();
    });
    _searchPlayback?.positions.clear();
    _publishSearchPlayback();
    try {
      await enqueuePlayback(() async {
        await Future.wait(players.keys.toList().map(halt));
      });
    } catch (_) {
      message('Could not stop one of the sounds.');
    } finally {
      if (mounted) setState(() => stopping = false);
    }
  }

  Future<void> trigger(int index, {_EffectPreviewSession? preview,
    PadEffects? previewEffects, _BoardSearchPlayback? search, Duration? resumeAt}) async {
    final manualPreview = preview != null;
    final searchAllowed = search != null && editing && identical(_searchPlayback, search);
    if (!ready || stopping || !pads.containsKey(index) ||
        (preview != null ? !_effectPreviewOpen(preview) || preview.index != index || previewEffects == null
          : search != null ? !searchAllowed : editing)) return;
    refreshPremium();
    final usePremium = premiumActive;
    if (pads[index]!.file == null) {
      if (search == null) await assign(index);
      return;
    }
    final epoch = stopEpoch;
    final ticket = ++tapSerial;
    setState(() {
      if (!mix) {
        soloPad = index;
        active.clear();
        pending.clear();
      }
      pending[index] = ticket;
    });
    _publishSearchPlayback();

    bool isCurrent() => mounted && epoch == stopEpoch && !stopping &&
        pending[index] == ticket && (mix || soloPad == index) &&
        (preview == null || _effectPreviewOpen(preview));

    try {
      await enqueuePlayback(() async {
        if (!isCurrent()) return;
        final pad = pads[index]!;
        final file = pad.file;
        if (file == null) return;
        if (!await validateAudioFile(file)) {
          if (isCurrent()) message('Invalid audio on this pad. Hold the pad to replace or remove it.');
          // Existing bad files cannot be sent to the decoder.
          if (isCurrent() && !mix) {
            for (final other in players.keys.toList()) { await halt(other); }
          }
          return;
        }
        if (!isCurrent()) return;

        if (!mix) {
          for (final other in players.keys.toList()) {
            if (other != index) await halt(other);
          }
        }
        if (!isCurrent()) return;

        // Bound native decoder resources, not the number of stored songs.
        if (mix && !players.containsKey(index)) {
          for (final entry in players.entries.toList()) {
            if (entry.value.processingState == ProcessingState.completed) {
              await halt(entry.key);
            }
          }
          if (!isCurrent()) return;
          if (players.length >= 12) {
            message('12 sounds are already playing. Stop playback or use Solo mode.');
            return;
          }
        }

        final warm = _prepared.remove(index);
        AudioPlayer? preparedPlayer;
        if (warm != null) {
          if (!mix && !players.containsKey(index) && warm.matches(pad) &&
              warm.player.processingState == ProcessingState.ready) {
            preparedPlayer = warm.player;
          } else {
            unawaited(warm.player.dispose().catchError((Object _) {}));
          }
        }
        final player = playerFor(index, prepared: preparedPlayer);
        if (preparedPlayer != null) loaded[index] = file;
        try {
        playTickets.remove(index);
        final mutedAtRestart = await _readMediaMuted();
        if (!isCurrent()) {
          await halt(index);
          return;
        }
        // Mute before touching the old decoder or restarting at position zero.
        if (mutedAtRestart) await _applyMediaGain(player, 0, true);
        if (player.playing) {
          await player.pause().timeout(const Duration(seconds: 4));
        }
        if (!isCurrent()) {
          await halt(index);
          return;
        }
        var freshlyPrepared = preparedPlayer != null;
        if (loaded[index] != file || player.processingState == ProcessingState.idle) {
          await _prepareSource(player, file, pad.trimStartMs, pad.trimEndMs);
          loaded[index] = file;
          freshlyPrepared = true;
        }
        if (!isCurrent()) {
          await halt(index);
          return;
        }
        final targetLoop = manualPreview ? LoopMode.off : (pad.loop ? LoopMode.one : LoopMode.off);
        if (player.loopMode != targetLoop) {
          await player.setLoopMode(targetLoop).timeout(const Duration(seconds: 4));
        }
        // The explicit Restart action carries the dialog's latest draft.
        // Ordinary pad taps continue to use only the persisted settings.
        final applied = await premiumAudio.apply(player,
          previewEffects ?? (usePremium ? pad.effects : const PadEffects()));
        if (!applied.ok && mounted) message('Some audio effects are unavailable on this device; playing with safe settings.');
        final gain = _padGain(index, pad) * applied.volumeScale;
        // Retain mute through source loading, effect setup and seek.
        if (mutedAtRestart || _mediaMuted) await _applyMediaGain(player, gain, true);
        // Search-only resume preserves the paused position. Normal pad
        // taps and the effects Restart action still start at the trim start.
        final duration = player.duration;
        final position = search != null && resumeAt != null && resumeAt > Duration.zero &&
            (duration == null || resumeAt < duration) ? resumeAt : Duration.zero;
        // Only skip the redundant seek for a newly prepared, ready source
        // at zero. Replays, search resumes and non-zero positions still seek.
        if (!freshlyPrepared || position != Duration.zero ||
            player.position != Duration.zero || player.processingState != ProcessingState.ready) {
          await player.seek(position).timeout(const Duration(seconds: 4));
        }
        final mutedAtPlay = await _readMediaMuted();
        if (!isCurrent()) {
          await halt(index);
          return;
        }
        // Restore the exact saved pad gain only before starting playback.
        await _applyMediaGain(player, _padGain(index, pad) * applied.volumeScale, mutedAtPlay);
        if (!isCurrent()) {
          await halt(index);
          return;
        }

        playTickets[index] = ticket;
        if (preview != null) {
          preview.player = player;
          preview.ticket = ticket;
        }
        setState(() => active.add(index));
        final startedPlayer = player;
        _watchMediaMute();
        // play() completes when playback ends or is interrupted, not when
        // it starts. Never block the command queue on that Future.
        unawaited(startedPlayer.play().catchError((Object error) {
          if (!mounted || playTickets[index] != ticket ||
              !identical(players[index], startedPlayer)) return;
          setState(() => active.remove(index));
          _publishSearchPlayback();
          unawaited(enqueuePlayback(() async {
            if (playTickets[index] == ticket &&
                !pending.containsKey(index) &&
                identical(players[index], startedPlayer)) {
              await halt(index);
            }
          }).catchError((Object _) {}));
          message('Unable to play sound.');
        }));
        } catch (_) {
          await discardPlayer(index, player);
          rethrow;
        }
      });
    } catch (_) {
      if (isCurrent()) {
        try { await enqueuePlayback(() async {
          if (isCurrent()) await halt(index);
        }); } catch (_) {}
        message('Unable to play sound. Try replacing the file.');
      }
    } finally {
      if (mounted && pending[index] == ticket) {
        setState(() {
          pending.remove(index);
          final player = players[index];
          if (playTickets[index] != ticket || player == null ||
              !player.playing || player.processingState == ProcessingState.completed) {
            active.remove(index);
          }
        });
        final player = players[index];
        if (player != null && playTickets[index] == ticket &&
            player.processingState == ProcessingState.completed) {
          releaseCompleted(index, player, ticket);
        }
        _scheduleWarm(index);
      }
      _publishSearchPlayback();
    }
  }

  Future<void> edit(int index) async {
    if (!ready || editing || stopping || busy.contains(index)) return;
    _clearPrepared();
    setState(() => editing = true);
    final pad = pads[index]!;
    final controller = TextEditingController(text: pad.name);
    // Match the visible board: the dark default, flight case and metal
    // console use fixed lighting; only these other skins use the pad palette.
    final editorSkin = premiumSession ? premiumSkin : 0;
    final supportsPadColour = (editorSkin == 0 && !freeCharcoal) ||
        editorSkin == PremiumAppearance.studioSkin ||
        editorSkin == PremiumAppearance.percussionSkin;
    var selected = pad.colorIndex;
    var loop = pad.loop;
    var volume = pad.volume;
    // Coalesce native volume writes without a debounce: first change goes
    // straight to the playback queue, later drag values replace stale ones.
    bool volumeTouched = false, volumeDirty = false, volumeEditorClosed = false;
    bool volumeWarned = false;
    Future<void>? volumeWork;
    Future<void> applyLiveVolume() async {
      final player = players[index];
      final ticket = playTickets[index];
      final epoch = stopEpoch;
      bool stillPlaying() => mounted && editing && !stopping &&
          stopEpoch == epoch && identical(players[index], player) &&
          ticket != null && playTickets[index] == ticket &&
          !pending.containsKey(index) && active.contains(index) &&
          (mix || soloPad == index) && player?.playing == true &&
          (player?.processingState == ProcessingState.ready ||
              player?.processingState == ProcessingState.buffering);
      if (player == null || !stillPlaying()) return;
      try {
        final muted = await _readMediaMuted();
        if (!stillPlaying()) return;
        await _applyMediaGain(player, _padGain(index, pad) * premiumAudio.scaleFor(player), muted);
      } catch (_) {
        if (mounted && stillPlaying() && !volumeWarned) {
          volumeWarned = true;
          message('Live volume could not be updated. Save the change to apply it on the next play.');
        }
      }
    }

    void flushVolume() {
      if (volumeWork != null || !volumeDirty || volumeEditorClosed) return;
      volumeDirty = false;
      final work = enqueuePlayback(applyLiveVolume).catchError((Object _) {});
      volumeWork = work;
      unawaited(work.whenComplete(() {
        volumeWork = null;
        if (volumeDirty && !volumeEditorClosed) flushVolume();
      }));
    }

    void changeVolume(double value) {
      if (volumeEditorClosed) return;
      volumeTouched = true;
      _padVolumeDraft = (index, value);
      volumeDirty = true;
      flushVolume();
    }

    var trim = TrimRange(pad.trimStartMs, pad.trimEndMs);
    var effects = pad.effects;
    final originalEffects = pad.effects;
    AudioPlayer? previewPlayer = players[index];
    int? previewTicket = playTickets[index];
    var previewEpoch = stopEpoch;
    PadEffects? pendingEffects;
    PadEffects? lastPreview;
    Future<void>? previewWork;
    bool previewFailed = false;
    bool previewWarned = false;
    bool previewTouched = false;

    bool sameEffects(PadEffects a, PadEffects b) => a.sameAs(b);
    bool ownsPreviewPlayer() => mounted && editing && !stopping &&
        stopEpoch == previewEpoch && previewPlayer != null &&
        identical(players[index], previewPlayer) &&
        previewTicket != null && playTickets[index] == previewTicket &&
        !pending.containsKey(index) && (mix || soloPad == index);
    bool canPreview() {
      if (!ownsPreviewPlayer()) return false;
      final player = previewPlayer!;
      return active.contains(index) && player.playing &&
          (player.processingState == ProcessingState.ready ||
              player.processingState == ProcessingState.buffering);
    }

    Future<void> applyPreview(PadEffects target, {bool restoring = false}) async {
      if (!canPreview() || (!restoring && !premiumTimeValid)) return;
      final player = previewPlayer!;
      if (!previewFailed && lastPreview != null && sameEffects(lastPreview!, target)) return;
      try {
        final muted = await _readMediaMuted();
        if (!canPreview() || (!restoring && !premiumTimeValid)) return;
        previewTouched = true;
        // EQ changes are published as a single PCM target. Do not rewrite
        // the player's volume before every slider update.
        final applied = await premiumAudio.apply(player, target, live: true);
        if (!canPreview()) return;
        final wantedGain = _padGain(index, pad) * applied.volumeScale;
        final currentlyMuted = await _readMediaMuted();
        if (!canPreview()) return;
        if ((player.volume - (currentlyMuted ? 0 : wantedGain)).abs() > 0.0001 || muted != currentlyMuted) {
          await _applyMediaGain(player, wantedGain, currentlyMuted);
        }
        previewFailed = !applied.ok;
        lastPreview = applied.ok ? target : null;
      } catch (_) {
        previewFailed = true;
        lastPreview = null;
        if (canPreview()) {
          try { await _applyMediaGain(player, _padGain(index, pad) * premiumAudio.scaleFor(player), await _readMediaMuted()); } catch (_) {}
        }
      }
      if (previewFailed && !previewWarned && mounted) {
        previewWarned = true;
        message('Some live effects are unavailable on this device.');
      }
    }

    // Coalesce slider changes: at most one queued native operation and one
    // latest target. Do not build a backlog while the user drags a slider.
    void flushPreview() {
      if (previewWork != null || pendingEffects == null) return;
      if (!canPreview() || !premiumTimeValid) { pendingEffects = null; return; }
      final target = pendingEffects!;
      pendingEffects = null;
      final work = enqueuePlayback(() => applyPreview(target)).catchError((Object _) {});
      previewWork = work;
      unawaited(work.whenComplete(() {
        previewWork = null;
        if (pendingEffects != null && canPreview() && premiumTimeValid) {
          flushPreview();
        }
      }));
    }
    void schedulePreview(PadEffects target) {
      if (!canPreview() || !premiumTimeValid) return;
      pendingEffects = target;
      // Send the first change immediately. While native work is in flight,
      // flushPreview keeps only the latest control position.
      flushPreview();
    }
    Future<void> settlePreview(PadEffects target, {bool restoring = false}) async {
      pendingEffects = null;
      final work = previewWork;
      if (work != null) await work;
      pendingEffects = null;
      if (canPreview() && (restoring || premiumTimeValid)) {
        await enqueuePlayback(() => applyPreview(target, restoring: restoring));
      }
    }
    Future<void> restartPreview(_EffectPreviewSession preview, PadEffects current) async {
      pendingEffects = null;
      final work = previewWork;
      if (work != null) await work;
      if (!_effectPreviewOpen(preview)) return;
      await trigger(index, preview: preview, previewEffects: current);
      if (!_effectPreviewOpen(preview)) return;
      if (_ownsEffectPreview(preview)) {
        previewPlayer = preview.player;
        previewTicket = preview.ticket;
        previewTouched = true;
        // A future live/restore operation must still apply its requested
        // settings, even if the device reported partial effect support.
        lastPreview = null;
      }
    }

    var openingTrim = false, openingEffects = false;
    var loadingPadReward = false;
    String? padRewardFailure;
    bool canOfferPadReward() => !premiumTimeValid && !premiumRestorePending &&
        !_premiumRestoreInFlight && !premiumRewardBusy && rewardedEnabled &&
        adsAllowed && !subscription.adFree && PremiumReward.available;
    // One warm session per populated pad editor. Loading and secure
    // time preparation run in parallel; never show without consent and tap.
    bool rewardEditorOpen = true;
    Future<int?>? preparedRewardTime;
    bool canWarmPadReward() => _onlineForReward && rewardEditorOpen && mounted && editing &&
        !stopping && pad.file != null && !premiumTimeValid &&
        !premiumRestorePending && !_premiumRestoreInFlight &&
        rewardedEnabled && adsAllowed && !subscription.adFree &&
        PremiumReward.available;
    Future<int?> preparePadRewardTime() async {
      try {
        if (!canWarmPadReward() || !await PremiumClock.sync() ||
            !canWarmPadReward()) return null;
        final boot = PremiumClock.boot;
        return await PremiumAccessStore.prepare(boot) &&
            PremiumClock.boot == boot ? boot : null;
      } catch (_) { return null; }
    }
    void warmPadReward() {
      if (!canWarmPadReward() ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      preparedRewardTime ??= preparePadRewardTime();
      unawaited(PremiumReward.preload(canWarmPadReward));
    }
    _warmOpenPadReward = warmPadReward;
    warmPadReward();
    // Reserve stable space while initial consent/remote config is pending.
    // The header still requests/shows only with live permission; a known
    // remote OFF or paid membership does not reserve a new slot.
    final reserveEditorBanner = _padBannerPermission.value ||
        (Platform.isAndroid && !subscription.adFree &&
          (!_remoteAdsResolved || remoteAdsEnabled) &&
          (!_remoteAdsResolved || !_consentRefreshOk));
    // Preserve the same TextField/focus when a keyboard or short viewport
    // moves the name between the fixed header and the compact scroll layout.
    final soundNameKey = GlobalKey();
    String? action;
    try {
      action = await showOrchidSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(builder: (context, update) {
        return SafeArea(child: LayoutBuilder(builder: (context, viewport) {
          final keyboard = MediaQuery.viewInsetsOf(context).bottom;
          final reserve = reserveEditorBanner && keyboard == 0 &&
              viewport.maxWidth >= _PadEditorBannerHeader.minWidth &&
              viewport.maxHeight >= _PadEditorBannerHeader.minHeight;
          final palette = OrchidPalette.of(context);
          // Keep the whole name field above the scroll viewport on normal
          // screens, so its floating label cannot slide under the fixed ad.
          // On very short/keyboard-reduced screens, allow normal scrolling
          // instead of forcing an oversized fixed header.
          final textScaler = MediaQuery.textScalerOf(context);
          final pinSoundName = reserve || viewport.maxHeight - keyboard >=
              270 + math.max(0.0, textScaler.scale(100) - 100);
          final fixedTitle = reserve || pinSoundName;
          Widget soundName() => KeyedSubtree(
            key: soundNameKey,
            child: TextField(key: const ValueKey('pad-editor-sound-name'),
              controller: controller,
              decoration: const InputDecoration(labelText: 'Sound name'), maxLength: 36),
          );
          Widget title() {
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: palette.panelDecoration(radius: 14),
              child: Row(children: [
                Container(width: 36, height: 36,
                  decoration: BoxDecoration(
                    gradient: palette.actionGradient,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.grid_view_rounded, size: 21, color: palette.onPrimary)),
                const SizedBox(width: 12),
                Expanded(child: Text('Pad ${(index % padsPerBank + 1).toString().padLeft(2, '0')}',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: palette.ink, fontWeight: FontWeight.w800, letterSpacing: .3))),
              ]),
            );
          }
          return Padding(
            padding: EdgeInsets.only(top: 8, bottom: 24 + keyboard),
            child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                // The banner retains its existing reserved space. The title
                // and name are fixed above the independently scrolling controls.
                if (fixedTitle)
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: title()),
                if (reserve)
                  _PadEditorBannerHeader(permission: _padBannerPermission,
                    cache: _padBannerCache, blocked: openingTrim || openingEffects),
                if (pinSoundName)
                  Padding(
                    padding: EdgeInsets.fromLTRB(24,
                      reserve ? textScaler.scale(14) : 16, 24, 0),
                    child: soundName(),
                  ),
                Flexible(key: const ValueKey('pad-editor-form'), child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
              if (!fixedTitle) ...[title(), const SizedBox(height: 16)],
              if (!pinSoundName) soundName(),
              if (supportsPadColour) ...[
                const SizedBox(height: 8),
                Text('Pad light colour', style: TextStyle(color: palette.ink)),
                const SizedBox(height: 12),
                Wrap(spacing: 12, runSpacing: 12, children: List.generate(colors.length, (i) =>
                  InkWell(
                    borderRadius: BorderRadius.circular(24),
                    onTap: () => update(() => selected = i),
                    child: Container(width: 40, height: 40,
                      decoration: BoxDecoration(color: colors[i], shape: BoxShape.circle),
                      child: selected == i ? const Icon(Icons.check, color: Color(0xff262126)) : null),
                  ),
                )),
              ],
              const SizedBox(height: 14),
              OrchidPanel(child: Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    const Expanded(child: Text('Pad volume')),
                    Text('${(volume * 100).round()}%'),
                  ]),
                  Slider(value: volume, min: 0, max: 1,
                    onChanged: (value) {
                      update(() => volume = value);
                      changeVolume(value);
                    }),
                  const Divider(height: 1),
                  SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Loop playback'),
                    value: loop, onChanged: (value) => update(() => loop = value)),
                ]))),

              if (pad.file != null)
                 OrchidPanel(child: ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                   leading: Icon(premiumTimeValid ? Icons.tune : Icons.lock_outline),
                   title: const Text('Pitch, Speed & EQ'),
                   subtitle: Text(premiumTimeValid
                     ? (canPreview() ? 'Live adjustments · hear changes now' : 'Premium audio settings')
                     : loadingPadReward ? 'Loading rewarded ad…'
                      : (padRewardFailure ?? 'Premium · Watch an ad or subscribe')),
                   trailing: const Icon(Icons.chevron_right),
                   onTap: () async {
                     if (openingEffects || openingTrim) return;
                     if (!premiumTimeValid) {
                       final editorRoute = ModalRoute.of(context);
                       bool editorOpen() => mounted && context.mounted &&
                           editorRoute?.isCurrent == true;
                       update(() { openingEffects = true; padRewardFailure = null; });
                       try {
                         // Check the current connection on tap rather than relying on
                         // the periodic monitor, which may still have its old value.
                         final offline = Platform.isAndroid && !await AdDelivery.validatedInternet();
                         if (!editorOpen()) return;
                         final offerReward = !offline && canOfferPadReward();
                         // Reuse the editor warmup; start now if consent became available.
                         if (offerReward) warmPadReward();
                         final watch = await showOrchidDialog<bool>(context: context,
                           builder: (dialogContext) => AlertDialog(
                             icon: Icon(offline ? Icons.wifi_off_rounded : Icons.lock_outline),
                             scrollable: true,
                             titleTextStyle: TextStyle(fontFamily: 'Roboto', fontStyle: FontStyle.normal,
                               color: OrchidPalette.of(dialogContext).ink, fontSize: 21, fontWeight: FontWeight.w600,
                               height: 1.25, letterSpacing: 0),
                             contentTextStyle: TextStyle(fontFamily: 'Roboto', fontStyle: FontStyle.normal,
                               color: OrchidPalette.of(dialogContext).ink, fontSize: 15, fontWeight: FontWeight.w400,
                               height: 1.45, letterSpacing: 0),
                             title: Text(offline ? 'No Internet Connection' : 'Unlock Premium Tools'),
                             content: Text(offline
                               ? 'Connect to the internet to watch an ad and unlock Pitch, Speed & EQ.'
                               : offerReward
                                 ? 'Watch an ad to unlock Pitch, Speed & EQ for $premiumHours hours.\n\nExtend in Settings: $premiumHours extra hours per ad session, up to ${PremiumReward.maxHours} hours.\n\nYou can also subscribe in Settings. Free tools do not require watching an ad.'
                                 : 'Open Settings to view available options for unlocking Pitch, Speed & EQ. You can continue using free features.'),
                             actions: [
                               if (offerReward) ...[
                                 TextButton(onPressed: () => Navigator.pop(dialogContext, false),
                                   child: const Text('Not Now', style: TextStyle(fontFamily: 'Roboto', fontStyle: FontStyle.normal, fontSize: 14, fontWeight: FontWeight.w600, letterSpacing: 0))),
                                 FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
                                   child: const Text('Watch Ad & Unlock', style: TextStyle(fontFamily: 'Roboto', fontStyle: FontStyle.normal, fontSize: 14, fontWeight: FontWeight.w600, letterSpacing: 0))),
                               ] else
                                 FilledButton(onPressed: () => Navigator.pop(dialogContext, false),
                                   child: const Text('OK', style: TextStyle(fontFamily: 'Roboto', fontStyle: FontStyle.normal, fontSize: 14, fontWeight: FontWeight.w600, letterSpacing: 0))),
                             ],
                           ));
                         if (watch != true || !editorOpen()) return;
                         update(() => loadingPadReward = true);
                         final unlocked = await unlockPremiumReward(stillAllowed: editorOpen,
                            onFailure: (reason) => padRewardFailure = reason,
                            preparedTime: preparedRewardTime);
                         if (!editorOpen()) return;
                         if (!premiumTimeValid) {
                           if (unlocked == false) padRewardFailure ??= 'Ad unavailable. Tap to retry.';
                           return;
                         }
                         // Continue directly to the same pad's effects editor.
                       } finally {
                         openingEffects = false;
                         loadingPadReward = false;
                         if (context.mounted) update(() {});
                       }
                     }
                     if (!context.mounted || !mounted || stopping || !premiumTimeValid ||
                         ModalRoute.of(context)?.isCurrent != true) return;
                     update(() => openingEffects = true);
                     final preview = _EffectPreviewSession(index, stopEpoch);
                     previewEpoch = stopEpoch;
                     final beforeDialog = effects;
                     try {
                       final player = players[index];
                       final ticket = playTickets[index];
                       if (player != null && ticket != null && player.playing &&
                           player.processingState != ProcessingState.idle) {
                         preview.player = player;
                         preview.ticket = ticket;
                         previewPlayer = player;
                         previewTicket = ticket;
                       }
                       await _beginEffectPreview(preview);
                       if (!context.mounted || !premiumTimeValid) return;
                       final value = await showOrchidDialog<PadEffects>(context: context,
                         builder: (effectsContext) {
                           bool effectsOpen() => mounted && effectsContext.mounted &&
                               ModalRoute.of(effectsContext)?.isCurrent == true;
                           bool canExtend() => rewardTimeValid && !subscription.adFree &&
                               premiumRewardCount < PremiumReward.maxAds;
                           Future<DateTime?> extendHere() async {
                             if (!effectsOpen() || !canExtend()) return null;
                             int? stoppedEpoch;
                             try {
                               return await extendPremium(stillAllowed: effectsOpen, direct: true,
                                 onAudioStopped: () => stoppedEpoch = stopEpoch);
                             } finally {
                               // stopAll invalidates the live preview. Re-arm only the
                               // still-open editor, without restarting any sound or
                               // touching the dialog's unsaved pitch/speed/EQ draft.
                               if (effectsOpen() && stoppedEpoch != null &&
                                   stopEpoch == stoppedEpoch && premiumTimeValid && !stopping) {
                                 preview.epoch = stopEpoch;
                                 preview.player = null;
                                 preview.ticket = null;
                                 previewEpoch = stopEpoch;
                                 previewPlayer = null;
                                 previewTicket = null;
                                 lastPreview = null;
                                 pendingEffects = null;
                                 _effectPreviewSession = preview;
                               }
                             }
                           }
                           return PadEffectsDialog(initial: beforeDialog, live: canPreview(),
                             onChanged: schedulePreview, canExtend: canExtend, onExtend: extendHere,
                             onRestart: (target) => restartPreview(preview, target));
                         });
                       // Closing can race an expensive preparation/seek. Revoke
                       // further play requests before waiting on the queue.
                       if (identical(_effectPreviewSession, preview)) _effectPreviewSession = null;
                       await playbackQueue.catchError((Object _) {});
                       if (_ownsEffectPreview(preview)) {
                         previewPlayer = preview.player;
                         previewTicket = preview.ticket;
                         previewTouched = true;
                       }
                       if (value != null && premiumTimeValid) {
                         await settlePreview(value);
                         if (context.mounted && premiumTimeValid) update(() => effects = value);
                         else await settlePreview(beforeDialog, restoring: true);
                       } else {
                         // The dialog's current draft never goes into Pad.effects
                         // unless both this dialog and the outer pad are saved.
                         await settlePreview(beforeDialog, restoring: true);
                       }
                     } finally {
                       await _finishEffectPreview(preview);
                       if (context.mounted) update(() => openingEffects = false);
                       else openingEffects = false;
                     }
                   })),
               if (pad.file != null)
                 OrchidPanel(child: ListTile(
                   contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                   leading: const Icon(Icons.content_cut),
                  title: const Text('Trim audio'),
                  subtitle: Text(trim.startMs == 0 && trim.endMs == null
                    ? 'Full audio · set start and end'
                    : '${trimTime(trim.startMs)} – ${trim.endMs == null ? "Original end" : trimTime(trim.endMs!)}'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    if (openingTrim || openingEffects) return;
                    update(() => openingTrim = true);
                    try {
                      final file = pad.file;
                      if (file == null || !await validateAudioFile(file)) {
                        message('Replace invalid audio before trimming.');
                        return;
                      }
                      if (!context.mounted) return;
                      // Preview is isolated from the board. Stop live sounds
                      // before opening so it cannot overlap with a performance.
                      await stopAll();
                      if (!context.mounted) return;
                      final result = await showOrchidDialog<TrimRange>(
                        context: context,
                        builder: (_) => AudioTrimEditor(
                          path: pathFor(file), initial: trim, volume: volume),
                      );
                      if (result != null && context.mounted) {
                        update(() => trim = result);
                      }
                    } catch (_) {
                      message('Unable to open audio trim.');
                    } finally {
                      if (context.mounted) update(() => openingTrim = false);
                      else openingTrim = false;
                    }
                  },
                )),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context, 'replace'), child: Text(pad.file == null ? 'Add audio' : 'Replace audio'))),
                const SizedBox(width: 12),
                Expanded(child: OrchidAction(onPressed: () => Navigator.pop(context, 'save'), label: 'Save')),
              ]),
              if (pad.file != null)
                Center(child: TextButton(style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                  onPressed: () => Navigator.pop(context, 'remove'), child: const Text('Remove audio'))),
                    ],
                  ),
                )),
              ],
            ),
          );
        }));
      }),
    );
    } catch (_) {
      if (mounted) message('Could not open pad settings.');
    }
    rewardEditorOpen = false;
    _warmOpenPadReward = null;
    final name = controller.text.trim();
    controller.dispose();
    pendingEffects = null;
    volumeEditorClosed = true;
    volumeDirty = false;
    // Cancelling the outer editor restores the saved gain; saving retains
    // the draft until it becomes the persisted pad.volume below.
    if (action != 'save') _padVolumeDraft = null;
    final lastVolumeWork = volumeWork;
    if (lastVolumeWork != null) await lastVolumeWork;
    if (!mounted) return;
    if (previewTouched || previewWork != null) {
      // The outer editor is transactional too: dismissing or replacing the
      // pad must not silently keep temporary effect changes.
      final keep = action == 'save' && premiumTimeValid;
      await settlePreview(keep ? effects : originalEffects, restoring: !keep);
      if (!mounted) return;
    }
    if (volumeTouched && action != 'save' && action != 'remove') {
      await enqueuePlayback(applyLiveVolume).catchError((Object _) {});
      if (!mounted) return;
    }
    // Show the editor immediately; wait for playback commands only before
    // applying changes to the underlying player.
    if (action == 'replace' || action == 'save' || action == 'remove') {
      await playbackQueue.catchError((Object _) {});
      if (!mounted) return;
    }
    if (action == 'replace') {
      setState(() => editing = false);
      await assign(index);
    } else if (action == 'save') {
      final trimChanged = pad.trimStartMs != trim.startMs || pad.trimEndMs != trim.endMs;
      final effectsChanged = premiumTimeValid && !pad.effects.sameAs(effects);
      setState(() {
        pad.name = name;
        if (supportsPadColour) pad.colorIndex = selected;
        pad.loop = loop;
        pad.volume = volume;
        _padVolumeDraft = null;
        pad.trimStartMs = trim.startMs;
        pad.trimEndMs = trim.endMs;
        if (premiumTimeValid) pad.effects = effects;
      });
      var settingsSaved = false;
      try {
        // Publish the atomic board snapshot before waiting on native audio
        // updates so confirmed edits survive an immediate app restart.
        await save();
        settingsSaved = true;
        if (trimChanged) {
          await enqueuePlayback(() => halt(index));
        }
        final player = players[index];
        if (player != null && !trimChanged) {
          await enqueuePlayback(() async {
            if (!identical(players[index], player) || stopping) return;
            final targetLoop = loop ? LoopMode.one : LoopMode.off;
            if (player.loopMode != targetLoop) await player.setLoopMode(targetLoop);
            if (effectsChanged && premiumTimeValid &&
                (previewFailed || lastPreview == null || !sameEffects(lastPreview!, effects) || !identical(player, previewPlayer)) && player.playing &&
                player.processingState != ProcessingState.completed &&
                player.processingState != ProcessingState.idle) {
              // Keep saved pad gain and system mute; the native DSP handles peaks.
              try {
                await _applyMediaGain(player,
                  volume * premiumAudio.scaleFor(player),
                  await _readMediaMuted());
                final applied = await premiumAudio.apply(player, effects, live: true);
                if (!applied.ok && mounted) {
                  message('Some effects are unavailable on this device. Saved settings will be used on the next play.');
                }
              } catch (_) {
                if (mounted) message('Live effects could not be fully applied. Try again on the next play.');
              }
            }
            if (!identical(players[index], player) || stopping) return;
            final muted = await _readMediaMuted();
            await _applyMediaGain(player, volume * premiumAudio.scaleFor(player), muted);
          });
        }
      } catch (_) {
        if (!settingsSaved) {
          _rollbackBoard();
          await enqueuePlayback(() => halt(index));
          message('Could not save pad settings. Previous settings kept.');
        } else {
          message('Settings saved. Audio changes will apply on the next play.');
        }
      }
      finally { if (mounted) { setState(() => editing = false); _scheduleWarm(soloPad); } }
    } else if (action == 'remove') {
      try {
        await enqueuePlayback(() => halt(index));
        loaded.remove(index);
        final old = pad.file;
        if (!mounted) return;
        setState(() { pad.file = null; pad.name = ''; pad.loop = false; pad.volume = 1.0; pad.trimStartMs = 0; pad.trimEndMs = null; pad.effects = const PadEffects(); });
        await save();
        await deleteAudio(old);
      } catch (_) {
        _rollbackBoard();
        message('Could not remove sound. Previous sound kept.');
      }
      finally { if (mounted) { setState(() => editing = false); _scheduleWarm(soloPad); } }
    } else {
      setState(() => editing = false);
      _scheduleWarm(soloPad);
    }
  }

  Future<void> selectBank(int id) async {
    if (!ready || editing || stopping || !banks.any((bank) => bank.id == id)) return;
    if (currentBankId == id) return;
    _clearPrepared();
    setState(() => currentBankId = id);
    _scheduleWarm();
    try { await save(selectionOnly: true); } catch (_) {
      final encoded = _committedBoard;
      if (mounted && currentBankId == id && encoded != null) {
        final selected = (await _readBoardSnapshot(encoded))['selected'];
        if (!mounted || currentBankId != id) return;
        if (banks.any((bank) => bank.id == selected)) {
          setState(() => currentBankId = selected as int);
        }
      }
      message('Could not save bank selection.');
    }
  }

  bool _isSearchPlaying(int index) {
    final player = players[index];
    return !stopping && (mix || soloPad == index) && active.contains(index) &&
        player != null && player.playing &&
        player.processingState != ProcessingState.completed &&
        player.processingState != ProcessingState.idle;
  }

  void _publishSearchPlayback() {
    final session = _searchPlayback;
    if (session == null || session.closed || !mounted) return;
    final next = active.where(_isSearchPlaying).toSet();
    final previous = session.playing.value;
    if (next.length != previous.length || !next.containsAll(previous)) {
      session.playing.value = next;
    }
  }

  Future<void> _toggleSearchSound(_BoardSearchPlayback session, int index) async {
    if (!mounted || !editing || !ready || stopping || session.closed ||
        !identical(_searchPlayback, session) || pads[index]?.file == null) return;
    try {
      if (_isSearchPlaying(index)) {
        final player = players[index]!;
        final ticket = playTickets[index];
        final epoch = stopEpoch;
        await enqueuePlayback(() async {
          if (!mounted || stopping || stopEpoch != epoch ||
              !identical(_searchPlayback, session) || !identical(players[index], player) ||
              playTickets[index] != ticket || !_isSearchPlaying(index)) return;
          // Store only the position, not an idle native decoder. This keeps
          // memory bounded when auditioning many search results.
          await player.pause().timeout(const Duration(seconds: 4));
          final position = player.position;
          if (!session.closed && identical(_searchPlayback, session) && stopEpoch == epoch &&
              player.processingState != ProcessingState.completed) {
            session.positions[index] = position;
          }
          await halt(index);
        });
      } else {
        final resume = session.positions.remove(index);
        await trigger(index, search: session, resumeAt: resume);
      }
    } catch (_) {
      if (mounted) message('Unable to control this sound. Please try again.');
    } finally {
      _publishSearchPlayback();
    }
  }

  Future<void> searchBoard() async {
    if (!ready || editing || stopping) return;
    final hits = <_BoardSearchHit>[];
    for (final bank in banks) {
      hits.add(_BoardSearchHit(bank.id, bank.name));
      for (var slot = 0; slot < padsPerBank; slot++) {
        final pad = pads[bank.padKey(slot)];
        if (pad == null || pad.file == null) continue;
        final name = pad.name.trim().isEmpty ? 'Audio' : pad.name;
        hits.add(_BoardSearchHit(bank.id, bank.name, slot: slot, song: name));
      }
    }
    _clearPrepared();
    final session = _BoardSearchPlayback();
    _searchPlayback = session;
    _publishSearchPlayback();
    setState(() => editing = true);
    _BoardSearchHit? result;
    try {
      result = await showOrchidDialog<_BoardSearchHit>(
        context: context,
        builder: (context) => _BoardSearchDialog(hits: hits, session: session,
          onToggle: (hit) => _toggleSearchSound(session, hit.bankId * padsPerBank + hit.slot!)),
      );
    } finally {
      if (identical(_searchPlayback, session)) _searchPlayback = null;
      if (mounted) { setState(() => editing = false); _scheduleWarm(soloPad); }
    }
    if (!mounted || result == null || stopping || !ready) return;
    final hit = result;
    final bankId = hit.bankId;
    if (!banks.any((b) => b.id == bankId)) return;
    await selectBank(bankId);
    if (!mounted || currentBankId != bankId || stopping || editing) return;
    final slot = hit.slot;
    if (slot != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || currentBankId != bankId || !_padScroll.hasClients ||
            _gridStride <= 0 || !_padScroll.position.hasContentDimensions) return;
        final offset = (slot ~/ _gridColumns) * _gridStride;
        _padScroll.jumpTo(offset.clamp(0.0, _padScroll.position.maxScrollExtent).toDouble());
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  Future<void> stepBank(int direction) async {
    if (!ready || editing || stopping || banks.length < 2) return;
    final next = (bankIndex + direction + banks.length) % banks.length;
    await selectBank(banks[next].id);
  }

  Future<String?> askBankName({String initial = ''}) async {
    final controller = TextEditingController(text: initial);
    final result = await showOrchidDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(initial.isEmpty ? 'New bank' : 'Rename bank'),
        content: TextField(
          controller: controller, autofocus: true, maxLength: 32,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Bank name'),
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> manageBanks() async {
    if (!ready || editing || stopping) return;
    _clearPrepared();
    setState(() => editing = true);
    try {
      final action = await showOrchidSheet<String>(
        context: context,
        useSafeArea: true, showDragHandle: true, isScrollControlled: true,
        builder: (_) => _PadBanksSheet(banks: banks, pads: pads, currentBankId: currentBankId),
      );
      if (!mounted || action == null) return;
      if (action.startsWith('select:')) {
        final id = int.parse(action.substring(7));
        if (banks.any((bank) => bank.id == id)) setState(() => currentBankId = id);
      } else if (action.startsWith('share:')) {
        final id = int.parse(action.substring(6));
        final bank = banks.firstWhere((bank) => bank.id == id);
        await shareBank(bank);
        return;
      } else if (action == 'add' || action == 'rename') {
        final name = await askBankName(initial: action == 'rename' ? currentBank.name : '');
        if (!mounted || name == null || name.isEmpty) return;
        if (banks.any((bank) => bank.name.toLowerCase() == name.toLowerCase()
            && (action == 'add' || bank.id != currentBankId))) {
          message('A bank with this name already exists.');
          return;
        }
        setState(() {
          if (action == 'add') {
            final bank = PadBank(nextBankId++, name);
            banks.add(bank);
            for (var slot = 0; slot < padsPerBank; slot++) {
              pads[bank.padKey(slot)] = Pad(padPalette[slot % padPalette.length]);
            }
            currentBankId = bank.id;
          } else {
            currentBank.name = name;
          }
        });
      } else if (action == 'delete' && banks.length > 1) {
        final bank = currentBank;
        final confirm = await showOrchidDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text('Delete ${bank.name}?'),
            content: const Text('All 50 pad assignments in this bank will be removed. Other banks will not change.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
            ],
          ),
        );
        if (!mounted || confirm != true) return;
        final files = <String>[];
        await enqueuePlayback(() async {
          for (var slot = 0; slot < padsPerBank; slot++) {
            final index = bank.padKey(slot);
            final file = pads[index]?.file;
            if (file != null) files.add(file);
            await halt(index);
            await playerSubscriptions.remove(index)?.cancel();
            await players.remove(index)?.dispose();
            loaded.remove(index);
            pending.remove(index);
            playTickets.remove(index);
            if (soloPad == index) soloPad = null;
            active.remove(index);
          }
          if (!mounted) return;
          setState(() {
            banks.remove(bank);
            for (var slot = 0; slot < padsPerBank; slot++) {
              pads.remove(bank.padKey(slot));
            }
            currentBankId = banks.first.id;
          });
        });
        await save();
        for (final file in files) { await deleteAudio(file); }
      }
      await save();
    } catch (_) {
      _rollbackBoard();
      message('Could not complete bank changes. Previous settings kept.');
    } finally {
      if (mounted) { setState(() => editing = false); _scheduleWarm(soloPad); }
    }
  }

  List<MeterTrack> metalMeterTracks() {
    if (stopping || !ready) return const [];
    final tracks = <MeterTrack>[];
    for (final index in active.toList().reversed) {
      final player = players[index];
      final pad = pads[index];
      final file = loaded[index];
      if (player == null || pad == null || file == null ||
          !player.playing || player.processingState != ProcessingState.ready ||
          (!mix && soloPad != index)) continue;
      tracks.add((path: pathFor(file),
        bankId: index ~/ padsPerBank,
        positionMs: player.position.inMilliseconds + pad.trimStartMs,
        // Meter the intended pad gain before the phone's media-mute guard.
        volume: (_padGain(index, pad) * premiumAudio.scaleFor(player)).clamp(0.0, 1.0).toDouble()));
    }
    return tracks;
  }

  List<MeterTrack> studioMeterTracks() => metalMeterTracks()
      .where((track) => track.bankId == currentBankId).toList(growable: false);

  Widget bankKey(IconData icon, String label, VoidCallback? onTap, {required bool running, bool metal = false, bool flight = false, bool retainEnabledAppearance = false}) {
    return _PhysicalBankKey(icon: icon, label: label, onTap: onTap, running: running, metal: metal, flight: flight, retainEnabledAppearance: retainEnabledAppearance);
  }

  Widget bankPanel({bool metal = false, bool flight = false, bool studio = false, bool percussion = false}) {
    final enabled = ready && !editing && !stopping;
    // STOP temporarily blocks navigation, but must not dim the arrow caps.
    final retainArrowAppearance = stopping && ready && !editing && banks.length > 1;
    // Use real playback state, not pending taps or the MIX toggle. Bank IDs
    // are persistent and do not necessarily follow the displayed bank order.
    final playingBanks = <int>{};
    var currentSong = 'Ready';
    var currentBankPlayingCount = 0;
    if (!stopping) {
      for (final index in active) {
        final player = players[index];
        if ((mix || soloPad == index) &&
            player?.playing == true &&
            player?.processingState == ProcessingState.ready) {
          playingBanks.add(index ~/ padsPerBank);
          if (percussion && index ~/ padsPerBank == currentBankId) {
            currentBankPlayingCount++;
            final name = pads[index]?.name ?? '';
            currentSong = 'P${(index % padsPerBank + 1).toString().padLeft(2, '0')}  ${name.isEmpty ? 'Audio' : name}';
          }
        }
      }
    }
    if (currentBankPlayingCount > 1) {
      currentSong = '$currentBankPlayingCount SOUNDS ACTIVE';
    }
    final position = bankIndex;
    final playingHere = playingBanks.contains(currentBankId);
    final playingBefore = banks.take(position).any((bank) => playingBanks.contains(bank.id));
    final playingAfter = banks.skip(position + 1).any((bank) => playingBanks.contains(bank.id));
    if (percussion) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        // Reuse the existing fast PCM envelope; no extra decoder or fake meter.
        MetalLevelMeter(running: !stopping && playingHere, tracks: studioMeterTracks,
          flight: true, signalOnly: true, bankId: currentBankId, onBankSignal: updateFlightBankSignal),
        PercussionDeckControls(bankName: currentBank.name, bankPosition: position + 1,
          bankCount: banks.length, bankId: currentBankId, signal: _flightBankSignal,
          currentSong: currentSong, playingHere: playingHere, playingBefore: playingBefore,
          playingAfter: playingAfter, playingAny: playingBanks.isNotEmpty,
          keepFaceEnabled: stopping && ready && !editing,
          onBank: enabled ? manageBanks : null,
          onPrevious: enabled && banks.length > 1 ? () => stepBank(-1) : null,
          onNext: enabled && banks.length > 1 ? () => stepBank(1) : null,
          onFind: enabled ? searchBoard : null,
          onStop: ready && !stopping ? stopAll : null,
          onSettings: enabled ? openSetup : null),
      ]);
    }
    if (studio) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        // Use the fast PCM meter engine without a duplicate master display.
        MetalLevelMeter(running: !stopping && playingHere, tracks: studioMeterTracks,
          flight: true, signalOnly: true, bankTrace: true, bankId: currentBankId, onBankSignal: updateFlightBankSignal),
        StudioDeckHeader(onPremium: enabled ? openPremiumHub : null,
          bankName: currentBank.name, bankPosition: position + 1,
          bankCount: banks.length, bankId: currentBankId, signal: _flightBankSignal,
          playingHere: playingHere, playingBefore: playingBefore, playingAfter: playingAfter,
          playingAny: playingBanks.isNotEmpty,
          keepFaceEnabled: stopping && ready && !editing,
          onBank: enabled ? manageBanks : null,
          onPrevious: enabled && banks.length > 1 ? () => stepBank(-1) : null,
          onNext: enabled && banks.length > 1 ? () => stepBank(1) : null,
          onFind: enabled ? searchBoard : null,
          onStop: ready && !stopping ? stopAll : null,
          onSettings: enabled ? openSetup : null),
      ]);
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(metal ? 12 : 5, 0, metal ? 12 : 5, 8),
      child: Row(children: [
        bankKey(flight ? Icons.arrow_left : Icons.chevron_left,
          playingBefore ? 'Previous bank. Audio playing in earlier banks' : 'Previous bank',
          enabled && banks.length > 1 ? () => stepBank(-1) : null,
          running: playingBefore, metal: metal, flight: flight, retainEnabledAppearance: retainArrowAppearance),
        const SizedBox(width: 6),
        Expanded(child: _PhysicalBankKey(
          label: 'Bank ${bankIndex + 1} of ${banks.length}, ${currentBank.name}. '
              '${playingHere ? "Audio playing. " : ""}Manage banks',
          running: playingHere,
          metal: metal, flight: flight,
          onTap: enabled ? manageBanks : null,
          onLongPress: enabled ? manageBanks : null,
          wide: true,
          bankSignal: flight ? flightBankSignal : null,
          content: flight ? Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('BANK ${(bankIndex + 1).toString().padLeft(2, '0')}/${banks.length.toString().padLeft(2, '0')} · 50 PADS',
              maxLines: 1, overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling,
              textAlign: TextAlign.center,
              style: TextStyle(fontFamily: 'monospace', fontSize: 8, height: 1.1,
                fontWeight: FontWeight.w400, letterSpacing: .4,
                color: playingHere ? const Color(0xffb4c8d8) : const Color(0xffa5a1a6))),
            const SizedBox(height: 5),
            Text(currentBank.name.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center, textScaler: TextScaler.noScaling,
              style: const TextStyle(fontFamily: 'Roboto', fontSize: 15, height: 1.1, fontWeight: FontWeight.w800, fontStyle: FontStyle.italic, letterSpacing: .9, color: Colors.white)),
          ]) : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text('BANK ${(bankIndex + 1).toString().padLeft(2, '0')} / ${banks.length.toString().padLeft(2, '0')}  ·  50 PADS',
              maxLines: 1, overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling,
              style: const TextStyle(fontSize: 9, height: 1.1,
                fontWeight: FontWeight.w600, letterSpacing: .7)),
            const SizedBox(height: 2),
            Text(currentBank.name.toUpperCase(), maxLines: 1,
              overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.1,
                fontWeight: FontWeight.w700)),
          ]),
        )),
        const SizedBox(width: 6),
        bankKey(flight ? Icons.arrow_right : Icons.chevron_right,
          playingAfter ? 'Next bank. Audio playing in later banks' : 'Next bank',
          enabled && banks.length > 1 ? () => stepBank(1) : null,
          running: playingAfter, metal: metal, flight: flight, retainEnabledAppearance: retainArrowAppearance),
      ]),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clearPrepared();
    _padScroll.dispose();
    _flightBankSignal.dispose();
    _mediaMuteTimer?.cancel();
    _mediaGuarded.clear();
    premiumTimer?.cancel();
    _networkMonitor?.cancel();
    _updateTimer?.cancel();
    if (Platform.isAndroid) _playUpdateChannel.setMethodCallHandler(null);
    _warmOpenPadReward = null;
    _adAvailability.dispose();
    subscription.removeListener(_subscriptionChanged);
    _padBannerCache.dispose();
    _padBannerPermission.dispose();
    subscription.dispose();
    PremiumReward.clear();
    unawaited(premiumAudio.releaseAll());
    unawaited(_remoteAdsSubscription?.cancel() ?? Future<void>.value());
    for (final sub in playerSubscriptions.values) { unawaited(sub.cancel()); }
    for (final player in players.values) { unawaited(player.dispose()); }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final skin = premiumSession ? premiumSkin : 0;
    final dark = skin == 0 ? freeCharcoal : PremiumAppearance.usesDarkBoard(skin);
    final metal = skin == PremiumAppearance.metalSkin;
    final flight = skin == PremiumAppearance.flightSkin;
    final studio = skin == PremiumAppearance.studioSkin;
    final percussion = skin == PremiumAppearance.percussionSkin;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? _percussionSystemBars : _systemBars,
      child: Theme(data: skin == 0 && freeCharcoal ? _originalCharcoalBoardTheme
          : dark ? _percussionChassisTheme : Theme.of(context),
        child: Scaffold(
      // Keep the physical Flight Case chassis at its full viewport size.
      // Search and other modal editors handle their own keyboard insets.
      resizeToAvoidBottomInset: !flight && !studio && !percussion,
      body: SafeArea(
        top: true,
        bottom: true,
        maintainBottomViewPadding: true,
        minimum: const EdgeInsets.all(6),
        child: LayoutBuilder(builder: (context, viewport) {
          // Keep the existing board proportions on normal phones. In very
          // short split-screen windows allow vertical scrolling of the frame.
          final minBoardHeight = percussion ? (viewport.maxWidth < 250 ? 520.0 : 440.0) : studio ? 410.0 : flight ? 360.0 : 300.0;
          final shortWindow = viewport.maxHeight < minBoardHeight;
          final boardWidth = viewport.maxWidth.clamp(0.0, 620.0).toDouble();
          // The performance surface has no banner or reserved ad footer.
          final boardHeight = shortWindow ? minBoardHeight : viewport.maxHeight;
          final board = SizedBox(
            height: boardHeight,
            width: boardWidth,
            child: Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Container(
          padding: flight ? EdgeInsets.zero : percussion ? const EdgeInsets.fromLTRB(9, 7, 9, 5) : studio ? const EdgeInsets.fromLTRB(8, 4, 8, 8) : const EdgeInsets.fromLTRB(7, 4, 7, 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(flight || percussion ? 20 : studio ? 17 : metal ? 17 : 24),
            gradient: LinearGradient(
              begin: Alignment.topLeft, end: Alignment.bottomRight,
              stops: metal ? const [0.0, .15, .48, .85, 1.0] : null,
              colors: skin != 0 ? PremiumAppearance.chassis(skin, dark) : dark
                  ? const [Color(0xff34323c), Color(0xff1c1b22), Color(0xff25232c)]
                  : const [Color(0xfff7f8fc), Color(0xffdce1ec), Color(0xfff0f2f8)]),
            border: Border.all(color: percussion ? const Color(0xff0b0e0e) : flight ? const Color(0xffaa1922) : studio ? const Color(0xff1c3460) : metal ? const Color(0xffb6babe) : dark ? const Color(0xff494653) : Colors.white, width: flight ? 0 : studio ? 1 : 1.8),
            boxShadow: percussion ? const [
               BoxShadow(color: Color(0xff101313), offset: Offset(0, 4), blurRadius: 10),
             ] : studio ? const [
              BoxShadow(color: Color(0x661c3460), offset: Offset(0, 4), blurRadius: 9),
            ] : dark ? const [
              BoxShadow(color: Color(0xff09090c), offset: Offset(0, 4), blurRadius: 12),
              BoxShadow(color: Color(0xff41404a), offset: Offset(0, -2), blurRadius: 5),
            ] : const [
              BoxShadow(color: Color(0xffaeb7c9), offset: Offset(0, 4), blurRadius: 12),
              BoxShadow(color: Colors.white, offset: Offset(0, -2), blurRadius: 5),
            ],
          ),
          child: CustomPaint(
            painter: flight ? const FlightChassisPainter() : metal ? const MetalChassisPainter() : null,
            child: Padding(padding: flight ? const EdgeInsets.fromLTRB(12, 15, 12, 15) : EdgeInsets.zero, child: Column(children: [
            if (percussion) PercussionDeckLogo(onPremium: ready && !editing && !stopping ? openPremiumHub : null)
            else if (studio) bankPanel(studio: true) else ...[
            if (flight) Padding(padding: const EdgeInsets.fromLTRB(20, 6, 12, 12), child: Row(children: [
              FlightMeterMount(child: MetalLevelMeter(running: !stopping && active.isNotEmpty, tracks: metalMeterTracks,
                flight: true, bankId: currentBankId, onBankSignal: updateFlightBankSignal)),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text.rich(TextSpan(text: 'SOUNDBOARD', style: TextStyle(color: Color(0xffeeeeee), fontSize: 17, fontWeight: FontWeight.w800, letterSpacing: .4), children: [TextSpan(text: ' X', style: TextStyle(color: Color(0xffff5145)))]), maxLines: 1, textScaler: TextScaler.noScaling))),
                  const SizedBox(width: 5),
                  PremiumCrownKey(skin: 1, height: 23, onTap: ready && !editing && !stopping ? openPremiumHub : null),
                ]),
                const SizedBox(height: 14),
                Row(children: [
                  Expanded(flex: 4, child: _UtilityKey(text: 'FIND', label: 'Search banks and sounds', icon: Icons.search, flight: true, keepFaceEnabled: ready && !editing && stopping, onTap: ready && !editing && !stopping ? searchBoard : null)),
                  const SizedBox(width: 5),
                  Expanded(flex: 5, child: _UtilityKey(text: 'STOP', label: 'Stop all sounds', flight: true, running: !stopping && active.any((index) => players[index]?.playing == true && players[index]?.processingState == ProcessingState.ready), onTap: ready && !stopping ? stopAll : null)),
                  const SizedBox(width: 5),
                  Expanded(flex: 4, child: _UtilityKey(text: 'SET', label: 'Setup', icon: Icons.settings, flight: true, keepFaceEnabled: ready && !editing && stopping, onTap: ready && !editing && !stopping ? openSetup : null)),
                ]),
              ])),
            ])) else Padding(
              padding: const EdgeInsets.fromLTRB(9, 7, 5, 9),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (metal)
                  Padding(
                    padding: const EdgeInsets.only(left: 3, right: 9, bottom: 5),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const SizedBox(width: 20, height: 14, child: CustomPaint(painter: _HeaderMark(metal: true))),
                      const SizedBox(width: 5),
                      const Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text.rich(
                        TextSpan(text: 'SOUNDBOARD',
                          style: TextStyle(fontFamily: 'Roboto', color: Color(0xfff2f4f5),
                            fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: .7, height: 1.1),
                          children: [TextSpan(text: ' X', style: TextStyle(
                            color: Color(0xffff594a), fontSize: 15, fontWeight: FontWeight.w900))]),
                        maxLines: 1, overflow: TextOverflow.ellipsis, textScaler: TextScaler.noScaling,
                      ))),
                      const SizedBox(width: 4),
                      PremiumCrownKey(skin: 2, height: 20, onTap: ready && !editing && !stopping ? openPremiumHub : null),
                    ]),
                  ),
                LayoutBuilder(builder: (context, headerBounds) {
                  final keyWidth = metal ? 54.0 : (headerBounds.maxWidth * .145).clamp(28.0, 54.0).toDouble();
                  return Row(children: [
                  if (metal)
                    Expanded(child: MetalLevelMeter(
                      running: !stopping && active.isNotEmpty,
                      tracks: metalMeterTracks,
                    ))
                  else ...[
                SizedBox(width: 20, height: 14, child: CustomPaint(painter: _HeaderMark(metal: metal))),
                const SizedBox(width: 6),
                Expanded(child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text.rich(
                  TextSpan(
                    text: 'SOUNDBOARD',
                    style: TextStyle(fontFamily: 'Roboto', color: (metal || dark) ? const Color(0xffe2deea) : const Color(0xff414654),
                      fontSize: 14, fontWeight: FontWeight.w600,
                      fontStyle: FontStyle.normal, letterSpacing: 1.15, height: 1.0),
                    children: [
                      TextSpan(text: ' X', style: TextStyle(
                        color: (metal || dark) ? const Color(0xffc6afff) : const Color(0xff716397), fontWeight: FontWeight.w800,
                        fontSize: 15, letterSpacing: .65)),
                    ],
                  ),
                  maxLines: 1, softWrap: false, textScaler: TextScaler.noScaling,
                ))),
                  const SizedBox(width: 3),
                  PremiumCrownKey(skin: 0, dark: dark, height: 31,
                    onTap: ready && !editing && !stopping ? openPremiumHub : null),
                ])),
                  ],
                const SizedBox(width: 4),
                SizedBox(width: keyWidth, child: _UtilityKey(
                  text: 'FIND',
                  metal: metal,
                  label: 'Search banks and sounds',
                  icon: Icons.search,
                  keepFaceEnabled: ready && !editing && stopping,
                  onTap: ready && !editing && !stopping ? searchBoard : null,
                )),
                const SizedBox(width: 4),
                SizedBox(width: keyWidth, child: _UtilityKey(
                  text: 'STOP',
                  metal: metal,
                  label: 'Stop all sounds',
                  running: !stopping && active.any((index) {
                    final player = players[index];
                    return player?.playing == true &&
                        player?.processingState == ProcessingState.ready;
                  }),
                  onTap: ready && !stopping ? stopAll : null,
                )),
                const SizedBox(width: 4),
                SizedBox(width: keyWidth, child: _UtilityKey(
                  text: 'SET',
                  metal: metal,
                  label: 'Setup',
                  icon: Icons.settings,
                  keepFaceEnabled: ready && !editing && stopping,
                  onTap: ready && !editing && !stopping ? openSetup : null,
                )),
                ]);
                }),
              ]),
            ),
            bankPanel(metal: metal, flight: flight),
            ],
            Expanded(child: LayoutBuilder(builder: (context, size) {
              final gap = percussion ? 3.0 : studio ? 9.0 : flight ? 7.0 : 4.0;
              final inset = percussion || studio ? 3.0 : flight ? 15.0 : 5.0;
              final border = percussion ? 1.0 : flight || studio ? 0.0 : 1.4;
              final frameSpace = 2 * (inset + border);
              // Larger square pads without reducing the stored 50-pad bank.
              final columns = size.maxWidth >= 500 ? 4 :
                  (size.maxWidth >= 210 ? 3 : 2);
              final side = ((size.maxWidth - frameSpace - (columns - 1) * gap) / columns)
                  .clamp(1.0, double.infinity).toDouble();
              final gridWidth = columns * side + (columns - 1) * gap;
              final gridHeight = math.max(0.0, size.maxHeight - frameSpace);
              _gridColumns = columns;
              final padRatio = percussion ? 1.06 : studio ? .86 : flight ? 1.08 : 1.0;
              _gridStride = side / padRatio + gap;
              // Keep every inter-pad gap identical, regardless of screen ratio.
              return Align(
                alignment: Alignment.topCenter,
                child: CustomPaint(
                  painter: flight ? const FlightWellPainter() : null,
                  foregroundPainter: flight ? const FlightWellPainter(foreground: true) : null,
                  child: Container(
                  width: gridWidth + frameSpace,
                  height: gridHeight + frameSpace,
                  padding: EdgeInsets.all(inset),
                  decoration: percussion ? BoxDecoration(
                    color: ready ? const Color(0xffa9382c) : const Color(0xff151819),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: const Color(0xff141719), width: border),
                  ) : flight || studio ? null : BoxDecoration(
                    borderRadius: BorderRadius.circular(metal ? 8 : 19),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft, end: Alignment.bottomRight,
                      colors: metal ? const [Color(0xff171a1d), Color(0xff1b1e21), Color(0xff24272a)] : dark
                          ? const [Color(0xff14131a), Color(0xff22212a), Color(0xff14131a)]
                          : const [Color(0xffd1d7e4), Color(0xffe9edf5), Color(0xffcdd4e2)]),
                    border: Border.all(color: metal ? const Color(0xff979da1) : dark ? const Color(0xff45424e) : Colors.white.withValues(alpha: .92), width: border),
                  ),
                  child: !ready ? Center(child: _storageError
                    ? SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text('Saved board could not be opened.', textAlign: TextAlign.center,
                          style: studio ? const TextStyle(color: Color(0xffedf1e9)) : null),
                        Text('Your files have not been reset.', textAlign: TextAlign.center,
                          style: studio ? const TextStyle(color: Color(0xffedf1e9)) : null),
                        TextButton(onPressed: () {
                          setState(() => _storageError = false);
                          unawaited(initialize());
                        }, child: const Text('Retry')),
                      ]))
                    : CircularProgressIndicator(color: studio ? const Color(0xffbdcce4) : null)) :
                    ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context).copyWith(
                        scrollbars: false, overscroll: false,
                      ),
                      child: GridView.builder(
                      key: PageStorageKey<int>(currentBankId),
                      controller: _padScroll,
                      primary: false,
                      padding: EdgeInsets.zero,
                      physics: const ClampingScrollPhysics(),
                      // Fill the final visual row without creating additional audio pads.
                      itemCount: percussion ? ((padsPerBank + columns - 1) ~/ columns) * columns : padsPerBank,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns, crossAxisSpacing: gap,
                        mainAxisSpacing: gap, childAspectRatio: padRatio,
                      ),
                      itemBuilder: (context, i) {
                        if (i >= padsPerBank) return const ColoredBox(color: Color(0xff151819));
                        final index = currentBank.padKey(i);
                        return FrostPad(
                          key: ValueKey(index),
                          number: i + 1, pad: pads[index]!, skin: skin,
                          lit: !stopping && (mix || soloPad == index) &&
                              (active.contains(index) || pending.containsKey(index)),
                          playing: !stopping && (mix || soloPad == index) &&
                              active.contains(index) && players[index]?.playing == true &&
                              players[index]?.processingState == ProcessingState.ready,
                          onTap: () => trigger(index), onHold: () => edit(index),
                        );
                      },
                    ),
                    ),
                ),
                ),
              );
            })),
            if (percussion) ...[
              const PercussionDeckLip(),
              bankPanel(percussion: true),
            ],
            if (premiumSession || subscription.active)
              PremiumAccessStatus(expires: DateTime.fromMillisecondsSinceEpoch(premiumUntil),
                metal: metal || flight || studio || percussion,
                subscribed: subscription.active || subscription.review.active,
                complimentary: !subscription.active && subscription.review.active),
          ])),
          ),
        ),
        ),
          );
          return shortWindow
              ? SingleChildScrollView(child: Center(child: board))
              : Center(child: board);
        }),
      ),
    )));
  }
}

class _PadBanksSheet extends StatelessWidget {
  const _PadBanksSheet({required this.banks, required this.pads, required this.currentBankId});
  final List<PadBank> banks;
  final Map<int, Pad> pads;
  final int currentBankId;

  Widget _bankCard(BuildContext context, PadBank bank) {
    final p = OrchidPalette.of(context);
    final selected = bank.id == currentBankId;
    final count = List.generate(padsPerBank, (slot) => pads[bank.padKey(slot)])
        .where((pad) => pad?.file != null).length;
    final border = selected ? p.primary : p.line.withAlpha(175);
    final radius = BorderRadius.circular(15);
    return Padding(padding: const EdgeInsets.only(bottom: 9), child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: selected ? const [Color(0xff40322b), Color(0xff292526)] : [p.panelAlt, p.surface]),
        border: OrchidCopperBorder(side: BorderSide(color: border, width: selected ? 1.5 : 1.2)),
        borderRadius: radius,
        boxShadow: selected ? [BoxShadow(color: p.shadow, blurRadius: 8, offset: const Offset(0, 3))] : null,
      ),
      child: Material(color: Colors.transparent, borderRadius: radius, clipBehavior: Clip.antiAlias,
        child: Row(children: [
          Expanded(child: Semantics(selected: selected, button: true,
            child: InkWell(onTap: () => Navigator.pop(context, 'select:${bank.id}'),
              child: Padding(padding: const EdgeInsets.fromLTRB(11, 12, 8, 12),
                child: Row(children: [
                  Container(width: 42, height: 42, decoration: BoxDecoration(
                    gradient: selected ? p.actionGradient : null,
                    color: selected ? null : p.panelAlt,
                    borderRadius: BorderRadius.circular(11),
                    border: selected ? null : OrchidCopperBorder(side: BorderSide(color: p.line.withAlpha(185)))),
                    child: Icon(selected ? Icons.check_rounded : Icons.folder_outlined,
                      color: selected ? p.onPrimary : p.primary, size: 24)),
                  const SizedBox(width: 11),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(bank.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.ink, fontSize: 16, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 4),
                    Text('$count / $padsPerBank sounds${selected ? ' · Selected' : ''}',
                      style: TextStyle(color: selected ? p.primary : p.muted, fontSize: 12,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
                    const SizedBox(height: 7),
                    ClipRRect(borderRadius: BorderRadius.circular(5),
                      child: LinearProgressIndicator(value: count / padsPerBank,
                        minHeight: 4, color: p.primary, backgroundColor: p.line.withAlpha(55))),
                  ])),
                ]),
              ),
            ),
          )),
          Padding(padding: const EdgeInsets.only(right: 5), child: IconButton(
            tooltip: 'Share bank',
            style: IconButton.styleFrom(
              foregroundColor: p.primary, disabledForegroundColor: p.line.withAlpha(140),
              backgroundColor: count > 0 ? p.panelAlt : Colors.transparent),
            icon: const Icon(Icons.share_outlined, size: 22),
            onPressed: count == 0 ? null : () => Navigator.pop(context, 'share:${bank.id}'),
          )),
        ]),
      ),
    ));
  }

  Widget _actions(BuildContext context) {
    final p = OrchidPalette.of(context);
    const danger = Color(0xffffa39b);
    Widget primaryAction(String label, IconData icon, String action) =>
      DecoratedBox(decoration: BoxDecoration(gradient: p.actionGradient,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [BoxShadow(color: p.shadow, blurRadius: 8, offset: const Offset(0, 3))]),
        child: FilledButton.icon(
          onPressed: () => Navigator.pop(context, action),
          style: FilledButton.styleFrom(backgroundColor: Colors.transparent,
            foregroundColor: p.onPrimary, elevation: 0, shadowColor: Colors.transparent,
            minimumSize: const Size(0, 50),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
          icon: Icon(icon, size: 22),
          label: Text(label, textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w800))));
    final canDelete = banks.length > 1;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      primaryAction('Create New Bank', Icons.add_rounded, 'add'),
      const SizedBox(height: 9),
      primaryAction('Rename current bank', Icons.edit_outlined, 'rename'),
      const SizedBox(height: 9),
      OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          foregroundColor: danger, backgroundColor: p.panel,
          disabledForegroundColor: p.line,
          side: BorderSide(color: canDelete ? danger.withAlpha(155) : p.line.withAlpha(120)),
          minimumSize: const Size(0, 46),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        onPressed: canDelete ? () => Navigator.pop(context, 'delete') : null,
        icon: const Icon(Icons.delete_outline, size: 18),
        label: const Text('Delete current bank')),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final p = OrchidPalette.of(context);
    return SafeArea(child: ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .8),
      child: Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
        child: LayoutBuilder(builder: (context, bounds) {
          final header = Padding(padding: const EdgeInsets.only(bottom: 14), child: Row(children: [
            Container(width: 40, height: 40, decoration: BoxDecoration(
              gradient: p.actionGradient, borderRadius: BorderRadius.circular(11)),
              child: Icon(Icons.folder_copy_outlined, color: p.onPrimary, size: 22)),
            const SizedBox(width: 11),
            Expanded(child: Text('Pad Banks', style: TextStyle(color: p.ink,
              fontSize: 22, fontWeight: FontWeight.w800))),
            IconButton(tooltip: 'Close', icon: Icon(Icons.close, color: p.muted),
              onPressed: () => Navigator.pop(context)),
          ]));
          final actions = _actions(context);
          // Keep both the list and controls accessible in small viewports
          // or large accessibility text sizes, without compressing labels.
          if (bounds.maxHeight < MediaQuery.textScalerOf(context).scale(350)) {
            return ListView.builder(shrinkWrap: true, padding: EdgeInsets.zero,
              itemCount: banks.length + 2, itemBuilder: (context, index) =>
                index == 0 ? header : index == banks.length + 1
                  ? Padding(padding: const EdgeInsets.only(top: 10), child: actions)
                  : _bankCard(context, banks[index - 1]));
          }
          return Column(mainAxisSize: MainAxisSize.min, children: [
            header,
            Flexible(child: ListView.builder(shrinkWrap: true, primary: false,
              padding: EdgeInsets.zero, itemCount: banks.length,
              itemBuilder: (context, index) => _bankCard(context, banks[index]))),
            const SizedBox(height: 10),
            actions,
          ]);
        }),
      ),
    ));
  }
}

class _BoardSearchPlayback {
  final playing = ValueNotifier<Set<int>>(<int>{});
  final positions = <int, Duration>{};
  bool closed = false;
  void dispose() {
    closed = true;
    positions.clear();
    playing.dispose();
  }
}

class _BoardSearchHit {
  _BoardSearchHit(this.bankId, this.bankName, {this.slot, this.song})
      : searchText = (song == null ? bankName : '$bankName $song').toLowerCase();
  final int bankId;
  final String bankName;
  final int? slot;
  final String? song;
  final String searchText;

  bool matches(List<String> terms) => terms.every(searchText.contains);
}

class _BoardSearchDialog extends StatefulWidget {
  const _BoardSearchDialog({required this.hits, required this.session, required this.onToggle});
  final List<_BoardSearchHit> hits;
  final _BoardSearchPlayback session;
  final Future<void> Function(_BoardSearchHit) onToggle;
  @override
  State<_BoardSearchDialog> createState() => _BoardSearchDialogState();
}

class _BoardSearchDialogState extends State<_BoardSearchDialog> {
  Timer? _searchTimer;
  // Start with every bank and every assigned pad. The same empty-query
  // behavior applies when the user clears the search field.
  late List<_BoardSearchHit> results = _resultsFor(const <String>[]);
  final _wordBreak = RegExp(r'\s+');
  final _busy = <int>{};

  Future<void> _toggle(_BoardSearchHit hit) async {
    final index = hit.bankId * padsPerBank + hit.slot!;
    if (!mounted || _busy.contains(index)) return;
    setState(() => _busy.add(index));
    try {
      await widget.onToggle(hit);
    } finally {
      if (mounted) setState(() => _busy.remove(index));
    }
  }

  List<_BoardSearchHit> _resultsFor(List<String> terms) {
    final bankHits = <_BoardSearchHit>[];
    final songHits = <_BoardSearchHit>[];
    for (final hit in widget.hits) {
      if (!hit.matches(terms)) continue;
      (hit.slot == null ? bankHits : songHits).add(hit);
    }
    return [...bankHits, ...songHits];
  }

  void _search(String query) {
    _searchTimer?.cancel();
    _searchTimer = Timer(const Duration(milliseconds: 100), () {
      if (!mounted) return;
      final terms = query.trim().toLowerCase().split(_wordBreak)
          .where((s) => s.isNotEmpty).toList();
      setState(() => results = _resultsFor(terms));
    });
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    widget.session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      clipBehavior: Clip.antiAlias,
      child: OrchidSurface(child: SizedBox(width: 460, height: 480,
        child: ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: results.isEmpty ? 2 : results.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return Column(children: [
                Row(children: [
                  const Expanded(child: Text('Search Banks & Sounds',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
                  IconButton(tooltip: 'Close search', onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close)),
                ]),
                TextField(
                  key: const ValueKey('board-search-input'),
                  // Browse assigned sounds immediately; open the keyboard
                  // only when the user actually taps the search field.
                  autofocus: false,
                  textInputAction: TextInputAction.search,
                  onChanged: _search,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Bank or song name',
                    border: OrchidCopperInput(),
                  ),
                ),
                const SizedBox(height: 6),
              ]);
            }
            if (results.isEmpty) return const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No matching banks or sounds.', textAlign: TextAlign.center));
            final hit = results[i - 1];
            final isBank = hit.slot == null;
            return ListTile(
              leading: Icon(isBank ? Icons.folder_outlined : Icons.music_note_outlined),
              title: Text(hit.song ?? hit.bankName, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(isBank ? 'Bank' : '${hit.bankName} · Pad ${hit.slot! + 1}',
                maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: isBank ? const Icon(Icons.chevron_right) : ValueListenableBuilder<Set<int>>(
                valueListenable: widget.session.playing,
                builder: (context, playing, _) {
                  final index = hit.bankId * padsPerBank + hit.slot!;
                  final isPlaying = playing.contains(index);
                  final busy = _busy.contains(index);
                  return IconButton(
                    tooltip: isPlaying ? 'Pause sound' : 'Play sound',
                    icon: busy ? const SizedBox(width: 19, height: 19,
                      child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(isPlaying ? Icons.pause_circle_outline : Icons.play_circle_outline),
                    onPressed: busy ? null : () => _toggle(hit),
                  );
                },
              ),
              onTap: () => Navigator.pop(context, hit),
            );
          },
        ),
      )),
    );
  }
}

// Only the pad editor has a banner. Keep the ad slot outside the scrolling
// controls and keep the space unchanged during load/failure or nested dialogs.
class _PadEditorBannerHeader extends StatelessWidget {
  const _PadEditorBannerHeader({required this.permission, required this.cache,
    required this.blocked});
  final ValueListenable<bool> permission;
  final _PadBannerCache cache;
  final bool blocked;
  static const double minWidth = 344; // 320 dp ad plus side clearance.
  static const double minHeight = 520; // Leave enough room for the editor.
  static const double gapAbove = 24;
  static const double gapBelow = 48;
  static const double adHeight = 50;

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    return SizedBox(height: gapAbove + adHeight + gapBelow, child: Column(
      children: [
        const SizedBox(height: gapAbove),
        SizedBox(height: adHeight, child: ValueListenableBuilder<bool>(
          valueListenable: permission,
          builder: (context, allowed, child) {
            if (!allowed || blocked || route == null || animation == null) {
              return const SizedBox.shrink();
            }
            bool canRequest() => permission.value && !blocked && route.isCurrent &&
                (animation.status == AnimationStatus.forward ||
                    animation.status == AnimationStatus.completed);
            bool canShow() => canRequest() && animation.status == AnimationStatus.completed;
            // Start one eligible request during the editor's opening animation.
            // Only attach the loaded ad after the sheet is stable and current.
            // Nested dialogs, closing routes and keyboards still remove the slot.
            return AnimatedBuilder(animation: animation, builder: (context, child) =>
              canRequest() ? _PadEditorBanner(cache: cache, allowed: canRequest, visible: canShow)
                  : const SizedBox.shrink());
          },
        )),
        const SizedBox(height: gapBelow),
      ],
    ));
  }
}

// Board-owned single banner cache. Never share an AdWidget between routes,
// preload on the board, refresh manually, or synthesize an impression.
class _PadBannerCache extends ChangeNotifier {
  _PadBannerCache(this.permission);
  final ValueListenable<bool> permission;
  static const _productionBannerId = String.fromEnvironment('ADMOB_BANNER_ID');
  static const _testBannerId = 'ca-app-pub-3940256099942544/6300978111';
  static const _idleLifetime = Duration(seconds: 60);
  BannerAd? _banner;
  Object? _owner;
  bool Function()? _allowed;
  bool _loaded = false, _scheduling = false, _handlingFailure = false;
  bool _online = true;
  int _attempts = 0;
  static const _maxAttempts = 3;
  bool _handoff = false, _retiring = false, _disposed = false, _notificationPending = false;
  int _generation = 0;
  Timer? _retry, _loadTimeout, _idle;

  bool get _foreground => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool get _eligible => !_disposed && _foreground && permission.value &&
      _owner != null && (_allowed?.call() ?? false);

  void start() => permission.addListener(_permissionChanged);

  // A sheet can disappear during build/finalizeTree. Notify listeners only
  // after that frame; never mark another route dirty while it is unmounting.
  void _publish() {
    if (_disposed || _notificationPending) return;
    _notificationPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _notificationPending = false;
      if (!_disposed) notifyListeners();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void attach(Object owner, bool Function() allowed) {
    if (_disposed || !permission.value || !_foreground || !allowed() ||
        _handoff || _owner != null) return;
    // Plugin's mounted flag is an additional guard against simultaneous
    // native platform views during rapid route changes.
    if (_banner?.isMounted == true) _releaseBanner();
    _owner = owner;
    _allowed = allowed;
    _idle?.cancel();
    _idle = null;
    _attempts = 0;
    _generation++;
    _publish();
    unawaited(_schedule());
  }

  BannerAd? bannerFor(Object owner) =>
      identical(_owner, owner) && _eligible && _loaded ? _banner : null;

  void detach(Object owner) {
    if (_disposed || !identical(_owner, owner)) return;
    _owner = null;
    _allowed = null;
    _generation++;
    _attempts = 0;
    _retry?.cancel();
    _retry = null;
    // Do not transfer ownership until the previous AdWidget has unmounted.
    _handoff = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _handoff = false;
      if (!_disposed) _publish();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
    if (!_loaded || !_foreground || !permission.value) {
      _releaseBanner();
    } else {
      // Keep only a loaded, detached banner, and only for a short foreground
      // visit gap. No request or AdWidget exists while no editor owns it.
      _idle?.cancel();
      _idle = Timer(_idleLifetime, () {
        _idle = null;
        if (_owner == null) _releaseBanner();
      });
    }
  }

  void _permissionChanged() {
    if (!permission.value) {
      _invalidate();
      _releaseBanner();
    } else {
      unawaited(_schedule());
    }
    _publish();
  }

  void _invalidate() {
    _generation++;
    _attempts = 0;
    _retry?.cancel();
    _retry = null;
  }

  // Called by the board's foreground connectivity monitor. An offline
  // SDK request must not create an escalating auction-failure backoff.
  void networkChanged(bool online) {
    if (_disposed || _online == online) return;
    _online = online;
    _invalidate();
    if (!online) {
      // Keep an existing creative under SDK refresh control. Dispose only
      // an unfinished request; never manually refresh a displayed banner.
      if (!_loaded) _releaseBanner();
    } else {
      unawaited(_schedule());
    }
    _publish();
  }

  void lifecycleChanged(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _invalidate();
      // Inactive can be an overlay; no new requests then. A detached
      // cached ad, or any ad on actual backgrounding, is released.
      if (_owner == null || state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
        _releaseBanner();
      }
    } else {
      _attempts = 0;
      unawaited(_schedule());
    }
    _publish();
  }

  void memoryPressure() {
    if (!_eligible || !_loaded || _banner?.isMounted != true) {
      _invalidate();
      _releaseBanner();
    }
  }

  void _releaseBanner() {
    _idle?.cancel();
    _idle = null;
    _loadTimeout?.cancel();
    _loadTimeout = null;
    final banner = _banner;
    final wasLoaded = _loaded;
    _banner = null;
    _loaded = false;
    if (banner == null) return;
    _retiring = true;
    _publish();
    // Wait for the widget to leave the tree before disposing a loaded ad.
    // A backgrounded Flutter view may not produce a frame.
    bool started = false;
    Timer? fallback;
    Future<void> release() async {
      if (started) return;
      started = true;
      fallback?.cancel();
      try { await banner.dispose(); } catch (_) {}
      _retiring = false;
      if (!_disposed) {
        _publish();
        unawaited(_schedule());
      }
    }
    if (!wasLoaded || !banner.isMounted) {
      unawaited(release());
    } else {
      fallback = Timer(const Duration(milliseconds: 250), () => unawaited(release()));
      // _publish's post-frame notification triggers a rebuild on the next
      // frame. Wait one more frame before disposing the native view.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(release()));
        WidgetsBinding.instance.ensureVisualUpdate();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  bool get _canLoad => _eligible && _online && !_handlingFailure;

  void _retryLater(int milliseconds, int generation) {
    if (!_canLoad || generation != _generation || _retry != null ||
        _attempts >= _maxAttempts || _banner != null) return;
    _retry = Timer(Duration(milliseconds: milliseconds), () {
      _retry = null;
      if (_canLoad && generation == _generation) unawaited(_schedule());
    });
  }

  Future<void> _schedule() async {
    if (!_canLoad || _banner != null || _attempts >= _maxAttempts || _scheduling ||
        _retry != null || _retiring || _handoff) return;
    _scheduling = true;
    final generation = _generation;
    bool valid() => _canLoad && generation == _generation && !_retiring;
    try {
      final wait = await AdDelivery.banner.waitMs();
      if (!valid()) return;
      if (wait == null) {
        _attempts++;
        _retryLater(15000, generation);
        return;
      }
      if (wait > 0) {
        _retryLater(wait, generation);
        return;
      }
      _attempts++;
      await _load(valid);
      // A preflight failure (consent/SDK/network) has no SDK callback.
      // Retry only within this visible visit and within the same budget.
      if (valid() && _banner == null) _retryLater(15000, generation);
    } finally {
      _scheduling = false;
      if (generation != _generation && _canLoad) unawaited(_schedule());
    }
  }

  void _failed(BannerAd banner, Object error) {
    if (_disposed || !identical(_banner, banner) || _handlingFailure) return;
    debugPrint('Soundboard banner load failed: $error');
    _loadTimeout?.cancel();
    _loadTimeout = null;
    _handlingFailure = true;
    unawaited(() async {
      try {
        final connected = await AdDelivery.validatedInternet();
        final networkError = error is LoadAdError && error.code == 2;
        if (_disposed || !identical(_banner, banner)) return;
        // Retain the existing fresh-request reservation on failure.
        // Do not add an escalating multi-minute penalty.
        if (!_loaded && _eligible && _online && connected && !networkError) {
          await AdDelivery.banner.failed();
        }
        if (_disposed || !identical(_banner, banner)) return;
        // Visible SDK-managed refresh failures retain the existing creative.
        if (!_loaded) _releaseBanner();
      } finally {
        _handlingFailure = false;
        if (!_disposed && _canLoad && _banner == null) {
          // Wait on the persisted gate before the next SDK request.
          // A small local delay also lets native view disposal finish.
          _retryLater(1000, _generation);
        }
      }
    }());
  }

  Future<void> _load(bool Function() valid) async {
    if (!valid() || _banner != null) return;
    bool requested = false;
    BannerAd? requestedBanner;
    try {
      if (!await AdDelivery.validatedInternet() || !valid()) return;
      if (!await ConsentInformation.instance.canRequestAds() || !valid()) return;
      if (!await AdDelivery.initialize() || !valid()) return;
      if (!await ConsentInformation.instance.canRequestAds() || !valid()) return;
      if (!await AdDelivery.validatedInternet() || !valid()) return;
      if (!await AdDelivery.banner.reserve() || !valid()) return;
      requested = true;
      final banner = BannerAd(
        adUnitId: _productionBannerId.isNotEmpty ? _productionBannerId : _testBannerId,
        size: AdSize.banner,
        request: const AdRequest(),
        listener: BannerAdListener(
          onAdLoaded: (ad) {
            if (_disposed || !identical(_banner, ad)) return;
            _loadTimeout?.cancel();
            _loadTimeout = null;
            // Real SDK loads/refreshes extend the request gate, never reuse.
            unawaited(AdDelivery.banner.succeeded(extendFromDisplay: true));
            _loaded = true;
            _publish();
          },
          onAdImpression: (_) => debugPrint('[Banner ad] Impression recorded'),
          onAdFailedToLoad: (ad, error) {
            if (identical(_banner, ad)) _failed(_banner!, error);
          },
        ),
      );
      requestedBanner = banner;
      _banner = banner;
      // Allow slow mediation responses rather than discarding at 15s.
      _loadTimeout = Timer(const Duration(seconds: 30), () {
        if (identical(_banner, banner) && !_loaded) {
          _failed(banner, 'Banner load timeout');
        }
      });
      await banner.load().timeout(const Duration(seconds: 30));
    } catch (error) {
      if (requestedBanner != null && identical(_banner, requestedBanner)) {
        _failed(requestedBanner, error);
      } else if (requested && requestedBanner == null && valid()) {
        if (await AdDelivery.validatedInternet() && valid()) {
          await AdDelivery.banner.failed();
        }
      }
    }
  }

  @override
  void dispose() {
    permission.removeListener(_permissionChanged);
    _disposed = true;
    _owner = null;
    _allowed = null;
    _invalidate();
    _releaseBanner();
    super.dispose();
  }
}

class _PadEditorBanner extends StatefulWidget {
  const _PadEditorBanner({required this.cache, required this.allowed, required this.visible});
  final _PadBannerCache cache;
  final bool Function() allowed, visible;
  @override
  State<_PadEditorBanner> createState() => _PadEditorBannerState();
}

class _PadEditorBannerState extends State<_PadEditorBanner> {
  final Object _owner = Object();

  @override
  void initState() {
    super.initState();
    widget.cache.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _changed();
    });
  }

  void _changed() {
    if (!mounted) return;
    widget.cache.attach(_owner, () => mounted && widget.allowed());
    setState(() {});
  }

  @override
  void dispose() {
    widget.cache.removeListener(_changed);
    widget.cache.detach(_owner);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final banner = widget.cache.bannerFor(_owner);
    return SizedBox(height: _PadEditorBannerHeader.adHeight, child: Center(
      child: widget.visible() && banner != null
        ? SizedBox(width: 320, height: _PadEditorBannerHeader.adHeight,
            child: AdWidget(key: ObjectKey(banner), ad: banner))
        : const SizedBox.shrink(),
    ));
  }
}

class FrostPad extends StatefulWidget {
  const FrostPad({super.key, required this.number, required this.pad,
    required this.lit, required this.playing, required this.onTap, required this.onHold, this.skin = 0});
  final int skin;
  final int number;
  final Pad pad;
  final bool lit;
  final bool playing;
  final VoidCallback onTap;
  final VoidCallback onHold;
  @override
  State<FrostPad> createState() => _FrostPadState();
}

class _FrostPadState extends State<FrostPad> with TickerProviderStateMixin {
  bool pressed = false;
  late final AnimationController pulse;
  late final AnimationController runningLight;
  bool reduceMotion = false;
  bool charcoal = false;

  @override
  void initState() {
    super.initState();
    pulse = AnimationController(vsync: this,
      duration: const Duration(milliseconds: 625), value: 1);
    runningLight = AnimationController(vsync: this,
      duration: const Duration(milliseconds: 1500));
  }

  bool get metal => widget.skin == PremiumAppearance.metalSkin;
  bool get flight => widget.skin == PremiumAppearance.flightSkin;
  bool get studio => widget.skin == PremiumAppearance.studioSkin;
  bool get percussion => widget.skin == PremiumAppearance.percussionSkin;

  void syncPulse() {
    final duration = Duration(milliseconds: percussion ? 340 : studio ? 750 : metal ? 500 : 625);
    if (pulse.duration != duration) {
      pulse.stop();
      pulse.duration = duration;
      pulse.value = 1;
    }
    if (widget.playing && !reduceMotion) {
      if (!pulse.isAnimating) pulse.repeat(reverse: true);
    } else {
      pulse.stop();
      pulse.value = 1;
    }
    if (!percussion && !metal && !flight && charcoal && widget.playing && !reduceMotion) {
      if (!runningLight.isAnimating) runningLight.repeat();
    } else {
      runningLight.stop();
      runningLight.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    reduceMotion = MediaQuery.disableAnimationsOf(context);
    charcoal = _isCharcoal(context);
    syncPulse();
  }

  @override
  void didUpdateWidget(covariant FrostPad oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playing != widget.playing || oldWidget.skin != widget.skin) syncPulse();
  }

  @override
  void dispose() {
    pulse.dispose();
    runningLight.dispose();
    super.dispose();
  }

  void setPressed(bool value) {
    if (mounted && pressed != value) setState(() => pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final pad = widget.pad;
    final lit = widget.lit || pressed;
    final dark = _isCharcoal(context);
    final labelColor = percussion ? const Color(0xfff0f0e8) : studio ? const Color(0xffecf2fb) : flight ? const Color(0xfff3f6fa) : metal ? const Color(0xffe0e3e5) : dark
        ? const Color(0xffd9c7ff)
        : const Color(0xff29313e);
    final songLabel = SlidingLabel(
      text: studio || percussion ? (pad.name.isEmpty ? 'Audio' : pad.name) : (pad.name.isEmpty ? 'Audio' : pad.name).toUpperCase(),
      style: TextStyle(fontFamily: studio || percussion ? 'Roboto' : 'monospace', fontSize: percussion ? 14 : studio ? 12 : 13,
        height: 1.1, color: labelColor,
        fontWeight: FontWeight.w700, fontStyle: FontStyle.normal),
    );

    return Semantics(
      button: true,
      label: 'Pad ${widget.number}, ${pad.file == null ? 'add audio' : pad.name}',
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => setPressed(true),
        onPointerUp: (_) => setPressed(false),
        onPointerCancel: (_) => setPressed(false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onTapCancel: () => setPressed(false),
          onLongPress: () { setPressed(false); widget.onHold(); },
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: pressed ? 1 : 0),
            duration: Duration(milliseconds: pressed ? 32 : 85),
            curve: Curves.easeOut,
            builder: (context, travel, _) {
              if (percussion) {
                return PercussionPadFace(number: widget.number, assigned: pad.file != null,
                  playing: widget.playing, travel: travel, light: colors[pad.colorIndex],
                  label: songLabel, loop: pad.loop,
                  pulse: widget.playing && !reduceMotion ? pulse : null);
              }
              if (studio) {
                return StudioPadFace(number: widget.number, assigned: pad.file != null,
                  playing: widget.playing, travel: travel, light: colors[pad.colorIndex],
                  label: songLabel, loop: pad.loop,
                  pulse: widget.playing && !reduceMotion ? pulse : null);
              }
              return ClipRect(
                child: CustomPaint(
                  painter: flight ? FlightFacePainter(travel: travel, playing: widget.playing, pad: true, pulse: widget.playing && !reduceMotion ? pulse : null) : metal ? MetalPadPainter(travel: travel, playing: widget.playing,
                    pulse: widget.playing && !reduceMotion ? pulse : null) : _PhysicalPadPainter(
                    light: PremiumAppearance.padLight(widget.skin, colors[pad.colorIndex]),
                    tint: PremiumAppearance.padTint(widget.skin, idleColors[pad.colorIndex], dark),
                    lit: lit,
                    playing: widget.playing,
                    travel: travel,
                    charcoal: dark,
                    runningLight: dark && widget.playing && !reduceMotion ? runningLight : null,
                    pulse: widget.playing && !pressed && !reduceMotion ? pulse : null,
                  ),
                  child: Padding(
                    padding: flight ? EdgeInsets.fromLTRB(12, 10 + 1.5 * travel, 10, 9) : EdgeInsets.fromLTRB(7, 6 + 3 * travel, 7, 6),
                    child: MediaQuery.withNoTextScaling(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (metal || flight) ...[
                          Align(alignment: Alignment.topLeft, child: Text('P${widget.number.toString().padLeft(2, '0')}',
                            maxLines: 1, textScaler: TextScaler.noScaling,
                            style: TextStyle(fontFamily: 'monospace', fontSize: 10, height: 1.1, color: flight ? const Color(0xffb0bdd0) : const Color(0xffa2a7ab)))),
                          if (pad.file != null)
                            Center(child: Padding(padding: const EdgeInsets.only(top: 5, bottom: 10), child: songLabel)),
                        ] else Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('P${widget.number.toString().padLeft(2, '0')}',
                              maxLines: 1, textScaler: TextScaler.noScaling,
                              style: TextStyle(fontFamily: 'monospace',
                                fontSize: 11, height: 1.1,
                                fontWeight: FontWeight.w700, fontStyle: FontStyle.normal, color: labelColor,
                                shadows: <Shadow>[])),
                            if (pad.file != null) ...[
                              const SizedBox(height: 3),
                              if (!metal && !flight && dark && widget.playing)
                                AnimatedBuilder(
                                  animation: pulse,
                                  child: songLabel,
                                  builder: (context, child) {
                                    final intensity = Curves.easeInOut.transform(
                                      pressed || reduceMotion ? 1.0 : pulse.value,
                                    );
                                    // Shade only the opaque letter shapes, never
                                    // the pad background. Preserve marquee clipping.
                                    final edge = Color.lerp(
                                      const Color(0xffb28ce7), const Color(0xffe1c5ff), intensity)!;
                                    final center = Color.lerp(
                                      const Color(0xffdfc8ff), Colors.white, intensity)!;
                                    return ShaderMask(
                                      blendMode: BlendMode.srcIn,
                                      shaderCallback: (bounds) => LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: [edge, center, center, edge],
                                        stops: const [0, .38, .62, 1],
                                      ).createShader(bounds),
                                      child: child!,
                                    );
                                  },
                                )
                              else
                                songLabel,
                            ],
                          ],
                        ),
                        if (pad.loop)
                          Align(alignment: Alignment.bottomRight,
                            child: Icon(Icons.repeat, size: 10, color: labelColor)),
                      ],
                    ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

// Paint a solid, shallow translucent key cap. All illumination is clipped
// to the cap silhouette; no glow, coloured shadow or blur outside the pad.
class _UtilityKey extends StatefulWidget {
  const _UtilityKey({required this.text, required this.label, this.onTap, this.running = false, this.icon, this.metal = false, this.flight = false, this.keepFaceEnabled = false});
  final bool metal, flight;
  // A short transport lock must not look like a press of another key.
  final bool keepFaceEnabled;
  final String text;
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool running;

  @override
  State<_UtilityKey> createState() => _UtilityKeyState();
}

class _UtilityKeyState extends State<_UtilityKey> with SingleTickerProviderStateMixin {
  bool pressed = false;
  bool reduceMotion = false;
  late final AnimationController runningLight;

  @override
  void initState() {
    super.initState();
    runningLight = AnimationController(vsync: this,
      duration: const Duration(milliseconds: 1500));
  }

  void syncRunningLight() {
    if (widget.running && widget.onTap != null && !reduceMotion) {
      if (!runningLight.isAnimating) runningLight.repeat();
    } else {
      runningLight.stop();
      runningLight.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    reduceMotion = MediaQuery.disableAnimationsOf(context);
    syncRunningLight();
  }

  @override
  void dispose() {
    runningLight.dispose();
    super.dispose();
  }

  void setPressed(bool value) {
    if (mounted && pressed != value) setState(() => pressed = value);
  }

  @override
  void didUpdateWidget(covariant _UtilityKey oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) pressed = false;
    if (oldWidget.running != widget.running || oldWidget.metal != widget.metal ||
        (oldWidget.onTap == null) != (widget.onTap == null)) syncRunningLight();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final faceEnabled = enabled || widget.keepFaceEnabled;
    final dark = _isCharcoal(context);
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      excludeSemantics: true,
      onTap: widget.onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setPressed(true) : null,
        onTapUp: enabled ? (_) => setPressed(false) : null,
        onTapCancel: enabled ? () => setPressed(false) : null,
        onTap: widget.onTap,
        child: SizedBox(
          width: 54,
          height: widget.flight ? 39 : 50,
          child: Center(
            child: SizedBox(
              width: widget.flight ? double.infinity : 49,
              height: widget.flight ? 39 : 31,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: pressed ? 1.0 : 0.0),
                duration: Duration(milliseconds: pressed ? 35 : 90),
                curve: Curves.easeOut,
                builder: (context, travel, _) => widget.flight
                  ? FlightKeyFace(travel: travel, mount: true, child: widget.icon != null ? Icon(widget.icon, size: 16, color: faceEnabled ? const Color(0xffeeeeee) : const Color(0xff888888)) : Text(widget.text, maxLines: 1, textScaler: TextScaler.noScaling, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: widget.running ? const Color(0xffff5345) : faceEnabled ? const Color(0xffeeeeee) : const Color(0xff888888))))
                  : widget.metal ? MetalKeyFace(travel: travel, enabled: faceEnabled,
                      signal: widget.text == 'STOP' ? null : const Color(0xff87a8b2),
                      child: widget.icon != null ? Icon(widget.icon, size: 17, color: const Color(0xffd8dde0)) :
                        widget.text == 'STOP' ? RepaintBoundary(child: AnimatedBuilder(
                          animation: runningLight,
                          builder: (context, _) {
                            final phase = reduceMotion ? 1.0 :
                              .5 - .5 * math.cos(runningLight.value * 2 * math.pi);
                            final ink = widget.running && enabled
                              ? Color.lerp(const Color(0xffc22926), const Color(0xffff5043), phase)!
                              : const Color(0xffc2c5c8);
                            return Text('STOP', maxLines: 1, textScaler: TextScaler.noScaling,
                              style: TextStyle(fontFamily: 'monospace', fontSize: 11,
                                fontWeight: FontWeight.w900, color: ink));
                          },
                        )) : Text(widget.text, maxLines: 1, textScaler: TextScaler.noScaling,
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 11,
                            fontWeight: FontWeight.w700, color: Color(0xffe0e3e5))))
                  : Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: dark ? const Color(0xff17161d) : const Color(0xff9690a8),
                          borderRadius: BorderRadius.circular(3),
                          border: Border.all(color: dark ? const Color(0xff494653) : const Color(0xff81758f), width: .7),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 1,
                      right: 1,
                      top: 1 + 3 * travel,
                      height: 27,
                      child: CustomPaint(
                        foregroundPainter: widget.running && enabled && !reduceMotion
                            ? _RunningKeyBorder(runningLight) : null,
                        child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(2.5),
                          color: faceEnabled
                              ? Color.lerp(widget.running ? const Color(0xffbc91ff) : const Color(0xffb29be7),
                                  const Color(0xffad65ff), travel)
                              : const Color(0xffaaa2bb),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(1.3),
                              gradient: const LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Color(0xff494653), Color(0xff252330)],
                              ),
                            ),
                            child: Center(
                              child: widget.icon != null
                                ? Icon(widget.icon, size: 18, color: faceEnabled
                                    ? const Color(0xffd9c7ff) : const Color(0xffa6a0b2))
                                : Text(
                                widget.text,
                                maxLines: 1,
                                textScaler: TextScaler.noScaling,
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 11,
                                  height: 1.1,
                                  fontWeight: FontWeight.w700,
                                  fontStyle: FontStyle.normal,
                                  color: faceEnabled
                                      ? Color.lerp(const Color(0xffd9c7ff), const Color(0xfff4dfff), travel)
                                      : const Color(0xffa6a0b2),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// A small moving highlight stays inside the physical key's two-pixel border.
// Animation repaints only this key, without rebuilding the soundboard.
class _RunningKeyBorder extends CustomPainter {
  _RunningKeyBorder(this.phase, {this.green = false}) : super(repaint: phase);
  final Animation<double> phase;
  final bool green;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 2 || size.height <= 2) return;
    const inset = 1.25;
    final outline = RRect.fromRectAndRadius(
      Rect.fromLTWH(inset, inset, size.width - 2 * inset, size.height - 2 * inset),
      const Radius.circular(1.6),
    );
    if (green) {
      _paintGreenDistanceSweep(canvas, outline);
      return;
    }
    // A continuous sweep shader models light diffused through a translucent
    // key rim. Both ends return to the same base color, including at the seam.
    final illumination = SweepGradient(
      colors: green ? const [
        Color(0xff42bd78),
        Color(0xff42bd78),
        Color(0xff70e89a),
        Color(0xffb3ffca),
        Color(0xffedfff2),
        Color(0xffb3ffca),
        Color(0xff70e89a),
        Color(0xff42bd78),
        Color(0xff42bd78),
      ] : const [
        Color(0xff9f6ae8),
        Color(0xff9f6ae8),
        Color(0xffc89bff),
        Color(0xfff2ddff),
        Color(0xfffffaff),
        Color(0xfff2ddff),
        Color(0xffc89bff),
        Color(0xff9f6ae8),
        Color(0xff9f6ae8),
      ],
      stops: green
          ? const [0, .035, .10, .21, .32, .43, .54, .61, 1]
          : const [0, .035, .10, .19, .25, .31, .40, .465, 1],
      transform: GradientRotation(phase.value * 6.283185307179586),
    ).createShader(Offset.zero & size);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..isAntiAlias = true
      ..shader = illumination;
    canvas.drawRRect(outline, paint);
  }

  // Move the bank LED by arc length rather than by angle. The highlight
  // advances the same distance per frame on straight edges and corners.
  void _paintGreenDistanceSweep(Canvas canvas, RRect outline) {
    const base = Color(0xff42bd78);
    const palette = [
      base, base, Color(0xff70e89a), Color(0xffb3ffca),
      Color(0xffedfff2), Color(0xffb3ffca), Color(0xff70e89a),
      base, base,
    ];
    const stops = [0.0, .035, .10, .21, .32, .43, .54, .61, 1.0];
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..isAntiAlias = true
      ..color = base;
    canvas.drawRRect(outline, paint);

    final path = Path()..addRRect(outline);
    final metric = path.computeMetrics().first;
    final length = metric.length;
    if (length <= 0) return;

    // Sample the same green gradient along the perimeter. Short overlapping
    // strokes prevent visible gaps at corners and at the closed-path seam.
    final count = (length / 1.5).ceil().clamp(48, 160).toInt();
    final step = length / count;
    for (var i = 0; i < count; i++) {
      final t = ((i + .5) / count - phase.value + 1) % 1.0;
      if (t <= stops[1] || t >= stops[7]) continue;
      var j = 1;
      while (j < stops.length - 2 && t > stops[j + 1]) {
        j++;
      }
      paint.color = Color.lerp(palette[j], palette[j + 1],
        (t - stops[j]) / (stops[j + 1] - stops[j]))!;
      final start = i * step - .35;
      final end = (i + 1) * step + .35;
      canvas.drawPath(metric.extractPath(
        math.max(0.0, start), math.min(length, end)), paint);
      if (start < 0) {
        canvas.drawPath(metric.extractPath(length + start, length), paint);
      }
      if (end > length) {
        canvas.drawPath(metric.extractPath(0, end - length), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RunningKeyBorder oldDelegate) =>
      oldDelegate.phase != phase || oldDelegate.green != green;
}

class _PhysicalBankKey extends StatefulWidget {
  const _PhysicalBankKey({this.icon, this.content, required this.label,
    this.onTap, this.onLongPress, this.wide = false, this.running = false, this.metal = false, this.flight = false, this.retainEnabledAppearance = false, this.bankSignal});
  final bool metal, flight;
  final double? Function()? bankSignal;
  final bool retainEnabledAppearance;
  final IconData? icon;
  final Widget? content;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool wide;
  final bool running;

  @override
  State<_PhysicalBankKey> createState() => _PhysicalBankKeyState();
}

class _PhysicalBankKeyState extends State<_PhysicalBankKey>
    with SingleTickerProviderStateMixin {
  bool pressed = false;
  bool activating = false;
  bool reduceMotion = false;
  late final AnimationController runningLight;

  @override
  void initState() {
    super.initState();
    runningLight = AnimationController(vsync: this,
      duration: const Duration(milliseconds: 1500));
  }

  void syncRunningLight() {
    if (!widget.metal && !widget.flight && widget.running && !reduceMotion) {
      if (!runningLight.isAnimating) runningLight.repeat();
    } else {
      runningLight.stop();
      runningLight.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    reduceMotion = MediaQuery.disableAnimationsOf(context);
    syncRunningLight();
  }

  @override
  void dispose() {
    runningLight.dispose();
    super.dispose();
  }

  Future<void> activateWideKey(VoidCallback? action) async {
    if (action == null || activating) return;
    activating = true;
    setPressed(true);
    // Keep the depressed cap visible before the bank menu covers it.
    await Future<void>.delayed(const Duration(milliseconds: 85));
    if (!mounted) return;
    setPressed(false);
    activating = false;
    if (widget.onTap != null || widget.onLongPress != null) action();
  }

  void setPressed(bool value) {
    if (mounted && pressed != value) setState(() => pressed = value);
  }

  @override
  void didUpdateWidget(covariant _PhysicalBankKey oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null && widget.onLongPress == null) pressed = false;
    if (oldWidget.running != widget.running || oldWidget.metal != widget.metal) syncRunningLight();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    final visualEnabled = enabled || widget.retainEnabledAppearance;
    final dark = _isCharcoal(context);
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      excludeSemantics: true,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setPressed(true) : null,
        onTapUp: enabled ? (_) { if (!widget.wide) setPressed(false); } : null,
        onTapCancel: enabled ? () => setPressed(false) : null,
        onTap: widget.onTap == null ? null : () {
          if (widget.wide) {
            unawaited(activateWideKey(widget.onTap));
          } else {
            widget.onTap?.call();
          }
        },
        onLongPress: widget.onLongPress == null ? null : () {
          if (widget.wide) {
            unawaited(activateWideKey(widget.onLongPress));
          } else {
            setPressed(false);
            widget.onLongPress?.call();
          }
        },
        child: SizedBox(
          width: widget.wide ? double.infinity : widget.flight ? 38 : 44,
          height: widget.flight ? 57 : 44,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: pressed ? 1.0 : 0.0),
            duration: Duration(milliseconds: pressed ? 35 : 90),
            curve: Curves.easeOut,
            builder: (context, travel, _) {
              if (widget.flight) {
                final ink = widget.wide ? (widget.running ? const Color(0xffffb6a6) : const Color(0xffe68e82)) : visualEnabled ? const Color(0xffeeeeee) : const Color(0xff888888);
                return FlightKeyFace(travel: travel, lcd: widget.wide, playing: widget.running, bankSignal: widget.bankSignal, child: DefaultTextStyle(style: TextStyle(color: ink), maxLines: 1, overflow: TextOverflow.ellipsis, child: widget.content ?? Icon(widget.icon, size: 19, color: ink)));
              }
              if (widget.metal) {
                final ink = visualEnabled ? (widget.wide ? (widget.running ? const Color(0xffe0ffc6) : const Color(0xffc8ffb0)) : const Color(0xffe0e3e5)) : const Color(0xff829097);
                return MetalKeyFace(travel: travel, enabled: visualEnabled, lcd: widget.wide,
                  signal: widget.running ? const Color(0xff75e39b) : null,
                  child: Padding(padding: EdgeInsets.symmetric(horizontal: widget.wide ? 6 : 0),
                    child: DefaultTextStyle(style: TextStyle(color: ink), maxLines: 1, overflow: TextOverflow.ellipsis,
                      child: widget.content ?? Icon(widget.icon, size: 23, color: ink))));
              }
              final ink = visualEnabled
                  ? Color.lerp(const Color(0xffd9c7ff), const Color(0xfff4dfff), travel)!
                  : const Color(0xffa6a0b2);
              return Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: dark ? const Color(0xff17161d) : const Color(0xff9690a8),
                        borderRadius: BorderRadius.circular(3),
                        border: Border.all(color: dark ? const Color(0xff494653) : const Color(0xff81758f), width: .7),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 1, right: 1, top: 1 + 3 * travel, height: 40,
                    child: CustomPaint(
                      foregroundPainter: widget.running && !reduceMotion
                          ? _RunningKeyBorder(runningLight, green: true) : null,
                      child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(2.5),
                        color: widget.running
                            ? Color.lerp(const Color(0xff62bf89), const Color(0xff419d68), travel)
                            : visualEnabled
                                ? Color.lerp(const Color(0xffb29be7), const Color(0xffad65ff), travel)
                                : const Color(0xffaaa2bb),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(1.3),
                            gradient: const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Color(0xff494653), Color(0xff252330)],
                            ),
                          ),
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: widget.wide ? 6 : 0),
                            child: Center(
                              child: DefaultTextStyle(
                                style: TextStyle(color: ink),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                child: widget.content ?? Icon(widget.icon, size: 23, color: ink),
                              ),
                            ),
                          ),
                        ),
                      ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PhysicalPadPainter extends CustomPainter {
  _PhysicalPadPainter({
    required this.light, required this.tint,
    required this.lit, required this.playing, required this.travel,
    this.charcoal = false, this.pulse, this.runningLight,
  }) : super(repaint: charcoal ? runningLight : pulse);
  final Color light;
  final Color tint;
  final bool lit;
  final bool playing;
  final double travel;
  final bool charcoal;
  final Animation<double>? pulse;
  final Animation<double>? runningLight;

  static final _rgbProfiles = <Color, List<Color>>{};

  // Preserve the original hue and pulse while compensating for the lower
  // luminance of pink, violet, blue and red relative to the green reference.
  static List<Color> _baseRgbProfile(Color rgb) {
    final hue = HSLColor.fromColor(rgb).hue;
    final lum = .2126 * rgb.r + .7152 * rgb.g + .0722 * rgb.b;
    final correction = ((.65 - lum) * .24).clamp(-.025, .075).toDouble();
    return [
      HSLColor.fromAHSL(1, hue, .55, .56 + correction).toColor(),
      HSLColor.fromAHSL(1, hue, .95, .68 + correction).toColor(),
      HSLColor.fromAHSL(1, hue, 1,
        (.80 + correction).clamp(0.0, .85).toDouble()).toColor(),
    ];
  }

  static final _greenReference = _baseRgbProfile(const Color(0xff24e1a9));

  static List<Color> _makeRgbProfile(Color rgb) {
    final base = _baseRgbProfile(rgb);
    const ceilings = [.72, .87];
    final resting = List<Color>.generate(2, (i) {
      final original = base[i];
      final luminance = original.computeLuminance();
      final reference = _greenReference[i].computeLuminance();
      // Partial compensation and a lightness ceiling keep the LEDs colourful,
      // instead of whitening darker hues to force an exact luminance match.
      if (luminance >= reference || rgb == const Color(0xff24e1a9)) {
        return original;
      }
      final target = luminance + (reference - luminance) * .65;
      final hsl = HSLColor.fromColor(original);
      var low = hsl.lightness;
      var high = math.max(low, ceilings[i]);
      for (var step = 0; step < 16; step++) {
        final mid = (low + high) / 2;
        if (hsl.withLightness(mid).toColor().computeLuminance() < target) {
          low = mid;
        } else {
          high = mid;
        }
      }
      return hsl.withLightness((low + high) / 2).toColor();
    }, growable: false);

    // Playing LEDs retain their selected hue instead of fading toward white.
    // Slightly lower saturation for darker hues keeps blue/violet visible
    // while preserving a distinctly coloured, high-value LED peak.
    final vivid = HSVColor.fromAHSV(1, HSVColor.fromColor(rgb).hue, 1, 1);
    final saturation = .72 + .18 * vivid.toColor().computeLuminance();
    final peak = vivid.withSaturation(saturation);
    return [
      ...resting,
      peak.withValue(.78).toColor(),
      peak.toColor(),
    ];
  }

  // Match the physical bank key: dark socket, illuminated rim and a
  // permanently charcoal centre. Playing rims use the bank's green sweep.
  void _paintCharcoalPad(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.save();
    canvas.clipRect(bounds);
    final socket = RRect.fromRectAndRadius(
      Rect.fromLTRB(1, 1, size.width - 1, size.height - 1),
      const Radius.circular(3),
    );
    canvas.drawRRect(socket, Paint()..color = const Color(0xff17161d));
    canvas.drawRRect(socket.deflate(.35), Paint()
      ..color = const Color(0xff494653)
      ..style = PaintingStyle.stroke
      ..strokeWidth = .7);

    final capRect = Rect.fromLTRB(1.6, 1 + 3 * travel,
      size.width - 1.6, size.height - 4.3 + 3 * travel);
    final cap = RRect.fromRectAndRadius(capRect, const Radius.circular(2.5));
    // Same base rim colours as the bank key in both states.
    final rim = playing
        ? Color.lerp(const Color(0xff62bf89), const Color(0xff419d68), travel)!
        : Color.lerp(const Color(0xffb29be7), const Color(0xffad65ff), travel)!;
    canvas.drawRRect(cap, Paint()..color = rim);

    // The rim is a fitted 2 dp light pipe, not an exterior halo.
    // The inner cap always uses the same finish as STOP and bank keys.
    final inner = RRect.fromRectAndRadius(
      capRect.deflate(2), const Radius.circular(1.3),
    );
    canvas.drawRRect(inner, Paint()..shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0xff494653), Color(0xff252330)],
    ).createShader(inner.outerRect));
    if (playing && runningLight != null) {
      // Reuse the bank painter itself: identical green palette, brightness,
      // 2.4 dp stroke and constant-distance movement around the cap.
      canvas.save();
      canvas.translate(capRect.left, capRect.top);
      _RunningKeyBorder(runningLight!, green: true).paint(canvas, capRect.size);
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 12 || size.height < 12) return;
    if (charcoal) {
      _paintCharcoalPad(canvas, size);
      return;
    }
    final bounds = Offset.zero & size;
    canvas.save();
    canvas.clipRect(bounds);

    final radius = (size.shortestSide * .047).clamp(2.5, 5.0).toDouble();
    final base = RRect.fromRectAndRadius(
      Rect.fromLTRB(1, 1, size.width - 1, size.height - 1),
      Radius.circular(radius),
    );
    // Neutral hard socket and visible lower sidewall, not a glow.
    canvas.drawRRect(base, Paint()..color = const Color(0xffa8b1c0));
    final wall = base.deflate(.8);
    canvas.drawRRect(wall, Paint()..shader = const LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Color(0xfff4f5f8), Color(0xffb5bfcc)],
    ).createShader(wall.outerRect));

    final faceRect = Rect.fromLTRB(1.6, 1.0 + 3.0 * travel,
      size.width - 1.6, size.height - 4.3 + 3.0 * travel);
    final face = RRect.fromRectAndRadius(faceRect, Radius.circular(radius - .5));
    canvas.save();
    canvas.clipRRect(face);

    // Full-surface RGB light: match the approved strong-pulse preview.
    // Only the colour intensity changes; the light area never scales.
    final profile = _rgbProfiles.putIfAbsent(light, () => _makeRgbProfile(light));
    final idle = profile[0];
    final active = profile[1];
    final trough = profile[2];
    final peak = profile[3];
    final intensity = Curves.easeInOut.transform(pulse?.value ?? 1.0);
    final surface = playing
        ? Color.lerp(trough, peak, intensity)!
        : lit ? active : idle;
    canvas.drawRect(faceRect, Paint()..color = surface);

    // Fixed soft vignette over the entire cap, identical at every pulse
    // phase. No LED outline, separate glowing disc or changing radius.
    final vignette = RadialGradient(
      center: Alignment.center,
      radius: math.sqrt(faceRect.width * faceRect.width +
          faceRect.height * faceRect.height) / (2 * faceRect.shortestSide),
      colors: const [
        Color(0x00000000), Color(0x02000000), Color(0x06000000),
        Color(0x0f000000), Color(0x1a000000), Color(0x26000000),
      ],
      stops: const [0, .2, .4, .6, .8, 1],
    );
    canvas.drawRect(faceRect, Paint()..shader = vignette.createShader(faceRect));

    // Soft frosted material reflection, not an illuminated border.
    canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
      begin: const Alignment(-.574, -.819), end: const Alignment(.574, .819),
      colors: playing
          ? [peak.withValues(alpha: .12), peak.withValues(alpha: 0)]
          : const [Color(0x20ffffff), Color(0x00ffffff)],
      stops: const [0, .65],
    ).createShader(faceRect));
    final topReflection = Rect.fromLTWH(faceRect.left, faceRect.top,
      faceRect.width, 2);
    canvas.drawRect(topReflection, Paint()..shader = LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: playing
          ? [peak.withValues(alpha: .27), peak.withValues(alpha: 0)]
          : const [Color(0x45ffffff), Color(0x00ffffff)],
    ).createShader(topReflection));

    // Subtle inset shading follows actual travel of the cap.
    if (travel > 0) {
      canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
        begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [const Color(0xff344052).withValues(alpha: .08 * travel),
          const Color(0xff344052).withValues(alpha: 0)],
        stops: const [0, .28],
      ).createShader(faceRect));
    }

    // A flush green status lens, with no black surround when illuminated.
    // The light follows cap travel and stays independent of the RGB pulse.
    if (faceRect.width >= 32 && faceRect.height >= 24) {
      final slotWidth = faceRect.width * .32;
      final slot = RRect.fromRectAndRadius(
        Rect.fromLTWH(faceRect.center.dx - slotWidth / 2,
          faceRect.top + 1.5, slotWidth, 3.8),
        const Radius.circular(1.3),
      );
      final ledPaint = Paint();
      if (playing) {
        ledPaint.shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xff9afdb4), Color(0xff49ed7d),
            Color(0xff0bce49), Color(0xff079b35)],
          stops: [0, .35, .75, 1],
        ).createShader(slot.outerRect);
      } else {
        ledPaint.color = const Color(0xff65736b);
      }
      canvas.drawRRect(slot, ledPaint);
    }

    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PhysicalPadPainter old) =>
      old.light != light || old.tint != tint || old.lit != lit ||
      old.playing != playing || old.travel != travel || old.pulse != pulse ||
      old.charcoal != charcoal || old.runningLight != runningLight;
}

class _HeaderMark extends CustomPainter {
  const _HeaderMark({this.metal = false});
  final bool metal;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..shader = LinearGradient(
      colors: metal
          ? const [Color(0xff101417), Color(0xff20272c)]
          : const [Color(0xffbd82ef), Color(0xff777af7)],
    ).createShader(Offset.zero & size);
    final w = size.width / 3;
    for (var i = 0; i < 3; i++) {
      final x = i * w;
      canvas.drawPath(Path()
        ..moveTo(x + w * .65, 1)
        ..lineTo(x + w, 1)
        ..lineTo(x + w * .35, size.height - 1)
        ..lineTo(x, size.height - 1)
        ..close(), paint);
    }
  }
  @override
  bool shouldRepaint(covariant _HeaderMark old) => old.metal != metal;
}
