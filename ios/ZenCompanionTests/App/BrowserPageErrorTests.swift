import XCTest

@testable import ZenCompanion

final class BrowserPageErrorTests: XCTestCase {
    func testLoadFailuresMapToTheirPanel() {
        let cases: [(Int, BrowserPageError)] = [
            (NSURLErrorNotConnectedToInternet, .offline),
            (NSURLErrorDataNotAllowed, .offline),
            (NSURLErrorInternationalRoamingOff, .offline),
            (NSURLErrorCannotFindHost, .hostNotFound),
            (NSURLErrorDNSLookupFailed, .hostNotFound),
            (NSURLErrorTimedOut, .notResponding),
            (NSURLErrorCannotConnectToHost, .notResponding),
            (NSURLErrorNetworkConnectionLost, .notResponding),
            (NSURLErrorSecureConnectionFailed, .insecure),
            (NSURLErrorServerCertificateHasBadDate, .insecure),
            (NSURLErrorServerCertificateUntrusted, .insecure),
            (NSURLErrorServerCertificateHasUnknownRoot, .insecure),
            (NSURLErrorServerCertificateNotYetValid, .insecure),
        ]
        for (code, expected) in cases {
            XCTAssertEqual(BrowserPageError.forLoadFailure(domain: NSURLErrorDomain, code: code), expected, "\(code)")
        }
    }

    func testUpgradedLoadsWithoutHTTPSShowTheirOwnPanel() {
        for code in [
            NSURLErrorTimedOut,
            NSURLErrorCannotConnectToHost,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorSecureConnectionFailed,
        ] {
            XCTAssertEqual(
                BrowserPageError.forUpgradedLoadFailure(domain: NSURLErrorDomain, code: code),
                .httpsUnavailable,
                "\(code)"
            )
        }
    }

    func testUpgradedLoadsKeepTheUsualPanelForEverythingElse() {
        let cases: [(Int, BrowserPageError?)] = [
            (NSURLErrorNotConnectedToInternet, .offline),
            (NSURLErrorCannotFindHost, .hostNotFound),
            (NSURLErrorServerCertificateUntrusted, .insecure),
            (NSURLErrorCancelled, nil),
        ]
        for (code, expected) in cases {
            XCTAssertEqual(
                BrowserPageError.forUpgradedLoadFailure(domain: NSURLErrorDomain, code: code),
                expected,
                "\(code)"
            )
        }
    }

    func testCancelledAndInterruptedLoadsShowNoPanel() {
        XCTAssertNil(BrowserPageError.forLoadFailure(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        XCTAssertNil(BrowserPageError.forLoadFailure(domain: NSURLErrorDomain, code: NSURLErrorUnsupportedURL))
        // WebKit's "frame load interrupted": a download or an app link ended the navigation.
        XCTAssertNil(BrowserPageError.forLoadFailure(domain: "WebKitErrorDomain", code: 102))
    }

    func testGoBackShowsThePageUnderneathWhenTheLoadNeverReplacedIt() {
        let old = URL(string: "https://previous.example")
        let failed = URL(string: "https://expired.example")
        XCTAssertEqual(BrowserPageError.exit(currentURL: old, failedURL: failed, canGoBack: true), .reveal)
        XCTAssertEqual(BrowserPageError.exit(currentURL: failed, failedURL: failed, canGoBack: true), .goBack)
        XCTAssertEqual(BrowserPageError.exit(currentURL: failed, failedURL: failed, canGoBack: false), .dismiss)
        XCTAssertEqual(BrowserPageError.exit(currentURL: nil, failedURL: failed, canGoBack: false), .dismiss)
    }

    func testAPageEndedAwayFromTheAppReloadsOnReturn() {
        XCTAssertEqual(
            BrowserPageError.processEnded(appActive: false, lastAutomaticReloadAt: nil, pageFinishedAt: 0, now: 100),
            .reloadOnReturn
        )
        // No panel waits for the reader even right after an automatic reload.
        XCTAssertEqual(
            BrowserPageError.processEnded(appActive: false, lastAutomaticReloadAt: 98, pageFinishedAt: 0, now: 100),
            .reloadOnReturn
        )
    }

    func testAPageEndedInTheOpenAppReloadsAtOnce() {
        XCTAssertEqual(
            BrowserPageError.processEnded(appActive: true, lastAutomaticReloadAt: nil, pageFinishedAt: 50, now: 100),
            .reloadNow
        )
    }

    func testAPageEndedRightAfterItsAutomaticReloadShowsThePanel() {
        // Within the window, even though the reload finished.
        XCTAssertEqual(
            BrowserPageError.processEnded(appActive: true, lastAutomaticReloadAt: 100, pageFinishedAt: 103, now: 109),
            .showPanel
        )
        // After the window, but the reload never finished.
        XCTAssertEqual(
            BrowserPageError.processEnded(appActive: true, lastAutomaticReloadAt: 100, pageFinishedAt: 90, now: 140),
            .showPanel
        )
    }

    func testALaterEndReloadsAgain() {
        XCTAssertEqual(
            BrowserPageError.processEnded(appActive: true, lastAutomaticReloadAt: 100, pageFinishedAt: 103, now: 110),
            .reloadNow
        )
        XCTAssertEqual(
            BrowserPageError.processEnded(appActive: true, lastAutomaticReloadAt: 100, pageFinishedAt: 103, now: 3_600),
            .reloadNow
        )
    }
}
