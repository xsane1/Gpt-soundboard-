import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'orchid_ui.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

class LibraryAudio {
  const LibraryAudio({required this.uri, required this.name, required this.duration,
    required this.added, required this.folder});
  final String uri;
  final String name;
  final int duration;
  final int added;
  final String folder;

  factory LibraryAudio.fromMap(Map<dynamic, dynamic> row) => LibraryAudio(
    uri: row['uri'] as String,
    name: row['name'] as String,
    duration: (row['duration'] as int?) ?? 0,
    added: (row['added'] as int?) ?? 0,
    folder: (row['folder'] as String?) ?? '',
  );
}

class AudioPickerChoice {
  const AudioPickerChoice.folder() : audio = null, multiple = const [];
  const AudioPickerChoice.song(this.audio) : multiple = const [];
  const AudioPickerChoice.bulk(this.multiple) : audio = null;
  final LibraryAudio? audio;
  final List<LibraryAudio> multiple;
}

class AudioLibraryPicker extends StatefulWidget {
  const AudioLibraryPicker({super.key, required this.beforePreview, this.bulkLimit = 0});
  final Future<void> Function() beforePreview;
  final int bulkLimit;

  @override
  State<AudioLibraryPicker> createState() => _AudioLibraryPickerState();
}

class _AudioLibraryPickerState extends State<AudioLibraryPicker> with WidgetsBindingObserver {
  static const channel = MethodChannel('audioxpert/soundboard_support');
  final search = TextEditingController();
  List<LibraryAudio> tracks = [];
  bool loading = true;
  bool permissionDenied = false;
  bool nameSort = false;
  String? error;
  AudioPlayer? preview;
  StreamSubscription<PlayerState>? previewStates;
  Directory? previewDirectory;
  String? previewUri;
  bool previewBusy = false;
  int previewGeneration = 0;
  final selected = <String, LibraryAudio>{};
  bool get bulk => widget.bulkLimit > 0;

  void toggleSelection(LibraryAudio track) {
    if (selected.containsKey(track.uri)) {
      setState(() => selected.remove(track.uri));
    } else if (selected.length < widget.bulkLimit) {
      setState(() => selected[track.uri] = track);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Only ${widget.bulkLimit} empty pads available.')));
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    search.addListener(searchChanged);
    unawaited(load());
  }

  void searchChanged() {
    if (mounted) setState(() {});
  }

  Future<void> load({bool ask = false}) async {
    if (!mounted) return;
    setState(() { loading = true; error = null; });
    try {
      final rows = await channel.invokeListMethod<dynamic>('listAudio', {
        'requestPermission': ask,
      });
      if (!mounted) return;
      setState(() {
        permissionDenied = rows == null;
        tracks = (rows ?? []).map((r) => LibraryAudio.fromMap(r as Map)).toList();
        tracks.sort((a, b) => b.added.compareTo(a.added));
      });
    } catch (_) {
      if (mounted) setState(() => error = 'Could not read the audio library. Try Browse Folders.');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> stopPreview() async {
    previewGeneration++;
    final player = preview;
    final subscription = previewStates;
    final directory = previewDirectory;
    preview = null;
    previewStates = null;
    previewDirectory = null;
    previewUri = null;
    if (mounted) setState(() {});
    try { await subscription?.cancel(); } catch (_) {}
    try { await player?.dispose(); } catch (_) {}
    try { await directory?.delete(recursive: true); } catch (_) {}
  }

  Future<void> togglePreview(LibraryAudio track) async {
    if (previewBusy) return;
    if (previewUri == track.uri) {
      await stopPreview();
      return;
    }
    setState(() => previewBusy = true);
    await stopPreview();
    if (!mounted) return;
    final generation = ++previewGeneration;
    Directory? local;
    AudioPlayer? player;
    StreamSubscription<PlayerState>? subscription;
    try {
      await widget.beforePreview();
      if (!mounted || generation != previewGeneration) return;
      final cache = await getTemporaryDirectory();
      local = await cache.createTemp('soundboard_preview_');
      final extension = track.name.split('.').last.toLowerCase();
      final path = '${local.path}/audio.$extension';
      await channel.invokeMethod<bool>('copyLibraryAudio', {'uri': track.uri, 'destination': path});
      if (!mounted || generation != previewGeneration) return;
      player = AudioPlayer();
      await player.setFilePath(path).timeout(const Duration(seconds: 12));
      if (!mounted || generation != previewGeneration) return;
      final activePlayer = player;
      subscription = player.playerStateStream.listen((state) {
        if (state.processingState == ProcessingState.completed &&
            mounted && generation == previewGeneration) {
          unawaited(stopPreview());
        }
      });
      preview = player;
      previewStates = subscription;
      previewDirectory = local;
      previewUri = track.uri;
      player = null;
      subscription = null;
      local = null;
      unawaited(activePlayer.play().catchError((Object _) {
        if (mounted && generation == previewGeneration) {
          unawaited(stopPreview());
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Unable to preview this audio.')));
        }
      }));
    } catch (_) {
      if (mounted && generation == previewGeneration) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Unable to preview this audio.')));
      }
    } finally {
      try { await subscription?.cancel(); } catch (_) {}
      try { await player?.dispose(); } catch (_) {}
      try { await local?.delete(recursive: true); } catch (_) {}
      if (mounted) setState(() => previewBusy = false);
    }
  }

  Future<void> choose(AudioPickerChoice choice) async {
    if (previewBusy) return;
    setState(() => previewBusy = true);
    await stopPreview();
    if (mounted) Navigator.pop(context, choice);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      unawaited(stopPreview());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    search.removeListener(searchChanged);
    search.dispose();
    // Avoid setState during disposal; in-flight previews check generation.
    previewGeneration++;
    final player = preview;
    final sub = previewStates;
    final directory = previewDirectory;
    unawaited(() async {
      try { await sub?.cancel(); } catch (_) {}
      try { await player?.dispose(); } catch (_) {}
      try { await directory?.delete(recursive: true); } catch (_) {}
    }());
    super.dispose();
  }

  String time(int ms) {
    final seconds = ms ~/ 1000;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final q = search.text.trim().toLowerCase();
    final filtered = tracks.where((t) => t.name.toLowerCase().contains(q) ||
        t.folder.toLowerCase().contains(q)).toList();
    if (nameSort) filtered.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return OrchidRouteTheme(builder: (context) => Scaffold(
      appBar: AppBar(title: Text(bulk ? 'Bulk audio import' : 'Select audio'), actions: [
        IconButton(tooltip: 'Refresh audio library', icon: const Icon(Icons.refresh),
          onPressed: loading ? null : () => load()),
      ]),
      body: OrchidSurface(child: SafeArea(top: false, child: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: OutlinedButton.icon(
            onPressed: previewBusy ? null : () => choose(const AudioPickerChoice.folder()),
            icon: const Icon(Icons.folder_open),
            label: Text(bulk ? 'Browse Folders (multiple files)' : 'Browse Folders'),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
          )),
        const Divider(height: 1),
        if (loading) const Expanded(child: Center(child: CircularProgressIndicator()))
        else if (permissionDenied || error != null)
          Expanded(child: Center(child: Padding(padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.library_music_outlined, size: 42),
              const SizedBox(height: 12),
              Text(error ?? 'Allow access to audio files and their names, folders and durations to find and preview songs on this device. Audio stays local and is not uploaded by Soundboard X.',
                textAlign: TextAlign.center),
              const SizedBox(height: 12),
              if (permissionDenied)
                FilledButton(onPressed: () => load(ask: true), child: const Text('Allow audio access'))
              else OutlinedButton(onPressed: () => load(), child: const Text('Try again')),
              const SizedBox(height: 8),
              const Text('You can still use Browse Folders without this permission.',
                textAlign: TextAlign.center),
            ]),
          )))
        else ...[
          Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(controller: search, decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search), hintText: 'Search songs or folders',
              border: OutlineInputBorder(), isDense: true))),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              Expanded(child: Text('All audio · ${filtered.length}')),
              DropdownButton<bool>(value: nameSort, items: const [
                DropdownMenuItem(value: false, child: Text('Recently added')),
                DropdownMenuItem(value: true, child: Text('Name A–Z')),
              ], onChanged: (value) {
                if (value != null) setState(() => nameSort = value);
              }),
            ])),
          Expanded(child: filtered.isEmpty
            ? const Center(child: Text('No audio found. Try Browse Folders.'))
            : ListView.builder(itemCount: filtered.length, itemBuilder: (context, i) {
                final track = filtered[i];
                return ListTile(
                  leading: bulk ? Checkbox(value: selected.containsKey(track.uri),
                    onChanged: previewBusy ? null : (_) => toggleSelection(track))
                    : const Icon(Icons.music_note),
                  title: Text(track.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${track.folder.isEmpty ? "Audio" : track.folder} · ${time(track.duration)}',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: previewBusy ? null : () {
                    if (bulk) { toggleSelection(track); }
                    else { unawaited(choose(AudioPickerChoice.song(track))); }
                  },
                  trailing: IconButton(
                    tooltip: previewUri == track.uri ? 'Stop preview' : 'Preview',
                    onPressed: previewBusy ? null : () => togglePreview(track),
                    icon: Icon(previewUri == track.uri ? Icons.stop_circle_outlined : Icons.play_circle_outline),
                  ),
                );
              })),
        ],
        if (bulk) Padding(padding: const EdgeInsets.all(12), child: Row(children: [
          Expanded(child: Text('${selected.length} / ${widget.bulkLimit} selected')),
          FilledButton(onPressed: previewBusy || selected.isEmpty ? null : () =>
            choose(AudioPickerChoice.bulk(selected.values.toList())), child: const Text('Import selected')),
        ])),
      ]))),
    ));
  }
}
