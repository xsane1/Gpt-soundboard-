package com.soundboardx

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

    // Decode just the visible range. Return signed min/max pairs for detail,
    // or timestamp/amplitude pairs (first channel) at sample zoom.
    fun readRange(activity: Activity, path: String?, fromUs: Long, untilUs: Long,
                  result: MethodChannel.Result) {
        if (!analyzing.compareAndSet(false, true)) {
            result.error("waveform_busy", "Audio analysis is already running.", null)
            return
        }
        Thread {
            try {
                val file = File(requireNotNull(path)).canonicalFile
                val root = File(activity.applicationInfo.dataDir).canonicalFile
                require(file.path.startsWith(root.path + File.separator) && file.isFile)
                require(fromUs >= 0 && untilUs > fromUs && untilUs - fromUs <= 30_000_000L)
                val values = decode(file.path, fromUs, untilUs)
                activity.runOnUiThread { result.success(values.toList()) }
            } catch (e: Exception) {
                activity.runOnUiThread { result.error("waveform", e.message, null) }
            } finally {
                analyzing.set(false)
            }
        }.start()
    }

    private fun decode(path: String, fromUs: Long? = null, untilUs: Long? = null): DoubleArray {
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
            val detail = fromUs != null && untilUs != null
            val from = fromUs ?: 0L
            val until = untilUs ?: duration
            val samples = detail && until - from <= 5_000L
            if (detail) {
                require(from < duration && until > from)
                extractor.seekTo(from, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            }
            // For long tracks, decode short evenly spaced windows rather than
            // every PCM frame. All displayed amplitudes come from real audio.
            if (!detail && duration > 120_000_000L) {
                return sampledOverview(extractor, decoder, format, duration)
            }
            val peaks = DoubleArray(if (detail) 2048 else 480) { if (detail) 2.0 else 0.0 }
            val samplePoints = ArrayList<Double>(512)
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var encoding = AudioFormat.ENCODING_PCM_16BIT
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var decoded = false
            val deadline = SystemClock.elapsedRealtime() + if (detail) 10_000L else 25_000L
            while (!outputDone) {
                check(SystemClock.elapsedRealtime() < deadline) { "Waveform analysis timed out" }
                if (!inputDone) {
                    val index = decoder.dequeueInputBuffer(1000)
                    if (index >= 0) {
                        val buffer = requireNotNull(decoder.getInputBuffer(index))
                        buffer.clear()
                        val time = extractor.sampleTime
                        val count = if (detail && (time < 0 || time > until + 100_000L)) -1
                            else extractor.readSampleData(buffer, 0)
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
                            val base = buffer.position()
                            val frames = buffer.remaining() / frameBytes
                            val first = if (detail) (((from - info.presentationTimeUs) * rate + 999_999L) / 1_000_000L)
                                .coerceIn(0L, frames.toLong()).toInt() else 0
                            val last = if (detail) (((until - info.presentationTimeUs) * rate + 999_999L) / 1_000_000L)
                                .coerceIn(0L, frames.toLong()).toInt() else frames
                            buffer.position(base + first * frameBytes)
                            for (frame in first until last) {
                                val time = info.presentationTimeUs + frame.toLong() * 1_000_000L / rate
                                var low = 1.0
                                var high = -1.0
                                var firstChannel = 0.0
                                var seen = false
                                repeat(channels) { channel ->
                                    val amplitude = when (encoding) {
                                        AudioFormat.ENCODING_PCM_FLOAT -> buffer.float.toDouble()
                                        AudioFormat.ENCODING_PCM_8BIT -> ((buffer.get().toInt() and 255) - 128) / 128.0
                                        else -> buffer.short.toInt() / 32768.0
                                    }
                                    if (amplitude.isFinite()) {
                                        val value = amplitude.coerceIn(-1.0, 1.0)
                                        if (channel == 0) firstChannel = value
                                        low = minOf(low, value)
                                        high = max(high, value)
                                        seen = true
                                    }
                                }
                                if (!seen || (detail && (time < from || time >= until))) continue
                                if (samples) {
                                    // Bounded even for unusual high sample-rate files.
                                    if (samplePoints.size < 8192) {
                                        samplePoints.add((time - from).toDouble() / (until - from))
                                        samplePoints.add(firstChannel)
                                    }
                                } else if (detail) {
                                    val bin = ((time - from).toDouble() / (until - from) * (peaks.size / 2))
                                        .toInt().coerceIn(0, peaks.size / 2 - 1) * 2
                                    if (peaks[bin] == 2.0) {
                                        peaks[bin] = low
                                        peaks[bin + 1] = high
                                    } else {
                                        peaks[bin] = minOf(peaks[bin], low)
                                        peaks[bin + 1] = max(peaks[bin + 1], high)
                                    }
                                } else {
                                    val bin = (max(0L, time).toDouble() / duration * peaks.size)
                                        .toInt().coerceIn(0, peaks.lastIndex)
                                    peaks[bin] = max(peaks[bin], max(abs(low), abs(high)))
                                }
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
            return if (samples) samplePoints.toDoubleArray() else peaks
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
