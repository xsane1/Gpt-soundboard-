import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

class TrimRange {
  const TrimRange(this.startMs, this.endMs);
  final int startMs;
  // Null means the original end of the file.
  final int? endMs;
}

String trimTime(int ms) {
  final minutes = (ms ~/ 60000).toString().padLeft(2, '0');
  final seconds = (ms ~/ 1000 % 60).toString().padLeft(2, '0');
  final fraction = (ms % 1000).toString().padLeft(3, '0');
  return '$minutes:$seconds.$fraction';
}

// Keep the waveform and the touchable cutting handles in separate lanes.
const double _trimHandleLaneTop = 130;
const double _trimHandleCenterY = 151;
const double _trimWaveformHeight = 187;

List<double?> _trimHandleCenters(double startX, double endX, double width) {
  double? center(double x) {
    if (x < -.1 || x > width + .1) return null;
    final inset = width < 26 ? width / 2 : 13.0;
    return x.clamp(inset, width - inset).toDouble();
  }
  var a = center(startX);
  var b = center(endX);
  // When cuts are close together, keep the two grip centers distinct.
  // Connector lines still point to the exact cutting positions.
  if (a != null && b != null && width >= 64 && b - a < 38) {
    final left = ((a + b - 38) / 2).clamp(13.0, width - 51).toDouble();
    a = left;
    b = left + 38;
  }
  return [a, b];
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
  Timer? positionTimer;
  bool playRequested = false;
  int total = 0, start = 0, end = 0, position = 0;
  int clipOffset = 0;
  int zoom = 1;
  double windowStart = 0;
  bool busy = true, playing = false, clipped = false, loop = false;
  bool waveformLoading = true;
  bool draggingCursor = false;
  String? dragTarget;
  double handleDragOriginX = 0;
  int handleDragOriginMs = 0;
  String? error;
  List<double> waveform = const [];
  int get minimum => total < 100 ? total : 100;
  double get span => total / zoom;
  bool get canEdit => !busy && total > 0 && !(clipped && playing);
  bool get dark => Theme.of(context).brightness == Brightness.dark;
  Color get blue => dark ? const Color(0xff9bbaff) : const Color(0xff315baf);
  Color get green => dark ? const Color(0xff72ddb0) : const Color(0xff16805c);
  Color get red => dark ? const Color(0xffffa2a2) : const Color(0xffbd4141);

  @override
  void initState() {
    super.initState();
    subscription = player.playerStateStream.listen((state) {
      if (!mounted) return;
      final active = state.playing && state.processingState != ProcessingState.completed;
      if (active != playing) setState(() => playing = active);
      if (state.processingState == ProcessingState.completed) handleCompletion();
    });
    // Read the actual player's position rather than depending on stream
    // delivery; this also keeps clipped playback on the original time scale.
    positionTimer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (!mounted || busy || !playRequested) return;
      if (player.processingState == ProcessingState.completed) {
        handleCompletion();
        return;
      }
      if (!player.playing || player.processingState != ProcessingState.ready ||
          draggingCursor || total == 0) return;
      final next = (player.position.inMilliseconds + clipOffset)
          .clamp(clipped ? start : 0, clipped ? end : total).toInt();
      if (next == position) return;
      setState(() {
        position = next;
        if (dragTarget == null && (position < windowStart || position > windowStart + span)) {
          centerWindow(position);
        }
      });
    });
    unawaited(load());
    unawaited(loadWaveform());
  }

  void startPlayback() {
    if (!mounted || !playRequested) return;
    unawaited(player.play().catchError((Object _) {
      if (mounted && playRequested) {
        setState(() { playRequested = false; error = 'Could not play audio.'; });
      }
    }));
  }

  void handleCompletion() {
    if (!mounted || busy || !playRequested) return;
    if (clipped && loop) {
      // Native LoopMode.one is preferred. Some decoders may still report
      // completion, so restart only while the user still requests playback.
      unawaited(restartSelection());
    } else {
      playRequested = false;
      setState(() { position = clipped ? end : total; playing = false; });
      unawaited(player.pause().catchError((Object _) {}));
    }
  }

  Future<void> restartSelection() async {
    if (!mounted || busy || !playRequested || !loop || !clipped) return;
    setState(() => busy = true);
    try {
      await player.pause().timeout(const Duration(seconds: 4));
      await player.seek(Duration.zero).timeout(const Duration(seconds: 5));
      if (!mounted || !playRequested || !loop) return;
      setState(() { position = start; centerWindow(start); });
      startPlayback();
    } catch (_) {
      if (mounted) setState(() { playRequested = false; error = 'Could not repeat selection.'; });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> loadWaveform() async {
    try {
      final values = await const MethodChannel('audioxpert/soundboard_support')
          .invokeListMethod<num>('readWaveform', {'path': widget.path})
          .timeout(const Duration(seconds: 30));
      if (!mounted) return;
      setState(() => waveform = (values ?? []).map((v) =>
        v.toDouble().clamp(0.0, 1.0).toDouble()).toList());
    } catch (_) {
      // Timing and playback controls remain usable without a waveform.
    } finally {
      if (mounted) setState(() => waveformLoading = false);
    }
  }

  Future<void> load() async {
    try {
      final duration = await player.setFilePath(widget.path)
          .timeout(const Duration(seconds: 12));
      await player.setVolume(widget.volume);
      if (!mounted) return;
      final length = duration?.inMilliseconds ?? 0;
      if (length <= 0) throw StateError('Unknown audio duration');
      setState(() {
        total = length;
        start = widget.initial.startMs.clamp(0, total - minimum).toInt();
        end = (widget.initial.endMs ?? total).clamp(start + minimum, total).toInt();
        position = start;
      });
      await player.seek(Duration(milliseconds: start));
    } catch (_) {
      if (mounted) setState(() => error = 'Could not read audio duration.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void centerWindow(int at) {
    windowStart = (at - span / 2).clamp(0.0, total - span).toDouble();
  }

  Future<void> reopenFull() async {
    if (!clipped) return;
    await player.pause();
    await player.setFilePath(widget.path).timeout(const Duration(seconds: 12));
    clipped = false;
    clipOffset = 0;
    await player.setLoopMode(LoopMode.off);
  }

  Future<void> playMode(bool selection) async {
    if (busy || total == 0) return;
    final stopOnly = (playing || playRequested) && clipped == selection;
    playRequested = false;
    setState(() { busy = true; error = null; });
    try {
      await player.pause().timeout(const Duration(seconds: 4));
      if (stopOnly) {
        if (mounted) setState(() {
          position = (player.position.inMilliseconds + clipOffset)
              .clamp(clipped ? start : 0, clipped ? end : total).toInt();
        });
        return;
      }
      if (selection) {
        // Always start from the original source before creating a clip.
        await player.setFilePath(widget.path).timeout(const Duration(seconds: 12));
        clipped = true;
        clipOffset = start;
        await player.setClip(start: Duration(milliseconds: start),
          end: end == total ? null : Duration(milliseconds: end))
            .timeout(const Duration(seconds: 8));
        await player.setLoopMode(loop ? LoopMode.one : LoopMode.off);
        position = start;
        await player.seek(Duration.zero);
      } else {
        await reopenFull();
        if (position >= total) position = 0;
        await player.setLoopMode(LoopMode.off);
        await player.seek(Duration(milliseconds: position));
      }
      await player.setVolume(widget.volume);
      if (!mounted) return;
      centerWindow(position);
      playRequested = true;
      startPlayback();
    } catch (_) {
      // Force the next attempt to reload the original source.
      clipped = true;
      playRequested = false;
      if (mounted) setState(() => error = 'Could not play audio.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> seekTo(int target) async {
    if (busy || total == 0) return;
    final wasPlaying = playing || playRequested;
    final keepSelection = wasPlaying && clipped && loop;
    final resumeFull = wasPlaying && clipped && !keepSelection;
    setState(() {
      busy = true;
      position = target.clamp(keepSelection ? start : 0, keepSelection ? end - 1 : total).toInt();
      if (position < windowStart || position > windowStart + span) centerWindow(position);
    });
    try {
      if (!keepSelection) await reopenFull();
      await player.seek(Duration(milliseconds: position - clipOffset)).timeout(const Duration(seconds: 5));
      if (resumeFull && position < total && mounted) {
        playRequested = true;
        startPlayback();
      } else if (resumeFull) {
        playRequested = false;
      }
    } catch (_) {
      if (mounted) setState(() => error = 'Could not seek audio.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> changeLoop(bool value) async {
    if (busy) return;
    final previous = loop;
    final switchToSelection = value && !clipped && (playing || playRequested);
    setState(() { loop = value; busy = true; });
    try {
      if (clipped) await player.setLoopMode(value ? LoopMode.one : LoopMode.off)
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      if (mounted) setState(() { loop = previous; error = 'Could not change loop mode.'; });
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (mounted && loop && switchToSelection) await playMode(true);
  }

  void setPoint(bool first, int value, {bool reveal = false}) {
    if (!canEdit) return;
    setState(() {
      if (first) {
        start = value.clamp(0, end - minimum).toInt();
      } else {
        end = value.clamp(start + minimum, total).toInt();
      }
      final at = first ? start : end;
      if (reveal && (at < windowStart || at > windowStart + span)) centerWindow(at);
    });
  }

  Future<void> editPoint(bool first) async {
    if (!canEdit) return;
    var input = trimTime(first ? start : end);
    final value = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(first ? 'Start time' : 'End time'),
        content: TextFormField(
          initialValue: input, autofocus: true,
          keyboardType: TextInputType.datetime,
          onChanged: (v) => input = v,
          decoration: const InputDecoration(labelText: 'MM:SS.mmm',
            helperText: 'Example: 01:23.450'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            final match = RegExp(r'^(\d+):(\d{1,2})(?:\.(\d{1,3}))?$').firstMatch(input.trim());
            if (match == null || int.parse(match.group(2)!) >= 60) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                const SnackBar(content: Text('Enter a valid time: MM:SS.mmm')));
              return;
            }
            final minutes = int.tryParse(match.group(1)!);
            if (minutes == null || minutes > total ~/ 60000 + 1) return;
            final ms = minutes * 60000 + int.parse(match.group(2)!) * 1000
                + int.parse((match.group(3) ?? '').padRight(3, '0'));
            Navigator.pop(dialogContext, ms);
          }, child: const Text('Set')),
        ],
      ),
    );
    if (mounted && value != null) setPoint(first, value, reveal: true);
  }

  void changeZoom(int value) {
    if (total == 0) return;
    setState(() {
      zoom = value.clamp(1, 32).toInt();
      centerWindow(position);
    });
  }

  void dragWave(double x, double y, double width, {bool begin = false}) {
    if (busy || total == 0 || width <= 0) return;
    final value = (windowStart + (x / width).clamp(0.0, 1.0) * span).round()
        .clamp(0, total).toInt();
    if (begin) {
      final sx = (start - windowStart) / span * width;
      final ex = (end - windowStart) / span * width;
      final centers = _trimHandleCenters(sx, ex, width);
      final a = centers[0], b = centers[1];
      final startDistance = a == null ? double.infinity : (a - x).abs();
      final endDistance = b == null ? double.infinity : (b - x).abs();
      if (y >= _trimHandleLaneTop) {
        dragTarget = canEdit && (startDistance <= 24 || endDistance <= 24)
            ? (startDistance <= endDistance ? 'start' : 'end') : null;
        if (dragTarget != null) {
          handleDragOriginX = x;
          handleDragOriginMs = dragTarget == 'start' ? start : end;
        }
      } else {
        dragTarget = 'cursor';
      }
      draggingCursor = dragTarget == 'cursor';
    }
    if (dragTarget == 'start' || dragTarget == 'end') {
      // Preserve the point on touch-down even when its grip was shifted
      // away from the cutting line at the edge or near the other grip.
      final target = handleDragOriginMs + ((x - handleDragOriginX) / width * span).round();
      setPoint(dragTarget == 'start', target);
    } else if (draggingCursor) {
      setState(() => position = value);
    }
  }

  void finishDrag() {
    final seek = draggingCursor;
    draggingCursor = false;
    dragTarget = null;
    if (seek) unawaited(seekTo(position));
  }

  Widget waveformView() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(children: [
        Expanded(child: Text('Waveform · ${zoom}×')),
        IconButton(tooltip: 'Zoom out', onPressed: zoom == 1 ? null : () => changeZoom(zoom ~/ 2),
          icon: const Icon(Icons.zoom_out)),
        IconButton(tooltip: 'Zoom in', onPressed: zoom == 32 ? null : () => changeZoom(zoom * 2),
          icon: const Icon(Icons.zoom_in)),
        TextButton(onPressed: zoom == 1 ? null : () => changeZoom(1), child: const Text('Fit')),
      ]),
      if (waveformLoading) const LinearProgressIndicator(),
      LayoutBuilder(builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onTapUp: busy ? null : (event) {
            final offset = event.localPosition;
            dragWave(offset.dx, offset.dy, width, begin: true);
            finishDrag();
          },
          onHorizontalDragStart: busy ? null : (event) =>
            dragWave(event.localPosition.dx, event.localPosition.dy, width, begin: true),
          onHorizontalDragUpdate: busy ? null : (event) =>
            dragWave(event.localPosition.dx, event.localPosition.dy, width),
          onHorizontalDragEnd: (_) => finishDrag(),
          onHorizontalDragCancel: finishDrag,
          child: SizedBox(height: _trimWaveformHeight, width: width, child: CustomPaint(
            painter: _TrimWaveformPainter(waveform, total, start, end, position,
              windowStart, span, dark, blue, green, red),
          )),
        );
      }),
      if (zoom > 1) ...[
        Row(children: [
          Icon(Icons.swap_horiz, size: 16, color: blue),
          const SizedBox(width: 5),
          Expanded(child: Text('Scroll waveform',
            style: TextStyle(color: blue, fontSize: 11,
              fontWeight: FontWeight.w600, fontStyle: FontStyle.normal))),
        ]),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 5,
            activeTrackColor: dark ? const Color(0xff9bbaff) : const Color(0xff315baf),
            inactiveTrackColor: dark ? const Color(0xff52627d) : const Color(0xff939fb2),
            thumbColor: dark ? const Color(0xffb8ceff) : const Color(0xff315baf),
            overlayColor: blue.withAlpha(32),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
          ),
          child: Slider(
            value: windowStart.clamp(0.0, total - span).toDouble(),
            max: total - span,
            onChanged: (v) => setState(() => windowStart = v),
            semanticFormatterCallback: (v) => 'Waveform view ${trimTime(v.round())}',
          ),
        ),
      ],
      Text(waveformLoading ? 'Analyzing audio… You can still trim.'
        : waveform.isEmpty ? 'Waveform unavailable. Use the timeline and time controls.'
        : total > 120000 ? 'Sampled overview · drag START or END below the waveform. Use listening and time controls for exact cuts.'
        : 'Drag green START or red END below the waveform. Tap the waveform to seek.',
        style: Theme.of(context).textTheme.bodySmall),
    ],
  );

  Widget pointCard(bool first) {
    final color = first ? green : red;
    final value = first ? start : end;
    final compactText = TextButton.styleFrom(
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      foregroundColor: color,
    );
    return Expanded(child: Container(
      padding: const EdgeInsets.fromLTRB(6, 8, 6, 4),
      decoration: BoxDecoration(
        color: color.withAlpha(dark ? 14 : 9),
        border: Border.all(color: color.withAlpha(105)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 5),
          Flexible(child: Text(first ? 'START POINT' : 'END POINT', maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 10,
              fontStyle: FontStyle.normal, letterSpacing: .5))),
        ]),
        TextButton(style: compactText, onPressed: canEdit ? () => editPoint(first) : null,
          child: FittedBox(fit: BoxFit.scaleDown,
            child: Text(trimTime(value), style: TextStyle(color: color, fontSize: 17,
              fontFamily: 'monospace', fontStyle: FontStyle.normal, fontWeight: FontWeight.w700)))),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          IconButton(tooltip: 'Earlier by 0.1 second', onPressed: canEdit
            ? () => setPoint(first, value - 100, reveal: true) : null,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            padding: EdgeInsets.zero, iconSize: 20,
            icon: const Icon(Icons.remove_circle_outline)),
          const Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: Text('0.1s',
            style: TextStyle(fontSize: 10, fontStyle: FontStyle.normal)))),
          IconButton(tooltip: 'Later by 0.1 second', onPressed: canEdit
            ? () => setPoint(first, value + 100, reveal: true) : null,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            padding: EdgeInsets.zero, iconSize: 20,
            icon: const Icon(Icons.add_circle_outline)),
        ]),
        TextButton(style: compactText, onPressed: canEdit ? () => setPoint(first, position, reveal: true) : null,
          child: FittedBox(fit: BoxFit.scaleDown, child: Text(first ? 'Set Start Here' : 'Set End Here',
            style: TextStyle(color: color, fontSize: 12, fontStyle: FontStyle.normal,
              fontWeight: FontWeight.w600)))),
      ]),
    ));
  }

  Future<void> reset() async {
    if (busy || total == 0) return;
    playRequested = false;
    setState(() => busy = true);
    try {
      await player.pause();
      await reopenFull();
      await player.setLoopMode(LoopMode.off);
      await player.seek(Duration.zero);
      if (mounted) setState(() {
        start = 0; end = total; position = 0;
        zoom = 1; windowStart = 0; loop = false; error = null;
      });
    } catch (_) {
      if (mounted) setState(() => error = 'Could not reset audio.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    unawaited(subscription?.cancel() ?? Future<void>.value());
    playRequested = false;
    positionTimer?.cancel();
    unawaited(player.dispose().catchError((Object _) {}));
    super.dispose();
  }

  Widget timingSummary() {
    final minutes = total ~/ 60000;
    final seconds = total ~/ 1000 % 60;
    final hours = minutes ~/ 60;
    final durationLabel = hours > 0
        ? '${hours} hr ${minutes % 60} min ${seconds} sec'
        : '${minutes} min ${seconds} sec';
    final cursorColor = dark ? const Color(0xffffd54f) : const Color(0xffa85a00);
    Widget readout(String label, String time, String detail, Color color) {
      return Expanded(child: Semantics(
        label: '$label, $time',
        excludeSemantics: true,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          FittedBox(fit: BoxFit.scaleDown, child: Text(label,
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600,
              fontStyle: FontStyle.normal, letterSpacing: .4,
              color: Theme.of(context).colorScheme.onSurfaceVariant))),
          const SizedBox(height: 4),
          FittedBox(fit: BoxFit.scaleDown, child: Text(time,
            style: TextStyle(fontFamily: 'monospace', fontSize: 22,
              fontWeight: FontWeight.w700, fontStyle: FontStyle.normal, color: color))),
          const SizedBox(height: 2),
          FittedBox(fit: BoxFit.scaleDown, child: Text(detail,
            style: TextStyle(fontSize: 10, fontStyle: FontStyle.normal,
              color: Theme.of(context).colorScheme.onSurfaceVariant))),
        ]),
      ));
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(130),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Row(children: [
        readout('TOTAL SONG LENGTH', trimTime(total), durationLabel, blue),
        Container(height: 40, width: 1, margin: const EdgeInsets.symmetric(horizontal: 8),
          color: Theme.of(context).colorScheme.outlineVariant),
        readout('CURRENT POSITION', trimTime(position), 'MM:SS.mmm', cursorColor),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
    child: SafeArea(child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: Padding(padding: const EdgeInsets.all(16), child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: Text('Trim Audio', style: Theme.of(context).textTheme.titleLarge)),
            IconButton(tooltip: 'Cancel', onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close)),
          ]),
          // Keep the actual song length and playhead time visible while
          // scrolling the cutting controls below.
          if (total > 0) ...[
            timingSummary(),
            const SizedBox(height: 8),
          ],
          Flexible(child: SingleChildScrollView(child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('The original audio file stays unchanged.'),
              if (total == 0 && busy) const Padding(padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator())),
              if (total > 0) ...[
                const SizedBox(height: 8),
                waveformView(),
                const SizedBox(height: 8),
                Row(children: [
                  IconButton(tooltip: 'Back 5 seconds', onPressed: busy ? null : () => seekTo(position - 5000),
                    icon: const Icon(Icons.replay_5)),
                  Expanded(child: FilledButton.icon(
                    onPressed: busy ? null : () => playMode(loop),
                    icon: Icon(playing && clipped == loop ? Icons.pause : Icons.play_arrow),
                    label: Text(playing && clipped == loop ? 'Pause' : loop ? 'Play Loop' : 'Play'),
                  )),
                  IconButton(tooltip: 'Forward 5 seconds', onPressed: busy ? null : () => seekTo(position + 5000),
                    icon: const Icon(Icons.forward_5)),
                ]),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero, dense: true,
                  title: const Text('Loop selection'),
                  subtitle: const Text('Repeat between Start and End'),
                  value: loop, onChanged: busy ? null : (v) => changeLoop(v ?? false)),
                Row(crossAxisAlignment: CrossAxisAlignment.start,
                  children: [pointCard(true), const SizedBox(width: 8), pointCard(false)]),
                const SizedBox(height: 12),
                if (clipped && playing) const Text('Pause the preview to edit cutting points.',
                  textAlign: TextAlign.center),
                Row(children: [
                  const Expanded(child: Text('Trimmed duration')),
                  Text(trimTime(end - start), style: TextStyle(
                    fontSize: 20, color: blue, fontWeight: FontWeight.bold)),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: OutlinedButton.icon(
                    onPressed: busy ? null : () => playMode(true),
                    icon: Icon(playing && clipped ? Icons.stop : Icons.play_arrow),
                    label: Text(playing && clipped ? 'Stop Preview' : 'Preview Trim'),
                  )),
                  TextButton(onPressed: busy ? null : reset, child: const Text('Reset')),
                ]),
              ],
              if (error != null) Padding(padding: const EdgeInsets.only(top: 8),
                child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            ],
          ))),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: busy || total == 0 ? null : () =>
              Navigator.pop(context, TrimRange(start, end == total ? null : end)),
            icon: const Icon(Icons.content_cut), label: const Text('Apply Trim')),
        ],
      )),
    )),
  );
}

class _TrimWaveformPainter extends CustomPainter {
  const _TrimWaveformPainter(this.peaks, this.total, this.start, this.end,
    this.position, this.windowStart, this.span, this.dark, this.blue, this.green, this.red);
  final List<double> peaks;
  final int total, start, end, position;
  final double windowStart, span;
  final bool dark;
  final Color blue, green, red;

  @override
  void paint(Canvas canvas, Size size) {
    if (total <= 0 || span <= 0 || size.width <= 0) return;
    final width = size.width;
    const top = 20.0, bottom = 105.0, center = (top + bottom) / 2;
    double x(num time) => (time - windowStart) / span * width;
    double safe(double value) => value.clamp(0.0, width).toDouble();
    final area = Rect.fromLTRB(0, top, width, bottom);
    final left = safe(x(start)), right = safe(x(end));
    final muted = dark ? const Color(0xff9ba3b4) : const Color(0xff697386);
    void label(String text, double dx, double dy, Color color, {double font = 10}) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: TextStyle(color: color, fontSize: font,
          fontWeight: FontWeight.w600)), textDirection: TextDirection.ltr)..layout();
      painter.paint(canvas, Offset((dx - painter.width / 2)
        .clamp(0.0, (width - painter.width).clamp(0.0, width)).toDouble(), dy));
      painter.dispose();
    }
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(area, const Radius.circular(7)));
    canvas.drawRect(area, Paint()..color = dark ? const Color(0xff272d39) : const Color(0xffe7ebf1));
    if (right > left) canvas.drawRect(Rect.fromLTRB(left, top, right, bottom),
      Paint()..color = blue.withAlpha(dark ? 55 : 32));
    final grid = Paint()..color = muted.withAlpha(50)..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final dx = width * i / 4;
      canvas.drawLine(Offset(dx, top), Offset(dx, bottom), grid);
    }
    canvas.drawLine(Offset(0, center), Offset(width, center), grid);
    if (peaks.isNotEmpty) {
      final first = (windowStart / total * peaks.length).floor().clamp(0, peaks.length - 1).toInt();
      final last = ((windowStart + span) / total * peaks.length).ceil().clamp(first + 1, peaks.length).toInt();
      final step = total / peaks.length / span * width;
      final paint = Paint()..strokeWidth = step.clamp(0.8, 3.0).toDouble()..strokeCap = StrokeCap.round;
      for (var i = first; i < last; i++) {
        final t = (i + .5) * total / peaks.length;
        final dx = safe(x(t));
        final h = (peaks[i] * 37).clamp(0.5, 37.0).toDouble();
        paint.color = t >= start && t <= end ? blue : muted.withAlpha(135);
        canvas.drawLine(Offset(dx, center - h), Offset(dx, center + h), paint);
      }
    }
    canvas.restore();
    final centers = _trimHandleCenters(x(start), x(end), width);
    void marker(int time, double? handleX, Color color, String name) {
      if (handleX == null) return;
      final dx = safe(x(time));
      final paint = Paint()..color = color..strokeWidth = 2;
      canvas.drawLine(Offset(dx, top), Offset(dx, bottom), paint);
      // Leave the time scale unobstructed and connect the lower grip to
      // the true cut position with a short angled indicator in its own lane.
      canvas.drawLine(Offset(dx, _trimHandleLaneTop), Offset(handleX, _trimHandleCenterY - 14), paint);
      canvas.drawRRect(RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(handleX, _trimHandleCenterY), width: 26, height: 28),
        const Radius.circular(5)), paint);
      final grip = Paint()..color = (dark ? const Color(0xff1c2431) : Colors.white)..strokeWidth = 1.5;
      for (final offset in [-4.0, 0.0, 4.0]) {
        canvas.drawLine(Offset(handleX + offset, _trimHandleCenterY - 6),
          Offset(handleX + offset, _trimHandleCenterY + 6), grip);
      }
      label(name, handleX, _trimHandleCenterY + 16, color);
    }
    marker(start, centers[0], green, 'START');
    marker(end, centers[1], red, 'END');
    final cursor = x(position);
    if (cursor >= 0 && cursor <= width) {
      // A warm playhead contrasts with the blue waveform and both trim markers.
      final cursorColor = dark ? const Color(0xffffd54f) : const Color(0xffa85a00);
      final paint = Paint()..color = cursorColor..strokeWidth = 2.5;
      canvas.drawLine(Offset(cursor, top), Offset(cursor, bottom + 3), paint);
      canvas.drawPath(Path()..moveTo(cursor - 5, bottom + 5)
        ..lineTo(cursor + 5, bottom + 5)..lineTo(cursor, bottom - 2)..close(), paint);
    }
    for (var i = 0; i <= 4; i++) {
      label(trimTime((windowStart + span * i / 4).round()).split('.').first,
        width * i / 4, 113, muted, font: 9);
    }
  }

  @override
  bool shouldRepaint(covariant _TrimWaveformPainter old) =>
    old.peaks != peaks || old.total != total || old.start != start || old.end != end ||
    old.position != position || old.windowStart != windowStart || old.span != span ||
    old.dark != dark || old.blue != blue || old.green != green || old.red != red;
}
