package de.kjell.zencompanion

import de.kjell.zencompanion.data.AccountStore
import de.kjell.zencompanion.data.SnapshotCache
import de.kjell.zencompanion.sync.BookmarkNode
import de.kjell.zencompanion.sync.BookmarksSyncService
import de.kjell.zencompanion.sync.SpacesSyncService
import de.kjell.zencompanion.sync.SyncCrypto
import de.kjell.zencompanion.sync.SyncHttpRequest
import de.kjell.zencompanion.sync.SyncHttpResponse
import de.kjell.zencompanion.sync.SyncHttpTransport
import de.kjell.zencompanion.sync.SyncSafety
import de.kjell.zencompanion.sync.ZenSpaces
import java.net.URLDecoder
import java.util.Base64
import java.util.Locale
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * The change check on a quiet refresh (SPEC §7 "Change check"): the app asks
 * `GET /info/collections` first and skips the download only while every
 * collection the cached data was built from shows the time it was read
 * under. Driven end to end through the services against [ChangeCheckServer].
 */
class ChangeCheckTests {
    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var context: TestFilesContext
    private val keys = testStorageKeys()

    private var previousAuth: SyncHttpTransport? = null
    private var previousSync: SyncHttpTransport? = null

    @Before
    fun setUp() {
        AccountStore.resetForTests()
        SnapshotCache.invalidateMemory()
        context = TestFilesContext(temporary.newFolder("files"))
        BookmarksSyncService.clearCache(context)
        previousAuth = AccountStore.authTransport
        previousSync = AccountStore.syncTransport
    }

    @After
    fun tearDown() {
        SyncSafety.overrideForTests = null
        BookmarksSyncService.clearCache(context)
        SnapshotCache.invalidateMemory()
        previousAuth?.let { AccountStore.authTransport = it }
        previousSync?.let { AccountStore.syncTransport = it }
        AccountStore.resetForTests()
        AccountStore.restoreDefaultFactoriesForTests()
    }

    /** A signed-in account whose server holds one space and, unless [withPrefs] is false, the prefs record. */
    private fun install(withPrefs: Boolean = true): ChangeCheckServer {
        SnapshotCache.invalidateMemory()
        val server = ChangeCheckServer(testAccountKb, keys)
        server.seedSpace("Space", keys)
        if (withPrefs) server.seedPrefs(keys)
        signInForTests(context, server)
        return server
    }

    private suspend fun quietRefresh() = SpacesSyncService.refreshIfChanged(context)

    @Test
    fun quietRefreshSkipsTheDownloadWhenNothingChanged() = runBlocking<Unit> {
        val server = install()

        val first = quietRefresh()
        assertEquals(
            listOf("/info/collections", "/storage/crypto/keys", "/storage/prefs", "/storage/spaces"),
            server.storagePaths.sorted(),
        )
        server.clearLog()

        val second = quietRefresh()

        assertEquals(listOf("/info/collections"), server.storagePaths)
        assertSame("the cached snapshot comes back as it was", first, second)
    }

    /** An account that doesn't sync Firefox settings has no `prefs`: missing from both answers, the check still skips. */
    @Test
    fun quietRefreshSkipsForAnAccountWithoutPrefs() = runBlocking<Unit> {
        val server = install(withPrefs = false)

        val first = quietRefresh()
        assertTrue("/storage/spaces" in server.storagePaths)
        server.clearLog()

        val second = quietRefresh()

        assertEquals(listOf("/info/collections"), server.storagePaths)
        assertSame("the cached snapshot comes back as it was", first, second)

        // Prefs that appear later are a change.
        server.seedPrefs(keys)
        server.clearLog()
        quietRefresh()
        assertTrue("/storage/spaces" in server.storagePaths)
    }

    /** A new time on any source collection means a full read; the keys are fetched again only when `crypto` changed. */
    @Test
    fun quietRefreshDownloadsWhenAnyCollectionChanged() = runBlocking<Unit> {
        for (changed in SpacesSyncService.snapshotCollections) {
            val server = install()
            quietRefresh()
            server.bump(changed)
            if (changed == "spaces") server.seedSpace("Renamed", keys)
            server.clearLog()

            val fresh = quietRefresh()

            assertTrue(changed, "/storage/spaces" in server.storagePaths)
            assertTrue(changed, "/storage/prefs" in server.storagePaths)
            assertEquals(
                "$changed: the keys are reused only while crypto is unchanged",
                changed == "crypto",
                "/storage/crypto/keys" in server.storagePaths,
            )
            assertEquals(changed, if (changed == "spaces") "Renamed" else "Space", fresh.spaces.first().name)
        }
    }

    /** A failed, unreadable or incomplete answer is never taken as "unchanged". */
    @Test
    fun quietRefreshDownloadsWhenTheCheckFails() = runBlocking<Unit> {
        val cases: List<Pair<String, (ChangeCheckServer) -> Unit>> = listOf(
            "HTTP 500" to { it.answerInfo(500, "") },
            "not JSON" to { it.answerInfo(200, "<html>") },
            "not an object" to { it.answerInfo(200, "[1, 2]") },
            "prefs missing" to { it.hideFromInfo("prefs") },
            "crypto missing" to { it.hideFromInfo("crypto") },
        )
        for ((name, breakCheck) in cases) {
            val server = install()
            quietRefresh()
            breakCheck(server)
            server.clearLog()

            val fresh = quietRefresh()

            assertTrue(name, "/storage/spaces" in server.storagePaths)
            assertEquals(name, "Space", fresh.spaces.first().name)
        }
    }

    /** Signing out and in again (here into the same account) forgets the remembered times and the kept keys. */
    @Test
    fun quietRefreshDownloadsAfterSigningInAgain() = runBlocking<Unit> {
        val server = install()
        quietRefresh()

        AccountStore.clear(context)
        signInForTests(context, server)
        server.clearLog()
        quietRefresh()

        assertTrue("/storage/spaces" in server.storagePaths)
        assertTrue("kept keys belong to the old sign-in", "/storage/crypto/keys" in server.storagePaths)
    }

    /** Any other cache write means the cache may no longer be what the check read. */
    @Test
    fun quietRefreshDownloadsAfterTheCacheWasWritten() = runBlocking<Unit> {
        val server = install()
        val writes: List<Pair<String, suspend () -> Unit>> = listOf(
            "local edit" to { SnapshotCache.renameCachedTab("t1", "Work", System.currentTimeMillis()) },
            "full refresh" to { SpacesSyncService.refresh(context) },
            "sign-out cleanup" to { SnapshotCache.deleteCachedSnapshot() },
            "memory dropped" to { SnapshotCache.invalidateMemory() },
        )
        for ((name, write) in writes) {
            quietRefresh()
            server.clearLog()
            quietRefresh()
            assertEquals("$name: the check is armed", listOf("/info/collections"), server.storagePaths)

            write()
            server.clearLog()
            quietRefresh()

            assertTrue(name, "/storage/spaces" in server.storagePaths)
        }
    }

    /** Every write path of the app, end to end: the next quiet refresh shows what the server holds. */
    @Test
    fun quietRefreshAfterEachWritePathShowsTheServerState() = runBlocking<Unit> {
        val server = install()
        SyncSafety.overrideForTests = true
        server.seedSpace("Space", keys, children = listOf("t1", "t2", "f1"))
        server.seed(
            "spaces",
            "f1",
            JSONObject().put("id", "f1").put("kind", "folder").put(
                "data",
                JSONObject().put("folderId", "f1").put("workspaceUuid", "space-1").put("children", JSONArray()),
            ),
            keys,
        )
        for (id in listOf("t1", "t2")) {
            server.seed(
                "spaces",
                id,
                JSONObject().put("id", id).put("kind", "tab").put(
                    "data",
                    JSONObject().put("tabId", id).put("url", "https://$id.example").put("workspaceUuid", "space-1"),
                ),
                keys,
            )
        }
        server.seed(
            "spaces",
            "n1",
            JSONObject().put("id", "n1").put("kind", "tab").put(
                "data",
                JSONObject()
                    .put("tabId", "n1")
                    .put("url", "https://n1.example")
                    .put("workspaceUuid", "space-1")
                    .put("pinned", false),
            ),
            keys,
        )

        val writes: List<Pair<String, suspend () -> Unit>> = listOf(
            "rename" to { SpacesSyncService.renameTab(context, "t1", "Work") },
            "move" to { SpacesSyncService.moveTab(context, "t1", "space-1", "f1") },
            "pin" to { SpacesSyncService.pinTab(context, "n1", "space-1") },
            "delete" to { SpacesSyncService.deleteTab(context, "t2") },
            "save a link" to { SpacesSyncService.addTab(context, "https://saved.example", "Saved", "space-1") },
        )
        for ((name, write) in writes) {
            quietRefresh()
            val before = server.time("spaces")
            write()
            assertNotEquals("$name wrote to the server", before, server.time("spaces"))
            server.clearLog()

            val fresh = quietRefresh()

            assertTrue(name, "/storage/spaces" in server.storagePaths)
            val full = AccountStore.withClient(context) { SpacesSyncService.loadSnapshot(client = it) }
            assertTrue("$name: the refresh shows the server state", fresh.hasSameContent(full))
        }
    }

    /**
     * The times are taken before the read: a change that lands while the
     * spaces are being read moves the time past the mark, so the next check
     * reads again instead of keeping the older snapshot.
     */
    @Test
    fun quietRefreshReadsAgainWhenTheServerChangedDuringTheRead() = runBlocking<Unit> {
        val server = install()
        server.afterSpacesRead = { server.seedSpace("Moved on", keys) }

        val first = quietRefresh()
        assertEquals("the read saw the server before the change", "Space", first.spaces.first().name)
        server.clearLog()

        val second = quietRefresh()

        assertTrue("/storage/spaces" in server.storagePaths)
        assertEquals("Moved on", second.spaces.first().name)
    }

    /**
     * A failed prefs read falls back to the default prefs. That snapshot must
     * not be kept by the check: the next quiet refresh reads again and shows
     * the synced prefs.
     */
    @Test
    fun quietRefreshReadsAgainAfterAFailedPrefsRead() = runBlocking<Unit> {
        val server = install()
        server.failNextRead("/storage/prefs", 500)

        val degraded = quietRefresh()
        assertEquals(
            "the prefs read failed",
            ZenSpaces.NormalTabsCapability.ABSENT,
            degraded.normalTabsCapability,
        )
        server.clearLog()

        val healed = quietRefresh()

        assertTrue("/storage/prefs" in server.storagePaths)
        assertEquals(ZenSpaces.NormalTabsCapability.ENABLED, healed.normalTabsCapability)
    }

    /** Records that fail to decrypt with the kept keys drop them: the read runs again with fresh `crypto/keys`. */
    @Test
    fun quietRefreshFetchesTheKeysAgainAfterADecryptFailure() = runBlocking<Unit> {
        val server = install()
        quietRefresh()

        // New keys under an unchanged `crypto` time, which only a broken
        // client would leave behind; the records move to the new keys.
        val newKeys = SyncCrypto.KeyBundle(ByteArray(32) { 0x55 }, ByteArray(32) { 0x66 })
        server.setKeys(newKeys, bumpTime = false)
        server.seedSpace("Rekeyed", newKeys)
        server.seedPrefs(newKeys)
        server.clearLog()

        val fresh = quietRefresh()

        assertEquals("Rekeyed", fresh.spaces.first().name)
        assertEquals(1, server.storagePaths.count { it == "/storage/crypto/keys" })
        assertEquals(2, server.storagePaths.count { it == "/storage/spaces" })

        server.clearLog()
        quietRefresh()
        assertEquals("the read with fresh keys arms the check", listOf("/info/collections"), server.storagePaths)
    }

    /**
     * What a foreground costs on the fake server (one space, one prefs
     * record, credentials already cached): the full read it did before this
     * change, one small request now when nothing changed.
     */
    @Test
    fun quietRefreshCostsOneRequestWhenNothingChanged() = runBlocking<Unit> {
        val server = install()
        AccountStore.connect(context)

        server.clearLog()
        SpacesSyncService.refresh(context)
        val fullRequests = server.storagePaths.size
        val fullBytes = server.responseBytes

        quietRefresh()
        server.clearLog()
        quietRefresh()

        assertEquals("crypto/keys, spaces and prefs", 3, fullRequests)
        assertEquals(1, server.storagePaths.size)
        assertTrue(server.responseBytes < fullBytes)
    }

    /**
     * The bookmarks page coming on screen: one request while nothing changed,
     * a full read once the collection changed, a save wrote to it, or
     * another read published the cache.
     */
    @Test
    fun bookmarksCheckSkipsTheDownloadWhenNothingChanged() = runBlocking<Unit> {
        val server = install()
        server.seedBookmarks(listOf("b1"), keys)

        val first = BookmarksSyncService.fetchTreeIfChanged(context)
        server.clearLog()
        val second = BookmarksSyncService.fetchTreeIfChanged(context)
        assertEquals(listOf("/info/collections"), server.storagePaths)
        assertEquals(first, second)

        server.seedBookmarks(listOf("b1", "b2"), keys)
        server.clearLog()
        val changed = BookmarksSyncService.fetchTreeIfChanged(context)
        assertTrue("/storage/bookmarks" in server.storagePaths)
        assertNotEquals(first, changed)

        BookmarksSyncService.fetchTree(context)
        server.clearLog()
        BookmarksSyncService.fetchTreeIfChanged(context)
        assertTrue("a full read drops the mark", "/storage/bookmarks" in server.storagePaths)

        server.allowBookmarkWrites()
        BookmarksSyncService.add(context, "https://saved.example/", "Saved")
        server.clearLog()
        val afterSave = BookmarksSyncService.fetchTreeIfChanged(context)
        assertTrue("a save changes the collection's time", "/storage/bookmarks" in server.storagePaths)
        assertTrue(afterSave.anyUrl("https://saved.example/"))

        BookmarksSyncService.clearCache(context)
        server.clearLog()
        BookmarksSyncService.fetchTreeIfChanged(context)
        assertTrue("clearing the cache drops the mark", "/storage/bookmarks" in server.storagePaths)
    }

    /** A bookmark that fails to decrypt is left out of the tree, and that tree is not kept by the check. */
    @Test
    fun bookmarksCheckReadsAgainAfterARecordFailedToDecrypt() = runBlocking<Unit> {
        val server = install()
        server.seedBookmarks(listOf("b1"), keys)
        val otherKeys = SyncCrypto.KeyBundle(ByteArray(32) { 0x55 }, ByteArray(32) { 0x66 })
        server.seed(
            "bookmarks",
            "broken",
            JSONObject().put("id", "broken").put("type", "bookmark").put("parentid", "mobile"),
            otherKeys,
        )

        BookmarksSyncService.fetchTreeIfChanged(context)
        server.clearLog()
        BookmarksSyncService.fetchTreeIfChanged(context)

        assertTrue("/storage/bookmarks" in server.storagePaths)
    }

    private fun List<BookmarkNode>.anyUrl(url: String): Boolean =
        any { it.url == url || it.children.anyUrl(url) }
}

/**
 * A Firefox Sync storage node for the change check: every collection keeps
 * a last-modified time that each write moves on, `GET /info/collections`
 * reports them, and every storage request is logged with its response size.
 * The sign-in round trip goes to a [BookmarkSyncTestServer].
 */
internal class ChangeCheckServer(
    kB: ByteArray,
    keys: SyncCrypto.KeyBundle,
) : SyncHttpTransport {
    private val auth = BookmarkSyncTestServer(kB, keys)
    private val syncKeys = SyncCrypto.syncKeyBundle(kB)
    private val records = mutableMapOf<String, MutableMap<String, String>>()
    private val times = mutableMapOf<String, Double>()
    private var clock = 1_700_000_000.0
    private val log = mutableListOf<Pair<String, Int>>()
    private var infoAnswer: Pair<Int, String>? = null
    private val hiddenFromInfo = mutableSetOf<String>()
    private val failNextRead = mutableMapOf<String, Int>()

    /** Runs once, right after the server answered `GET /storage/spaces`, outside its lock. */
    @Volatile
    var afterSpacesRead: (() -> Unit)? = null

    init {
        setKeys(keys, bumpTime = true)
    }

    /** Storage paths requested since [clearLog], without the endpoint prefix or query. */
    val storagePaths: List<String>
        get() = synchronized(this) { log.map { it.first } }

    val responseBytes: Int
        get() = synchronized(this) { log.sumOf { it.second } }

    fun clearLog() = synchronized(this) { log.clear() }

    fun time(collection: String): Double? = synchronized(this) { times[collection] }

    fun bump(collection: String) {
        synchronized(this) { tick(collection) }
    }

    fun answerInfo(status: Int, body: String) {
        synchronized(this) { infoAnswer = status to body }
    }

    /** The next GET of [path] (a storage path like `/storage/prefs`) answers [status] with no body. */
    fun failNextRead(path: String, status: Int) {
        synchronized(this) { failNextRead[path] = status }
    }

    fun hideFromInfo(collection: String) {
        synchronized(this) { hiddenFromInfo += collection }
    }

    /** Stores [keys] in `crypto/keys`. `bumpTime = false` keeps the collection's time, as a broken client could. */
    fun setKeys(keys: SyncCrypto.KeyBundle, bumpTime: Boolean) {
        val bundle = JSONObject()
            .put("default", JSONArray().put(b64(keys.encryptionKey)).put(b64(keys.hmacKey)))
            .put("collections", JSONObject())
        val payload = SyncCrypto.encryptBSO(bundle.toString().toByteArray(Charsets.UTF_8), syncKeys)
        synchronized(this) {
            records.getOrPut("crypto") { sortedMapOf() }["keys"] = payload
            if (bumpTime || "crypto" !in times) tick("crypto")
        }
    }

    fun seed(collection: String, id: String, cleartext: JSONObject, keys: SyncCrypto.KeyBundle) {
        val payload = SyncCrypto.encryptBSO(cleartext.toString().toByteArray(Charsets.UTF_8), keys)
        synchronized(this) {
            records.getOrPut(collection) { sortedMapOf() }[id] = payload
            tick(collection)
        }
    }

    fun seedSpace(name: String, keys: SyncCrypto.KeyBundle, children: List<String> = emptyList()) {
        seed(
            "spaces",
            "space-1",
            JSONObject().put("id", "space-1").put("kind", "space").put(
                "data",
                JSONObject().put("uuid", "space-1").put("name", name).put("children", JSONArray(children)),
            ),
            keys,
        )
    }

    fun seedPrefs(keys: SyncCrypto.KeyBundle) {
        seed(
            "prefs",
            "prefs",
            JSONObject().put("id", "prefs").put(
                "value",
                JSONObject().put(SpacesSyncService.NORMAL_TABS_PREF_KEY, true),
            ),
            keys,
        )
    }

    /** The `mobile` folder holding one bookmark per id. */
    fun seedBookmarks(ids: List<String>, keys: SyncCrypto.KeyBundle) {
        seed(
            "bookmarks",
            "mobile",
            JSONObject()
                .put("id", "mobile")
                .put("type", "folder")
                .put("parentid", "places")
                .put("parentName", "")
                .put("title", "mobile")
                .put("children", JSONArray(ids))
                .put("dateAdded", 30),
            keys,
        )
        for (id in ids) {
            seed(
                "bookmarks",
                id,
                JSONObject()
                    .put("id", id)
                    .put("type", "bookmark")
                    .put("parentid", "mobile")
                    .put("parentName", "mobile")
                    .put("title", id)
                    .put("bmkUri", "https://$id.example/")
                    .put("dateAdded", 40),
                keys,
            )
        }
    }

    /** A plain `meta/global` record that lets the app write bookmarks. */
    fun allowBookmarkWrites() {
        val payload = """{"storageVersion":5,"engines":{"bookmarks":{"version":2}}}"""
        synchronized(this) {
            records.getOrPut("meta") { sortedMapOf() }["global"] = payload
            tick("meta")
        }
    }

    override fun execute(request: SyncHttpRequest): SyncHttpResponse {
        if (request.url.host != "sync.example.com") return auth.execute(request)
        val path = request.url.path.removePrefix("/1.0/sync/1.5")
        val response = synchronized(this) {
            val failure = failNextRead.takeIf { request.method == "GET" }?.remove(path)
            val response = failure?.let { SyncHttpResponse(it, emptyMap(), ByteArray(0)) } ?: answer(request, path)
            log += path to response.body.size
            response
        }
        if (request.method == "GET" && path == "/storage/spaces") {
            val hook = afterSpacesRead
            afterSpacesRead = null
            hook?.invoke()
        }
        return response
    }

    /** Called with the lock held. */
    private fun tick(collection: String): Double {
        clock += 1
        times[collection] = clock
        return clock
    }

    /** Called with the lock held. */
    private fun answer(request: SyncHttpRequest, path: String): SyncHttpResponse {
        fun json(body: Any, modified: Double?) = SyncHttpResponse(
            200,
            modified?.let { mapOf("x-last-modified" to seconds(it)) } ?: emptyMap(),
            body.toString().toByteArray(Charsets.UTF_8),
        )
        val missing = SyncHttpResponse(404, emptyMap(), ByteArray(0))
        if (path == "/info/collections") {
            infoAnswer?.let { (status, body) ->
                return SyncHttpResponse(status, emptyMap(), body.toByteArray(Charsets.UTF_8))
            }
            val body = JSONObject()
            for ((name, time) in times) if (name !in hiddenFromInfo) body.put(name, time)
            return json(body, times.values.maxOrNull())
        }
        val parts = path.split("/").filter { it.isNotEmpty() }
        if (parts.size < 2 || parts[0] != "storage") return missing
        val collection = parts[1]
        val id = parts.getOrNull(2)?.let { URLDecoder.decode(it, Charsets.UTF_8.name()) }
        return when {
            request.method == "GET" && id == null -> {
                val list = JSONArray()
                for ((recordId, payload) in records[collection].orEmpty()) {
                    list.put(JSONObject().put("id", recordId).put("payload", payload))
                }
                json(list, times[collection] ?: 0.0)
            }
            request.method == "GET" -> {
                val payload = records[collection]?.get(id) ?: return missing
                json(JSONObject().put("id", id).put("payload", payload), times[collection])
            }
            request.method == "PUT" && id != null -> {
                val payload = request.body?.let { JSONObject(String(it, Charsets.UTF_8)).optString("payload") }
                if (payload.isNullOrEmpty()) return SyncHttpResponse(400, emptyMap(), ByteArray(0))
                records.getOrPut(collection) { sortedMapOf() }[id] = payload
                SyncHttpResponse(200, mapOf("x-last-modified" to seconds(tick(collection))), ByteArray(0))
            }
            request.method == "POST" && id == null -> {
                val list = request.body?.let { JSONArray(String(it, Charsets.UTF_8)) } ?: JSONArray()
                val success = JSONArray()
                for (index in 0 until list.length()) {
                    val bso = list.optJSONObject(index) ?: continue
                    val recordId = bso.optString("id")
                    val payload = bso.optString("payload")
                    if (recordId.isEmpty() || payload.isEmpty()) continue
                    records.getOrPut(collection) { sortedMapOf() }[recordId] = payload
                    success.put(recordId)
                }
                val modified = tick(collection)
                json(
                    JSONObject().put("modified", modified).put("success", success).put("failed", JSONObject()),
                    modified,
                )
            }
            else -> missing
        }
    }

    private fun seconds(time: Double) = String.format(Locale.ROOT, "%.2f", time)

    private fun b64(bytes: ByteArray): String = Base64.getEncoder().encodeToString(bytes)
}
