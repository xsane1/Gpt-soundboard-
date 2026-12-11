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
const double _trimHandleLaneInset = 32;
const double _trimHandleCenterInset = 19;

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
  int clipOffset = 0, clipEnd = 0;
  bool get rangePending => clipped && (clipOffset != start || clipEnd != end);
  int zoom = 1;
  double windowStart = 0;
  bool busy = true, playing = false, clipped = false, loop = false;
  bool waveformLoading = true;
  Timer? waveformProgressTimer, initialFocusTimer, waveformRetryTimer;
  bool waveformProgressReading = false, waveformInteracted = false;
  bool waveformRequesting = false, waveformRetryPending = false;
  int waveformAttempts = 0;
  static const int maxWaveformAttempts = 4;
  static const int maxDetailAttempts = 4;
  int detailAttempts = 0;
  int attemptFrom = -1, attemptUntil = -1;
  DateTime? detailRetryAfter;
  // This state is only for analysis. It must never control audio playback,
  // trim bounds, the saved selection or the seek position.
  bool get overviewUsable => waveform.any((v) => v >= 0);
  bool get overviewNeedsRetry => !overviewUsable || waveform.length < 1024;
  bool draggingCursor = false;
  String? dragTarget;
  double handleDragOriginX = 0;
  int handleDragOriginMs = 0;
  String? error;
  List<double> waveform = const [];
  List<double> detailWave = const [];
  Timer? detailTimer;
  bool detailRequesting = false, detailFailed = false;
  int detailFrom = -1, detailUntil = -1;
  int failedFrom = -1, failedUntil = -1;
  int get maxZoom {
    var value = 1;
    while (value < 1073741824 && total / (value * 2) >= 1) { value *= 2; }
    return value;
  }
  int get viewFrom => (windowStart * 1000).round();
  int get viewUntil => ((windowStart + span) * 1000).round();
  bool get wantsDetail => zoom > 1 && total > 0 && span <= 30000;
  bool get hasDetail => wantsDetail && detailWave.isNotEmpty && detailFrom == viewFrom && detailUntil == viewUntil;
  bool get sampleDetail => hasDetail && detailUntil - detailFrom <= 5000;
  int get nudgeMs => span > 10000 ? 100 : span > 1000 ? 10 : 1;
  String get nudgeLabel => '${nudgeMs} ms';
  int get minimum => total < 100 ? total : 100;
  double get span => total / zoom;
  bool get canEdit => !busy && total > 0;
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
          .clamp(clipped ? clipOffset : 0, clipped ? clipEnd : total).toInt();
      if (next == position) return;
      setState(() {
        position = next;
        if (dragTarget == null && span >= 1000 && (position < windowStart || position > windowStart + span)) {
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
      setState(() { position = clipOffset; centerWindow(clipOffset); });
      startPlayback();
    } catch (_) {
      if (mounted) setState(() { playRequested = false; error = 'Could not repeat selection.'; });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void acceptWaveform(List<num> values, {bool finalResult = false}) {
    if (!mounted || values.isEmpty) return;
    final next = values.map((v) => v.isFinite
        ? v.toDouble().clamp(-1.0, 1.0).toDouble() : -1.0).toList(growable: false);
    final known = next.where((v) => v >= 0).length;
    if (known == 0) return;
    // Never replace a usable full timeline with an incomplete retry.
    final previousKnown = waveform.where((v) => v >= 0).length;
    final nextCoverage = known / next.length;
    final previousCoverage = waveform.isEmpty ? 0.0 : previousKnown / waveform.length;
    if (previousKnown > 0 && nextCoverage + .001 < previousCoverage &&
        !(finalResult && next.length >= 1024 && nextCoverage >= .95)) return;
    if (waveform.length >= 1024 && next.length < 1024 && previousCoverage >= .95) return;
    setState(() => waveform = next);
  }

  Future<void> readWaveformProgress() async {
    if (!mounted || !waveformRequesting || waveformProgressReading) return;
    waveformProgressReading = true;
    try {
      final values = await const MethodChannel('audioxpert/soundboard_support')
          .invokeListMethod<num>('readWaveformProgress', {'path': widget.path})
          .timeout(const Duration(seconds: 2));
      if (!mounted || !waveformRequesting || values == null) return;
      acceptWaveform(values);
    } catch (_) {
      // Progress polling is optional; it never changes the trim state.
    } finally {
      waveformProgressReading = false;
    }
  }

  void scheduleOverviewRetry() {
    waveformRetryTimer?.cancel();
    if (!mounted || waveformAttempts >= maxWaveformAttempts) return;
    final delay = Duration(seconds: 2 * (1 << (waveformAttempts - 1).clamp(0, 3).toInt()));
    setState(() => waveformRetryPending = true);
    waveformRetryTimer = Timer(delay, () {
      if (mounted) unawaited(loadWaveform());
    });
  }

  Future<void> loadWaveform() async {
    if (!mounted || waveformRequesting) return;
    waveformRetryTimer?.cancel();
    waveformProgressTimer?.cancel();
    waveformRequesting = true;
    waveformAttempts++;
    setState(() { waveformLoading = true; waveformRetryPending = false; });
    waveformProgressTimer = Timer.periodic(const Duration(milliseconds: 500),
      (_) => unawaited(readWaveformProgress()));
    var failed = false;
    try {
      final values = await const MethodChannel('audioxpert/soundboard_support')
          .invokeListMethod<num>('readWaveform', {'path': widget.path})
          .timeout(const Duration(seconds: 145));
      if (!mounted) return;
      if (values != null) acceptWaveform(values, finalResult: true);
      failed = values == null || !values.any((v) => v.isFinite && v >= 0);
    } catch (e) {
      failed = true;
      debugPrint('Soundboard waveform overview: $e');
      // Keep any already decoded data visible.
    } finally {
      waveformRequesting = false;
      waveformProgressTimer?.cancel();
      if (mounted) {
        setState(() => waveformLoading = false);
        if (failed || overviewNeedsRetry) scheduleOverviewRetry();
        scheduleDetail();
      }
    }
  }

  // Bounded retries per visible range. Scrolling invalidates stale results
  // and starts a new retry budget; playback and cut points stay untouched.
  void scheduleDetail() {
    detailTimer?.cancel();
    if (!mounted || !wantsDetail || hasDetail || detailRequesting) return;
    if (attemptFrom != viewFrom || attemptUntil != viewUntil) {
      attemptFrom = viewFrom; attemptUntil = viewUntil;
      detailAttempts = 0;
      detailRetryAfter = null;
    }
    if (detailAttempts >= maxDetailAttempts) return;
    var delay = const Duration(milliseconds: 180);
    final retry = detailRetryAfter;
    if (retry != null) {
      final remaining = retry.difference(DateTime.now());
      if (remaining > delay) delay = remaining;
    }
    detailTimer = Timer(delay, () => unawaited(loadDetail()));
  }

  Future<void> loadDetail() async {
    if (!mounted || !wantsDetail || hasDetail || detailRequesting) return;
    final from = viewFrom, until = viewUntil;
    if (until <= from || until - from > 30000000) return;
    if (attemptFrom != from || attemptUntil != until) {
      attemptFrom = from; attemptUntil = until;
      detailAttempts = 0;
      detailRetryAfter = null;
    }
    if (detailAttempts >= maxDetailAttempts) return;
    detailRequesting = true;
    detailAttempts++;
    try {
      final data = await const MethodChannel('audioxpert/soundboard_support')
          .invokeListMethod<num>('readWaveformRange', {
            'path': widget.path, 'fromUs': from, 'untilUs': until,
          }).timeout(const Duration(seconds: 13));
      if (!mounted) return;
      if (viewFrom == from && viewUntil == until && wantsDetail) {
        final values = (data ?? []).map((v) => v.toDouble()).toList(growable: false);
        if (values.isEmpty || values.length.isOdd ||
            !values.any((v) => v.isFinite && v >= -1 && v <= 1)) {
          throw StateError('Missing waveform detail');
        }
        setState(() {
          detailWave = values; detailFrom = from; detailUntil = until; detailFailed = false;
          detailRetryAfter = null;
        });
      }
    } catch (e) {
      debugPrint('Soundboard waveform detail: $e');
      if (mounted && viewFrom == from && viewUntil == until) {
        setState(() {
          detailFailed = true; failedFrom = from; failedUntil = until;
          detailRetryAfter = DateTime.now().add(Duration(seconds: 1 << detailAttempts));
        });
      }
    } finally {
      detailRequesting = false;
      if (mounted) scheduleDetail();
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
        // Open at the midpoint so the seek cursor is immediately visible,
        // independent of any previously saved cutting points.
        position = total ~/ 2;
      });
      await player.seek(Duration(milliseconds: position));
      // A cold long track need not finish its full scan before precise cuts.
      // Cached tracks and short clips retain the normal Fit view.
      if (mounted && total > 120000 && waveformLoading) {
        initialFocusTimer = Timer(const Duration(milliseconds: 350), () {
          if (!mounted || !waveformLoading || waveformInteracted || zoom != 1 || busy) return;
          var focusedZoom = 1;
          while (total / focusedZoom > 20000 && focusedZoom < maxZoom) {
            focusedZoom *= 2;
          }
          setState(() {
            zoom = focusedZoom;
            centerWindow(position);
          });
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = 'Could not read audio duration.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void centerWindow(int at) {
    windowStart = (at - span / 2).clamp(0.0, total - span).toDouble();
    scheduleDetail();
  }

  Future<void> reopenFull() async {
    if (!clipped) return;
    await player.pause();
    await player.setFilePath(widget.path).timeout(const Duration(seconds: 12));
    clipped = false;
    clipOffset = 0;
    clipEnd = 0;
    await player.setLoopMode(LoopMode.off);
  }

  Future<void> playMode(bool selection) async {
    if (busy || total == 0) return;
    waveformInteracted = true;
    final stopOnly = (playing || playRequested) && clipped == selection;
    playRequested = false;
    setState(() { busy = true; error = null; });
    try {
      await player.pause().timeout(const Duration(seconds: 4));
      if (stopOnly) {
        if (mounted) setState(() {
          position = (player.position.inMilliseconds + clipOffset)
              .clamp(clipped ? clipOffset : 0, clipped ? clipEnd : total).toInt();
        });
        return;
      }
      if (selection) {
        // Always start from the original source before creating a clip.
        await player.setFilePath(widget.path).timeout(const Duration(seconds: 12));
        clipped = true;
        clipOffset = start;
        clipEnd = end;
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

  // Update the native preview only once per completed drag or exact edit.
  // The original file stays loaded; the clip is replaced without creating
  // a new player. Retain the absolute playback position if it still fits.
  Future<void> applyLiveRange() async {
    if (!mounted || busy || !playRequested || !rangePending) return;
    final nextStart = start;
    final nextEnd = end;
    final absolute = (player.position.inMilliseconds + clipOffset)
        .clamp(clipOffset, clipEnd).toInt();
    final resumeAt = absolute >= nextStart && absolute < nextEnd
        ? absolute : nextStart;
    setState(() { busy = true; error = null; });
    try {
      await player.pause().timeout(const Duration(seconds: 4));
      if (!mounted) return;
      await player.setClip(start: Duration(milliseconds: nextStart),
        end: nextEnd == total ? null : Duration(milliseconds: nextEnd))
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      clipOffset = nextStart;
      clipEnd = nextEnd;
      await player.setLoopMode(loop ? LoopMode.one : LoopMode.off);
      await player.seek(Duration(milliseconds: resumeAt - nextStart))
          .timeout(const Duration(seconds: 5));
      if (!mounted) return;
      setState(() {
        position = resumeAt;
        if (position < windowStart || position > windowStart + span) centerWindow(position);
      });
      startPlayback();
    } catch (_) {
      playRequested = false;
      if (mounted) {
        unawaited(player.pause().catchError((Object _) {}));
        setState(() { error = 'Could not update preview. Tap Preview to retry.'; });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void setPoint(bool first, int value, {bool reveal = false}) {
    if (!canEdit) return;
    waveformInteracted = true;
    setState(() {
      if (first) {
        start = value.clamp(0, end - minimum).toInt();
      } else {
        end = value.clamp(start + minimum, total).toInt();
      }
      final at = first ? start : end;
      if (reveal && (at < windowStart || at > windowStart + span)) centerWindow(at);
    });
    if (dragTarget != 'start' && dragTarget != 'end') unawaited(applyLiveRange());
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
    waveformInteracted = true;
    if (total == 0) return;
    setState(() {
      zoom = value.clamp(1, maxZoom).toInt();
      centerWindow(position);
    });
  }

  void dragWave(double x, double y, double width, double height, {bool begin = false}) {
    if (busy || total == 0 || width <= 0) return;
    final value = (windowStart + (x / width).clamp(0.0, 1.0) * span).round()
        .clamp(0, total).toInt();
    if (begin) {
      waveformInteracted = true;
      final sx = (start - windowStart) / span * width;
      final ex = (end - windowStart) / span * width;
      final centers = _trimHandleCenters(sx, ex, width);
      final a = centers[0], b = centers[1];
      final startDistance = a == null ? double.infinity : (a - x).abs();
      final endDistance = b == null ? double.infinity : (b - x).abs();
      if (y >= height - _trimHandleLaneInset) {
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
    final editingRange = dragTarget == 'start' || dragTarget == 'end';
    draggingCursor = false;
    dragTarget = null;
    if (seek) {
      unawaited(seekTo(position));
    } else if (editingRange && playRequested && rangePending) {
      unawaited(applyLiveRange());
    } else if (player.processingState == ProcessingState.completed) {
      handleCompletion();
    }
  }

  Widget waveformView(double height) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(children: [
        Expanded(child: Text(zoom <= 32 ? 'Waveform · ${zoom}×' : 'Waveform · ${(span / (span >= 1000 ? 1000 : 1)).toStringAsFixed(span >= 1000 ? 1 : 0)} ${span >= 1000 ? 's' : 'ms'}', maxLines: 1,
          overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12))),
        IconButton(tooltip: 'Zoom out', onPressed: zoom == 1 ? null : () => changeZoom(zoom ~/ 2),
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44), padding: EdgeInsets.zero,
          icon: const Icon(Icons.zoom_out, size: 20)),
        IconButton(tooltip: 'Zoom in', onPressed: zoom >= maxZoom ? null : () => changeZoom(zoom * 2),
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44), padding: EdgeInsets.zero,
          icon: const Icon(Icons.zoom_in, size: 20)),
        TextButton(onPressed: zoom == 1 ? null : () => changeZoom(1), child: const Text('Fit')),
      ]),
      if (waveformLoading) const LinearProgressIndicator(minHeight: 2),
      LayoutBuilder(builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onTapUp: busy ? null : (event) {
            final offset = event.localPosition;
            dragWave(offset.dx, offset.dy, width, height, begin: true);
            finishDrag();
          },
          onHorizontalDragStart: busy ? null : (event) =>
            dragWave(event.localPosition.dx, event.localPosition.dy, width, height, begin: true),
          onHorizontalDragUpdate: busy ? null : (event) =>
            dragWave(event.localPosition.dx, event.localPosition.dy, width, height),
          onHorizontalDragEnd: (_) => finishDrag(),
          onHorizontalDragCancel: finishDrag,
          child: SizedBox(height: height, width: width, child: CustomPaint(
            painter: _TrimWaveformPainter(waveform, total, start, end, position,
              windowStart, span, dark, blue, green, red,
              hasDetail ? detailWave : const <double>[], sampleDetail),
          )),
        );
      }),
      if (zoom > 1) Row(children: [
        Icon(Icons.swap_horiz, size: 16, color: blue),
        const SizedBox(width: 4),
        Flexible(child: Text('Scroll',
          style: TextStyle(color: blue, fontSize: 11,
            fontWeight: FontWeight.w600, fontStyle: FontStyle.normal))),
        Expanded(flex: 3, child: SliderTheme(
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
            onChanged: (v) {
              waveformInteracted = true;
              setState(() => windowStart = v);
              scheduleDetail();
            },
            semanticFormatterCallback: (v) => 'Waveform view ${trimTime(v.round())}',
          ),
        )),
      ]),
      if (wantsDetail || waveformLoading || waveformRetryPending || waveform.isEmpty || waveform.length < 1024 || waveform.any((v) => v < 0))
        Text(sampleDetail ? 'PCM samples · first channel · 1 ms trim controls'
          : hasDetail ? (waveformLoading ? 'Detail ready · full waveform loading' : 'Detailed waveform · original PCM peaks')
          : wantsDetail && detailFailed && failedFrom == viewFrom && failedUntil == viewUntil
            ? (detailAttempts < maxDetailAttempts ? 'Retrying detail in background…' : 'Detail unavailable · overview only')
          : wantsDetail ? 'Reading detailed waveform…'
          : waveformLoading ? (waveform.isEmpty ? 'Loading waveform…' : 'Quick overview · refining audio…')
          : waveformRetryPending ? 'Retrying waveform in background…'
          : waveform.isEmpty ? 'Waveform unavailable. Retry or zoom for detail.'
          : waveform.length < 1024 ? 'Approximate overview · zoom for exact cuts.'
          : waveform.any((v) => v < 0) ? 'Partial waveform · zoom for exact cuts.'
          : 'Waveform overview · zoom for precise cuts.',
          style: const TextStyle(fontSize: 10)),
      if (!waveformLoading && !waveformRetryPending &&
          ((overviewNeedsRetry && waveformAttempts >= maxWaveformAttempts) ||
           (wantsDetail && detailFailed && detailAttempts >= maxDetailAttempts)))
        Align(alignment: Alignment.centerLeft, child: TextButton.icon(
          onPressed: () {
            if (wantsDetail && detailFailed) {
              setState(() { detailFailed = false; detailAttempts = 0; detailRetryAfter = null; });
              scheduleDetail();
            } else {
              waveformAttempts = 0;
              unawaited(loadWaveform());
            }
          },
          icon: const Icon(Icons.refresh, size: 16),
          label: const Text('Retry waveform'),
        )),
    ],
  );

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
      tooltip: earlier ? 'Earlier by $nudgeLabel' : 'Later by $nudgeLabel',
      onPressed: canEdit ? () => setPoint(first, value + (earlier ? -nudgeMs : nudgeMs), reveal: true) : null,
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      ),
      onPressed: canEdit ? () => setPoint(first, position, reveal: true) : null,
      child: const Text('Set here', style: TextStyle(fontSize: 11,
        fontStyle: FontStyle.normal)),
    );
    return Container(
      decoration: BoxDecoration(color: surface.withAlpha(150),
        borderRadius: BorderRadius.circular(7)),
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
      await player.seek(Duration.zero);
      if (mounted) setState(() {
        start = 0; end = total; position = 0;
        zoom = 1; windowStart = 0; loop = false; error = null;
        detailTimer?.cancel();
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
    detailTimer?.cancel();
    waveformProgressTimer?.cancel();
    waveformRetryTimer?.cancel();
    initialFocusTimer?.cancel();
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
    final cursorColor = dark ? const Color(0xfffff176) : const Color(0xff7139c6);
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
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );
      final loopControl = InkWell(
        onTap: busy ? null : () => changeLoop(!loop),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Switch(value: loop, onChanged: busy ? null : changeLoop,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
          const SizedBox(width: 4),
          Flexible(child: Text('Repeat Trim Preview', style: const TextStyle(fontSize: 12),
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
                onPressed: busy ? null : () => playMode(loop),
                icon: Icon(playing && clipped == loop ? Icons.pause : Icons.play_arrow),
                label: FittedBox(fit: BoxFit.scaleDown,
                  child: Text(playing && clipped == loop ? 'Pause' : loop ? 'Play Loop' : 'Play')),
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
            Text('Tap time to edit · −/+ adjusts $nudgeLabel',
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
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
    child: SafeArea(child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: Padding(padding: const EdgeInsets.all(10),
        child: LayoutBuilder(builder: (context, viewport) {
          final height = viewport.maxHeight;
          // Resize only the waveform; keep cutting grips and touch controls
          // at usable sizes. Normal phones fit the whole editor; unusually
          // short windows and larger text retain a scrollable fallback.
          final waveHeight = (height - (zoom > 1 ? 450 : 406))
              .clamp(96.0, 112.0).toDouble();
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
    )),
  );
}

class _TrimWaveformPainter extends CustomPainter {
  const _TrimWaveformPainter(this.peaks, this.total, this.start, this.end,
    this.position, this.windowStart, this.span, this.dark, this.blue, this.green, this.red,
    this.detail, this.samples);
  final List<double> peaks;
  final int total, start, end, position;
  final double windowStart, span;
  final bool dark;
  final Color blue, green, red;
  final List<double> detail;
  final bool samples;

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
    canvas.drawRect(area, Paint()..color = dark ? const Color(0xff272d39) : const Color(0xffe7ebf1));
    if (right > left) canvas.drawRect(Rect.fromLTRB(left, top, right, bottom),
      Paint()..color = blue.withAlpha(dark ? 55 : 32));
    final grid = Paint()..color = muted.withAlpha(50)..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final dx = width * i / 4;
      canvas.drawLine(Offset(dx, top), Offset(dx, bottom), grid);
    }
    canvas.drawLine(Offset(0, center), Offset(width, center), grid);
    // Draw a solid, continuous peak envelope. Reduce the source bins to
    // screen columns by their extrema, preserving quiet gaps and transients.
    // A missing bin is not a silent bin: do not join across missing data.
    final waveColor = dark ? const Color(0xff70c5f5) : const Color(0xff2476b8);
    if (samples && detail.isNotEmpty) {
      final pen = Paint()..strokeWidth = 1.2..strokeCap = StrokeCap.round;
      Offset? previous;
      for (var i = 0; i + 1 < detail.length; i += 2) {
        final fraction = detail[i].clamp(0.0, 1.0).toDouble();
        final time = windowStart + fraction * span;
        final point = Offset(fraction * width,
          center - detail[i + 1].clamp(-1.0, 1.0).toDouble() * amplitude);
        pen.color = time >= start && time <= end ? waveColor : muted;
        if (previous != null) canvas.drawLine(previous, point, pen);
        if (detail.length <= width * 2) canvas.drawCircle(point, 1.6, pen);
        previous = point;
      }
    } else if (detail.isNotEmpty || peaks.isNotEmpty) {
      final isDetail = detail.isNotEmpty;
      final count = isDetail ? detail.length ~/ 2 : peaks.length;
      final sourceFrom = isDetail ? windowStart : 0.0;
      final sourceSpan = isDetail ? span : total.toDouble();
      final columns = width.ceil().clamp(1, 1200).toInt();
      final envelope = Path();
      final upper = <Offset>[];
      final lower = <Offset>[];
      void finishSegment() {
        if (upper.isEmpty) return;
        envelope.moveTo(upper.first.dx, upper.first.dy);
        for (final point in upper.skip(1)) {
          envelope.lineTo(point.dx, point.dy);
        }
        for (final point in lower.reversed) {
          envelope.lineTo(point.dx, point.dy);
        }
        envelope.close();
        upper.clear();
        lower.clear();
      }
      final baseline = Path();
      for (var column = 0; column < columns; column++) {
        final dx = width * column / columns;
        final nextX = width * (column + 1) / columns;
        final from = windowStart + span * column / columns;
        final to = windowStart + span * (column + 1) / columns;
        final first = ((from - sourceFrom) / sourceSpan * count)
            .floor().clamp(0, count - 1).toInt();
        final last = ((to - sourceFrom) / sourceSpan * count)
            .ceil().clamp(first + 1, count).toInt();
        var low = 0.0, high = 0.0;
        var seen = false;
        for (var i = first; i < last; i++) {
          final l = isDetail ? detail[i * 2] : -peaks[i];
          final h = isDetail ? detail[i * 2 + 1] : peaks[i];
          if (!l.isFinite || !h.isFinite || h > 1 || l > 1 ||
              l < -1 || h < -1 || l > h) continue;
          seen = true;
          if (l < low) low = l;
          if (h > high) high = h;
        }
        if (!seen) {
          finishSegment();
          continue;
        }
        upper.add(Offset(dx, center - high * amplitude));
        upper.add(Offset(nextX, center - high * amplitude));
        lower.add(Offset(dx, center - low * amplitude));
        lower.add(Offset(nextX, center - low * amplitude));
        // Real zero or sub-pixel amplitude still has a readable center line.
        baseline.moveTo(dx, center);
        baseline.lineTo(nextX, center);
      }
      finishSegment();
      void drawEnvelope(Color color) {
        canvas.drawPath(envelope, Paint()..color = color);
        canvas.drawPath(baseline, Paint()..color = color
          ..style = PaintingStyle.stroke..strokeWidth = .8);
      }
      drawEnvelope(muted.withAlpha(150));
      if (right > left) {
        canvas.save();
        canvas.clipRect(Rect.fromLTRB(left, top, right, bottom));
        drawEnvelope(waveColor);
        canvas.restore();
      }
    }
    canvas.restore();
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
      // A contrasting outline keeps the cursor legible over dense peaks.
      final cursorColor = dark ? const Color(0xfffff176) : const Color(0xff7139c6);
      final outline = Paint()..color = (dark ? const Color(0xff10131a) : Colors.white)
        ..strokeWidth = 6..strokeCap = StrokeCap.round;
      final paint = Paint()..color = cursorColor..strokeWidth = 3.5..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(cursor, top), Offset(cursor, bottom + 3), outline);
      canvas.drawLine(Offset(cursor, top), Offset(cursor, bottom + 3), paint);
      final pointer = Path()..moveTo(cursor - 6, bottom + 5)
        ..lineTo(cursor + 6, bottom + 5)..lineTo(cursor, bottom - 3)..close();
      canvas.drawPath(pointer, outline..style = PaintingStyle.stroke..strokeWidth = 2);
      canvas.drawPath(pointer, paint..style = PaintingStyle.fill);
    }
    for (var i = 0; i <= 4; i++) {
      final at = windowStart + span * i / 4;
      final tick = span < 20 ? '${at.toStringAsFixed(2)}ms'
          : span < 5000 ? trimTime(at.round()) : trimTime(at.round()).split('.').first;
      if (span < 5000 && i.isOdd) continue;
      label(tick, width * i / 4, bottom + 8, muted, font: 9);
    }
  }

  @override
  bool shouldRepaint(covariant _TrimWaveformPainter old) =>
    old.peaks != peaks || old.total != total || old.start != start || old.end != end ||
    old.position != position || old.windowStart != windowStart || old.span != span ||
    old.detail != detail || old.samples != samples ||
    old.dark != dark || old.blue != blue || old.green != green || old.red != red;
}
