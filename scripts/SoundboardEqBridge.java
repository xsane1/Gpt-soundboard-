package com.ryanheise.just_audio;

import java.util.concurrent.ConcurrentHashMap;

// A plain Java bridge so the app needs no direct dependency on Media3 classes.
public final class SoundboardEqBridge {
    interface TargetSink {
        void updateTarget(double bass, double mid, double treble);
    }
    private static final ConcurrentHashMap<Integer, TargetSink> SESSIONS = new ConcurrentHashMap<>();
    private SoundboardEqBridge() {}

    static void register(int id, TargetSink sink) {
        if (id > 0) SESSIONS.put(id, sink);
    }

    static void unregister(int id, TargetSink sink) {
        if (id > 0) SESSIONS.remove(id, sink);
    }

    public static boolean setForSession(int id, double bass, double mid, double treble) {
        TargetSink sink = SESSIONS.get(id);
        if (sink == null) return false;
        sink.updateTarget(bass, mid, treble);
        return true;
    }

    public static void clearForSession(int id) {
        setForSession(id, 0, 0, 0);
    }
}
