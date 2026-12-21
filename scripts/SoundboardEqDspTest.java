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
        double[] frequencies = {50, 1000, 10000};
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

    public static void main(String[] args) {
        checkBandSeparation();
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
        check(response(50, bass) > 5.5, "bass boost did not increase bass");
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
        System.out.println("PCM EQ checks passed: bit-exact bypass, band response, frame counts, stereo independence, live EQ and saturation.");
    }
}
