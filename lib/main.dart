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
const padPalette = [0,1,2,3,4,2,1,0,6,4,0,1,3,1,6,4,2,0,0,1,4,3,2,6];

class SoundPadApp extends StatelessWidget {
  const SoundPadApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'SoundPad',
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
                Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text('SOUND PAD',
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xff363e50),
                    fontSize: 19, fontWeight: FontWeight.w800,
                    fontStyle: FontStyle.italic, letterSpacing: 1.7)))),
                const SizedBox(width: 7),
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
                  // Use one identical dimension for both axes. Tall screens
                  // distribute excess height between rows, never stretch pads.
                  final widthSide = (size.maxWidth - 3 * gap) / 4;
                  final heightSide = (size.maxHeight - 5 * gap) / 6;
                  final side = (widthSide < heightSide ? widthSide : heightSide)
                      .clamp(1.0, double.infinity).toDouble();
                  final gridWidth = 4 * side + 3 * gap;
                  final extra = (size.maxHeight - 6 * side - 5 * gap)
                      .clamp(0.0, double.infinity).toDouble();
                  final rowGap = gap + extra / 6;
                  final edge = extra / 12;
                  return Align(
                    alignment: Alignment.topCenter,
                    child: SizedBox(
                      width: gridWidth,
                      height: size.maxHeight,
                      child: GridView.builder(
                    padding: EdgeInsets.symmetric(vertical: edge),
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: pads.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 4, crossAxisSpacing: gap,
                      mainAxisSpacing: rowGap, mainAxisExtent: side,
                    ),
                    itemBuilder: (context, i) => FrostPad(
                      number: i + 1, pad: pads[i],
                      lit: !stopping && (active.contains(i) || pending.containsKey(i)),
                      onTap: () => trigger(i), onHold: () => edit(i),
                    ),
                  )));
                }),
            )),
          ]),
        ),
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
class _PhysicalPadPainter extends CustomPainter {
  const _PhysicalPadPainter({
    required this.light, required this.tint,
    required this.lit, required this.travel,
  });
  final Color light;
  final Color tint;
  final bool lit;
  final double travel;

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

    // Neutral milky silicone with the LED diffused underneath the face.
    final milk = Color.lerp(const Color(0xffe1e3e7), tint, lit ? .25 : .32)!;
    canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
      begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color.lerp(milk, Colors.white, .45)!, milk,
        Color.lerp(milk, const Color(0xffaab0bb), .19)!],
      stops: const [0, .48, 1],
    ).createShader(faceRect));

    final ledRect = Rect.fromCenter(
      center: Offset(faceRect.center.dx, faceRect.top + faceRect.height * .58),
      width: faceRect.width * 1.28, height: faceRect.height * 1.28);
    canvas.drawRect(faceRect, Paint()..shader = RadialGradient(
      colors: [
        light.withValues(alpha: lit ? .98 : .16),
        light.withValues(alpha: lit ? .90 : .12),
        light.withValues(alpha: lit ? .48 : .05),
        light.withValues(alpha: lit ? .12 : 0),
        light.withValues(alpha: 0),
      ],
      stops: const [0, .24, .50, .80, 1],
    ).createShader(ledRect));

    // Frosted plastic: restrained reflections, not glossy white streaks.
    canvas.drawRect(faceRect, Paint()..shader = LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Colors.white.withValues(alpha: .27),
        Colors.white.withValues(alpha: .05),
        Colors.white.withValues(alpha: .02),
        Colors.white.withValues(alpha: .12)],
      stops: const [0, .20, .80, 1],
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
        colors: [Colors.white.withValues(alpha: .95),
          Colors.white.withValues(alpha: .37),
          Colors.white.withValues(alpha: .78)],
      ).createShader(faceRect));
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PhysicalPadPainter old) =>
      old.light != light || old.tint != tint || old.lit != lit || old.travel != travel;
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
