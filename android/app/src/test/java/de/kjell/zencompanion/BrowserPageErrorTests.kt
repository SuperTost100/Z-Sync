package de.kjell.zencompanion

import android.webkit.WebViewClient
import de.kjell.zencompanion.ui.screens.BrowserErrorExit
import de.kjell.zencompanion.ui.screens.BrowserPageError
import de.kjell.zencompanion.ui.screens.PageProcessEnd
import de.kjell.zencompanion.ui.screens.browserErrorExit
import de.kjell.zencompanion.ui.screens.isPageCertificateError
import de.kjell.zencompanion.ui.screens.pageErrorFor
import de.kjell.zencompanion.ui.screens.pageProcessEnd
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BrowserPageErrorTests {
    @Test
    fun aLookupFailureIsOfflineOnlyWithoutANetwork() {
        // WebView reports both as ERR_NAME_NOT_RESOLVED (checked on the emulator).
        val lookup = WebViewClient.ERROR_HOST_LOOKUP
        assertEquals(BrowserPageError.HOST_NOT_FOUND, pageErrorFor(lookup, "net::ERR_NAME_NOT_RESOLVED", isOnline = true))
        assertEquals(BrowserPageError.OFFLINE, pageErrorFor(lookup, "net::ERR_NAME_NOT_RESOLVED", isOnline = false))
    }

    @Test
    fun connectionFailuresMapToNotRespondingOrOffline() {
        for (code in listOf(WebViewClient.ERROR_CONNECT, WebViewClient.ERROR_TIMEOUT)) {
            assertEquals(BrowserPageError.NOT_RESPONDING, pageErrorFor(code, null, isOnline = true))
            assertEquals(BrowserPageError.OFFLINE, pageErrorFor(code, null, isOnline = false))
        }
        assertEquals(
            BrowserPageError.OFFLINE,
            pageErrorFor(WebViewClient.ERROR_UNKNOWN, "net::ERR_INTERNET_DISCONNECTED", isOnline = true),
        )
    }

    @Test
    fun aFailedHandshakeIsInsecure() {
        assertEquals(BrowserPageError.INSECURE, pageErrorFor(WebViewClient.ERROR_FAILED_SSL_HANDSHAKE, null, isOnline = true))
    }

    @Test
    fun anUpgradedLoadWithoutHttpsHasItsOwnPanel() {
        for (code in listOf(
            WebViewClient.ERROR_CONNECT,
            WebViewClient.ERROR_TIMEOUT,
            WebViewClient.ERROR_FAILED_SSL_HANDSHAKE,
        )) {
            assertEquals(
                BrowserPageError.HTTPS_UNAVAILABLE,
                pageErrorFor(code, null, isOnline = true, upgraded = true),
            )
        }
    }

    @Test
    fun anUpgradedLoadKeepsTheUsualPanelForEverythingElse() {
        val lookup = WebViewClient.ERROR_HOST_LOOKUP
        assertEquals(
            BrowserPageError.HOST_NOT_FOUND,
            pageErrorFor(lookup, "net::ERR_NAME_NOT_RESOLVED", isOnline = true, upgraded = true),
        )
        assertEquals(
            BrowserPageError.OFFLINE,
            pageErrorFor(WebViewClient.ERROR_CONNECT, null, isOnline = false, upgraded = true),
        )
        assertEquals(
            BrowserPageError.OFFLINE,
            pageErrorFor(WebViewClient.ERROR_UNKNOWN, "net::ERR_INTERNET_DISCONNECTED", isOnline = true, upgraded = true),
        )
        assertNull(pageErrorFor(WebViewClient.ERROR_FILE_NOT_FOUND, null, isOnline = true, upgraded = true))
    }

    @Test
    fun otherFailuresKeepWebViewsOwnPage() {
        assertNull(pageErrorFor(WebViewClient.ERROR_UNSUPPORTED_SCHEME, null, isOnline = true))
        assertNull(pageErrorFor(WebViewClient.ERROR_FILE_NOT_FOUND, null, isOnline = false))
    }

    @Test
    fun onlyThePagesOwnCertificateErrorShowsThePanel() {
        val page = "https://expired.badssl.com/"
        assertTrue(isPageCertificateError(page, listOf("https://example.com/", page)))
        assertTrue(isPageCertificateError("https://expired.badssl.com", listOf(page)))
        assertFalse(isPageCertificateError("https://cdn.example/img.png", listOf(page, null)))
    }

    @Test
    fun goBackShowsThePageUnderneathWhenTheLoadNeverReplacedIt() {
        // A cancelled certificate error leaves the WebView on the previous page.
        val failed = "https://expired.badssl.com/"
        assertEquals(BrowserErrorExit.REVEAL, browserErrorExit("https://example.com/", failed, canGoBack = true))
        assertEquals(BrowserErrorExit.GO_BACK, browserErrorExit(failed, failed, canGoBack = true))
        assertEquals(BrowserErrorExit.DISMISS, browserErrorExit(failed, failed, canGoBack = false))
        assertEquals(BrowserErrorExit.DISMISS, browserErrorExit(null, failed, canGoBack = false))
    }

    @Test
    fun aPageEndedAwayFromTheAppReloadsOnReturn() {
        assertEquals(PageProcessEnd.RELOAD_ON_RETURN, pageProcessEnd(false, null, pageFinishedAt = 0, now = 100_000))
        // No panel waits for the reader even right after an automatic reload.
        assertEquals(PageProcessEnd.RELOAD_ON_RETURN, pageProcessEnd(false, 98_000, pageFinishedAt = 0, now = 100_000))
    }

    @Test
    fun aPageEndedInTheOpenAppReloadsAtOnce() {
        assertEquals(PageProcessEnd.RELOAD_NOW, pageProcessEnd(true, null, pageFinishedAt = 50_000, now = 100_000))
    }

    @Test
    fun aPageEndedRightAfterItsAutomaticReloadShowsThePanel() {
        // Within the window, even though the reload finished.
        assertEquals(PageProcessEnd.SHOW_PANEL, pageProcessEnd(true, 100_000, pageFinishedAt = 103_000, now = 109_999))
        // After the window, but the reload never finished.
        assertEquals(PageProcessEnd.SHOW_PANEL, pageProcessEnd(true, 100_000, pageFinishedAt = 90_000, now = 140_000))
    }

    @Test
    fun aLaterEndReloadsAgain() {
        assertEquals(PageProcessEnd.RELOAD_NOW, pageProcessEnd(true, 100_000, pageFinishedAt = 103_000, now = 110_000))
        assertEquals(PageProcessEnd.RELOAD_NOW, pageProcessEnd(true, 100_000, pageFinishedAt = 103_000, now = 3_600_000))
    }
}
