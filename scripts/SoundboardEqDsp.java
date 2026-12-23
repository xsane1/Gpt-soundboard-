package com.ryanheise.just_audio;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;

// In-place PCM equalization with independent bands and channel histories.
// No FFT, added audio delay, resampling, or change to the number of frames.
final class SoundboardEqDsp {
    // Ordered protocol shared with the Dart controls and saved pad settings.
    static final int BAND_COUNT = 7;
    private static final double[] CENTER_HZ = {63, 125, 250, 500, 1500, 4000, 10000};
    static double centerHz(int band) { return CENTER_HZ[band]; }

    static final class Target {
        private final double[] gains;
        Target(double... values) {
            if (values.length != BAND_COUNT) throw new IllegalArgumentException("Expected seven EQ gains");
            gains = new double[BAND_COUNT];
            for (int i = 0; i < BAND_COUNT; i++) gains[i] = bounded(values[i]);
        }
        double gain(int band) { return gains[band]; }
        private static double bounded(double v) {
            return Double.isFinite(v) ? Math.max(-9, Math.min(9, v)) : 0;
        }
        boolean same(Target t) { return Arrays.equals(gains, t.gains); }
        boolean flat() {
            for (double gain : gains) if (gain != 0) return false;
            return true;
        }
    }
    static final Target FLAT = new Target(new double[BAND_COUNT]);

    // One reciprocal peaking biquad per band. Moderately focused bandwidth
    // keeps bass energy out of vocal and presence bands; neighbouring bands
    // overlap smoothly rather than behaving like artificial brick-wall bins.
    private static final double BAND_Q = 1.8;
    private final Filter[] filters = new Filter[BAND_COUNT];
    private final GainRamp[] ramps = new GainRamp[BAND_COUNT];
    private final double[] bandCosine = new double[BAND_COUNT];
    private final double[] bandAlpha = new double[BAND_COUNT];
    private final boolean[] bandSupported = new boolean[BAND_COUNT];

    SoundboardEqDsp() {
        for (int i = 0; i < BAND_COUNT; i++) {
            filters[i] = new Filter();
            ramps[i] = new GainRamp();
        }
    }

    // Ramp controls in dB (rather than jumping between unrelated pole sets).
    // Small coefficient steps follow the smooth gain curve, without changing
    // the established steady-state frequency response.
    private static final int CONTROL_STRIDE = 4;
    private static final int RAMP_MS = 10;
    private final double[] coefficients = new double[5];
    private int rate, channels;
    private Target target = FLAT;
    private boolean requestedActive;


    void configure(int sampleRate, int channelCount, Target settings) {
        rate = sampleRate;
        channels = channelCount;
        for (Filter filter : filters) filter.reset(channelCount);
        target = settings;
        for (int i = 0; i < BAND_COUNT; i++) {
            // A source below the band's Nyquist frequency does not contain
            // that band. Leave it neutral rather than moving it to a lower
            // frequency (which would change unrelated audio).
            bandSupported[i] = CENTER_HZ[i] < rate * 0.49;
            double w = 2 * Math.PI * CENTER_HZ[i] / rate;
            bandCosine[i] = Math.cos(w);
            bandAlpha[i] = Math.sin(w) / (2 * BAND_Q);
            double gain = requestedGain(i);
            ramps[i].reset(gain);
            updateBand(i, gain, 0, gain != 0);
        }
        refreshRequested();
    }

    void setTarget(Target next) {
        if (next.same(target)) return;
        target = next;
        refreshRequested();
        int frames = Math.max(1, rate * RAMP_MS / 1000);
        for (int i = 0; i < BAND_COUNT; i++) ramps[i].set(requestedGain(i), frames);
    }

    private double requestedGain(int band) {
        return bandSupported[band] ? target.gain(band) : 0;
    }

    private void refreshRequested() {
        requestedActive = false;
        for (int i = 0; i < BAND_COUNT; i++) requestedActive |= requestedGain(i) != 0;
    }

    private void advanceControls() {
        for (int i = 0; i < ramps.length; i++) {
            GainRamp ramp = ramps[i];
            if (ramp.remaining == 0) continue;
            if (ramp.refresh == 0) {
                int chunk = Math.min(CONTROL_STRIDE, ramp.remaining);
                double next = ramp.valueAt(ramp.total - ramp.remaining + chunk);
                updateBand(i, next, chunk, ramp.remaining > chunk || ramp.goal != 0);
                ramp.refresh = chunk;
            }
            ramp.remaining--;
            ramp.refresh--;
            ramp.current = ramp.valueAt(ramp.total - ramp.remaining);
        }
    }

    private void updateBand(int band, double gain, int frames, boolean enabled) {
        // RBJ peaking EQ, gain in dB. Matched poles and zeros at 0 dB
        // retain a stable transition away from bypass. No coefficient
        // allocation or frequency remapping on the audio thread.
        if (!bandSupported[band]) {
            coefficients[0] = 1;
            Arrays.fill(coefficients, 1, 5, 0);
        } else {
            double a = Math.pow(10, gain / 40);
            double alpha = bandAlpha[band];
            double a0 = 1 + alpha/a;
            coefficients[0] = (1 + alpha*a)/a0;
            coefficients[1] = -2*bandCosine[band]/a0;
            coefficients[2] = (1 - alpha*a)/a0;
            coefficients[3] = coefficients[1];
            coefficients[4] = (1 - alpha/a)/a0;
        }
        filters[band].update(coefficients, frames, enabled && bandSupported[band]);
    }

    private static final class GainRamp {
        double current, start, goal;
        int total, remaining, refresh;

        void reset(double value) {
            current = start = goal = value;
            total = remaining = refresh = 0;
        }

        void set(double value, int frames) {
            if (goal == value) return;
            start = current;
            goal = value;
            total = remaining = frames;
            refresh = 0;
        }

        double valueAt(int frame) {
            if (frame >= total) return goal;
            double t = (double) frame / total;
            return start + (goal - start) * t * t * (3 - 2*t);
        }
    }

    private boolean bypass() {
        for (GainRamp ramp : ramps) if (ramp.remaining != 0) return false;
        for (Filter f : filters) if (f.active) return false;
        return true;
    }

    void process(ByteBuffer input, ByteBuffer output, Target requested) {
        setTarget(requested);
        input.order(ByteOrder.nativeOrder());
        output.order(ByteOrder.nativeOrder());
        if (!requestedActive && bypass()) {
            rememberFlatTail(input);
            output.put(input); // bit-exact bypass: no volume change whatsoever
            return;
        }
        int frameBytes = channels * 2;
        // Independent channel processing. No peak envelope or automatic gain.
        while (input.remaining() >= frameBytes) {
            advanceControls();
            for (Filter f : filters) f.advance();
            for (int ch = 0; ch < channels; ch++) {
                double v = input.getShort() / 32768.0;
                for (Filter f : filters) v = f.sample(v, ch);
                output.putShort(toPcm(v));
            }
        }
        // Media3 normally supplies complete sample frames; never drop bytes.
        output.put(input);
    }

    private void rememberFlatTail(ByteBuffer input) {
        // Keep the last two real samples for a click-free move away from
        // flat EQ, while still copying the entire neutral buffer unchanged.
        int frameBytes = channels * 2;
        int frames = input.remaining() / frameBytes;
        if (frames == 0) return;
        int last = input.position() + (frames - 1) * frameBytes;
        for (int ch = 0; ch < channels; ch++) {
            double x = input.getShort(last + ch * 2) / 32768.0;
            for (Filter filter : filters) {
                double prev = frames > 1
                    ? input.getShort(last - frameBytes + ch * 2) / 32768.0
                    : filter.x1[ch];
                filter.x2[ch] = filter.y2[ch] = prev;
                filter.x1[ch] = filter.y1[ch] = x;
            }
        }
    }

    private static short toPcm(double v) {
        // Saturate only the out-of-range sample at the PCM16 boundary.
        // Overdriven signals can clip; never wrap their sign or duck other samples.
        return (short) Math.max(-32768, Math.min(32767, Math.round(v * 32768)));
    }

    private static final class Filter {
        final double[] c = {1, 0, 0, 0, 0};
        final double[] end = new double[5];
        final double[] step = new double[5];
        double[] x1, x2, y1, y2;
        boolean active, targetActive;
        int remaining;

        void reset(int channels) {
            x1 = new double[channels];
            x2 = new double[channels];
            y1 = new double[channels];
            y2 = new double[channels];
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
                System.arraycopy(x1, 0, y1, 0, x1.length);
                System.arraycopy(x2, 0, y2, 0, x2.length);
            }
        }

        double sample(double x, int ch) {
            // Direct form I stores actual input/output samples, not
            // coefficient-dependent delay values. Stable during gain changes.
            double y = active
                ? c[0]*x + c[1]*x1[ch] + c[2]*x2[ch] - c[3]*y1[ch] - c[4]*y2[ch]
                : x;
            if (Math.abs(y) < 1e-20) y = 0;
            x2[ch] = x1[ch];
            x1[ch] = x;
            y2[ch] = active ? y1[ch] : x2[ch];
            y1[ch] = y;
            return y;
        }
    }
}
