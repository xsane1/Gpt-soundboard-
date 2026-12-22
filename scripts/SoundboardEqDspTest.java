package com.ryanheise.just_audio;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;
import java.util.Locale;

public final class SoundboardEqDspTest {
    private static final int RATE = 48000;
    private static final int COUNT = SoundboardEqDsp.BAND_COUNT;
    private static ByteBuffer bytes(int length) {
        return ByteBuffer.allocate(length).order(ByteOrder.nativeOrder());
    }
    private static void check(boolean condition, String reason) {
        if (!condition) throw new AssertionError(reason);
    }
    private static SoundboardEqDsp.Target band(int index, double gain) {
        double[] gains = new double[COUNT];
        gains[index] = gain;
        return new SoundboardEqDsp.Target(gains);
    }
    private static SoundboardEqDsp.Target bothBass() {
        return new SoundboardEqDsp.Target(9, 9, 0, 0, 0, 0, 0);
    }

    // Measure all seven bands at once on the same continuous audio signal.
    private static double[] mixedResponse(int rate, SoundboardEqDsp.Target settings) {
        SoundboardEqDsp dsp = new SoundboardEqDsp();
        dsp.configure(rate, 2, settings);
        ByteBuffer in = bytes(rate * 4), out = bytes(rate * 4);
        for (int i = 0; i < rate; i++) {
            double sample = 0;
            for (int b = 0; b < COUNT; b++) {
                double hz = SoundboardEqDsp.centerHz(b);
                sample += 1200 * Math.sin(2 * Math.PI * hz * i / rate);
            }
            in.putShort((short)Math.round(sample));
            in.putShort((short)0);
        }
        in.flip();
        dsp.process(in, out, settings);
        check(!in.hasRemaining() && out.position() == rate * 4, "mixed signal frame count");
        out.flip();
        double[] real = new double[COUNT], imaginary = new double[COUNT];
        for (int i = 0; i < rate; i++) {
            short sample = out.getShort();
            check(out.getShort() == 0, "mixed signal channel crosstalk");
            if (i < rate / 2) continue;
            for (int b = 0; b < COUNT; b++) {
                double phase = 2 * Math.PI * SoundboardEqDsp.centerHz(b) * i / rate;
                real[b] += sample * Math.cos(phase);
                imaginary[b] += sample * Math.sin(phase);
            }
        }
        double[] gains = new double[COUNT];
        for (int b = 0; b < COUNT; b++)
            gains[b] = 20 * Math.log10(Math.hypot(real[b], imaginary[b]) / (rate / 4.0 * 1200));
        return gains;
    }

    private static void checkBandSeparation() {
        for (int rate : new int[]{22050, 44100, 48000, 96000}) {
            for (int b = 0; b < COUNT; b++) {
                for (double gain : new double[]{-9, -6, 6, 9}) {
                    double[] actual = mixedResponse(rate, band(b, gain));
                    check(Math.abs(actual[b]-gain)<.10,
                        "wrong center gain: "+rate+" "+b+" "+Arrays.toString(actual));
                    for (int j=0; j<COUNT; j++) {
                        if (j==b) continue;
                        // Adjacent band centres overlap by design. A boost must
                        // not attenuate the rest of the spectrum, or vice versa.
                        double tol = Math.abs(b-j)==1 ? 1.6 : .5;
                        check(Math.abs(actual[j])<tol && actual[j]*gain>-.15,
                            "band leaked or reversed sign: "+rate+" "+b+" "+Arrays.toString(actual));
                    }
                    if (gain==9 && rate==RATE)
                        System.out.printf(Locale.ROOT, "Band %.0f Hz: %s dB%n",
                            SoundboardEqDsp.centerHz(b), Arrays.toString(actual));
                }
            }
            double[] low = mixedResponse(rate, bothBass());
            check(low[0]>9 && low[1]>9, "combined bass boost lost gain");
            check(Math.abs(low[3])<.4 && Math.abs(low[4])<.10
                && Math.abs(low[5])<.10 && Math.abs(low[6])<.10,
                "bass affected vocal/presence: "+Arrays.toString(low));
            System.out.printf(Locale.ROOT, "Both bass bands %d Hz: %s dB%n",rate,Arrays.toString(low));
        }
    }

    private static void checkFlatAndUnsupported() {
        // Exact 16-bit transparency, even at the maximum possible PCM level.
        // 10 kHz is not representable in a 16 kHz source; it must not be
        // remapped to another band or cause volume reduction.
        for (int rate : new int[]{16000, 48000}) {
            SoundboardEqDsp.Target setting = rate==16000 ? band(6,9) : SoundboardEqDsp.FLAT;
            SoundboardEqDsp dsp = new SoundboardEqDsp();
            dsp.configure(rate,2,setting);
            ByteBuffer in=bytes(4096), out=bytes(4096);
            for (int i=0;i<2048;i++) in.putShort((short)(i*103-32768));
            byte[] original=in.array().clone();
            in.flip();
            dsp.process(in,out,setting);
            check(Arrays.equals(original,out.array()),"neutral or unsupported band changed original PCM");
        }
        double[] input = {99,-99,Double.NaN,0,0,0,0};
        SoundboardEqDsp.Target bounds = new SoundboardEqDsp.Target(input);
        input[0] = 0;
        check(bounds.gain(0)==9 && bounds.gain(1)==-9 && bounds.gain(2)==0,
            "EQ bounds or target immutability failed");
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
        SoundboardEqDsp.Target all = new SoundboardEqDsp.Target(9, 9, 9, 9, 9, 9, 9);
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


    // Previous coefficient ramps moved neutral poles from 0 to the bass
    // frequencies and produced peaks even when the source contained no bass.
    // Check both full-range slider moves and rapid direction reversals.
    private static void checkBassTransition(int rate, boolean rapid) {
        SoundboardEqDsp dsp = new SoundboardEqDsp();
        SoundboardEqDsp.Target flat = SoundboardEqDsp.FLAT;
        SoundboardEqDsp.Target boost = bothBass();
        SoundboardEqDsp.Target cut = new SoundboardEqDsp.Target(-9, -9, 0, 0, 0, 0, 0);
        dsp.configure(rate, 2, flat);
        int[] blocks = {257, 1024, 513, 1536, 211, 97};
        int pos = 0, blockIndex = 0;
        double peak = 0, maxDifferenceStep = 0, previous = 0, previousDry = 0;
        while (pos < rate * 3) {
            int n = Math.min(blocks[blockIndex++ % blocks.length], rate*3-pos);
            double sec = pos/(double)rate;
            SoundboardEqDsp.Target target =
                sec < .25 ? flat : sec < 1.1 ? boost : sec < 1.4 ? cut :
                sec < 2.4 ? boost : flat;
            if (rapid && sec > .25 && sec < 1.2)
                target = blockIndex % 2 == 0 ? boost : cut;
            ByteBuffer in = bytes(n*4), out = bytes(n*4);
            short[] dry = new short[n];
            for (int j=0; j<n; j++) {
                double s = (pos+j)/(double)rate;
                dry[j] = (short)Math.round(8500*Math.sin(2*Math.PI*700*s+.4)
                    + 3000*Math.sin(2*Math.PI*5300*s+1.2));
                in.putShort(dry[j]);
                in.putShort((short)0);
            }
            in.flip();
            dsp.process(in, out, target);
            check(out.position() == n*4 && !in.hasRemaining(), "live bass changed frame count");
            out.flip();
            for (int j=0; j<n; j++) {
                double v = out.getShort();
                check(out.getShort() == 0, "live bass changed silent channel");
                peak = Math.max(peak, Math.abs(v));
                maxDifferenceStep = Math.max(maxDifferenceStep,
                    Math.abs((v-previous)-(dry[j]-previousDry)));
                previous = v;
                previousDry = dry[j];
            }
            pos += n;
        }
        check(peak < 13000, "bass movement created out-of-band peak: " + peak);
        check(maxDifferenceStep < 400 * 48000.0/rate,
            "bass movement created abrupt out-of-band step: " + maxDifferenceStep);
        System.out.printf(java.util.Locale.ROOT,
            "Live bass %d Hz (%s): unrelated-signal peak %.0f, max extra step %.0f%n",
            rate, rapid ? "rapid reversals" : "full-range moves", peak, maxDifferenceStep);
    }

    // A mastered track has finite digital headroom. With sustained overload,
    // protect the selected boost before broadband peak protection, so the
    // vocal and high-frequency content do not become permanently quieter.
    // After the recording becomes quiet, full requested boost must recover.
    private static void checkHotMixedBass(int rate, boolean both) {
        SoundboardEqDsp dsp = new SoundboardEqDsp();
        SoundboardEqDsp.Target boost = both ? bothBass() : band(1,9);
        dsp.configure(rate, 2, SoundboardEqDsp.FLAT);
        double[] hz = {125,700,5300}, loudAmps = {12000,8000,3000},
            quietAmps = {1000,1000,1000};
        double[][] re = new double[2][3], im = new double[2][3];
        int[] measured = new int[2], blocks = {257,1024,513,1536,211};
        int pos = 0, blockIndex=0;
        double peak = 0;
        while (pos < rate*8) {
            int n = Math.min(blocks[blockIndex++%blocks.length], rate*8-pos);
            ByteBuffer in = bytes(n*4), out = bytes(n*4);
            SoundboardEqDsp.Target setting = pos < rate/4 ? SoundboardEqDsp.FLAT : boost;
            for(int j=0;j<n;j++) {
                int i=pos+j;
                double[] amps=i<2*rate ? loudAmps : quietAmps;
                double x = 0;
                for(int b=0;b<3;b++)
                    x+=amps[b]*Math.sin(2*Math.PI*hz[b]*i/rate);
                in.putShort((short)Math.round(x));
                in.putShort((short)Math.round(x*.5));
            }
            in.flip();
            dsp.process(in,out,setting);
            check(!in.hasRemaining() && out.position()==n*4,"hot mix lost frames");
            out.flip();
            for(int j=0;j<n;j++) {
                double v=out.getShort(), right=out.getShort();
                int i=pos+j;
                check(Math.abs(v-2*right)<=7,"hot mix stereo balance changed");
                peak=Math.max(peak,Math.abs(v));
                int window=i>=rate*1.5 && i<rate*2 ? 0 : i>=rate*7.5 ? 1 : -1;
                if(window<0) continue;
                for(int b=0;b<3;b++) {
                    double phase=2*Math.PI*hz[b]*i/rate;
                    re[window][b]+=v*Math.cos(phase);
                    im[window][b]+=v*Math.sin(phase);
                }
                measured[window]++;
            }
            pos+=n;
        }
        double[][] gain=new double[2][3];
        for(int w=0;w<2;w++) for(int b=0;b<3;b++)
            gain[w][b]=20*Math.log10(Math.hypot(re[w][b],im[w][b]) /
                (measured[w]/2.0*(w==0?loudAmps[b]:quietAmps[b])));
        check(peak<=SoundboardEqDsp.PEAK_CEILING*32768+1,"hot live bass exceeded headroom");
        check(gain[0][0]>1.5, "adaptive protection removed useful bass boost");
        check(Math.abs(gain[0][1])<1 && Math.abs(gain[0][2])<1,
            "hot bass boost suppressed unrelated music: "+Arrays.toString(gain[0]));
        check(gain[1][0]>(both ? 9.8 : 8.7) && Math.abs(gain[1][1])<.25 && Math.abs(gain[1][2])<.15,
            "full clean boost did not recover: "+Arrays.toString(gain[1]));
        System.out.printf(java.util.Locale.ROOT,
            "Hot mixed bass %d Hz (%s): %s dB; after quiet recovery: %s dB%n",
            rate,both ? "both low bands" : "125 Hz",Arrays.toString(gain[0]),Arrays.toString(gain[1]));
    }


    // Repeated changes and resets across every band. Keep stereo channels
    // independent and ensure every input frame survives.
    private static void checkRapidAllBands(int rate) {
        SoundboardEqDsp dsp=new SoundboardEqDsp();
        dsp.configure(rate,2,SoundboardEqDsp.FLAT);
        int[] blocks={97,257,511,1024};
        int pos=0;
        for(int k=0;k<600;k++) {
            int n=blocks[k%blocks.length];
            SoundboardEqDsp.Target setting = k%4==0 ? SoundboardEqDsp.FLAT : band((k/4)%COUNT,k%2==0?-9:9);
            ByteBuffer in=bytes(n*4),out=bytes(n*4);
            for(int i=0;i<n;i++) {
                double a=0;
                for(int b=0;b<COUNT;b++)
                    a+=2100*Math.sin(2*Math.PI*SoundboardEqDsp.centerHz(b)*(pos+i)/rate);
                in.putShort((short)Math.round(a));
                in.putShort((short)0);
            }
            in.flip();
            dsp.process(in,out,setting);
            check(!in.hasRemaining() && out.position()==n*4,"rapid 7-band settings lost frames");
            out.flip();
            while(out.hasRemaining()) {
                check(Math.abs((double)out.getShort())<=SoundboardEqDsp.PEAK_CEILING*32768+1,
                    "rapid 7-band settings clipped");
                check(out.getShort()==0,"rapid 7-band settings mixed stereo channels");
            }
            pos+=n;
        }
    }

    private static void checkBridge() {
        final SoundboardEqDsp.Target[] seen = new SoundboardEqDsp.Target[1];
        SoundboardEqBridge.TargetSink sink = values -> seen[0] = new SoundboardEqDsp.Target(values);
        SoundboardEqBridge.register(41,sink);
        double[] gains={1,2,3,4,5,6,7};
        check(SoundboardEqBridge.setForSession(41,gains),"7-band bridge failed");
        gains[0]=0;
        for(int i=0;i<COUNT;i++) check(seen[0].gain(i)==i+1,"bridge reordered or mutated gain");
        check(!SoundboardEqBridge.setForSession(41,new double[3]),"bridge accepted old invalid protocol");
        SoundboardEqBridge.clearForSession(41);
        check(seen[0].flat(),"bridge clear did not reset all bands");
        SoundboardEqBridge.unregister(41,sink);
        check(!SoundboardEqBridge.setForSession(41,gains),"released session still active");
    }

    public static void main(String[] args) {
        checkBridge();
        checkFlatAndUnsupported();
        checkBandSeparation();
        for(int rate:new int[]{44100,48000,96000}) {
            checkBassTransition(rate,false);
            checkBassTransition(rate,true);
            checkHotMixedBass(rate,false);
            checkHotMixedBass(rate,true);
            checkRapidAllBands(rate);
            for(int i=0;i<COUNT;i++) checkLoudTone(rate,SoundboardEqDsp.centerHz(i),band(i,9));
        }
        checkOverloadRecovery();
        System.out.println("7-band PCM EQ checks passed: gain accuracy, independent frequency control, stable transitions, clipping protection, stereo, exact bypass and recovery.");
    }
}
