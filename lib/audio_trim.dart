import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'orchid_ui.dart';

class TrimRange {
  const TrimRange(this.startMs, this.endMs);
  final int startMs;
  // Null means the original end of the file.
  final int? endMs;
}

// Share original-file time coordinates and MP3 index seeking between the
// trim editor and trimmed pads. Untrimmed pads keep their fast default load.
UriAudioSource trimOriginalSource(String path) {
  if (path.toLowerCase().endsWith('.mp3')) {
    return ProgressiveAudioSource(Uri.file(path),
      options: const ProgressiveAudioSourceOptions(
        androidExtractorOptions: AndroidExtractorOptions(
          mp3Flags: AndroidExtractorOptions.flagMp3EnableIndexSeeking)));
  }
  return AudioSource.uri(Uri.file(path));
}

Future<void> loadTrimClip(AudioPlayer player, String path, int startMs,
    int? endMs) async {
  // Construct from the original file, never from an old clipped timeline.
  await player.setAudioSource(
    ClippingAudioSource(child: trimOriginalSource(path),
      start: Duration(milliseconds: startMs),
      end: endMs == null ? null : Duration(milliseconds: endMs)),
    initialPosition: Duration.zero,
  ).timeout(const Duration(seconds: 20));
}

String trimTime(int ms) {
  final minutes = (ms ~/ 60000).toString().padLeft(2, '0');
  final seconds = (ms ~/ 1000 % 60).toString().padLeft(2, '0');
  final fraction = (ms % 1000).toString().padLeft(3, '0');
  return '$minutes:$seconds.$fraction';
}

// Keep the waveform and the touchable cutting handles in separate lanes.
const double _trimHandleLaneInset = 32;
const double _trimHandleCenterInset = 19;
// Extend the actual hit area above the narrow painted grip, without taking
// extra waveform space. Touches in the ruler/lower lane never seek the cursor.
const double _trimHandleTouchInset = 47;
const double _trimCutLineTouchWidth = 12;

List<double?> _trimHandleCenters(double startX, double endX, double width) {
  double? center(double x) {
    if (x < -.1 || x > width + .1) return null;
    final inset = width < 22 ? width / 2 : 11.0;
    return x.clamp(inset, width - inset).toDouble();
  }
  var a = center(startX);
  var b = center(endX);
  // When cuts are close together, keep the two grip centers distinct.
  // Connector lines still point to the exact cutting positions.
  if (a != null && b != null && width >= 60 && b - a < 32) {
    final left = ((a + b - 32) / 2).clamp(11.0, width - 43).toDouble();
    a = left;
    b = left + 32;
  }
  return [a, b];
}

// Lower grips own their separate lane. In the waveform, the thin marker
// stays draggable even when it is exactly aligned with a cut line.
String? _trimTouchTarget(double x, double y, double width, double height,
    double startX, double endX, double markerX) {
  if (y >= height - _trimHandleTouchInset) {
    final centers = _trimHandleCenters(startX, endX, width);
    final a = centers[0], b = centers[1];
    final startDistance = a == null ? double.infinity : (a - x).abs();
    final endDistance = b == null ? double.infinity : (b - x).abs();
    if (startDistance <= 28 || endDistance <= 28) {
      return startDistance <= endDistance ? 'start' : 'end';
    }
    return null;
  }
  bool visible(double dx) => dx >= 0 && dx <= width;
  if (visible(markerX) && (x - markerX).abs() <= 9) return 'cursor';
  final leftDistance = visible(startX) ? (x - startX).abs() : double.infinity;
  final rightDistance = visible(endX) ? (x - endX).abs() : double.infinity;
  if (leftDistance <= _trimCutLineTouchWidth || rightDistance <= _trimCutLineTouchWidth) {
    return leftDistance <= rightDistance ? 'start' : 'end';
  }
  return 'cursor';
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
  // The marking cursor is independent of the moving native playback clock.
  // Only an explicit seek/drag, Mark current or Reset changes it.
  // Playback controls and trim-range edits must never write this timestamp.
  int markerPosition = 0;
  int clipOffset = 0, clipEnd = 0;
  bool get rangePending => clipped
      ? clipOffset != start || clipEnd != end
      : start != 0 || end != total;
  bool busy = true, playing = false, clipped = false, loop = false;
  // An explicit marker seek auditions the original. Editing either cut
  // selects the trim for the next Play; no audio starts just from editing.
  bool auditionSelection = false, auditionBeforeDrag = false;
  bool waveformLoading = true;
  bool draggingCursor = false;
  String? dragTarget;
  Offset? waveTapDown;
  int markerBeforeDrag = 0, startBeforeDrag = 0, endBeforeDrag = 0;
  double handleDragOriginX = 0, handleDragVisualOriginX = 0;
  int handleDragOriginMs = 0;
  String? error;
  List<double> waveform = const [];
  _WaveformPeakIndex? peakIndex;
  int waveformBinMs = 10;
  List<_QuietRange> quietRanges = const [];
  int zoomMs = 0, detailStart = 0; // 0 = full original timeline.
  bool get fullView => zoomMs == 0;
  int get detailSpan => fullView ? math.max(1, total)
      : math.min(zoomMs, math.max(1, total));
  int get maximumDetailStart => math.max(0, total - detailSpan);
  void centerDetail(int time) {
    detailStart = (time - detailSpan ~/ 2).clamp(0, maximumDetailStart).toInt();
  }
  void changeZoom(int value) {
    if (!canEdit || dragTarget != null) return;
    setState(() { zoomMs = value; centerDetail(markerPosition); });
  }
  void panDetail(bool forward) {
    if (!canEdit || dragTarget != null) return;
    setState(() => detailStart = (detailStart + (forward ? detailSpan : -detailSpan))
        .clamp(0, maximumDetailStart).toInt());
  }
  int get minimum => total < 100 ? total : 100;
  double get span => total.toDouble();
  bool get canEdit => !busy && total > 0;
  int get absolutePlayerPosition => (player.position.inMilliseconds + clipOffset)
      .clamp(clipped ? clipOffset : 0, clipped ? clipEnd : total).toInt();
  bool validMarker(bool first) => first
      ? markerPosition >= 0 && markerPosition <= end - minimum
      : markerPosition >= start + minimum && markerPosition <= total;
  bool get dark => Theme.of(context).brightness == Brightness.dark;
  Color get blue => dark ? const Color(0xffe6ad83) : const Color(0xff435385);
  Color get green => dark ? const Color(0xff72ddb0) : const Color(0xff0c6040);
  Color get red => dark ? const Color(0xffffa2a2) : const Color(0xff963039);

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
      final next = absolutePlayerPosition;
      if (next == position) return;
      setState(() {
        position = next;
      });
    });
    unawaited(load());
    // One native decode per editor opening, reused at every zoom level.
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
    // Keep the current native clip valid during a handle drag. Apply the
    // new bounds once the gesture finishes, even if the old clip ended.
    if (rangePending && (dragTarget == 'start' || dragTarget == 'end')) return;
    if (clipped && loop) {
      // Native LoopMode.one is preferred. Some decoders may still report
      // completion, so restart only while the user still requests playback.
      unawaited(restartSelection());
    } else {
      playRequested = false;
      setState(() { position = clipped ? clipEnd : total; playing = false; });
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
      setState(() { position = clipOffset; });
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
          .invokeMapMethod<String, dynamic>('readWaveform', {'path': widget.path})
          .timeout(const Duration(seconds: 70));
      if (!mounted) return;
      final interval = values?['binMs'];
      final raw = values?['peaks'];
      if (interval is! int || interval <= 0 || raw is! List<num> || raw.isEmpty) return;
      final peaks = raw.map((v) => v.isFinite && v >= 0
          ? v.toDouble().clamp(0.0, 1.0).toDouble() : -1.0).toList(growable: false);
      setState(() {
        waveformBinMs = interval;
        waveform = peaks;
        peakIndex = _WaveformPeakIndex(peaks);
        quietRanges = _findQuietRanges(peaks, interval);
      });
    } catch (e) {
      debugPrint('Soundboard waveform: $e');
      // One attempt only. Timing and playback stay available.
    } finally {
      if (mounted) setState(() => waveformLoading = false);
    }
  }

  Future<void> load() async {
    try {
      final duration = await player.setAudioSource(trimOriginalSource(widget.path))
          .timeout(const Duration(seconds: 12));
      await player.setVolume(widget.volume);
      if (!mounted) return;
      final length = duration?.inMilliseconds ?? 0;
      if (length <= 0) throw StateError('Unknown audio duration');
      setState(() {
        total = length;
        start = widget.initial.startMs.clamp(0, total - minimum).toInt();
        end = (widget.initial.endMs ?? total).clamp(start + minimum, total).toInt();
        auditionSelection = start != 0 || end != total;
        // New audio begins at zero; existing trims open at their saved start.
        position = start;
        markerPosition = position;
        centerDetail(markerPosition);
      });
      await player.seek(Duration(milliseconds: position)).timeout(const Duration(seconds: 20));
      if (mounted) setState(() => position = absolutePlayerPosition);
    } catch (_) {
      if (mounted) setState(() {
        if (total > 0) position = absolutePlayerPosition;
        error = 'Could not read or seek audio. Try Play or Reset.';
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> reopenFull() async {
    if (!clipped) return;
    await player.pause();
    await player.setAudioSource(trimOriginalSource(widget.path))
        .timeout(const Duration(seconds: 12));
    clipped = false;
    clipOffset = 0;
    clipEnd = 0;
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
        // Pausing only updates the audible playback position. Keep the
        // independently positioned cutting marker exactly where the user put it.
        if (mounted) setState(() => position = absolutePlayerPosition);
        return;
      }
      auditionSelection = selection;
      if (selection) {
        await loadTrimClip(player, widget.path, start, end == total ? null : end);
        clipped = true;
        clipOffset = start;
        clipEnd = end;
        await player.setLoopMode(loop ? LoopMode.one : LoopMode.off);
        position = start;
        await player.seek(Duration.zero).timeout(const Duration(seconds: 20));
      } else {
        await reopenFull();
        if (position >= total) position = 0;
        await player.setLoopMode(LoopMode.off);
        await player.seek(Duration(milliseconds: position)).timeout(const Duration(seconds: 20));
        position = absolutePlayerPosition;
      }
      await player.setVolume(widget.volume);
      if (!mounted) return;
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
    final requested = target.clamp(0, total).toInt();
    // Seek outside a clip on the original timeline, not to its old boundary.
    final keepSelection = wasPlaying && clipped && loop &&
        requested >= clipOffset && requested < clipEnd;
    playRequested = false;
    setState(() { busy = true; error = null; auditionSelection = keepSelection; });
    try {
      await player.pause().timeout(const Duration(seconds: 4));
      if (!keepSelection) await reopenFull();
      if (!mounted) return;
      await player.seek(Duration(milliseconds: requested - clipOffset))
          .timeout(const Duration(seconds: 20));
      if (!mounted) return;
      setState(() {
        // Decoder seek rounding must not move the user's exact trim marker.
        markerPosition = requested;
        if (requested < detailStart || requested > detailStart + detailSpan) {
          centerDetail(requested);
        }
        position = absolutePlayerPosition;
      });
      if (wasPlaying && position < (clipped ? clipEnd : total)) {
        playRequested = true;
        startPlayback();
      }
    } catch (_) {
      if (mounted) setState(() {
        position = absolutePlayerPosition;
        // A failed seek must not unexpectedly replace the chosen marker.
        error = 'Could not seek audio.';
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // Audition the original one second before the marker; do not move it
  // or alter the selected cutting points.
  Future<void> listenNearMarker() async {
    if (!canEdit) return;
    playRequested = false;
    setState(() { busy = true; error = null; });
    try {
      await player.pause().timeout(const Duration(seconds: 4));
      await reopenFull();
      await player.setLoopMode(LoopMode.off);
      await player.seek(Duration(milliseconds: math.max(0, markerPosition - 1000)))
          .timeout(const Duration(seconds: 20));
      await player.setVolume(widget.volume);
      if (!mounted) return;
      setState(() { position = absolutePlayerPosition; auditionSelection = false; });
      playRequested = true;
      startPlayback();
    } catch (_) {
      if (mounted) setState(() { error = 'Could not audition marker.'; });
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

  // Update the native preview only once per completed drag or exact edit.
  // Rebuild the clip from the original and audition the new start.
  Future<void> applyLiveRange() async {
    if (!mounted || busy || !playRequested || !rangePending) return;
    final nextStart = start;
    final nextEnd = end;
    setState(() { busy = true; error = null; });
    try {
      await player.pause().timeout(const Duration(seconds: 4));
      if (!mounted) return;
      await loadTrimClip(player, widget.path, nextStart,
        nextEnd == total ? null : nextEnd);
      if (!mounted) return;
      clipped = true;
      clipOffset = nextStart;
      clipEnd = nextEnd;
      await player.setLoopMode(loop ? LoopMode.one : LoopMode.off);
      await player.seek(Duration.zero).timeout(const Duration(seconds: 20));
      if (!mounted) return;
      setState(() => position = nextStart);
      startPlayback();
    } catch (_) {
      playRequested = false;
      if (mounted) {
        // A new clip load may have replaced the previous native source.
        // Force the next explicit audition to reload it instead of reusing it.
        clipped = true;
        unawaited(player.pause().catchError((Object _) {}));
        setState(() { error = 'Could not update preview. Tap Preview to retry.'; });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void setPoint(bool first, int value) {
    if (!canEdit) return;
    final next = first
        ? value.clamp(0, end - minimum).toInt()
        : value.clamp(start + minimum, total).toInt();
    if (next == (first ? start : end)) {
      if (dragTarget == null) {
        setState(() => auditionSelection = true);
        unawaited(applyLiveRange());
      }
      return;
    }
    setState(() {
      if (first) {
        start = next;
      } else {
        end = next;
      }
      auditionSelection = true;
    });
    if (dragTarget != 'start' && dragTarget != 'end') unawaited(applyLiveRange());
  }

  Future<void> editPoint(bool first) async {
    if (!canEdit) return;
    var input = trimTime(first ? start : end);
    final value = await showOrchidDialog<int>(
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
    if (mounted && value != null) setPoint(first, value);
  }

  void dragWave(double x, double y, double width, double height,
      double viewStart, double viewSpan, {bool begin = false}) {
    if (busy || total == 0 || width <= 0 || viewSpan <= 0) return;
    double timeX(num time) => (time - viewStart) / viewSpan * width;
    int xTime(double dx) => (viewStart + (dx / width).clamp(0.0, 1.0) * viewSpan)
        .round().clamp(0, total).toInt();
    final value = xTime(x);
    if (begin) {
      final sx = timeX(start);
      final ex = timeX(end);
      markerBeforeDrag = markerPosition;
      startBeforeDrag = start;
      endBeforeDrag = end;
      auditionBeforeDrag = auditionSelection;
      // Lock the target for the whole gesture. Crossing the cursor, the
      // other handle, or the waveform/ruler boundary cannot change it.
      dragTarget = _trimTouchTarget(x, y, width, height, sx, ex,
        timeX(markerPosition));
      if (dragTarget == 'start' || dragTarget == 'end') {
        final first = dragTarget == 'start';
        handleDragOriginX = x;
        handleDragOriginMs = first ? start : end;
        final centers = _trimHandleCenters(sx, ex, width);
        // At an edge or when grips overlap, the painted grip center is
        // displaced from its cutting line. Track the visible grip itself.
        handleDragVisualOriginX = y >= height - _trimHandleTouchInset
            ? centers[first ? 0 : 1] ?? (first ? sx : ex)
            : (first ? sx : ex);
      }
      draggingCursor = dragTarget == 'cursor';
    }
    if (dragTarget == 'start' || dragTarget == 'end') {
      if (begin) return; // Touching a grip must not change the cut.
      final first = dragTarget == 'start';
      final delta = x - handleDragOriginX;
      final gripX = handleDragVisualOriginX + delta;
      final cutOriginX = timeX(handleDragOriginMs);
      // Start without a jump. As the grip leaves its inset, smoothly remove
      // the initial displacement so it follows the visible position.
      final release = (delta.abs() / 28).clamp(0.0, 1.0).toDouble();
      final cutX = gripX + (cutOriginX - handleDragVisualOriginX) * (1 - release);
      final raw = xTime(cutX);
      final markerX = timeX(markerPosition);
      // Either the visible grip OR its exact cut line can snap. This fixes
      // the several-second error when dragging a displaced edge grip.
      final nearMarker = markerX >= 0 && markerX <= width &&
          ((gripX - markerX).abs() <= 6 || (cutX - markerX).abs() <= 6);
      final target = delta != 0 && nearMarker && validMarker(first)
          ? markerPosition : raw;
      setPoint(first, target);
    } else if (draggingCursor) {
      setState(() => markerPosition = value);
    }
  }

  void finishDrag({required bool overview}) {
    final seek = draggingCursor;
    final editingRange = dragTarget == 'start' || dragTarget == 'end';
    draggingCursor = false;
    dragTarget = null;
    if (seek) {
      if (overview) setState(() => centerDetail(markerPosition));
      unawaited(seekTo(markerPosition));
    } else if (editingRange && playRequested && rangePending &&
        (start != startBeforeDrag || end != endBeforeDrag)) {
      unawaited(applyLiveRange());
    } else if (player.processingState == ProcessingState.completed) {
      handleCompletion();
    }
  }

  void cancelDrag() {
    final cursor = draggingCursor;
    final range = dragTarget == 'start' || dragTarget == 'end';
    waveTapDown = null;
    draggingCursor = false;
    dragTarget = null;
    if (!mounted) return;
    // A cancelled gesture (for example, scrolling) was not a deliberate
    // seek. Restore its initial value instead of moving the marker.
    if (cursor || range) {
      setState(() {
        if (cursor) markerPosition = markerBeforeDrag;
        if (range) {
          start = startBeforeDrag;
          end = endBeforeDrag;
          auditionSelection = auditionBeforeDrag;
        }
      });
    }
    if (player.processingState == ProcessingState.completed) handleCompletion();
  }

  void markCurrentPosition() {
    if (!canEdit || draggingCursor || dragTarget != null) return;
    setState(() {
      markerPosition = absolutePlayerPosition;
      centerDetail(markerPosition);
    });
  }

  Widget waveformCanvas(double height, {required bool overview}) {
    final viewStart = overview ? 0.0 : detailStart.toDouble();
    final viewSpan = overview ? span : detailSpan.toDouble();
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onTapDown: busy ? null : (event) => waveTapDown = event.localPosition,
        onTapUp: busy ? null : (event) {
          final offset = waveTapDown;
          waveTapDown = null;
          if (offset == null) return;
          // A tap in the waveform always marks time, even next to a cut.
          // Only a drag or lower grip can adjust a cut.
          if (offset.dy < height - _trimHandleTouchInset && width > 0) {
            final target = (viewStart + (offset.dx / width).clamp(0.0, 1.0) * viewSpan)
                .round().clamp(0, total).toInt();
            setState(() {
              markerPosition = target;
              if (overview) centerDetail(target);
            });
            unawaited(seekTo(target));
          } else {
            dragWave(offset.dx, offset.dy, width, height, viewStart, viewSpan, begin: true);
            finishDrag(overview: overview);
          }
        },
        onTapCancel: () => waveTapDown = null,
        onHorizontalDragStart: busy ? null : (event) {
          waveTapDown = null;
          dragWave(event.localPosition.dx, event.localPosition.dy, width, height,
              viewStart, viewSpan, begin: true);
        },
        onHorizontalDragUpdate: busy ? null : (event) =>
          dragWave(event.localPosition.dx, event.localPosition.dy, width, height, viewStart, viewSpan),
        onHorizontalDragEnd: (_) => finishDrag(overview: overview),
        onHorizontalDragCancel: cancelDrag,
        child: SizedBox(height: height, width: width, child: RepaintBoundary(child: CustomPaint(
          painter: _TrimWaveformPainter(waveform, peakIndex, waveformBinMs, quietRanges,
            total, start, end, markerPosition, viewStart, viewSpan, dark, blue, green, red,
            detail: !overview),
        ))),
      );
    });
  }

  Widget waveformView(double height) {
    // The upper timestamps are also a quick way to find either cut when
    // zoomed in. This changes only the visible window, not the cut or marker.
    Widget cutReadout(bool first) {
      final color = first ? green : red;
      final value = first ? start : end;
      return Expanded(child: TextButton(
        onPressed: canEdit && dragTarget == null && !fullView
            ? () => setState(() => centerDetail(value)) : null,
        style: TextButton.styleFrom(
          foregroundColor: color, disabledForegroundColor: color,
          alignment: first ? Alignment.centerLeft : Alignment.centerRight,
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap),
        child: Column(mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: first ? CrossAxisAlignment.start : CrossAxisAlignment.end,
          children: [
            Text(first ? 'START' : 'END', style: const TextStyle(fontSize: 10,
              fontWeight: FontWeight.w700)),
            FittedBox(fit: BoxFit.scaleDown, child: Text(trimTime(value),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 15,
                fontWeight: FontWeight.w700))),
          ]),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [cutReadout(true), const SizedBox(width: 8), cutReadout(false)]),
      const SizedBox(height: 3),
      Row(children: [
        for (final seconds in [0, 30, 10, 5, 1])
          Expanded(child: Padding(padding: EdgeInsets.only(left: seconds == 0 ? 0 : 4),
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                backgroundColor: zoomMs == seconds * 1000 ? blue : null,
                foregroundColor: zoomMs == seconds * 1000
                    ? (dark ? const Color(0xff21150f) : Colors.white) : blue,
                minimumSize: const Size(0, 38),
                padding: const EdgeInsets.symmetric(horizontal: 3),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              onPressed: canEdit ? () => changeZoom(seconds * 1000) : null,
              child: FittedBox(fit: BoxFit.scaleDown,
                child: Text(seconds == 0 ? 'Full' : '${seconds}s',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700))),
            ))),
      ]),
      Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Marker · ${trimTime(markerPosition)}', maxLines: 1,
            overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12,
              color: dark ? const Color(0xfff5d6b7) : const Color(0xff63359e))),
          Text(waveformLoading ? 'Analyzing actual audio…'
              : waveform.isEmpty ? 'Waveform unavailable'
              : fullView ? 'Full song · tap to mark' : 'Zoomed view · tap a cut time to locate',
            style: const TextStyle(fontSize: 10)),
        ])),
        TextButton.icon(
          onPressed: canEdit ? markCurrentPosition : null,
          style: TextButton.styleFrom(minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 8), visualDensity: VisualDensity.compact),
          icon: const Icon(Icons.my_location, size: 15),
          label: const Text('Mark current', style: TextStyle(fontSize: 11)),
        ),
      ]),
      waveformCanvas(height, overview: fullView),
      Row(children: [
        IconButton(tooltip: 'Earlier detail window',
          onPressed: canEdit && !fullView && detailStart > 0 ? () => panDetail(false) : null,
          icon: const Icon(Icons.chevron_left)),
        Expanded(child: TextButton.icon(
          onPressed: canEdit ? listenNearMarker : null,
          icon: const Icon(Icons.headphones, size: 16),
          label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Listen near marker')),
        )),
        IconButton(tooltip: 'Later detail window',
          onPressed: canEdit && !fullView && detailStart < maximumDetailStart ? () => panDetail(true) : null,
          icon: const Icon(Icons.chevron_right)),
      ]),
      if (waveform.isNotEmpty) Text(
        'Grey = quiet / silence · waveform = sound\n${waveformBinMs} ms waveform detail · tap to mark',
        textAlign: TextAlign.center, style: const TextStyle(fontSize: 10)),
    ]);
  }

  Widget pointCard(bool first) {
    final color = first ? green : red;
    final value = first ? start : end;
    final surface = Theme.of(context).colorScheme.surfaceContainerHighest;
    final editStyle = TextButton.styleFrom(
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: color,
    );
    final timeButton = TextButton(
      style: editStyle.copyWith(alignment: Alignment.centerLeft),
      onPressed: canEdit ? () => editPoint(first) : null,
      child: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          FittedBox(alignment: Alignment.centerLeft, fit: BoxFit.scaleDown,
            child: Text(first ? 'START POINT' : 'END POINT',
              style: TextStyle(color: color, fontWeight: FontWeight.w500,
                fontSize: 10, fontStyle: FontStyle.normal))),
          const SizedBox(height: 2),
          FittedBox(alignment: Alignment.centerLeft, fit: BoxFit.scaleDown,
            child: Text(trimTime(value), style: TextStyle(color: color,
              fontSize: 17, fontFamily: 'monospace', fontStyle: FontStyle.normal,
              fontWeight: FontWeight.w600))),
        ]),
    );
    Widget nudge(bool earlier) => IconButton(
      tooltip: earlier ? 'Earlier by 10 milliseconds' : 'Later by 10 milliseconds',
      onPressed: canEdit ? () => setPoint(first, value + (earlier ? -10 : 10)) : null,
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      padding: EdgeInsets.zero, iconSize: 20, color: color,
      icon: Icon(earlier ? Icons.remove : Icons.add),
    );
    final setHere = OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: color, minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 7),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
        shape: OrchidCopperShape(borderRadius: BorderRadius.circular(6)),
      ),
      onPressed: canEdit && validMarker(first) ? () => setPoint(first, markerPosition) : null,
      child: const Text('Use marker', style: TextStyle(fontSize: 11,
        fontStyle: FontStyle.normal)),
    );
    return Container(
      decoration: BoxDecoration(color: surface.withAlpha(150),
        borderRadius: BorderRadius.circular(7), border: const OrchidCopperBorder()),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(border: Border(left: BorderSide(color: color, width: 3))),
        padding: const EdgeInsets.fromLTRB(5, 2, 4, 2),
        child: LayoutBuilder(builder: (context, limits) {
          if (limits.maxWidth < 235) {
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              timeButton,
              Row(children: [nudge(true), nudge(false), Expanded(child: setHere)]),
            ]);
          }
          return Row(children: [
            Expanded(child: timeButton), nudge(true), nudge(false), setHere,
            const SizedBox(width: 4),
          ]);
        }),
      ),
    );
  }

  Future<void> reset() async {
    if (busy || total == 0) return;
    playRequested = false;
    setState(() => busy = true);
    try {
      await player.pause();
      await reopenFull();
      await player.setLoopMode(LoopMode.off);
      await player.seek(Duration.zero).timeout(const Duration(seconds: 20));
      if (mounted) setState(() {
        start = 0; end = total;
        markerPosition = 0;
        zoomMs = 0;
        centerDetail(markerPosition);
        position = absolutePlayerPosition;
        loop = false; auditionSelection = false; error = null;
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
    final cursorColor = dark ? const Color(0xfff5d6b7) : const Color(0xff63359e);
    Widget readout(String label, String time, String detail, Color color) {
      return Expanded(child: Semantics(
        label: '$label, $time',
        excludeSemantics: true,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          FittedBox(fit: BoxFit.scaleDown, child: Text(label,
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w500,
              fontStyle: FontStyle.normal,
              color: Theme.of(context).colorScheme.onSurfaceVariant))),
          const SizedBox(height: 4),
          FittedBox(fit: BoxFit.scaleDown, child: Text(time,
            style: TextStyle(fontFamily: 'monospace', fontSize: 22,
              fontWeight: FontWeight.w600, fontStyle: FontStyle.normal, color: color))),
          const SizedBox(height: 2),
          FittedBox(fit: BoxFit.scaleDown, child: Text(detail,
            style: TextStyle(fontSize: 10, fontStyle: FontStyle.normal,
              color: Theme.of(context).colorScheme.onSurfaceVariant))),
        ]),
      ));
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(130),
        borderRadius: BorderRadius.circular(10),
        border: const OrchidCopperBorder(),
      ),
      child: Row(children: [
        readout('Total song length', trimTime(total), durationLabel, blue),
        Container(height: 40, width: 1, margin: const EdgeInsets.symmetric(horizontal: 8),
          color: Theme.of(context).colorScheme.outlineVariant),
        readout('Current position', trimTime(position), 'MM:SS.mmm', cursorColor),
      ]),
    );
  }

  Widget trimControls(double waveHeight) {
    return LayoutBuilder(builder: (context, limits) {
      final sideBySide = limits.maxWidth >= 280;
      final actionStyle = FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        shape: OrchidCopperShape(borderRadius: BorderRadius.circular(8)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );
      final loopControl = InkWell(
        onTap: busy ? null : () => changeLoop(!loop),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Switch(value: loop, onChanged: busy ? null : changeLoop,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
          const SizedBox(width: 4),
          Flexible(child: Text('Loop Trim Preview', style: const TextStyle(fontSize: 12),
            maxLines: 2, overflow: TextOverflow.ellipsis)),
        ]),
      );
      final durationControl = Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end, children: [
          const Text('Trimmed duration', style: TextStyle(fontSize: 10)),
          FittedBox(fit: BoxFit.scaleDown, child: Text(trimTime(end - start),
            style: TextStyle(fontSize: 17, fontFamily: 'monospace',
              color: blue, fontWeight: FontWeight.w700))),
        ]);
      return Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (total == 0 && busy) const Padding(padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator())),
          if (total > 0) ...[
            waveformView(waveHeight),
            const SizedBox(height: 4),
            Row(children: [
              IconButton(tooltip: 'Back 5 seconds', onPressed: busy ? null : () => seekTo(position - 5000),
                icon: const Icon(Icons.replay_5)),
              Expanded(child: FilledButton.icon(style: actionStyle,
                onPressed: busy ? null : () => playMode((playing || playRequested)
                    ? clipped : (loop || auditionSelection)),
                icon: Icon(playing || playRequested ? Icons.pause : Icons.play_arrow),
                label: FittedBox(fit: BoxFit.scaleDown,
                  child: Text(playing || playRequested ? 'Pause'
                      : loop ? 'Play Loop' : auditionSelection ? 'Play Trim' : 'Play')),
              )),
              IconButton(tooltip: 'Forward 5 seconds', onPressed: busy ? null : () => seekTo(position + 5000),
                icon: const Icon(Icons.forward_5)),
            ]),
            if (sideBySide)
              Row(children: [
                Expanded(flex: 3, child: loopControl),
                const SizedBox(width: 6),
                Expanded(flex: 2, child: durationControl),
              ])
            else ...[loopControl, durationControl],
            const SizedBox(height: 4),
            pointCard(true),
            const SizedBox(height: 5),
            pointCard(false),
            const SizedBox(height: 3),
            Text('Zoom to the sound boundary, then Use marker\nTap a time · −/+ adjusts 10 ms',
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 10)),
          ],
          if (error != null) Padding(padding: const EdgeInsets.only(top: 4),
            child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        ]);
    });
  }

  Widget trimActions() {
    final apply = FilledButton.icon(
      style: FilledButton.styleFrom(minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      onPressed: busy || total == 0 ? null : () =>
        Navigator.pop(context, TrimRange(start, end == total ? null : end)),
      icon: const Icon(Icons.content_cut, size: 18),
      label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Apply Trim')),
    );
    final preview = OutlinedButton.icon(
      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      onPressed: busy || total == 0 ? null : () => playMode(true),
      icon: Icon(playing && clipped ? Icons.stop : Icons.play_arrow, size: 18),
      label: FittedBox(fit: BoxFit.scaleDown,
        child: Text(playing && clipped ? 'Stop' : 'Preview')),
    );
    final resetButton = OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(150),
        shape: OrchidCopperShape(borderRadius: BorderRadius.circular(8)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: busy || total == 0 ? null : reset,
      icon: const Icon(Icons.restart_alt, size: 18),
      label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Reset')),
    );
    return LayoutBuilder(builder: (context, limits) {
      if (limits.maxWidth < 280) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [Expanded(child: preview), const SizedBox(width: 6), Expanded(child: resetButton)]),
          const SizedBox(height: 4),
          apply,
        ]);
      }
      return Row(children: [
        Expanded(flex: 10, child: preview), const SizedBox(width: 5),
        Expanded(flex: 9, child: resetButton), const SizedBox(width: 5),
        Expanded(flex: 11, child: apply),
      ]);
    });
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
    clipBehavior: Clip.antiAlias,
    child: OrchidSurface(child: SafeArea(child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: Padding(padding: const EdgeInsets.all(10),
        child: LayoutBuilder(builder: (context, viewport) {
          final height = viewport.maxHeight;
          // Resize only the waveform; keep cutting grips and touch controls
          // at usable sizes. Normal phones fit the whole editor; unusually
          // short windows and larger text retain a scrollable fallback.
          final waveHeight = (height - 380)
              .clamp(118.0, 156.0).toDouble();
          final header = Row(children: [
            Expanded(child: Text('Trim Audio', maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium)),
            IconButton(tooltip: 'Cancel', onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close), iconSize: 20,
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              padding: EdgeInsets.zero),
          ]);
          final summary = total > 0 ? timingSummary() : const SizedBox.shrink();
          final controls = trimControls(waveHeight);
          final actions = trimActions();
          if (height < 300) {
            // Do not pin too many controls on tiny split-screen windows.
            return SingleChildScrollView(child: Column(
              mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [header, summary, controls, const SizedBox(height: 6), actions],
            ));
          }
          return Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              header,
              summary,
              Flexible(child: SingleChildScrollView(child: controls)),
              const SizedBox(height: 6),
              actions,
            ]);
        }),
      ),
    ))),
  );
}

// Sustained low-level PCM, not speech recognition or automatic trimming.
class _QuietRange {
  const _QuietRange(this.start, this.end);
  final int start, end;
}

List<_QuietRange> _findQuietRanges(List<double> peaks, int binMs) {
  final ranges = <_QuietRange>[];
  int? first;
  for (var i = 0; i <= peaks.length; i++) {
    final quiet = i < peaks.length && peaks[i] >= 0 && peaks[i] < 0.006;
    if (quiet) {
      first ??= i;
    } else if (first != null) {
      if ((i - first) * binMs >= 150) {
        ranges.add(_QuietRange(first * binMs, i * binMs));
      }
      first = null;
    }
  }
  return ranges;
}

// Exact maximum of any bin range, with cached 64-bin block maxima.
// The full-song drawing no longer scans every decoded bin on each drag.
class _WaveformPeakIndex {
  _WaveformPeakIndex(this.peaks) : blocks = List<double>.filled((peaks.length + 63) ~/ 64, -1) {
    for (var i = 0; i < peaks.length; i++) {
      final block = i ~/ 64;
      blocks[block] = math.max(blocks[block], peaks[i]);
    }
  }
  final List<double> peaks, blocks;
  double maximum(int first, int end) {
    var peak = -1.0;
    while (first < end && first % 64 != 0) { peak = math.max(peak, peaks[first++]); }
    while (first + 64 <= end) { peak = math.max(peak, blocks[first ~/ 64]); first += 64; }
    while (first < end) { peak = math.max(peak, peaks[first++]); }
    return peak;
  }
}

class _TrimWaveformPainter extends CustomPainter {
  const _TrimWaveformPainter(this.peaks, this.peakIndex, this.binMs, this.quietRanges,
    this.total, this.start, this.end, this.position, this.windowStart,
    this.span, this.dark, this.blue, this.green, this.red,
    {required this.detail});
  final List<double> peaks;
  final _WaveformPeakIndex? peakIndex;
  final List<_QuietRange> quietRanges;
  final int binMs, total, start, end, position;
  final double windowStart, span;
  final bool dark, detail;
  final Color blue, green, red;

  @override
  void paint(Canvas canvas, Size size) {
    if (total <= 0 || span <= 0 || size.width <= 0) return;
    final width = size.width;
    const top = 5.0;
    final bottom = size.height - 47;
    final center = (top + bottom) / 2;
    final laneTop = size.height - _trimHandleLaneInset;
    final gripCenter = size.height - _trimHandleCenterInset;
    final amplitude = (bottom - top) / 2 - 4;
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
    canvas.drawRect(area, Paint()..color = dark ? const Color(0xff222124) : const Color(0xffe7ebf1));
    if (right > left) canvas.drawRect(Rect.fromLTRB(left, top, right, bottom),
      Paint()..color = blue.withAlpha(dark ? 55 : 32));
    // Quiet ranges are sorted and disjoint; seek to the first visible one.
    var low = 0, high = quietRanges.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (quietRanges[middle].end <= windowStart) { low = middle + 1; }
      else { high = middle; }
    }
    for (var i = low; i < quietRanges.length; i++) {
      final range = quietRanges[i];
      if (range.start >= windowStart + span) break;
      final l = safe(x(range.start)), r = safe(x(range.end));
      canvas.drawRect(Rect.fromLTRB(l, top, r, bottom),
        Paint()..color = muted.withAlpha(dark ? 50 : 38));
      if (detail && r - l >= 52) {
        label('Quiet', (l + r) / 2, top + 3, muted, font: 9);
      }
    }
    final grid = Paint()..color = muted.withAlpha(50)..strokeWidth = 1;
    final tickCount = detail ? 2 : 4;
    for (var i = 0; i <= tickCount; i++) {
      final dx = width * i / tickCount;
      canvas.drawLine(Offset(dx, top), Offset(dx, bottom), grid);
    }
    // Keep true quiet audio flat. Never paint minimum-height fake bars.
    if (peaks.isNotEmpty) {
      canvas.drawLine(Offset(0, center), Offset(width, center),
        Paint()..color = muted.withAlpha(100)..strokeWidth = .7);
      final first = (windowStart / binMs).floor().clamp(0, peaks.length).toInt();
      final last = ((windowStart + span) / binMs).ceil().clamp(first, peaks.length).toInt();
      final maxBars = math.max(1, (width / 2).floor());
      final group = math.max(1, ((last - first) / maxBars).ceil());
      final step = binMs * group / span * width;
      final paint = Paint()
        ..strokeWidth = (step * .70).clamp(.8, 3.0).toDouble()
        ..strokeCap = StrokeCap.butt;
      for (var i = first; i < last; i += group) {
        final stop = math.min(last, i + group);
        final peak = peakIndex?.maximum(i, stop) ?? -1.0;
        // Each bar occupies only its actual original-time bin(s).
        final t = (math.max(windowStart, i * binMs.toDouble()) +
          math.min(windowStart + span, stop * binMs.toDouble())) / 2;
        final dx = safe(x(t));
        if (peak < 0) {
          // Missing samples: no false waveform and no quiet shading.
          continue;
        }
        if (peak == 0) continue;
        // A gentle visual expansion makes quiet voice easier to see;
        // this never changes the audio gain or the quiet threshold.
        final h = math.sqrt(peak) * amplitude;
        paint.color = t >= start && t <= end ? blue : muted.withAlpha(165);
        canvas.drawLine(Offset(dx, center - h), Offset(dx, center + h), paint);
      }
    }
    canvas.restore();
    if (dark) const OrchidCopperBorder(side: BorderSide(
      color: Color(0xffad7959), width: 1.2)).paint(canvas, area,
        borderRadius: BorderRadius.circular(7));
    final centers = _trimHandleCenters(x(start), x(end), width);
    void marker(int time, double? handleX, Color color) {
      if (handleX == null) return;
      final dx = safe(x(time));
      final paint = Paint()..color = color..strokeWidth = 2;
      canvas.drawLine(Offset(dx, top), Offset(dx, bottom), paint);
      // Leave the time scale unobstructed and connect the lower grip to
      // the true cut position with a short angled indicator in its own lane.
      canvas.drawLine(Offset(dx, laneTop), Offset(handleX, gripCenter - 6), paint);
      canvas.drawRRect(RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(handleX, gripCenter), width: 22, height: 12),
        const Radius.circular(3)), paint);
      final grip = Paint()..color = (dark ? const Color(0xff1c2431) : Colors.white)..strokeWidth = 1.1;
      for (final offset in [-4.0, 0.0, 4.0]) {
        canvas.drawLine(Offset(handleX + offset, gripCenter - 3),
          Offset(handleX + offset, gripCenter + 3), grip);
      }
    }
    marker(start, centers[0], green);
    marker(end, centers[1], red);
    final cursor = x(position);
    if (cursor >= 0 && cursor <= width) {
      // A fine, high-contrast marker reveals the exact waveform position.
      // Only its paint changes: the waveform's touch area stays the same.
      final cursorColor = dark ? const Color(0xfff5d6b7) : const Color(0xff63359e);
      final outline = Paint()..color = (dark ? const Color(0xff10131a) : Colors.white)
        ..strokeWidth = 3..strokeCap = StrokeCap.round;
      final paint = Paint()..color = cursorColor..strokeWidth = 1.5..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(cursor, top), Offset(cursor, bottom + 3), outline);
      canvas.drawLine(Offset(cursor, top), Offset(cursor, bottom + 3), paint);
      final pointer = Path()..moveTo(cursor - 4, bottom + 5)
        ..lineTo(cursor + 4, bottom + 5)..lineTo(cursor, bottom - 2)..close();
      canvas.drawPath(pointer, outline..style = PaintingStyle.stroke..strokeWidth = 1.2);
      canvas.drawPath(pointer, paint..style = PaintingStyle.fill);
    }
    for (var i = 0; i <= tickCount; i++) {
      final time = trimTime((windowStart + span * i / tickCount).round());
      label(detail ? time : time.split('.').first,
        width * i / tickCount, bottom + 8, muted, font: 9);
    }
  }

  @override
  bool shouldRepaint(covariant _TrimWaveformPainter old) =>
    old.peaks != peaks || old.binMs != binMs || old.quietRanges != quietRanges ||
    old.detail != detail || old.peakIndex != peakIndex ||
    old.total != total || old.start != start || old.end != end ||
    old.position != position || old.windowStart != windowStart || old.span != span ||
    old.dark != dark || old.blue != blue || old.green != green || old.red != red;
}
