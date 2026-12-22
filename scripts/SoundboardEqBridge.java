package com.ryanheise.just_audio;

import java.util.concurrent.ConcurrentHashMap;

// A plain Java bridge so the app needs no direct dependency on Media3 classes.
public final class SoundboardEqBridge {
    interface TargetSink {
        void updateTarget(double[] gains);
    }
    private static final ConcurrentHashMap<Integer, TargetSink> SESSIONS = new ConcurrentHashMap<>();
    private SoundboardEqBridge() {}

    static void register(int id, TargetSink sink) {
        if (id > 0) SESSIONS.put(id, sink);
    }

    static void unregister(int id, TargetSink sink) {
        if (id > 0) SESSIONS.remove(id, sink);
    }

    public static boolean setForSession(int id, double[] gains) {
        TargetSink sink = SESSIONS.get(id);
        if (sink == null || gains == null || gains.length != SoundboardEqDsp.BAND_COUNT) return false;
        sink.updateTarget(gains);
        return true;
    }

    public static void clearForSession(int id) {
        setForSession(id, new double[SoundboardEqDsp.BAND_COUNT]);
    }
}
