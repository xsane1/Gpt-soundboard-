package com.soundboardx

import android.app.Activity
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.DataInputStream
import java.io.DataOutputStream
import java.security.MessageDigest
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.max

object SoundboardWaveform {
    private val analyzing = AtomicBoolean(false)
    private val detailing = AtomicBoolean(false)
    @Volatile private var progress: Pair<String, DoubleArray>? = null
    private val cache = object : LinkedHashMap<String, DoubleArray>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, DoubleArray>?): Boolean =
            size > 12
    }

    fun read(activity: Activity, path: String?, result: MethodChannel.Result) {
        // Avoid parallel full-file decoding on low-memory devices.
        if (!analyzing.compareAndSet(false, true)) {
            result.error("waveform_busy", "Audio analysis is already running.", null)
            return
        }
        progress = null
        Thread {
            try {
                // User-requested editor work: avoid starving decoding in the background CPU group.
                android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_DEFAULT + 1)
                val file = File(requireNotNull(path)).canonicalFile
                val root = File(activity.applicationInfo.dataDir).canonicalFile
                require(file.path.startsWith(root.path + File.separator) && file.isFile)
                val key = "${file.path}:${file.length()}:${file.lastModified()}"
                val dir = File(activity.cacheDir, "waveforms_v2")
                val name = MessageDigest.getInstance("SHA-256").digest(key.toByteArray(Charsets.UTF_8))
                    .joinToString("") { "%02x".format(it.toInt() and 255) }
                val stored = File(dir, name)
                val cached = synchronized(cache) { cache[key] } ?: readCache(stored)
                val peaks = if (cached != null) cached else {
                    var quick: DoubleArray? = null
                    var partial: DoubleArray? = null
                    // A long file should have a usable approximate overview
                    // before the complete PCM envelope finishes. Never cache
                    // the approximate result as an exact analysis.
                    try {
                        quick = quickOverview(file.path) { values ->
                            progress = Pair(path.orEmpty(), values)
                            if (values.any { it >= 0.0 }) partial = values
                        }
                    } catch (e: Exception) {
                        android.util.Log.w("SoundboardWaveform", "Quick overview failed", e)
                    }
                    if (quick != null) progress = Pair(path.orEmpty(), quick)
                    try {
                        val exact = decode(file.path, onProgress = { values ->
                            // Keep a complete approximate timeline visible
                            // until the exact timeline is ready.
                            if (quick == null) {
                                partial = values
                                progress = Pair(path.orEmpty(), values)
                            }
                        })
                        writeCache(dir, stored, exact)
                        synchronized(cache) { cache[key] = exact }
                        exact
                    } catch (e: Exception) {
                        android.util.Log.w("SoundboardWaveform", "Full overview failed", e)
                        quick ?: partial ?: throw e
                    }
                }
                progress = Pair(path.orEmpty(), peaks)
                activity.runOnUiThread { result.success(peaks.toList()) }
            } catch (e: Exception) {
                android.util.Log.w("SoundboardWaveform", "Overview unavailable", e)
                activity.runOnUiThread { result.error("waveform", e.message, null) }
            } finally {
                analyzing.set(false)
            }
        }.start()
    }

    fun readProgress(path: String?, result: MethodChannel.Result) {
        val current = progress
        result.success(if (current != null && current.first == path) current.second.toList() else null)
    }

    private fun readCache(file: File): DoubleArray? = try {
        DataInputStream(file.inputStream().buffered()).use { stream ->
            val size = stream.readInt()
            require(size in 1024..32768 && file.length() == 4L + size * 8L)
            DoubleArray(size) { stream.readDouble().also { require(it.isFinite() && it in -1.0..1.0) } }
        }
    } catch (_: Exception) { null }

    private fun writeCache(dir: File, file: File, peaks: DoubleArray) {
        val temp = File(dir, file.name + ".tmp")
        try {
            dir.mkdirs()
            DataOutputStream(temp.outputStream().buffered()).use { stream ->
                stream.writeInt(peaks.size)
                for (peak in peaks) stream.writeDouble(peak)
            }
            if (!temp.renameTo(file)) temp.delete()
            dir.listFiles()?.filter { it.isFile && !it.name.endsWith(".tmp") }
                ?.sortedByDescending { it.lastModified() }?.drop(12)?.forEach { it.delete() }
        } catch (_: Exception) { temp.delete() }
    }

    // Decode just the visible range. Return signed min/max pairs for detail,
    // or timestamp/amplitude pairs (first channel) at sample zoom.
    fun readRange(activity: Activity, path: String?, fromUs: Long, untilUs: Long,
                  result: MethodChannel.Result) {
        if (!detailing.compareAndSet(false, true)) {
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
                detailing.set(false)
            }
        }.start()
    }

    private fun decode(path: String, fromUs: Long? = null, untilUs: Long? = null,
                       onProgress: ((DoubleArray) -> Unit)? = null): DoubleArray {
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
            // Scan the entire timeline, including quiet gaps. Keep only a
            // bounded peak envelope, not decoded PCM in memory. Aim for
            // 100 ms bins even on long tracks, capped at 32768 values.
            val bins = ((duration + 99_999L) / 100_000L).coerceIn(1024L, 32768L).toInt()
            val peaks = DoubleArray(if (detail) 2048 else bins) { if (detail) 2.0 else -1.0 }
            val samplePoints = ArrayList<Double>(512)
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var encoding = AudioFormat.ENCODING_PCM_16BIT
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var decoded = false
            val deadline = SystemClock.elapsedRealtime() + if (detail) 10_000L else 120_000L
            var lastProgress = 0L
            while (!outputDone) {
                check(SystemClock.elapsedRealtime() < deadline) { "Waveform analysis timed out" }
                // Visible precision work gets CPU priority over the overview.
                if (!detail && detailing.get()) Thread.sleep(2)
                // Keep the codec fed without waiting for output after every
                // compressed packet. Bound each batch so output is drained promptly.
                var fed = false
                for (batch in 0 until 12) {
                    if (inputDone) break
                    val index = decoder.dequeueInputBuffer(0)
                    if (index < 0) break
                    fed = true
                    run {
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
                val index = decoder.dequeueOutputBuffer(info, if (fed) 0L else 2000L)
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
                            if (!detail) {
                                // Compute time-bin boundaries once per group of frames,
                                // not for every PCM sample. All samples still contribute.
                                var frame = first
                                while (frame < last) {
                                    val time = max(0L, info.presentationTimeUs + frame.toLong() * 1_000_000L / rate)
                                    val bin = (time * peaks.size / duration).coerceIn(0L, peaks.lastIndex.toLong()).toInt()
                                    val boundary = ((bin + 1L) * duration + peaks.size - 1L) / peaks.size
                                    val endFrame = (((boundary - info.presentationTimeUs) * rate + 999_999L) / 1_000_000L)
                                        .coerceIn(frame.toLong() + 1L, last.toLong()).toInt()
                                    val count = (endFrame - frame) * channels
                                    var peak = -1.0
                                    when (encoding) {
                                        AudioFormat.ENCODING_PCM_16BIT -> {
                                            var maximum = 0
                                            repeat(count) { maximum = max(maximum, abs(buffer.short.toInt())) }
                                            peak = maximum / 32768.0
                                        }
                                        AudioFormat.ENCODING_PCM_8BIT -> {
                                            var maximum = 0
                                            repeat(count) { maximum = max(maximum, abs((buffer.get().toInt() and 255) - 128)) }
                                            peak = maximum / 128.0
                                        }
                                        else -> repeat(count) {
                                            val value = abs(buffer.float.toDouble())
                                            if (value.isFinite()) peak = max(peak, value.coerceAtMost(1.0))
                                        }
                                    }
                                    if (peak >= 0.0) {
                                        peaks[bin] = max(peaks[bin], peak)
                                        decoded = true
                                    }
                                    frame = endFrame
                                }
                                val now = SystemClock.elapsedRealtime()
                                if (onProgress != null && decoded && now - lastProgress >= 350L) {
                                    onProgress(peaks.copyOf())
                                    lastProgress = now
                                }
                            } else for (frame in first until last) {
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

    private fun quickOverview(path: String, onProgress: (DoubleArray) -> Unit): DoubleArray? {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        var started = false
        try {
            extractor.setDataSource(path)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: error("No audio track")
            val format = extractor.getTrackFormat(track)
            val duration = format.getLong(MediaFormat.KEY_DURATION)
            if (duration <= 120_000_000L) return null
            extractor.selectTrack(track)
            val decoder = MediaCodec.createDecoderByType(requireNotNull(format.getString(MediaFormat.KEY_MIME)))
            codec = decoder
            decoder.configure(format, null, null, 0)
            decoder.start()
            started = true
            return sampledOverview(extractor, decoder, format, duration, onProgress)
        } finally {
            if (started) try { codec?.stop() } catch (_: Exception) {}
            try { codec?.release() } catch (_: Exception) {}
            extractor.release()
        }
    }

    private fun sampledOverview(
        extractor: MediaExtractor, decoder: MediaCodec, format: MediaFormat, duration: Long,
        onProgress: (DoubleArray) -> Unit
    ): DoubleArray {
        val peaks = DoubleArray(96) { -1.0 }
        val deadline = SystemClock.elapsedRealtime() + 15_000L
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
            if (seen) peaks[bin] = peak.coerceIn(0.0, 1.0)
            if (bin % 8 == 7) onProgress(peaks.copyOf())
        }
        check(peaks.any { it >= 0.0 }) { "No sampled audio" }
        return peaks
    }

}
