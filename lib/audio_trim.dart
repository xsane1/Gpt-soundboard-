import 'dart:async';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

class TrimRange {
  const TrimRange(this.startMs, this.endMs);
  final int startMs;
  // Null means the original end of the file.
  final int? endMs;
}

String trimTime(int ms) {
  final minutes = ms ~/ 60000;
  final seconds = (ms ~/ 1000 % 60).toString().padLeft(2, '0');
  final fraction = (ms % 1000).toString().padLeft(3, '0');
  return '$minutes:$seconds.$fraction';
}

class AudioTrimEditor extends StatefulWidget {
  const AudioTrimEditor({super.key, required this.path, required this.initial,
    required this.volume});
  final String path;
  final TrimRange initial;
  final double volume;

  @override
  State<AudioTrimEditor> createState() => _AudioTrimEditorState();
}

class _AudioTrimEditorState extends State<AudioTrimEditor> {
  final player = AudioPlayer();
  StreamSubscription<PlayerState>? subscription;
  int total = 0;
  int start = 0;
  int end = 0;
  bool busy = true;
  bool playing = false;
  String? error;
  int get minimum => total < 100 ? total : 100;

  @override
  void initState() {
    super.initState();
    subscription = player.playerStateStream.listen((state) {
      if (!mounted) return;
      final audible = state.playing && state.processingState != ProcessingState.completed;
      if (audible != playing) setState(() => playing = audible);
      if (state.processingState == ProcessingState.completed) {
        unawaited(player.pause().catchError((Object _) {}));
      }
    });
    unawaited(load());
  }

  Future<void> load() async {
    try {
      final duration = await player.setFilePath(widget.path)
          .timeout(const Duration(seconds: 12));
      if (!mounted) return;
      final length = duration?.inMilliseconds ?? 0;
      if (length <= 0) throw StateError('Unknown audio duration');
      setState(() {
        total = length;
        final gap = minimum;
        start = widget.initial.startMs.clamp(0, total - gap).toInt();
        end = (widget.initial.endMs ?? total).clamp(start + gap, total).toInt();
        busy = false;
      });
    } catch (_) {
      if (mounted) setState(() {
        error = 'Could not read audio duration.';
        busy = false;
      });
    }
  }

  Future<void> preview() async {
    if (busy || total == 0) return;
    setState(() => busy = true);
    try {
      final wasPlaying = playing;
      await player.pause().timeout(const Duration(seconds: 4));
      if (!wasPlaying) {
        // Reopen the original file so repeated previews never stack clips.
        await player.setFilePath(widget.path).timeout(const Duration(seconds: 12));
        if (!mounted) return;
        await player.setClip(start: Duration(milliseconds: start),
          end: end == total ? null : Duration(milliseconds: end))
            .timeout(const Duration(seconds: 8));
        await player.setLoopMode(LoopMode.off);
        await player.setVolume(widget.volume);
        await player.seek(Duration.zero);
        if (!mounted) return;
        unawaited(player.play().catchError((Object _) {
          if (mounted) setState(() => error = 'Could not preview audio.');
        }));
      }
    } catch (_) {
      if (mounted) setState(() => error = 'Could not preview audio.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void adjust({required bool first, required int delta}) {
    if (busy || playing) return;
    setState(() {
      if (first) {
        start = (start + delta).clamp(0, end - minimum).toInt();
      } else {
        end = (end + delta).clamp(start + minimum, total).toInt();
      }
    });
  }

  Widget fineRow(String title, int value, bool first) => Row(children: [
    Expanded(child: Text('$title  ${trimTime(value)}',
      style: const TextStyle(fontWeight: FontWeight.w600))),
    IconButton(
      tooltip: 'Move $title earlier by 0.1 seconds',
      onPressed: busy || playing ? null : () => adjust(first: first, delta: -100),
      icon: const Icon(Icons.remove_circle_outline)),
    IconButton(
      tooltip: 'Move $title later by 0.1 seconds',
      onPressed: busy || playing ? null : () => adjust(first: first, delta: 100),
      icon: const Icon(Icons.add_circle_outline)),
  ]);

  @override
  void dispose() {
    unawaited(subscription?.cancel() ?? Future<void>.value());
    unawaited(player.dispose().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Trim audio'),
    content: SingleChildScrollView(child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Select the part you want to play. The original file stays unchanged.'),
        if (total == 0 && busy)
          const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
        if (total > 0) ...[
          const SizedBox(height: 16),
          Text('Original duration: ${trimTime(total)}'),
          RangeSlider(
            values: RangeValues(start.toDouble(), end.toDouble()),
            max: total.toDouble(),
            onChanged: busy || playing ? null : (range) {
              setState(() {
                start = range.start.round().clamp(0, total - minimum).toInt();
                end = range.end.round().clamp(start + minimum, total).toInt();
              });
            },
          ),
          fineRow('Start', start, true),
          fineRow('End', end, false),
          Text('Playback length: ${trimTime(end - start)}'),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: OutlinedButton.icon(
              onPressed: busy ? null : preview,
              icon: Icon(playing ? Icons.stop : Icons.play_arrow),
              label: Text(playing ? 'Stop' : 'Preview'),
            )),
            const SizedBox(width: 8),
            TextButton(onPressed: busy || playing ? null : () {
              setState(() { start = 0; end = total; });
            }, child: const Text('Reset')),
          ]),
        ],
        if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
      ],
    )),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(
        onPressed: busy || total == 0 ? null : () =>
          Navigator.pop(context, TrimRange(start, end == total ? null : end)),
        child: const Text('Apply'),
      ),
    ],
  );
}
