import UIKit
import XCTest
@testable import ZenCompanion

final class FaviconResolverTests: XCTestCase {
    func testDirectHTTPSURLWins() {
        let url = FaviconResolver.url(
            pageURL: "https://example.com/path",
            directURL: "https://cdn.example.com/fav.png"
        )
        XCTAssertEqual(url?.absoluteString, "https://cdn.example.com/fav.png")
    }

    func testDirectHTTPURLWins() {
        let url = FaviconResolver.url(
            pageURL: "https://example.com",
            directURL: "http://example.com/favicon.ico"
        )
        XCTAssertEqual(url?.absoluteString, "http://example.com/favicon.ico")
    }

    func testSyncedURLDoesNotUseAnIconService() {
        XCTAssertNil(FaviconResolver.url(pageURL: "https://news.ycombinator.com/item?id=1", directURL: nil))
        let document = FaviconDiscovery.documentURL(from: "https://user:secret@news.ycombinator.com/item?id=1#c")
        XCTAssertEqual(document?.absoluteString, "https://news.ycombinator.com/item")
        let urls = FaviconDiscovery.candidates(html: nil, finalURL: nil, pageURL: document!).map(\.absoluteString)
        XCTAssertEqual(urls, ["https://news.ycombinator.com/favicon.ico"])
        XCTAssertFalse(urls.contains { $0.contains("duckduckgo") || $0.contains("google.com/s2") })
    }

    func testIgnoresNonHTTPDirectURL() {
        XCTAssertNil(FaviconResolver.url(
            pageURL: "https://example.com",
            directURL: "chrome://branding/content/icon.png"
        ))
        XCTAssertEqual(
            FaviconResolver.cacheKey(pageURL: "https://example.com", directURL: "chrome://branding/content/icon.png"),
            "site:https://example.com"
        )
    }

    func testNilWhenPageURLHasNoHost() {
        XCTAssertNil(FaviconResolver.url(pageURL: "not a url", directURL: nil))
        XCTAssertNil(FaviconResolver.url(pageURL: "", directURL: nil))
    }

    func testInlineDataIconOverridesRemoteLookup() {
        let data = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        // The synced inline icon wins even when a direct URL is also present.
        XCTAssertEqual(FaviconResolver.usableDataURL(data), data)
        XCTAssertEqual(
            FaviconResolver.cacheKey(
                pageURL: "https://www.figma.com/design/x",
                directURL: "https://cdn.example/d.png",
                dataURL: data
            ),
            "data:https://www.figma.com/design/x"
        )
        // Non-image static icons (emoji, chrome: refs) are not data icons.
        XCTAssertNil(FaviconResolver.usableDataURL("📱"))
        XCTAssertNil(FaviconResolver.usableDataURL("chrome://branding/content/icon.png"))
        XCTAssertNil(FaviconResolver.usableDataURL(nil))
    }

    func testDataIconTabIsRequestedEvenWhenMarkedStatic() {
        let data = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let dataTab = ZenTab(id: "a", url: "http://localhost:3456/?cols=5", title: "Board", icon: data, hasStaticIcon: false)
        let emojiTab = ZenTab(id: "b", url: "https://emoji.example", title: "Emoji", icon: "📱", hasStaticIcon: true)
        let snapshot = ZenSnapshot(
            spaces: [ZenSpace(id: "s1", name: "Work", pinned: [.tab(dataTab), .tab(emojiTab)])],
            essentials: [:],
            fetchedAt: Date()
        )
        let requests = FaviconResolver.requests(in: snapshot)
        XCTAssertEqual(requests.map(\.cacheKey), ["data:http://localhost:3456/?cols=5"])
        XCTAssertEqual(requests.first?.dataURL, data)
    }

    func testSnapshotCollectsUniqueRemoteIconsAndSkipsStatic() {
        let remote = ZenTab(id: "a", url: "https://example.com", title: "A")
        let duplicate = ZenTab(id: "b", url: "https://example.com/other", title: "B")
        let staticIcon = ZenTab(
            id: "c", url: "https://static.example", title: "C",
            icon: "📱", hasStaticIcon: true
        )
        let withDirect = ZenTab(
            id: "d", url: "https://direct.example", title: "D",
            iconURL: "https://cdn.example/d.png"
        )
        let inFolder = ZenTab(id: "e", url: "https://folder.example", title: "E")
        let essential = ZenTab(id: "f", url: "https://essential.example", title: "F")
        let inSplit = ZenTab(id: "g", url: "https://split.example", title: "G")

        let space = ZenSpace(
            id: "s1",
            name: "Work",
            pinned: [
                .tab(remote),
                .tab(duplicate),
                .tab(staticIcon),
                .tab(withDirect),
                .folder(ZenFolder(id: "f1", name: "Docs", icon: nil, tabs: [inFolder])),
                .split(ZenSplit(id: "sp1", gridType: "vsep", tabs: [inSplit, remote]))
            ]
        )
        let snapshot = ZenSnapshot(
            spaces: [space],
            essentials: ["default": [essential, remote]],
            fetchedAt: Date()
        )

        let keys = Set(FaviconResolver.requests(in: snapshot).map(\.cacheKey))
        XCTAssertEqual(keys, [
            "site:https://example.com",
            "direct:https://cdn.example/d.png",
            "site:https://folder.example",
            "site:https://essential.example",
            "site:https://split.example"
        ])
        XCTAssertFalse(keys.contains { $0.contains("static.example") })
    }
}

final class FaviconDiscoveryTests: XCTestCase {
    func testDeclaredIconsPreferTouchPNGAndKeepSVGLast() {
        let html = """
        <head>
        <base href="https://cdn.example/app/">
        <link rel="mask-icon" href="/mask.svg" color="#000">
        <link rel="icon" type="image/svg+xml" href="icon.svg">
        <link rel="apple-touch-icon" sizes="180x180" href="/touch.png">
        <link rel="shortcut icon" href="//static.example/fav.ico">
        <link rel="icon" href="plain.png" sizes="32x32">
        </head>
        """
        let page = URL(string: "https://ticktick.com/home")!
        let final = URL(string: "https://ticktick.com/home")!
        let urls = FaviconDiscovery.candidates(html: html, finalURL: final, pageURL: page).map(\.absoluteString)
        XCTAssertEqual(urls, [
            "https://cdn.example/touch.png",
            "https://cdn.example/app/plain.png",
            "https://static.example/fav.ico",
            "https://cdn.example/app/icon.svg",
            "https://ticktick.com/favicon.ico"
        ])
    }

    func testSvgIconDetection() {
        XCTAssertTrue(FaviconDiscovery.isSvgIcon(URL(string: "https://variant.com/favicon-light.svg")!))
        XCTAssertTrue(FaviconDiscovery.isSvgIcon(URL(string: "https://x.com/favicon.svg?v=2")!))
        XCTAssertFalse(FaviconDiscovery.isSvgIcon(URL(string: "https://x.com/favicon.ico")!))
        XCTAssertFalse(FaviconDiscovery.isSvgIcon(URL(string: "https://cdn.example/app/plain.png")!))
    }

    func testLoginPageIconsAreIgnoredForCalendar() {
        let html = "<head><link rel=\"icon\" href=\"https://www.google.com/favicon.ico\"></head>"
        let page = URL(string: "https://calendar.google.com/calendar/u/0/r")!
        let final = URL(string: "https://accounts.google.com/v3/signin/identifier")!
        let urls = FaviconDiscovery.candidates(html: html, finalURL: final, pageURL: page).map(\.absoluteString)
        XCTAssertEqual(urls.first, "https://calendar.google.com/googlecalendar/images/favicons_2020q4/calendar_31.ico")
        XCTAssertFalse(urls.contains("https://www.google.com/favicon.ico"))
        XCTAssertTrue(urls.contains("https://calendar.google.com/favicon.ico"))
    }

    func testDocsProductsUseTheirOwnIcon() {
        let sheets = URL(string: "https://docs.google.com/spreadsheets/d/abc")!
        let docs = URL(string: "https://docs.google.com/document/d/abc")!
        XCTAssertEqual(
            FaviconDiscovery.candidates(html: nil, finalURL: nil, pageURL: sheets).first?.absoluteString,
            "https://ssl.gstatic.com/docs/spreadsheets/favicon3.ico"
        )
        XCTAssertEqual(
            FaviconDiscovery.candidates(html: nil, finalURL: nil, pageURL: docs).first?.absoluteString,
            "https://ssl.gstatic.com/docs/documents/images/kix-favicon7.ico"
        )
        XCTAssertEqual(
            FaviconResolver.cacheKey(pageURL: sheets.absoluteString, directURL: nil),
            "site:https://docs.google.com/spreadsheets"
        )
    }

    func testLoopbackIsNotFetched() {
        let local = URL(string: "http://localhost:3000/board")!
        XCTAssertTrue(FaviconDiscovery.isLoopback(local))
        XCTAssertFalse(FaviconDiscovery.isLoopback(URL(string: "https://example.com")!))
    }
}

final class FaviconDecoderTests: XCTestCase {
    func testDecodesPNG() {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        let image = FaviconDecoder.image(from: png)
        XCTAssertNotNil(image)
        XCTAssertEqual(image?.size.width, 1)
        XCTAssertEqual(image?.size.height, 1)
    }

    func testRejectsEmptyAndTinyPayloads() {
        XCTAssertNil(FaviconDecoder.image(from: Data()))
        XCTAssertNil(FaviconDecoder.image(from: Data("nope".utf8)))
    }

    /// A touch icon larger than any place shows it is decoded at the largest
    /// size shown (72 pt at 3x); smaller icons keep their own size.
    func testALargeIconIsDecodedAtTheLargestSizeShown() {
        XCTAssertEqual(FaviconDecoder.maxPixelSize, 216)
        let large = FaviconDecoder.image(from: faviconPNG(512, 512))
        XCTAssertEqual(large?.cgImage?.width, 216)
        XCTAssertEqual(large?.cgImage?.height, 216)

        let wide = FaviconDecoder.image(from: faviconPNG(600, 300))
        XCTAssertEqual(wide?.cgImage?.width, 216)
        XCTAssertEqual(wide?.cgImage?.height, 108)

        let small = FaviconDecoder.image(from: faviconPNG(180, 180))
        XCTAssertEqual(small?.cgImage?.width, 180)
    }

    /// An ICO still gives its largest frame, now at the size shown.
    func testAnICOGivesItsLargestFrame() {
        let ico = faviconICO([faviconPNG(32, 32), faviconPNG(256, 256), faviconPNG(16, 16)])
        let image = FaviconDecoder.image(from: ico)
        XCTAssertEqual(image?.cgImage?.width, 216)

        let small = FaviconDecoder.image(from: faviconICO([faviconPNG(16, 16), faviconPNG(48, 48)]))
        XCTAssertEqual(small?.cgImage?.width, 48)
    }
}

/// The loader against a stub network: what it asks for, and when it asks again.
final class FaviconLoaderTests: XCTestCase {
    override func setUp() {
        super.setUp()
        FaviconLoader.protocolClasses = [FaviconStub.self]
        FaviconLoader.shared.removeAll()
        FaviconStub.reset()
    }

    override func tearDown() {
        FaviconLoader.shared.removeAll()
        FaviconLoader.protocolClasses = []
        FaviconStub.reset()
        super.tearDown()
    }

    /// 50 tabs on 50 sites; the last 10 sites answer but have no usable icon.
    private func fixture() -> ZenSnapshot {
        let withIcon = (1...40).map { ZenTab(id: "i\($0)", url: "https://icon-\($0).example/", title: "I\($0)") }
        let without = (1...10).map { ZenTab(id: "b\($0)", url: "https://bare-\($0).example/", title: "B\($0)") }
        return ZenSnapshot(
            spaces: [ZenSpace(id: "s1", name: "Work", pinned: (withIcon + without).map { .tab($0) })],
            essentials: [:],
            fetchedAt: Date()
        )
    }

    private func foreground(_ snapshot: ZenSnapshot) async -> Int {
        let before = FaviconStub.requests.count
        await FaviconLoader.shared.prefetch(from: snapshot)?.value
        return FaviconStub.requests.count - before
    }

    func testASiteWithoutAnIconIsNotAskedAgainOnTheNextForeground() async {
        let snapshot = fixture()

        // Each site with an icon: its page and the icon. Each site without:
        // its page, two declared icons, /favicon.ico and the logo service.
        let first = await foreground(snapshot)
        XCTAssertEqual(first, 40 * 2 + 10 * 5)
        XCTAssertNotNil(FaviconLoader.shared.cached(pageURL: "https://icon-1.example/", directURL: nil))

        // Before this change every foreground asked the 10 sites again.
        let second = await foreground(snapshot)
        XCTAssertEqual(second, 0)
    }

    func testAPullToRefreshAsksAgainAtOnce() async {
        let snapshot = fixture()
        _ = await foreground(snapshot)

        // What every foreground used to cost.
        FaviconLoader.shared.forgetFailures()
        let forced = await foreground(snapshot)
        XCTAssertEqual(forced, 10 * 5)
    }

    func testALookupCutShortByTheNetworkIsTriedAgain() async {
        let snapshot = ZenSnapshot(
            spaces: [ZenSpace(id: "s1", name: "Work", pinned: [.tab(ZenTab(id: "a", url: "https://icon-1.example/", title: "A"))])],
            essentials: [:],
            fetchedAt: Date()
        )
        FaviconStub.offline = true
        let offline = await foreground(snapshot)
        XCTAssertGreaterThan(offline, 0)
        XCTAssertNil(FaviconLoader.shared.cached(pageURL: "https://icon-1.example/", directURL: nil))

        FaviconStub.offline = false
        let online = await foreground(snapshot)
        XCTAssertEqual(online, 2)
        XCTAssertNotNil(FaviconLoader.shared.cached(pageURL: "https://icon-1.example/", directURL: nil))
    }

    /// The store is listed for the first write and again only once the
    /// running total passes the cap; the cap still holds then.
    func testTheStoreIsListedOnceAndStillKeptUnderItsCap() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ name: String, _ bytes: Int, age: TimeInterval) throws {
            let file = dir.appendingPathComponent(name)
            try Data(count: bytes).write(to: file)
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: file.path
            )
        }
        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
        }

        try write("a", 10, age: 300)
        var total = FaviconLoader.storeTotal(after: 10, counted: nil, dir: dir, maxBytes: 100)
        XCTAssertEqual(total, 10)

        // A file only a listing would see: the next write under the cap does
        // not list the store, so it stays.
        try write("stray", 200, age: 400)
        try write("b", 10, age: 200)
        total = FaviconLoader.storeTotal(after: 10, counted: total, dir: dir, maxBytes: 100)
        XCTAssertEqual(total, 20)
        XCTAssertTrue(exists("stray"))

        // Passing the cap lists the store and drops the oldest files first.
        try write("c", 90, age: 100)
        total = FaviconLoader.storeTotal(after: 90, counted: total, dir: dir, maxBytes: 100)
        XCTAssertEqual(total, 100)
        XCTAssertFalse(exists("stray"))
        XCTAssertFalse(exists("a"))
        XCTAssertTrue(exists("b"))
        XCTAssertTrue(exists("c"))
    }
}

/// Answers the loader's requests in place of the network, and counts them.
/// Hosts named `icon-…` serve a page that links `/icon.png`; other hosts serve
/// a page whose declared icons are missing. Everything else is a 404.
private final class FaviconStub: URLProtocol {
    private static let lock = NSLock()
    private static var recorded: [URL] = []
    private static var unreachable = false
    private static let icon = faviconPNG(32, 32)

    static var requests: [URL] { lock.withLock { recorded } }
    static var offline: Bool {
        get { lock.withLock { unreachable } }
        set { lock.withLock { unreachable = newValue } }
    }

    static func reset() {
        lock.withLock {
            recorded = []
            unreachable = false
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let client else { return }
        Self.lock.withLock { Self.recorded.append(url) }
        if Self.offline {
            client.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let host = url.host ?? ""
        let hasIcon = host.hasPrefix("icon-")
        var body: Data?
        var type = "text/html"
        if url.path == "/", host.hasSuffix(".example") {
            body = Data((hasIcon
                ? #"<head><link rel="icon" href="/icon.png"></head>"#
                : #"<head><link rel="apple-touch-icon" href="/apple-touch-icon.png"><link rel="icon" sizes="32x32" href="/icon-32.png"></head>"#
            ).utf8)
        } else if url.path == "/icon.png", hasIcon {
            body = Self.icon
            type = "image/png"
        }
        let response = HTTPURLResponse(
            url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": type]
        )!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let body { client.urlProtocol(self, didLoad: body) }
        client.urlProtocolDidFinishLoading(self)
    }
}

private func faviconPNG(_ width: Int, _ height: Int) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
        UIColor.systemOrange.setFill()
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
}

/// An ICO holding PNG frames, as browsers and ImageIO read them.
private func faviconICO(_ frames: [Data]) -> Data {
    func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)] }
    func le32(_ value: Int) -> [UInt8] { le16(value & 0xFFFF) + le16((value >> 16) & 0xFFFF) }
    var header: [UInt8] = [0, 0, 1, 0] + le16(frames.count)
    var payload = Data()
    var offset = 6 + 16 * frames.count
    for frame in frames {
        let image = UIImage(data: frame)!
        let side = Int(image.size.width)
        header += [UInt8(side >= 256 ? 0 : side), UInt8(side >= 256 ? 0 : side), 0, 0]
        header += le16(1) + le16(32) + le32(frame.count) + le32(offset)
        payload.append(frame)
        offset += frame.count
    }
    return Data(header) + payload
}
