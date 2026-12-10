package de.kjell.zencompanion

import de.kjell.zencompanion.data.AccountStore
import de.kjell.zencompanion.data.BookmarkKind
import de.kjell.zencompanion.data.BookmarkTreeIndex
import de.kjell.zencompanion.data.BookmarksSaving
import de.kjell.zencompanion.data.BookmarksSource
import de.kjell.zencompanion.data.LocalBookmarks
import de.kjell.zencompanion.data.LocalBookmarksFile
import de.kjell.zencompanion.data.findBookmarkNode
import de.kjell.zencompanion.data.zenParentOf
import de.kjell.zencompanion.sync.BookmarkNode
import de.kjell.zencompanion.sync.BookmarkNodeKind
import de.kjell.zencompanion.sync.BookmarkUrl
import de.kjell.zencompanion.sync.BookmarksSyncService
import de.kjell.zencompanion.sync.SyncHttpTransport
import de.kjell.zencompanion.sync.ZenBookmarksCache
import java.io.File
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * "Is this page bookmarked, and where": the lookups the Save tile runs on
 * every page change answer from an in-memory copy of each file and an index,
 * so they must give what the old tree walks gave, and every write must show
 * in the next answer.
 */
class BookmarkLookupTests {
    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var context: TestFilesContext

    private var previousAuth: SyncHttpTransport? = null
    private var previousSync: SyncHttpTransport? = null

    @Before
    fun setUp() {
        AccountStore.resetForTests()
        AccountStore.secureStoreFactory = { null }
        context = TestFilesContext(temporary.newFolder("files"))
        BookmarksSyncService.clearCache(context)
    }

    @After
    fun tearDown() {
        previousSync?.let { AccountStore.syncTransport = it }
        previousAuth?.let { AccountStore.authTransport = it }
        AccountStore.resetForTests()
        AccountStore.restoreDefaultFactoriesForTests()
    }

    // MARK: - Same answers as the walk

    /** Addresses the matching treats as equal (a bare origin's slash) or not (paths, fragments, case). */
    private val queries = listOf(
        "https://top.example/",
        "https://top.example",
        "https://top.example/#top",
        "https://TOP.example/",
        "https://nested.example/a/b#frag",
        "https://nested.example/a/b",
        "https://nested.example/a/b/",
        "https://case.example/Path",
        "https://case.example/path",
        "https://path.example/dir/",
        "https://path.example/dir",
        "https://query.example/?q=1",
        "https://query.example?q=1",
        "https://twice.example/",
        "https://mobile.example",
        "https://mobile.example/",
        "https://under-empty-id.example/",
        "https://duplicate-id.example/",
        "https://dup-node.example/",
        "https://not-saved.example/",
        "not a url/",
        "",
    )

    private fun zenFixture(): List<BookmarkNode> = listOf(
        root(
            "toolbar",
            bookmark("bm-top", "https://top.example/"),
            folder(
                "f-outer",
                folder(
                    "f-inner",
                    bookmark("bm-nested", "https://nested.example/a/b#frag"),
                    bookmark("bm-twice-1", "https://twice.example"),
                ),
                bookmark("bm-case", "https://case.example/Path"),
            ),
            bookmark("bm-path", "https://path.example/dir/"),
            bookmark("bm-query", "https://query.example/?q=1"),
            // An id that appears twice: the walk reports the first one's parent.
            folder("dup", bookmark("bm-dup-id", "https://duplicate-id.example/")),
        ),
        root(
            "mobile",
            bookmark("bm-mobile", "https://mobile.example"),
            bookmark("bm-twice-2", "https://twice.example/"),
            folder("", bookmark("bm-under-empty", "https://under-empty-id.example/")),
            folder("f-dup-holder", bookmark("dup", "https://dup-node.example/")),
        ),
    )

    @Test
    fun theTreeIndexAnswersLikeTheTreeWalk() {
        val tree = zenFixture()
        val index = BookmarkTreeIndex(tree)
        var found = 0
        for (query in queries) {
            val walked = findBookmarkNode(tree, query)?.let { it.id to zenParentOf(tree, it.id) }
            val indexed = index.place(query)?.let { it.node.id to it.folderId }
            assertEquals("lookup of '$query'", walked, indexed)
            if (walked != null) found++
        }
        // The comparison above must not pass on misses alone.
        assertEquals("the comparison must not pass on misses alone", 12, found)
        assertEquals("f-inner", index.place("https://nested.example/a/b#frag")?.folderId)
        assertEquals("toolbar", index.place("https://top.example")?.folderId)
        assertEquals("the first node with the id names the parent", "toolbar", index.place("https://dup-node.example/")?.folderId)
        assertEquals("bm-twice-1", index.place("https://twice.example/")?.node?.id)
    }

    @Test
    fun theLocalFileAnswersLikeTheListWalk() {
        val file = File(temporary.newFolder("local"), "bookmarks.json")
        val items = JSONArray()
        fun item(id: String, kind: String, url: String? = null, parent: String? = null) {
            items.put(
                JSONObject().put("id", id).put("kind", kind).put("title", id).put("dateAdded", 1).apply {
                    url?.let { put("url", it) }
                    parent?.let { put("parentId", it) }
                },
            )
        }
        item("f-outer", "folder")
        item("f-inner", "folder", parent = "f-outer")
        item("top", "bookmark", "https://top.example/")
        item("nested", "bookmark", "https://nested.example/a/b#frag", "f-inner")
        item("twice-1", "bookmark", "https://twice.example", "f-outer")
        item("twice-2", "bookmark", "https://twice.example/")
        item("case", "bookmark", "https://case.example/Path", "f-inner")
        item("path", "bookmark", "https://path.example/dir/")
        item("query", "bookmark", "https://query.example/?q=1")
        item("mobile", "bookmark", "https://mobile.example", "gone")
        file.writeText(JSONObject().put("version", 1).put("items", items).toString())
        val bookmarks = LocalBookmarksFile(file)

        var found = 0
        for (query in queries + queries.map { "  $it\n" }) {
            // The lookup as it was: the first bookmark whose address is the same.
            val walked = bookmarks.items().firstOrNull {
                it.kind == BookmarkKind.BOOKMARK && BookmarkUrl.same(it.url, query.trim())
            }
            assertEquals("lookup of '$query'", walked, bookmarks.bookmarkForUrl(query))
            if (walked != null) found++
        }
        assertEquals("the comparison must not pass on misses alone", 18, found)
        assertEquals("twice-1", bookmarks.bookmarkForUrl("https://twice.example/")?.id)
        assertEquals("f-inner", bookmarks.bookmarkForUrl("https://nested.example/a/b#frag")?.parentId)
    }

    // MARK: - Every write shows

    @Test
    fun everyCustomWriteShowsInTheNextLookup() {
        val url = "https://page.example/"
        LocalBookmarks.start(context)
        assertNull(BookmarksSaving.destination(context, url, BookmarksSource.LOCAL))

        val saved = LocalBookmarks.addBookmark(url, "Page")!!
        assertEquals(null, BookmarksSaving.destination(context, url, BookmarksSource.LOCAL)?.folderId)
        assertNotNull(BookmarksSaving.destination(context, url, BookmarksSource.LOCAL))

        val folder = LocalBookmarks.addFolder("Reading")!!
        assertTrue(LocalBookmarks.move(saved.id, folder.id))
        assertEquals(folder.id, BookmarksSaving.destination(context, url, BookmarksSource.LOCAL)?.folderId)

        assertTrue(LocalBookmarks.rename(saved.id, "Renamed"))
        assertEquals("Renamed", BookmarksSaving.savedTitle(context, url, BookmarksSource.LOCAL))

        assertTrue(LocalBookmarks.delete(saved.id))
        assertNull(BookmarksSaving.destination(context, url, BookmarksSource.LOCAL))
    }

    /**
     * A write through another instance on the same file drops the shared
     * copy itself: even when the file keeps its size and the clock did not
     * move, the next read sees it.
     */
    @Test
    fun aWriteThroughAnotherInstanceShowsEvenWithTheSameStamp() {
        val file = File(temporary.newFolder("local"), "bookmarks.json")
        val mine = LocalBookmarksFile(file)
        val saved = mine.addBookmark("https://page.example/", "Aaa")
        val stamp = file.lastModified()
        val length = file.length()
        assertEquals("Aaa", mine.bookmarkForUrl("https://page.example/")?.title)

        assertTrue(LocalBookmarksFile(file).rename(saved.id, "Bbb"))
        assertTrue(file.setLastModified(stamp))
        assertEquals("the fixture keeps the stamp", length, file.length())
        assertEquals(stamp, file.lastModified())

        assertEquals("Bbb", mine.bookmarkForUrl("https://page.example/")?.title)
    }

    /** A write that bypasses this code (another process, a restore) shows through the file's stamp. */
    @Test
    fun aWriteFromOutsideShowsThroughTheFileStamp() {
        val file = File(temporary.newFolder("local"), "bookmarks.json")
        val bookmarks = LocalBookmarksFile(file)
        bookmarks.addBookmark("https://page.example/", "Page")
        assertNotNull(bookmarks.bookmarkForUrl("https://page.example/"))

        file.writeText("""{"version":1,"items":[]}""")
        assertTrue(file.setLastModified(file.lastModified() + 2_000))

        assertNull(bookmarks.bookmarkForUrl("https://page.example/"))
        assertTrue(bookmarks.items().isEmpty())
    }

    /**
     * A fetch's publication and a sign-out's clearing both show in the next
     * Zen lookup, even when the new cache file has the old one's size and
     * modification time.
     */
    @Test
    fun everyZenCacheWriteShowsInTheNextLookup() = runBlocking {
        val first = "https://aaa.example/"
        val second = "https://bbb.example/"
        val server = BookmarkSyncTestServer(testAccountKb, testStorageKeys())
        server.records = zenRecords(first)
        previousAuth = AccountStore.authTransport
        previousSync = AccountStore.syncTransport
        signInForTests(context, server)

        BookmarksSyncService.fetchTree(context)
        assertEquals("toolbar", BookmarksSaving.destination(context, first, BookmarksSource.ZEN)?.folderId)
        assertNull(BookmarksSaving.destination(context, second, BookmarksSource.ZEN))
        val stamp = cacheFile().lastModified()
        val length = cacheFile().length()

        // The other device moved the page on: same ids and lengths, new address.
        server.records = zenRecords(second)
        BookmarksSyncService.fetchTree(context)
        assertTrue(cacheFile().setLastModified(stamp))
        assertEquals("the fixture keeps the stamp", length, cacheFile().length())

        assertNull(BookmarksSaving.destination(context, first, BookmarksSource.ZEN))
        assertEquals("toolbar", BookmarksSaving.destination(context, second, BookmarksSource.ZEN)?.folderId)
        assertEquals("Page", BookmarksSaving.savedTitle(context, second, BookmarksSource.ZEN))

        // Sign-out clears the cache.
        BookmarksSyncService.clearCache(context)
        assertNull(BookmarksSaving.destination(context, second, BookmarksSource.ZEN))
    }

    /** The cached tree belongs to one account: another account never reads it from memory either. */
    @Test
    fun aZenLookupFollowsTheAccount() {
        val url = "https://page.example/"
        val tree = listOf(root("toolbar", bookmark("bm", url)))
        cacheFile().writeText(ZenBookmarksCache.encode(tree, null))
        assertEquals("toolbar", BookmarksSaving.destination(context, url, BookmarksSource.ZEN)?.folderId)

        // The signed-out store was resolved by that lookup; signing in starts afresh.
        AccountStore.resetForTests()
        previousAuth = AccountStore.authTransport
        previousSync = AccountStore.syncTransport
        signInForTests(context, BookmarkSyncTestServer(testAccountKb, testStorageKeys()))

        assertNull(BookmarksSaving.destination(context, url, BookmarksSource.ZEN))
    }

    // MARK: - Helpers

    private fun cacheFile() = File(context.filesDir, "bookmarks-sync-cache.json")

    private fun bookmark(id: String, url: String) =
        BookmarkNode(id = id, kind = BookmarkNodeKind.BOOKMARK, title = id, url = url)

    private fun folder(id: String, vararg children: BookmarkNode) =
        BookmarkNode(id = id, kind = BookmarkNodeKind.FOLDER, title = id, children = children.toList())

    private fun root(id: String, vararg children: BookmarkNode) = folder(id, *children).copy(isRoot = true)

    private fun zenRecords(url: String): List<JSONObject> = listOf(
        JSONObject()
            .put("id", "toolbar")
            .put("type", "folder")
            .put("parentid", "places")
            .put("title", "Bookmarks Toolbar")
            .put("children", JSONArray().put("b-1")),
        JSONObject()
            .put("id", "b-1")
            .put("type", "bookmark")
            .put("parentid", "toolbar")
            .put("title", "Page")
            .put("bmkUri", url),
    )
}
