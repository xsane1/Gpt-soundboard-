package com.audioxpert.soundpad

import android.app.Activity
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.max

object SoundboardWaveform {
    private val analyzing = AtomicBoolean(false)
    private val cache = object : LinkedHashMap<String, DoubleArray>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, DoubleArray>?): Boolean =
            size > 24
    }

    fun read(activity: Activity, path: String?, result: MethodChannel.Result) {
        // Avoid parallel full-file decoding on low-memory devices.
        if (!analyzing.compareAndSet(false, true)) {
            result.error("waveform_busy", "Audio analysis is already running.", null)
            return
        }
        Thread {
            try {
                val file = File(requireNotNull(path)).canonicalFile
                val root = File(activity.applicationInfo.dataDir).canonicalFile
                require(file.path.startsWith(root.path + File.separator) && file.isFile)
                val key = "${file.path}:${file.length()}:${file.lastModified()}"
                val peaks = synchronized(cache) { cache[key] } ?: decode(file.path).also {
                    synchronized(cache) { cache[key] = it }
                }
                activity.runOnUiThread { result.success(peaks.toList()) }
            } catch (e: Exception) {
                activity.runOnUiThread { result.error("waveform", e.message, null) }
            } finally {
                analyzing.set(false)
            }
        }.start()
    }

    // Short, real PCM windows for the bank-name light. No microphone,
    // audio-session capture, or changes to the actual playback decoder.
    fun readBeat(activity: Activity, path: String?, startMs: Long, result: MethodChannel.Result) {
        if (startMs < 0L || startMs > 86_400_000L || !analyzing.compareAndSet(false, true)) {
            result.success(null)
            return
        }
        Thread {
            try {
                android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND)
                val file = File(requireNotNull(path)).canonicalFile
                val root = File(activity.applicationInfo.dataDir).canonicalFile
                require(file.path.startsWith(root.path + File.separator) && file.isFile)
                val beats = decodeBeat(file.path, startMs)
                activity.runOnUiThread { result.success(beats.toList()) }
            } catch (_: Exception) {
                activity.runOnUiThread { result.success(null) }
            } finally {
                analyzing.set(false)
            }
        }.start()
    }

    private fun decodeBeat(path: String, startMs: Long): DoubleArray {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        var started = false
        try {
            extractor.setDataSource(path)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: error("No audio track")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val start = startMs * 1000L
            val from = max(0L, start - 400_000L)
            val end = start + 8_000_000L
            val bins = ((end - from) / 40_000L).toInt()
            val power = DoubleArray(bins)
            val bass = DoubleArray(bins)
            val count = IntArray(bins)
            var low = 0.0
            if (from > 0L) extractor.seekTo(from, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val decoder = MediaCodec.createDecoderByType(requireNotNull(format.getString(MediaFormat.KEY_MIME)))
            codec = decoder
            decoder.configure(format, null, null, 0)
            decoder.start()
            started = true
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var encoding = AudioFormat.ENCODING_PCM_16BIT
            val info = MediaCodec.BufferInfo()
            val deadline = SystemClock.elapsedRealtime() + 4500L
            var inputDone = false
            var outputDone = false
            while (!outputDone) {
                check(SystemClock.elapsedRealtime() < deadline)
                if (!inputDone) {
                    val i = decoder.dequeueInputBuffer(1000)
                    if (i >= 0) {
                        val buffer = requireNotNull(decoder.getInputBuffer(i))
                        buffer.clear()
                        val time = extractor.sampleTime
                        val n = if (time < 0 || time >= end + 100_000L) -1
                            else extractor.readSampleData(buffer, 0)
                        if (n < 0) {
                            decoder.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            decoder.queueInputBuffer(i, 0, n, max(0L, time), 0)
                            extractor.advance()
                        }
                    }
                }
                val i = decoder.dequeueOutputBuffer(info, 1000)
                if (i == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val output = decoder.outputFormat
                    rate = output.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = output.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    encoding = if (output.containsKey(MediaFormat.KEY_PCM_ENCODING))
                        output.getInteger(MediaFormat.KEY_PCM_ENCODING) else AudioFormat.ENCODING_PCM_16BIT
                } else if (i >= 0) {
                    try {
                        if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            require(rate > 0 && channels > 0)
                            val bytes = when (encoding) {
                                AudioFormat.ENCODING_PCM_FLOAT -> 4
                                AudioFormat.ENCODING_PCM_16BIT -> 2
                                AudioFormat.ENCODING_PCM_8BIT -> 1
                                else -> error("Unsupported PCM")
                            }
                            val buffer = requireNotNull(decoder.getOutputBuffer(i)).duplicate().order(ByteOrder.nativeOrder())
                            buffer.position(info.offset)
                            buffer.limit(info.offset + info.size)
                            val base = buffer.position()
                            val frameBytes = channels * bytes
                            val frames = buffer.remaining() / frameBytes
                            val first = ((from - info.presentationTimeUs) * rate / 1_000_000L)
                                .coerceIn(0L, frames.toLong()).toInt()
                            val last = ((end - info.presentationTimeUs) * rate / 1_000_000L)
                                .coerceIn(0L, frames.toLong()).toInt()
                            val alpha = 1.0 - kotlin.math.exp(-2.0 * Math.PI * 150.0 / rate)
                            for (frame in first until last) {
                                buffer.position(base + frame * frameBytes)
                                var mono = 0.0
                                var energy = 0.0
                                repeat(channels) {
                                    val raw = when (encoding) {
                                        AudioFormat.ENCODING_PCM_FLOAT -> buffer.float.toDouble()
                                        AudioFormat.ENCODING_PCM_8BIT -> ((buffer.get().toInt() and 255) - 128) / 128.0
                                        else -> buffer.short.toInt() / 32768.0
                                    }
                                    val sample = if (raw.isFinite()) raw.coerceIn(-1.0, 1.0) else 0.0
                                    mono += sample
                                    energy += sample * sample
                                }
                                low += alpha * (mono / channels - low)
                                val time = info.presentationTimeUs + frame * 1_000_000L / rate
                                val bin = ((time - from) / 40_000L).toInt()
                                if (time >= from && time < end && bin in power.indices) {
                                    power[bin] += energy / channels
                                    bass[bin] += low * low
                                    count[bin]++
                                }
                            }
                        }
                        outputDone = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    } finally {
                        decoder.releaseOutputBuffer(i, false)
                    }
                }
            }
            check(count.any { it > 0 })
            for (i in power.indices) {
                if (count[i] > 0) {
                    power[i] = kotlin.math.sqrt(power[i] / count[i])
                    bass[i] = kotlin.math.sqrt(bass[i] / count[i])
                }
            }
            fun onset(values: DoubleArray, i: Int): Double {
                var total = 0.0
                var n = 0
                for (j in max(0, i - 10) until i) {
                    total += values[j]
                    n++
                }
                val baseline = if (n > 0) total / n else 0.0
                val energy = values[i]
                if (energy < .008) return 0.0
                return ((energy - baseline * 1.08) / (baseline + .012) * .85)
                    .coerceIn(0.0, 1.0)
            }
            val offset = ((start - from) / 40_000L).toInt()
            return DoubleArray(200) { i ->
                val j = i + offset
                // Bass transients drive the flash. A quieter broadband
                // contribution supports percussion with very little low end.
                max(onset(bass, j), .28 * onset(power, j))
            }
        } finally {
            if (started) try { codec?.stop() } catch (_: Exception) {}
            try { codec?.release() } catch (_: Exception) {}
            extractor.release()
        }
    }

    private fun decode(path: String): DoubleArray {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        var started = false
        try {
            extractor.setDataSource(path)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: error("No audio track")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val duration = format.getLong(MediaFormat.KEY_DURATION)
            require(duration > 0)
            val decoder = MediaCodec.createDecoderByType(requireNotNull(format.getString(MediaFormat.KEY_MIME)))
            codec = decoder
            decoder.configure(format, null, null, 0)
            decoder.start()
            started = true
            // For long tracks, decode short evenly spaced windows rather than
            // every PCM frame. All displayed amplitudes come from real audio.
            if (duration > 120_000_000L) {
                return sampledOverview(extractor, decoder, format, duration)
            }
            val peaks = DoubleArray(480)
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var encoding = AudioFormat.ENCODING_PCM_16BIT
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var decoded = false
            val deadline = SystemClock.elapsedRealtime() + 25_000L
            while (!outputDone) {
                check(SystemClock.elapsedRealtime() < deadline) { "Waveform analysis timed out" }
                if (!inputDone) {
                    val index = decoder.dequeueInputBuffer(1000)
                    if (index >= 0) {
                        val buffer = requireNotNull(decoder.getInputBuffer(index))
                        buffer.clear()
                        val count = extractor.readSampleData(buffer, 0)
                        if (count < 0) {
                            decoder.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            decoder.queueInputBuffer(index, 0, count, max(0L, extractor.sampleTime), 0)
                            extractor.advance()
                        }
                    }
                }
                val index = decoder.dequeueOutputBuffer(info, 1000)
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val output = decoder.outputFormat
                    rate = output.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = output.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    encoding = if (output.containsKey(MediaFormat.KEY_PCM_ENCODING))
                        output.getInteger(MediaFormat.KEY_PCM_ENCODING) else AudioFormat.ENCODING_PCM_16BIT
                } else if (index >= 0) {
                    try {
                        if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            val buffer = requireNotNull(decoder.getOutputBuffer(index)).duplicate()
                                .order(ByteOrder.nativeOrder())
                            buffer.position(info.offset)
                            buffer.limit(info.offset + info.size)
                            val bytes = when (encoding) {
                                AudioFormat.ENCODING_PCM_FLOAT -> 4
                                AudioFormat.ENCODING_PCM_16BIT -> 2
                                AudioFormat.ENCODING_PCM_8BIT -> 1
                                else -> error("Unsupported PCM encoding")
                            }
                            require(rate > 0 && channels > 0)
                            val frameBytes = channels * bytes
                            var frame = 0L
                            while (buffer.remaining() >= frameBytes) {
                                var peak = 0.0
                                repeat(channels) {
                                    val amplitude = when (encoding) {
                                        AudioFormat.ENCODING_PCM_FLOAT -> abs(buffer.float.toDouble())
                                        AudioFormat.ENCODING_PCM_8BIT -> abs((buffer.get().toInt() and 255) - 128) / 128.0
                                        else -> abs(buffer.short.toInt()) / 32768.0
                                    }
                                    if (amplitude.isFinite()) peak = max(peak, amplitude)
                                }
                                val time = max(0L, info.presentationTimeUs + frame * 1000000L / rate)
                                val bin = (time.toDouble() / duration * peaks.size).toInt().coerceIn(0, peaks.lastIndex)
                                peaks[bin] = max(peaks[bin], peak.coerceIn(0.0, 1.0))
                                frame++
                                decoded = true
                            }
                        }
                        outputDone = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    } finally {
                        decoder.releaseOutputBuffer(index, false)
                    }
                }
            }
            check(decoded) { "No decoded audio samples" }
            return peaks
        } finally {
            if (started) try { codec?.stop() } catch (_: Exception) {}
            try { codec?.release() } catch (_: Exception) {}
            extractor.release()
        }
    }

    private fun sampledOverview(
        extractor: MediaExtractor, decoder: MediaCodec, format: MediaFormat, duration: Long
    ): DoubleArray {
        val peaks = DoubleArray(96)
        val deadline = SystemClock.elapsedRealtime() + 20_000L
        var encoding = AudioFormat.ENCODING_PCM_16BIT
        var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        val info = MediaCodec.BufferInfo()
        for (bin in peaks.indices) {
            check(SystemClock.elapsedRealtime() < deadline) { "Waveform overview timed out" }
            val target = duration * (2L * bin + 1L) / (2L * peaks.size)
            val from = max(0L, target - 60_000L)
            val until = minOf(duration, target + 60_000L)
            extractor.seekTo(from, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            // Do not flush before the first decode: some codecs need the
            // initial codec-specific data delivered by configure/start.
            if (bin != 0) decoder.flush()
            var inputDone = false
            var outputDone = false
            var seen = false
            var peak = 0.0
            while (!outputDone) {
                check(SystemClock.elapsedRealtime() < deadline) { "Waveform overview timed out" }
                if (!inputDone) {
                    val index = decoder.dequeueInputBuffer(1000)
                    if (index >= 0) {
                        val buffer = requireNotNull(decoder.getInputBuffer(index))
                        buffer.clear()
                        val time = extractor.sampleTime
                        val count = if (time < 0 || time > until + 100_000L) -1
                            else extractor.readSampleData(buffer, 0)
                        if (count < 0) {
                            decoder.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            decoder.queueInputBuffer(index, 0, count, max(0L, time), 0)
                            extractor.advance()
                        }
                    }
                }
                val index = decoder.dequeueOutputBuffer(info, 1000)
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val output = decoder.outputFormat
                    rate = output.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = output.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    encoding = if (output.containsKey(MediaFormat.KEY_PCM_ENCODING))
                        output.getInteger(MediaFormat.KEY_PCM_ENCODING) else AudioFormat.ENCODING_PCM_16BIT
                } else if (index >= 0) {
                    try {
                        if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            val buffer = requireNotNull(decoder.getOutputBuffer(index)).duplicate()
                                .order(ByteOrder.nativeOrder())
                            buffer.position(info.offset)
                            buffer.limit(info.offset + info.size)
                            val bytes = when (encoding) {
                                AudioFormat.ENCODING_PCM_FLOAT -> 4
                                AudioFormat.ENCODING_PCM_16BIT -> 2
                                AudioFormat.ENCODING_PCM_8BIT -> 1
                                else -> error("Unsupported PCM encoding")
                            }
                            require(rate > 0 && channels > 0)
                            val frameBytes = channels * bytes
                            val base = buffer.position()
                            val frames = buffer.remaining() / frameBytes
                            val first = ((from - info.presentationTimeUs) * rate / 1_000_000L)
                                .coerceIn(0L, frames.toLong()).toInt()
                            val last = ((until - info.presentationTimeUs) * rate / 1_000_000L)
                                .coerceIn(0L, frames.toLong()).toInt()
                            for (frame in first until last) {
                                buffer.position(base + frame * frameBytes)
                                repeat(channels) {
                                    val amplitude = when (encoding) {
                                        AudioFormat.ENCODING_PCM_FLOAT -> abs(buffer.float.toDouble())
                                        AudioFormat.ENCODING_PCM_8BIT -> abs((buffer.get().toInt() and 255) - 128) / 128.0
                                        else -> abs(buffer.short.toInt()) / 32768.0
                                    }
                                    if (amplitude.isFinite()) {
                                        seen = true
                                        peak = max(peak, amplitude)
                                    }
                                }
                            }
                        }
                        outputDone = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    } finally {
                        decoder.releaseOutputBuffer(index, false)
                    }
                }
            }
            // Missing samples are not represented as fabricated silence.
            check(seen) { "Audio format does not support sampled waveform seeking" }
            peaks[bin] = peak.coerceIn(0.0, 1.0)
        }
        return peaks
    }

}
