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
    private data class Waveform(val binMs: Long, val peaks: DoubleArray)
    private val cache = object : LinkedHashMap<String, Waveform>(6, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Waveform>?): Boolean =
            size > 4
    }
    private var cacheGeneration = 0L

    // The waveform is derived from the original audio file. Dropping these
    // cached envelopes cannot change a saved pad, trim range or playback.
    fun clearCache() = synchronized(cache) {
        cacheGeneration++
        cache.clear()
    }

    fun read(activity: Activity, path: String?, result: MethodChannel.Result) {
        val generation = synchronized(cache) { cacheGeneration }
        // Wait for an in-flight meter read off the UI thread.
        Thread {
            var acquired = false
            try {
                val file = File(requireNotNull(path)).canonicalFile
                val root = File(activity.applicationInfo.dataDir).canonicalFile
                require(file.path.startsWith(root.path + File.separator) && file.isFile)
                val key = "${file.path}:${file.length()}:${file.lastModified()}"
                val waveform = synchronized(cache) { cache[key] } ?: run {
                    val waitUntil = SystemClock.elapsedRealtime() + 5_000L
                    while (!analyzing.compareAndSet(false, true)) {
                        check(SystemClock.elapsedRealtime() < waitUntil) { "Audio analysis is busy" }
                        Thread.sleep(40)
                    }
                    acquired = true
                    (synchronized(cache) { cache[key] } ?: decode(file.path)).also {
                        synchronized(cache) {
                            // Do not repopulate a cache purged during decoding.
                            if (generation == cacheGeneration) cache[key] = it
                        }
                    }
                }
                val values = FloatArray(waveform.peaks.size) { waveform.peaks[it].toFloat() }
                activity.runOnUiThread {
                    result.success(mapOf("binMs" to waveform.binMs, "peaks" to values))
                }
            } catch (e: Exception) {
                activity.runOnUiThread { result.error("waveform", e.message, null) }
            } finally {
                if (acquired) analyzing.set(false)
            }
        }.start()
    }

    // A short, position-indexed PCM envelope, independent of playback.
    // Shares the one-decoder gate with the trim overview.
    fun readMeter(activity: Activity, path: String?, startMs: Long, result: MethodChannel.Result,
                  fast: Boolean = false, rmsOnly: Boolean = false) {
        if (!analyzing.compareAndSet(false, true)) {
            result.success(null)
            return
        }
        Thread {
            try {
                val file = File(requireNotNull(path)).canonicalFile
                val root = File(activity.applicationInfo.dataDir).canonicalFile
                require(file.path.startsWith(root.path + File.separator) && file.isFile)
                require(startMs in 0L..86_400_000L)
                val levels = decode(file.path, startMs * 1000L, fast, rmsOnly).peaks
                activity.runOnUiThread { result.success(levels.toList()) }
            } catch (_: Exception) {
                activity.runOnUiThread { result.success(null) }
            } finally {
                analyzing.set(false)
            }
        }.apply { priority = if (fast) Thread.NORM_PRIORITY - 1 else Thread.MIN_PRIORITY }.start()
    }

    private fun decode(path: String, meterStart: Long? = null, fast: Boolean = false,
                       rmsOnly: Boolean = false): Waveform {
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
            // Every PCM frame contributes to the original-file timeline.
            // Cap the envelope memory; never sample sparse seek windows.
            val meter = meterStart != null
            val from = meterStart ?: 0L
            val maxBins = 90_000L
            val binMs = if (meter) (if (fast) 25L else 50L)
                else max(10L, (duration + maxBins * 1_000L - 1) / (maxBins * 1_000L))
            val binUs = binMs * 1000L
            val until = if (meter) minOf(duration, from + binUs * 160L) else duration
            val peaks = DoubleArray(if (meter) 160 else ((duration + binUs - 1) / binUs).toInt())
            val covered = if (meter) null else BooleanArray(peaks.size)
            val energy = if (meter) DoubleArray(peaks.size) else null
            val counts = if (meter) IntArray(peaks.size) else null
            if (meter) {
                if (from >= duration) return Waveform(binMs, peaks)
                extractor.seekTo(max(0L, from - 150_000L), MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            }
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var encoding = AudioFormat.ENCODING_PCM_16BIT
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var decoded = false
            val deadline = SystemClock.elapsedRealtime() + if (meter) 3500L else 60_000L
            while (!outputDone) {
                check(SystemClock.elapsedRealtime() < deadline) { "Waveform analysis timed out" }
                if (!inputDone) {
                    val index = decoder.dequeueInputBuffer(1000)
                    if (index >= 0) {
                        val buffer = requireNotNull(decoder.getInputBuffer(index))
                        buffer.clear()
                        val count = if (meter && extractor.sampleTime > until + 100_000L) -1 else extractor.readSampleData(buffer, 0)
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
                            if (!meter && encoding == AudioFormat.ENCODING_PCM_16BIT &&
                                info.presentationTimeUs >= 0L) {
                                // Process consecutive frames in their exact envelope bin.
                                // Integer maxima avoid per-frame float conversion and division.
                                val samples = buffer.asShortBuffer()
                                val frames = (samples.remaining() / channels).toLong()
                                val pts = info.presentationTimeUs
                                while (frame < frames) {
                                    val time = pts + frame * 1_000_000L / rate
                                    if (time >= until) break
                                    val bin = (time / binUs).toInt()
                                    if (bin !in peaks.indices) break
                                    val boundary = minOf(until, (bin.toLong() + 1L) * binUs)
                                    val next = minOf(frames, max(frame + 1L,
                                        ((boundary - pts) * rate + 999_999L) / 1_000_000L))
                                    var magnitude = 0
                                    repeat(((next - frame) * channels).toInt()) {
                                        magnitude = max(magnitude, abs(samples.get().toInt()))
                                    }
                                    peaks[bin] = max(peaks[bin], magnitude / 32768.0)
                                    covered?.set(bin, true)
                                    decoded = true
                                    frame = next
                                }
                            } else while (buffer.remaining() >= frameBytes) {
                                var peak = 0.0
                                var square = 0.0
                                repeat(channels) {
                                    val amplitude = when (encoding) {
                                        AudioFormat.ENCODING_PCM_FLOAT -> abs(buffer.float.toDouble())
                                        AudioFormat.ENCODING_PCM_8BIT -> abs((buffer.get().toInt() and 255) - 128) / 128.0
                                        else -> abs(buffer.short.toInt()) / 32768.0
                                    }
                                    if (amplitude.isFinite()) {
                                        peak = max(peak, amplitude)
                                        if (rmsOnly) {
                                            val value = amplitude.coerceIn(0.0, 1.0)
                                            square += value * value
                                        }
                                    }
                                }
                                val time = max(0L, info.presentationTimeUs + frame * 1000000L / rate)
                                frame++
                                if (time < from || time >= until) continue
                                val bin = ((time - from) / binUs).toInt()
                                if (bin !in peaks.indices) continue
                                val value = peak.coerceIn(0.0, 1.0)
                                peaks[bin] = max(peaks[bin], value)
                                covered?.set(bin, true)
                                if (energy != null && counts != null) {
                                    energy[bin] += if (rmsOnly) square / channels else value * value
                                    counts[bin]++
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
            if (energy != null && counts != null) {
                for (i in peaks.indices) {
                    val rms = if (counts[i] > 0) kotlin.math.sqrt(energy[i] / counts[i]) else 0.0
                    // Fast peaks give kick/transient response; RMS prevents a
                    // constant full bar on heavily limited songs.
                    // The studio history keeps real 25 ms RMS variation.
                    // A fraction of the peak floors many compressed songs
                    // near a constant value; other themes still need it.
                    peaks[i] = (if (rmsOnly) rms else max(rms, peaks[i] * (if (fast) 0.70 else 0.45)))
                        .coerceIn(0.0, 1.0)
                }
            }
            // Unobserved regions are not fabricated silence.
            if (covered != null) {
                for (i in peaks.indices) if (!covered[i]) peaks[i] = -1.0
            }
            return Waveform(binMs, peaks)
        } finally {
            if (started) try { codec?.stop() } catch (_: Exception) {}
            try { codec?.release() } catch (_: Exception) {}
            extractor.release()
        }
    }

}
