package de.kjell.zencompanion

import de.kjell.zencompanion.ui.components.isJustNow
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Downloads, the archive and synced history print "Just now" for anything
 * under a minute old, where DateUtils alone says "0 minutes ago".
 */
class RelativeTimeTests {
    private val now = 1_765_000_000_000L

    @Test
    fun underAMinuteIsJustNow() {
        assertTrue(isJustNow(now, now))
        assertTrue(isJustNow(now - 59_999, now))
    }

    @Test
    fun aFullMinuteIsNotJustNow() {
        assertFalse(isJustNow(now - 60_000, now))
        assertFalse(isJustNow(now - 3_600_000, now))
    }

    @Test
    fun aTimeSecondsAheadIsJustNowToo() {
        assertTrue(isJustNow(now + 5_000, now))
        assertFalse(isJustNow(now + 60_000, now))
    }
}
