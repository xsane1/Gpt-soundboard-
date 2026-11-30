import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const SoundPadApp());
}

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
const padPalette = [0,1,2,3,4,2,1,0,6,4,0,1,3,1,6,4,2,0,0,1,4,3,2,6];

class SoundPadApp extends StatelessWidget {
  const SoundPadApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'SoundPad',
    theme: ThemeData(
      useMaterial3: true,
      fontFamily: 'sans-serif',
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff8794b1)),
      scaffoldBackgroundColor: const Color(0xffe2e6ef),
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

class Board extends StatefulWidget {
  const Board({super.key});
  @override
  State<Board> createState() => _BoardState();
}

class _BoardState extends State<Board> {
  final pads = List.generate(24, (i) => Pad(padPalette[i]));
  final players = List.generate(24, (_) => AudioPlayer());
  final loaded = List<String?>.filled(24, null);
  final pending = <int, int>{};
  Future<void> playbackQueue = Future<void>.value();
  final subscriptions = <StreamSubscription<PlayerState>>[];
  final busy = <int>{};
  final active = <int>{};
  SharedPreferences? prefs;
  Directory? audioDirectory;
  bool ready = false;
  bool editing = false;
  bool stopping = false;
  bool mix = false;
  int stopEpoch = 0;
  Future<void> saveQueue = Future<void>.value();

  @override
  void initState() {
    super.initState();
    for (var i = 0; i < players.length; i++) {
      final index = i;
      subscriptions.add(players[i].playerStateStream.listen((state) {
        if (!mounted) return;
        if (state.processingState == ProcessingState.completed) {
          active.remove(index);
        } else if (state.playing) {
          active.add(index);
        } else {
          active.remove(index);
        }
        setState(() {});
      }));
    }
    initialize();
  }

  Future<void> initialize() async {
    try {
      prefs = await SharedPreferences.getInstance();
      final root = await getApplicationDocumentsDirectory();
      audioDirectory = await Directory('${root.path}/soundpad_audio').create(recursive: true);
      final raw = prefs!.getString('pads_v1');
      if (raw != null) {
        final saved = jsonDecode(raw) as List<dynamic>;
        for (var i = 0; i < pads.length && i < saved.length; i++) {
          pads[i] = Pad.fromJson(Map<String, dynamic>.from(saved[i] as Map));
        }
      }
      mix = prefs!.getBool('mix') ?? false;
      if (mounted) setState(() => ready = true);
    } catch (e) {
      if (mounted) message('Could not open saved sounds: $e');
    }
  }

  Future<void> save() {
    final encoded = jsonEncode(pads.map((p) => p.toJson()).toList());
    final mode = mix;
    saveQueue = saveQueue.catchError((Object _) {}).then((_) async {
      await prefs?.setString('pads_v1', encoded);
      await prefs?.setBool('mix', mode);
    });
    return saveQueue;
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
      await players[index].pause();
      final old = pads[index].file;
      loaded[index] = null;
      await players[index].setFilePath(pathFor(copied));
      loaded[index] = copied;
      await players[index].setLoopMode(pads[index].loop ? LoopMode.one : LoopMode.off);
      await players[index].setVolume(pads[index].volume);
      final name = picked.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
      if (!mounted) return;
      setState(() {
        pads[index].file = copied;
        pads[index].name = name;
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
    if (players[index].playing) await players[index].pause();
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
        await Future.wait(List.generate(players.length, halt));
      });
    } catch (_) {
      message('Could not stop one of the sounds.');
    } finally {
      if (mounted) setState(() => stopping = false);
    }
  }

  Future<void> trigger(int index) async {
    if (!ready || stopping || editing) return;
    if (pads[index].file == null) {
      await assign(index);
      return;
    }
    final epoch = stopEpoch;
    setState(() => pending[index] = (pending[index] ?? 0) + 1);
    try {
      await enqueuePlayback(() async {
        if (epoch != stopEpoch || stopping) return;
        final pad = pads[index];
        final file = pad.file;
        if (file == null) return;
        final player = players[index];
        if (!mix) {
          for (var other = 0; other < players.length; other++) {
            if (other != index && players[other].playing) await halt(other);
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
    final pad = pads[index];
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
              Text('Pad ${(index + 1).toString().padLeft(2, '0')}', style: Theme.of(context).textTheme.titleLarge),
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
        await players[index].setLoopMode(loop ? LoopMode.one : LoopMode.off);
        await players[index].setVolume(volume);
        await save();
      } catch (_) { message('Could not save pad settings.'); }
      finally { if (mounted) setState(() => editing = false); }
    } else if (action == 'remove') {
      try {
        await halt(index);
        await players[index].stop();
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

  @override
  void dispose() {
    for (final sub in subscriptions) { unawaited(sub.cancel()); }
    for (final player in players) { unawaited(player.dispose()); }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        minimum: const EdgeInsets.all(6),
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
                Expanded(child: Text('SOUND PAD',
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xff363e50),
                    fontSize: 19, fontWeight: FontWeight.w800,
                    fontStyle: FontStyle.italic, letterSpacing: 2))),
                const Text('MIX', style: TextStyle(fontSize: 11,
                  fontWeight: FontWeight.w700, color: Color(0xff4a5368))),
                SizedBox(width: 48, height: 38,
                  child: FittedBox(fit: BoxFit.contain, child: Switch(
                    value: mix,
                    onChanged: !ready || stopping || editing ? null : (value) async {
                      await stopAll();
                      if (!mounted) return;
                      setState(() => mix = value);
                      await save();
                    },
                    activeThumbColor: Colors.white,
                    activeTrackColor: const Color(0xff7776f6),
                  ))),
                const SizedBox(width: 9),
                Semantics(button: true, label: 'Stop all sounds',
                  child: GestureDetector(
                    onTap: ready ? stopAll : null,
                    child: Container(width: 38, height: 38,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(11),
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft, end: Alignment.bottomRight,
                          colors: [Color(0xffffffff), Color(0xffdce0f0)]),
                        border: Border.all(color: Colors.white, width: 1.5),
                        boxShadow: const [BoxShadow(color: Color(0xffa9afc4),
                          offset: Offset(0,3), blurRadius: 5)],
                      ),
                      child: const Icon(Icons.stop_rounded, color: Color(0xff3d4659), size: 25),
                    ),
                  )),
              ]),
            ),
            Expanded(child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(19),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft, end: Alignment.bottomRight,
                  colors: [Color(0xffd1d7e4), Color(0xffe9edf5), Color(0xffcdd4e2)]),
                border: Border.all(color: Colors.white.withValues(alpha: .92), width: 1.4),
              ),
              child: !ready ? const Center(child: CircularProgressIndicator()) :
                LayoutBuilder(builder: (context, size) {
                  const gap = 7.0;
                  final height = ((size.maxHeight - 5 * gap - 4) / 6).clamp(1.0, double.infinity).toDouble();
                  return GridView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: pads.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 4, crossAxisSpacing: gap,
                      mainAxisSpacing: gap, mainAxisExtent: height,
                    ),
                    itemBuilder: (context, i) => FrostPad(
                      number: i + 1, pad: pads[i],
                      lit: !stopping && (active.contains(i) || pending.containsKey(i)),
                      onTap: () => trigger(i), onHold: () => edit(i),
                    ),
                  );
                }),
            )),
          ]),
        ),
      ),
    );
  }
}

class FrostPad extends StatefulWidget {
  const FrostPad({super.key, required this.number, required this.pad,
    required this.lit, required this.onTap, required this.onHold});
  final int number;
  final Pad pad;
  final bool lit;
  final VoidCallback onTap;
  final VoidCallback onHold;
  @override
  State<FrostPad> createState() => _FrostPadState();
}

class _FrostPadState extends State<FrostPad> {
  bool pressed = false;
  @override
  Widget build(BuildContext context) {
    final pad = widget.pad;
    final led = colors[pad.colorIndex];
    final tint = idleColors[pad.colorIndex];
    final on = widget.lit || pressed;
    return Semantics(
      button: true,
      label: 'Pad ${widget.number}, ${pad.file == null ? 'add audio' : pad.name}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => pressed = true),
        onTapUp: (_) => setState(() => pressed = false),
        onTapCancel: () => setState(() => pressed = false),
        onLongPress: () { setState(() => pressed = false); widget.onHold(); },
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: pressed ? .965 : 1,
          duration: const Duration(milliseconds: 45),
          child: AnimatedContainer(
            duration: Duration(milliseconds: on ? 35 : 110),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: on ? led : tint,
              border: Border.all(color: on ? Color.lerp(led, Colors.white, .70)! : const Color(0xfff8faff), width: 1.3),
              boxShadow: [
                BoxShadow(color: on ? led.withValues(alpha: .68) : const Color(0xff9da8be),
                  blurRadius: on ? 11 : 5, offset: Offset(0, pressed ? 1 : 3)),
                BoxShadow(color: Colors.white.withValues(alpha: .9),
                  blurRadius: 3, offset: const Offset(-1,-2)),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: Stack(fit: StackFit.expand, children: [
                AnimatedContainer(
                  duration: Duration(milliseconds: on ? 35 : 110),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft, end: Alignment.bottomRight,
                      colors: on
                        ? [Color.lerp(led, Colors.white, .46)!, led, Color.lerp(led, const Color(0xff3545a8), .16)!]
                        : [Color.lerp(tint, Colors.white, .58)!, tint, Color.lerp(tint, const Color(0xffb9c4d8), .25)!],
                      stops: const [0, .47, 1],
                    ),
                  ),
                ),
                DecoratedBox(decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(.12, .96), radius: .78,
                    colors: [Colors.white.withValues(alpha: on ? .83 : .58),
                      Colors.white.withValues(alpha: on ? .20 : .17), Colors.transparent],
                    stops: const [0, .38, 1],
                  ),
                )),
                const DecoratedBox(decoration: BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                    colors: [Color(0x88ffffff), Color(0x05ffffff), Color(0x12ffffff)],
                    stops: [0, .23, 1]),
                )),
                Positioned.fill(child: IgnorePointer(child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: DecoratedBox(decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: Colors.white.withValues(alpha: on ? .72 : .48), width: .8),
                  )),
                ))),
                Padding(
                  padding: const EdgeInsets.fromLTRB(7, 6, 7, 5),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('P${widget.number.toString().padLeft(2, '0')}',
                      maxLines: 1,
                      style: TextStyle(fontSize: 10, letterSpacing: .4,
                        color: on ? const Color(0xff303a59) : const Color(0xff566178),
                        fontWeight: FontWeight.w600, fontStyle: FontStyle.italic)),
                    Expanded(child: Center(
                      child: pad.file == null ? const SizedBox.shrink() :
                        Text(pad.name.isEmpty ? 'Audio' : pad.name,
                          maxLines: 2, overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 12, height: 1.13,
                            color: Color(0xff30394c), fontWeight: FontWeight.w800)),
                    )),
                    if (pad.loop) const Align(alignment: Alignment.bottomRight,
                      child: Icon(Icons.repeat, size: 11, color: Color(0xff46546b))),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
