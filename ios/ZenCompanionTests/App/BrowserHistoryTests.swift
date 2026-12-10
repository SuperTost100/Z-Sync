import UIKit
import XCTest

@testable import ZenCompanion

@MainActor
final class BrowserHistoryTests: XCTestCase {
    private func makeStore(file: URL? = nil) -> BrowserHistoryStore {
        let url = file ?? makeFile()
        return BrowserHistoryStore(fileURL: url, saveDelay: .zero)
    }

    private func makeFile() -> URL {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("history.json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        return file
    }

    private func url(_ text: String) -> URL { URL(string: text)! }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    func testOnlyWebPagesAreKept() {
        let store = makeStore()
        store.record(url("about:blank"), title: "")
        store.record(url("blob:https://example.com/1"), title: "")
        store.record(nil, title: "")
        XCTAssertTrue(store.visits.isEmpty)
    }

    func testAnAddressNeverKeepsItsPassword() {
        let store = makeStore()
        store.record(url("https://reader:secret@example.com/private"), title: "")
        XCTAssertEqual(store.visits.map(\.url), ["https://example.com/private"])
        XCTAssertEqual(store.visits.first?.displayAddress, "example.com/private")
    }

    func testAStoredEntryNeverKeepsItsPassword() {
        let stored = [
            BrowserVisit(url: "https://reader:secret@example.com/private", title: "Private", lastVisited: date(2), visits: 1),
            BrowserVisit(url: "about:blank", title: "", lastVisited: date(3), visits: 1),
        ]
        XCTAssertEqual(
            BrowserHistoryStore.cleanedHistory(stored),
            [BrowserVisit(url: "https://example.com/private", title: "Private", lastVisited: date(2), visits: 1)]
        )
    }

    func testTwoStoredEntriesOfOnePageBecomeOne() {
        let stored = [
            BrowserVisit(url: "https://reader:secret@example.com/a", title: "Old", lastVisited: date(1), visits: 2),
            BrowserVisit(url: "https://b.example", title: "B", lastVisited: date(2), visits: 1),
            BrowserVisit(url: "https://example.com/a", title: "", lastVisited: date(5), visits: 3),
        ]
        XCTAssertEqual(
            BrowserHistoryStore.cleanedHistory(stored),
            [
                BrowserVisit(url: "https://example.com/a", title: "Old", lastVisited: date(5), visits: 5),
                BrowserVisit(url: "https://b.example", title: "B", lastVisited: date(2), visits: 1),
            ]
        )
    }

    func testACleanListNeedsNoRewrite() {
        let clean = [BrowserVisit(url: "https://example.com/a", title: "A", lastVisited: date(1), visits: 1)]
        XCTAssertNil(BrowserHistoryStore.cleanedHistory(clean))
    }

    func testAnOlderFileLosesTheLoginsItSaved() throws {
        let file = makeFile()
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let stored = [
            BrowserVisit(url: "https://reader:secret@example.com/private", title: "Private", lastVisited: date(1), visits: 1)
        ]
        try JSONEncoder().encode(stored).write(to: file)
        let store = makeStore(file: file)
        XCTAssertEqual(store.visits.map(\.url), ["https://example.com/private"])
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("secret"))
    }

    func testACleanFileIsNotWrittenAgain() throws {
        let file = makeFile()
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let clean = [BrowserVisit(url: "https://example.com/a", title: "A", lastVisited: date(1), visits: 1)]
        try JSONEncoder().encode(clean).write(to: file)
        let written = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        let store = makeStore(file: file)
        XCTAssertEqual(store.visits.map(\.title), ["A"])
        let left = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        XCTAssertEqual(left, written)
    }

    func testAJumpInsideAPageIsThePage() {
        let store = makeStore()
        store.record(url("https://example.com/a#one"), title: "A")
        store.record(url("https://example.com/a#two"), title: "A")
        XCTAssertEqual(store.visits.map(\.url), ["https://example.com/a"])
        XCTAssertEqual(store.visits.first?.visits, 2)
    }

    func testAReturnMovesThePageToTheTopAndKeepsItsTitle() {
        let store = makeStore()
        store.record(url("https://a.example"), title: "A")
        store.record(url("https://b.example"), title: "B")
        store.record(url("https://a.example"), title: "")
        XCTAssertEqual(store.visits.map(\.url), ["https://a.example", "https://b.example"])
        XCTAssertEqual(store.visits.first?.title, "A")
    }

    func testTheOldestPagesGoFirst() {
        let store = makeStore()
        for index in 0...BrowserHistoryStore.maxEntries {
            store.record(url("https://example.com/\(index)"), title: "")
        }
        XCTAssertEqual(store.visits.count, BrowserHistoryStore.maxEntries)
        XCTAssertFalse(store.visits.contains { $0.url == "https://example.com/0" })
    }

    func testSearchNeedsEveryWordInTitleOrAddress() {
        let store = makeStore()
        store.record(url("https://news.example/rust"), title: "Hello Rust")
        store.record(url("https://news.example/go"), title: "Hello Go")
        XCTAssertEqual(store.search("hello RUST").map(\.title), ["Hello Rust"])
        XCTAssertEqual(store.search("").count, 2)
        XCTAssertTrue(store.search("python").isEmpty)
    }

    func testSuggestionsPutTheSiteNameFirstThenTheMostVisited() {
        let store = makeStore()
        store.record(url("https://other.example/github"), title: "About GitHub")
        store.record(url("https://github.com/a"), title: "A")
        store.record(url("https://github.com/b"), title: "B")
        store.record(url("https://github.com/b"), title: "B")
        XCTAssertEqual(
            store.suggestions(for: "git", limit: 3).map(\.url),
            ["https://github.com/b", "https://github.com/a", "https://other.example/github"]
        )
        XCTAssertEqual(store.suggestions(for: "git").count, 2)
    }

    func testOnlyARealMatchIsSuggested() {
        let store = makeStore()
        store.record(url("https://github.com/login?next=rust"), title: "Sign in to GitHub")
        XCTAssertEqual(store.suggestions(for: "sign").count, 1)
        XCTAssertEqual(store.suggestions(for: "https://www.github").count, 1)
        XCTAssertEqual(store.suggestions(for: "log").count, 1)
        XCTAssertTrue(store.suggestions(for: "hub").isEmpty, "Not the middle of a word")
        XCTAssertTrue(store.suggestions(for: "rust").isEmpty, "Not the query string")
        XCTAssertTrue(store.suggestions(for: "g").isEmpty, "One letter says too little")
        XCTAssertTrue(store.suggestions(for: "sign python").isEmpty)
    }

    func testTheListNeverPassesEightRows() {
        let eight = (1...8).map(String.init)
        XCTAssertEqual(SearchSuggestions.fitting(eight, beside: 0).count, 8)
        XCTAssertEqual(SearchSuggestions.fitting(eight, beside: 2), Array(eight.prefix(6)))
        XCTAssertEqual(SearchSuggestions.fitting(["a"], beside: 2), ["a"])
    }

    func testSuggestionsLeaveOutTheOpenPageAndBlankText() {
        let store = makeStore()
        store.record(url("https://example.com/"), title: "Example")
        XCTAssertTrue(store.suggestions(for: "example", excluding: url("https://example.com/")).isEmpty)
        XCTAssertTrue(store.suggestions(for: "   ").isEmpty)
    }

    func testTheShownAddressTellsPagesOfASiteApart() {
        let visit = BrowserVisit(url: "https://www.example.com/a/b?c=1", title: "", lastVisited: .now, visits: 1)
        XCTAssertEqual(visit.displayAddress, "example.com/a/b?c=1")
        let home = BrowserVisit(url: "https://example.com/", title: "", lastVisited: .now, visits: 1)
        XCTAssertEqual(home.displayAddress, "example.com")
    }

    func testALateTitleReplacesTheOldOneButEmptyDoesNot() {
        let store = makeStore()
        store.record(url("https://a.example"), title: "Old")
        store.updateTitle("", of: "https://a.example/")
        store.updateTitle("New", of: store.visits[0].url)
        XCTAssertEqual(store.visits[0].title, "New")
        store.updateTitle("", of: store.visits[0].url)
        XCTAssertEqual(store.visits[0].title, "New")
    }

    func testAReloadIsNoNewVisitButANewAddressIs() {
        let store = makeStore()
        let model = MiniBrowserModel(initialURL: nil, preferences: FakePreferences(), history: store)
        model.updateCurrentURL(url("https://a.example/one"))
        model.recordVisit()
        model.recordVisit()
        XCTAssertEqual(store.visits.first?.visits, 1)
        model.updateCurrentURL(url("https://a.example/two"))
        XCTAssertEqual(store.visits.map(\.url), ["https://a.example/two", "https://a.example/one"])
    }

    func testANewPagesFirstLoadIsAVisitButWakingItIsNot() {
        let store = makeStore()
        let address = url("https://a.example/one")
        let model = MiniBrowserModel(initialURL: address, preferences: FakePreferences(), history: store)
        model.wake()
        model.updateCurrentURL(address)
        model.recordVisit()
        XCTAssertEqual(store.visits.first?.visits, 1)
        model.sleep()
        model.wake()
        model.updateCurrentURL(address)
        model.recordVisit()
        XCTAssertEqual(store.visits.first?.visits, 1)
    }

    func testAPageKeptFromAnEarlierRunIsNoNewVisit() {
        let store = makeStore()
        let address = url("https://a.example/one")
        let model = MiniBrowserModel(initialURL: address, preferences: FakePreferences(), history: store)
        model.markAddressAsVisited()
        model.wake()
        model.updateCurrentURL(address)
        model.recordVisit()
        XCTAssertTrue(store.visits.isEmpty)
    }

    func testGoingToTheBackgroundSavesWhatIsWaitingButNotARemovedList() {
        let file = makeFile()
        let store = BrowserHistoryStore(fileURL: file, saveDelay: .seconds(60))
        store.record(url("https://a.example"), title: "A")
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(makeStore(file: file).visits.map(\.title), ["A"])
        store.removeAll()
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testRemovingOnePageLeavesTheOthers() {
        let store = makeStore()
        store.record(url("https://a.example"), title: "A")
        store.record(url("https://b.example"), title: "B")
        store.remove(store.visits[0])
        XCTAssertEqual(store.visits.map(\.title), ["A"])
    }

    func testHistorySurvivesARelaunchStaysOutOfBackupsAndGoesWithRemoveAll() throws {
        let file = makeFile()
        let store = makeStore(file: file)
        store.record(url("https://example.com"), title: "Example")
        store.saveNow()
        XCTAssertEqual(makeStore(file: file).visits.map(\.title), ["Example"])
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        store.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(makeStore(file: file).visits.isEmpty)
    }

    func testCleaningInOnePassGivesTheListTheOldWayGave() {
        XCTAssertNil(BrowserHistoryStore.cleanedHistory([]))
        for seed in 0..<50 {
            var random = SeededRandom(seed: UInt64(seed))
            let stored = storedHistory(&random, count: seed * 20)
            XCTAssertEqual(BrowserHistoryStore.cleanedHistory(stored), cleanedTheOldWay(stored), "seed \(seed)")
        }
    }

    func testKeptWordsSuggestWhatSplittingOnEveryKeystrokeDid() throws {
        let queries = [
            "", " ", "g", "ex", "EX", "Exa", "github", "GIT HUB", "sign in", "sign python", "café", "CAFÉ",
            "cafe", "ÉCOLE", "naïve", "über straße", "日本", "https://www.exa", "http://", "www.", "a1",
            "news rust", "login", "page 3", "example.com/a", "?", "q=rust", "fresh",
        ]
        for seed in 0..<10 {
            var random = SeededRandom(seed: UInt64(seed))
            let file = makeFile()
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let stored = storedHistory(&random, count: 300)
            try JSONEncoder().encode(BrowserHistoryStore.cleanedHistory(stored) ?? stored).write(to: file)
            let store = makeStore(file: file)
            let current = store.visits.isEmpty ? nil : URL(string: store.visits[Int(random.next() % UInt64(store.visits.count))].url)
            let compare = { (step: String) in
                for query in queries {
                    XCTAssertEqual(
                        store.suggestions(for: query, excluding: current, limit: 5),
                        self.suggestedTheOldWay(store.visits, for: query, excluding: current, limit: 5),
                        "seed \(seed), \(step), \"\(query)\""
                    )
                }
            }
            compare("loaded")
            // The kept words must follow every change to the list.
            if let first = store.visits.first { store.updateTitle("Fresh Café", of: first.url) }
            store.record(url("https://github.com/new"), title: "GitHub New")
            store.record(url("https://example.com/a"), title: "Example renamed")
            if store.visits.count > 5 { store.remove(store.visits[5]) }
            compare("changed")
        }
    }

    func testTheLatestListIsWhatIsSaved() async throws {
        let file = makeFile()
        let store = makeStore(file: file)
        for index in 0..<20 {
            store.record(url("https://example.com/\(index)"), title: "Page \(index)", at: date(TimeInterval(index)))
            // Let some of the saves start on their own, so writes overlap.
            if index % 3 == 0 { try await Task.sleep(for: .milliseconds(5)) }
        }
        store.updateTitle("Renamed", of: "https://example.com/4")
        store.remove(store.visits[2])
        store.saveNow()
        XCTAssertEqual(makeStore(file: file).visits, store.visits)
    }

    // Temporary timing for the report, fails on purpose so CI prints it.
    func testTimingForTheReport() throws {
        let visits = (0..<5_000).map { i in
            BrowserVisit(
                url: "https://site\(i % 400).example.com/articles/\(i)/some-long-slug-for-page-\(i)?ref=feed&utm=x",
                title: "Article number \(i) about Swift and SwiftUI, Site \(i % 400)",
                lastVisited: date(TimeInterval(10_000 - i)),
                visits: 1 + i % 7
            )
        }
        func time(_ reps: Int, _ block: () -> Void) -> Double {
            block()
            let start = Date()
            for _ in 0..<reps { block() }
            return Date().timeIntervalSince(start) * 1000 / Double(reps)
        }
        let oldClean = time(2) { _ = cleanedTheOldWay(visits) }
        let newClean = time(10) { _ = BrowserHistoryStore.cleanedHistory(visits) }
        let file = makeFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(visits)
        try data.write(to: file)
        let decode = time(10) { _ = try? JSONDecoder().decode([BrowserVisit].self, from: data) }
        let load = time(5) { _ = makeStore(file: file) }
        let save = time(10) {
            let encoded = try? JSONEncoder().encode(visits)
            try? encoded?.write(to: file, options: [.atomic])
        }
        let store = makeStore(file: file)
        let typed = ["ar", "art", "arti", "artic", "swift s", "site3"]
        let oldSuggest = time(3) { for q in typed { _ = suggestedTheOldWay(store.visits, for: q, excluding: nil, limit: 2) } } / 6
        let fresh = makeStore(file: file)
        let firstStart = Date()
        _ = fresh.suggestions(for: "ar")
        let firstNew = Date().timeIntervalSince(firstStart) * 1000
        let newSuggest = time(20) { for q in typed { _ = store.suggestions(for: q) } } / 6
        XCTFail(String(
            format: "TIMING clean old %.1f ms new %.1f ms | decode %.1f ms | store init now %.1f ms | save encode+write %.1f ms | suggest per key old %.2f ms new %.2f ms | first key on a fresh store %.1f ms",
            oldClean, newClean, decode, load, save, oldSuggest, newSuggest, firstNew
        ))
    }

    /// History as older builds may have stored it: logins, jumps, repeats, pages that are not web pages.
    private func storedHistory(_ random: inout SeededRandom, count: Int) -> [BrowserVisit] {
        let hosts = ["example.com", "www.example.com", "github.com", "news.example", "café.example", "日本.example"]
        let schemes = ["https://", "http://", "HTTPS://", "about:", "data:text/plain,", "blob:https://"]
        let titles = ["", "Example", "GitHub - Sign in", "Café Crème", "École naïve", "Über Straße", "日本語", "Page 3"]
        let paths = ["", "/", "/a", "/a/b", "/login?next=rust", "/a#top", "/search?q=rust#r", "/a@b"]
        return (0..<count).map { _ in
            let login = random.next() % 6 == 0 ? "reader:secret@" : ""
            return BrowserVisit(
                url: schemes.randomElement(using: &random)! + login + hosts.randomElement(using: &random)!
                    + paths.randomElement(using: &random)!,
                title: titles.randomElement(using: &random)!,
                lastVisited: date(TimeInterval(random.next() % 10)),
                visits: Int(random.next() % 4) + 1
            )
        }
    }

    /// `cleanedHistory` as it was before it kept an index of the addresses it had seen.
    private func cleanedTheOldWay(_ visits: [BrowserVisit]) -> [BrowserVisit]? {
        var cleaned: [BrowserVisit] = []
        for visit in visits {
            guard let address = BrowserHistoryStore.address(of: URL(string: visit.url)) else { continue }
            guard let at = cleaned.firstIndex(where: { $0.url == address }) else {
                cleaned.append(
                    BrowserVisit(url: address, title: visit.title, lastVisited: visit.lastVisited, visits: visit.visits)
                )
                continue
            }
            let kept = cleaned[at]
            let visitIsNewer = visit.lastVisited >= kept.lastVisited
            let newer = visitIsNewer ? visit : kept
            let older = visitIsNewer ? kept : visit
            cleaned[at] = BrowserVisit(
                url: address,
                title: newer.title.isEmpty ? older.title : newer.title,
                lastVisited: newer.lastVisited,
                visits: kept.visits + visit.visits
            )
        }
        return cleaned == visits ? nil : cleaned
    }

    /// `suggestions` as it was when it split every page into words on each keystroke.
    private func suggestedTheOldWay(
        _ visits: [BrowserVisit], for text: String, excluding current: URL?, limit: Int
    ) -> [BrowserVisit] {
        func tokens(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        var value = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "www."] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
        }
        let typed = tokens(value)
        guard typed.joined().count >= 2 else { return [] }
        let open = BrowserHistoryStore.address(of: current)
        let found = visits
            .filter { visit in
                let address = visit.displayAddress.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
                let pageWords = tokens(visit.title) + tokens(address)
                return visit.url != open && typed.allSatisfy { word in pageWords.contains { $0.hasPrefix(word) } }
            }
            .enumerated()
            .map { (visit: $0.element, order: $0.offset, namesSite: $0.element.host.lowercased().hasPrefix(typed[0])) }
        let ranked = found.sorted { a, b in
            if a.namesSite != b.namesSite { return a.namesSite }
            if a.visit.visits != b.visit.visits { return a.visit.visits > b.visit.visits }
            return a.order < b.order
        }
        return ranked.prefix(limit).map(\.visit)
    }
}

/// The same numbers for the same seed, so a failing case can be run again.
private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        // SplitMix64.
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
