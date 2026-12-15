import XCTest

@testable import ZenCompanion

@MainActor
final class SettingsModelTests: XCTestCase {
    private func makeModel(_ preferences: FakePreferences) -> SettingsModel {
        SettingsModel(
            searchEngine: FakeSettingsSearchEngine(),
            preferences: preferences,
            signerOut: FakeSignerOut()
        )
    }

    // MARK: - Launch destination

    func testLaunchDestinationIsTheTabSwitcherByDefaultAndPersists() {
        let prefs = FakePreferences()
        let model = makeModel(prefs)
        XCTAssertEqual(model.launchDestination, .tabs)

        model.launchDestination = .lastTab

        XCTAssertEqual(prefs.string(PreferenceKeys.launchDestination, scope: .standard), "last_tab")
        XCTAssertEqual(makeModel(prefs).launchDestination, .lastTab)
    }

    func testOldOpenIntoSearchChoiceReadsAsNewSearch() {
        let on = FakePreferences()
        on.setBool(true, PreferenceKeys.openIntoSearch, scope: .standard)
        XCTAssertEqual(makeModel(on).launchDestination, .search)

        let off = FakePreferences()
        off.setBool(false, PreferenceKeys.openIntoSearch, scope: .standard)
        XCTAssertEqual(makeModel(off).launchDestination, .tabs)
    }

    func testAStoredLaunchDestinationWinsOverTheOldKey() {
        let prefs = FakePreferences()
        prefs.setBool(true, PreferenceKeys.openIntoSearch, scope: .standard)
        prefs.setString(LaunchDestination.spaces.rawValue, PreferenceKeys.launchDestination, scope: .standard)

        XCTAssertEqual(makeModel(prefs).launchDestination, .spaces)
    }

    func testChoosingADestinationDropsTheOldKey() {
        let prefs = FakePreferences()
        prefs.setBool(true, PreferenceKeys.openIntoSearch, scope: .standard)
        let model = makeModel(prefs)

        model.launchDestination = .tabs

        XCTAssertFalse(prefs.hasObject(PreferenceKeys.openIntoSearch, scope: .standard))
    }

    // MARK: - New search after

    func testNewSearchAfterIsNeverByDefaultAndPersists() {
        let prefs = FakePreferences()
        let model = makeModel(prefs)
        XCTAssertEqual(model.newSearchAfter, .never)

        model.newSearchAfter = .oneHour

        XCTAssertEqual(prefs.string(PreferenceKeys.newSearchAfter, scope: .standard), "1_hour")
        XCTAssertEqual(makeModel(prefs).newSearchAfter, .oneHour)
    }

    func testAnUnknownNewSearchAfterValueReadsAsNever() {
        let prefs = FakePreferences()
        prefs.setString("2_hours", PreferenceKeys.newSearchAfter, scope: .standard)

        XCTAssertEqual(makeModel(prefs).newSearchAfter, .never)
    }

    func testTheTimeAwayIsCountedFromTheLastLeave() {
        let prefs = FakePreferences()
        let left = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertNil(NewSearchAfter.timeAway(in: prefs, now: left), "never left: unknown")

        NewSearchAfter.noteLeft(at: left, in: prefs)

        XCTAssertEqual(NewSearchAfter.timeAway(in: prefs, now: left.addingTimeInterval(90)), 90)
        XCTAssertEqual(NewSearchAfter.timeAway(in: prefs, now: left.addingTimeInterval(-30)), -30)
    }

    // MARK: - Spaces full screen

    func testSpacesFullScreenIsOffByDefaultAndPersists() {
        let prefs = FakePreferences()
        let model = makeModel(prefs)
        XCTAssertFalse(model.spacesFullScreen)

        model.spacesFullScreen = true

        XCTAssertTrue(prefs.bool(PreferenceKeys.spacesFullScreen, scope: .standard))
        XCTAssertTrue(makeModel(prefs).spacesFullScreen)
    }

    func testSpacesFullScreenCanBeTurnedOffAgain() {
        let prefs = FakePreferences()
        prefs.setBool(true, PreferenceKeys.spacesFullScreen, scope: .standard)
        let model = makeModel(prefs)
        XCTAssertTrue(model.spacesFullScreen)

        model.spacesFullScreen = false

        XCTAssertFalse(prefs.bool(PreferenceKeys.spacesFullScreen, scope: .standard))
        XCTAssertFalse(makeModel(prefs).spacesFullScreen)
    }

    // MARK: - Browser controls mode

    func testControlsModeIsStandardByDefaultAndPersists() {
        let prefs = FakePreferences()
        let model = makeModel(prefs)
        XCTAssertEqual(model.browserControlsMode, .standard)

        model.browserControlsMode = .minimal

        XCTAssertEqual(prefs.string(PreferenceKeys.browserControlsMode, scope: .standard), "minimal")
        XCTAssertEqual(makeModel(prefs).browserControlsMode, .minimal)
    }

    func testOldMinimalModeSwitchReadsAsMinimal() {
        let prefs = FakePreferences()
        prefs.setBool(true, "browserMinimalMode", scope: .standard)

        XCTAssertEqual(makeModel(prefs).browserControlsMode, .minimal)
    }

    func testOldMinimalModeOffReadsAsStandard() {
        let prefs = FakePreferences()
        prefs.setBool(false, "browserMinimalMode", scope: .standard)

        XCTAssertEqual(makeModel(prefs).browserControlsMode, .standard)
    }

    func testStoredControlsModeWinsOverTheOldSwitch() {
        let prefs = FakePreferences()
        prefs.setBool(true, "browserMinimalMode", scope: .standard)
        prefs.setString(
            BrowserControlsMode.standard.rawValue,
            PreferenceKeys.browserControlsMode,
            scope: .standard
        )

        XCTAssertEqual(makeModel(prefs).browserControlsMode, .standard)
    }

    // MARK: - Tab layout

    func testTabLayoutIsTheAppSwitcherByDefaultAndPersists() {
        let prefs = FakePreferences()
        let model = makeModel(prefs)
        XCTAssertEqual(model.tabLayout, .appSwitcher)

        model.tabLayout = .grid

        XCTAssertEqual(prefs.string(PreferenceKeys.tabLayout, scope: .standard), "grid")
        XCTAssertEqual(makeModel(prefs).tabLayout, .grid)
    }

    // MARK: - Page zoom

    func testPageZoomIsFullSizeByDefaultAndPersists() {
        let prefs = FakePreferences()
        let model = makeModel(prefs)
        XCTAssertEqual(model.pageZoom, 100)

        model.pageZoom = 150

        XCTAssertEqual(prefs.string(PreferenceKeys.pageZoom, scope: .standard), "150")
        XCTAssertEqual(makeModel(prefs).pageZoom, 150)
    }

    func testAnUnknownPageZoomReadsAsFullSize() {
        let prefs = FakePreferences()
        prefs.setString("42", PreferenceKeys.pageZoom, scope: .standard)

        XCTAssertEqual(makeModel(prefs).pageZoom, 100)
    }

    // MARK: - Desktop site and link previews

    func testRequestDesktopSiteIsOffByDefaultAndPersists() {
        let prefs = FakePreferences()
        let model = makeModel(prefs)
        XCTAssertFalse(model.requestDesktopSite)

        model.requestDesktopSite = true

        XCTAssertTrue(prefs.bool(PreferenceKeys.requestDesktopSite, scope: .standard))
        XCTAssertTrue(makeModel(prefs).requestDesktopSite)
    }

    func testLinkPreviewsAreOnByDefaultAndPersistOff() {
        let on = FakePreferences()
        XCTAssertTrue(makeModel(on).linkPreviews)

        let prefs = FakePreferences()
        let model = makeModel(prefs)
        model.linkPreviews = false

        XCTAssertFalse(prefs.bool(PreferenceKeys.linkPreviews, scope: .standard))
        XCTAssertFalse(makeModel(prefs).linkPreviews)
    }

    // MARK: - Open space links

    func testOpenSpaceLinksAreOffByDefaultAndPersistToBothStores() {
        let prefs = FakePreferences()
        let model = makeModel(prefs)
        XCTAssertFalse(model.openSpaceLinksExternally)

        model.openSpaceLinksExternally = true

        XCTAssertTrue(prefs.bool(PreferenceKeys.openSpaceLinksExternally, scope: .appGroup))
        XCTAssertTrue(prefs.bool(PreferenceKeys.openSpaceLinksExternally, scope: .standard))
        XCTAssertTrue(makeModel(prefs).openSpaceLinksExternally)
    }

    func testOldGlobalExternalBrowserChoiceMigratesToSpaceLinks() {
        let on = FakePreferences()
        on.setBool(true, "always_open_links_externally", scope: .standard)
        XCTAssertTrue(makeModel(on).openSpaceLinksExternally)

        let off = FakePreferences()
        off.setBool(false, "always_open_links_externally", scope: .standard)
        XCTAssertFalse(makeModel(off).openSpaceLinksExternally)
    }

    func testNewSpaceLinkChoiceWinsOverTheOldKey() {
        let prefs = FakePreferences()
        prefs.setBool(true, "always_open_links_externally", scope: .standard)
        prefs.setBool(false, PreferenceKeys.openSpaceLinksExternally, scope: .standard)

        XCTAssertFalse(makeModel(prefs).openSpaceLinksExternally)
    }

    // MARK: - Signed-out access
    func testSignedOutHidesTheRowsThatNeedAnAccount() {
        let access = SettingsAccess(isSignedIn: false)

        XCTAssertFalse(access.showsAccountEmail)
        XCTAssertFalse(access.showsSignOut)
        XCTAssertFalse(access.showsSaveKind)
        XCTAssertFalse(access.showsEssentialsColumns)
        XCTAssertFalse(access.showsLaunchDestinationSpaces)
    }

    func testSignedInShowsTheAccountRows() {
        let access = SettingsAccess(isSignedIn: true)

        XCTAssertTrue(access.showsAccountEmail)
        XCTAssertTrue(access.showsSignOut)
        XCTAssertTrue(access.showsSaveKind)
        XCTAssertTrue(access.showsEssentialsColumns)
        XCTAssertTrue(access.showsLaunchDestinationSpaces)
    }
}

/// The one decision behind "New search after": every choice, every edge.
final class NewSearchAfterTests: XCTestCase {
    private func opens(
        _ setting: NewSearchAfter,
        away: TimeInterval?,
        coldStartOpens: LaunchDestination? = nil,
        blockers: Set<NewSearchBlocker> = []
    ) -> Bool {
        NewSearchAfter.opensSearch(after: setting, away: away, coldStartOpens: coldStartOpens, blockers: blockers)
    }

    func testNeverOpensNothing() {
        XCTAssertFalse(opens(.never, away: 0))
        XCTAssertFalse(opens(.never, away: 365 * 24 * 3600))
        XCTAssertFalse(opens(.never, away: nil))
        XCTAssertFalse(opens(.never, away: 24 * 3600, coldStartOpens: .tabs))
    }

    func testFiveMinutesNeedsMoreThanFiveMinutes() {
        XCTAssertFalse(opens(.fiveMinutes, away: 0))
        XCTAssertFalse(opens(.fiveMinutes, away: 4 * 60 + 59))
        XCTAssertFalse(opens(.fiveMinutes, away: 5 * 60), "exactly five minutes is not more")
        XCTAssertTrue(opens(.fiveMinutes, away: 5 * 60 + 0.001))
        XCTAssertTrue(opens(.fiveMinutes, away: 3 * 3600))
    }

    func testOneHourNeedsMoreThanAnHour() {
        XCTAssertFalse(opens(.oneHour, away: 5 * 60 + 1))
        XCTAssertFalse(opens(.oneHour, away: 3600))
        XCTAssertTrue(opens(.oneHour, away: 3600 + 0.001))
        XCTAssertTrue(opens(.oneHour, away: 2 * 24 * 3600))
    }

    func testAlwaysOpensOnEveryReturn() {
        XCTAssertTrue(opens(.always, away: 0))
        XCTAssertTrue(opens(.always, away: 1))
        XCTAssertTrue(opens(.always, away: 3 * 3600))
        XCTAssertTrue(opens(.always, away: nil, coldStartOpens: .tabs), "a cold start with no record")
    }

    func testAClockMovedBackIsNotLongEnough() {
        XCTAssertFalse(opens(.fiveMinutes, away: -1))
        XCTAssertFalse(opens(.oneHour, away: -2 * 3600))
    }

    func testAnUnknownTimeAwayIsNotLongEnough() {
        XCTAssertFalse(opens(.fiveMinutes, away: nil, coldStartOpens: .tabs))
        XCTAssertFalse(opens(.oneHour, away: nil, coldStartOpens: .lastTab))
    }

    func testEachBlockerKeepsTheScreen() {
        for blocker in NewSearchBlocker.allCases {
            XCTAssertFalse(opens(.always, away: 3600, blockers: [blocker]), "\(blocker)")
            XCTAssertFalse(opens(.fiveMinutes, away: 3600, blockers: [blocker]), "\(blocker)")
        }
        XCTAssertFalse(opens(.always, away: 3600, blockers: [.media, .sheet]))
    }

    func testALinkThatBroughtTheAppBackOpensNoSearch() {
        XCTAssertFalse(opens(.oneHour, away: 5 * 3600, blockers: [.openedForPage]))
    }

    func testAColdStartIntoANewSearchOpensOnlyThatOne() {
        XCTAssertFalse(opens(.always, away: 3600, coldStartOpens: .search))
        XCTAssertFalse(opens(.fiveMinutes, away: 3600, coldStartOpens: .search))
    }

    func testAColdStartAfterLongEnoughOpensASearchOverAnyOtherChoice() {
        for destination in [LaunchDestination.tabs, .lastTab, .spaces] {
            XCTAssertTrue(opens(.fiveMinutes, away: 600, coldStartOpens: destination), "\(destination)")
            XCTAssertFalse(opens(.fiveMinutes, away: 60, coldStartOpens: destination), "\(destination)")
        }
    }
}

@MainActor
private final class FakeSettingsSearchEngine: SearchEngineProviding {
    nonisolated init() {}

    var current: ZenCompanion.SearchEngine = .duckDuckGo
    var custom: [ZenCompanion.SearchEngine] = []
}

@MainActor
private final class FakeSignerOut: SessionSigningOut {
    nonisolated init() {}

    private(set) var signOutCount = 0

    func signOut() { signOutCount += 1 }
}
