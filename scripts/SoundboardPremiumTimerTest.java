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
        // Four separate 2h grants; consumed time is never refunded.
        long deadline = elapsed;
        for (int count = 1; count <= SoundboardPremiumTimer.MAX_REWARD_ADS; count++) {
            deadline += SoundboardPremiumTimer.REWARD_MS;
            check(deadline - elapsed == count * 2 * HOUR, "reward " + count + " adds exactly 2h");
            check(SoundboardPremiumTimer.validRewardGrant(deadline - elapsed, count),
                "grant must fit its reward count");
        }
        check(deadline == elapsed + 8 * HOUR, "four rewards yield 8h");
        check(!SoundboardPremiumTimer.validRewardGrant(10 * HOUR, 5), "fifth reward rejected");
        check(!SoundboardPremiumTimer.validRewardGrant(9 * HOUR, 4), "8h cap enforced");
        check(!SoundboardPremiumTimer.validRewardGrant(4 * HOUR, 1), "one ad cannot grant 4h");
        check(!SoundboardPremiumTimer.validRewardGrant(2 * HOUR, 0), "invalid count");
        check(SoundboardPremiumTimer.validRewardGrant(3 * HOUR, 2),
            "one hour used plus another ad leaves 3h");
        check(SoundboardPremiumTimer.legacyRewardCount(false, 2 * HOUR) == 1, "legacy first ad");
        check(SoundboardPremiumTimer.legacyRewardCount(true, 6 * HOUR) == 3, "legacy 2+4h uses three slots");
        check(SoundboardPremiumTimer.legacyRewardCount(true, HOUR) == 3, "consumed legacy time cannot reset slots");
        check(SoundboardPremiumTimer.legacyRewardCount(false, 7 * HOUR) == 4, "grandfather long legacy grant");
        check(SoundboardPremiumTimer.legacyRewardCount(true, 24 * HOUR) == 4, "legacy duration is not revoked");
        long eightHourExpiry = SoundboardPremiumTimer.trustedExpiry(UTC, elapsed, deadline);
        check(SoundboardPremiumTimer.restore(eightHourExpiry, UTC + 3 * HOUR, reboot, 8 * HOUR) ==
            reboot + 5 * HOUR, "8h reward after reboot retains 5h");
        check(SoundboardPremiumTimer.FALLBACK_MS == 25 * 60000L, "courtesy duration");
        check(SoundboardPremiumTimer.fallbackEligible(UTC, 0), "first courtesy grant");
        check(!SoundboardPremiumTimer.fallbackEligible(UTC + 24 * HOUR - 1, UTC), "24h cooldown");
        check(SoundboardPremiumTimer.fallbackEligible(UTC + 24 * HOUR, UTC), "next eligible day");
        check(!SoundboardPremiumTimer.fallbackEligible(UTC - HOUR, UTC), "backward time rejected");
        check(!SoundboardPremiumTimer.fallbackEligible(0, 0), "trusted time required");
        check(!SoundboardPremiumTimer.validRewardGrant(SoundboardPremiumTimer.FALLBACK_MS, 0), "courtesy is not a rewarded grant");
        System.out.println("Premium timer and four-reward cycle arithmetic tests passed.");
    }
}
