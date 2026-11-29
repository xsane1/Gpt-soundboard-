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
  Color(0xffee91e5), Color(0xffb7a2ff), Color(0xff8dbbff),
  Color(0xff8de5ec), Color(0xff78e7bd), Color(0xffbce992),
  Color(0xffffdc85), Color(0xffffa6a1),
];

class SoundPadApp extends StatelessWidget {
  const SoundPadApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'SoundPad',
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff8794b1)),
      scaffoldBackgroundColor: const Color(0xffeef0f3),
    ),
    home: const Board(),
  );
}

class Pad {
  Pad(this.colorIndex, {this.file, this.name = '', this.loop = false});
  int colorIndex;
  String? file;
  String name;
  bool loop;
  Map<String, dynamic> toJson() => {
    'file': file, 'name': name, 'color': colorIndex, 'loop': loop,
  };
  factory Pad.fromJson(Map<String, dynamic> data) => Pad(
    ((data['color'] as int?) ?? 0).clamp(0, colors.length - 1).toInt(),
    file: data['file'] as String?,
    name: (data['name'] as String?) ?? '',
    loop: (data['loop'] as bool?) ?? false,
  );
}

class Board extends StatefulWidget {
  const Board({super.key});
  @override
  State<Board> createState() => _BoardState();
}

class _BoardState extends State<Board> {
  final pads = List.generate(16, (i) => Pad((i ~/ 4 * 2 + i % 4) % colors.length));
  final players = List.generate(16, (_) => AudioPlayer());
  final subscriptions = <StreamSubscription<PlayerState>>[];
  final busy = <int>{};
  final active = <int>{};
  SharedPreferences? prefs;
  Directory? audioDirectory;
  bool ready = false;
  bool editing = false;
  bool stopping = false;
  bool mix = false;
  int generation = 0;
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
      await players[index].stop();
      final old = pads[index].file;
      // Check decoding before replacing the previous assignment.
      await players[index].setFilePath(pathFor(copied));
      await players[index].stop();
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
      await deleteAudio(copied);
      message('Unable to import this audio file.');
    } finally {
      if (mounted) setState(() { editing = false; busy.remove(index); });
    }
  }

  Future<void> halt(int index) async {
    await players[index].stop();
    if (mounted) setState(() => active.remove(index));
  }

  Future<void> stopAll() async {
    if (stopping) return;
    generation++;
    stopEpoch++;
    setState(() { stopping = true; active.clear(); });
    try {
      await Future.wait(List.generate(players.length, halt));
    } catch (_) {
      message('Could not stop one of the sounds.');
    } finally {
      if (mounted) setState(() => stopping = false);
    }
  }

  Future<void> trigger(int index) async {
    if (!ready || stopping || editing || busy.contains(index)) return;
    if (pads[index].file == null) {
      await assign(index);
      return;
    }
    HapticFeedback.selectionClick();
    if (active.contains(index) || (players[index].playing &&
        players[index].processingState != ProcessingState.completed)) {
      try { await halt(index); } catch (_) { message('Unable to stop sound.'); }
      return;
    }
    if (!mix && busy.isNotEmpty) return;
    final ticket = ++generation;
    final epoch = stopEpoch;
    setState(() { busy.add(index); active.add(index); });
    try {
      if (!mix) {
        await Future.wait(List.generate(players.length, (i) async {
          if (i != index) await halt(i);
        }));
      }
      final player = players[index];
      await player.setFilePath(pathFor(pads[index].file!));
      await player.setLoopMode(pads[index].loop ? LoopMode.one : LoopMode.off);
      await player.seek(Duration.zero);
      if (stopping || epoch != stopEpoch || (!mix && ticket != generation) || !mounted) return;
      unawaited(player.play().catchError((Object e) {
        if (mounted) {
          setState(() => active.remove(index));
          message('Unable to play sound.');
        }
      }));
    } catch (_) {
      message('Unable to play sound. Try replacing the file.');
    } finally {
      if (mounted) setState(() {
        busy.remove(index);
        if (!players[index].playing) active.remove(index);
      });
    }
  }

  Future<void> edit(int index) async {
    if (!ready || editing || stopping || busy.contains(index)) return;
    final pad = pads[index];
    final controller = TextEditingController(text: pad.name);
    var selected = pad.colorIndex;
    var loop = pad.loop;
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
    setState(() => editing = false);
    if (action == 'replace') {
      await assign(index);
    } else if (action == 'save') {
      setState(() {
        pad.name = name;
        pad.colorIndex = selected;
        pad.loop = loop;
      });
      await players[index].setLoopMode(loop ? LoopMode.one : LoopMode.off);
      await save();
    } else if (action == 'remove') {
      await halt(index);
      final old = pad.file;
      setState(() { pad.file = null; pad.name = ''; pad.loop = false; });
      await save();
      await deleteAudio(old);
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
    return Scaffold(body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
            child: Row(children: [
              const Expanded(child: Text('SOUND PAD', style: TextStyle(
                color: Color(0xff454952), fontWeight: FontWeight.w800, fontSize: 21, letterSpacing: 2.4))),
              TextButton(
                onPressed: !ready || stopping ? null : () async {
                  await stopAll();
                  if (!mounted) return;
                  setState(() => mix = !mix);
                  await save();
                },
                child: Text(mix ? 'MIX ON' : 'MIX OFF', style: const TextStyle(fontSize: 11, letterSpacing: .5)),
              ),
              const SizedBox(width: 4),
              IconButton.filledTonal(
                tooltip: 'Stop all',
                onPressed: ready ? stopAll : null,
                icon: const Icon(Icons.stop_rounded),
              ),
            ]),
          ),
          Expanded(child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                colors: [Color(0xffffffff), Color(0xffe6e8ed), Color(0xfff4f5f7)]),
              border: Border.all(color: Colors.white, width: 1.5),
              boxShadow: const [
                BoxShadow(color: Color(0xffc0c5ce), offset: Offset(0, 6), blurRadius: 18),
                BoxShadow(color: Colors.white, offset: Offset(0, -3), blurRadius: 8),
              ],
            ),
            child: !ready ? const Center(child: CircularProgressIndicator()) :
              LayoutBuilder(builder: (context, size) {
                final side = ((size.maxWidth - 27) / 4).clamp(1.0, (size.maxHeight - 40) / 4).toDouble();
                return Center(child: SizedBox(
                  width: side * 4 + 27,
                  height: side * 4 + 40,
                  child: GridView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: pads.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 4, crossAxisSpacing: 9, mainAxisSpacing: 12,
                    mainAxisExtent: side,
                  ),
                  itemBuilder: (context, i) => FrostPad(
                    number: i + 1, pad: pads[i],
                    lit: active.contains(i) || busy.contains(i) && pads[i].file != null,
                    onTap: () => trigger(i), onHold: () => edit(i),
                  ),
                )));
              }),
          )),
          const Padding(padding: EdgeInsets.only(top: 16, bottom: 5),
            child: Text('TAP TO PLAY  ·  HOLD TO EDIT', style: TextStyle(
              fontSize: 10, letterSpacing: 1.5, color: Color(0xff777e89), fontWeight: FontWeight.w600))),
        ]),
      ),
    ));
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
    final on = widget.lit || pressed;
    return Semantics(
      button: true, label: 'Pad ${widget.number}, ${pad.file == null ? 'add audio' : pad.name}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => pressed = true),
        onTapUp: (_) => setState(() => pressed = false),
        onTapCancel: () => setState(() => pressed = false),
        onLongPress: () { setState(() => pressed = false); widget.onHold(); },
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: pressed ? .96 : 1,
          duration: const Duration(milliseconds: 100),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              gradient: LinearGradient(
                begin: Alignment.topLeft, end: Alignment.bottomRight,
                colors: [Colors.white, on ? Color.lerp(Colors.white, led, .28)! : const Color(0xfff1f2f5),
                  on ? Color.lerp(const Color(0xffdfe3eb), led, .45)! : const Color(0xffd7dbe3)],
              ),
              border: Border.all(color: Colors.white.withValues(alpha: .88), width: 1.2),
              boxShadow: [
                BoxShadow(color: on ? led.withValues(alpha: .45) : const Color(0xffb7bdc9),
                  blurRadius: on ? 13 : 5, offset: Offset(0, pressed ? 1 : 4)),
                const BoxShadow(color: Colors.white, blurRadius: 4, offset: Offset(-1, -2)),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Stack(fit: StackFit.expand, children: [
                AnimatedOpacity(
                  duration: const Duration(milliseconds: 150),
                  opacity: on ? 1 : .22,
                  child: DecoratedBox(decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0, .12), radius: .76,
                      colors: [led, led.withValues(alpha: .70), led.withValues(alpha: .16), Colors.transparent],
                      stops: const [0, .34, .72, 1],
                    ),
                  )),
                ),
                const DecoratedBox(decoration: BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                    colors: [Color(0x99ffffff), Color(0x05ffffff), Color(0x26ffffff)],
                    stops: [0, .28, 1]),
                )),
                Padding(
                  padding: const EdgeInsets.all(6),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('PAD ${widget.number.toString().padLeft(2, '0')}',
                      style: const TextStyle(fontSize: 9, letterSpacing: .5, color: Color(0xff555c67), fontWeight: FontWeight.w600)),
                    Expanded(child: Center(child: pad.file == null
                      ? const Icon(Icons.add_rounded, size: 25, color: Color(0xff9097a4))
                      : Text(pad.name.isEmpty ? 'Audio' : pad.name, maxLines: 3, overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center, style: const TextStyle(fontSize: 12, color: Color(0xff353b45), fontWeight: FontWeight.w600)))),
                    if (pad.loop) const Align(alignment: Alignment.bottomRight, child: Icon(Icons.repeat, size: 13, color: Color(0xff59616e))),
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
