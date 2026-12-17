import XCTest

@testable import ZenCompanion

/// Hermetic read-side and request-shape tests for the injectable Sync
/// transport. Uses `FakeSyncTransport` (no network) and the recorded HTTP
/// exchanges in `shared/contract/http/` where a status/header vector is
/// available. Envelopes are built with the real crypto and fixed keys.
final class SyncTransportTests: XCTestCase {
    private let defaultKeys = SyncCrypto.KeyBundle(
        encryptionKey: Data(repeating: 0x11, count: 32),
        hmacKey: Data(repeating: 0x22, count: 32)
    )

    private let spacesKeys = SyncCrypto.KeyBundle(
        encryptionKey: Data(repeating: 0x33, count: 32),
        hmacKey: Data(repeating: 0x44, count: 32)
    )

    private func makeCreds() -> TokenServerCreds {
        TokenServerCreds(
            uid: "uid-1",
            apiEndpoint: "https://sync.example.com/1.0/sync/1.5",
            hawkID: "hawk-id",
            hawkKey: Data("hawk-key".utf8),
            expiresAt: Date(timeIntervalSince1970: 4_000_000_000)
        )
    }

    private func makeClient(
        defaultKeys: SyncCrypto.KeyBundle? = nil,
        collectionKeys: [String: SyncCrypto.KeyBundle] = [:],
        transport: SyncHTTPTransport
    ) -> SyncClient {
        SyncClient(
            creds: makeCreds(),
            defaultKeys: defaultKeys ?? self.defaultKeys,
            collectionKeys: collectionKeys,
            transport: transport
        )
    }

    // MARK: - Fixture loader

    /// The loader's static name list must track `shared/contract/http/` and
    /// every recording must declare contract 1 with a matching id
    /// (SPEC §7.3). The loader fatalErrors loudly on drift; the explicit
    /// asserts below double-check.
    func testHTTPFixtureLoaderTracksDirectory() {
        XCTAssertEqual(HTTPFixtures.all.count, 12, "recording list must track shared/contract/http")
        for name in HTTPFixtures.all {
            let obj = HTTPFixtures.json(name)
            XCTAssertEqual(obj["contract"] as? Int, 1, name)
            XCTAssertEqual(obj["id"] as? String, name, name)
            XCTAssertNotNil(obj["purpose"], "\(name) must document its purpose")
            XCTAssertNotNil(obj["input"], "\(name) must carry the recorded request")
            let response = HTTPFixtures.response(name)
            XCTAssertNotNil(response["status"] as? Int, "\(name) must record a response status")
        }
    }

    // MARK: - Pagination

    /// Two pages follow `X-Weave-Next-Offset`; the second request must carry
    /// the recorded offset (SPEC §7.3, recordings page1/page2).
    func testGetRecordsFollowsNextOffsetAcrossTwoPages() async throws {
        let page1 = HTTPFixtures.response("http-get-pagination-page1")
        let page2 = HTTPFixtures.response("http-get-pagination-page2")
        let transport = FakeSyncTransport()
        transport.stubs = [
            stub(page1, body: listBody([["id": "a"]])),
            stub(page2, body: listBody([["id": "b"]])),
        ]
        let client = makeClient(transport: transport)

        let records = try await client.getRecords(collection: "spaces")

        XCTAssertEqual(records.compactMap { $0["id"] as? String }, ["a", "b"])
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertTrue(
            transport.requests[0].url.absoluteString.hasSuffix(requestPath("http-get-pagination-page1")),
            transport.requests[0].url.absoluteString
        )
        XCTAssertTrue(
            transport.requests[1].url.absoluteString.hasSuffix(requestPath("http-get-pagination-page2")),
            transport.requests[1].url.absoluteString
        )
        XCTAssertTrue(
            transport.requests[1].url.absoluteString.contains("offset=1700000200"),
            "second page must carry the encoded next offset"
        )
    }

    /// An unchanged next-offset token must stop pagination instead of looping
    /// (recording `http-get-stuck-offset`).
    func testGetRecordsStopsOnStuckOffset() async throws {
        let stuck = HTTPFixtures.response("http-get-stuck-offset")
        let transport = FakeSyncTransport()
        transport.stubs = [
            stub(stuck, body: listBody([["id": "a"]])),
            stub(stuck, body: listBody([["id": "b"]])),
        ]
        let client = makeClient(transport: transport)

        let records = try await client.getRecords(collection: "spaces")

        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(transport.requests.count, 2, "stuck token must stop after the follow-up page")
        XCTAssertTrue(transport.requests[1].url.absoluteString.contains("offset=1700000200"))
    }

    /// An empty page with a next-offset token does not end the collection: the
    /// read follows the offset (SPEC §7.5 rule 2, §7.6 rule 2) so a write never
    /// plans from a read that stopped early. A terminal empty page ends it.
    func testGetRecordsFollowsEmptyPageWithNextOffset() async throws {
        let page1 = HTTPFixtures.response("http-get-pagination-page1")
        let transport = FakeSyncTransport()
        transport.stubs = [
            stub(page1, body: listBody([])),
            .init(status: 200, body: listBody([["id": "b"]])),
        ]
        let client = makeClient(transport: transport)

        let records = try await client.getRecords(collection: "spaces")

        XCTAssertEqual(records.compactMap { $0["id"] as? String }, ["b"])
        XCTAssertEqual(transport.requests.count, 2, "an empty page with a next offset is followed")
        XCTAssertTrue(
            transport.requests[1].url.absoluteString.contains("offset=1700000200"),
            "the follow-up request must carry the next offset"
        )
    }

    /// An empty page without a next offset completes the read.
    func testGetRecordsStopsOnTerminalEmptyPage() async throws {
        let transport = FakeSyncTransport()
        transport.stubs = [.init(status: 200, body: listBody([]))]
        let client = makeClient(transport: transport)

        let records = try await client.getRecords(collection: "spaces")

        XCTAssertTrue(records.isEmpty)
        XCTAssertEqual(transport.requests.count, 1, "a terminal empty page ends the read")
    }

    /// Hard cap: never fetch more than 50 pages even if the server always
    /// signals another page.
    func testGetRecordsStopsAtFiftyPageCap() async throws {
        let transport = FakeSyncTransport()
        transport.responder = { index, _ in
            .init(
                status: 200,
                headers: ["X-Weave-Next-Offset": "1700000\(index)"],
                body: self.listBody([["id": "r\(index)"]])
            )
        }
        let client = makeClient(transport: transport)

        let records = try await client.getRecords(collection: "spaces")

        XCTAssertEqual(transport.requests.count, 50, "pagination must stop at the 50-page cap")
        XCTAssertEqual(records.count, 50)
    }

    // MARK: - Recent records

    func testGetRecentRecordsUsesNewestPageQuery() async throws {
        let transport = FakeSyncTransport()
        transport.stubs = [.init(status: 200, body: listBody([["id": "r"]]))]
        let client = makeClient(transport: transport)

        let records = try await client.getRecentRecords(collection: "spaces", limit: 5)

        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.requests[0].method, "GET")
        XCTAssertTrue(
            transport.requests[0].url.absoluteString.hasSuffix("/storage/spaces?full=1&limit=5&sort=newest"),
            transport.requests[0].url.absoluteString
        )
    }

    // MARK: - Error mapping

    /// 404 on a collection read yields an empty list, not an error
    /// (recording `http-get-404`).
    func testMissingCollectionReturnsEmpty() async throws {
        let transport = FakeSyncTransport()
        transport.stubs = [stub(HTTPFixtures.response("http-get-404"))]
        let client = makeClient(transport: transport)

        let records = try await client.getRecords(collection: "spaces")

        XCTAssertTrue(records.isEmpty)
        XCTAssertEqual(transport.requests.count, 1)
    }

    /// A 500 carrying Hawk clock-skew material must surface both headers in
    /// the error detail (recording `http-get-500-hawk`).
    func testServerErrorCarriesHawkHeadersInDetail() async throws {
        let response = HTTPFixtures.response("http-get-500-hawk")
        let headers = try XCTUnwrap(response["headers"] as? [String: String])
        let transport = FakeSyncTransport()
        transport.stubs = [stub(response)]
        let client = makeClient(transport: transport)

        do {
            _ = try await client.getRecords(collection: "spaces")
            XCTFail("expected a network error")
        } catch let error as SyncError {
            guard case .network(let detail) = error else {
                return XCTFail("expected SyncError.network, got \(error)")
            }
            XCTAssertTrue(detail.contains("HTTP 500 GET /storage/spaces"), detail)
            for name in ["WWW-Authenticate", "X-Timestamp"] {
                let value = try XCTUnwrap(headers[name])
                XCTAssertTrue(detail.contains("\(name): \(value)"), detail)
            }
        }
    }

    /// Transport failures propagate without retry.
    func testTransportErrorPropagatesWithoutRetry() async throws {
        let transport = FakeSyncTransport()
        transport.stubs = [.init(error: URLError(.timedOut))]
        let client = makeClient(transport: transport)

        do {
            _ = try await client.getRecords(collection: "spaces")
            XCTFail("expected a transport error")
        } catch {
            XCTAssertTrue(error is URLError, "expected URLError, got \(error)")
        }
        XCTAssertEqual(transport.requests.count, 1, "transport errors must not be retried here")
    }

    // MARK: - Endpoint scheme enforcement

    /// A non-HTTPS api endpoint fails closed before any request reaches the
    /// transport (SPEC §7).
    func testSyncClientRejectsInsecureEndpoint() async throws {
        let transport = FakeSyncTransport()
        let client = SyncClient(
            creds: TokenServerCreds(
                uid: "uid-1",
                apiEndpoint: "http://example.test/1.5/abc",
                hawkID: "hawk-id",
                hawkKey: Data("hawk-key".utf8),
                expiresAt: Date(timeIntervalSince1970: 4_000_000_000)
            ),
            defaultKeys: defaultKeys,
            collectionKeys: [:],
            transport: transport
        )

        do {
            _ = try await client.infoCollections()
            XCTFail("expected the insecure-endpoint error")
        } catch let error as SyncError {
            guard case .network(let detail) = error else {
                return XCTFail("expected SyncError.network, got \(error)")
            }
            XCTAssertEqual(detail, "insecure sync endpoint")
        }
        XCTAssertTrue(transport.requests.isEmpty, "no request may reach the transport")
    }

    // MARK: - Collection keys bootstrap

    /// Missing payload → PUT fresh keys (default bundle only) → re-read.
    /// The generated keys are random, so only their structure and lengths
    /// are asserted; the re-read keys are fixed and must be installed.
    func testKeysBootstrapWritesDefaultBundleThenReReads() async throws {
        let missing = HTTPFixtures.response("http-keys-missing")
        let kB = Data(repeating: 0xAB, count: 32)
        let syncKeys = SyncCrypto.syncKeyBundle(fromKB: kB)
        let reRead = SyncCrypto.KeyBundle(
            encryptionKey: Data(repeating: 0x07, count: 32),
            hmacKey: Data(repeating: 0x09, count: 32)
        )
        let reReadPayload = try envelope(
            [
                "default": [
                    reRead.encryptionKey.base64EncodedString(),
                    reRead.hmacKey.base64EncodedString(),
                ],
                "collections": [:] as [String: Any],
            ],
            keys: syncKeys
        )

        let transport = FakeSyncTransport()
        transport.stubs = [
            stub(missing, body: jsonBody([:])),
            .init(status: 200, body: Data()),
            .init(status: 200, body: jsonBody(["payload": reReadPayload])),
        ]

        let client = try await SyncClient(creds: makeCreds(), kB: kB, transport: transport)

        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertEqual(transport.requests[0].method, "GET")
        XCTAssertEqual(transport.requests[1].method, "PUT")
        XCTAssertEqual(transport.requests[2].method, "GET")
        for request in transport.requests {
            XCTAssertTrue(request.url.absoluteString.hasSuffix("/storage/crypto/keys"), request.url.absoluteString)
        }

        let putBody = try bodyJSON(transport.requests[1].body)
        let payload = try XCTUnwrap(putBody["payload"] as? String)
        let plaintext = try decrypted(payload, keys: syncKeys)
        let defaults = try XCTUnwrap(plaintext["default"] as? [Any])
        XCTAssertEqual(defaults.count, 2)
        let enc = try XCTUnwrap(defaults[0] as? String)
        let hmac = try XCTUnwrap(defaults[1] as? String)
        XCTAssertEqual(try XCTUnwrap(Data(base64Encoded: enc)).count, 32)
        XCTAssertEqual(try XCTUnwrap(Data(base64Encoded: hmac)).count, 32)
        XCTAssertEqual((plaintext["collections"] as? [String: Any])?.isEmpty, true)

        let installed = await client.keys(for: "spaces")
        XCTAssertEqual(installed.encryptionKey, reRead.encryptionKey)
        XCTAssertEqual(installed.hmacKey, reRead.hmacKey)
    }

    /// A keys payload whose `collections` value is not a bundle map leaves
    /// the override map empty and the default bundle in effect.
    func testKeysPayloadWithMalformedCollectionsYieldsEmptyOverrides() async throws {
        let kB = Data(repeating: 0xCD, count: 32)
        let syncKeys = SyncCrypto.syncKeyBundle(fromKB: kB)
        let payload = try envelope(
            [
                "default": [
                    defaultKeys.encryptionKey.base64EncodedString(),
                    defaultKeys.hmacKey.base64EncodedString(),
                ],
                "collections": "not-a-map",
            ],
            keys: syncKeys
        )
        let transport = FakeSyncTransport()
        transport.stubs = [.init(status: 200, body: jsonBody(["payload": payload]))]

        let client = try await SyncClient(creds: makeCreds(), kB: kB, transport: transport)

        let keys = await client.keys(for: "spaces")
        XCTAssertEqual(keys.encryptionKey, defaultKeys.encryptionKey)
        XCTAssertEqual(keys.hmacKey, defaultKeys.hmacKey)
    }

    /// Per-collection bundles take precedence over the default bundle.
    func testPerCollectionKeysOverrideDefault() async throws {
        let kB = Data(repeating: 0xEF, count: 32)
        let syncKeys = SyncCrypto.syncKeyBundle(fromKB: kB)
        let payload = try envelope(
            [
                "default": [
                    defaultKeys.encryptionKey.base64EncodedString(),
                    defaultKeys.hmacKey.base64EncodedString(),
                ],
                "collections": [
                    "spaces": [
                        spacesKeys.encryptionKey.base64EncodedString(),
                        spacesKeys.hmacKey.base64EncodedString(),
                    ]
                ],
            ],
            keys: syncKeys
        )
        let transport = FakeSyncTransport()
        transport.stubs = [.init(status: 200, body: jsonBody(["payload": payload]))]

        let client = try await SyncClient(creds: makeCreds(), kB: kB, transport: transport)

        let spaces = await client.keys(for: "spaces")
        XCTAssertEqual(spaces.encryptionKey, spacesKeys.encryptionKey)
        XCTAssertEqual(spaces.hmacKey, spacesKeys.hmacKey)
        let tabs = await client.keys(for: "tabs")
        XCTAssertEqual(tabs.encryptionKey, defaultKeys.encryptionKey)
        XCTAssertEqual(tabs.hmacKey, defaultKeys.hmacKey)
    }

    // MARK: - Writes

    /// PUT shape (recording `http-put-200`): percent-encoded braced id,
    /// `{"payload": "<envelope JSON string>"}` body, Hawk auth, and a
    /// cleartext round-trip through the real crypto.
    func testPutRecordRequestShapeAndCleartextRoundTrip() async throws {
        let transport = FakeSyncTransport()
        transport.stubs = [stub(HTTPFixtures.response("http-put-200"))]
        let client = makeClient(transport: transport)

        try await client.putRecord(collection: "spaces", id: "{abc}", object: ["foo": "bar", "n": 1])

        XCTAssertEqual(transport.requests.count, 1)
        let request = transport.requests[0]
        XCTAssertEqual(request.method, "PUT")
        XCTAssertTrue(
            request.url.absoluteString.hasSuffix("/storage/spaces/%7Babc%7D"),
            request.url.absoluteString
        )
        XCTAssertEqual(request.headers["Content-Type"], "application/json")
        XCTAssertEqual(request.headers["User-Agent"], FxAClient.userAgent)
        let authorization = try XCTUnwrap(request.headers["Authorization"])
        XCTAssertTrue(authorization.hasPrefix("Hawk "), authorization)
        XCTAssertTrue(authorization.contains("id=\"hawk-id\""), authorization)
        XCTAssertTrue(authorization.contains("hash=\""), "body-bearing requests must sign the payload")

        let body = try bodyJSON(request.body)
        XCTAssertEqual(body.count, 1, "the PUT body carries exactly the payload envelope")
        let payload = try XCTUnwrap(body["payload"] as? String)
        let cleartext = try decrypted(payload, keys: defaultKeys)
        XCTAssertEqual(cleartext["foo"] as? String, "bar")
        XCTAssertEqual(cleartext["n"] as? Int, 1)
    }

    /// Tombstones are encrypted cleartext `{id, deleted: <boolean true>}`.
    func testPutTombstoneEncryptsDeletedBoolean() async throws {
        let transport = FakeSyncTransport()
        transport.stubs = [stub(HTTPFixtures.response("http-put-200"))]
        let client = makeClient(transport: transport)

        try await client.putTombstone(collection: "spaces", id: "tab-1")

        let body = try bodyJSON(transport.requests[0].body)
        let payload = try XCTUnwrap(body["payload"] as? String)
        let cleartext = try decrypted(payload, keys: defaultKeys)
        XCTAssertEqual(cleartext["id"] as? String, "tab-1")
        let deleted = try XCTUnwrap(cleartext["deleted"] as? Bool)
        XCTAssertTrue(deleted)
        if let number = cleartext["deleted"] as? NSNumber {
            XCTAssertEqual(CFGetTypeID(number), CFBooleanGetTypeID(), "deleted must be a JSON boolean")
        }
    }

    /// Production byte-identity: without an explicit condition, no request
    /// carries `X-If-Unmodified-Since` (SPEC §7.2 legacy unconditional form).
    func testRequestsCarryNoConditionalHeaderByDefault() async throws {
        let transport = FakeSyncTransport()
        transport.stubs = [
            .init(status: 200, body: listBody([["id": "r"]])),
            stub(HTTPFixtures.response("http-put-200")),
        ]
        let client = makeClient(transport: transport)

        _ = try await client.getRecentRecords(collection: "spaces", limit: 5)
        try await client.putRecord(collection: "spaces", id: "id-1", object: ["a": 1])

        XCTAssertEqual(transport.requests.count, 2)
        for request in transport.requests {
            for name in request.headers.keys {
                XCTAssertNotEqual(name.lowercased(), "x-if-unmodified-since", request.method)
            }
        }
    }

    // MARK: - AccountStore seam

    /// `AccountStore.transport` is the injection point production code uses
    /// when it constructs `FxAClient`/`SyncClient` in `connect()`.
    func testAccountStoreTransportSeamFeedsConnect() async throws {
        let previousSecure = AccountStore.secureStore
        let previousFiles = AccountStore.fileStore
        let previousTransport = AccountStore.transport
        let secure = StubSecureStore()
        let transport = FakeSyncTransport()
        transport.stubs = [.init(status: 401, body: jsonBody(["message": "denied"]))]
        AccountStore.secureStore = secure
        AccountStore.fileStore = StubFileStore()
        AccountStore.transport = transport
        defer {
            AccountStore.clear()
            AccountStore.secureStore = previousSecure
            AccountStore.fileStore = previousFiles
            AccountStore.transport = previousTransport
        }

        try AccountStore.save(
            AccountSnapshot(
                email: "a@b.c",
                uid: "u1",
                sessionTokenHex: String(repeating: "01", count: 32),
                kBHex: String(repeating: "ab", count: 32)
            )
        )

        do {
            _ = try await AccountStore.connect()
            XCTFail("expected the stubbed auth failure")
        } catch {
            // Expected: the fake transport answers 401 on every FxA call.
        }

        XCTAssertFalse(transport.requests.isEmpty, "connect() must use the injected transport")
        XCTAssertTrue(
            transport.requests.allSatisfy { $0.url.host == "oauth.accounts.firefox.com" || $0.url.host == "api.accounts.firefox.com" },
            transport.requests.map(\.url.absoluteString).joined(separator: ", ")
        )
    }

    // MARK: - Expired credentials and sign-out races

    /// A storage 401 drops the cached token-server credentials and runs the
    /// operation once more with fresh ones, so an early server-side expiry
    /// no longer fails every refresh until the cached credentials time out.
    func testStorage401RefreshesCredentialsAndRetriesOnce() async throws {
        let server = FxAAndSyncServer(kB: accountKB, storageKeys: defaultKeys)
        server.storage401Remaining = 1
        try installAccount(transport: server)
        defer { restoreAccountStore() }

        _ = try await SpacesSyncService.loadSnapshot()

        XCTAssertEqual(server.tokenServerCalls, 2, "the 401 must force a fresh token-server exchange")
        XCTAssertEqual(server.storage401Remaining, 0)
    }

    /// Rename, move and pin go through the same credential refresh as the
    /// other sync entry points.
    func testRenameMoveAndPinRetryAfterStorage401() async throws {
        let server = FxAAndSyncServer(kB: accountKB, storageKeys: defaultKeys)
        try installAccount(transport: server)
        defer { restoreAccountStore() }

        let ops: [() async throws -> Void] = [
            { try await SpacesSyncService.renameTab(id: "t1", label: "Work") },
            { try await SpacesSyncService.moveTab(id: "t1", toFolder: nil, in: "space-1") },
            { try await SpacesSyncService.pinTab(id: "t1", in: "space-1") },
        ]
        for op in ops {
            AccountStore.invalidateCreds()
            let before = server.tokenServerCalls
            server.storage401Remaining = 1

            // The empty collection has no t1, so the retried write ends in a conflict.
            do {
                try await op()
                XCTFail("expected SyncError.conflict")
            } catch let error as SyncError {
                guard case .conflict = error else { return XCTFail("expected .conflict, got \(error)") }
            }
            XCTAssertEqual(server.tokenServerCalls, before + 2, "the 401 must force a fresh token-server exchange")
            XCTAssertEqual(server.storage401Remaining, 0)
        }
    }

    /// A 401 that persists after the refresh surfaces instead of looping. It
    /// must not sign the user out: the retry fetched new credentials through
    /// the session, which proves the session is alive.
    func testPersistentStorage401SurfacesAfterOneRetry() async throws {
        let server = FxAAndSyncServer(kB: accountKB, storageKeys: defaultKeys)
        server.storage401Remaining = 10
        try installAccount(transport: server)
        defer { restoreAccountStore() }
        let invalidated = expectation(forNotification: .zenCompanionSessionInvalidated, object: nil)
        invalidated.isInverted = true

        do {
            _ = try await SpacesSyncService.loadSnapshot()
            XCTFail("expected SyncError.unauthorized")
        } catch let error as SyncError {
            guard case .unauthorized = error else { return XCTFail("expected .unauthorized, got \(error)") }
            XCTAssertFalse(error.isSessionInvalid)
        }
        await fulfillment(of: [invalidated], timeout: 0.2)
        XCTAssertEqual(server.tokenServerCalls, 2)
    }

    /// App launch after a password change: no cached credentials, so the auth
    /// server's errno 110 comes straight out of `connect()`.
    func testRejectedSessionOnConnectTellsTheAppToSignOut() async throws {
        let server = FxAAndSyncServer(kB: accountKB, storageKeys: defaultKeys)
        server.sessionRejected = true
        try installAccount(transport: server)
        defer { restoreAccountStore() }
        let invalidated = expectation(forNotification: .zenCompanionSessionInvalidated, object: nil)

        await assertSessionInvalidError { _ = try await SpacesSyncService.loadSnapshot() }

        await fulfillment(of: [invalidated], timeout: 1)
    }

    /// Password changed while the app runs: the cached credentials hit a
    /// storage 401 and the refresh finds the session dead.
    func testRejectedSessionDuringStorage401RetryTellsTheAppToSignOut() async throws {
        let server = FxAAndSyncServer(kB: accountKB, storageKeys: defaultKeys)
        try installAccount(transport: server)
        defer { restoreAccountStore() }
        _ = try await AccountStore.connect()
        server.sessionRejected = true
        server.storage401Remaining = 1
        let invalidated = expectation(forNotification: .zenCompanionSessionInvalidated, object: nil)

        await assertSessionInvalidError { _ = try await SpacesSyncService.loadSnapshot() }

        await fulfillment(of: [invalidated], timeout: 1)
    }

    /// Signing out revokes the session, so a request still in flight comes
    /// back rejected. That verdict is about the old sign-in and must not
    /// reach whatever the user is doing now.
    func testRejectionFromAnEarlierSignInIsIgnored() async throws {
        let server = FxAAndSyncServer(kB: accountKB, storageKeys: defaultKeys)
        server.sessionRejected = true
        server.onSessionRejected = { AccountStore.clear() }
        try installAccount(transport: server)
        defer { restoreAccountStore() }
        let invalidated = expectation(forNotification: .zenCompanionSessionInvalidated, object: nil)
        invalidated.isInverted = true

        await assertSessionInvalidError { _ = try await AccountStore.withClient { $0 } }

        await fulfillment(of: [invalidated], timeout: 0.2)
    }

    private func assertSessionInvalidError(_ operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("expected a session-invalid error")
        } catch {
            XCTAssertTrue((error as? SyncError)?.isSessionInvalid == true, "got \(error)")
        }
    }

    /// Signing out while credentials are being fetched must not leave them
    /// cached for the next account, and the fetch reports signed-out.
    func testSignOutDuringCredentialFetchDropsTheResult() async throws {
        let server = FxAAndSyncServer(kB: accountKB, storageKeys: defaultKeys)
        server.onTokenServer = { AccountStore.clear() }
        try installAccount(transport: server)
        defer { restoreAccountStore() }

        do {
            _ = try await AccountStore.connect()
            XCTFail("expected SyncError.notSignedIn")
        } catch let error as SyncError {
            guard case .notSignedIn = error else { return XCTFail("expected .notSignedIn, got \(error)") }
        }

        server.onTokenServer = nil
        try AccountStore.save(testAccount)
        _ = try await AccountStore.connect()
        XCTAssertEqual(server.tokenServerCalls, 2, "the dropped credentials must not be reused")
    }

    /// The app republishes its session for the share extension at launch,
    /// while the first refresh may already be in flight. That refresh, and
    /// the credentials it fetched, must survive: the account did not change.
    func testRepublishingTheSessionKeepsARunningFetchAndItsCredentials() async throws {
        let server = FxAAndSyncServer(kB: accountKB, storageKeys: defaultKeys)
        server.onTokenServer = { AccountStore.republishForShareExtension() }
        try installAccount(transport: server)
        defer { restoreAccountStore() }

        _ = try await AccountStore.connect()
        server.onTokenServer = nil
        AccountStore.republishForShareExtension()
        _ = try await AccountStore.connect()
        XCTAssertEqual(server.tokenServerCalls, 1, "the credentials stay cached across a republish")
    }

    // MARK: - Change check (SPEC §7 "Change check")

    /// `GET /info/collections` (recording `http-info-collections`): the
    /// recorded path, and every collection's time read as a number.
    func testInfoCollectionsReadsTheRecordedAnswer() async throws {
        let response = HTTPFixtures.response("http-info-collections")
        let body = try XCTUnwrap(response["body"] as? [String: Any])
        let transport = FakeSyncTransport()
        transport.stubs = [stub(response, body: jsonBody(body))]

        let times = try await makeClient(transport: transport).infoCollections()

        XCTAssertEqual(transport.requests.first?.method, "GET")
        XCTAssertTrue(
            transport.requests[0].url.absoluteString.hasSuffix(requestPath("http-info-collections")),
            transport.requests[0].url.absoluteString
        )
        XCTAssertEqual(times, body.compactMapValues { ($0 as? NSNumber)?.doubleValue })
        XCTAssertEqual(times["prefs"], 1_700_000_100.25)
    }

    /// The second quiet refresh of an unchanged account sends one request and
    /// hands back the cached snapshot as it was.
    func testQuietRefreshSkipsTheDownloadWhenNothingChanged() async throws {
        let server = try installChangeCheckServer()
        defer { restoreAccountStore() }

        let first = try await SpacesSyncService.refreshIfChanged()
        XCTAssertEqual(
            server.storagePaths.sorted(),
            ["/info/collections", "/storage/crypto/keys", "/storage/prefs", "/storage/spaces"]
        )
        server.clearLog()

        let second = try await SpacesSyncService.refreshIfChanged()

        XCTAssertEqual(server.storagePaths, ["/info/collections"])
        XCTAssertEqual(second, first, "the cached snapshot comes back as it was, fetch time included")
    }

    /// An account that doesn't sync Firefox settings has no `prefs`
    /// collection. It is missing from both answers, so the check still skips.
    func testQuietRefreshSkipsForAnAccountWithoutPrefs() async throws {
        let server = try installChangeCheckServer(withPrefs: false)
        defer { restoreAccountStore() }

        let first = try await SpacesSyncService.refreshIfChanged()
        XCTAssertTrue(server.storagePaths.contains("/storage/spaces"))
        server.clearLog()

        let second = try await SpacesSyncService.refreshIfChanged()

        XCTAssertEqual(server.storagePaths, ["/info/collections"])
        XCTAssertEqual(second, first)

        // Prefs that appear later are a change.
        try server.seedPrefs(keys: defaultKeys)
        server.clearLog()
        _ = try await SpacesSyncService.refreshIfChanged()
        XCTAssertTrue(server.storagePaths.contains("/storage/spaces"))
    }

    /// A new time on any collection the snapshot is built from means a full
    /// read. The keys are fetched again only when `crypto` changed.
    func testQuietRefreshDownloadsWhenAnyCollectionChanged() async throws {
        for changed in SpacesSyncService.snapshotCollections {
            let server = try installChangeCheckServer()
            _ = try await SpacesSyncService.refreshIfChanged()
            server.bump(changed)
            if changed == "spaces" { try server.seedSpace(name: "Renamed", keys: defaultKeys) }
            server.clearLog()

            let fresh = try await SpacesSyncService.refreshIfChanged()

            XCTAssertTrue(server.storagePaths.contains("/storage/spaces"), changed)
            XCTAssertTrue(server.storagePaths.contains("/storage/prefs"), changed)
            XCTAssertEqual(
                server.storagePaths.contains("/storage/crypto/keys"), changed == "crypto",
                "\(changed): the keys are reused only while crypto is unchanged"
            )
            XCTAssertEqual(fresh.spaces.first?.name, changed == "spaces" ? "Renamed" : "Space", changed)
            restoreAccountStore()
        }
    }

    /// A failed, unreadable or incomplete answer is never taken as
    /// "unchanged": the refresh reads everything, as it did before the check.
    func testQuietRefreshDownloadsWhenTheCheckFails() async throws {
        let cases: [(String, (ChangeCheckServer) -> Void)] = [
            ("HTTP 500", { $0.answerInfo(status: 500, body: Data()) }),
            ("not JSON", { $0.answerInfo(status: 200, body: Data("<html>".utf8)) }),
            ("not an object", { $0.answerInfo(status: 200, body: Data("[1, 2]".utf8)) }),
            ("prefs missing", { $0.hideFromInfo("prefs") }),
            ("crypto missing", { $0.hideFromInfo("crypto") }),
        ]
        for (name, breakCheck) in cases {
            let server = try installChangeCheckServer()
            _ = try await SpacesSyncService.refreshIfChanged()
            breakCheck(server)
            server.clearLog()

            let fresh = try await SpacesSyncService.refreshIfChanged()

            XCTAssertTrue(server.storagePaths.contains("/storage/spaces"), name)
            XCTAssertEqual(fresh.spaces.first?.name, "Space", name)
            restoreAccountStore()
        }
    }

    /// Signing out and in again (here into the same account) forgets the
    /// remembered times and the kept keys, even with the old cache file left.
    func testQuietRefreshDownloadsAfterSigningInAgain() async throws {
        let server = try installChangeCheckServer()
        defer { restoreAccountStore() }
        _ = try await SpacesSyncService.refreshIfChanged()

        AccountStore.clear()
        try AccountStore.save(testAccount)
        server.clearLog()
        _ = try await SpacesSyncService.refreshIfChanged()

        XCTAssertTrue(server.storagePaths.contains("/storage/spaces"))
        XCTAssertTrue(server.storagePaths.contains("/storage/crypto/keys"), "kept keys belong to the old sign-in")
    }

    /// Any other cache write means the cache may no longer be what the check
    /// read: a local edit, a full refresh, a sign-out, or a file the share
    /// extension wrote with its own fetch time.
    func testQuietRefreshDownloadsAfterTheCacheWasWritten() async throws {
        let server = try installChangeCheckServer()
        defer { restoreAccountStore() }
        let writes: [(String, () async throws -> Void)] = [
            ("local edit", {
                let cached = try XCTUnwrap(SpacesSyncService.cachedSnapshot())
                SpacesSyncService.cache(SpacesSyncEdits.renaming(id: "t1", staticLabel: "Work", in: cached))
            }),
            ("full refresh", { _ = try await SpacesSyncService.refresh() }),
            ("sign-out cleanup", { SpacesSyncService.deleteCachedSnapshot() }),
            ("share extension", {
                var cached = try XCTUnwrap(SpacesSyncService.cachedSnapshot())
                cached.fetchedAt = Date()
                let url = AppGroup.container.appendingPathComponent("spaces-cache.json")
                try JSONEncoder().encode(cached).write(to: url, options: .atomic)
            }),
        ]
        for (name, write) in writes {
            _ = try await SpacesSyncService.refreshIfChanged()
            server.clearLog()
            _ = try await SpacesSyncService.refreshIfChanged()
            XCTAssertEqual(server.storagePaths, ["/info/collections"], "\(name): the check is armed")

            try await write()
            server.clearLog()
            _ = try await SpacesSyncService.refreshIfChanged()

            XCTAssertTrue(server.storagePaths.contains("/storage/spaces"), name)
        }
    }

    /// Every write path of the app, end to end: after the write, the next
    /// quiet refresh reads the server again and shows what it holds.
    func testQuietRefreshAfterEachWritePathShowsTheServerState() async throws {
        let server = try installChangeCheckServer()
        SpacesSyncService.safeSyncEnabledOverride = true
        defer {
            SpacesSyncService.safeSyncEnabledOverride = nil
            restoreAccountStore()
        }
        try server.seedSpace(name: "Space", children: ["t1", "t2", "f1"], keys: defaultKeys)
        try server.seed("spaces", id: "f1", cleartext: [
            "id": "f1", "kind": "folder",
            "data": ["folderId": "f1", "workspaceUuid": "space-1", "children": [String]()],
        ], keys: defaultKeys)
        for id in ["t1", "t2"] {
            try server.seed("spaces", id: id, cleartext: [
                "id": id, "kind": "tab",
                "data": ["tabId": id, "url": "https://\(id).example", "workspaceUuid": "space-1"],
            ], keys: defaultKeys)
        }
        try server.seed("spaces", id: "n1", cleartext: [
            "id": "n1", "kind": "tab",
            "data": ["tabId": "n1", "url": "https://n1.example", "workspaceUuid": "space-1", "pinned": false],
        ], keys: defaultKeys)

        let writes: [(String, () async throws -> Void)] = [
            ("rename", { try await SpacesSyncService.renameTab(id: "t1", label: "Work") }),
            ("move", { try await SpacesSyncService.moveTab(id: "t1", toFolder: "f1", in: "space-1") }),
            ("pin", { try await SpacesSyncService.pinTab(id: "n1", in: "space-1") }),
            ("delete", { try await SpacesSyncService.deleteTab(id: "t2") }),
            ("save a link", {
                _ = try await SpacesSyncService.addTab(
                    url: URL(string: "https://saved.example")!,
                    title: "Saved",
                    to: "space-1"
                )
            }),
        ]
        for (name, write) in writes {
            _ = try await SpacesSyncService.refreshIfChanged()
            let before = server.time(of: "spaces")
            try await write()
            XCTAssertNotEqual(server.time(of: "spaces"), before, "\(name) wrote to the server")
            server.clearLog()

            let fresh = try await SpacesSyncService.refreshIfChanged()

            XCTAssertTrue(server.storagePaths.contains("/storage/spaces"), name)
            let full = try await AccountStore.withClient { try await SpacesSyncService.loadSnapshot(client: $0) }
            XCTAssertTrue(fresh.hasSameContent(as: full), "\(name): the refresh shows the server state")
        }
    }

    /// The times are taken before the read: a change that lands while the
    /// spaces are being read moves the time past the mark, so the next check
    /// reads again instead of keeping the older snapshot.
    func testQuietRefreshReadsAgainWhenTheServerChangedDuringTheRead() async throws {
        let server = try installChangeCheckServer()
        defer { restoreAccountStore() }
        let keys = defaultKeys
        server.afterSpacesRead { _ = try? server.seedSpace(name: "Moved on", keys: keys) }

        let first = try await SpacesSyncService.refreshIfChanged()
        XCTAssertEqual(first.spaces.first?.name, "Space", "the read saw the server before the change")
        server.clearLog()

        let second = try await SpacesSyncService.refreshIfChanged()

        XCTAssertTrue(server.storagePaths.contains("/storage/spaces"))
        XCTAssertEqual(second.spaces.first?.name, "Moved on")
    }

    /// A failed prefs read falls back to the default prefs. That snapshot
    /// must not be kept by the check: the next quiet refresh reads again and
    /// shows the synced prefs.
    func testQuietRefreshReadsAgainAfterAFailedPrefsRead() async throws {
        let server = try installChangeCheckServer()
        defer { restoreAccountStore() }
        server.failNextRead("/storage/prefs", status: 500)

        let degraded = try await SpacesSyncService.refreshIfChanged()
        XCTAssertEqual(degraded.normalTabsCapability, .absent, "the prefs read failed")
        server.clearLog()

        let healed = try await SpacesSyncService.refreshIfChanged()

        XCTAssertTrue(server.storagePaths.contains("/storage/prefs"))
        XCTAssertEqual(healed.normalTabsCapability, .enabled)
    }

    /// Records that fail to decrypt with the kept keys drop them: the read
    /// runs again with `crypto/keys` fetched fresh, as a new client would.
    func testQuietRefreshFetchesTheKeysAgainAfterADecryptFailure() async throws {
        let server = try installChangeCheckServer()
        defer { restoreAccountStore() }
        _ = try await SpacesSyncService.refreshIfChanged()

        // New keys under an unchanged `crypto` time, which only a broken
        // client would leave behind; the records move to the new keys.
        let newKeys = SyncCrypto.KeyBundle(
            encryptionKey: Data(repeating: 0x55, count: 32),
            hmacKey: Data(repeating: 0x66, count: 32)
        )
        server.setKeys(newKeys, bumpTime: false)
        try server.seedSpace(name: "Rekeyed", keys: newKeys)
        try server.seedPrefs(keys: newKeys)
        server.clearLog()

        let fresh = try await SpacesSyncService.refreshIfChanged()

        XCTAssertEqual(fresh.spaces.first?.name, "Rekeyed")
        XCTAssertEqual(server.storagePaths.filter { $0 == "/storage/crypto/keys" }.count, 1)
        XCTAssertEqual(server.storagePaths.filter { $0 == "/storage/spaces" }.count, 2)

        server.clearLog()
        _ = try await SpacesSyncService.refreshIfChanged()
        XCTAssertEqual(server.storagePaths, ["/info/collections"], "the read with fresh keys arms the check")
    }

    /// What a foreground costs, counted on the fake server (one space, one
    /// prefs record, credentials already cached): a full read before this
    /// change, one small request now when nothing changed.
    func testQuietRefreshCostsOneRequestWhenNothingChanged() async throws {
        let server = try installChangeCheckServer()
        defer { restoreAccountStore() }
        _ = try await AccountStore.connect()

        server.clearLog()
        _ = try await SpacesSyncService.refresh()
        let fullRequests = server.storagePaths.count
        let fullBytes = server.responseBytes

        _ = try await SpacesSyncService.refreshIfChanged()
        server.clearLog()
        _ = try await SpacesSyncService.refreshIfChanged()

        XCTAssertEqual(fullRequests, 3, "crypto/keys, spaces and prefs")
        XCTAssertEqual(server.storagePaths.count, 1)
        XCTAssertLessThan(server.responseBytes, fullBytes)
    }

    /// The bookmarks page coming on screen: one request while nothing
    /// changed, a full read once the collection changed or another read
    /// published the cache (a save's refresh, the share extension).
    func testBookmarksCheckSkipsTheDownloadWhenNothingChanged() async throws {
        let server = try installChangeCheckServer()
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChangeCheck-\(UUID().uuidString)", isDirectory: true)
        BookmarksSyncService.cacheURLOverride = cacheDirectory.appendingPathComponent("cache.json")
        BookmarksSyncService.clearCache()
        defer {
            BookmarksSyncService.clearCache()
            BookmarksSyncService.cacheURLOverride = nil
            try? FileManager.default.removeItem(at: cacheDirectory)
            restoreAccountStore()
        }
        try server.seedBookmarks(["b1"], keys: defaultKeys)

        let first = try await BookmarksSyncService.fetchTreeIfChanged()
        server.clearLog()
        let second = try await BookmarksSyncService.fetchTreeIfChanged()
        XCTAssertEqual(server.storagePaths, ["/info/collections"])
        XCTAssertEqual(second, first)

        try server.seedBookmarks(["b1", "b2"], keys: defaultKeys)
        server.clearLog()
        let changed = try await BookmarksSyncService.fetchTreeIfChanged()
        XCTAssertTrue(server.storagePaths.contains("/storage/bookmarks"))
        XCTAssertNotEqual(changed, first)

        _ = try await BookmarksSyncService.fetchTree()
        server.clearLog()
        _ = try await BookmarksSyncService.fetchTreeIfChanged()
        XCTAssertTrue(server.storagePaths.contains("/storage/bookmarks"), "a full read drops the mark")

        struct OtherProcessCache: Encodable {
            let version: Int
            let tree: [BookmarkNode]
        }
        try JSONEncoder().encode(OtherProcessCache(version: 3, tree: first))
            .write(to: BookmarksSyncService.cacheURL, options: .atomic)
        server.clearLog()
        let afterOtherWrite = try await BookmarksSyncService.fetchTreeIfChanged()
        XCTAssertTrue(server.storagePaths.contains("/storage/bookmarks"), "a file it did not write is read again")
        XCTAssertEqual(afterOtherWrite, changed)

        server.allowBookmarkWrites()
        _ = try await BookmarksSyncService.add(url: "https://saved.example/", title: "Saved")
        server.clearLog()
        let afterSave = try await BookmarksSyncService.fetchTreeIfChanged()
        XCTAssertTrue(server.storagePaths.contains("/storage/bookmarks"), "a save changes the collection's time")
        XCTAssertTrue(containsURL("https://saved.example/", in: afterSave))

        BookmarksSyncService.clearCache()
        server.clearLog()
        _ = try await BookmarksSyncService.fetchTreeIfChanged()
        XCTAssertTrue(server.storagePaths.contains("/storage/bookmarks"), "clearing the cache drops the mark")
    }

    /// A bookmark that fails to decrypt is left out of the tree, and that
    /// tree is not kept by the check.
    func testBookmarksCheckReadsAgainAfterARecordFailedToDecrypt() async throws {
        let server = try installChangeCheckServer()
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChangeCheck-\(UUID().uuidString)", isDirectory: true)
        BookmarksSyncService.cacheURLOverride = cacheDirectory.appendingPathComponent("cache.json")
        BookmarksSyncService.clearCache()
        defer {
            BookmarksSyncService.clearCache()
            BookmarksSyncService.cacheURLOverride = nil
            try? FileManager.default.removeItem(at: cacheDirectory)
            restoreAccountStore()
        }
        try server.seedBookmarks(["b1"], keys: defaultKeys)
        let otherKeys = SyncCrypto.KeyBundle(
            encryptionKey: Data(repeating: 0x55, count: 32),
            hmacKey: Data(repeating: 0x66, count: 32)
        )
        try server.seed("bookmarks", id: "broken", cleartext: [
            "id": "broken", "type": "bookmark", "parentid": "mobile",
        ], keys: otherKeys)

        _ = try await BookmarksSyncService.fetchTreeIfChanged()
        server.clearLog()
        _ = try await BookmarksSyncService.fetchTreeIfChanged()

        XCTAssertTrue(server.storagePaths.contains("/storage/bookmarks"))
    }

    private func containsURL(_ url: String, in nodes: [BookmarkNode]) -> Bool {
        nodes.contains { $0.url == url || containsURL(url, in: $0.children) }
    }

    private func installChangeCheckServer(withPrefs: Bool = true) throws -> ChangeCheckServer {
        let server = ChangeCheckServer(kB: accountKB, keys: defaultKeys)
        try server.seedSpace(name: "Space", keys: defaultKeys)
        if withPrefs { try server.seedPrefs(keys: defaultKeys) }
        try installAccount(transport: server)
        return server
    }

    // MARK: - Helpers

    private let accountKB = Data(repeating: 0xAB, count: 32)

    private var testAccount: AccountSnapshot {
        AccountSnapshot(
            email: "a@b.c",
            uid: "u1",
            sessionTokenHex: String(repeating: "01", count: 32),
            kBHex: String(repeating: "ab", count: 32)
        )
    }

    private var savedStores: (AccountSecureStore, AccountFileStore, SyncHTTPTransport)?

    private func installAccount(transport: SyncHTTPTransport) throws {
        savedStores = (AccountStore.secureStore, AccountStore.fileStore, AccountStore.transport)
        AccountStore.secureStore = StubSecureStore()
        AccountStore.fileStore = StubFileStore()
        AccountStore.transport = transport
        SpacesSyncService.deleteCachedSnapshot()
        try AccountStore.save(testAccount)
    }

    private func restoreAccountStore() {
        AccountStore.clear()
        SpacesSyncService.deleteCachedSnapshot()
        if let saved = savedStores {
            AccountStore.secureStore = saved.0
            AccountStore.fileStore = saved.1
            AccountStore.transport = saved.2
        }
    }

    private func requestPath(_ fixture: String) -> String {
        let input = HTTPFixtures.json(fixture)["input"] as! [String: Any]
        let request = input["request"] as! [String: Any]
        return request["path"] as! String
    }

    private func stub(_ response: [String: Any], body: Data = Data()) -> FakeSyncTransport.Stub {
        .init(
            status: response["status"] as! Int,
            headers: response["headers"] as! [String: String],
            body: body
        )
    }

    private func jsonBody(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private func listBody(_ records: [[String: Any]]) -> Data {
        (try? JSONSerialization.data(withJSONObject: records)) ?? Data()
    }

    private func bodyJSON(_ data: Data?) throws -> [String: Any] {
        let data = try XCTUnwrap(data)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func envelope(_ cleartext: [String: Any], keys: SyncCrypto.KeyBundle) throws -> String {
        try SyncCrypto.encryptBSO(plaintext: try JSONSerialization.data(withJSONObject: cleartext), keys: keys)
    }

    private func decrypted(_ payload: String, keys: SyncCrypto.KeyBundle) throws -> [String: Any] {
        let data = try SyncCrypto.decryptBSO(payloadJSON: payload, keys: keys)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

/// Records every request and answers from a FIFO of stubs or a responder
/// closure, so tests never touch the network.
final class FakeSyncTransport: SyncHTTPTransport {
    struct Stub {
        var status: Int = 200
        var headers: [String: String] = [:]
        var body: Data = Data()
        var error: Error?
    }

    private(set) var requests: [SyncHTTPRequest] = []
    var stubs: [Stub] = []
    var responder: ((Int, SyncHTTPRequest) -> Stub)?

    func send(_ request: SyncHTTPRequest) async throws -> SyncHTTPResponse {
        let index = requests.count
        requests.append(request)

        let stub: Stub
        if let responder {
            stub = responder(index, request)
        } else if !stubs.isEmpty {
            stub = stubs.removeFirst()
        } else {
            stub = Stub()
        }
        if let error = stub.error { throw error }

        var headers: [String: String] = [:]
        for (name, value) in stub.headers {
            headers[name.lowercased()] = value
        }
        return SyncHTTPResponse(statusCode: stub.status, headers: headers, body: stub.body)
    }
}

private final class StubSecureStore: AccountSecureStore {
    var stored: Data?

    func read() -> Data? { stored }
    func write(_ data: Data) -> Bool {
        stored = data
        return true
    }
    func delete() { stored = nil }
}

private struct StubFileStore: AccountFileStore {
    func read(_ url: URL) -> Data? { nil }
    func write(_ data: Data, to url: URL) throws {}
    func remove(_ url: URL) {}
    func exists(_ url: URL) -> Bool { false }
}

/// Answers the FxA OAuth, scoped-key and token-server calls plus the Sync
/// storage reads one `AccountStore.connect()` + snapshot load makes. Routed by
/// URL and locked, because the snapshot load reads two collections at once.
final class FxAAndSyncServer: SyncHTTPTransport {
    private let lock = NSLock()
    private let kB: Data
    private let storageKeys: SyncCrypto.KeyBundle
    private var _tokenServerCalls = 0
    private var _storage401Remaining = 0
    /// True once the session token is dead: every FxA call answers 401 errno 110.
    var sessionRejected = false
    var onSessionRejected: (() -> Void)?
    var onTokenServer: (() -> Void)?

    init(kB: Data, storageKeys: SyncCrypto.KeyBundle) {
        self.kB = kB
        self.storageKeys = storageKeys
    }

    var tokenServerCalls: Int { lock.withLock { _tokenServerCalls } }
    var storage401Remaining: Int {
        get { lock.withLock { _storage401Remaining } }
        set { lock.withLock { _storage401Remaining = newValue } }
    }

    func send(_ request: SyncHTTPRequest) async throws -> SyncHTTPResponse {
        let host = request.url.host ?? ""
        let path = request.url.path
        func json(_ object: Any, status: Int = 200) -> SyncHTTPResponse {
            SyncHTTPResponse(
                statusCode: status,
                headers: ["x-last-modified": "1.00"],
                body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            )
        }
        if sessionRejected, host.hasSuffix("accounts.firefox.com") {
            onSessionRejected?()
            return json(["errno": 110, "message": "Invalid authentication token"], status: 401)
        }
        if host == "oauth.accounts.firefox.com" || path.hasSuffix("/oauth/token") {
            return json(["access_token": "access"])
        }
        if path.hasSuffix("/account/scoped-key-data") {
            return json(["https://identity.mozilla.com/apps/oldsync": ["keyRotationTimestamp": 0]])
        }
        if host == "token.services.mozilla.com" {
            let call = lock.withLock { () -> Int in
                _tokenServerCalls += 1
                return _tokenServerCalls
            }
            onTokenServer?()
            return json([
                "uid": "1",
                "api_endpoint": "https://sync.example.com/1.0/sync/1.5",
                "id": "hawk-\(call)",
                "key": "key-\(call)",
                "duration": 3600,
            ])
        }
        guard host == "sync.example.com" else {
            return SyncHTTPResponse(statusCode: 500, headers: [:], body: Data())
        }
        if path.hasSuffix("/storage/crypto/keys") {
            let keys: [String: Any] = [
                "default": [storageKeys.encryptionKey.base64EncodedString(), storageKeys.hmacKey.base64EncodedString()],
                "collections": [:] as [String: Any],
            ]
            let payload = try SyncCrypto.encryptBSO(
                plaintext: try JSONSerialization.data(withJSONObject: keys),
                keys: SyncCrypto.syncKeyBundle(fromKB: kB)
            )
            return json(["id": "keys", "payload": payload])
        }
        if path.hasSuffix("/storage/meta/global") {
            return SyncHTTPResponse(statusCode: 404, headers: [:], body: Data())
        }
        if path.hasSuffix("/storage/spaces") {
            let reject = lock.withLock { () -> Bool in
                guard _storage401Remaining > 0 else { return false }
                _storage401Remaining -= 1
                return true
            }
            if reject { return SyncHTTPResponse(statusCode: 401, headers: [:], body: Data()) }
        }
        return json([] as [Any])
    }
}

/// A storage node for the change check (SPEC §7 "Change check"). FxA and the
/// token server are answered by `FxAAndSyncServer`. Storage keeps records per
/// collection, gives a collection a new time on every write, and answers
/// `GET /info/collections` from those times. Every storage request is
/// logged with the size of its response body. Locked, because a snapshot
/// read fetches `spaces` and `prefs` at once.
final class ChangeCheckServer: SyncHTTPTransport {
    private let lock = NSLock()
    private let auth: FxAAndSyncServer
    private let syncKeys: SyncCrypto.KeyBundle
    private var records: [String: [String: String]] = [:]
    private var times: [String: Double] = [:]
    private var clock = 1_700_000_000.0
    private var log: [(path: String, bytes: Int)] = []
    private var infoAnswer: (status: Int, body: Data)?
    private var hiddenFromInfo: Set<String> = []
    private var failingReads: [String: Int] = [:]
    private var spacesReadHook: (() -> Void)?

    init(kB: Data, keys: SyncCrypto.KeyBundle) {
        auth = FxAAndSyncServer(kB: kB, storageKeys: keys)
        syncKeys = SyncCrypto.syncKeyBundle(fromKB: kB)
        setKeys(keys, bumpTime: true)
    }

    var storagePaths: [String] { lock.withLock { log.map(\.path) } }
    var responseBytes: Int { lock.withLock { log.map(\.bytes).reduce(0, +) } }
    func clearLog() { lock.withLock { log.removeAll() } }
    func time(of collection: String) -> Double? { lock.withLock { times[collection] } }
    func bump(_ collection: String) { lock.withLock { _ = tick(collection) } }
    func answerInfo(status: Int, body: Data) { lock.withLock { infoAnswer = (status, body) } }
    func hideFromInfo(_ collection: String) { lock.withLock { _ = hiddenFromInfo.insert(collection) } }
    /// The next GET of `path` (a storage path like `/storage/prefs`) answers `status` with no body.
    func failNextRead(_ path: String, status: Int) { lock.withLock { failingReads[path] = status } }
    /// Runs once, right after the server answered `GET /storage/spaces`, outside its lock.
    func afterSpacesRead(_ hook: @escaping () -> Void) { lock.withLock { spacesReadHook = hook } }

    /// Stores `keys` in `crypto/keys`. `bumpTime: false` keeps the
    /// collection's time, as a broken client could.
    func setKeys(_ keys: SyncCrypto.KeyBundle, bumpTime: Bool) {
        let bundle: [String: Any] = [
            "default": [keys.encryptionKey.base64EncodedString(), keys.hmacKey.base64EncodedString()],
            "collections": [:] as [String: Any],
        ]
        let payload = try! SyncCrypto.encryptBSO(
            plaintext: try! JSONSerialization.data(withJSONObject: bundle),
            keys: syncKeys
        )
        lock.withLock {
            records["crypto", default: [:]]["keys"] = payload
            if bumpTime || times["crypto"] == nil { _ = tick("crypto") }
        }
    }

    func seed(_ collection: String, id: String, cleartext: [String: Any], keys: SyncCrypto.KeyBundle) throws {
        let payload = try SyncCrypto.encryptBSO(
            plaintext: try JSONSerialization.data(withJSONObject: cleartext),
            keys: keys
        )
        lock.withLock {
            records[collection, default: [:]][id] = payload
            _ = tick(collection)
        }
    }

    func seedSpace(name: String, children: [String] = [], keys: SyncCrypto.KeyBundle) throws {
        try seed("spaces", id: "space-1", cleartext: [
            "id": "space-1", "kind": "space",
            "data": ["uuid": "space-1", "name": name, "children": children],
        ], keys: keys)
    }

    func seedPrefs(keys: SyncCrypto.KeyBundle) throws {
        try seed("prefs", id: "prefs", cleartext: [
            "id": "prefs",
            "value": [SpacesSyncService.normalTabsPrefKey: true],
        ], keys: keys)
    }

    /// The `mobile` folder holding one bookmark per id.
    func seedBookmarks(_ ids: [String], keys: SyncCrypto.KeyBundle) throws {
        try seed("bookmarks", id: "mobile", cleartext: [
            "id": "mobile", "type": "folder", "parentid": "places", "parentName": "",
            "title": "mobile", "children": ids, "dateAdded": 30,
        ], keys: keys)
        for id in ids {
            try seed("bookmarks", id: id, cleartext: [
                "id": id, "type": "bookmark", "parentid": "mobile", "parentName": "mobile",
                "title": id, "bmkUri": "https://\(id).example/", "dateAdded": 40,
            ], keys: keys)
        }
    }

    /// A plain `meta/global` record that lets the app write bookmarks.
    func allowBookmarkWrites() {
        let payload = #"{"storageVersion":5,"engines":{"bookmarks":{"version":2}}}"#
        lock.withLock {
            records["meta", default: [:]]["global"] = payload
            _ = tick("meta")
        }
    }

    func send(_ request: SyncHTTPRequest) async throws -> SyncHTTPResponse {
        guard request.url.host == "sync.example.com" else { return try await auth.send(request) }
        var path = request.url.path
        let endpointPath = "/1.0/sync/1.5"
        if path.hasPrefix(endpointPath) { path.removeFirst(endpointPath.count) }
        let (response, hook) = lock.withLock { () -> (SyncHTTPResponse, (() -> Void)?) in
            let failure = request.method == "GET" ? failingReads.removeValue(forKey: path) : nil
            let response = failure.map { SyncHTTPResponse(statusCode: $0, headers: [:], body: Data()) }
                ?? answer(request, path: path)
            log.append((path, response.body.count))
            guard request.method == "GET", path == "/storage/spaces" else { return (response, nil) }
            defer { spacesReadHook = nil }
            return (response, spacesReadHook)
        }
        hook?()
        return response
    }

    /// Called with the lock held.
    private func tick(_ collection: String) -> Double {
        clock += 1
        times[collection] = clock
        return clock
    }

    /// Called with the lock held.
    private func answer(_ request: SyncHTTPRequest, path: String) -> SyncHTTPResponse {
        func json(_ object: Any, modified: Double?) -> SyncHTTPResponse {
            SyncHTTPResponse(
                statusCode: 200,
                headers: modified.map { ["x-last-modified": String(format: "%.2f", $0)] } ?? [:],
                body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
            )
        }
        let missing = SyncHTTPResponse(statusCode: 404, headers: [:], body: Data())
        if path == "/info/collections" {
            if let infoAnswer {
                return SyncHTTPResponse(statusCode: infoAnswer.status, headers: [:], body: infoAnswer.body)
            }
            return json(times.filter { !hiddenFromInfo.contains($0.key) }, modified: times.values.max())
        }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[0] == "storage" else { return missing }
        let collection = parts[1]
        switch (request.method, parts.count) {
        case ("GET", 2):
            let list = (records[collection] ?? [:]).sorted { $0.key < $1.key }
                .map { ["id": $0.key, "payload": $0.value] }
            return json(list, modified: times[collection] ?? 0)
        case ("GET", 3):
            guard let payload = records[collection]?[parts[2]] else { return missing }
            return json(["id": parts[2], "payload": payload], modified: times[collection])
        case ("PUT", 3):
            guard let body = request.body,
                  let bso = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let payload = bso["payload"] as? String
            else { return SyncHTTPResponse(statusCode: 400, headers: [:], body: Data()) }
            records[collection, default: [:]][parts[2]] = payload
            let modified = tick(collection)
            return SyncHTTPResponse(
                statusCode: 200,
                headers: ["x-last-modified": String(format: "%.2f", modified)],
                body: Data()
            )
        case ("POST", 2):
            let list = request.body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [[String: Any]] } ?? []
            var success: [String] = []
            for bso in list {
                guard let id = bso["id"] as? String, let payload = bso["payload"] as? String else { continue }
                records[collection, default: [:]][id] = payload
                success.append(id)
            }
            let modified = tick(collection)
            let outcome: [String: Any] = ["modified": modified, "success": success, "failed": [:] as [String: Any]]
            return json(outcome, modified: modified)
        default:
            return missing
        }
    }
}
