package com.soundboardx;

public final class SoundboardPremiumTimerTest {
    private static final long HOUR = 3600000L;
    private static final long UTC = 1797832800000L;
    private static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }
    public static void main(String[] args) {
        long elapsed = 10 * HOUR;
        long expiry = SoundboardPremiumTimer.trustedExpiry(UTC, elapsed, elapsed + 6 * HOUR);
        check(expiry == UTC + 6 * HOUR, "UTC expiry must match grant");
        long reboot = 12000;
        long restored = SoundboardPremiumTimer.restore(expiry, UTC + 2 * HOUR, reboot, 6 * HOUR);
        check(restored == reboot + 4 * HOUR, "6h grant must have 4h left after 2h and reboot");
        long second = SoundboardPremiumTimer.restore(expiry, UTC + 3 * HOUR, 2000, 4 * HOUR);
        check(second == 2000 + 3 * HOUR, "multiple reboots must not reset hours");
        check(SoundboardPremiumTimer.restore(expiry, UTC + 6 * HOUR, reboot, 4 * HOUR) == 0,
            "expired access must not be revived");
        check(SoundboardPremiumTimer.restore(expiry, 0, reboot, 4 * HOUR) == -1,
            "unavailable trusted time must stay pending");
        check(SoundboardPremiumTimer.restore(expiry, UTC - HOUR, reboot, 6 * HOUR) == -1,
            "backwards/inconsistent time must not increase reward");
        check(SoundboardPremiumTimer.restore(expiry, UTC - 1000, reboot, 6 * HOUR) == reboot + 6 * HOUR,
            "small clock skew must never increase saved remaining time");
        check(SoundboardPremiumTimer.trustedExpiry(UTC, elapsed, elapsed + 49 * HOUR) == 0,
            "existing duration bound must be enforced");
        check(SoundboardPremiumTimer.trustedExpiry(UTC, elapsed, elapsed + 2 * HOUR) == UTC + 2 * HOUR,
            "initial reward remains 2h");
        long extended = SoundboardPremiumTimer.trustedExpiry(UTC + HOUR, elapsed + HOUR, elapsed + 6 * HOUR);
        check(extended == UTC + 6 * HOUR, "extension preserves original earned expiry");
        System.out.println("Premium timer tests passed: reboot, repeat reboot, expiry, pending verification, clock rollback, and duration bounds.");
    }
}
