import Foundation
import Network
import Observation
import UIKit
import WebKit

/// What the quick browser can block. Each has its own switch.
enum BlockCategory: String, CaseIterable, Sendable {
    case ads
    case trackers
    case cookieBanners = "cookie_banners"
}

/// What the app does with a cookie banner it finds by itself.
enum CookieBannerMode: String, CaseIterable, Identifiable, Sendable {
    /// Answer "Reject all", as the switch did before the choice existed.
    case decline
    /// Answer "Accept all".
    case accept
    /// Leave the banner to the reader.
    case off

    var id: String { rawValue }
}

/// Answers the `confirm()` a page raises for the choice the app just clicked.
/// A click the app made is followed by the page's own confirmation within a
/// few seconds; anything later, or with handling off, is the reader's dialog.
enum CookieBannerConfirm {
    static let window: TimeInterval = 5

    static func shouldAnswer(mode: CookieBannerMode, clickedAt: Date?, now: Date) -> Bool {
        guard mode != .off, let clickedAt else { return false }
        let elapsed = now.timeIntervalSince(clickedAt)
        return elapsed >= 0 && elapsed <= window
    }
}

/// The key a site's own switches are stored under: the host without `www.`.
func blockingSiteKey(_ host: String) -> String {
    var key = host.lowercased()
    while key.hasSuffix(".") { key.removeLast() }
    if key.hasPrefix("www.") { key.removeFirst(4) }
    return key
}

/// The three switches in Settings, and the sites where one of them is turned
/// off from the browser menu. A site can only turn off what Settings has on.
struct ContentBlockingSettings: Equatable, Sendable {
    var ads = true
    var trackers = true
    var cookieBannerMode: CookieBannerMode = .decline
    /// Hides the page elements EasyList names, not just the requests: the
    /// empty boxes ads leave behind. Follows the ads switch.
    var cosmetic = true
    var offForSites: [BlockCategory: Set<String>] = [:]

    func isOn(_ category: BlockCategory) -> Bool {
        switch category {
        case .ads: return ads
        case .trackers: return trackers
        case .cookieBanners: return cookieBannerMode != .off
        }
    }

    /// On in Settings and not turned off for the site of `host`.
    func isOn(_ category: BlockCategory, host: String?) -> Bool {
        guard isOn(category) else { return false }
        guard let host else { return true }
        return !(offForSites[category] ?? []).contains(blockingSiteKey(host))
    }

    func with(_ category: BlockCategory, on: Bool) -> ContentBlockingSettings {
        var copy = self
        switch category {
        case .ads: copy.ads = on
        case .trackers: copy.trackers = on
        case .cookieBanners: copy.cookieBannerMode = on ? .decline : .off
        }
        return copy
    }

    func withCookieBannerMode(_ mode: CookieBannerMode) -> ContentBlockingSettings {
        var copy = self
        copy.cookieBannerMode = mode
        return copy
    }

    func withCosmetic(on: Bool) -> ContentBlockingSettings {
        var copy = self
        copy.cosmetic = on
        return copy
    }

    func withSite(_ category: BlockCategory, host: String, on: Bool) -> ContentBlockingSettings {
        var copy = self
        let site = blockingSiteKey(host)
        var sites = copy.offForSites[category] ?? []
        if on { sites.remove(site) } else { sites.insert(site) }
        copy.offForSites[category] = sites
        return copy
    }

    var cookieBannerSitesOff: Set<String> { offForSites[.cookieBanners] ?? [] }
}

/// One filter list, as shipped in the app and as downloaded. The table is a
/// plain array, so adding a list is one line.
struct FilterList: Hashable, Sendable {
    /// Stable key for the downloaded file and the saved validators.
    let id: String
    let url: URL
    /// The copy in the app bundle, without `.txt`; nil for a list that only
    /// ever comes from the network, and is used once it arrived.
    let assetName: String?
    let category: BlockCategory

    /// The download in Application Support, next to the bundled one.
    var fileName: String { "\(id).txt" }

    /// True for a list that has no copy in the app.
    var isRuntimeOnly: Bool { assetName == nil }

    static let easylist = FilterList(
        id: "easylist",
        url: URL(string: "https://easylist.to/easylist/easylist.txt")!,
        assetName: "easylist",
        category: .ads
    )

    static let easyprivacy = FilterList(
        id: "easyprivacy",
        url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!,
        assetName: "easyprivacy",
        category: .trackers
    )

    /// Peter Lowe's list and HaGeZi's light list are fetched only, never
    /// shipped: their licenses don't allow a bundled copy here (see
    /// `docs/content-blocking-lists.md`). Both are ad lists.
    static let peterLowe = FilterList(
        id: "peterlowe",
        url: URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&mimetype=plaintext")!,
        assetName: nil,
        category: .ads
    )

    static let hageziLight = FilterList(
        id: "hagezi-light",
        url: URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/light.txt")!,
        assetName: nil,
        category: .ads
    )

    static let all: [FilterList] = [.easylist, .easyprivacy, .peterLowe, .hageziLight]
}

/// When to download fresh lists, and which downloads to trust.
enum FilterListUpdates {
    /// Checked once a day. A list that hasn't changed costs one small request
    /// ("only if changed"), answered with 304 and no body.
    static let interval: TimeInterval = 24 * 60 * 60
    /// On a cellular or Low Data Mode connection a list is checked only once
    /// it is this old: a changed list costs megabytes, and a week-old copy
    /// still blocks nearly everything a fresh one does.
    static let expensiveNetworkAge: TimeInterval = 7 * 24 * 60 * 60
    /// Well above the real lists, so a broken server can't fill the phone.
    static let maxBytes = 16 * 1024 * 1024
    /// The smallest real list (Peter Lowe's) has about 3,500 rules, the biggest
    /// tens of thousands; far fewer means a bad download.
    static let minRules = 1_000

    /// A clock set back (or a date in the future) counts as due.
    static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval || lastCheck > now
    }

    /// Whether a list may download over a cellular or Low Data Mode
    /// connection: never checked, checked a week ago or more, or after the
    /// clock moved back.
    static func allowsExpensiveNetwork(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= expensiveNetworkAge || lastCheck > now
    }

    /// Whether a due list is fetched now: on a cellular or Low Data Mode
    /// connection only once it is old enough for that.
    static func mayDownload(lastCheck: Date?, now: Date, expensiveNetwork: Bool) -> Bool {
        isDue(lastCheck: lastCheck, now: now)
            && (!expensiveNetwork || allowsExpensiveNetwork(lastCheck: lastCheck, now: now))
    }

    /// What one answer means for the list: a 304 keeps the file, a 200 brings
    /// a new text, and anything else (or a 200 without a body) is retried next
    /// time. Each list is decided alone.
    static func outcome(status: Int, text: String?, etag: String?, lastModified: String?) -> FilterListDownload {
        if status == 304 { return .notModified }
        guard status == 200, let text else { return .failed }
        return .downloaded(text: text, validators: FilterListValidators(etag: etag, lastModified: lastModified))
    }

    /// The parsed list, or nil when the download isn't a usable filter list.
    static func accept(_ text: String) -> BlockList? {
        guard text.hasPrefix("[Adblock") else { return nil }
        let list = BlockList.parse(text)
        return list.ruleCount >= minRules ? list : nil
    }

    /// The copy to use when both parse: the downloaded one only when it is at
    /// least as new as the bundled one, so a newer list that came with an app
    /// update isn't held back by an older download. Versions are fixed-width
    /// timestamps (`202610242150`), so plain string order is newness; a version
    /// missing on either side keeps the download, as before.
    static func chooseList(bundled: BlockList?, downloaded: BlockList?) -> BlockList? {
        usesDownload(bundled: bundled, downloaded: downloaded) ? downloaded : bundled
    }

    /// Whether `chooseList` picks the downloaded copy: it parsed, and the
    /// bundled copy is missing or no newer than it.
    static func usesDownload(bundled: BlockList?, downloaded: BlockList?) -> Bool {
        guard let downloaded else { return false }
        guard let bundled else { return true }
        guard let bundledVersion = bundled.version, let downloadedVersion = downloaded.version else { return true }
        return downloadedVersion >= bundledVersion
    }
}

/// The page reports a control clicked by a script, which is how the app's own
/// banner handling answers a banner. A reader's tap never reaches this report,
/// so a `confirm()` that follows the app's choice can be answered without a
/// dialog while every other dialog stays the reader's.
enum CookieBannerClicks {
    static let handlerName = "zenCookieBannerClick"
}

/// Wraps the autoconsent bundle so it does nothing on the sites in `skip`.
/// The check uses the top page's host, which frames read from `ancestorOrigins`.
/// `mode` selects the banner answer: accept switches the bundle's auto action
/// to opt-in, and teaches its heuristic detector how to take that path.
func consentScriptSource(bundle: String, skip: Set<String>, mode: CookieBannerMode = .decline) -> String {
    let sites = skip.sorted()
        .map { "\"" + $0.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "") + "\"" }
        .joined(separator: ",")
    return """
    (function () {
      var skip = [\(sites)];
      var host = location.hostname;
      try {
        var a = location.ancestorOrigins;
        if (a && a.length) host = new URL(a[a.length - 1]).hostname;
      } catch (e) {}
      host = host.toLowerCase().replace(/^www\\./, '');
      if (skip.indexOf(host) !== -1) return;
      try {
        // A script click right after the reader's own tap or key belongs to
        // the reader (a page's button that clicks something else), so its
        // confirm stays theirs. Only clicks without any recent input count.
        var lastInput = 0;
        ['pointerdown', 'touchstart', 'mousedown', 'keydown'].forEach(function (t) {
          window.addEventListener(t, function (ev) {
            if (ev.isTrusted) lastInput = Date.now();
          }, true);
        });
        var nativeClick = HTMLElement.prototype.click;
        HTMLElement.prototype.click = function () {
          try {
            if (Date.now() - lastInput > 1500) {
              window.webkit.messageHandlers.\(CookieBannerClicks.handlerName).postMessage({ type: 'click' });
            }
          } catch (e) {}
          return nativeClick.apply(this, arguments);
        };
      } catch (e) {}
    \(acceptingSource(bundle, mode: mode))
    })();
    """
}

/// The bundle with its auto action on opt-in. Known CMPs already implement
/// opt-in; the heuristic detector only implements opt-out, so its own method
/// is replaced to click the button it classified as "accept". Should a later
/// bundle no longer contain those exact strings, it runs unchanged.
private func acceptingSource(_ bundle: String, mode: CookieBannerMode) -> String {
    guard mode == .accept else { return bundle }
    var source = bundle.replacingOccurrences(
        of: #"autoAction:"optOut",isMainWorld"#,
        with: #"autoAction:"optIn",isMainWorld"#
    )
    source = source.replacingOccurrences(
        of: #"optIn(){throw new Error("Not Implemented")}openCmp(){throw new Error("Not Implemented")}async test(){let e=this.getTargetButton()"#,
        with: #"optIn(){let e=this.popups[0],t=e&&e.buttons.find(function(i){return i.regexClassification==="accept"});return t?this.clickElement(t.element):Promise.resolve(!1)}openCmp(){throw new Error("Not Implemented")}async test(){let e=this.getTargetButton()"#
    )
    return source
}

/// A short, stable name for a list without a version line: twelve hex digits
/// of an FNV-1a hash of its rules. Unlike `hashValue` it is the same on every
/// launch, so the identifier saved in the preferences still names the list, and
/// a list whose rules changed gets a new one.
func filterListHash(_ text: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01b3
    }
    return String(String(hash, radix: 16).suffix(12))
}

/// What one web view should have: which compiled rule lists (by identifier,
/// so a daily refresh counts as a change), and which sites the cookie banner
/// script skips (nil: no script at all).
struct BlockingConfiguration: Equatable {
    var ruleLists: [String]
    var consentMode: CookieBannerMode = .decline
    var consentSkip: Set<String>?
}

/// The app's content blocker: the switches, the parsed lists and their
/// compiled WebKit rule lists. A launch uses the set published last time, so a
/// page opened in the first moments is protected and nothing compiles; only a
/// first run, or a launch without a usable set, loads the lists itself. New
/// lists download and compile while the app is in the background.
@MainActor
@Observable
final class ContentBlocker {
    static let shared = ContentBlocker()

    private(set) var settings = ContentBlockingSettings()

    @ObservationIgnored private var lists: [String: BlockList] = [:]
    /// One compiled rule list per filter list, by list id: a category can have
    /// several lists, and each is applied on its own.
    @ObservationIgnored private var ruleLists: [String: WKContentRuleList] = [:]
    /// The element-hiding rules compiled from the ad list, separate from the
    /// request rules so a failure in it never costs network blocking.
    @ObservationIgnored private var cosmeticRuleList: WKContentRuleList?
    @ObservationIgnored private var consentBundle: String?
    @ObservationIgnored private let preferences: PreferencesStoring
    @ObservationIgnored private var started = false
    @ObservationIgnored private var updating = false
    /// A list's text is on disk but its rules could not compile: the next
    /// daily check tries again even when the server sends no new copy (a 304).
    @ObservationIgnored private var needsCompile = false
    /// New lists are on disk but were not compiled yet: the update that
    /// downloaded them was stopped. The next one compiles them.
    @ObservationIgnored private var pendingLoad = false
    /// The lists read at launch. An update waits for it, so two loads never
    /// run at once and a stopped update can't hold back the launch's lists.
    @ObservationIgnored private var launchLoad: Task<Void, Never>?
    /// The update running while the app is in the background, if any.
    @ObservationIgnored private var backgroundUpdate: Task<Void, Never>?
    @ObservationIgnored private var backgroundObserver: NSObjectProtocol?
    /// Counts started loads. Only the newest one publishes, so an older load
    /// that finishes late cannot replace newer rules or clean them up.
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var foregroundObserver: NSObjectProtocol?

    init(preferences: PreferencesStoring = AppServices.preferences) {
        self.preferences = preferences
    }

    func start() {
        guard !started else { return }
        started = true
        settings = loadSettings()
        consentBundle = Bundle.main.url(forResource: "autoconsent", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        launchLoad = Task {
            // The lists compiled last time, at once: pages are protected from
            // the first moment.
            await restoreCompiledLists()
            // Newer files left by a stopped update wait for the next
            // background: compiling them now would hold up the launch.
            if await usePublishedLists() { return }
            await loadLists()
        }
        // Updates wait until the app leaves the screen. Compiling a changed
        // list holds the main thread for about a second, because WebKit parses
        // the rules there, and the downloads compete with the page the reader
        // just opened. Checked each time the app goes to the background,
        // throttled by the same daily interval.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateInBackground() }
        }
        // Back on screen: an update still running stops before its next
        // download or compile, and the next background picks it up.
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.backgroundUpdate?.cancel() }
        }
    }

    /// Runs the update under a background task, so iOS gives it time to
    /// finish once the app is off screen. When that time runs out the update
    /// stops; downloads already saved stay on disk.
    private func updateInBackground() {
        guard backgroundUpdate == nil else { return }
        var assertion = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard assertion != .invalid else { return }
            UIApplication.shared.endBackgroundTask(assertion)
            assertion = .invalid
        }
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Content blocking lists") { [weak self] in
            MainActor.assumeIsolated {
                self?.backgroundUpdate?.cancel()
                end()
            }
        }
        backgroundUpdate = Task {
            await updateIfDue()
            backgroundUpdate = nil
            end()
        }
    }

    /// Downloads what changed, at most once a day per list, and swaps in the
    /// new rules. The rules in use stay in place while the new ones compile.
    private func updateIfDue() async {
        guard !updating else { return }
        // Nothing to keep current while both list switches are off.
        guard settings.ads || settings.trackers else { return }
        let now = Date()
        let states = Self.stateStore().load()
        // Each list is decided alone: the one that failed is retried, the one
        // checked a minute ago waits for tomorrow.
        let due = FilterList.all.filter { FilterListUpdates.isDue(lastCheck: states[$0.id]?.checkedAt, now: now) }
        guard !due.isEmpty || pendingLoad else { return }
        updating = true
        defer { updating = false }
        await launchLoad?.value
        // On cellular or Low Data Mode only lists a week old are fetched. The
        // others aren't even read, so leaving the app there costs nothing.
        var expensive = false
        if !due.isEmpty { expensive = await Self.onExpensiveNetwork() }
        let fetching = due.filter {
            FilterListUpdates.mayDownload(lastCheck: states[$0.id]?.checkedAt, now: now, expensiveNetwork: expensive)
        }
        if !fetching.isEmpty {
            let result = await Self.download(fetching, states: states, now: now)
            Self.stateStore().save(result.states)
            // An unchanged list still needs a load when an earlier compile of
            // it failed: the text is on disk, so only compiling was left.
            if result.changed || needsCompile { pendingLoad = true }
        }
        // Stopped: the lists on disk compile the next time the app leaves. A
        // launch in between keeps the published set and finds them pending.
        guard pendingLoad, !Task.isCancelled else { return }
        if await loadLists() { pendingLoad = false }
    }

    /// The compiled lists last used, looked up by the identifier saved after
    /// they compiled. Looking up is quick; compiling is what takes a while.
    private func restoreCompiledLists() async {
        guard ruleLists.isEmpty, let store = WKContentRuleListStore.default() else { return }
        var restored: [String: WKContentRuleList] = [:]
        for list in FilterList.all {
            var identifier = preferences.string(Keys.compiled(list.id), scope: .standard)
            var fromLegacy = false
            if identifier == nil, Self.firstList(in: list.category)?.id == list.id {
                // Saved by a version that kept one identifier per category.
                identifier = preferences.string(Keys.legacyCompiled(list.category), scope: .standard)
                fromLegacy = true
            }
            guard let identifier, let ruleList = await store.lookUp(identifier) else { continue }
            restored[list.id] = ruleList
            // A load that finished meanwhile may have saved a newer one.
            if fromLegacy, preferences.string(Keys.compiled(list.id), scope: .standard) == nil {
                preferences.setString(identifier, Keys.compiled(list.id), scope: .standard)
            }
        }
        // `loadLists` may have finished first; its lists are newer.
        if ruleLists.isEmpty { ruleLists = restored }
        // Checked after the look-up: a load may publish while it runs.
        if let identifier = preferences.string(Keys.compiledCosmetic, scope: .standard),
           let ruleList = await store.lookUp(identifier),
           cosmeticRuleList == nil {
            cosmeticRuleList = ruleList
        }
    }

    func update(_ settings: ContentBlockingSettings) {
        self.settings = settings
        saveSettings(settings)
    }

    /// True when a resource the page loaded is on an active list. Used for the
    /// count on iOS, where WebKit doesn't report what it blocked.
    func blocks(_ url: URL, pageHost: String?) -> Bool {
        guard let host = url.host, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        return FilterList.all.contains { list in
            guard settings.isOn(list.category, host: pageHost) else { return false }
            return lists[list.id]?.blocks(requestHost: host, pageHost: pageHost) ?? false
        }
    }

    /// What a web view needs for a page on `host`; `original` turns blocking off.
    func configuration(host: String?, original: Bool) -> BlockingConfiguration {
        if original { return BlockingConfiguration(ruleLists: []) }
        var wanted = Self.wantedLists(
            host: host,
            settings: settings,
            compiled: ruleLists.mapValues(\.identifier)
        )
        // WebKit applies these in every frame and builds the stylesheet itself.
        // The element rules follow the ads switch and the site's own off switch.
        if settings.cosmetic, settings.isOn(.ads, host: host), let cosmetic = cosmeticRuleList {
            wanted.append(cosmetic.identifier)
        }
        let skip = settings.isOn(.cookieBanners) && consentBundle != nil ? settings.cookieBannerSitesOff : nil
        return BlockingConfiguration(
            ruleLists: wanted,
            consentMode: settings.cookieBannerMode,
            consentSkip: skip
        )
    }

    /// The compiled lists a page needs: every list whose category is on for
    /// the site, which can be more than one per category.
    static func wantedLists(
        host: String?,
        settings: ContentBlockingSettings,
        compiled: [String: String]
    ) -> [String] {
        FilterList.all
            .filter { settings.isOn($0.category, host: host) }
            .compactMap { compiled[$0.id] }
    }

    /// Puts a configuration on a web view's content controller. The caller
    /// adds its own scripts afterwards, because this clears them.
    func apply(_ configuration: BlockingConfiguration, to controller: WKUserContentController) {
        controller.removeAllContentRuleLists()
        for identifier in configuration.ruleLists {
            if let list = ruleList(identifier: identifier) { controller.add(list) }
        }
        controller.removeAllUserScripts()
        if let skip = configuration.consentSkip, let consentBundle {
            controller.addUserScript(WKUserScript(
                source: consentScriptSource(bundle: consentBundle, skip: skip, mode: configuration.consentMode),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false,
                in: .page
            ))
        }
    }

    /// A compiled list by its identifier: one of the filter lists, or the
    /// element-hiding list.
    private func ruleList(identifier: String) -> WKContentRuleList? {
        if let match = ruleLists.values.first(where: { $0.identifier == identifier }) { return match }
        return cosmeticRuleList?.identifier == identifier ? cosmeticRuleList : nil
    }

    // MARK: - Lists

    /// What a launch does with the lists.
    enum LaunchListsPlan: Equatable {
        /// The set published last time, as it is: no list text is read and
        /// nothing compiles. `pending` when the files on disk are newer than
        /// it, so the next background update compiles them.
        case usePublished(pending: Bool)
        /// Read and compile the lists now, as on a first run.
        case load
    }

    /// The published set is usable when its parsed lists are on disk, every
    /// one of them has its compiled rules, and the element rules came from the
    /// same files. Then the blocked count and the rules in use both come from
    /// that set. `publishedKey` is the parsed-lists key it was built from,
    /// `diskKey` the key of the files on disk now.
    static func launchPlan(
        publishedKey: String?,
        diskKey: String,
        cachedLists: Set<String>?,
        compiledLists: Set<String>,
        cosmeticSource: String?,
        cosmeticCompiled: Bool
    ) -> LaunchListsPlan {
        guard let publishedKey,
              let cachedLists, !cachedLists.isEmpty,
              cachedLists.isSubset(of: compiledLists),
              cosmeticCompiled, cosmeticSource == publishedKey
        else { return .load }
        return .usePublished(pending: diskKey != publishedKey)
    }

    /// Puts the published set in use when `launchPlan` allows it. False when
    /// the launch has to load the lists itself.
    private func usePublishedLists() async -> Bool {
        guard let publishedKey = preferences.string(Keys.publishedLists, scope: .standard) else { return false }
        let (diskKey, cached) = await Task.detached(priority: .utility) {
            (Self.parsedListsKey(), ParsedListsCache.read(Self.parsedListsFile(), key: publishedKey))
        }.value
        let plan = Self.launchPlan(
            publishedKey: publishedKey,
            diskKey: diskKey,
            cachedLists: cached.map { Set($0.keys) },
            compiledLists: Set(ruleLists.keys),
            cosmeticSource: preferences.string(Keys.compiledCosmeticSource, scope: .standard),
            cosmeticCompiled: cosmeticRuleList != nil
        )
        guard case let .usePublished(pending) = plan, let cached else { return false }
        lists = cached
        // Derived from disk, so it survives iOS ending the app in between.
        pendingLoad = pending
        return true
    }

    /// False when it stopped or a newer load replaced it, so nothing of it
    /// was published.
    @discardableResult
    private func loadLists() async -> Bool {
        loadGeneration += 1
        let generation = loadGeneration
        // Read and compile everything first and publish afterwards in one
        // step: a load that started earlier must not overwrite what a later
        // one already published, nor remove the newer compiled lists.
        var loaded = lists
        var compiled: [String: WKContentRuleList] = [:]
        var cosmeticFilters: CosmeticFilters?
        var compiledCosmetic: WKContentRuleList?
        var compileFailed = false
        // Taken before any list is read: a file replaced during the read leaves
        // a key that no longer matches, so that cache is never used.
        let cacheKey = await Task.detached(priority: .utility) { Self.parsedListsKey() }.value
        // The texts are needed for the element rules only while their compiled
        // list is missing or came from other files. Otherwise the parsed lists
        // from last time are all a launch needs: WebKit looks up the compiled
        // request rules by version, and the blocked count reads the lists.
        var cached: [String: BlockList]?
        if cosmeticRuleList != nil, preferences.string(Keys.compiledCosmeticSource, scope: .standard) == cacheKey {
            cached = await Task.detached(priority: .utility) {
                ParsedListsCache.read(Self.parsedListsFile(), key: cacheKey)
            }.value
        }
        var parsedLists: [String: BlockList] = [:]
        var readAll = true
        for list in FilterList.all {
            // A stopped update leaves the rules in use; lists WebKit already
            // compiled for it are looked up, not compiled, next time.
            if Task.isCancelled { return false }
            let parsed: BlockList
            if let cached {
                guard let hit = cached[list.id] else { continue }
                parsed = hit
            } else {
                let read = await Task.detached(priority: .utility, operation: { Self.readList(list) }).value
                if !read.complete { readAll = false }
                guard let chosen = read.list else { continue }
                parsed = chosen
                // The element rules come from the ad list only.
                if list.id == FilterList.easylist.id, let text = read.text {
                    cosmeticFilters = await Task.detached(priority: .utility) {
                        CosmeticFilters.parse([text])
                    }.value
                }
            }
            parsedLists[list.id] = parsed
            // A list whose compile failed keeps the rules it had; the next
            // daily check compiles it again. Its parsed copy goes only with
            // its rules, so the blocked count matches what WebKit installed.
            guard let ruleList = await Self.ruleList(for: list, parsed) else {
                compileFailed = true
                continue
            }
            loaded[list.id] = parsed
            compiled[list.id] = ruleList
        }
        // Compiled after the request rules, so a rejected selector here can
        // only leave element hiding off. A failure keeps the previous rules.
        var clearsCosmetic = false
        if Task.isCancelled { return false }
        if let cosmeticFilters {
            if let ruleList = await Self.cosmeticRuleList(for: cosmeticFilters) {
                compiledCosmetic = ruleList
            } else if !cosmeticFilters.generic.isEmpty || !cosmeticFilters.byDomain.isEmpty {
                // There was something to compile, so the next check retries.
                compileFailed = true
            } else {
                // A list with no element rules hides nothing: the old ones go.
                clearsCosmetic = true
            }
        }
        // A newer load started meanwhile: its results are the ones to publish.
        guard generation == loadGeneration else { return false }
        // Dropped before the rules change and set again once the parsed lists
        // on disk match them, so a launch never pairs one set's count with
        // another set's rules.
        preferences.remove(Keys.publishedLists, scope: .standard)
        lists = loaded
        for (id, ruleList) in compiled {
            ruleLists[id] = ruleList
            preferences.setString(ruleList.identifier, Keys.compiled(id), scope: .standard)
        }
        if let compiledCosmetic {
            cosmeticRuleList = compiledCosmetic
            preferences.setString(compiledCosmetic.identifier, Keys.compiledCosmetic, scope: .standard)
            preferences.setString(cacheKey, Keys.compiledCosmeticSource, scope: .standard)
        } else if clearsCosmetic {
            cosmeticRuleList = nil
            preferences.remove(Keys.compiledCosmetic, scope: .standard)
            preferences.remove(Keys.compiledCosmeticSource, scope: .standard)
        }
        needsCompile = compileFailed
        // Written once the lists are in use. A load missing a list whose file
        // is there but could not be read is not kept: the next launch reads it.
        var cacheMatches = cached != nil
        if cached == nil, readAll {
            cacheMatches = await Task.detached(priority: .utility) { [parsedLists] in
                ParsedListsCache.write(Self.parsedListsFile(), key: cacheKey, lists: parsedLists)
            }.value
        }
        // A failed compile kept older rules for a list whose new parse is in
        // the cache: that set is not one a launch may use as it is.
        if cacheMatches, !compileFailed {
            preferences.setString(cacheKey, Keys.publishedLists, scope: .standard)
        }
        // Old versions go only once the new ones are in use, so a failed
        // compile leaves the previous rules active and on disk.
        var keeping = Set(ruleLists.values.compactMap(\.identifier))
        if let identifier = cosmeticRuleList?.identifier { keeping.insert(identifier) }
        guard generation == loadGeneration else { return true }
        await removeStaleRuleLists(keeping: keeping, generation: generation)
        return true
    }

    /// The list to use: the downloaded copy when it is accepted and at least as
    /// new as the bundled one, otherwise the copy in the app. A list with no
    /// bundled copy is simply absent until its first download arrives. The text
    /// comes back too, so the element rules of that same copy can be read.
    /// `complete` is false when a file that is there could not be read, such
    /// as a download while the phone is still locked after a restart.
    private nonisolated static func readList(_ list: FilterList) -> (list: BlockList?, text: String?, complete: Bool) {
        let bundledText = list.assetName
            .flatMap { Bundle.main.url(forResource: $0, withExtension: "txt") }
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let file = downloadedFile(list)
        let downloadedText = try? String(contentsOf: file, encoding: .utf8)
        let complete = (list.assetName == nil || bundledText != nil)
            && (downloadedText != nil || !FileManager.default.fileExists(atPath: file.path))
        let chosen = chosenList(bundled: bundledText, downloaded: downloadedText)
        return (chosen.list, chosen.text, complete)
    }

    /// What the parsed lists depend on: the app build and every list file.
    private nonisolated static func parsedListsKey() -> String {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "")-\(info?["CFBundleVersion"] as? String ?? "")"
        // The executable changes with every build, also one whose version stayed.
        var files: [(name: String, url: URL?)] = [(name: "app", url: Bundle.main.executableURL)]
        for list in FilterList.all {
            let bundled = list.assetName.flatMap { Bundle.main.url(forResource: $0, withExtension: "txt") }
            files.append((name: "bundled-\(list.id)", url: bundled))
            files.append((name: list.id, url: downloadedFile(list) as URL?))
        }
        return ParsedListsCache.key(appVersion: version, files: files)
    }

    private nonisolated static func parsedListsFile() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("content-blocking-parsed.cache")
    }

    /// The copy `FilterListUpdates.chooseList` picks, parsed, with its text: the
    /// download only when it was accepted and both copies have a version and it
    /// is at least as new. A rejected download never supplies the text, so the
    /// element rules always come from the copy whose request rules are in use.
    nonisolated static func chosenList(bundled: String?, downloaded: String?) -> (list: BlockList?, text: String?) {
        let bundledList = bundled.map { BlockList.parse($0) }
        let downloadedList = downloaded.flatMap { FilterListUpdates.accept($0) }
        if FilterListUpdates.usesDownload(bundled: bundledList, downloaded: downloadedList) {
            return (downloadedList, downloaded)
        }
        return (bundledList, bundled)
    }

    /// Looks up the compiled list for this version, compiling it when needed.
    /// A list without a version line is named by a hash of its rules instead,
    /// so a changed list compiles again.
    private static func ruleList(for list: FilterList, _ parsed: BlockList) async -> WKContentRuleList? {
        guard let store = WKContentRuleListStore.default() else { return nil }
        // Hashing a list's rules is real work: kept off the main actor.
        let identifier = await Task.detached(priority: .utility) {
            "zsync-\(list.id)-" + (parsed.version ?? filterListHash(parsed.contentRuleListJSON()))
        }.value
        if let existing = await store.lookUp(identifier) {
            return existing
        }
        let json = await Task.detached(priority: .utility) { parsed.contentRuleListJSON() }.value
        return await store.compile(identifier, json)
    }

    /// Compiles the element rules as their own list, named by a hash of their
    /// JSON so a changed list compiles again. If WebKit rejects a selector, the
    /// chunk the error names is dropped and one more compile is tried; if that
    /// fails too, element hiding stays off and request blocking is untouched.
    private static func cosmeticRuleList(for filters: CosmeticFilters) async -> WKContentRuleList? {
        guard let store = WKContentRuleListStore.default() else { return nil }
        let json = await Task.detached(priority: .utility) { filters.contentRuleListJSON() }.value
        guard json != "[]" else { return nil }
        return await compiledCosmetic(json, store: store)
    }

    private static func compiledCosmetic(
        _ json: String,
        store: WKContentRuleListStore,
        retries: Int = 5
    ) async -> WKContentRuleList? {
        let identifier = await Task.detached(priority: .utility) { "zsync-cosmetic-" + filterListHash(json) }.value
        if let existing = await store.lookUp(identifier) { return existing }
        let (list, error) = await store.compileResult(identifier, json)
        if let list { return list }
        // Each retry drops only the selector the error names, so a list with a
        // handful of bad selectors still compiles; the budget keeps a list the
        // error reports badly from costing unlimited compiles.
        guard retries > 0, let error else { return nil }
        let message = error.localizedDescription
        // Reading and rewriting megabytes of JSON: kept off the main actor.
        let reduced = await Task.detached(priority: .utility) {
            Self.droppingNamedSelectors(from: json, message: message).flatMap { $0 == json ? nil : $0 }
        }.value
        guard let reduced else { return nil }
        return await compiledCosmetic(reduced, store: store, retries: retries - 1)
    }

    /// `json` without the selectors the compile error names. A rule carries up
    /// to 250 selectors in one string, so one bad selector used to cost its
    /// whole chunk; the rule is split and only the named selectors are dropped.
    private nonisolated static func droppingNamedSelectors(from json: String, message: String) -> String? {
        guard let data = json.data(using: .utf8),
              let rules = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        var changed = false
        let reduced: [[String: Any]] = rules.compactMap { rule in
            guard let action = rule["action"] as? [String: Any],
                  let selectorText = action["selector"] as? String else { return rule }
            // Selectors are joined with ",\n", which no one-line selector can
            // contain, so splitting cannot break a selector apart.
            let selectors = selectorText.components(separatedBy: ",\n")
            let kept = selectors.filter { !message.contains($0) }
            guard kept.count < selectors.count else { return rule }
            changed = true
            guard !kept.isEmpty else { return nil }
            var updatedAction = action
            updatedAction["selector"] = kept.joined(separator: ",\n")
            var updatedRule = rule
            updatedRule["action"] = updatedAction
            return updatedRule
        }
        guard changed, !reduced.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: reduced),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private static func firstList(in category: BlockCategory) -> FilterList? {
        FilterList.all.first { $0.category == category }
    }

    /// Removes compiled versions of our lists that are no longer in use, so
    /// the store doesn't grow. Identifiers of a list still in use stay. A newer
    /// load runs its own cleanup: this one stops as soon as it starts.
    private func removeStaleRuleLists(keeping active: Set<String>, generation: Int) async {
        guard let store = await WKContentRuleListStore.default() else { return }
        let prefixes = FilterList.all.map { "zsync-\($0.id)-" } + ["zsync-cosmetic-"]
        for identifier in await store.availableIdentifiers()
        where prefixes.contains(where: identifier.hasPrefix) && !active.contains(identifier) {
            guard generation == loadGeneration else { return }
            await store.remove(identifier)
        }
    }

    /// One conditional request per due list. A good download replaces that
    /// list's own file only, so one list that fails doesn't touch the others.
    /// `checkedAt` moves only when a server answered, so a failure is retried.
    private nonisolated static func download(
        _ lists: [FilterList], states: [String: FilterListState], now: Date
    ) async -> (states: [String: FilterListState], changed: Bool) {
        var states = states
        var changed = false
        for list in lists {
            // Stopped: the lists not reached yet are still due next time.
            if Task.isCancelled { break }
            let file = downloadedFile(list)
            // Validators only count while the file they describe is usable: a
            // cache that is missing or rejected is asked for in full, so a 200
            // can repair it.
            let state = states[list.id] ?? FilterListState()
            let cached = try? String(contentsOf: file, encoding: .utf8)
            let usable = cached.flatMap { FilterListUpdates.accept($0) } != nil
            let validators = usable ? state.validators : .none
            let anyNetwork = FilterListUpdates.allowsExpensiveNetwork(lastCheck: state.checkedAt, now: now)
            switch await fetch(list.url, validators: validators, anyNetwork: anyNetwork) {
            case .notModified:
                states[list.id] = FilterListState(etag: state.etag, lastModified: state.lastModified, checkedAt: now)
            case let .downloaded(text, validators):
                guard FilterListUpdates.accept(text) != nil, replaceFile(file, with: text) else { continue }
                states[list.id] = FilterListState(
                    etag: validators.etag, lastModified: validators.lastModified, checkedAt: now
                )
                changed = true
            case .failed:
                continue
            }
        }
        return (states, changed)
    }

    /// Whether the connection right now is cellular, a personal hotspot or in
    /// Low Data Mode, read once.
    private nonisolated static func onExpensiveNetwork() async -> Bool {
        let monitor = NWPathMonitor()
        let paths = AsyncStream<NWPath> { continuation in
            monitor.pathUpdateHandler = { continuation.yield($0) }
            continuation.onTermination = { _ in
                monitor.pathUpdateHandler = nil
                monitor.cancel()
            }
            monitor.start(queue: DispatchQueue(label: "de.kjell.zencompanion.content-blocking.path"))
        }
        for await path in paths {
            return path.isExpensive || path.isConstrained
        }
        return false
    }

    /// One list's answer, decided by `outcome`: a 304 costs no body. Unless
    /// `anyNetwork`, a cellular or Low Data Mode connection fails the request
    /// at once (the phone may have left Wi-Fi since the check above), which
    /// leaves the list due for the next check.
    private nonisolated static func fetch(
        _ url: URL, validators: FilterListValidators, anyNetwork: Bool
    ) async -> FilterListDownload {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.allowsExpensiveNetworkAccess = anyNetwork
        request.allowsConstrainedNetworkAccess = anyNetwork
        for (field, value) in validators.requestHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        let text = http.statusCode == 200 && response.expectedContentLength <= Int64(FilterListUpdates.maxBytes)
            ? await read(bytes, expected: response.expectedContentLength)
            : nil
        return FilterListUpdates.outcome(
            status: http.statusCode,
            text: text,
            etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified")
        )
    }

    /// The body as text, or nil on any failure. Reading stops at the size
    /// limit, so a broken server can't fill memory.
    private nonisolated static func read(_ bytes: URLSession.AsyncBytes, expected: Int64) async -> String? {
        var data = Data()
        data.reserveCapacity(max(0, Int(min(expected, Int64(FilterListUpdates.maxBytes)))))
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > FilterListUpdates.maxBytes {
                    bytes.task.cancel()
                    return nil
                }
            }
        } catch {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Writes the new text next to the list and renames it over the old copy,
    /// so a failed or partial write leaves the list that is in use untouched.
    nonisolated static func replaceFile(_ file: URL, with text: String) -> Bool {
        let folder = file.deletingLastPathComponent()
        let partial = folder.appendingPathComponent(file.lastPathComponent + ".part")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: partial, atomically: true, encoding: .utf8)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            return false
        }
        // `rename(2)` replaces the old file in one step: the list in use is
        // never deleted first, so a failure leaves the last good copy and the
        // next check retries the update.
        guard rename(partial.path, file.path) == 0 else {
            try? FileManager.default.removeItem(at: partial)
            return false
        }
        return true
    }

    private nonisolated static func downloadedFolder() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("content-blocking", isDirectory: true)
    }

    private nonisolated static func downloadedFile(_ list: FilterList) -> URL {
        downloadedFolder().appendingPathComponent(list.fileName)
    }

    private nonisolated static func stateStore() -> FilterListStateStore {
        FilterListStateStore(file: downloadedFolder().appendingPathComponent("updates.json"))
    }

    // MARK: - Settings storage

    private enum Keys {
        /// The compiled list in use, one identifier per list, so the next
        /// launch can protect the first page without compiling again.
        static func compiled(_ id: String) -> String { "content_blocking_compiled_list_\(id)" }
        /// Where a version before per-list keys saved it: one per category.
        static func legacyCompiled(_ category: BlockCategory) -> String { "content_blocking_compiled_\(category.rawValue)" }
        static func on(_ category: BlockCategory) -> String { "content_blocking_\(category.rawValue)" }
        static func sites(_ category: BlockCategory) -> String { "content_blocking_off_for_sites_\(category.rawValue)" }
        /// The three-way banner setting. The switch it replaced was stored
        /// under `on(.cookieBanners)` as a Bool and is migrated on first read.
        static let cookieBannerMode = "content_blocking_cookie_banners_mode"
        static let cosmetic = "content_blocking_cosmetic"
        static let compiledCosmetic = "content_blocking_compiled_cosmetic"
        /// The parsed-lists key of the files the compiled element rules came
        /// from: while it matches, a launch reads none of the list texts.
        static let compiledCosmeticSource = "content_blocking_compiled_cosmetic_source"
        /// The parsed-lists key of the files the published set came from: the
        /// lists in use, their compiled rules and the parsed-lists cache. A
        /// launch uses that set even when the files on disk are newer.
        static let publishedLists = "content_blocking_published_lists"
    }

    private func loadSettings() -> ContentBlockingSettings {
        var loaded = ContentBlockingSettings()
        loaded.cosmetic = preferences.hasObject(Keys.cosmetic, scope: .standard)
            ? preferences.bool(Keys.cosmetic, scope: .standard)
            : true
        let legacyBannerKey = Keys.on(.cookieBanners)
        let legacyBannerOn = preferences.hasObject(legacyBannerKey, scope: .standard)
            ? preferences.bool(legacyBannerKey, scope: .standard)
            : nil
        loaded.cookieBannerMode = Self.cookieBannerMode(
            stored: preferences.string(Keys.cookieBannerMode, scope: .standard),
            legacyBool: legacyBannerOn
        )
        for category in BlockCategory.allCases {
            if category != .cookieBanners {
                let key = Keys.on(category)
                let on = preferences.hasObject(key, scope: .standard) ? preferences.bool(key, scope: .standard) : true
                loaded = loaded.with(category, on: on)
            }
            let sites = preferences.string(Keys.sites(category), scope: .standard)?
                .split(separator: "\n").map(String.init) ?? []
            loaded.offForSites[category] = Set(sites)
        }
        return loaded
    }

    /// The stored three-way choice, migrating the Bool the switch used to save:
    /// on was "decline" (the switch's only action), off was "off". A stored
    /// mode wins, so the legacy key can be dropped after the first save.
    static func cookieBannerMode(stored: String?, legacyBool: Bool?) -> CookieBannerMode {
        if let stored, let mode = CookieBannerMode(rawValue: stored) { return mode }
        if let legacyBool { return legacyBool ? .decline : .off }
        return .decline
    }

    private func saveSettings(_ settings: ContentBlockingSettings) {
        preferences.setBool(settings.cosmetic, Keys.cosmetic, scope: .standard)
        preferences.setString(settings.cookieBannerMode.rawValue, Keys.cookieBannerMode, scope: .standard)
        preferences.remove(Keys.on(.cookieBanners), scope: .standard)
        for category in BlockCategory.allCases {
            if category != .cookieBanners {
                preferences.setBool(settings.isOn(category), Keys.on(category), scope: .standard)
            }
            let sites = (settings.offForSites[category] ?? []).sorted().joined(separator: "\n")
            preferences.setString(sites, Keys.sites(category), scope: .standard)
        }
    }
}

/// Completion-handler calls wrapped for async use; errors only mean "no list".
private extension WKContentRuleListStore {
    func lookUp(_ identifier: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            lookUpContentRuleList(forIdentifier: identifier) { list, _ in continuation.resume(returning: list) }
        }
    }

    func compile(_ identifier: String, _ json: String) async -> WKContentRuleList? {
        await compileResult(identifier, json).0
    }

    func compileResult(_ identifier: String, _ json: String) async -> (WKContentRuleList?, Error?) {
        await withCheckedContinuation { (continuation: CheckedContinuation<(WKContentRuleList?, Error?), Never>) in
            compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
                if let error { NSLog("Content rule list %@ failed to compile: %@", identifier, error.localizedDescription) }
                continuation.resume(returning: (list, error))
            }
        }
    }

    func remove(_ identifier: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            removeContentRuleList(forIdentifier: identifier) { _ in continuation.resume() }
        }
    }

    func availableIdentifiers() async -> [String] {
        await withCheckedContinuation { continuation in
            getAvailableContentRuleListIdentifiers { continuation.resume(returning: $0 ?? []) }
        }
    }
}
