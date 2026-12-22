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
    // Ramp controls in dB (rather than jumping between unrelated pole sets).
    // Small coefficient steps follow the smooth gain curve, without changing
    // the established steady-state frequency response.
    private static final int CONTROL_STRIDE = 16;
    private static final int RAMP_MS = 100;
    private final GainRamp[] ramps = {new GainRamp(), new GainRamp(), new GainRamp()};
    private final double[] coefficients = new double[5];
    private int rate, channels;
    private Target target = FLAT;

    // Leave 1 dB of peak margin for the downstream playback-speed/pitch
    // processor and Android's audio output. Quiet EQ boosts are unchanged.
    static final double PEAK_CEILING = Math.pow(10, -1.0 / 20);
    private static final int MAX_BLOCK_FRAMES = 2048;
    private double[] filtered, requiredGain;
    private double headroomGain = 1, attackStep, releaseStep, flatReleaseStep;
    private int holdFrames, holdRemaining;
    // Dynamic EQ headroom: reduce only positive EQ gain on hot material,
    // rather than permanently turning down the entire song (including voice).
    // Requested cuts and quiet-signal boosts remain unchanged.
    private double boostCapDb = 9, measuredPeak;
    private int measuredFrames, quietFrames;


    void configure(int sampleRate, int channelCount, Target settings) {
        rate = sampleRate;
        channels = channelCount;
        // Reuse scratch storage; never queue extra samples or add start latency.
        filtered = new double[MAX_BLOCK_FRAMES * channelCount];
        requiredGain = new double[MAX_BLOCK_FRAMES];
        headroomGain = 1;
        holdRemaining = 0;
        boostCapDb = 9;
        measuredPeak = 0;
        measuredFrames = quietFrames = 0;
        attackStep = 1.0 / Math.max(1, sampleRate * 12 / 1000);
        holdFrames = Math.max(1, sampleRate * 60 / 1000);
        // Avoid repeating gain changes on every low-frequency cycle.
        releaseStep = -Math.expm1(-1.0 / Math.max(1.0, sampleRate * 0.25));
        flatReleaseStep = -Math.expm1(-1.0 / Math.max(1.0, sampleRate * 0.12));
        for (Filter filter : filters) filter.reset(channelCount);
        target = settings;
        double[] gains = {settings.bass, settings.mid, settings.treble};
        for (int i = 0; i < ramps.length; i++) {
            ramps[i].reset(gains[i]);
            updateBand(i, gains[i], 0, gains[i] != 0);
        }
    }

    void setTarget(Target next) {
        if (next.same(target)) return;
        target = next;
        measuredPeak = 0;
        measuredFrames = quietFrames = 0;
        if (maxRequestedBoost() == 0) boostCapDb = 9;
        updateEffectiveTargets();
    }

    private double maxRequestedBoost() {
        return Math.max(0, Math.max(target.bass, Math.max(target.mid, target.treble)));
    }

    private void updateEffectiveTargets() {
        int frames = Math.max(1, rate * RAMP_MS / 1000);
        ramps[0].set(Math.min(target.bass, boostCapDb), frames);
        ramps[1].set(Math.min(target.mid, boostCapDb), frames);
        ramps[2].set(Math.min(target.treble, boostCapDb), frames);
    }

    private boolean controlsSettled() {
        for (GainRamp ramp : ramps) if (ramp.remaining != 0) return false;
        return true;
    }

    // Measure a stable, stereo-linked full-band peak across several bass
    // cycles. Wait for gain moves to settle before estimating the correction;
    // that prevents repeatedly subtracting the same overload during a ramp.
    private void measureBoostHeadroom(double peak) {
        if (maxRequestedBoost() == 0 || !controlsSettled()) return;
        measuredPeak = Math.max(measuredPeak, peak);
        measuredFrames++;
    }

    private void adaptBoostHeadroom() {
        if (measuredFrames < rate / 16) return;
        double maxGain = maxRequestedBoost();
        double effective = Math.min(maxGain, boostCapDb);
        double next = boostCapDb;
        if (measuredPeak > PEAK_CEILING * 1.015 && effective > 0) {
            double excessDb = 20 * Math.log10(measuredPeak / PEAK_CEILING);
            next = Math.max(0, effective - excessDb - 0.25);
            quietFrames = 0;
        } else if (measuredPeak < PEAK_CEILING * 0.94 && boostCapDb < maxGain) {
            quietFrames += measuredFrames;
            if (quietFrames >= rate / 4) {
                double marginDb = 20 * Math.log10(PEAK_CEILING * 0.94 /
                    Math.max(1e-9, measuredPeak));
                // Restore boost progressively when the recording has room.
                next = Math.min(9, boostCapDb + Math.min(1, marginDb * 0.5));
                quietFrames = 0;
            }
        } else {
            quietFrames = 0;
        }
        measuredFrames = 0;
        measuredPeak = 0;
        if (next != boostCapDb) {
            boostCapDb = next;
            updateEffectiveTargets();
        }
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
        if (band == 0) updateWindow(0, BASS_LOW_HZ, BASS_HIGH_HZ, gain, frames, enabled);
        else if (band == 1) updateWindow(4, MID_LOW_HZ, MID_HIGH_HZ, gain, frames, enabled);
        else {
            trebleCoefficients(TREBLE_HZ, gain);
            filters[8].update(coefficients, frames, enabled);
        }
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

    private void updateWindow(int first, double low, double high, double gain, int frames, boolean enabled) {
        // Boost or cut between two opposing fourth-order shelving edges.
        // Both DC and distant highs approach unity gain. Inverse gain gives
        // the reciprocal response, so boosts/cuts remain symmetric.
        for (int i = 0; i < BUTTERWORTH_Q.length; i++) {
            double q = BUTTERWORTH_Q[i];
            shelfSection(low, gain, q);
            filters[first + i].update(coefficients, frames, enabled);
            shelfSection(high, -gain, q);
            filters[first + 2 + i].update(coefficients, frames, enabled);
        }
    }

    private void shelfSection(double frequency, double gain, double q) {
        // At zero dB, numerator and denominator cancel at the real shelf
        // poles; do NOT move the poles to zero as the old identity did.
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
        coefficients[0] = gs*(1 + kz/q + z2)/a0;
        coefficients[1] = gs*2*(z2 - 1)/a0;
        coefficients[2] = gs*(1 - kz/q + z2)/a0;
        coefficients[3] = 2*(p2 - 1)/a0;
        coefficients[4] = (1 - kp/q + p2)/a0;
    }

    private void trebleCoefficients(double frequency, double gain) {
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
        coefficients[0] = b0/a0;
        coefficients[1] = b1/a0;
        coefficients[2] = b2/a0;
        coefficients[3] = a1/a0;
        coefficients[4] = a2/a0;
    }

    void process(ByteBuffer input, ByteBuffer output, Target requested) {
        setTarget(requested);
        input.order(ByteOrder.nativeOrder());
        output.order(ByteOrder.nativeOrder());
        if (target.flat() && bypass() && headroomGain == 1) {
            rememberFlatTail(input);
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
                advanceControls();
                for (Filter f : filters) f.advance();
                boolean equalizing = !target.flat() || !bypass();
                double peak = 0;
                int offset = i * channels;
                for (int ch = 0; ch < channels; ch++) {
                    double v = input.getShort() / 32768.0;
                    for (Filter f : filters) v = f.sample(v, ch);
                    filtered[offset + ch] = v;
                    peak = Math.max(peak, Math.abs(v));
                }
                measureBoostHeadroom(peak);
                requiredGain[i] = equalizing && peak > PEAK_CEILING
                    ? PEAK_CEILING / peak : 1;
            }
            adaptBoostHeadroom();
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
                    headroomGain += (needed - headroomGain) * (target.flat() && bypass() ? flatReleaseStep : releaseStep);
                    if (needed == 1 && headroomGain > 0.99999) headroomGain = 1;
                }
                int offset = i * channels;
                for (int ch = 0; ch < channels; ch++) {
                    output.putShort(toPcm(filtered[offset + ch] * headroomGain));
                }
            }
            if (target.flat() && bypass() && headroomGain == 1) {
                rememberFlatTail(input);
                output.put(input);
                return;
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
        // A final numerical guard only; active EQ peaks were made safe by
        // smooth gain adjustment before this integer conversion.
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
