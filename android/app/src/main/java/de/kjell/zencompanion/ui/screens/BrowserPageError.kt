package de.kjell.zencompanion.ui.screens

import android.webkit.WebViewClient
import de.kjell.zencompanion.util.PageTitle

/** Why the quick browser shows a panel instead of the page. Same cases as the iOS `BrowserPageError`. */
enum class BrowserPageError { OFFLINE, HOST_NOT_FOUND, NOT_RESPONDING, INSECURE, HTTPS_UNAVAILABLE, CRASHED }

/**
 * The panel for a main-frame load that failed, or null when the failure
 * needs none. WebView reports a lookup failure the same way whether the
 * network is down or the host doesn't exist, so [isOnline] and Chromium's
 * error name in [description] tell them apart.
 */
internal fun pageErrorFor(
    errorCode: Int,
    description: String?,
    isOnline: Boolean,
    upgraded: Boolean = false,
): BrowserPageError? {
    if (description?.contains(INTERNET_DISCONNECTED) == true) return BrowserPageError.OFFLINE
    // A site that doesn't answer on HTTPS, or fails the handshake, has none.
    // A missing host and no network read as they always do.
    if (upgraded && isOnline && errorCode in NO_HTTPS_ERRORS) return BrowserPageError.HTTPS_UNAVAILABLE
    return when (errorCode) {
        WebViewClient.ERROR_HOST_LOOKUP ->
            if (isOnline) BrowserPageError.HOST_NOT_FOUND else BrowserPageError.OFFLINE
        WebViewClient.ERROR_CONNECT, WebViewClient.ERROR_TIMEOUT ->
            if (isOnline) BrowserPageError.NOT_RESPONDING else BrowserPageError.OFFLINE
        WebViewClient.ERROR_FAILED_SSL_HANDSHAKE -> BrowserPageError.INSECURE
        else -> null
    }
}

/**
 * True when a certificate error belongs to the page itself rather than an
 * image or script on it. [pageUrls] are the addresses the main frame is on
 * or loading.
 */
internal fun isPageCertificateError(errorUrl: String?, pageUrls: List<String?>): Boolean =
    pageUrls.any { it != null && (it == errorUrl || PageTitle.sameDocument(it, errorUrl)) }

/** What "Go back" on the panel does. */
enum class BrowserErrorExit {
    /** The failed load never replaced the page underneath: show it again. */
    REVEAL,
    GO_BACK,

    /** Nothing to go back to: close the browser. */
    DISMISS,
}

internal fun browserErrorExit(currentUrl: String?, failedUrl: String?, canGoBack: Boolean): BrowserErrorExit = when {
    !currentUrl.isNullOrEmpty() && currentUrl != failedUrl && !PageTitle.sameDocument(currentUrl, failedUrl) ->
        BrowserErrorExit.REVEAL
    canGoBack -> BrowserErrorExit.GO_BACK
    else -> BrowserErrorExit.DISMISS
}

/** What the page on screen does when its renderer ends. Same rule as the iOS `BrowserPageError.processEnded`. */
enum class PageProcessEnd {
    RELOAD_NOW,

    /**
     * Out of sight, the system reclaims the memory: a reload in the
     * background would only be ended again, so it waits for the return.
     */
    RELOAD_ON_RETURN,

    /** It ended again right after its automatic reload: the page itself is the problem, and reloading once more would loop. */
    SHOW_PANEL,
}

/** How long after an automatic reload starts another end still counts as the same page failing. */
internal const val PROCESS_END_LOOP_WINDOW_MS = 10_000L

/**
 * [lastAutomaticReloadAt] is when this page last reloaded by itself after an
 * end, [pageFinishedAt] when a document last finished loading in it, both on
 * the same clock as [now].
 */
internal fun pageProcessEnd(
    appInFront: Boolean,
    lastAutomaticReloadAt: Long?,
    pageFinishedAt: Long,
    now: Long,
): PageProcessEnd = when {
    !appInFront -> PageProcessEnd.RELOAD_ON_RETURN
    lastAutomaticReloadAt != null &&
        (now - lastAutomaticReloadAt < PROCESS_END_LOOP_WINDOW_MS || pageFinishedAt < lastAutomaticReloadAt) ->
        PageProcessEnd.SHOW_PANEL
    else -> PageProcessEnd.RELOAD_NOW
}

private const val INTERNET_DISCONNECTED = "ERR_INTERNET_DISCONNECTED"

private val NO_HTTPS_ERRORS = setOf(
    WebViewClient.ERROR_CONNECT,
    WebViewClient.ERROR_TIMEOUT,
    WebViewClient.ERROR_FAILED_SSL_HANDSHAKE,
)
