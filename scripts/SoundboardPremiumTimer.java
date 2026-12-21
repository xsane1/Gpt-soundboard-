package com.soundboardx;

// Pure time arithmetic; never uses the adjustable device wall clock.
final class SoundboardPremiumTimer {
    static final long MAX_DURATION_MS = 48L * 60 * 60 * 1000;
    private static final long MIN_EPOCH_MS = 1577836800000L; // 2020
    private static final long MAX_EPOCH_MS = 4102444800000L; // 2100
    private static final long SMALL_CLOCK_SKEW_MS = 5000;

    private SoundboardPremiumTimer() {}

    static boolean validUtc(long value) {
        return value >= MIN_EPOCH_MS && value <= MAX_EPOCH_MS;
    }

    static boolean validRemaining(long value) {
        return value > 0 && value <= MAX_DURATION_MS;
    }

    static long trustedExpiry(long utcNow, long elapsedNow, long elapsedUntil) {
        if (!validUtc(utcNow) || elapsedNow < 0 || !validRemaining(elapsedUntil - elapsedNow)) return 0;
        long expiry = utcNow + (elapsedUntil - elapsedNow);
        return validUtc(expiry) ? expiry : 0;
    }

    // -1 = wait for a reliable signal, 0 = expired, positive = restored
    // deadline in the current boot's elapsed-realtime coordinate.
    static long restore(long expiresUtc, long trustedNow, long elapsedNow, long lastRemaining) {
        if (!validUtc(expiresUtc) || !validUtc(trustedNow) || elapsedNow < 0 ||
                !validRemaining(lastRemaining)) return -1;
        if (trustedNow >= expiresUtc) return 0;
        long remaining = expiresUtc - trustedNow;
        // A wildly inconsistent external time signal should not revive or
        // lengthen a grant. Tiny time-source differences are capped.
        if (remaining > lastRemaining + SMALL_CLOCK_SKEW_MS) return -1;
        remaining = Math.min(remaining, lastRemaining);
        if (elapsedNow > Long.MAX_VALUE - remaining) return -1;
        return elapsedNow + remaining;
    }
}
