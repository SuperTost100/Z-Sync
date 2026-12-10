package de.kjell.zencompanion

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import de.kjell.zencompanion.ui.screens.BarScrollDecision
import de.kjell.zencompanion.ui.screens.PAGE_COLOR_SCRIPT
import de.kjell.zencompanion.ui.screens.SCROLL_COLOR_MAX_WAIT_MS
import de.kjell.zencompanion.ui.screens.SCROLL_COLOR_SETTLE_MS
import de.kjell.zencompanion.ui.screens.barScrollStep
import de.kjell.zencompanion.ui.screens.childCanScrollUp
import de.kjell.zencompanion.ui.screens.pullRefreshTint
import de.kjell.zencompanion.ui.screens.scrollColorReadDelay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The pull layout answers its "can the child scroll up" question before it
 * handles an event. At the touch down the page has not answered yet, so only
 * the document's own offset may keep the layout from recording the touch;
 * every move after it follows the page's permission.
 */
class BrowserPullRefreshTests {

    @Test
    fun aTouchDownAtTheTopLetsTheLayoutRecordIt() {
        assertFalse(childCanScrollUp(isDownEvent = true, scrollY = 0, pageAllowsPull = false))
    }

    @Test
    fun aTouchDownOnAScrolledPageBelongsToThePage() {
        assertTrue(childCanScrollUp(isDownEvent = true, scrollY = 240, pageAllowsPull = false))
        // No permission for this touch can pull a document that is scrolled.
        assertTrue(childCanScrollUp(isDownEvent = true, scrollY = 240, pageAllowsPull = true))
    }

    @Test
    fun aMoveBeforeThePageAnswersIsIgnored() {
        assertTrue(childCanScrollUp(isDownEvent = false, scrollY = 0, pageAllowsPull = false))
    }

    @Test
    fun aMoveWithPermissionAtTheTopMayPull() {
        assertFalse(childCanScrollUp(isDownEvent = false, scrollY = 0, pageAllowsPull = true))
    }

    @Test
    fun aMoveWithPermissionOnAScrolledPageMayNotPull() {
        assertTrue(childCanScrollUp(isDownEvent = false, scrollY = 1, pageAllowsPull = true))
    }
}

/**
 * The bar and the pull indicator follow the page, not the app. Only the
 * reader's own scrolling may tuck the bar away, and the spinner has to
 * contrast with what sits behind it.
 */
class MiniBrowserBarTests {

    @Test
    fun aRestoredOffsetNeverHidesTheBar() {
        // A back or a forward puts the page at its old offset without a finger.
        val step = barScrollStep(delta = 800, scrollY = 800, downRun = 0, userDriven = false)
        assertEquals(BarScrollDecision.KEEP, step.decision)
        assertEquals(0, step.downRun)
    }

    @Test
    fun anOffsetOutsideAReaderGestureGoesBackToTheBaseline() {
        // A page that scrolls itself, as `scrollTo` does, leaves the bar alone.
        val step = barScrollStep(delta = 200, scrollY = 500, downRun = 40, userDriven = false)
        assertEquals(BarScrollDecision.KEEP, step.decision)
        assertEquals(0, step.downRun)
    }

    @Test
    fun aDownwardDragTucksTheBarAwayOnceItHasRun() {
        val jitter = barScrollStep(delta = 8, scrollY = 100, downRun = 0, userDriven = true)
        assertEquals(BarScrollDecision.KEEP, jitter.decision)

        val drag = barScrollStep(delta = 30, scrollY = 138, downRun = jitter.downRun, userDriven = true)
        assertEquals(BarScrollDecision.HIDE, drag.decision)
        assertEquals(38, drag.downRun)
    }

    @Test
    fun anUpwardDragBringsTheBarBack() {
        val step = barScrollStep(delta = -12, scrollY = 200, downRun = 40, userDriven = true)
        assertEquals(BarScrollDecision.SHOW, step.decision)
        assertEquals(0, step.downRun)
    }

    @Test
    fun theTopOfAPageKeepsTheBar() {
        // Even a long downward drag at the top cannot hide it.
        val step = barScrollStep(delta = 30, scrollY = 20, downRun = 40, userDriven = true)
        assertEquals(BarScrollDecision.SHOW, step.decision)
    }

    @Test
    fun theSpinnerContrastsWithThePageBehindIt() {
        val onWhite = pullRefreshTint(Color.White)
        assertTrue(onWhite.luminance() < 0.5f)
        assertEquals(1f, onWhite.alpha)
        val onBlack = pullRefreshTint(Color.Black)
        assertTrue(onBlack.luminance() > 0.5f)
        assertEquals(1f, onBlack.alpha)
        // No known page colour: a mid grey that reads on white and on black.
        val unknown = pullRefreshTint(null)
        assertEquals(0.55f, unknown.red, 0.001f)
        assertEquals(unknown.red, unknown.green, 0.001f)
        assertEquals(unknown.red, unknown.blue, 0.001f)
        assertEquals(1f, unknown.alpha)
    }

    /** The colour comes from what the page shows, never its `theme-color` tag, as in Safari. */
    @Test
    fun pageColorScriptIgnoresTheThemeColorTag() {
        assertFalse(PAGE_COLOR_SCRIPT.contains("theme-color"))
        assertTrue(PAGE_COLOR_SCRIPT.contains("elementFromPoint"))
    }

    @Test
    fun aScrollColorReadWaitsForThePageToPause() {
        // Still scrolling, well inside the longest wait: wait out the pause.
        assertEquals(SCROLL_COLOR_SETTLE_MS, scrollColorReadDelay(now = 100, firstScrollAt = 0, lastScrollAt = 100))
        // Quiet for the whole pause: due now.
        assertEquals(0L, scrollColorReadDelay(now = 250, firstScrollAt = 0, lastScrollAt = 100))
        // Unbroken scrolling: due once the longest wait has passed.
        assertEquals(20L, scrollColorReadDelay(now = 480, firstScrollAt = 0, lastScrollAt = 470))
        assertEquals(0L, scrollColorReadDelay(now = 500, firstScrollAt = 0, lastScrollAt = 496))
    }

    /** The colour reads a scroll gets, at the times the screen runs them; [delay] is the old fixed 250 ms when null. */
    private fun colorReads(scrollEvents: List<Long>, delay: ((Long, Long, Long) -> Long)?): List<Long> {
        val reads = mutableListOf<Long>()
        var pendingAt: Long? = null
        var first = 0L
        var last = 0L
        fun runTimersUntil(time: Long) {
            while (true) {
                val at = pendingAt ?: return
                if (at > time) return
                val wait = delay?.invoke(at, first, last) ?: 0L
                if (wait > 0) {
                    pendingAt = at + wait
                } else {
                    pendingAt = null
                    reads += at
                }
            }
        }
        for (event in scrollEvents) {
            runTimersUntil(event)
            last = event
            if (pendingAt == null) {
                first = event
                pendingAt = event + (if (delay == null) 250L else SCROLL_COLOR_SETTLE_MS)
            }
        }
        runTimersUntil(Long.MAX_VALUE)
        return reads
    }

    @Test
    fun aLongScrollReadsTheColourHalfAsOftenAndStillAfterItStops() {
        // Two seconds of scrolling at 60 frames a second.
        val events = (0L until 2_000L step 16L).toList()
        val before = colorReads(events, delay = null)
        val after = colorReads(events, delay = ::scrollColorReadDelay)
        assertEquals(8, before.size)
        assertEquals(4, after.size)
        // A header scrolling away still changes the bar within the longest wait.
        var previous = events.first()
        for (read in after) {
            assertTrue(read - previous <= SCROLL_COLOR_MAX_WAIT_MS + 16)
            previous = read
        }
        // The page at rest is read after its last move, as before.
        assertTrue(after.last() > events.last())
        assertTrue(after.last() - events.last() <= SCROLL_COLOR_SETTLE_MS)
    }

    @Test
    fun aFlickIsReadOncePromptlyAfterItStops() {
        val events = (0L..288L step 16L).toList()
        val after = colorReads(events, delay = ::scrollColorReadDelay)
        assertEquals(listOf(288L + SCROLL_COLOR_SETTLE_MS), after)
    }
}
