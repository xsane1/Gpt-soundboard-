package com.ryanheise.just_audio;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;

// In-place PCM equalization with independent bands and channel histories.
// No FFT, added audio delay, resampling, or change to the number of frames.
final class SoundboardEqDsp {
    static final class Target {
        final double bass, mid, treble;
        Target(double bass, double mid, double treble) {
            this.bass = bounded(bass);
            this.mid = bounded(mid);
            this.treble = bounded(treble);
        }
        private static double bounded(double v) {
            return Double.isFinite(v) ? Math.max(-9, Math.min(9, v)) : 0;
        }
        boolean same(Target t) {
            return bass == t.bass && mid == t.mid && treble == t.treble;
        }
        boolean flat() { return bass == 0 && mid == 0 && treble == 0; }
    }
    static final Target FLAT = new Target(0, 0, 0);

    // Band-limited bass and broad vocal mids. Edges are half-gain points
    // with smooth transitions, not brick-wall cuts. Treble keeps its shelf.
    static final double BASS_LOW_HZ = 40, BASS_HIGH_HZ = 200;
    static final double MID_LOW_HZ = 250, MID_HIGH_HZ = 2000, TREBLE_HZ = 4500;
    private static final double[] BUTTERWORTH_Q = {0.541196100146197, 1.306562964876377};
    private final Filter[] filters = {
        new Filter(), new Filter(), new Filter(), new Filter(), // bass window
        new Filter(), new Filter(), new Filter(), new Filter(), // mid window
        new Filter() // treble shelf
    };
    private int rate, channels;
    private Target target = FLAT;

    // Leave 1 dB of peak margin for the downstream playback-speed/pitch
    // processor and Android's audio output. Quiet EQ boosts are unchanged.
    static final double PEAK_CEILING = Math.pow(10, -1.0 / 20);
    private static final int MAX_BLOCK_FRAMES = 2048;
    private double[] filtered, requiredGain;
    private double headroomGain = 1, attackStep, releaseStep;
    private int holdFrames, holdRemaining;


    void configure(int sampleRate, int channelCount, Target settings) {
        rate = sampleRate;
        channels = channelCount;
        // Reuse scratch storage; never queue extra samples or add start latency.
        filtered = new double[MAX_BLOCK_FRAMES * channelCount];
        requiredGain = new double[MAX_BLOCK_FRAMES];
        headroomGain = 1;
        holdRemaining = 0;
        attackStep = 1.0 / Math.max(1, sampleRate / 200); // up to 5 ms
        holdFrames = Math.max(1, sampleRate * 35 / 1000);
        releaseStep = -Math.expm1(-1.0 / Math.max(1.0, sampleRate * 0.12));
        for (Filter filter : filters) filter.reset(channelCount);
        target = settings;
        updateWindow(0, BASS_LOW_HZ, BASS_HIGH_HZ, settings.bass, 0);
        updateWindow(4, MID_LOW_HZ, MID_HIGH_HZ, settings.mid, 0);
        filters[8].update(trebleCoefficients(TREBLE_HZ, settings.treble), 0, settings.treble != 0);
    }

    void setTarget(Target next) {
        if (next.same(target)) return;
        Target previous = target;
        target = next;
        // Only the changed band gets new coefficients/ramp. Other filters
        // retain their settings and their own independent audio histories.
        int frames = Math.max(1, rate / 40);
        if (next.bass != previous.bass)
            updateWindow(0, BASS_LOW_HZ, BASS_HIGH_HZ, next.bass, frames);
        if (next.mid != previous.mid)
            updateWindow(4, MID_LOW_HZ, MID_HIGH_HZ, next.mid, frames);
        if (next.treble != previous.treble)
            filters[8].update(trebleCoefficients(TREBLE_HZ, next.treble), frames, next.treble != 0);
    }

    private boolean bypass() {
        for (Filter f : filters) if (f.active) return false;
        return true;
    }

    private void updateWindow(int first, double low, double high, double gain, int frames) {
        // Boost or cut between two opposing fourth-order shelving edges.
        // Both DC and distant highs approach unity gain. Inverse gain gives
        // the reciprocal response, so boosts/cuts remain symmetric.
        for (int i = 0; i < BUTTERWORTH_Q.length; i++) {
            double q = BUTTERWORTH_Q[i];
            filters[first + i].update(shelfSection(low, gain, q), frames, gain != 0);
            filters[first + 2 + i].update(shelfSection(high, -gain, q), frames, gain != 0);
        }
    }

    private double[] shelfSection(double frequency, double gain, double q) {
        if (gain == 0) return new double[]{1, 0, 0, 0, 0};
        // Fourth-order Butterworth shelving magnitude via two biquads:
        // |H|^2 = (1 + G*x^8)/(1 + x^8/G), G=10^(gain/20).
        // Prewarp each cutoff before bilinear transformation.
        double g = Math.pow(10, gain / 20);
        double k = Math.tan(Math.PI * Math.min(frequency, rate * 0.42) / rate);
        double kz = k * Math.pow(g, -0.125);
        double kp = k * Math.pow(g, 0.125);
        double gs = Math.sqrt(g);
        double z2 = kz*kz, p2 = kp*kp;
        double a0 = 1 + kp/q + p2;
        return new double[]{
            gs*(1 + kz/q + z2)/a0,
            gs*2*(z2 - 1)/a0,
            gs*(1 - kz/q + z2)/a0,
            2*(p2 - 1)/a0,
            (1 - kp/q + p2)/a0
        };
    }

    private double[] trebleCoefficients(double frequency, double gain) {
        if (gain == 0) return new double[]{1, 0, 0, 0, 0};
        double w = 2 * Math.PI * Math.min(frequency, rate * 0.42) / rate;
        double cos = Math.cos(w), sin = Math.sin(w);
        double a = Math.pow(10, gain / 40);
        double beta = Math.sqrt(2 * a) * sin;
        double plus = a + 1, minus = a - 1;
        double b0 = a * (plus + minus * cos + beta);
        double b1 = -2 * a * (minus + plus * cos);
        double b2 = a * (plus + minus * cos - beta);
        double a0 = plus - minus * cos + beta;
        double a1 = 2 * (minus - plus * cos);
        double a2 = plus - minus * cos - beta;
        return new double[]{b0/a0, b1/a0, b2/a0, a1/a0, a2/a0};
    }

    void process(ByteBuffer input, ByteBuffer output, Target requested) {
        setTarget(requested);
        input.order(ByteOrder.nativeOrder());
        output.order(ByteOrder.nativeOrder());
        if (bypass() && headroomGain == 1) {
            output.put(input); // bit-exact bypass: no volume change whatsoever
            return;
        }
        int frameBytes = channels * 2;
        while (input.remaining() >= frameBytes) {
            final int frames = Math.min(MAX_BLOCK_FRAMES, input.remaining() / frameBytes);
            // Keep the EQ result in full precision until peak headroom has
            // been calculated. Clipping individual samples here flattens
            // loud bass, vocals and highs and creates audible harmonics.
            for (int i = 0; i < frames; i++) {
                for (Filter f : filters) f.advance();
                boolean equalizing = !bypass();
                double peak = 0;
                int offset = i * channels;
                for (int ch = 0; ch < channels; ch++) {
                    double v = input.getShort() / 32768.0;
                    for (Filter f : filters) if (f.active) v = f.sample(v, ch);
                    filtered[offset + ch] = v;
                    peak = Math.max(peak, Math.abs(v));
                }
                requiredGain[i] = equalizing && peak > PEAK_CEILING
                    ? PEAK_CEILING / peak : 1;
            }
            // Anticipate peaks already present in this PCM block. The
            // backward pass gives gain time to fall before a peak, without
            // withholding audio across blocks or changing any timestamps.
            double next = 1;
            for (int i = frames - 1; i >= 0; i--) {
                next = Math.min(requiredGain[i], next + attackStep);
                requiredGain[i] = next;
            }
            // Stereo-linked gain, with hold and gradual recovery. In contrast
            // to a per-sample soft clip, sustained loud notes retain their
            // waveform shape rather than being flattened every half-cycle.
            for (int i = 0; i < frames; i++) {
                double needed = requiredGain[i];
                if (needed < headroomGain) {
                    headroomGain = needed;
                    holdRemaining = holdFrames;
                } else if (needed < 1 && needed <= headroomGain + 0.001) {
                    holdRemaining = holdFrames;
                } else if (holdRemaining > 0) {
                    holdRemaining--;
                } else {
                    headroomGain += (needed - headroomGain) * releaseStep;
                    if (needed == 1 && headroomGain > 0.99999) headroomGain = 1;
                }
                int offset = i * channels;
                for (int ch = 0; ch < channels; ch++) {
                    output.putShort(toPcm(filtered[offset + ch] * headroomGain));
                }
            }
            if (bypass() && headroomGain == 1) {
                output.put(input);
                return;
            }
        }
        // Media3 normally supplies complete sample frames; never drop bytes.
        output.put(input);
    }

    private static short toPcm(double v) {
        // A final numerical guard only; active EQ peaks were made safe by
        // smooth gain adjustment before this integer conversion.
        return (short) Math.max(-32768, Math.min(32767, Math.round(v * 32768)));
    }

    private static final class Filter {
        final double[] c = {1, 0, 0, 0, 0};
        final double[] end = new double[5];
        final double[] step = new double[5];
        double[] z1, z2;
        boolean active, targetActive;
        int remaining;

        void reset(int channels) {
            z1 = new double[channels];
            z2 = new double[channels];
            active = false;
            remaining = 0;
            c[0] = 1;
            Arrays.fill(c, 1, 5, 0);
        }

        void update(double[] next, int frames, boolean enabled) {
            targetActive = enabled;
            System.arraycopy(next, 0, end, 0, 5);
            if (frames == 0) {
                finish();
            } else {
                // Keep the filter active until the return-to-neutral ramp ends.
                active = active || enabled;
                remaining = frames;
                for (int i = 0; i < 5; i++) step[i] = (end[i] - c[i]) / frames;
            }
        }

        void advance() {
            if (remaining == 0) return;
            for (int i = 0; i < 5; i++) c[i] += step[i];
            if (--remaining == 0) finish();
        }

        void finish() {
            remaining = 0;
            System.arraycopy(end, 0, c, 0, 5);
            active = targetActive;
            if (!active) {
                Arrays.fill(z1, 0);
                Arrays.fill(z2, 0);
            }
        }

        double sample(double x, int ch) {
            // Transposed direct form II: two delay values per channel.
            double y = c[0] * x + z1[ch];
            z1[ch] = c[1] * x - c[3] * y + z2[ch];
            z2[ch] = c[2] * x - c[4] * y;
            // Avoid tiny denormal histories during silent audio.
            if (Math.abs(z1[ch]) < 1e-20) z1[ch] = 0;
            if (Math.abs(z2[ch]) < 1e-20) z2[ch] = 0;
            return y;
        }
    }
}
