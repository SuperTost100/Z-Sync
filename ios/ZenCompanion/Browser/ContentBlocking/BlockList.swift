import Foundation

/// The domain rules of one EasyList-format filter list (EasyList for ads,
/// EasyPrivacy for trackers). Only rules that name a whole domain are kept:
/// `||ads.example^`, optionally limited to third-party requests, plus the
/// exceptions that undo them. Everything else in the list (paths, page element
/// hiding, rules for one site only) is skipped.
///
/// Mirrored on Android in `BlockList.kt`; both read the same files.
struct BlockList: Sendable {
    /// Blocked wherever they load.
    let anywhere: Set<String>
    /// Blocked only when loaded by a page on another site.
    let thirdParty: Set<String>
    /// Exceptions: never blocked.
    let allowedEverywhere: Set<String>
    /// Exceptions: never blocked when the page is on the same site.
    let allowedFirstParty: Set<String>
    /// Exceptions: blocked domain to the sites where it is allowed.
    let allowedOn: [String: Set<String>]
    /// Sites the list leaves alone entirely (`$document` exceptions).
    let allowedPages: Set<String>
    /// The list's own version line, e.g. `202610242150`.
    let version: String?

    var ruleCount: Int { anywhere.count + thirdParty.count }

    /// True when a request to `requestHost` from a page on `pageHost` is blocked.
    func blocks(requestHost: String, pageHost: String?) -> Bool {
        let request = Self.normalized(requestHost)
        let page = pageHost.map(Self.normalized)
        if let page, Self.matchesSuffix(page, allowedPages) { return false }
        let thirdPartyRequest = page.map { !Self.isSameSite(request, $0) } ?? false
        let listed = Self.matchesSuffix(request, anywhere)
            || (thirdPartyRequest && Self.matchesSuffix(request, thirdParty))
        guard listed else { return false }
        if Self.matchesSuffix(request, allowedEverywhere) { return false }
        if !thirdPartyRequest, Self.matchesSuffix(request, allowedFirstParty) { return false }
        if let page {
            for domain in Self.suffixes(of: request) {
                if let sites = allowedOn[domain], Self.matchesSuffix(page, sites) { return false }
            }
        }
        return true
    }

    // MARK: - Parsing

    /// Request types a rule may be limited to. Both apps block a domain for
    /// every type, so a block rule limited to some types is skipped, and an
    /// exception limited to some types counts for all of them: either way the
    /// app blocks less than the list, never more.
    private static let requestTypes: Set<Substring> = [
        "script", "image", "stylesheet", "xmlhttprequest", "subdocument", "ping",
        "media", "font", "object", "other", "websocket",
    ]

    static func parse(_ text: String) -> BlockList {
        var anywhere = Set<String>()
        var thirdParty = Set<String>()
        var allowedEverywhere = Set<String>()
        var allowedFirstParty = Set<String>()
        var allowedOn: [String: Set<String>] = [:]
        var allowedPages = Set<String>()
        var version: String?

        text.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("!") {
                if version == nil { version = headerValue(line, prefix: "! Version:") }
                return
            }
            guard let rule = DomainRule(line.lowercased()) else { return }

            if !rule.exception {
                var onlyThirdParty = false
                for option in rule.options {
                    if option == "third-party" || option == "3p" {
                        onlyThirdParty = true
                    } else if option != "all" && option != "important" {
                        // Some request types only, popups, page blocks,
                        // one-site rules, redirects: not ours.
                        return
                    }
                }
                if onlyThirdParty { thirdParty.insert(rule.domain) } else { anywhere.insert(rule.domain) }
                return
            }

            if rule.options.isEmpty {
                allowedEverywhere.insert(rule.domain)
                return
            }
            if let domains = rule.options.first(where: { $0.hasPrefix("domain=") }) {
                let sites = domains.dropFirst("domain=".count)
                    .split(separator: "|")
                    // Only plain names: they go into the WebKit rule list as text.
                    .filter { !$0.isEmpty && $0.allSatisfy(DomainRule.isDomainCharacter) }
                    .map(String.init)
                if !sites.isEmpty { allowedOn[rule.domain, default: []].formUnion(sites) }
            } else if rule.options.contains("document") {
                allowedPages.insert(rule.domain)
            } else if rule.options.contains("~third-party") || rule.options.contains("1p") {
                allowedFirstParty.insert(rule.domain)
            } else if rule.options.contains(where: { requestTypes.contains($0) || $0 == "third-party" || $0 == "3p" }) {
                allowedEverywhere.insert(rule.domain)
            }
            // Element hiding and the like: nothing to undo here.
        }

        return BlockList(
            anywhere: anywhere,
            thirdParty: thirdParty,
            allowedEverywhere: allowedEverywhere,
            allowedFirstParty: allowedFirstParty,
            allowedOn: allowedOn,
            allowedPages: allowedPages,
            version: version
        )
    }

    /// `||domain^` or `@@||domain^`, with the options after `$`.
    private struct DomainRule {
        let exception: Bool
        let domain: String
        let options: [Substring]

        init?(_ line: String) {
            var rest = Substring(line)
            exception = rest.hasPrefix("@@")
            if exception { rest = rest.dropFirst(2) }
            guard rest.hasPrefix("||") else { return nil }
            rest = rest.dropFirst(2)
            guard let caret = rest.firstIndex(of: "^") else { return nil }
            let name = rest[..<caret]
            guard !name.isEmpty, name.allSatisfy(Self.isDomainCharacter) else { return nil }
            let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard trimmed.contains(".") else { return nil }
            domain = trimmed
            let after = rest[rest.index(after: caret)...]
            if after.isEmpty {
                options = []
            } else if after.hasPrefix("$") {
                options = after.dropFirst().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces)[...] }
                    .filter { !$0.isEmpty }
            } else {
                // Anything after the separator is a path: not a whole-domain rule.
                return nil
            }
        }

        static func isDomainCharacter(_ character: Character) -> Bool {
            character.isASCII && (character.isLetter || character.isNumber || character == "." || character == "-" || character == "_")
        }
    }

    /// `! Version: 1` and Peter Lowe's `!Version: 1` both name a value.
    private static func headerValue(_ line: String, prefix: String) -> String? {
        let name = prefix.drop(while: { $0 == "!" }).trimmingCharacters(in: .whitespaces)
        let rest = line.drop(while: { $0 == "!" }).drop(while: { $0 == " " || $0 == "\t" })
        guard rest.lowercased().hasPrefix(name.lowercased()) else { return nil }
        let value = rest.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    // MARK: - Hosts

    private static func normalized(_ host: String) -> String {
        var value = host.lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }

    /// `a.b.example.com`, `b.example.com`, `example.com`: never the bare top-level domain.
    static func suffixes(of host: String) -> [String] {
        var result: [String] = []
        var rest = Substring(host)
        while let dot = rest.firstIndex(of: ".") {
            result.append(String(rest))
            rest = rest[rest.index(after: dot)...]
        }
        return result
    }

    private static func matchesSuffix(_ host: String, _ set: Set<String>) -> Bool {
        guard !set.isEmpty else { return false }
        return suffixes(of: host).contains(where: set.contains)
    }

    /// Second-level labels that are part of the suffix under a two-letter
    /// country domain: `co` in `co.uk`, `com` in `com.au`. Only these keep
    /// three labels in a site name, so a short site name such as `zdf` in
    /// `zdf.de` stays a site of its own.
    private static let genericSecondLevelLabels: Set<String> = [
        "co", "com", "org", "net", "ac", "gov", "edu", "or", "ne", "go", "mil", "gob", "nom", "sch",
    ]

    /// Complete suffixes whose second-level label is part of the suffix only
    /// under that exact country domain: `id.au`, `asn.au`. The same label is a
    /// normal site name under every other country domain, so `cdn.id.de` stays
    /// a part of `id.de`.
    private static let countrySecondLevelSuffixes: Set<String> = ["id.au", "asn.au"]

    /// Whether two hosts belong to the same site, for third-party rules.
    ///
    /// shortcut: compares the last two labels, or three when the last label is
    /// a two-letter country domain and the one before it is a generic
    /// second-level label such as `co` in `co.uk`, or when the last two labels
    /// are one of the complete suffixes listed separately such as `id.au`,
    /// instead of reading the Public Suffix List. Both hosts of one site share
    /// their last two labels, so the rule never splits a site in two; two sites
    /// under a public suffix that isn't listed here count as one, which only
    /// makes a rule not fire. A trailing root dot is ignored, and an IP
    /// address is compared as a whole: it has no site labels to share.
    static func isSameSite(_ a: String, _ b: String) -> Bool {
        site(of: a) == site(of: b)
    }

    /// IPv4 dotted quad: a whole address, never a site name.
    private static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            !part.isEmpty && part.count <= 3 && part.allSatisfy { $0.isNumber }
        }
    }

    private static func site(of host: String) -> String {
        // A trailing dot is the DNS root: `www.example.com.` is `www.example.com`.
        let name = normalized(host)
        // An address has no labels to share with another: `192.168.0.1` and
        // `10.0.0.1` stay apart, as do two IPv6 addresses (whose host keeps
        // its colons, with or without brackets).
        if name.isEmpty || name.contains(":") || isIPv4(name) { return name }
        let labels = name.split(separator: ".")
        guard labels.count > 2 else { return name }
        let countryDomain = labels[labels.count - 1].count == 2
        let genericSecondLevel = genericSecondLevelLabels.contains(String(labels[labels.count - 2]))
        let completeSuffix = countrySecondLevelSuffixes.contains(labels.suffix(2).joined(separator: "."))
        let keep = (countryDomain && genericSecondLevel) || completeSuffix ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }

    // MARK: - WebKit rules

    /// Resource types the rules apply to. Pages themselves ("document",
    /// "popup") are never blocked, so a tapped link always opens.
    private static let resourceTypes = ["image", "style-sheet", "script", "font", "raw", "svg-document", "media", "ping"]

    /// The list as a WebKit content rule list: blocks first, exceptions after,
    /// because `ignore-previous-rules` only undoes rules above it.
    func contentRuleListJSON() -> String {
        var rules: [String] = []
        rules.reserveCapacity(ruleCount + allowedOn.count + 16)

        func filter(_ domain: String) -> String {
            "^[^:]+://+([^:/]+\\\\.)?" + domain.replacingOccurrences(of: ".", with: "\\\\.") + "[:/]"
        }
        func quoted(_ values: [String]) -> String {
            "[" + values.map { "\"*\($0)\"" }.joined(separator: ",") + "]"
        }
        let types = "[" + Self.resourceTypes.map { "\"\($0)\"" }.joined(separator: ",") + "]"

        for domain in anywhere.sorted() {
            rules.append(#"{"trigger":{"url-filter":"\#(filter(domain))","resource-type":\#(types)},"action":{"type":"block"}}"#)
        }
        for domain in thirdParty.sorted() {
            rules.append(#"{"trigger":{"url-filter":"\#(filter(domain))","resource-type":\#(types),"load-type":["third-party"]},"action":{"type":"block"}}"#)
        }
        for domain in allowedEverywhere.sorted() {
            rules.append(#"{"trigger":{"url-filter":"\#(filter(domain))"},"action":{"type":"ignore-previous-rules"}}"#)
        }
        for domain in allowedFirstParty.sorted() {
            rules.append(#"{"trigger":{"url-filter":"\#(filter(domain))","load-type":["first-party"]},"action":{"type":"ignore-previous-rules"}}"#)
        }
        for (domain, sites) in allowedOn.sorted(by: { $0.key < $1.key }) {
            rules.append(#"{"trigger":{"url-filter":"\#(filter(domain))","if-domain":\#(quoted(sites.sorted()))},"action":{"type":"ignore-previous-rules"}}"#)
        }
        if !allowedPages.isEmpty {
            rules.append(#"{"trigger":{"url-filter":".*","if-domain":\#(quoted(allowedPages.sorted()))},"action":{"type":"ignore-previous-rules"}}"#)
        }
        return "[" + rules.joined(separator: ",") + "]"
    }
}

/// The parsed lists from the last load, kept so a launch reads them back
/// instead of parsing the list texts again. WebKit's compiled rules already
/// protect the first page; the parsed lists are what the blocked count reads.
///
/// The file is lines of UTF-8 (no rule contains a line break), each set as its
/// size and then its entries, followed by an FNV-1a hash of all of it. It is
/// only used when its format and key match exactly; the key names every input
/// of the parse, so anything else means the lists are parsed from their texts.
enum ParsedListsCache {
    /// Raise when the layout or what the parser produces changes.
    static let format = 1
    private static let magic = "zsync-parsed-lists"

    /// Everything a load's result depends on: this build of the app (its
    /// parser) and the size and modification time of each list file, bundled
    /// or downloaded. A list update writes a new file, so it changes the key.
    static func key(appVersion: String, files: [(name: String, url: URL?)]) -> String {
        var key = "app \(appVersion)"
        for (name, url) in files {
            key += " \(name)="
            if let url,
               let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attributes[.size] as? NSNumber,
               let modified = attributes[.modificationDate] as? Date {
                key += "\(size.int64Value):\(modified.timeIntervalSince1970)"
            } else {
                key += "-"
            }
        }
        return key
    }

    /// The cached lists for `key`, or nil when the file is missing, stale or damaged.
    static func read(_ file: URL, key: String) -> [String: BlockList]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return decode(data, key: key)
    }

    /// Written to a temporary file and renamed over the cache, so a reader
    /// never sees half a file.
    @discardableResult
    static func write(_ file: URL, key: String, lists: [String: BlockList]) -> Bool {
        guard let data = encode(key: key, lists: lists) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Nil when a value holds a line break, which would shift every line after it.
    static func encode(key: String, lists: [String: BlockList]) -> Data? {
        var lines: [String] = ["\(magic) \(format)", key, String(lists.count)]
        func strings<S: Collection>(_ values: S) where S.Element == String {
            lines.append(String(values.count))
            lines.append(contentsOf: values)
        }
        for (id, list) in lists.sorted(by: { $0.key < $1.key }) {
            lines.append(id)
            if let version = list.version {
                lines.append("1")
                lines.append(version)
            } else {
                lines.append("0")
            }
            strings(list.anywhere)
            strings(list.thirdParty)
            strings(list.allowedEverywhere)
            strings(list.allowedFirstParty)
            lines.append(String(list.allowedOn.count))
            for (domain, sites) in list.allowedOn {
                lines.append(domain)
                strings(sites)
            }
            strings(list.allowedPages)
        }
        guard !lines.contains(where: { $0.utf8.contains(UInt8(ascii: "\n")) }) else { return nil }
        var data = Data((lines.joined(separator: "\n") + "\n").utf8)
        var hash = checksum(data[...]).bigEndian
        withUnsafeBytes(of: &hash) { data.append(contentsOf: $0) }
        return data
    }

    /// Nil for anything but a whole file of this format and `key`: a damaged
    /// file is a miss, never a crash.
    static func decode(_ data: Data, key: String) -> [String: BlockList]? {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { return nil }
        let end = bytes.count - 8
        let stored = bytes[end...].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard checksum(bytes[..<end]) == stored else { return nil }
        var reader = Lines(bytes: bytes, end: end)
        guard reader.next() == "\(magic) \(format)", reader.next() == key, let count = reader.count() else { return nil }

        var lists: [String: BlockList] = [:]
        for _ in 0..<count {
            // Read in the order `encode` wrote them.
            guard let id = reader.next(), let flag = reader.next() else { return nil }
            let version: String?
            switch flag {
            case "0": version = nil
            case "1":
                guard let value = reader.next() else { return nil }
                version = value
            default: return nil
            }
            guard let anywhere = reader.strings(),
                  let thirdParty = reader.strings(),
                  let allowedEverywhere = reader.strings(),
                  let allowedFirstParty = reader.strings(),
                  let domains = reader.count() else { return nil }
            var allowedOn: [String: Set<String>] = [:]
            for _ in 0..<domains {
                guard let domain = reader.next(), let sites = reader.strings() else { return nil }
                allowedOn[domain] = sites
            }
            guard let allowedPages = reader.strings() else { return nil }
            lists[id] = BlockList(
                anywhere: anywhere,
                thirdParty: thirdParty,
                allowedEverywhere: allowedEverywhere,
                allowedFirstParty: allowedFirstParty,
                allowedOn: allowedOn,
                allowedPages: allowedPages,
                version: version
            )
        }
        // Anything left over means the counts and the lines disagree.
        guard reader.atEnd else { return nil }
        return lists
    }

    /// FNV-1a, 64 bits: any changed byte changes it.
    static func checksum<C: Collection>(_ bytes: C) -> UInt64 where C.Element == UInt8 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    /// Reads the body line by line; every read past its end is nil.
    private struct Lines {
        let bytes: [UInt8]
        let end: Int
        var position = 0

        var atEnd: Bool { position == end }

        mutating func next() -> String? {
            var stop = position
            while stop < end, bytes[stop] != UInt8(ascii: "\n") { stop += 1 }
            guard stop < end else { return nil }
            let value = String(decoding: bytes[position..<stop], as: UTF8.self)
            position = stop + 1
            return value
        }

        /// A size; each entry takes at least one byte, so a damaged one can't
        /// ask for more than the file holds.
        mutating func count() -> Int? {
            guard let line = next(), let count = Int(line), count >= 0, count <= end - position else { return nil }
            return count
        }

        mutating func strings() -> Set<String>? {
            guard let count = count() else { return nil }
            var result = Set<String>(minimumCapacity: count)
            for _ in 0..<count {
                guard let value = next() else { return nil }
                result.insert(value)
            }
            return result
        }
    }
}
