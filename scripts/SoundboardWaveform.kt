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
                val peaks = decode(file.path)
                activity.runOnUiThread { result.success(peaks.toList()) }
            } catch (e: Exception) {
                activity.runOnUiThread { result.error("waveform", e.message, null) }
            } finally {
                analyzing.set(false)
            }
        }.start()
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
            val peaks = DoubleArray(480)
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var encoding = AudioFormat.ENCODING_PCM_16BIT
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var decoded = false
            val deadline = SystemClock.elapsedRealtime() + 90000L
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
}
