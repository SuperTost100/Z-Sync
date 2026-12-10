package de.kjell.zencompanion

import de.kjell.zencompanion.ui.browser.BARE_SETTLE_MS
import de.kjell.zencompanion.ui.browser.BarePage
import de.kjell.zencompanion.ui.browser.canCopyPicture
import de.kjell.zencompanion.ui.browser.keepsArrivingPicture
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A page's picture is copied off the screen only when the window's pixels
 * there are the page alone; anything else is drawn the slow way. A copy comes
 * back later than it was asked for, so only the newest one asked for is kept.
 */
class PagePictureCopyTests {
    private val still = { true }

    // MARK: - What the screen shows

    @Test
    fun aPageShownAloneForAWhileIsBare() {
        val bare = BarePage()
        bare.composed("a", covered = false, layout = 0, nowMs = 1_000, atRest = still)
        assertTrue(bare.showsBare("a", 1_000 + BARE_SETTLE_MS))
    }

    @Test
    fun aPageJustUncoveredIsNotBareYet() {
        // The banner that just went still slides out over the page.
        val bare = BarePage()
        bare.composed("a", covered = true, layout = 0, nowMs = 0, atRest = still)
        bare.composed("a", covered = false, layout = 0, nowMs = 5_000, atRest = still)
        assertFalse(bare.showsBare("a", 5_000 + BARE_SETTLE_MS - 1))
        assertTrue(bare.showsBare("a", 5_000 + BARE_SETTLE_MS))
    }

    @Test
    fun aCoveredPageIsNeverBare() {
        val bare = BarePage()
        bare.composed("a", covered = true, layout = 0, nowMs = 0, atRest = still)
        assertFalse(bare.showsBare("a", 60_000))
    }

    @Test
    fun theBarMovingStartsTheWaitAgain() {
        val bare = BarePage()
        bare.composed("a", covered = false, layout = 100, nowMs = 0, atRest = still)
        bare.composed("a", covered = false, layout = 40, nowMs = 5_000, atRest = still)
        assertFalse(bare.showsBare("a", 5_500))
        assertTrue(bare.showsBare("a", 5_000 + BARE_SETTLE_MS))
    }

    @Test
    fun composingTheSameFrameAgainKeepsTheWaitDone() {
        // The screen composes often (the progress, the title): only a change counts.
        val bare = BarePage()
        bare.composed("a", covered = false, layout = 0, nowMs = 0, atRest = still)
        bare.composed("a", covered = false, layout = 0, nowMs = 2_000, atRest = still)
        assertTrue(bare.showsBare("a", 2_000))
    }

    @Test
    fun anotherPageIsNotTheOneOnScreen() {
        val bare = BarePage()
        bare.composed("a", covered = false, layout = 0, nowMs = 0, atRest = still)
        assertFalse(bare.showsBare("b", 60_000))
        // A page that just came on screen waits like any other.
        bare.composed("b", covered = false, layout = 0, nowMs = 60_000, atRest = still)
        assertFalse(bare.showsBare("b", 60_000))
    }

    @Test
    fun aPageTheFingerIsMovingIsNotBare() {
        var swiped = 0f
        val bare = BarePage()
        bare.composed("a", covered = false, layout = 0, nowMs = 0, atRest = { swiped == 0f })
        swiped = 12f
        assertFalse(bare.showsBare("a", 60_000))
        swiped = 0f
        assertTrue(bare.showsBare("a", 60_000))
    }

    @Test
    fun nothingIsBareOnceTheScreenWent() {
        val bare = BarePage()
        bare.composed("a", covered = false, layout = 0, nowMs = 0, atRest = still)
        bare.left()
        assertFalse(bare.showsBare("a", 60_000))
    }

    @Test
    fun nothingIsBareBeforeTheScreenSaidAnything() {
        assertFalse(BarePage().showsBare("a", 60_000))
    }

    // MARK: - What the view allows

    private fun copyable(
        bare: Boolean = true,
        sameWindow: Boolean = true,
        shown: Boolean = true,
        hardwareDrawn: Boolean = true,
        besideShown: Boolean = false,
        left: Int = 0,
        top: Int = 120,
        width: Int = 1080,
        height: Int = 2000,
    ) = canCopyPicture(
        bare = bare,
        sameWindow = sameWindow,
        shown = shown,
        hardwareDrawn = hardwareDrawn,
        besideShown = besideShown,
        left = left,
        top = top,
        width = width,
        height = height,
        windowWidth = 1080,
        windowHeight = 2400,
    )

    @Test
    fun aBarePageWholeInItsWindowIsCopied() {
        assertTrue(copyable())
        // Right to the window's edges is still inside it.
        assertTrue(copyable(top = 400, height = 2000))
    }

    @Test
    fun anythingInTheWayDrawsInstead() {
        assertFalse("something of the browser over the page", copyable(bare = false))
        assertFalse("a view in another window", copyable(sameWindow = false))
        assertFalse("off screen, in the background or under the shade", copyable(shown = false))
        assertFalse("drawn in software, not into the window", copyable(hardwareDrawn = false))
        assertFalse("the pull-to-refresh circle over it", copyable(besideShown = true))
    }

    @Test
    fun aViewNotWholeInTheWindowDrawsInstead() {
        assertFalse("past the right edge", copyable(left = 1))
        assertFalse("past the bottom", copyable(top = 401))
        assertFalse("above the top", copyable(top = -1))
        assertFalse("left of the window", copyable(left = -1080))
        assertFalse("not laid out", copyable(width = 0))
        assertFalse("not laid out", copyable(height = 0))
    }

    // MARK: - Pictures that arrive late

    @Test
    fun theNewestPictureAskedForIsKept() {
        assertTrue(keepsArrivingPicture(ticket = 3, latestTicket = 3, flat = false, hasPicture = true))
    }

    @Test
    fun anOlderCopyNeverReplacesANewerPicture() {
        // Asked for 2, then 3 (a copy or a drawing): 2 arriving late is dropped.
        assertFalse(keepsArrivingPicture(ticket = 2, latestTicket = 3, flat = false, hasPicture = true))
        assertFalse(keepsArrivingPicture(ticket = 2, latestTicket = 3, flat = false, hasPicture = false))
    }

    @Test
    fun aBlankCopyKeepsThePictureThePageHas() {
        assertFalse(keepsArrivingPicture(ticket = 1, latestTicket = 1, flat = true, hasPicture = true))
        // With nothing better to show, a blank still counts, as a drawn one does.
        assertTrue(keepsArrivingPicture(ticket = 1, latestTicket = 1, flat = true, hasPicture = false))
    }
}
