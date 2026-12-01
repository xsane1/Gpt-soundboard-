import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  List<double> waveform = const [];
  bool waveformLoading = true;
  bool? dragStartHandle;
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
    unawaited(loadWaveform());
  }

  Future<void> loadWaveform() async {
    try {
      final values = await const MethodChannel('audioxpert/soundboard_support')
          .invokeListMethod<num>('readWaveform', {'path': widget.path})
          .timeout(const Duration(seconds: 30));
      if (!mounted) return;
      setState(() => waveform = (values ?? []).map((v) => v.toDouble().clamp(0.0, 1.0).toDouble()).toList());
    } catch (_) {
      // Manual trim remains available when a codec cannot be analyzed.
    } finally {
      if (mounted) setState(() => waveformLoading = false);
    }
  }

  void dragWaveform(double x, double width, {bool begin = false}) {
    if (busy || playing || total <= 0 || width <= 0) return;
    final ms = (x / width * total).round().clamp(0, total).toInt();
    if (begin || dragStartHandle == null) {
      dragStartHandle = (ms - start).abs() <= (ms - end).abs();
    }
    setState(() {
      if (dragStartHandle == true) {
        start = ms.clamp(0, end - minimum).toInt();
      } else {
        end = ms.clamp(start + minimum, total).toInt();
      }
    });
  }

  Widget waveformView() {
    if (waveformLoading) return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(total > 120000 ? 'Preparing sampled waveform…' : 'Analyzing audio waveform…'),
        const SizedBox(height: 8), const LinearProgressIndicator(),
        const SizedBox(height: 5),
        const Text('You can trim or preview while loading.', style: TextStyle(fontSize: 11)),
      ]),
    );
    if (waveform.isEmpty) return const Padding(
      padding: EdgeInsets.symmetric(vertical: 8),
      child: Text('Waveform unavailable. Use the trim slider below.'),
    );
    return Padding(padding: const EdgeInsets.only(top: 8), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Builder(builder: (waveContext) {
          void drag(double x, {bool begin = false}) {
            final box = waveContext.findRenderObject();
            if (box is RenderBox && box.hasSize) {
              dragWaveform(x, box.size.width, begin: begin);
            }
          }
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: busy || playing ? null : (event) =>
              drag(event.localPosition.dx, begin: true),
            onHorizontalDragUpdate: busy || playing ? null : (event) =>
              drag(event.localPosition.dx),
            onHorizontalDragEnd: (_) => dragStartHandle = null,
            onHorizontalDragCancel: () => dragStartHandle = null,
            child: SizedBox(
              width: 300, height: 100,
              child: CustomPaint(painter: _TrimWaveformPainter(
                waveform, start / total, end / total)),
            ),
          );
        }),
        const SizedBox(height: 5),
        Text(total > 120000
          ? 'Sampled overview · Use the slider for precise trimming.'
          : 'Drag either purple handle to trim.',
          style: const TextStyle(fontSize: 11)),
      ],
    ));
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
          waveformView(),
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

class _TrimWaveformPainter extends CustomPainter {
  const _TrimWaveformPainter(this.peaks, this.start, this.end);
  final List<double> peaks;
  final double start;
  final double end;

  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty || size.width <= 0) return;
    final area = Offset.zero & size;
    final background = RRect.fromRectAndRadius(area, const Radius.circular(6));
    canvas.save();
    canvas.clipRRect(background);
    canvas.drawRect(area, Paint()..color = const Color(0xff282532));
    final left = size.width * start;
    final right = size.width * end;
    canvas.drawRect(Rect.fromLTRB(left, 0, right, size.height),
      Paint()..color = const Color(0xff3c3350));
    final center = size.height / 2;
    final barWidth = size.width / peaks.length;
    final paint = Paint()..strokeWidth = barWidth.clamp(.5, 2.0).toDouble()
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < peaks.length; i++) {
      final x = (i + .5) * barWidth;
      final height = (peaks[i] * (center - 9)).clamp(.5, center - 9).toDouble();
      paint.color = x >= left && x <= right
        ? const Color(0xffc6afff) : const Color(0xff666070);
      canvas.drawLine(Offset(x, center - height), Offset(x, center + height), paint);
    }
    final handle = Paint()..color = const Color(0xffe1caff)..strokeWidth = 2;
    for (final x in [left, right]) {
      final safeX = x.clamp(2.0, size.width > 4 ? size.width - 2 : 2.0).toDouble();
      canvas.drawLine(Offset(safeX, 0), Offset(safeX, size.height), handle);
      canvas.drawRRect(RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(safeX, center), width: 7, height: 22),
        const Radius.circular(3)), handle);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TrimWaveformPainter oldDelegate) =>
    oldDelegate.peaks != peaks || oldDelegate.start != start || oldDelegate.end != end;
}
