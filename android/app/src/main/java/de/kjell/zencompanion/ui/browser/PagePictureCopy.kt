package de.kjell.zencompanion.ui.browser

/**
 * How long the page must have shown with nothing of the browser over it before
 * its picture is copied off the screen. What just went away (the menu, a
 * banner, the bar tucking in) still slides or fades out over the page for a
 * moment after the screen says it is gone; the longest of these ends well
 * within this.
 */
internal const val BARE_SETTLE_MS = 1_000L

/**
 * The screen's word on the page it shows, from the frame it composed last.
 *
 * A page's picture can be copied off the screen ([android.view.PixelCopy])
 * instead of drawn again, but the copy is whatever the window shows there: a
 * banner, the menu or the overview over the page would end up in it. So the
 * copy is only made while the screen has shown the page alone, at rest, for
 * [BARE_SETTLE_MS]. Main thread only.
 */
internal class BarePage {
    private var pageId: String? = null
    private var covered = true
    private var layout: Any? = null
    private var since = 0L
    private var atRest: () -> Boolean = { false }

    /**
     * The screen composed [pageId]. [covered]: something of the browser lies
     * over it. [layout]: what moves the page or the bar's edge next to it; a
     * change means they are moving for a moment, so the wait starts again.
     * [atRest] is asked when a picture is wanted, for what moves with the
     * finger between frames.
     */
    fun composed(pageId: String, covered: Boolean, layout: Any, nowMs: Long, atRest: () -> Boolean) {
        if (pageId != this.pageId || covered != this.covered || layout != this.layout) since = nowMs
        this.pageId = pageId
        this.covered = covered
        this.layout = layout
        this.atRest = atRest
    }

    /** The screen went: it shows no page any more. */
    fun left() {
        pageId = null
        atRest = { false }
    }

    /** Whether the window shows [pageId] alone, and has for a while. */
    fun showsBare(pageId: String, nowMs: Long): Boolean =
        pageId == this.pageId && !covered && nowMs - since >= BARE_SETTLE_MS && atRest()
}

/**
 * Whether the window's pixels where a WebView sits are a picture of its page.
 * The screen must say nothing of the browser covers it ([bare]); the view must
 * be in the window being copied ([sameWindow]), on screen in a window in front
 * ([shown]), drawn by
 * the GPU into that window ([hardwareDrawn]) and whole inside it, with nothing
 * of its own layout over it, such as the pull-to-refresh circle
 * ([besideShown]). Anything else is drawn the slow way, which sees only the
 * page.
 */
internal fun canCopyPicture(
    bare: Boolean,
    sameWindow: Boolean,
    shown: Boolean,
    hardwareDrawn: Boolean,
    besideShown: Boolean,
    left: Int,
    top: Int,
    width: Int,
    height: Int,
    windowWidth: Int,
    windowHeight: Int,
): Boolean =
    bare && sameWindow && shown && hardwareDrawn && !besideShown &&
        width > 0 && height > 0 &&
        left >= 0 && top >= 0 &&
        left + width <= windowWidth && top + height <= windowHeight

/**
 * Whether a copied picture that arrives a moment after it was asked for is
 * kept. Only the newest picture asked for counts ([ticket] against
 * [latestTicket]), so an older copy never replaces a newer picture; and, as
 * with a drawn one, a blank picture never replaces one the page already has.
 */
internal fun keepsArrivingPicture(ticket: Int, latestTicket: Int, flat: Boolean, hasPicture: Boolean): Boolean =
    ticket == latestTicket && !(flat && hasPicture)
