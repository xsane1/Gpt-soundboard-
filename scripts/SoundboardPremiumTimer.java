package com.soundboardx;

// Pure time arithmetic; never uses the adjustable device wall clock.
final class SoundboardPremiumTimer {
    static final int MAX_REWARD_ADS = 4;
    static final long REWARD_MS = 2L * 60 * 60 * 1000;
    static final long FALLBACK_MS = 25L * 60 * 1000;
    static final long FALLBACK_COOLDOWN_MS = 24L * 60 * 60 * 1000;

    static boolean fallbackEligible(long trustedNow, long lastGrantUtc) {
        return validUtc(trustedNow) && (lastGrantUtc == 0 ||
                (validUtc(lastGrantUtc) && trustedNow >= lastGrantUtc &&
                trustedNow - lastGrantUtc >= FALLBACK_COOLDOWN_MS));
    }
    // Keep the wider legacy restore bound; only new rewards use the 8h cap.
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

    static boolean validRewardGrant(long remaining, int count) {
        return count >= 1 && count <= MAX_REWARD_ADS && remaining > 0 &&
                remaining <= count * REWARD_MS + SMALL_CLOCK_SKEW_MS;
    }

    // Old default: one ad = 2h; the first extension added 4h, consuming
    // three of the new 2h slots. Grandfather any longer legacy durations.
    static int legacyRewardCount(boolean extended, long remaining) {
        long slots = remaining <= 0 ? 1 : 1 + (remaining - 1) / REWARD_MS;
        return (int) Math.min(MAX_REWARD_ADS, Math.max(extended ? 3 : 1, slots));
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
