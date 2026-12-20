import Foundation

/// Why the quick browser shows a panel instead of the page. Same cases as
/// the Android `BrowserPageError`.
enum BrowserPageError: Equatable {
    case offline
    case hostNotFound
    case notResponding
    case insecure
    /// HTTPS-only mode upgraded the address and the site has no HTTPS.
    case httpsUnavailable
    case crashed

    /// The panel for a load that failed before the page appeared, or nil when
    /// the failure needs none: a cancelled load, or a download or app link
    /// that ended the navigation (WebKit's "frame load interrupted").
    static func forLoadFailure(domain: String, code: Int) -> BrowserPageError? {
        guard domain == NSURLErrorDomain else { return nil }
        switch code {
        case NSURLErrorNotConnectedToInternet,
             NSURLErrorDataNotAllowed,
             NSURLErrorInternationalRoamingOff:
            return .offline
        case NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed:
            return .hostNotFound
        case NSURLErrorTimedOut,
             NSURLErrorCannotConnectToHost,
             NSURLErrorNetworkConnectionLost:
            return .notResponding
        case NSURLErrorSecureConnectionFailed,
             NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid:
            return .insecure
        default:
            return nil
        }
    }

    /// As `forLoadFailure`, for an address HTTPS-only mode upgraded: a site
    /// that doesn't answer on HTTPS, or fails the handshake, has none. A
    /// missing host, no network and a bad certificate read as they always do.
    static func forUpgradedLoadFailure(domain: String, code: Int) -> BrowserPageError? {
        guard domain == NSURLErrorDomain else { return nil }
        switch code {
        case NSURLErrorTimedOut,
             NSURLErrorCannotConnectToHost,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorSecureConnectionFailed:
            return .httpsUnavailable
        default:
            return forLoadFailure(domain: domain, code: code)
        }
    }

    /// What "Go back" on the panel does.
    enum Exit: Equatable {
        /// The failed load never replaced the page underneath: show it again.
        case reveal
        case goBack
        /// Nothing to go back to: close the browser.
        case dismiss
    }

    static func exit(currentURL: URL?, failedURL: URL?, canGoBack: Bool) -> Exit {
        if currentURL != nil, !PageTitle.sameDocument(currentURL, failedURL) {
            return .reveal
        }
        return canGoBack ? .goBack : .dismiss
    }

    /// What the page on screen does when its web content process ends.
    /// Same rule as the Android `pageProcessEnd`.
    enum ProcessEnd: Equatable {
        case reloadNow
        /// Away from the app, iOS reclaims the memory: a reload in the
        /// background would only be ended again, so it waits for the return.
        case reloadOnReturn
        /// It ended again right after its automatic reload: the page itself
        /// is the problem, and reloading once more would loop.
        case showPanel
    }

    /// How long after an automatic reload starts another end still counts
    /// as the same page failing.
    static let processEndLoopWindow: TimeInterval = 10

    /// [lastAutomaticReloadAt] is when this page last reloaded by itself after
    /// an end, [pageFinishedAt] when a document last finished loading in it,
    /// both on the same clock as [now].
    static func processEnded(
        appActive: Bool,
        lastAutomaticReloadAt: TimeInterval?,
        pageFinishedAt: TimeInterval,
        now: TimeInterval
    ) -> ProcessEnd {
        guard appActive else { return .reloadOnReturn }
        if let reload = lastAutomaticReloadAt,
           now - reload < processEndLoopWindow || pageFinishedAt < reload {
            return .showPanel
        }
        return .reloadNow
    }
}
