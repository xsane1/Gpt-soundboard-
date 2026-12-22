package com.ryanheise.just_audio;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;

public final class SoundboardEqDspTest {
    private static final int RATE = 48000;
    private static ByteBuffer bytes(int length) {
        return ByteBuffer.allocate(length).order(ByteOrder.nativeOrder());
    }
    private static void check(boolean condition, String reason) {
        if (!condition) throw new AssertionError(reason);
    }
    private static double response(double hz, SoundboardEqDsp.Target settings) {
        SoundboardEqDsp dsp = new SoundboardEqDsp();
        dsp.configure(RATE, 2, settings);
        ByteBuffer in = bytes(RATE * 4), out = bytes(RATE * 4);
        for (int i = 0; i < RATE; i++) {
            in.putShort((short) Math.round(4000 * Math.sin(2 * Math.PI * hz * i / RATE)));
            in.putShort((short) 0);
        }
        in.flip();
        dsp.process(in, out, settings);
        check(out.position() == RATE * 4 && !in.hasRemaining(), "audio frame count changed");
        out.flip();
        double power = 0;
        for (int i = 0; i < RATE; i++) {
            short left = out.getShort(), right = out.getShort();
            check(right == 0, "EQ mixed left and right audio");
            if (i >= RATE / 2) power += (double) left * left;
        }
        double rms = Math.sqrt(power / (RATE / 2));
        return 20 * Math.log10(rms / (4000 / Math.sqrt(2)));
    }
    // Measure all three ranges simultaneously on the same mixed signal.
    // This detects gain pumping or changes to unrelated ranges, rather than
    // relying on a single isolated sine tone.
    private static double[] mixedResponse(int rate, SoundboardEqDsp.Target settings) {
        double[] frequencies = {90, 700, 10000};
        SoundboardEqDsp dsp = new SoundboardEqDsp();
        dsp.configure(rate, 2, settings);
        ByteBuffer in = bytes(rate * 4), out = bytes(rate * 4);
        for (int i = 0; i < rate; i++) {
            double sample = 0;
            for (double hz : frequencies) sample += 2500 * Math.sin(2 * Math.PI * hz * i / rate);
            in.putShort((short)Math.round(sample));
            in.putShort((short)0);
        }
        in.flip();
        dsp.process(in, out, settings);
        check(!in.hasRemaining() && out.position() == rate * 4, "mixed signal frame count");
        out.flip();
        double[] real = new double[3], imaginary = new double[3];
        for (int i = 0; i < rate; i++) {
            short sample = out.getShort();
            check(out.getShort() == 0, "mixed signal channel crosstalk");
            if (i < rate / 2) continue;
            for (int b = 0; b < 3; b++) {
                double phase = 2 * Math.PI * frequencies[b] * i / rate;
                real[b] += sample * Math.cos(phase);
                imaginary[b] += sample * Math.sin(phase);
            }
        }
        double[] gains = new double[3];
        for (int b = 0; b < 3; b++)
            gains[b] = 20 * Math.log10(Math.hypot(real[b], imaginary[b]) / (rate / 4.0 * 2500));
        return gains;
    }

    private static void checkBandSeparation() {
        for (int rate : new int[]{44100, 48000, 96000}) {
            for (int band = 0; band < 3; band++) {
                for (double gain : new double[]{-9, -6, 6, 9}) {
                    SoundboardEqDsp.Target target = new SoundboardEqDsp.Target(
                        band == 0 ? gain : 0, band == 1 ? gain : 0, band == 2 ? gain : 0);
                    double[] result = mixedResponse(rate, target);
                    for (int other = 0; other < 3; other++) {
                        double expected = band == other ? gain : 0;
                        double tolerance = band == other ? 0.5 : 0.2;
                        check(Math.abs(result[other] - expected) < tolerance,
                            "band separation: " + rate + " Hz, band " + band +
                            ", gain " + gain + " dB, measured " + Arrays.toString(result));
                    }
                    if (rate == 48000)
                        System.out.printf(java.util.Locale.ROOT,
                            "Band %d at %+.0f dB => low %.3f, mid %.3f, high %.3f dB%n",
                            band + 1, gain, result[0], result[1], result[2]);
                }
            }
        }
    }

    // Vocal-like harmonic mixture at normal headroom, including the
    // fundamental, lower body, mids, and presence. Confirm that a mid
    // boost does not reduce the other components.
    private static double[] vocalResponse(int rate, SoundboardEqDsp.Target settings) {
        double[] hz = {120, 360, 600, 1200, 4800};
        double[] amplitudes = {2400, 1700, 1300, 900, 600};
        SoundboardEqDsp dsp = new SoundboardEqDsp();
        dsp.configure(rate, 1, settings);
        ByteBuffer in = bytes(rate * 2), out = bytes(rate * 2);
        for (int i = 0; i < rate; i++) {
            double v = 0;
            for (int j = 0; j < hz.length; j++)
                v += amplitudes[j] * Math.sin(2*Math.PI*hz[j]*i/rate);
            in.putShort((short)Math.round(v));
        }
        in.flip();
        dsp.process(in, out, settings);
        out.flip();
        double[] re = new double[hz.length], im = new double[hz.length];
        for (int i = 0; i < rate; i++) {
            double v = out.getShort();
            if (i < rate/2) continue;
            for (int j = 0; j < hz.length; j++) {
                double phase = 2*Math.PI*hz[j]*i/rate;
                re[j] += v*Math.cos(phase);
                im[j] += v*Math.sin(phase);
            }
        }
        double[] result = new double[hz.length];
        for (int j = 0; j < hz.length; j++)
            result[j] = 20*Math.log10(Math.hypot(re[j], im[j])/(rate/4.0*amplitudes[j]));
        return result;
    }

    private static void checkVocalMixture() {
        for (int rate : new int[]{22050, 44100, 48000, 96000}) {
            double[] mid = vocalResponse(rate, new SoundboardEqDsp.Target(0, 9, 0));
            check(Math.abs(mid[0]) < .15 && Math.abs(mid[4]) < .15,
                "mid boost changed vocal fundamental or upper presence");
            check(mid[1] > 8 && mid[2] > 8.8 && mid[3] > 8.7,
                "mid boost failed to preserve and increase vocal body");
            double[] bass = vocalResponse(rate, new SoundboardEqDsp.Target(9, 0, 0));
            check(bass[0] > 8.6, "bass did not boost the low fundamental");
            for (int j = 1; j < bass.length; j++)
                check(Math.abs(bass[j]) < .15, "bass boost changed vocal body or presence");
            if (rate == 48000)
                System.out.println("Vocal mixture mid boost (120/360/600/1200/4800 Hz): " + Arrays.toString(mid));
        }
    }

    private static void checkWindowResponse() {
        for (double gain : new double[]{-9, -6, 6, 9}) {
            SoundboardEqDsp.Target bass = new SoundboardEqDsp.Target(gain, 0, 0);
            SoundboardEqDsp.Target mid = new SoundboardEqDsp.Target(0, gain, 0);
            // Edges are half-gain by design; the passband is nearly flat.
            for (double hz : new double[]{40, 200})
                check(Math.abs(response(hz, bass) - gain/2) < .35, "bass edge at " + hz);
            for (double hz : new double[]{250, 2000})
                check(Math.abs(response(hz, mid) - gain/2) < .35, "mid edge at " + hz);
            for (double hz : new double[]{60, 90, 120})
                check(Math.abs(response(hz, bass) - gain) < .75, "bass passband at " + hz);
            for (double hz : new double[]{400, 500, 700, 1000})
                check(Math.abs(response(hz, mid) - gain) < .40, "vocal body/mid passband at " + hz);
            for (double hz : new double[]{20, 350, 500, 1000, 5000})
                check(Math.abs(response(hz, bass)) < .25, "bass leaked at " + hz);
            for (double hz : new double[]{40, 100, 150, 4000, 10000})
                check(Math.abs(response(hz, mid)) < .25, "mid leaked at " + hz);
        }
        System.out.println("Band windows: bass 40–200 Hz, mid 250–2000 Hz; independent boost and cut confirmed.");
    }

    // Real mastered tracks may already peak almost at full scale. A +9 dB
    // boost must preserve a loud sine's shape instead of turning it into a
    // flattened waveform. Feed irregular buffers to exercise block boundaries.
    private static void checkLoudTone(int rate, double hz, SoundboardEqDsp.Target settings) {
        SoundboardEqDsp dsp = new SoundboardEqDsp();
        dsp.configure(rate, 2, settings);
        int frames = rate * 2;
        int pos = 0, block = 0;
        int[] lengths = {257, 1024, 513, 1536, 211};
        double real = 0, imag = 0, power = 0, peak = 0;
        int count = 0;
        while (pos < frames) {
            int n = Math.min(lengths[block++ % lengths.length], frames - pos);
            ByteBuffer in = bytes(n * 4), out = bytes(n * 4);
            for (int j = 0; j < n; j++) {
                double v = 31500 * Math.sin(2 * Math.PI * hz * (pos + j) / rate);
                in.putShort((short)Math.round(v));
                in.putShort((short)Math.round(v * 0.5));
            }
            in.flip();
            dsp.process(in, out, settings);
            check(out.position() == n * 4 && !in.hasRemaining(), "loud EQ changed frame count");
            out.flip();
            for (int j = 0; j < n; j++) {
                double l = out.getShort(), r = out.getShort();
                check(Math.abs(l - 2*r) <= 6, "headroom must preserve stereo balance");
                peak = Math.max(peak, Math.max(Math.abs(l), Math.abs(r)));
                if (pos + j < rate) continue; // measure steady-state distortion
                double phase = 2 * Math.PI * hz * (pos + j) / rate;
                real += l * Math.cos(phase);
                imag += l * Math.sin(phase);
                power += l*l;
                count++;
            }
            pos += n;
        }
        double tonePower = 2 * (real*real + imag*imag) / count;
        double distortion = Math.sqrt(Math.max(0, power-tonePower) / tonePower);
        check(peak <= SoundboardEqDsp.PEAK_CEILING * 32768 + 1, "boost exceeded peak headroom");
        check(peak > 26000, "headroom made loud music unnecessarily quiet");
        check(distortion < 0.015, "boosted tone distorted at " + hz + " Hz: " + distortion);
        System.out.printf(java.util.Locale.ROOT, "%d Hz, %.0f Hz tone: residual %.3f%%, peak %.0f%n",
            rate, hz, distortion * 100, peak);
    }

    private static void checkOverloadRecovery() {
        SoundboardEqDsp dsp = new SoundboardEqDsp();
        SoundboardEqDsp.Target all = new SoundboardEqDsp.Target(9, 9, 9);
        dsp.configure(RATE, 2, all);
        int block = 257, pos = 0;
        // Alternating loud and quiet stereo mixes, including live reset.
        // No wrapped samples or lost frames even at block transitions.
        for (int k = 0; k < 640; k++) {
            boolean loud = k < 100 || (k >= 180 && k < 280);
            SoundboardEqDsp.Target setting = k < 300 ? all : SoundboardEqDsp.FLAT;
            ByteBuffer in = bytes(block * 4), out = bytes(block * 4);
            for (int j = 0; j < block; j++) {
                double t = (pos + j) / (double) RATE;
                double v = (loud ? 10500 : 700) * (Math.sin(2*Math.PI*50*t)
                    + Math.sin(2*Math.PI*1000*t) + Math.sin(2*Math.PI*10000*t));
                in.putShort((short)Math.round(v));
                in.putShort((short)Math.round(v * 0.5));
            }
            byte[] original = in.array().clone();
            in.flip();
            dsp.process(in, out, setting);
            check(out.position() == block * 4 && !in.hasRemaining(), "mixed EQ lost frames");
            out.flip();
            while (out.hasRemaining()) {
                double l = out.getShort(), r = out.getShort();
                check(Math.abs(l) <= SoundboardEqDsp.PEAK_CEILING * 32768 + 1, "mixed EQ clipped");
                check(Math.abs(l - 2*r) <= 7, "mixed EQ altered stereo balance");
            }
            if (k >= 600) check(Arrays.equals(original, out.array()), "neutral path did not recover");
            pos += block;
        }
    }

    public static void main(String[] args) {
        checkBandSeparation();
        checkWindowResponse();
        checkVocalMixture();
        for (int rate : new int[]{44100, 48000, 96000}) {
            checkLoudTone(rate, 50, new SoundboardEqDsp.Target(9, 0, 0));
            checkLoudTone(rate, 1000, new SoundboardEqDsp.Target(0, 9, 0));
            checkLoudTone(rate, 10000, new SoundboardEqDsp.Target(0, 0, 9));
        }
        checkOverloadRecovery();
        SoundboardEqDsp.Target bounds = new SoundboardEqDsp.Target(99, -99, Double.NaN);
        check(bounds.bass == 9 && bounds.mid == -9 && bounds.treble == 0,
            "EQ gain bounds must accept ±9 dB and reject invalid input");
        SoundboardEqDsp dsp = new SoundboardEqDsp();
        dsp.configure(RATE, 2, SoundboardEqDsp.FLAT);
        ByteBuffer in = bytes(4096), out = bytes(4096);
        for (int i = 0; i < 2048; i++) in.putShort((short) (i * 103 - 32768));
        byte[] original = in.array().clone();
        in.flip();
        dsp.process(in, out, SoundboardEqDsp.FLAT);
        check(Arrays.equals(original, out.array()), "flat EQ changed original samples");

        SoundboardEqDsp.Target bass = new SoundboardEqDsp.Target(6, 0, 0);
        SoundboardEqDsp.Target mid = new SoundboardEqDsp.Target(0, 6, 0);
        SoundboardEqDsp.Target treble = new SoundboardEqDsp.Target(0, 0, 6);
        check(response(90, bass) > 5.8, "bass boost did not increase bass");
        check(Math.abs(response(6000, bass)) < 0.2, "bass changed unrelated treble");
        check(response(1000, mid) > 5.8, "mid boost did not increase mids");
        check(response(10000, treble) > 5.7, "treble boost did not increase highs");
        check(response(1000, new SoundboardEqDsp.Target(0, -6, 0)) < -5.8, "mid cut failed");

        SoundboardEqDsp.Target maxBass = new SoundboardEqDsp.Target(9, 0, 0);
        // Rapid full-range EQ changes on a continuous stereo signal. Output
        // must contain exactly the same frames, with no drop, gap, or crosstalk.
        dsp.configure(RATE, 2, SoundboardEqDsp.FLAT);
        int block = 192, sample = 0;
        double previous = 0;
        double maxStep = 0;
        for (int k = 0; k < 500; k++) {
            in = bytes(block * 4);
            out = bytes(block * 4);
            for (int i = 0; i < block; i++, sample++) {
                in.putShort((short) (3000 * Math.sin(2 * Math.PI * 150 * sample / RATE)));
                in.putShort((short) 0);
            }
            in.flip();
            SoundboardEqDsp.Target target = k % 3 == 0 ? maxBass :
                (k % 3 == 1 ? new SoundboardEqDsp.Target(-9, 0, 0) : SoundboardEqDsp.FLAT);
            dsp.process(in, out, target);
            check(out.position() == block * 4 && !in.hasRemaining(), "live EQ dropped audio");
            out.flip();
            for (int i = 0; i < block; i++) {
                double x = out.getShort();
                check(out.getShort() == 0, "channel crosstalk during live EQ");
                maxStep = Math.max(maxStep, Math.abs(x - previous));
                previous = x;
            }
        }
        check(maxStep < 1500, "large discontinuity during live slider changes: " + maxStep);

        // High-level boost must not wrap signed PCM or alter a neutral path.
        dsp.configure(RATE, 1, maxBass);
        in = bytes(96000);
        out = bytes(96000);
        for (int i = 0; i < RATE; i++) in.putShort((short) (30000 * Math.sin(2 * Math.PI * 50 * i / RATE)));
        in.flip();
        dsp.process(in, out, maxBass);
        check(out.position() == 96000, "boosted output length differs");
        out.flip();
        int wraps = 0;
        for (int i = 0; i < RATE; i++) {
            short v = out.getShort();
            if (i > 5000 && Math.sin(2 * Math.PI * 50 * i / RATE) > 0.7 && v < 0) wraps++;
        }
        check(wraps == 0, "positive boosted waveform wrapped into negative samples");
        System.out.println("PCM EQ checks passed: bit-exact bypass, band response, frame counts, stereo independence, live EQ, overload distortion, and headroom recovery.");
    }
}
