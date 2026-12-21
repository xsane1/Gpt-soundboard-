package com.ryanheise.just_audio;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;

// In-place-time PCM equalization: three biquads, independent channel history,
// no FFT, lookahead, resampling, or change to the number of audio frames.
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

    // Musical console-style bands: independently controlled shelves and a bell.
    static final double BASS_HZ = 150, MID_HZ = 1000, TREBLE_HZ = 4500;
    static final double MID_Q = 1.1;
    private final Filter[] filters = {new Filter(), new Filter(), new Filter()};
    private int rate, channels;
    private Target target = FLAT;

    void configure(int sampleRate, int channelCount, Target settings) {
        rate = sampleRate;
        channels = channelCount;
        for (Filter filter : filters) filter.reset(channelCount);
        target = settings;
        filters[0].update(coefficients(0, BASS_HZ, settings.bass), 0, settings.bass != 0);
        filters[1].update(coefficients(1, MID_HZ, settings.mid), 0, settings.mid != 0);
        filters[2].update(coefficients(2, TREBLE_HZ, settings.treble), 0, settings.treble != 0);
    }

    void setTarget(Target next) {
        if (next.same(target)) return;
        Target previous = target;
        target = next;
        // Only the changed band gets new coefficients/ramp. Other filters
        // retain their settings and their own independent audio histories.
        int frames = Math.max(1, rate / 40);
        if (next.bass != previous.bass)
            filters[0].update(coefficients(0, BASS_HZ, next.bass), frames, next.bass != 0);
        if (next.mid != previous.mid)
            filters[1].update(coefficients(1, MID_HZ, next.mid), frames, next.mid != 0);
        if (next.treble != previous.treble)
            filters[2].update(coefficients(2, TREBLE_HZ, next.treble), frames, next.treble != 0);
    }

    private boolean bypass() {
        return !filters[0].active && !filters[1].active && !filters[2].active;
    }

    private double[] coefficients(int kind, double frequency, double gain) {
        if (gain == 0) return new double[]{1, 0, 0, 0, 0};
        double w = 2 * Math.PI * Math.min(frequency, rate * 0.42) / rate;
        double cos = Math.cos(w), sin = Math.sin(w);
        double a = Math.pow(10, gain / 40);
        double b0, b1, b2, a0, a1, a2;
        if (kind == 1) {
            // Focused musical bell, limiting mid changes in deep bass/highs.
            double alpha = sin / (2 * MID_Q);
            b0 = 1 + alpha * a;
            b1 = -2 * cos;
            b2 = 1 - alpha * a;
            a0 = 1 + alpha / a;
            a1 = -2 * cos;
            a2 = 1 - alpha / a;
        } else {
            // Smooth first-order-slope shelving curves (RBJ biquads).
            double beta = Math.sqrt(2 * a) * sin;
            double plus = a + 1, minus = a - 1;
            if (kind == 0) {
                b0 = a * (plus - minus * cos + beta);
                b1 = 2 * a * (minus - plus * cos);
                b2 = a * (plus - minus * cos - beta);
                a0 = plus + minus * cos + beta;
                a1 = -2 * (minus + plus * cos);
                a2 = plus + minus * cos - beta;
            } else {
                b0 = a * (plus + minus * cos + beta);
                b1 = -2 * a * (minus + plus * cos);
                b2 = a * (plus + minus * cos - beta);
                a0 = plus - minus * cos + beta;
                a1 = 2 * (minus - plus * cos);
                a2 = plus - minus * cos - beta;
            }
        }
        return new double[]{b0/a0, b1/a0, b2/a0, a1/a0, a2/a0};
    }

    void process(ByteBuffer input, ByteBuffer output, Target requested) {
        setTarget(requested);
        input.order(ByteOrder.nativeOrder());
        output.order(ByteOrder.nativeOrder());
        if (bypass()) {
            output.put(input); // bit-exact bypass: no volume change whatsoever
            return;
        }
        int frameBytes = channels * 2;
        while (input.remaining() >= frameBytes) {
            for (Filter f : filters) f.advance();
            if (bypass()) {
                output.put(input);
                return;
            }
            for (int channel = 0; channel < channels; channel++) {
                double v = input.getShort() / 32768.0;
                for (Filter f : filters) if (f.active) v = f.sample(v, channel);
                output.putShort(toPcm(v));
            }
        }
        // Media3 normally supplies complete sample frames; never drop bytes.
        output.put(input);
    }

    private static short toPcm(double v) {
        // Peak-only soft knee above 98% full scale. No envelope, gain pumping,
        // global attenuation or limiter attack/release.
        double magnitude = Math.abs(v);
        if (magnitude > 0.98) {
            double excess = magnitude - 0.98;
            magnitude = 0.98 + 0.02 * excess / (0.02 + excess);
            v = Math.copySign(magnitude, v);
        }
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
