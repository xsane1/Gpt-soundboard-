import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'factory_sounds.dart';
import 'privacy_policy.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(_systemBars);
  runApp(const SoundPadApp());
}

// Keep the Android system bars separate from the playable surface.
const _systemBars = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.dark,
  statusBarBrightness: Brightness.light,
  systemNavigationBarColor: Colors.transparent,
  systemNavigationBarDividerColor: Colors.transparent,
  systemNavigationBarIconBrightness: Brightness.dark,
  systemNavigationBarContrastEnforced: false,
);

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
// A single ice-lavender hardware finish for every header control.
const _headerTint = Color(0xffc9c3e5);
const _headerLight = Color(0xff9483df);
const _headerInk = Color(0xff45435b);
const _headerDisabledInk = Color(0xff9692a7);

const padPalette = [0,1,2,3,4,2,1,0,6,4,0,1,3,1,6,4,2,0,0,1,4,3,2,6];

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
    builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
      value: _systemBars,
      child: child ?? const SizedBox.shrink(),
    ),
    home: const Board(),
  );
}

class Pad {
  Pad(this.colorIndex, {this.file, this.name = '', this.loop = false, this.volume = 1.0});
  int colorIndex;
  String? file;
  String name;
  bool loop;
  double volume;
  Map<String, dynamic> toJson() => {
    'file': file, 'name': name, 'color': colorIndex, 'loop': loop, 'volume': volume,
  };
  factory Pad.fromJson(Map<String, dynamic> data) => Pad(
    ((data['color'] as int?) ?? 0).clamp(0, colors.length - 1).toInt(),
    file: data['file'] as String?,
    name: (data['name'] as String?) ?? '',
    loop: (data['loop'] as bool?) ?? false,
    volume: ((data['volume'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0).toDouble(),
  );
}

class PadBank {
  PadBank(this.id, this.name);
  final int id;
  String name;
  int padKey(int slot) => id * 24 + slot;
}

class Board extends StatefulWidget {
  const Board({super.key});
  @override
  State<Board> createState() => _BoardState();
}

class _BoardState extends State<Board> {
  final banks = <PadBank>[PadBank(0, 'Main')];
  final pads = <int, Pad>{for (var i = 0; i < 24; i++) i: Pad(padPalette[i])};
  final players = <int, AudioPlayer>{};
  final loaded = <int, String?>{};
  int currentBankId = 0;
  int nextBankId = 1;
  bool factorySoundsInstalled = false;
  int get bankIndex => banks.indexWhere((bank) => bank.id == currentBankId);
  PadBank get currentBank => banks[bankIndex];
  final playerSubscriptions = <int, StreamSubscription<PlayerState>>{};

  AudioPlayer playerFor(int index) => players.putIfAbsent(index, () {
    final player = AudioPlayer();
    playerSubscriptions[index] = player.playerStateStream.listen((state) {
      if (!mounted || !pads.containsKey(index)) return;
      if (!state.playing || state.processingState == ProcessingState.completed) {
        active.remove(index);
      } else {
        active.add(index);
      }
      setState(() {});
    });
    return player;
  });
  final pending = <int, int>{};
  Future<void> playbackQueue = Future<void>.value();
  final busy = <int>{};
  final active = <int>{};
  SharedPreferences? prefs;
  Directory? audioDirectory;
  bool ready = false;
  bool editing = false;
  bool stopping = false;
  bool mix = false;
  bool adsAllowed = false;
  bool privacyRequired = false;
  int stopEpoch = 0;
  Future<void> saveQueue = Future<void>.value();

  @override
  void initState() {
    super.initState();
    initialize();
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(refreshAdConsent());
      });
    }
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
    } catch (_) {
      if (mounted) setState(() => adsAllowed = false);
    }
  }

  Future<void> refreshAdConsent() async {
    try {
      final updated = Completer<bool>();
      ConsentInformation.instance.requestConsentInfoUpdate(
        ConsentRequestParameters(),
        () { if (!updated.isCompleted) updated.complete(true); },
        (error) { if (!updated.isCompleted) updated.complete(false); },
      );
      final ok = await updated.future.timeout(const Duration(seconds: 30), onTimeout: () => false);
      if (!mounted) return;
      if (ok) {
        final dismissed = Completer<void>();
        await ConsentForm.loadAndShowConsentFormIfRequired((error) {
          if (!dismissed.isCompleted) dismissed.complete();
        });
        await dismissed.future;
      }
      await readAdConsent();
    } catch (_) {
      await readAdConsent();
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

  Widget connectRow(IconData icon, String title, String detail, Color color, String target) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: const Color(0xfff5f6fa),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: const BorderSide(color: Color(0xffd8dbe6)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => openSupportLink(target),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700, color: _headerInk)),
                const SizedBox(height: 3),
                Text(detail, style: TextStyle(fontSize: 12, color: color)),
              ])),
              Icon(Icons.open_in_new, size: 16, color: color),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> openSetup() async {
    if (!ready || editing || stopping) return;
    setState(() => editing = true);
    try {
      String? version;
      try {
        version = await _supportChannel.invokeMethod<String>('version');
      } catch (_) {}
      if (!mounted) return;
      final action = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        backgroundColor: const Color(0xffeef0f5),
        builder: (sheetContext) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * .78),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(padding: EdgeInsets.all(12), child: Text('SETUP',
              style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 2))),
            SwitchListTile(
              secondary: const Icon(Icons.layers_outlined),
              title: const Text('Mix sounds'),
              subtitle: const Text('Play multiple pads together'),
              value: mix,
              onChanged: (value) => Navigator.pop(sheetContext, value ? 'mix-on' : 'mix-off'),
            ),
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('Create Backup'),
              subtitle: const Text('Export sounds, banks and settings as ZIP'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(sheetContext, 'backup-create'),
            ),
            ListTile(
              leading: const Icon(Icons.upload_outlined),
              title: const Text('Restore Backup'),
              subtitle: const Text('Restore from a Soundboard X ZIP'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(sheetContext, 'backup-restore'),
            ),
            ListTile(leading: const Icon(Icons.shield_outlined),
              title: const Text('Privacy Policy'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(sheetContext, 'privacy')),
            if (privacyRequired)
              ListTile(leading: const Icon(Icons.tune),
                title: const Text('Privacy choices'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(sheetContext, 'choices')),
            ListTile(leading: const Icon(Icons.info_outline),
              title: const Text('About Soundboard X'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(sheetContext, 'about')),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xfffbfbfd),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xffd8dbe6)),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Connect', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: _headerInk)),
                const SizedBox(height: 4),
                const Text('Follow official AudioXpert channels', style: TextStyle(fontSize: 12, color: Color(0xff657085))),
                connectRow(Icons.camera_alt_outlined, 'Instagram', '@audio_xpert', const Color(0xffbc376e), 'instagram'),
                connectRow(Icons.ondemand_video, 'YouTube', '@audioxpertt', const Color(0xffc83b42), 'youtube'),
                connectRow(Icons.mail_outline, 'Email', 'audioxpert123@gmail.com', const Color(0xff365fba), 'email'),
              ]),
            ),
            const SizedBox(height: 20),
            const Text.rich(TextSpan(
              text: 'Developed by ',
              style: TextStyle(fontWeight: FontWeight.w700, color: _headerInk),
              children: [TextSpan(text: 'AudioXpert', style: TextStyle(color: Color(0xff6153a7)))],
            )),
            const SizedBox(height: 5),
            Text('Soundboard X • Audio & Lighting Tools' + (version == null ? '' : ' • v$version'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11, color: Color(0xff657085))),
          ]),
            ),
          ),
        ),
      );
      if (!mounted) return;
      if (action == 'mix-on' || action == 'mix-off') {
        await stopAll();
        if (!mounted) return;
        setState(() => mix = action == 'mix-on');
        await save();
      } else if (action == 'backup-create') {
        await createBackup();
      } else if (action == 'backup-restore') {
        await restoreBackup();
      } else if (action == 'privacy') {
        await showDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
          title: const Text('Privacy Policy'),
          content: SingleChildScrollView(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Soundboard X • AudioXpert', style: TextStyle(fontWeight: FontWeight.w700)),
              const Text('Updated 30 November 2026', style: TextStyle(fontSize: 12)),
              for (final section in privacySections) ...[
                const SizedBox(height: 16),
                Text(section.$1, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 5),
                Text(section.$2),
              ],
              const SizedBox(height: 12),
              TextButton(onPressed: () => openSupportLink('google-privacy'), child: const Text('Google Privacy Policy')),
              TextButton(onPressed: () => openSupportLink('google-partners'), child: const Text('Google partner data practices')),
              TextButton(onPressed: () => openSupportLink('email'), child: const Text('Contact AudioXpert')),
            ],
          )),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
        ));
      } else if (action == 'choices') {
        if (!Platform.isAndroid) return;
        setState(() => adsAllowed = false);
        final dismissed = Completer<void>();
        await ConsentForm.showPrivacyOptionsForm((error) {
          if (!dismissed.isCompleted) dismissed.complete();
        });
        await dismissed.future;
        await readAdConsent();
      } else if (action == 'about') {
        await showDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
          title: const Text('Soundboard X'),
          content: const Text('24 sound pads per bank. Import and play local audio. Tap to restart a sound; hold a pad to edit.'),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
        ));
      }
    } catch (_) {
      message('Could not open settings.');
      await readAdConsent();
    } finally {
      if (mounted) setState(() => editing = false);
    }
  }

  Future<void> initialize() async {
    try {
      prefs = await SharedPreferences.getInstance();
      final root = await getApplicationDocumentsDirectory();
      audioDirectory = await Directory('${root.path}/soundpad_audio').create(recursive: true);
      final bankData = prefs!.getString('soundpad_banks_v1');
      bool? storedMix;
      if (bankData != null) {
        final data = jsonDecode(bankData) as Map<String, dynamic>;
        factorySoundsInstalled = data['factorySoundsInstalled'] == true;
        storedMix = data['mix'] as bool?;
        final entries = data['banks'] as List<dynamic>;
        if (entries.isNotEmpty) {
          banks.clear();
          pads.clear();
          for (final entry in entries) {
            final item = Map<String, dynamic>.from(entry as Map);
            final bank = PadBank(item['id'] as int, item['name'] as String);
            banks.add(bank);
            final saved = item['pads'] as List<dynamic>;
            for (var slot = 0; slot < 24; slot++) {
              pads[bank.padKey(slot)] = slot < saved.length
                ? Pad.fromJson(Map<String, dynamic>.from(saved[slot] as Map))
                : Pad(padPalette[slot]);
            }
            if (nextBankId <= bank.id) nextBankId = bank.id + 1;
          }
          final next = data['nextId'] as int?;
          if (next != null && next > nextBankId) nextBankId = next;
          final selected = data['selected'] as int?;
          currentBankId = banks.any((bank) => bank.id == selected)
              ? selected! : banks.first.id;
        }
      } else {
        // Preserve existing installations: migrate the original board to Main.
        final raw = prefs!.getString('pads_v1');
        if (raw != null) {
          final saved = jsonDecode(raw) as List<dynamic>;
          for (var i = 0; i < 24 && i < saved.length; i++) {
            pads[i] = Pad.fromJson(Map<String, dynamic>.from(saved[i] as Map));
          }
        }
      }
      mix = storedMix ?? prefs!.getBool('mix') ?? false;
      if (!factorySoundsInstalled) {
        try {
          await installFactorySounds(select: bankData == null && prefs!.getString('pads_v1') == null);
        } catch (_) {
          // Keep the user's board usable even if there is not enough storage.
          if (mounted) message('Could not install the starter sounds.');
        }
      }
      if (mounted) setState(() => ready = true);
      await save();
    } catch (e) {
      if (mounted) message('Could not open saved sounds: $e');
    }
  }

  Future<void> installFactorySounds({required bool select}) async {
    final id = nextBankId;
    var name = 'Factory Sounds';
    var suffix = 2;
    while (banks.any((bank) => bank.name.toLowerCase() == name.toLowerCase())) {
      name = 'Factory Sounds ${suffix++}';
    }
    final bank = PadBank(id, name);
    final newPads = <int, Pad>{};
    final written = <String>[];
    try {
      for (var slot = 0; slot < 24; slot++) {
        final pad = Pad(padPalette[slot]);
        if (slot < factorySoundNames.length) {
          final filename = 'factory_v1_${id}_$slot.wav';
          written.add(filename);
          await File(pathFor(filename)).writeAsBytes(factorySoundWav(slot), flush: true);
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
      'banks': banks.map((bank) => {
        'id': bank.id,
        'name': bank.name,
        'pads': List.generate(24, (slot) => pads[bank.padKey(slot)]!.toJson()),
      }).toList(),
    };

  Future<void> save() {
    final encoded = jsonEncode(boardSnapshot());
    final mode = mix;
    saveQueue = saveQueue.catchError((Object _) {}).then((_) async {
      await prefs?.setString('soundpad_banks_v1', encoded);
      await prefs?.setBool('mix', mode);
    });
    return saveQueue;
  }

  // Backup contains only user-selected audio and the board state, not advertising data.
  Future<void> createBackup() async {
    try {
      await saveQueue;
      final names = pads.values.map((pad) => pad.file).whereType<String>().toSet().toList();
      final date = DateTime.now().toIso8601String().substring(0, 10);
      final exported = await _supportChannel.invokeMethod<bool>('backupCreate', {
        'name': 'SoundboardX_Backup_$date.zip',
        'root': audioDirectory!.path,
        'manifest': jsonEncode({
          'format': 'soundboard-x-backup',
          'schema': 1,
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

  bool validBackupName(String name) =>
      RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.-]{0,159}
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String pathFor(String filename) => '${audioDirectory!.path}/$filename';

  Future<void> deleteAudio(String? filename) async {
    if (filename == null) return;
    try {
      final f = File(pathFor(filename));
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> assign(int index) async {
    if (!ready || editing || stopping || busy.contains(index)) return;
    setState(() { editing = true; busy.add(index); });
    String? copied;
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.audio, allowMultiple: false);
      if (result == null || result.files.single.path == null) return;
      final picked = result.files.single;
      final ext = (picked.extension ?? 'audio').replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
      copied = 'pad_${index}_${DateTime.now().microsecondsSinceEpoch}.$ext';
      await File(picked.path!).copy(pathFor(copied));
      await playerFor(index).pause();
      final old = pads[index]!.file;
      loaded[index] = null;
      await playerFor(index).setFilePath(pathFor(copied));
      loaded[index] = copied;
      await playerFor(index).setLoopMode(pads[index]!.loop ? LoopMode.one : LoopMode.off);
      await playerFor(index).setVolume(pads[index]!.volume);
      final name = picked.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
      if (!mounted) return;
      setState(() {
        pads[index]!.file = copied;
        pads[index]!.name = name;
      });
      copied = null;
      await save();
      await deleteAudio(old);
    } catch (e) {
      loaded[index] = null;
      await deleteAudio(copied);
      message('Unable to import this audio file.');
    } finally {
      if (mounted) setState(() { editing = false; busy.remove(index); });
    }
  }

  // Keep loaded audio sources ready. Repeated taps only seek to zero.
  Future<void> halt(int index) async {
    final player = players[index];
    if (player != null && player.playing) await player.pause();
    if (mounted) setState(() => active.remove(index));
  }

  Future<void> enqueuePlayback(Future<void> Function() command) {
    playbackQueue = playbackQueue.catchError((Object _) {}).then((_) async {
      if (mounted) await command();
    });
    return playbackQueue;
  }

  Future<void> stopAll() async {
    if (stopping) return;
    stopEpoch++;
    setState(() { stopping = true; active.clear(); });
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

  Future<void> trigger(int index) async {
    if (!ready || stopping || editing) return;
    if (pads[index]!.file == null) {
      await assign(index);
      return;
    }
    final epoch = stopEpoch;
    setState(() => pending[index] = (pending[index] ?? 0) + 1);
    try {
      await enqueuePlayback(() async {
        if (epoch != stopEpoch || stopping) return;
        final pad = pads[index]!;
        final file = pad.file;
        if (file == null) return;
        final player = playerFor(index);
        if (!mix) {
          for (final other in players.keys.toList()) {
            if (other != index && players[other]!.playing) await halt(other);
          }
        }
        if (loaded[index] != file) {
          await player.setFilePath(pathFor(file));
          loaded[index] = file;
          await player.setLoopMode(pad.loop ? LoopMode.one : LoopMode.off);
          await player.setVolume(pad.volume);
        }
        if (epoch != stopEpoch || stopping || !mounted) return;
        await player.seek(Duration.zero);
        if (epoch != stopEpoch || stopping || !mounted) return;
        if (!player.playing) {
          unawaited(player.play().catchError((Object e) {
            if (mounted) {
              setState(() => active.remove(index));
              message('Unable to play sound.');
            }
          }));
        }
        if (mounted) setState(() => active.add(index));
      });
    } catch (_) {
      loaded[index] = null;
      message('Unable to play sound. Try replacing the file.');
    } finally {
      if (mounted) setState(() {
        final count = (pending[index] ?? 1) - 1;
        if (count <= 0) {
          pending.remove(index);
        } else {
          pending[index] = count;
        }
      });
    }
  }

  Future<void> edit(int index) async {
    if (!ready || editing || stopping || busy.contains(index) || pending.containsKey(index)) return;
    final pad = pads[index]!;
    final controller = TextEditingController(text: pad.name);
    var selected = pad.colorIndex;
    var loop = pad.loop;
    var volume = pad.volume;
    setState(() => editing = true);
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(builder: (context, update) {
        return SafeArea(child: Padding(
          padding: EdgeInsets.fromLTRB(24, 8, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
          child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Pad ${(index % 24 + 1).toString().padLeft(2, '0')}', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 16),
              TextField(controller: controller, decoration: const InputDecoration(labelText: 'Sound name'), maxLength: 36),
              const SizedBox(height: 8),
              const Text('Pad light colour'),
              const SizedBox(height: 12),
              Wrap(spacing: 12, runSpacing: 12, children: List.generate(colors.length, (i) =>
                InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: () => update(() => selected = i),
                  child: Container(width: 40, height: 40,
                    decoration: BoxDecoration(color: colors[i], shape: BoxShape.circle),
                    child: selected == i ? const Icon(Icons.check, color: Color(0xff404653)) : null),
                ),
              )),
              const SizedBox(height: 14),
              Row(children: [
                const Expanded(child: Text('Pad volume')),
                Text('${(volume * 100).round()}%'),
              ]),
              Slider(value: volume, min: 0, max: 1,
                onChanged: (value) => update(() => volume = value)),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Loop playback'),
                value: loop, onChanged: (value) => update(() => loop = value)),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context, 'replace'), child: Text(pad.file == null ? 'Add audio' : 'Replace audio'))),
                const SizedBox(width: 12),
                Expanded(child: FilledButton(onPressed: () => Navigator.pop(context, 'save'), child: const Text('Save'))),
              ]),
              if (pad.file != null)
                Center(child: TextButton(onPressed: () => Navigator.pop(context, 'remove'), child: const Text('Remove audio'))),
            ],
          )),
        ));
      }),
    );
    final name = controller.text.trim();
    controller.dispose();
    if (!mounted) return;
    if (action == 'replace') {
      setState(() => editing = false);
      await assign(index);
    } else if (action == 'save') {
      setState(() {
        pad.name = name;
        pad.colorIndex = selected;
        pad.loop = loop;
        pad.volume = volume;
      });
      try {
        await playerFor(index).setLoopMode(loop ? LoopMode.one : LoopMode.off);
        await playerFor(index).setVolume(volume);
        await save();
      } catch (_) { message('Could not save pad settings.'); }
      finally { if (mounted) setState(() => editing = false); }
    } else if (action == 'remove') {
      try {
        await halt(index);
        await playerFor(index).stop();
        loaded[index] = null;
        final old = pad.file;
        if (!mounted) return;
        setState(() { pad.file = null; pad.name = ''; pad.loop = false; pad.volume = 1.0; });
        await save();
        await deleteAudio(old);
      } catch (_) { message('Could not remove sound.'); }
      finally { if (mounted) setState(() => editing = false); }
    } else {
      setState(() => editing = false);
    }
  }

  Future<void> selectBank(int id) async {
    if (!ready || editing || stopping || !banks.any((bank) => bank.id == id)) return;
    setState(() => currentBankId = id);
    try { await save(); } catch (_) { message('Could not save bank selection.'); }
  }

  Future<void> stepBank(int direction) async {
    if (!ready || editing || stopping || banks.length < 2) return;
    final next = (bankIndex + direction + banks.length) % banks.length;
    await selectBank(banks[next].id);
  }

  Future<String?> askBankName({String initial = ''}) async {
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(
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
    setState(() => editing = true);
    try {
      final action = await showModalBottomSheet<String>(
        context: context, showDragHandle: true, isScrollControlled: true,
        builder: (sheetContext) => SafeArea(child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * .64,
          child: Column(children: [
            const Padding(padding: EdgeInsets.all(12),
              child: Text('PAD BANKS', style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 1.5))),
            Expanded(child: ListView.builder(
              itemCount: banks.length,
              itemBuilder: (context, i) {
                final bank = banks[i];
                final count = List.generate(24, (slot) => pads[bank.padKey(slot)]!)
                    .where((pad) => pad.file != null).length;
                return ListTile(
                  leading: Icon(bank.id == currentBankId ? Icons.radio_button_checked : Icons.radio_button_off),
                  title: Text(bank.name),
                  subtitle: Text('$count / 24 sounds'),
                  onTap: () => Navigator.pop(sheetContext, 'select:${bank.id}'),
                );
              },
            )),
            const Divider(height: 1),
            ListTile(leading: const Icon(Icons.add), title: const Text('Add bank'),
              onTap: () => Navigator.pop(sheetContext, 'add')),
            ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Rename current bank'),
              onTap: () => Navigator.pop(sheetContext, 'rename')),
            ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Delete current bank'),
              enabled: banks.length > 1,
              onTap: banks.length > 1 ? () => Navigator.pop(sheetContext, 'delete') : null),
          ]),
        )),
      );
      if (!mounted || action == null) return;
      if (action.startsWith('select:')) {
        final id = int.parse(action.substring(7));
        if (banks.any((bank) => bank.id == id)) setState(() => currentBankId = id);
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
            for (var slot = 0; slot < 24; slot++) {
              pads[bank.padKey(slot)] = Pad(padPalette[slot]);
            }
            currentBankId = bank.id;
          } else {
            currentBank.name = name;
          }
        });
      } else if (action == 'delete' && banks.length > 1) {
        final bank = currentBank;
        final confirm = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text('Delete ${bank.name}?'),
            content: const Text('All 24 pad assignments in this bank will be removed. Other banks will not change.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
            ],
          ),
        );
        if (!mounted || confirm != true) return;
        final files = <String>[];
        await enqueuePlayback(() async {
          for (var slot = 0; slot < 24; slot++) {
            final index = bank.padKey(slot);
            final file = pads[index]?.file;
            if (file != null) files.add(file);
            await halt(index);
            await playerSubscriptions.remove(index)?.cancel();
            await players.remove(index)?.dispose();
            loaded.remove(index);
            pending.remove(index);
            active.remove(index);
          }
          if (!mounted) return;
          setState(() {
            banks.remove(bank);
            for (var slot = 0; slot < 24; slot++) {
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
      message('Could not complete bank changes.');
    } finally {
      if (mounted) setState(() => editing = false);
    }
  }

  Widget bankKey(IconData icon, String label, VoidCallback? onTap) {
    return _PhysicalBankKey(icon: icon, label: label, onTap: onTap);
  }

  Widget bankPanel() {
    final enabled = ready && !editing && !stopping;
    return Padding(
      padding: const EdgeInsets.fromLTRB(5, 0, 5, 8),
      child: Row(children: [
        bankKey(Icons.chevron_left, 'Previous bank',
          enabled && banks.length > 1 ? () => stepBank(-1) : null),
        const SizedBox(width: 6),
        Expanded(child: GestureDetector(
          onTap: enabled ? manageBanks : null,
          onLongPress: enabled ? manageBanks : null,
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: const Color(0xffa8a2c0), width: 1.1),
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                colors: [Color.lerp(_headerTint, const Color(0xff89849e), .22)!,
                  Color.lerp(_headerTint, const Color(0xfff5f6fb), .64)!,
                  Color.lerp(_headerTint, const Color(0xfff5f6fb), .46)!],
                stops: const [0, .48, 1]),
              boxShadow: const [BoxShadow(color: Color(0x80ffffff),
                offset: Offset(0, 1), blurRadius: 0)],
            ),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text('BANK ${(bankIndex + 1).toString().padLeft(2, '0')} / ${banks.length.toString().padLeft(2, '0')}',
                maxLines: 1, style: const TextStyle(fontSize: 9, height: 1.1,
                  fontWeight: FontWeight.w600, letterSpacing: .7, color: _headerInk)),
              const SizedBox(height: 2),
              Text(currentBank.name.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.1,
                  fontWeight: FontWeight.w700, color: _headerInk)),
            ]),
          ),
        )),
        const SizedBox(width: 6),
        bankKey(Icons.chevron_right, 'Next bank',
          enabled && banks.length > 1 ? () => stepBank(1) : null),
      ]),
    );
  }

  @override
  void dispose() {
    for (final sub in playerSubscriptions.values) { unawaited(sub.cancel()); }
    for (final player in players.values) { unawaited(player.dispose()); }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        top: true,
        bottom: true,
        maintainBottomViewPadding: true,
        minimum: const EdgeInsets.all(6),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Container(
          padding: const EdgeInsets.fromLTRB(7, 4, 7, 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            gradient: const LinearGradient(
              begin: Alignment.topLeft, end: Alignment.bottomRight,
              colors: [Color(0xfff7f8fc), Color(0xffdce1ec), Color(0xfff0f2f8)]),
            border: Border.all(color: Colors.white, width: 1.8),
            boxShadow: const [
              BoxShadow(color: Color(0xffaeb7c9), offset: Offset(0, 4), blurRadius: 12),
              BoxShadow(color: Colors.white, offset: Offset(0, -2), blurRadius: 5),
            ],
          ),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(9, 7, 5, 9),
              child: Row(children: [
                const SizedBox(width: 25, height: 19, child: CustomPaint(painter: _HeaderMark())),
                const SizedBox(width: 8),
                Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('SOUNDBOARD X',
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xff363e50),
                    fontSize: 19, fontWeight: FontWeight.w800,
                    fontStyle: FontStyle.italic, letterSpacing: 1.7)))),
                const SizedBox(width: 8),
                _UtilityKey(
                  text: 'STOP',
                  label: 'Stop all sounds',
                  onTap: ready && !stopping ? stopAll : null,
                ),
                const SizedBox(width: 4),
                _UtilityKey(
                  text: 'SET',
                  label: 'Setup',
                  onTap: ready && !editing && !stopping ? openSetup : null,
                ),
              ]),
            ),
            bankPanel(),
            Expanded(child: LayoutBuilder(builder: (context, size) {
              const gap = 4.0;
              const inset = 5.0;
              const border = 1.4;
              const frameSpace = 2 * (inset + border);
              final widthSide = (size.maxWidth - frameSpace - 3 * gap) / 4;
              final heightSide = (size.maxHeight - frameSpace - 5 * gap) / 6;
              final side = (widthSide < heightSide ? widthSide : heightSide)
                  .clamp(1.0, double.infinity).toDouble();
              final gridWidth = 4 * side + 3 * gap;
              final gridHeight = 6 * side + 5 * gap;
              // Keep every inter-pad gap identical, regardless of screen ratio.
              return Align(
                alignment: Alignment.topCenter,
                child: Container(
                  width: gridWidth + frameSpace,
                  height: gridHeight + frameSpace,
                  padding: const EdgeInsets.all(inset),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(19),
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft, end: Alignment.bottomRight,
                      colors: [Color(0xffd1d7e4), Color(0xffe9edf5), Color(0xffcdd4e2)]),
                    border: Border.all(color: Colors.white.withValues(alpha: .92), width: border),
                  ),
                  child: !ready ? const Center(child: CircularProgressIndicator()) :
                    GridView.builder(
                      padding: EdgeInsets.zero,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: 24,
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 4, crossAxisSpacing: gap,
                        mainAxisSpacing: gap, childAspectRatio: 1,
                      ),
                      itemBuilder: (context, i) {
                        final index = currentBank.padKey(i);
                        return FrostPad(
                          key: ValueKey(index),
                          number: i + 1, pad: pads[index]!,
                          lit: !stopping && (active.contains(index) || pending.containsKey(index)),
                          playing: !stopping && players[index]?.playing == true &&
                              players[index]?.processingState != ProcessingState.completed,
                          onTap: () => trigger(index), onHold: () => edit(index),
                        );
                      },
                    ),
                ),
              );
            })),
            if (adsAllowed) const _BankBannerPlacement(),
          ]),
        ),
        ),
      ),
    );
  }
}

// The same banner stays mounted while the selected bank changes.
class _BankBannerPlacement extends StatelessWidget {
  const _BankBannerPlacement();

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 18),
      child: LayoutBuilder(builder: (context, constraints) {
        final width = constraints.maxWidth.floor();
        if (width < 200) return const SizedBox.shrink();
        return _TestBankBanner(key: ValueKey(width), availableWidth: width);
      }),
    );
  }
}

class _TestBankBanner extends StatefulWidget {
  const _TestBankBanner({super.key, required this.availableWidth});
  final int availableWidth;

  @override
  State<_TestBankBanner> createState() => _TestBankBannerState();
}

class _TestBankBannerState extends State<_TestBankBanner> {
  // Google sample IDs: these request test creatives, never production ads.
  static const _fixedTestId = 'ca-app-pub-3940256099942544/6300978111';
  static const _adaptiveTestId = 'ca-app-pub-3940256099942544/9214589741';
  BannerAd? _banner;
  AdSize? _size;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await MobileAds.instance.initialize();
      if (!mounted) return;
      final fixed = widget.availableWidth >= AdSize.banner.width;
      final AdSize? size = fixed ? AdSize.banner :
          await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(widget.availableWidth);
      if (!mounted || size == null) return;
      setState(() => _size = size);
      final banner = BannerAd(
        adUnitId: fixed ? _fixedTestId : _adaptiveTestId,
        size: size,
        request: const AdRequest(),
        listener: BannerAdListener(
          onAdLoaded: (ad) {
            if (!mounted || !identical(_banner, ad)) return;
            setState(() => _loaded = true);
          },
          onAdFailedToLoad: (ad, error) {
            if (identical(_banner, ad)) {
              _banner = null;
              if (mounted) setState(() => _loaded = false);
              unawaited(ad.dispose());
            }
          },
        ),
      );
      _banner = banner;
      await banner.load();
    } catch (_) {
      final banner = _banner;
      _banner = null;
      if (banner != null) await banner.dispose();
      if (mounted) setState(() => _loaded = false);
    }
  }

  @override
  void dispose() {
    final banner = _banner;
    _banner = null;
    if (banner != null) unawaited(banner.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final banner = _banner;
    final size = _size;
    return SizedBox(
      height: (size?.height ?? 50).toDouble(),
      child: Center(
        child: _loaded && banner != null && size != null
          ? SizedBox(
              width: size.width.toDouble(), height: size.height.toDouble(),
              child: AdWidget(ad: banner),
            )
          : const SizedBox.shrink(),
      ),
    );
  }
}

class FrostPad extends StatefulWidget {
  const FrostPad({super.key, required this.number, required this.pad,
    required this.lit, required this.playing, required this.onTap, required this.onHold});
  final int number;
  final Pad pad;
  final bool lit;
  final bool playing;
  final VoidCallback onTap;
  final VoidCallback onHold;
  @override
  State<FrostPad> createState() => _FrostPadState();
}

class _FrostPadState extends State<FrostPad> with SingleTickerProviderStateMixin {
  bool pressed = false;
  late final AnimationController pulse;
  bool reduceMotion = false;

  @override
  void initState() {
    super.initState();
    pulse = AnimationController(vsync: this,
      duration: const Duration(milliseconds: 850), value: 1);
  }

  void syncPulse() {
    if (widget.playing && !reduceMotion) {
      if (!pulse.isAnimating) pulse.repeat(reverse: true);
    } else {
      pulse.stop();
      pulse.value = 1;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    reduceMotion = MediaQuery.disableAnimationsOf(context);
    syncPulse();
  }

  @override
  void didUpdateWidget(covariant FrostPad oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playing != widget.playing) syncPulse();
  }

  @override
  void dispose() {
    pulse.dispose();
    super.dispose();
  }

  void setPressed(bool value) {
    if (mounted && pressed != value) setState(() => pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final pad = widget.pad;
    final lit = widget.lit || pressed;
    const labelColor = Color(0xff29313e);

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
              return ClipRect(
                child: CustomPaint(
                  painter: _PhysicalPadPainter(
                    light: colors[pad.colorIndex],
                    tint: idleColors[pad.colorIndex],
                    lit: lit,
                    travel: travel,
                    pulse: widget.playing && !pressed && !reduceMotion ? pulse : null,
                  ),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(7, 6 + 3 * travel, 7, 6),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('P${widget.number.toString().padLeft(2, '0')}',
                              maxLines: 1,
                              style: const TextStyle(fontFamily: 'Roboto', fontSize: 9,
                                height: 1.1, letterSpacing: .45,
                                fontWeight: FontWeight.w600, color: labelColor)),
                            if (pad.file != null) ...[
                              const SizedBox(height: 3),
                              _SlidingPadLabel(
                                text: (pad.name.isEmpty ? 'Audio' : pad.name).toUpperCase(),
                                style: const TextStyle(fontFamily: 'Roboto', fontSize: 10,
                                  height: 1.15, letterSpacing: .15, color: labelColor,
                                  fontWeight: FontWeight.w400, fontStyle: FontStyle.italic),
                              ),
                            ],
                          ],
                        ),
                        if (pad.loop)
                          const Align(alignment: Alignment.bottomRight,
                            child: Icon(Icons.repeat, size: 10, color: labelColor)),
                      ],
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
  const _UtilityKey({required this.text, required this.label, this.onTap});
  final String text;
  final String label;
  final VoidCallback? onTap;

  @override
  State<_UtilityKey> createState() => _UtilityKeyState();
}

class _UtilityKeyState extends State<_UtilityKey> {
  bool pressed = false;

  void setPressed(bool value) {
    if (mounted && pressed != value) setState(() => pressed = value);
  }

  @override
  void didUpdateWidget(covariant _UtilityKey oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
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
          width: 48,
          height: 44,
          child: Center(
            child: SizedBox(
              width: 43,
              height: 25,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: pressed ? 1.0 : 0.0),
                duration: Duration(milliseconds: pressed ? 35 : 90),
                curve: Curves.easeOut,
                builder: (context, travel, _) => Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xff9690a8),
                          borderRadius: BorderRadius.circular(3),
                          border: Border.all(color: const Color(0xff81758f), width: .7),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 1,
                      right: 1,
                      top: 1 + 3 * travel,
                      height: 21,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(2.5),
                          color: enabled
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
                            child: Center(
                              child: Text(
                                widget.text,
                                maxLines: 1,
                                textScaler: TextScaler.noScaling,
                                style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: .25,
                                  color: enabled
                                      ? Color.lerp(const Color(0xffd9c7ff), const Color(0xfff4dfff), travel)
                                      : const Color(0xffa6a0b2),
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

class _PhysicalBankKey extends StatefulWidget {
  const _PhysicalBankKey({required this.icon, required this.label, this.onTap, this.size = 44, this.faceSize});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final double size;
  final double? faceSize;

  @override
  State<_PhysicalBankKey> createState() => _PhysicalBankKeyState();
}

class _PhysicalBankKeyState extends State<_PhysicalBankKey> {
  bool pressed = false;

  void setPressed(bool value) {
    if (mounted && pressed != value) setState(() => pressed = value);
  }

  @override
  void didUpdateWidget(covariant _PhysicalBankKey oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setPressed(true) : null,
        onTapUp: enabled ? (_) => setPressed(false) : null,
        onTapCancel: enabled ? () => setPressed(false) : null,
        onTap: widget.onTap,
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: Center(child: SizedBox(
            width: widget.faceSize ?? widget.size,
            height: widget.faceSize ?? widget.size,
            child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: pressed ? 1.0 : 0.0),
            duration: Duration(milliseconds: pressed ? 32 : 85),
            curve: Curves.easeOut,
            builder: (context, travel, child) => ClipRect(
              child: CustomPaint(
                painter: _PhysicalPadPainter(
                  light: _headerLight,
                  tint: _headerTint,
                  lit: enabled && pressed,
                  travel: travel,
                ),
                child: Transform.translate(
                  offset: Offset(0, -1.65 + 3.0 * travel),
                  child: Center(child: child),
                ),
              ),
            ),
            child: Icon(widget.icon, size: widget.faceSize == null ? 23 : 17, color: enabled
              ? _headerInk : _headerDisabledInk),
          ),
          )),
        ),
      ),
    );
  }
}

class _PhysicalPadPainter extends CustomPainter {
  _PhysicalPadPainter({
    required this.light, required this.tint,
    required this.lit, required this.travel, this.pulse,
  }) : super(repaint: pulse);
  final Color light;
  final Color tint;
  final bool lit;
  final double travel;
  final Animation<double>? pulse;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 12 || size.height < 12) return;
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

    // One continuous frosted surface. RGB is blended into the silicone
    // across the full face, with no radial spotlight or separate center shape.
    const milk = Color(0xfff5f6fb);
    // A soft 1.7 second breathing cycle changes only the internal LED
    // intensity. A pressed key stays at full intensity for clear feedback.
    final intensity = Curves.easeInOut.transform(pulse?.value ?? 1.0);
    final idleEdge = Color.lerp(tint, milk, .46)!;
    final idleCenter = Color.lerp(tint, milk, .72)!;
    final level = .48 + .52 * intensity;
    final edgeColor = lit ? Color.lerp(idleEdge, Color.lerp(light, milk, .34)!, level)!
        : idleEdge;
    final centerColor = lit ? Color.lerp(idleCenter, Color.lerp(light, milk, .66)!, level)!
        : idleCenter;
    final transition = Color.lerp(edgeColor, centerColor, .72)!;
    canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [edgeColor, transition, centerColor, transition, edgeColor],
      stops: const [0, .19, .50, .81, 1],
    ).createShader(faceRect));

    // Subtle lateral diffusion gently blends the side edges into the
    // same material. Continuous gradients avoid concentric bands.
    canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
      begin: Alignment.centerLeft, end: Alignment.centerRight,
      colors: [edgeColor.withValues(alpha: .26),
        edgeColor.withValues(alpha: .06),
        edgeColor.withValues(alpha: 0),
        edgeColor.withValues(alpha: .06),
        edgeColor.withValues(alpha: .26)],
      stops: const [0, .23, .50, .77, 1],
    ).createShader(faceRect));
    // Soft, broad reflection through the silicone surface, with no halo.
    canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
      begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Colors.white.withValues(alpha: .13),
        Colors.white.withValues(alpha: .03),
        const Color(0xff293449).withValues(alpha: lit ? .025 : .05)],
      stops: const [0, .48, 1],
    ).createShader(faceRect));

    // Subtle inset shading follows actual travel of the cap.
    if (travel > 0) {
      canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
        begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [const Color(0xff344052).withValues(alpha: .13 * travel),
          const Color(0xff344052).withValues(alpha: 0)],
        stops: const [0, .28],
      ).createShader(faceRect));
    }

    final edge = face.deflate(.8);
    canvas.drawRRect(edge, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8
      ..shader = LinearGradient(
        begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Colors.white.withValues(alpha: .80),
          Colors.white.withValues(alpha: .18),
          Color.lerp(edgeColor, const Color(0xff77818e), .26)!],
      ).createShader(faceRect));
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PhysicalPadPainter old) =>
      old.light != light || old.tint != tint || old.lit != lit || old.travel != travel || old.pulse != pulse;
}

// Animate only overflowing labels. Text is clipped to its own pad.
class _SlidingPadLabel extends StatelessWidget {
  const _SlidingPadLabel({required this.text, required this.style});
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      final height = painter.height;
      painter.dispose();
      final overflow = width - constraints.maxWidth;
      if (overflow <= .5 || MediaQuery.disableAnimationsOf(context)) {
        return Text(text, style: style, maxLines: 1,
          softWrap: false, overflow: TextOverflow.ellipsis);
      }
      return _MovingLabel(
        text: text, style: style, textWidth: width,
        height: height, overflow: overflow,
      );
    });
  }
}

class _MovingLabel extends StatefulWidget {
  const _MovingLabel({required this.text, required this.style,
    required this.textWidth, required this.height, required this.overflow});
  final String text;
  final TextStyle style;
  final double textWidth;
  final double height;
  final double overflow;

  @override
  State<_MovingLabel> createState() => _MovingLabelState();
}

class _MovingLabelState extends State<_MovingLabel>
    with SingleTickerProviderStateMixin {
  late final AnimationController controller;
  double get travelMs => (widget.overflow / 23 * 1000).clamp(450.0, 180000.0).toDouble();
  double get cycleMs => 2000 + travelMs * 2;

  @override
  void initState() {
    super.initState();
    controller = AnimationController(vsync: this);
    restart();
  }

  void restart() {
    controller.duration = Duration(milliseconds: cycleMs.round());
    controller.value = 0;
    controller.repeat();
  }

  @override
  void didUpdateWidget(covariant _MovingLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        (oldWidget.overflow - widget.overflow).abs() > .5) restart();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: widget.text,
      child: ExcludeSemantics(
        child: SizedBox(
          height: widget.height,
          width: double.infinity,
          child: ClipRect(
            child: AnimatedBuilder(
              animation: controller,
              child: Text(widget.text, style: widget.style,
                maxLines: 1, softWrap: false),
              builder: (context, child) {
                final t = controller.value * cycleMs;
                final double fraction;
                if (t < 1000) {
                  fraction = 0;
                } else if (t < 1000 + travelMs) {
                  fraction = (t - 1000) / travelMs;
                } else if (t < 2000 + travelMs) {
                  fraction = 1;
                } else {
                  fraction = 1 - (t - 2000 - travelMs) / travelMs;
                }
                return Stack(clipBehavior: Clip.hardEdge, children: [
                  Positioned(
                    left: -widget.overflow * fraction.clamp(0.0, 1.0).toDouble(),
                    top: 0,
                    width: widget.textWidth + 1,
                    child: child!,
                  ),
                ]);
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _HeaderMark extends CustomPainter {
  const _HeaderMark();
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..shader = const LinearGradient(
      colors: [Color(0xffbd82ef), Color(0xff777af7)],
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
  bool shouldRepaint(covariant _HeaderMark old) => false;
}
).hasMatch(name) && !name.contains('..');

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
          manifest['format'] != 'soundboard-x-backup' || manifest['schema'] != 1) {
        throw const FormatException('Not a supported Soundboard X backup.');
      }
      final board = manifest['board'];
      if (board is! Map<String, dynamic>) throw const FormatException('Missing board settings.');
      final entries = board['banks'];
      if (entries is! List || entries.isEmpty || entries.length > 256 ||
          board['mix'] is! bool || board['factorySoundsInstalled'] is! bool) {
        throw const FormatException('Invalid bank settings.');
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
            !names.add(name.toLowerCase()) || list is! List || list.length != 24) {
          throw const FormatException('Invalid bank or pad count.');
        }
        if (id > largestId) largestId = id;
        final bank = PadBank(id, name);
        incomingBanks.add(bank);
        for (var slot = 0; slot < 24; slot++) {
          final item = list[slot];
          if (item is! Map<String, dynamic>) throw const FormatException('Invalid pad.');
          final file = item['file'];
          final color = item['color'];
          final volume = item['volume'];
          final title = item['name'];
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
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Restore backup?'),
          content: Text('This backup contains ${incomingBanks.length} banks and ${files.length} sounds. '
            'Restoring replaces your current banks, audio copies and settings. '
            'Create a backup first if you want to keep them.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Restore')),
          ],
        ),
      );
      if (confirm != true || !mounted) return;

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
      busy.clear();
      await saveQueue;
      final oldFiles = pads.values.map((pad) => pad.file).whereType<String>().toSet();
      final restored = jsonEncode({
        'selected': selected,
        'nextId': nextId,
        'factorySoundsInstalled': board['factorySoundsInstalled'],
        'mix': board['mix'],
        'banks': incomingBanks.map((bank) => {
          'id': bank.id,
          'name': bank.name,
          'pads': List.generate(24, (slot) => incomingPads[bank.padKey(slot)]!.toJson()),
        }).toList(),
      });
      if (!mounted) return;
      final saved = await prefs!.setString('soundpad_banks_v1', restored);
      if (!saved) throw StateError('Unable to save restored settings.');
      committed = true;
      if (mounted) {
        setState(() {
          banks..clear()..addAll(incomingBanks);
          pads..clear()..addAll(incomingPads);
          currentBankId = selected;
          nextBankId = nextId;
          mix = board['mix'] as bool;
          factorySoundsInstalled = board['factorySoundsInstalled'] as bool;
        });
      }
      for (final file in oldFiles) {
        if (!newFiles.contains(file)) await deleteAudio(file);
      }
      message('Backup restored successfully.');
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

  Future<void> deleteAudio(String? filename) async {
    if (filename == null) return;
    try {
      final f = File(pathFor(filename));
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> assign(int index) async {
    if (!ready || editing || stopping || busy.contains(index)) return;
    setState(() { editing = true; busy.add(index); });
    String? copied;
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.audio, allowMultiple: false);
      if (result == null || result.files.single.path == null) return;
      final picked = result.files.single;
      final ext = (picked.extension ?? 'audio').replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
      copied = 'pad_${index}_${DateTime.now().microsecondsSinceEpoch}.$ext';
      await File(picked.path!).copy(pathFor(copied));
      await playerFor(index).pause();
      final old = pads[index]!.file;
      loaded[index] = null;
      await playerFor(index).setFilePath(pathFor(copied));
      loaded[index] = copied;
      await playerFor(index).setLoopMode(pads[index]!.loop ? LoopMode.one : LoopMode.off);
      await playerFor(index).setVolume(pads[index]!.volume);
      final name = picked.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
      if (!mounted) return;
      setState(() {
        pads[index]!.file = copied;
        pads[index]!.name = name;
      });
      copied = null;
      await save();
      await deleteAudio(old);
    } catch (e) {
      loaded[index] = null;
      await deleteAudio(copied);
      message('Unable to import this audio file.');
    } finally {
      if (mounted) setState(() { editing = false; busy.remove(index); });
    }
  }

  // Keep loaded audio sources ready. Repeated taps only seek to zero.
  Future<void> halt(int index) async {
    final player = players[index];
    if (player != null && player.playing) await player.pause();
    if (mounted) setState(() => active.remove(index));
  }

  Future<void> enqueuePlayback(Future<void> Function() command) {
    playbackQueue = playbackQueue.catchError((Object _) {}).then((_) async {
      if (mounted) await command();
    });
    return playbackQueue;
  }

  Future<void> stopAll() async {
    if (stopping) return;
    stopEpoch++;
    setState(() { stopping = true; active.clear(); });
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

  Future<void> trigger(int index) async {
    if (!ready || stopping || editing) return;
    if (pads[index]!.file == null) {
      await assign(index);
      return;
    }
    final epoch = stopEpoch;
    setState(() => pending[index] = (pending[index] ?? 0) + 1);
    try {
      await enqueuePlayback(() async {
        if (epoch != stopEpoch || stopping) return;
        final pad = pads[index]!;
        final file = pad.file;
        if (file == null) return;
        final player = playerFor(index);
        if (!mix) {
          for (final other in players.keys.toList()) {
            if (other != index && players[other]!.playing) await halt(other);
          }
        }
        if (loaded[index] != file) {
          await player.setFilePath(pathFor(file));
          loaded[index] = file;
          await player.setLoopMode(pad.loop ? LoopMode.one : LoopMode.off);
          await player.setVolume(pad.volume);
        }
        if (epoch != stopEpoch || stopping || !mounted) return;
        await player.seek(Duration.zero);
        if (epoch != stopEpoch || stopping || !mounted) return;
        if (!player.playing) {
          unawaited(player.play().catchError((Object e) {
            if (mounted) {
              setState(() => active.remove(index));
              message('Unable to play sound.');
            }
          }));
        }
        if (mounted) setState(() => active.add(index));
      });
    } catch (_) {
      loaded[index] = null;
      message('Unable to play sound. Try replacing the file.');
    } finally {
      if (mounted) setState(() {
        final count = (pending[index] ?? 1) - 1;
        if (count <= 0) {
          pending.remove(index);
        } else {
          pending[index] = count;
        }
      });
    }
  }

  Future<void> edit(int index) async {
    if (!ready || editing || stopping || busy.contains(index) || pending.containsKey(index)) return;
    final pad = pads[index]!;
    final controller = TextEditingController(text: pad.name);
    var selected = pad.colorIndex;
    var loop = pad.loop;
    var volume = pad.volume;
    setState(() => editing = true);
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(builder: (context, update) {
        return SafeArea(child: Padding(
          padding: EdgeInsets.fromLTRB(24, 8, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
          child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Pad ${(index % 24 + 1).toString().padLeft(2, '0')}', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 16),
              TextField(controller: controller, decoration: const InputDecoration(labelText: 'Sound name'), maxLength: 36),
              const SizedBox(height: 8),
              const Text('Pad light colour'),
              const SizedBox(height: 12),
              Wrap(spacing: 12, runSpacing: 12, children: List.generate(colors.length, (i) =>
                InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: () => update(() => selected = i),
                  child: Container(width: 40, height: 40,
                    decoration: BoxDecoration(color: colors[i], shape: BoxShape.circle),
                    child: selected == i ? const Icon(Icons.check, color: Color(0xff404653)) : null),
                ),
              )),
              const SizedBox(height: 14),
              Row(children: [
                const Expanded(child: Text('Pad volume')),
                Text('${(volume * 100).round()}%'),
              ]),
              Slider(value: volume, min: 0, max: 1,
                onChanged: (value) => update(() => volume = value)),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Loop playback'),
                value: loop, onChanged: (value) => update(() => loop = value)),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context, 'replace'), child: Text(pad.file == null ? 'Add audio' : 'Replace audio'))),
                const SizedBox(width: 12),
                Expanded(child: FilledButton(onPressed: () => Navigator.pop(context, 'save'), child: const Text('Save'))),
              ]),
              if (pad.file != null)
                Center(child: TextButton(onPressed: () => Navigator.pop(context, 'remove'), child: const Text('Remove audio'))),
            ],
          )),
        ));
      }),
    );
    final name = controller.text.trim();
    controller.dispose();
    if (!mounted) return;
    if (action == 'replace') {
      setState(() => editing = false);
      await assign(index);
    } else if (action == 'save') {
      setState(() {
        pad.name = name;
        pad.colorIndex = selected;
        pad.loop = loop;
        pad.volume = volume;
      });
      try {
        await playerFor(index).setLoopMode(loop ? LoopMode.one : LoopMode.off);
        await playerFor(index).setVolume(volume);
        await save();
      } catch (_) { message('Could not save pad settings.'); }
      finally { if (mounted) setState(() => editing = false); }
    } else if (action == 'remove') {
      try {
        await halt(index);
        await playerFor(index).stop();
        loaded[index] = null;
        final old = pad.file;
        if (!mounted) return;
        setState(() { pad.file = null; pad.name = ''; pad.loop = false; pad.volume = 1.0; });
        await save();
        await deleteAudio(old);
      } catch (_) { message('Could not remove sound.'); }
      finally { if (mounted) setState(() => editing = false); }
    } else {
      setState(() => editing = false);
    }
  }

  Future<void> selectBank(int id) async {
    if (!ready || editing || stopping || !banks.any((bank) => bank.id == id)) return;
    setState(() => currentBankId = id);
    try { await save(); } catch (_) { message('Could not save bank selection.'); }
  }

  Future<void> stepBank(int direction) async {
    if (!ready || editing || stopping || banks.length < 2) return;
    final next = (bankIndex + direction + banks.length) % banks.length;
    await selectBank(banks[next].id);
  }

  Future<String?> askBankName({String initial = ''}) async {
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(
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
    setState(() => editing = true);
    try {
      final action = await showModalBottomSheet<String>(
        context: context, showDragHandle: true, isScrollControlled: true,
        builder: (sheetContext) => SafeArea(child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * .64,
          child: Column(children: [
            const Padding(padding: EdgeInsets.all(12),
              child: Text('PAD BANKS', style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: 1.5))),
            Expanded(child: ListView.builder(
              itemCount: banks.length,
              itemBuilder: (context, i) {
                final bank = banks[i];
                final count = List.generate(24, (slot) => pads[bank.padKey(slot)]!)
                    .where((pad) => pad.file != null).length;
                return ListTile(
                  leading: Icon(bank.id == currentBankId ? Icons.radio_button_checked : Icons.radio_button_off),
                  title: Text(bank.name),
                  subtitle: Text('$count / 24 sounds'),
                  onTap: () => Navigator.pop(sheetContext, 'select:${bank.id}'),
                );
              },
            )),
            const Divider(height: 1),
            ListTile(leading: const Icon(Icons.add), title: const Text('Add bank'),
              onTap: () => Navigator.pop(sheetContext, 'add')),
            ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Rename current bank'),
              onTap: () => Navigator.pop(sheetContext, 'rename')),
            ListTile(leading: const Icon(Icons.delete_outline), title: const Text('Delete current bank'),
              enabled: banks.length > 1,
              onTap: banks.length > 1 ? () => Navigator.pop(sheetContext, 'delete') : null),
          ]),
        )),
      );
      if (!mounted || action == null) return;
      if (action.startsWith('select:')) {
        final id = int.parse(action.substring(7));
        if (banks.any((bank) => bank.id == id)) setState(() => currentBankId = id);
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
            for (var slot = 0; slot < 24; slot++) {
              pads[bank.padKey(slot)] = Pad(padPalette[slot]);
            }
            currentBankId = bank.id;
          } else {
            currentBank.name = name;
          }
        });
      } else if (action == 'delete' && banks.length > 1) {
        final bank = currentBank;
        final confirm = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text('Delete ${bank.name}?'),
            content: const Text('All 24 pad assignments in this bank will be removed. Other banks will not change.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
            ],
          ),
        );
        if (!mounted || confirm != true) return;
        final files = <String>[];
        await enqueuePlayback(() async {
          for (var slot = 0; slot < 24; slot++) {
            final index = bank.padKey(slot);
            final file = pads[index]?.file;
            if (file != null) files.add(file);
            await halt(index);
            await playerSubscriptions.remove(index)?.cancel();
            await players.remove(index)?.dispose();
            loaded.remove(index);
            pending.remove(index);
            active.remove(index);
          }
          if (!mounted) return;
          setState(() {
            banks.remove(bank);
            for (var slot = 0; slot < 24; slot++) {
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
      message('Could not complete bank changes.');
    } finally {
      if (mounted) setState(() => editing = false);
    }
  }

  Widget bankKey(IconData icon, String label, VoidCallback? onTap) {
    return _PhysicalBankKey(icon: icon, label: label, onTap: onTap);
  }

  Widget bankPanel() {
    final enabled = ready && !editing && !stopping;
    return Padding(
      padding: const EdgeInsets.fromLTRB(5, 0, 5, 8),
      child: Row(children: [
        bankKey(Icons.chevron_left, 'Previous bank',
          enabled && banks.length > 1 ? () => stepBank(-1) : null),
        const SizedBox(width: 6),
        Expanded(child: GestureDetector(
          onTap: enabled ? manageBanks : null,
          onLongPress: enabled ? manageBanks : null,
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: const Color(0xffa8a2c0), width: 1.1),
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                colors: [Color.lerp(_headerTint, const Color(0xff89849e), .22)!,
                  Color.lerp(_headerTint, const Color(0xfff5f6fb), .64)!,
                  Color.lerp(_headerTint, const Color(0xfff5f6fb), .46)!],
                stops: const [0, .48, 1]),
              boxShadow: const [BoxShadow(color: Color(0x80ffffff),
                offset: Offset(0, 1), blurRadius: 0)],
            ),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text('BANK ${(bankIndex + 1).toString().padLeft(2, '0')} / ${banks.length.toString().padLeft(2, '0')}',
                maxLines: 1, style: const TextStyle(fontSize: 9, height: 1.1,
                  fontWeight: FontWeight.w600, letterSpacing: .7, color: _headerInk)),
              const SizedBox(height: 2),
              Text(currentBank.name.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.1,
                  fontWeight: FontWeight.w700, color: _headerInk)),
            ]),
          ),
        )),
        const SizedBox(width: 6),
        bankKey(Icons.chevron_right, 'Next bank',
          enabled && banks.length > 1 ? () => stepBank(1) : null),
      ]),
    );
  }

  @override
  void dispose() {
    for (final sub in playerSubscriptions.values) { unawaited(sub.cancel()); }
    for (final player in players.values) { unawaited(player.dispose()); }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        top: true,
        bottom: true,
        maintainBottomViewPadding: true,
        minimum: const EdgeInsets.all(6),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Container(
          padding: const EdgeInsets.fromLTRB(7, 4, 7, 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            gradient: const LinearGradient(
              begin: Alignment.topLeft, end: Alignment.bottomRight,
              colors: [Color(0xfff7f8fc), Color(0xffdce1ec), Color(0xfff0f2f8)]),
            border: Border.all(color: Colors.white, width: 1.8),
            boxShadow: const [
              BoxShadow(color: Color(0xffaeb7c9), offset: Offset(0, 4), blurRadius: 12),
              BoxShadow(color: Colors.white, offset: Offset(0, -2), blurRadius: 5),
            ],
          ),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(9, 7, 5, 9),
              child: Row(children: [
                const SizedBox(width: 25, height: 19, child: CustomPaint(painter: _HeaderMark())),
                const SizedBox(width: 8),
                Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('SOUNDBOARD X',
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xff363e50),
                    fontSize: 19, fontWeight: FontWeight.w800,
                    fontStyle: FontStyle.italic, letterSpacing: 1.7)))),
                const SizedBox(width: 8),
                _UtilityKey(
                  text: 'STOP',
                  label: 'Stop all sounds',
                  onTap: ready && !stopping ? stopAll : null,
                ),
                const SizedBox(width: 4),
                _UtilityKey(
                  text: 'SET',
                  label: 'Setup',
                  onTap: ready && !editing && !stopping ? openSetup : null,
                ),
              ]),
            ),
            bankPanel(),
            Expanded(child: LayoutBuilder(builder: (context, size) {
              const gap = 4.0;
              const inset = 5.0;
              const border = 1.4;
              const frameSpace = 2 * (inset + border);
              final widthSide = (size.maxWidth - frameSpace - 3 * gap) / 4;
              final heightSide = (size.maxHeight - frameSpace - 5 * gap) / 6;
              final side = (widthSide < heightSide ? widthSide : heightSide)
                  .clamp(1.0, double.infinity).toDouble();
              final gridWidth = 4 * side + 3 * gap;
              final gridHeight = 6 * side + 5 * gap;
              // Keep every inter-pad gap identical, regardless of screen ratio.
              return Align(
                alignment: Alignment.topCenter,
                child: Container(
                  width: gridWidth + frameSpace,
                  height: gridHeight + frameSpace,
                  padding: const EdgeInsets.all(inset),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(19),
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft, end: Alignment.bottomRight,
                      colors: [Color(0xffd1d7e4), Color(0xffe9edf5), Color(0xffcdd4e2)]),
                    border: Border.all(color: Colors.white.withValues(alpha: .92), width: border),
                  ),
                  child: !ready ? const Center(child: CircularProgressIndicator()) :
                    GridView.builder(
                      padding: EdgeInsets.zero,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: 24,
                      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 4, crossAxisSpacing: gap,
                        mainAxisSpacing: gap, childAspectRatio: 1,
                      ),
                      itemBuilder: (context, i) {
                        final index = currentBank.padKey(i);
                        return FrostPad(
                          key: ValueKey(index),
                          number: i + 1, pad: pads[index]!,
                          lit: !stopping && (active.contains(index) || pending.containsKey(index)),
                          playing: !stopping && players[index]?.playing == true &&
                              players[index]?.processingState != ProcessingState.completed,
                          onTap: () => trigger(index), onHold: () => edit(index),
                        );
                      },
                    ),
                ),
              );
            })),
            if (adsAllowed) const _BankBannerPlacement(),
          ]),
        ),
        ),
      ),
    );
  }
}

// The same banner stays mounted while the selected bank changes.
class _BankBannerPlacement extends StatelessWidget {
  const _BankBannerPlacement();

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 18),
      child: LayoutBuilder(builder: (context, constraints) {
        final width = constraints.maxWidth.floor();
        if (width < 200) return const SizedBox.shrink();
        return _TestBankBanner(key: ValueKey(width), availableWidth: width);
      }),
    );
  }
}

class _TestBankBanner extends StatefulWidget {
  const _TestBankBanner({super.key, required this.availableWidth});
  final int availableWidth;

  @override
  State<_TestBankBanner> createState() => _TestBankBannerState();
}

class _TestBankBannerState extends State<_TestBankBanner> {
  // Google sample IDs: these request test creatives, never production ads.
  static const _fixedTestId = 'ca-app-pub-3940256099942544/6300978111';
  static const _adaptiveTestId = 'ca-app-pub-3940256099942544/9214589741';
  BannerAd? _banner;
  AdSize? _size;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await MobileAds.instance.initialize();
      if (!mounted) return;
      final fixed = widget.availableWidth >= AdSize.banner.width;
      final AdSize? size = fixed ? AdSize.banner :
          await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(widget.availableWidth);
      if (!mounted || size == null) return;
      setState(() => _size = size);
      final banner = BannerAd(
        adUnitId: fixed ? _fixedTestId : _adaptiveTestId,
        size: size,
        request: const AdRequest(),
        listener: BannerAdListener(
          onAdLoaded: (ad) {
            if (!mounted || !identical(_banner, ad)) return;
            setState(() => _loaded = true);
          },
          onAdFailedToLoad: (ad, error) {
            if (identical(_banner, ad)) {
              _banner = null;
              if (mounted) setState(() => _loaded = false);
              unawaited(ad.dispose());
            }
          },
        ),
      );
      _banner = banner;
      await banner.load();
    } catch (_) {
      final banner = _banner;
      _banner = null;
      if (banner != null) await banner.dispose();
      if (mounted) setState(() => _loaded = false);
    }
  }

  @override
  void dispose() {
    final banner = _banner;
    _banner = null;
    if (banner != null) unawaited(banner.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final banner = _banner;
    final size = _size;
    return SizedBox(
      height: (size?.height ?? 50).toDouble(),
      child: Center(
        child: _loaded && banner != null && size != null
          ? SizedBox(
              width: size.width.toDouble(), height: size.height.toDouble(),
              child: AdWidget(ad: banner),
            )
          : const SizedBox.shrink(),
      ),
    );
  }
}

class FrostPad extends StatefulWidget {
  const FrostPad({super.key, required this.number, required this.pad,
    required this.lit, required this.playing, required this.onTap, required this.onHold});
  final int number;
  final Pad pad;
  final bool lit;
  final bool playing;
  final VoidCallback onTap;
  final VoidCallback onHold;
  @override
  State<FrostPad> createState() => _FrostPadState();
}

class _FrostPadState extends State<FrostPad> with SingleTickerProviderStateMixin {
  bool pressed = false;
  late final AnimationController pulse;
  bool reduceMotion = false;

  @override
  void initState() {
    super.initState();
    pulse = AnimationController(vsync: this,
      duration: const Duration(milliseconds: 850), value: 1);
  }

  void syncPulse() {
    if (widget.playing && !reduceMotion) {
      if (!pulse.isAnimating) pulse.repeat(reverse: true);
    } else {
      pulse.stop();
      pulse.value = 1;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    reduceMotion = MediaQuery.disableAnimationsOf(context);
    syncPulse();
  }

  @override
  void didUpdateWidget(covariant FrostPad oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playing != widget.playing) syncPulse();
  }

  @override
  void dispose() {
    pulse.dispose();
    super.dispose();
  }

  void setPressed(bool value) {
    if (mounted && pressed != value) setState(() => pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final pad = widget.pad;
    final lit = widget.lit || pressed;
    const labelColor = Color(0xff29313e);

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
              return ClipRect(
                child: CustomPaint(
                  painter: _PhysicalPadPainter(
                    light: colors[pad.colorIndex],
                    tint: idleColors[pad.colorIndex],
                    lit: lit,
                    travel: travel,
                    pulse: widget.playing && !pressed && !reduceMotion ? pulse : null,
                  ),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(7, 6 + 3 * travel, 7, 6),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('P${widget.number.toString().padLeft(2, '0')}',
                              maxLines: 1,
                              style: const TextStyle(fontFamily: 'Roboto', fontSize: 9,
                                height: 1.1, letterSpacing: .45,
                                fontWeight: FontWeight.w600, color: labelColor)),
                            if (pad.file != null) ...[
                              const SizedBox(height: 3),
                              _SlidingPadLabel(
                                text: (pad.name.isEmpty ? 'Audio' : pad.name).toUpperCase(),
                                style: const TextStyle(fontFamily: 'Roboto', fontSize: 10,
                                  height: 1.15, letterSpacing: .15, color: labelColor,
                                  fontWeight: FontWeight.w400, fontStyle: FontStyle.italic),
                              ),
                            ],
                          ],
                        ),
                        if (pad.loop)
                          const Align(alignment: Alignment.bottomRight,
                            child: Icon(Icons.repeat, size: 10, color: labelColor)),
                      ],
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
  const _UtilityKey({required this.text, required this.label, this.onTap});
  final String text;
  final String label;
  final VoidCallback? onTap;

  @override
  State<_UtilityKey> createState() => _UtilityKeyState();
}

class _UtilityKeyState extends State<_UtilityKey> {
  bool pressed = false;

  void setPressed(bool value) {
    if (mounted && pressed != value) setState(() => pressed = value);
  }

  @override
  void didUpdateWidget(covariant _UtilityKey oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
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
          width: 48,
          height: 44,
          child: Center(
            child: SizedBox(
              width: 43,
              height: 25,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: pressed ? 1.0 : 0.0),
                duration: Duration(milliseconds: pressed ? 35 : 90),
                curve: Curves.easeOut,
                builder: (context, travel, _) => Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xff9690a8),
                          borderRadius: BorderRadius.circular(3),
                          border: Border.all(color: const Color(0xff81758f), width: .7),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 1,
                      right: 1,
                      top: 1 + 3 * travel,
                      height: 21,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(2.5),
                          color: enabled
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
                            child: Center(
                              child: Text(
                                widget.text,
                                maxLines: 1,
                                textScaler: TextScaler.noScaling,
                                style: TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: .25,
                                  color: enabled
                                      ? Color.lerp(const Color(0xffd9c7ff), const Color(0xfff4dfff), travel)
                                      : const Color(0xffa6a0b2),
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

class _PhysicalBankKey extends StatefulWidget {
  const _PhysicalBankKey({required this.icon, required this.label, this.onTap, this.size = 44, this.faceSize});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final double size;
  final double? faceSize;

  @override
  State<_PhysicalBankKey> createState() => _PhysicalBankKeyState();
}

class _PhysicalBankKeyState extends State<_PhysicalBankKey> {
  bool pressed = false;

  void setPressed(bool value) {
    if (mounted && pressed != value) setState(() => pressed = value);
  }

  @override
  void didUpdateWidget(covariant _PhysicalBankKey oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) pressed = false;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setPressed(true) : null,
        onTapUp: enabled ? (_) => setPressed(false) : null,
        onTapCancel: enabled ? () => setPressed(false) : null,
        onTap: widget.onTap,
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: Center(child: SizedBox(
            width: widget.faceSize ?? widget.size,
            height: widget.faceSize ?? widget.size,
            child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: pressed ? 1.0 : 0.0),
            duration: Duration(milliseconds: pressed ? 32 : 85),
            curve: Curves.easeOut,
            builder: (context, travel, child) => ClipRect(
              child: CustomPaint(
                painter: _PhysicalPadPainter(
                  light: _headerLight,
                  tint: _headerTint,
                  lit: enabled && pressed,
                  travel: travel,
                ),
                child: Transform.translate(
                  offset: Offset(0, -1.65 + 3.0 * travel),
                  child: Center(child: child),
                ),
              ),
            ),
            child: Icon(widget.icon, size: widget.faceSize == null ? 23 : 17, color: enabled
              ? _headerInk : _headerDisabledInk),
          ),
          )),
        ),
      ),
    );
  }
}

class _PhysicalPadPainter extends CustomPainter {
  _PhysicalPadPainter({
    required this.light, required this.tint,
    required this.lit, required this.travel, this.pulse,
  }) : super(repaint: pulse);
  final Color light;
  final Color tint;
  final bool lit;
  final double travel;
  final Animation<double>? pulse;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 12 || size.height < 12) return;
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

    // One continuous frosted surface. RGB is blended into the silicone
    // across the full face, with no radial spotlight or separate center shape.
    const milk = Color(0xfff5f6fb);
    // A soft 1.7 second breathing cycle changes only the internal LED
    // intensity. A pressed key stays at full intensity for clear feedback.
    final intensity = Curves.easeInOut.transform(pulse?.value ?? 1.0);
    final idleEdge = Color.lerp(tint, milk, .46)!;
    final idleCenter = Color.lerp(tint, milk, .72)!;
    final level = .48 + .52 * intensity;
    final edgeColor = lit ? Color.lerp(idleEdge, Color.lerp(light, milk, .34)!, level)!
        : idleEdge;
    final centerColor = lit ? Color.lerp(idleCenter, Color.lerp(light, milk, .66)!, level)!
        : idleCenter;
    final transition = Color.lerp(edgeColor, centerColor, .72)!;
    canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [edgeColor, transition, centerColor, transition, edgeColor],
      stops: const [0, .19, .50, .81, 1],
    ).createShader(faceRect));

    // Subtle lateral diffusion gently blends the side edges into the
    // same material. Continuous gradients avoid concentric bands.
    canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
      begin: Alignment.centerLeft, end: Alignment.centerRight,
      colors: [edgeColor.withValues(alpha: .26),
        edgeColor.withValues(alpha: .06),
        edgeColor.withValues(alpha: 0),
        edgeColor.withValues(alpha: .06),
        edgeColor.withValues(alpha: .26)],
      stops: const [0, .23, .50, .77, 1],
    ).createShader(faceRect));
    // Soft, broad reflection through the silicone surface, with no halo.
    canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
      begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Colors.white.withValues(alpha: .13),
        Colors.white.withValues(alpha: .03),
        const Color(0xff293449).withValues(alpha: lit ? .025 : .05)],
      stops: const [0, .48, 1],
    ).createShader(faceRect));

    // Subtle inset shading follows actual travel of the cap.
    if (travel > 0) {
      canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
        begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [const Color(0xff344052).withValues(alpha: .13 * travel),
          const Color(0xff344052).withValues(alpha: 0)],
        stops: const [0, .28],
      ).createShader(faceRect));
    }

    final edge = face.deflate(.8);
    canvas.drawRRect(edge, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8
      ..shader = LinearGradient(
        begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Colors.white.withValues(alpha: .80),
          Colors.white.withValues(alpha: .18),
          Color.lerp(edgeColor, const Color(0xff77818e), .26)!],
      ).createShader(faceRect));
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PhysicalPadPainter old) =>
      old.light != light || old.tint != tint || old.lit != lit || old.travel != travel || old.pulse != pulse;
}

// Animate only overflowing labels. Text is clipped to its own pad.
class _SlidingPadLabel extends StatelessWidget {
  const _SlidingPadLabel({required this.text, required this.style});
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      final height = painter.height;
      painter.dispose();
      final overflow = width - constraints.maxWidth;
      if (overflow <= .5 || MediaQuery.disableAnimationsOf(context)) {
        return Text(text, style: style, maxLines: 1,
          softWrap: false, overflow: TextOverflow.ellipsis);
      }
      return _MovingLabel(
        text: text, style: style, textWidth: width,
        height: height, overflow: overflow,
      );
    });
  }
}

class _MovingLabel extends StatefulWidget {
  const _MovingLabel({required this.text, required this.style,
    required this.textWidth, required this.height, required this.overflow});
  final String text;
  final TextStyle style;
  final double textWidth;
  final double height;
  final double overflow;

  @override
  State<_MovingLabel> createState() => _MovingLabelState();
}

class _MovingLabelState extends State<_MovingLabel>
    with SingleTickerProviderStateMixin {
  late final AnimationController controller;
  double get travelMs => (widget.overflow / 23 * 1000).clamp(450.0, 180000.0).toDouble();
  double get cycleMs => 2000 + travelMs * 2;

  @override
  void initState() {
    super.initState();
    controller = AnimationController(vsync: this);
    restart();
  }

  void restart() {
    controller.duration = Duration(milliseconds: cycleMs.round());
    controller.value = 0;
    controller.repeat();
  }

  @override
  void didUpdateWidget(covariant _MovingLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        (oldWidget.overflow - widget.overflow).abs() > .5) restart();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: widget.text,
      child: ExcludeSemantics(
        child: SizedBox(
          height: widget.height,
          width: double.infinity,
          child: ClipRect(
            child: AnimatedBuilder(
              animation: controller,
              child: Text(widget.text, style: widget.style,
                maxLines: 1, softWrap: false),
              builder: (context, child) {
                final t = controller.value * cycleMs;
                final double fraction;
                if (t < 1000) {
                  fraction = 0;
                } else if (t < 1000 + travelMs) {
                  fraction = (t - 1000) / travelMs;
                } else if (t < 2000 + travelMs) {
                  fraction = 1;
                } else {
                  fraction = 1 - (t - 2000 - travelMs) / travelMs;
                }
                return Stack(clipBehavior: Clip.hardEdge, children: [
                  Positioned(
                    left: -widget.overflow * fraction.clamp(0.0, 1.0).toDouble(),
                    top: 0,
                    width: widget.textWidth + 1,
                    child: child!,
                  ),
                ]);
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _HeaderMark extends CustomPainter {
  const _HeaderMark();
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..shader = const LinearGradient(
      colors: [Color(0xffbd82ef), Color(0xff777af7)],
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
  bool shouldRepaint(covariant _HeaderMark old) => false;
}
