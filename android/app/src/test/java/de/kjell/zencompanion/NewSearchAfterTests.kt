package de.kjell.zencompanion

import de.kjell.zencompanion.data.LaunchDestination
import de.kjell.zencompanion.data.NewSearchAfter
import de.kjell.zencompanion.data.NewSearchBlocker
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The one decision behind "New search after": every choice, every edge. */
class NewSearchAfterTests {
    private val minute = 60_000L
    private val hour = 60 * minute

    private fun opens(
        setting: NewSearchAfter,
        away: Long?,
        coldStartOpens: LaunchDestination? = null,
        blockers: Set<NewSearchBlocker> = emptySet(),
    ) = setting.opensSearch(away, coldStartOpens, blockers)

    @Test
    fun neverOpensNothing() {
        assertFalse(opens(NewSearchAfter.NEVER, 0))
        assertFalse(opens(NewSearchAfter.NEVER, 365 * 24 * hour))
        assertFalse(opens(NewSearchAfter.NEVER, null))
        assertFalse(opens(NewSearchAfter.NEVER, 24 * hour, coldStartOpens = LaunchDestination.TABS))
    }

    @Test
    fun fiveMinutesNeedsMoreThanFiveMinutes() {
        assertFalse(opens(NewSearchAfter.FIVE_MINUTES, 0))
        assertFalse(opens(NewSearchAfter.FIVE_MINUTES, 5 * minute - 1))
        assertFalse("exactly five minutes is not more", opens(NewSearchAfter.FIVE_MINUTES, 5 * minute))
        assertTrue(opens(NewSearchAfter.FIVE_MINUTES, 5 * minute + 1))
        assertTrue(opens(NewSearchAfter.FIVE_MINUTES, 3 * hour))
    }

    @Test
    fun oneHourNeedsMoreThanAnHour() {
        assertFalse(opens(NewSearchAfter.ONE_HOUR, 5 * minute + 1))
        assertFalse(opens(NewSearchAfter.ONE_HOUR, hour))
        assertTrue(opens(NewSearchAfter.ONE_HOUR, hour + 1))
        assertTrue(opens(NewSearchAfter.ONE_HOUR, 48 * hour))
    }

    @Test
    fun alwaysOpensOnEveryReturn() {
        assertTrue(opens(NewSearchAfter.ALWAYS, 0))
        assertTrue(opens(NewSearchAfter.ALWAYS, 1))
        assertTrue(opens(NewSearchAfter.ALWAYS, 3 * hour))
        assertTrue("a cold start with no record", opens(NewSearchAfter.ALWAYS, null, LaunchDestination.TABS))
    }

    @Test
    fun aClockMovedBackIsNotLongEnough() {
        assertFalse(opens(NewSearchAfter.FIVE_MINUTES, -1))
        assertFalse(opens(NewSearchAfter.ONE_HOUR, -2 * hour))
    }

    @Test
    fun anUnknownTimeAwayIsNotLongEnough() {
        assertFalse(opens(NewSearchAfter.FIVE_MINUTES, null, LaunchDestination.TABS))
        assertFalse(opens(NewSearchAfter.ONE_HOUR, null, LaunchDestination.LAST_TAB))
    }

    @Test
    fun eachBlockerKeepsTheScreen() {
        NewSearchBlocker.entries.forEach { blocker ->
            assertFalse(blocker.name, opens(NewSearchAfter.ALWAYS, hour, blockers = setOf(blocker)))
            assertFalse(blocker.name, opens(NewSearchAfter.FIVE_MINUTES, hour, blockers = setOf(blocker)))
        }
        assertFalse(
            opens(NewSearchAfter.ALWAYS, hour, blockers = setOf(NewSearchBlocker.MEDIA, NewSearchBlocker.SHEET)),
        )
    }

    @Test
    fun aLinkThatBroughtTheAppBackOpensNoSearch() {
        assertFalse(opens(NewSearchAfter.ONE_HOUR, 5 * hour, blockers = setOf(NewSearchBlocker.OPENED_FOR_PAGE)))
    }

    @Test
    fun aColdStartIntoANewSearchOpensOnlyThatOne() {
        assertFalse(opens(NewSearchAfter.ALWAYS, hour, LaunchDestination.SEARCH))
        assertFalse(opens(NewSearchAfter.FIVE_MINUTES, hour, LaunchDestination.SEARCH))
    }

    @Test
    fun aColdStartAfterLongEnoughOpensASearchOverAnyOtherChoice() {
        listOf(LaunchDestination.TABS, LaunchDestination.LAST_TAB, LaunchDestination.SPACES).forEach { destination ->
            assertTrue(destination.name, opens(NewSearchAfter.FIVE_MINUTES, 10 * minute, destination))
            assertFalse(destination.name, opens(NewSearchAfter.FIVE_MINUTES, minute, destination))
        }
    }

    @Test
    fun storedValuesMapToTheirChoices() {
        NewSearchAfter.entries.forEach { assertEquals(it, NewSearchAfter.fromStorage(it.key)) }
        assertEquals(NewSearchAfter.NEVER, NewSearchAfter.fromStorage(null))
        assertEquals(NewSearchAfter.NEVER, NewSearchAfter.fromStorage("2_hours"))
    }
}
