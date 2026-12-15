import Foundation
import Observation

/// Which settings belong to a signed-in account. Signed out, the rows that
/// only describe synced spaces and tabs stay hidden; browsing and layout
/// choices that work without an account stay where they are.
struct SettingsAccess: Equatable {
    let isSignedIn: Bool

    /// The account row shows the email; signed out it shows a sign-in row.
    var showsAccountEmail: Bool { isSignedIn }
    var showsSignOut: Bool { isSignedIn }
    /// "Save shared tabs as" writes into a synced space.
    var showsSaveKind: Bool { isSignedIn }
    /// Essentials per row shapes the synced start page.
    var showsEssentialsColumns: Bool { isSignedIn }
    /// Without an account there are no spaces to open into.
    var showsLaunchDestinationSpaces: Bool { isSignedIn }
}

/// When "Force dark mode" darkens pages: always, or only while the device
/// itself is dark. `.always` by default.
enum ForceDarkSchedule: String, CaseIterable, Identifiable, Equatable {
    case always
    case whenDeviceDark = "device_dark"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .always: return "Always"
        case .whenDeviceDark: return "When device is dark"
        }
    }

    /// Standard defaults; a missing or unknown value means `.always`.
    @MainActor
    static func stored(in preferences: PreferencesStoring) -> ForceDarkSchedule {
        preferences.string(PreferenceKeys.forceDarkSchedule, scope: .standard)
            .flatMap(ForceDarkSchedule.init(rawValue:)) ?? .always
    }
}

/// How the browser's controls are laid out: the standard two bottom bars, or
/// only the lower dock with the rest of the controls moved into the page menu.
/// Replaces the old minimal-mode switch.
enum BrowserControlsMode: String, CaseIterable, Identifiable, Equatable {
    case standard
    case minimal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return String(localized: "settings.controls.standard")
        case .minimal: return String(localized: "settings.controls.minimal")
        }
    }

    /// Standard defaults. The old minimal-mode switch, when on, reads as
    /// `.minimal`; its key is only read here, never written again.
    @MainActor
    static func stored(in preferences: PreferencesStoring) -> BrowserControlsMode {
        if let raw = preferences.string(PreferenceKeys.browserControlsMode, scope: .standard),
           let mode = BrowserControlsMode(rawValue: raw) {
            return mode
        }
        return preferences.bool("browserMinimalMode", scope: .standard) ? .minimal : .standard
    }
}

/// How the open tabs are arranged in the switcher. App switcher or grid, and
/// the overview reads it.
enum TabLayout: String, CaseIterable, Identifiable, Equatable {
    case appSwitcher = "app_switcher"
    case grid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appSwitcher: return String(localized: "settings.tab_layout.app_switcher")
        case .grid: return String(localized: "settings.tab_layout.grid")
        }
    }

    /// App switcher default; a missing or unknown value reads as that.
    @MainActor
    static func stored(in preferences: PreferencesStoring) -> TabLayout {
        preferences.string(PreferenceKeys.tabLayout, scope: .standard)
            .flatMap(TabLayout.init(rawValue:)) ?? .appSwitcher
    }
}

/// What a cold start shows: a new search tab, the open pages' overview
/// (default), the page used last, or the spaces. Read once per process by
/// `BrowserModel`.
enum LaunchDestination: String, CaseIterable, Identifiable, Equatable {
    case search
    case tabs
    case lastTab = "last_tab"
    case spaces

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: return String(localized: "settings.launch_destination.search")
        case .tabs: return String(localized: "settings.launch_destination.tab_switcher")
        case .lastTab: return String(localized: "settings.launch_destination.last_tab")
        case .spaces: return String(localized: "settings.launch_destination.spaces")
        }
    }

    /// Standard defaults; an older "Open into search" choice reads as
    /// `.search`, and a missing or unknown value as `.tabs`.
    @MainActor
    static func stored(in preferences: PreferencesStoring) -> LaunchDestination {
        if let raw = preferences.string(PreferenceKeys.launchDestination, scope: .standard),
           let value = LaunchDestination(rawValue: raw) {
            return value
        }
        if preferences.bool(PreferenceKeys.openIntoSearch, scope: .standard) {
            return .search
        }
        return .tabs
    }
    /// Saves the choice; the older "Open into search" key is folded into it.
    @MainActor
    func store(in preferences: PreferencesStoring) {
        preferences.setString(rawValue, PreferenceKeys.launchDestination, scope: .standard)
        preferences.remove(PreferenceKeys.openIntoSearch, scope: .standard)
    }
}

/// "New search after": once the app was away this long, coming back opens a
/// new page with its search, as the dock's plus does, instead of what was on
/// screen or what "Open app to" says. `.never` by default, which changes
/// nothing.
enum NewSearchAfter: String, CaseIterable, Identifiable, Equatable {
    case never
    case fiveMinutes = "5_minutes"
    case oneHour = "1_hour"
    case always

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: return String(localized: "settings.new_search_after.never")
        case .fiveMinutes: return String(localized: "settings.new_search_after.five_minutes")
        case .oneHour: return String(localized: "settings.new_search_after.one_hour")
        case .always: return String(localized: "settings.new_search_after.always")
        }
    }

    /// The line under the row, for the choice it shows.
    var caption: LocalizedStringResource {
        switch self {
        case .never: return "settings.new_search_after.never.caption"
        case .fiveMinutes: return "settings.new_search_after.five_minutes.caption"
        case .oneHour: return "settings.new_search_after.one_hour.caption"
        case .always: return "settings.new_search_after.always.caption"
        }
    }

    /// How long the app must have been away; nil for `.never` and `.always`.
    var threshold: TimeInterval? {
        switch self {
        case .fiveMinutes: return 5 * 60
        case .oneHour: return 60 * 60
        case .never, .always: return nil
        }
    }

    /// Standard defaults; a missing or unknown value reads as `.never`.
    @MainActor
    static func stored(in preferences: PreferencesStoring) -> NewSearchAfter {
        preferences.string(PreferenceKeys.newSearchAfter, scope: .standard)
            .flatMap(NewSearchAfter.init(rawValue:)) ?? .never
    }

    @MainActor
    func store(in preferences: PreferencesStoring) {
        preferences.setString(rawValue, PreferenceKeys.newSearchAfter, scope: .standard)
    }

    /// When the app last went to the background. Kept on disk, so a cold
    /// start after the system ended the app knows how long it was away.
    @MainActor
    static func noteLeft(at date: Date, in preferences: PreferencesStoring) {
        preferences.setString(String(date.timeIntervalSince1970), PreferenceKeys.leftAppAt, scope: .standard)
    }

    /// The time since the app last went to the background; nil when it never
    /// did, as on the first start.
    @MainActor
    static func timeAway(in preferences: PreferencesStoring, now: Date) -> TimeInterval? {
        guard let raw = preferences.string(PreferenceKeys.leftAppAt, scope: .standard),
              let left = TimeInterval(raw) else { return nil }
        return now.timeIntervalSince1970 - left
    }

    /// Whether the app, coming back, opens a new search.
    ///
    /// - Parameters:
    ///   - away: how long the app was in the background. Nil when unknown;
    ///     below zero when the clock was moved back while it was away, which
    ///     counts as not long enough.
    ///   - coldStartOpens: what "Open app to" opens on a cold start; nil on a
    ///     return to an app that kept running.
    ///   - blockers: what is on screen or brought the app back. Any of them
    ///     leaves the screen as it is.
    static func opensSearch(
        after setting: NewSearchAfter,
        away: TimeInterval?,
        coldStartOpens: LaunchDestination?,
        blockers: Set<NewSearchBlocker>
    ) -> Bool {
        guard setting != .never, blockers.isEmpty else { return false }
        // The launch opens a new search of its own: one is enough.
        if coldStartOpens == .search { return false }
        guard let threshold = setting.threshold else { return true }
        guard let away, away >= 0 else { return false }
        return away > threshold
    }
}

/// What keeps "New search after" from opening a new search on a return.
enum NewSearchBlocker: CaseIterable {
    /// A link, a shortcut or a sent tab brought the app back with a page.
    case openedForPage
    /// Sound or video plays, also in Picture in Picture, or a video is full
    /// screen.
    case media
    /// A sheet is up (Settings, the sign-in, a share sheet), or a preview
    /// card floats over the spaces.
    case sheet
    /// The page asks something: a site's dialog, a permission, a download.
    case dialog
    case findBar
    case reader
    /// The private page on screen is locked.
    case privateLock
    /// The onboarding is up.
    case onboarding
    /// The page on screen is already an empty new page with its search.
    case searchOpen
}

/// Preferences state owner for `SettingsSheet`: persistence for the browsing,
/// layout and sync choices plus the sign-out intent. The view keeps only
/// presentation state (confirmation dialog visibility).
@MainActor
@Observable
final class SettingsModel {
    var selectedSearchEngine: SearchEngine {
        didSet { searchEngine.current = selectedSearchEngine }
    }

    /// User-defined engines, kept in sync with the injected provider.
    private(set) var customSearchEngines: [SearchEngine]

    /// Everything the picker and management UI shows: built-ins, then customs.
    var availableSearchEngines: [SearchEngine] { SearchEngines.builtIn + customSearchEngines }

    /// Links opened from the synced spaces drawer go to the default browser
    /// instead of the built-in one. Off by default. Written to both stores so
    /// the spaces drawer and the app read the same choice.
    var openSpaceLinksExternally: Bool {
        didSet {
            preferences.setBool(openSpaceLinksExternally, PreferenceKeys.openSpaceLinksExternally, scope: .appGroup)
            preferences.setBool(openSpaceLinksExternally, PreferenceKeys.openSpaceLinksExternally, scope: .standard)
        }
    }

    /// A tab tapped inside a space floats as a preview card over the spaces
    /// instead of opening in the browser. Off by default; read by the spaces
    /// screen.
    var peekSpaceTabs: Bool {
        didSet { preferences.setBool(peekSpaceTabs, PreferenceKeys.peekSpaceTabs, scope: .standard) }
    }

    /// How shared/in-app tabs are saved: pinned (default) or normal. Written
    /// to both stores so the Share Extension reads the same choice.
    var saveKind: SaveKind {
        didSet {
            guard saveKind != oldValue else { return }
            preferences.setString(saveKind.rawValue, PreferenceKeys.saveKind, scope: .appGroup)
            preferences.setString(saveKind.rawValue, PreferenceKeys.saveKind, scope: .standard)
        }
    }

    /// The Custom bookmarks (kept on the phone): their own page and a place
    /// to save to. On by default. Stored in the App Group (and the standard
    /// defaults) through `BookmarksSaving`, so the Share Extension agrees.
    var bookmarksCustomEnabled: Bool {
        didSet {
            guard bookmarksCustomEnabled != oldValue else { return }
            persistBookmarkSwitch(.local, bookmarksCustomEnabled)
        }
    }

    /// The Zen (Firefox Sync) bookmarks: off by default, and only effective
    /// while signed in. The switch is kept on sign-out.
    var bookmarksZenEnabled: Bool {
        didSet {
            guard bookmarksZenEnabled != oldValue else { return }
            persistBookmarkSwitch(.zen, bookmarksZenEnabled)
        }
    }

    /// The Zen bookmarks page lists only the Bookmarks Toolbar's contents and
    /// hides the Bookmarks Menu and the other roots. Off by default.
    var bookmarksZenToolbarOnly: Bool {
        didSet {
            guard bookmarksZenToolbarOnly != oldValue else { return }
            preferences.setBool(bookmarksZenToolbarOnly, BookmarksSaving.zenToolbarOnlyKey, scope: .appGroup)
            preferences.setBool(bookmarksZenToolbarOnly, BookmarksSaving.zenToolbarOnlyKey, scope: .standard)
            BookmarksSaving.notifyChanged()
        }
    }

    private func persistBookmarkSwitch(_ source: BookmarksSource, _ enabled: Bool) {
        let key = source == .local ? BookmarksSaving.customEnabledKey : BookmarksSaving.zenEnabledKey
        preferences.setBool(enabled, key, scope: .appGroup)
        preferences.setBool(enabled, key, scope: .standard)
        // Open bookmark pages and the browser's own bookmark state follow at once.
        BookmarksSaving.notifyChanged()
    }

    /// What a cold start shows. `.tabs` by default; read by `BrowserModel`
    /// once per process launch. The old "Open into search" toggle is folded
    /// into this on first read.
    var launchDestination: LaunchDestination {
        didSet {
            guard launchDestination != oldValue else { return }
            launchDestination.store(in: preferences)
        }
    }

    /// Once the app was away this long, coming back opens a new search.
    /// `.never` by default; read by `BrowserModel` on a cold start and by the
    /// home screen on every return.
    var newSearchAfter: NewSearchAfter {
        didSet {
            guard newSearchAfter != oldValue else { return }
            newSearchAfter.store(in: preferences)
        }
    }

    /// A tapped link to an app's site opens that app at once (iOS's own
    /// universal links), unless this is on: then the link stays in the
    /// browser and a known app is offered. Off by default; read by
    /// `MiniBrowserModel`.
    var askBeforeOpeningApps: Bool {
        didSet { preferences.setBool(askBeforeOpeningApps, PreferenceKeys.askBeforeOpeningApps, scope: .standard) }
    }

    /// A page on `http://` is loaded over `https://` instead, and a site with
    /// no HTTPS is only opened after the reader says so. Off by default; read
    /// by `MiniBrowserModel`.
    var httpsOnly: Bool {
        didSet { preferences.setBool(httpsOnly, PreferenceKeys.httpsOnly, scope: .standard) }
    }

    /// How long an open page stays once it was last used. A month by default;
    /// read by `OpenPagesStore`.
    var keptPageLifetime: KeptPageLifetime {
        didSet { keptPageLifetime.store(in: preferences) }
    }

    /// Show every page in the mini-browser dark, unless it has a dark look of
    /// its own. Off by default; read by `MiniBrowserModel`.
    var forceDark: Bool {
        didSet { preferences.setBool(forceDark, PreferenceKeys.forceDark, scope: .standard) }
    }

    /// Whether "Force dark mode" darkens always or only while the device is
    /// dark. `.always` by default; read by `MiniBrowserModel`.
    var forceDarkSchedule: ForceDarkSchedule {
        didSet {
            guard forceDarkSchedule != oldValue else { return }
            preferences.setString(forceDarkSchedule.rawValue, PreferenceKeys.forceDarkSchedule, scope: .standard)
        }
    }

    /// How many essentials sit on one grid row: adaptive (default) or a fixed
    /// 1–5. Read by `BrowserModel` for the start-page grid.
    var essentialsColumns: EssentialsColumns {
        didSet {
            guard essentialsColumns != oldValue else { return }
            preferences.setString(essentialsColumns.rawValue, PreferenceKeys.essentialsColumns, scope: .appGroup)
            preferences.setString(essentialsColumns.rawValue, PreferenceKeys.essentialsColumns, scope: .standard)
        }
    }

    /// The spaces open the whole width, with a handle on their left edge back
    /// to the browser. Off by default; read by the browser screen.
    var spacesFullScreen: Bool {
        didSet { preferences.setBool(spacesFullScreen, PreferenceKeys.spacesFullScreen, scope: .standard) }
    }

    /// The browser's controls: the standard two bottom bars (default) or only
    /// the lower dock. Read by the browser screen.
    var browserControlsMode: BrowserControlsMode {
        didSet {
            guard browserControlsMode != oldValue else { return }
            preferences.setString(browserControlsMode.rawValue, PreferenceKeys.browserControlsMode, scope: .standard)
        }
    }

    /// How open tabs are arranged in the switcher. App switcher by default;
    /// the overview reads it when it opens.
    var tabLayout: TabLayout {
        didSet {
            guard tabLayout != oldValue else { return }
            preferences.setString(tabLayout.rawValue, PreferenceKeys.tabLayout, scope: .standard)
        }
    }

    /// The zoom every site loads at, as a percentage. 100% by default.
    var pageZoom: Int {
        didSet {
            guard pageZoom != oldValue else { return }
            preferences.setString(String(pageZoom), PreferenceKeys.pageZoom, scope: .standard)
        }
    }

    /// Every site loads its desktop version. Off by default.
    var requestDesktopSite: Bool {
        didSet { preferences.setBool(requestDesktopSite, PreferenceKeys.requestDesktopSite, scope: .standard) }
    }

    /// A long press on a link previews the page. On by default.
    var linkPreviews: Bool {
        didSet { preferences.setBool(linkPreviews, PreferenceKeys.linkPreviews, scope: .standard) }
    }

    /// The language pages are translated into. The empty string is the phone's
    /// own language, which is what a new install starts with.
    var translationTargetLanguage: String {
        didSet {
            guard translationTargetLanguage != oldValue else { return }
            preferences.setString(
                translationTargetLanguage,
                PreferenceKeys.translationTargetLanguage,
                scope: .standard
            )
        }
    }

    /// Pages are translated as they load, without a tap unless a site says
    /// "Always translate". Off by default; read by `MiniBrowserModel`.
    var translatePagesAutomatically: Bool {
        didSet {
            guard translatePagesAutomatically != oldValue else { return }
            preferences.setBool(
                translatePagesAutomatically,
                PreferenceKeys.translationAuto,
                scope: .standard
            )
        }
    }

    private let searchEngine: SearchEngineProviding
    private let preferences: PreferencesStoring
    private let signerOut: SessionSigningOut

    @MainActor
    init(
        searchEngine: SearchEngineProviding = AppServices.searchEngine,
        preferences: PreferencesStoring = AppServices.preferences,
        signerOut: SessionSigningOut = AppServices.sessionSignerOut
    ) {
        self.searchEngine = searchEngine
        self.preferences = preferences
        self.signerOut = signerOut
        self.selectedSearchEngine = searchEngine.current
        self.customSearchEngines = searchEngine.custom
        self.openSpaceLinksExternally = Self.storedOpenSpaceLinks(in: preferences)
        self.saveKind = Self.loadSaveKind(preferences)
        self.bookmarksCustomEnabled = Self.loadBookmarkSwitch(.local, preferences)
        self.bookmarksZenEnabled = Self.loadBookmarkSwitch(.zen, preferences)
        self.bookmarksZenToolbarOnly = preferences.hasObject(BookmarksSaving.zenToolbarOnlyKey, scope: .appGroup)
            ? preferences.bool(BookmarksSaving.zenToolbarOnlyKey, scope: .appGroup)
            : preferences.bool(BookmarksSaving.zenToolbarOnlyKey, scope: .standard)
        self.peekSpaceTabs = preferences.bool(PreferenceKeys.peekSpaceTabs, scope: .standard)
        self.launchDestination = LaunchDestination.stored(in: preferences)
        self.newSearchAfter = NewSearchAfter.stored(in: preferences)
        self.askBeforeOpeningApps = preferences.bool(PreferenceKeys.askBeforeOpeningApps, scope: .standard)
        self.httpsOnly = preferences.bool(PreferenceKeys.httpsOnly, scope: .standard)
        self.keptPageLifetime = KeptPageLifetime.stored(in: preferences)
        self.forceDark = preferences.bool(PreferenceKeys.forceDark, scope: .standard)
        self.forceDarkSchedule = ForceDarkSchedule.stored(in: preferences)
        self.essentialsColumns = Self.loadEssentialsColumns(preferences)
        self.spacesFullScreen = preferences.bool(PreferenceKeys.spacesFullScreen, scope: .standard)
        self.browserControlsMode = BrowserControlsMode.stored(in: preferences)
        self.tabLayout = TabLayout.stored(in: preferences)
        self.pageZoom = Self.loadPageZoom(preferences)
        self.requestDesktopSite = preferences.bool(PreferenceKeys.requestDesktopSite, scope: .standard)
        self.linkPreviews = LinkPreviewsSetting.enabled(in: preferences)
        self.translationTargetLanguage =
            preferences.string(PreferenceKeys.translationTargetLanguage, scope: .standard) ?? ""
        self.translatePagesAutomatically =
            preferences.bool(PreferenceKeys.translationAuto, scope: .standard)
    }

    /// The zoom levels the menu offers, in percent.
    static let pageZoomLevels = [50, 75, 85, 100, 115, 125, 150, 175, 200]

    /// Standard defaults; a stored level that is no longer offered reads as 100%.
    private static func loadPageZoom(_ preferences: PreferencesStoring) -> Int {
        guard let raw = preferences.string(PreferenceKeys.pageZoom, scope: .standard),
              let value = Int(raw),
              pageZoomLevels.contains(value) else {
            return 100
        }
        return value
    }

    /// AppGroup first, standard fallback, off by default. Missing in both
    /// stores, the old global "Open tabs in default browser" value carries
    /// over so nobody loses the behaviour. Shared with the spaces drawer,
    /// which reads it without the settings sheet ever being opened.
    static func storedOpenSpaceLinks(in preferences: PreferencesStoring) -> Bool {
        let key = PreferenceKeys.openSpaceLinksExternally
        if preferences.hasObject(key, scope: .appGroup) {
            return preferences.bool(key, scope: .appGroup)
        }
        if preferences.hasObject(key, scope: .standard) {
            return preferences.bool(key, scope: .standard)
        }
        let legacyKey = "always_open_links_externally"
        if preferences.hasObject(legacyKey, scope: .appGroup) {
            return preferences.bool(legacyKey, scope: .appGroup)
        }
        return preferences.bool(legacyKey, scope: .standard)
    }

    /// AppGroup first, standard defaults fallback, `.automatic` default.
    private static func loadEssentialsColumns(_ preferences: PreferencesStoring) -> EssentialsColumns {
        let key = PreferenceKeys.essentialsColumns
        if let raw = preferences.string(key, scope: .appGroup), let value = EssentialsColumns(rawValue: raw) {
            return value
        }
        if let raw = preferences.string(key, scope: .standard), let value = EssentialsColumns(rawValue: raw) {
            return value
        }
        return .automatic
    }

    /// AppGroup first, standard defaults fallback, `.pinned` default.
    private static func loadSaveKind(_ preferences: PreferencesStoring) -> SaveKind {
        let key = PreferenceKeys.saveKind
        if let raw = preferences.string(key, scope: .appGroup), let value = SaveKind(rawValue: raw) {
            return value
        }
        if let raw = preferences.string(key, scope: .standard), let value = SaveKind(rawValue: raw) {
            return value
        }
        return .pinned
    }

    /// AppGroup first, standard defaults fallback. Without either, the old
    /// single source choice seeds the switch: a stored `zen` turns Zen on and
    /// Custom off; otherwise Custom is on and Zen off.
    private static func loadBookmarkSwitch(_ source: BookmarksSource, _ preferences: PreferencesStoring) -> Bool {
        let key = source == .local ? BookmarksSaving.customEnabledKey : BookmarksSaving.zenEnabledKey
        if preferences.hasObject(key, scope: .appGroup) { return preferences.bool(key, scope: .appGroup) }
        if preferences.hasObject(key, scope: .standard) { return preferences.bool(key, scope: .standard) }
        let legacy = preferences.string(PreferenceKeys.bookmarksSource, scope: .appGroup)
            ?? preferences.string(PreferenceKeys.bookmarksSource, scope: .standard)
        let legacyZen = legacy == BookmarksSource.zen.rawValue
        return source == .local ? !legacyZen : legacyZen
    }

    /// Validates and appends a custom engine, selecting it on success.
    /// Returns nil on success, otherwise the reason the draft was rejected.
    @discardableResult
    func addCustomSearchEngine(name: String, template: String) -> SearchEngineValidation? {
        if let error = SearchEngineTemplate.validate(name: name, template: template) {
            return error
        }
        let engine = SearchEngine(
            id: UUID().uuidString,
            displayName: name.trimmingCharacters(in: .whitespacesAndNewlines),
            template: template.trimmingCharacters(in: .whitespacesAndNewlines),
            isBuiltIn: false
        )
        customSearchEngines.append(engine)
        searchEngine.custom = customSearchEngines
        selectedSearchEngine = engine
        return nil
    }

    /// Removes a custom engine. If it was selected, the choice falls back to
    /// DuckDuckGo. Built-ins are ignored.
    func deleteCustomSearchEngine(_ engine: SearchEngine) {
        guard !engine.isBuiltIn else { return }
        customSearchEngines.removeAll { $0.id == engine.id }
        searchEngine.custom = customSearchEngines
        if selectedSearchEngine.id == engine.id {
            selectedSearchEngine = .duckDuckGo
        }
    }

    func signOut() {
        signerOut.signOut()
    }
}
