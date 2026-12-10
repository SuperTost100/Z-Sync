package de.kjell.zencompanion

import de.kjell.zencompanion.data.BlockList
import de.kjell.zencompanion.data.CosmeticFilters
import de.kjell.zencompanion.data.CosmeticPayload
import de.kjell.zencompanion.data.ContentBlockingSettings
import de.kjell.zencompanion.data.FilterList
import de.kjell.zencompanion.data.ParsedLists
import de.kjell.zencompanion.data.ParsedListsCache
import de.kjell.zencompanion.data.cosmeticCSS
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.ByteBuffer
import java.util.zip.CRC32

/** The parsed lists kept between launches, and the element rules a page asks for. */
class ParsedListsCacheTests {
    @get:Rule
    val temporary = TemporaryFolder()

    private val easylistText = File("src/main/assets/content-blocking/easylist.txt").readText()
    private val easyprivacyText = File("src/main/assets/content-blocking/easyprivacy.txt").readText()

    /** What a load of the bundled lists parses, plus a list without a version line, as Peter Lowe's is. */
    private val bundled by lazy {
        ParsedLists(
            lists = hashMapOf(
                FilterList.EASYLIST.id to BlockList.parse(easylistText),
                FilterList.EASYPRIVACY.id to BlockList.parse(easyprivacyText),
                FilterList.PETER_LOWE.id to BlockList.parse(
                    "[Adblock Plus]\n!Title: no version\n||ads.example^\n@@||ok.ads.example^\$domain=a.example|b.example\n",
                ),
            ),
            cosmetic = CosmeticFilters.parse(listOf(easylistText)),
        )
    }

    private val key = "app 15 1000 easylist=- easyprivacy=- peterlowe=10:20 hagezi-light=-"

    @Test
    fun aCachedLoadEqualsTheParseOfTheBundledLists() {
        val decoded = ParsedListsCache.decode(ParsedListsCache.encode(key, bundled), key)

        assertNotNull(decoded)
        assertSameLists(bundled, decoded!!)
        assertTrue(decoded.complete)
    }

    @Test
    fun aListWithoutElementRulesOrWithoutListsRoundTrips() {
        val empty = ParsedLists(emptyMap(), null)
        val decoded = ParsedListsCache.decode(ParsedListsCache.encode(key, empty), key)
        assertNotNull(decoded)
        assertSameLists(empty, decoded!!)
    }

    @Test
    fun anotherKeyOrFormatIsAMiss() {
        val bytes = ParsedListsCache.encode(key, bundled)
        assertNull(ParsedListsCache.decode(bytes, "$key x"))
        assertNull(ParsedListsCache.decode(bytes, ""))

        // A file from another format, with a checksum that matches it.
        val body = String(bytes, 0, bytes.size - Long.SIZE_BYTES, Charsets.UTF_8)
        val header = "zsync-parsed-lists ${ParsedListsCache.FORMAT}\n"
        assertTrue(body.startsWith(header))
        val older = body.replaceFirst(header, "zsync-parsed-lists ${ParsedListsCache.FORMAT - 1}\n")
        assertNull(ParsedListsCache.decode(withChecksum(older), key))
        // The same body with its own header still reads, so the line above is what failed it.
        assertNotNull(ParsedListsCache.decode(withChecksum(body), key))
    }

    @Test
    fun aTruncatedFileIsAMiss() {
        val bytes = ParsedListsCache.encode(key, bundled)
        for (size in listOf(0, 1, 7, 8, 100, bytes.size / 2, bytes.size - 9, bytes.size - 8, bytes.size - 1)) {
            assertNull("$size bytes", ParsedListsCache.decode(bytes.copyOf(size), key))
        }
    }

    @Test
    fun aFlippedByteIsAMiss() {
        val bytes = ParsedListsCache.encode(key, bundled)
        for (position in listOf(0, 5, 40, bytes.size / 3, bytes.size / 2, bytes.size - 9, bytes.size - 8, bytes.size - 1)) {
            val damaged = bytes.copyOf()
            damaged[position] = (damaged[position].toInt() xor 0x01).toByte()
            assertNull("byte $position", ParsedListsCache.decode(damaged, key))
        }
    }

    @Test
    fun countsThatDisagreeWithTheLinesAreAMissEvenWithAGoodChecksum() {
        val small = ParsedLists(
            mapOf(FilterList.EASYLIST.id to BlockList.parse("[Adblock Plus]\n! Version: 1\n||a.example^\n||b.example^\n")),
            null,
        )
        val body = String(ParsedListsCache.encode(key, small).let { it.copyOf(it.size - Long.SIZE_BYTES) }, Charsets.UTF_8)
        val sizeLine = "\n2\n"
        assertTrue(body.contains(sizeLine))
        for (count in listOf("3", "1", "-1", "999999999", "x")) {
            assertNull(count, ParsedListsCache.decode(withChecksum(body.replaceFirst(sizeLine, "\n$count\n")), key))
        }
        // Lines left after the last section.
        assertNull(ParsedListsCache.decode(withChecksum(body + "extra\n"), key))
        assertNull(ParsedListsCache.decode(withChecksum("garbage"), key))
    }

    @Test
    fun theKeyChangesWithEveryInputOfTheParse() {
        val folder = temporary.newFolder()
        val file = File(folder, "easylist.txt")
        fun keyNow(appVersion: Int = 15, installedAt: Long = 1000L) =
            ParsedListsCache.key(appVersion, installedAt, listOf(FilterList.EASYLIST.id to file))

        val missing = keyNow()
        file.writeText("[Adblock Plus]\n||a.example^\n")
        file.setLastModified(1_700_000_000_000L)
        val written = keyNow()
        assertNotEquals(missing, written)
        assertEquals(written, keyNow())

        // A new copy of the same size, written later.
        file.writeText("[Adblock Plus]\n||b.example^\n")
        file.setLastModified(1_700_000_060_000L)
        assertNotEquals(written, keyNow())
        // Another size, same time.
        val sameTime = keyNow()
        file.writeText("[Adblock Plus]\n||longer.example^\n")
        file.setLastModified(1_700_000_060_000L)
        assertNotEquals(sameTime, keyNow())

        assertNotEquals(keyNow(), keyNow(appVersion = 16))
        assertNotEquals(keyNow(), keyNow(installedAt = 2000L))
    }

    @Test
    fun aListUpdateReplacesTheCache() {
        val folder = temporary.newFolder()
        val download = File(folder, "easyprivacy.txt")
        val cacheFile = File(folder, "parsed.cache")
        download.writeText(easyprivacyText)
        download.setLastModified(1_700_000_000_000L)
        val before = ParsedListsCache.key(15, 1000L, listOf(FilterList.EASYPRIVACY.id to download))
        val first = ParsedLists(mapOf(FilterList.EASYPRIVACY.id to BlockList.parse(easyprivacyText)), null)
        assertTrue(ParsedListsCache.write(cacheFile, before, first))
        assertSameLists(first, ParsedListsCache.read(cacheFile, before)!!)

        // The daily check brings a new copy: the old result no longer matches.
        val updatedText = easyprivacyText.replaceFirst("! Version: ", "! Version: 9") + "||added.example^\n"
        download.writeText(updatedText)
        download.setLastModified(1_700_086_400_000L)
        val after = ParsedListsCache.key(15, 1000L, listOf(FilterList.EASYPRIVACY.id to download))
        assertNotEquals(before, after)
        assertNull(ParsedListsCache.read(cacheFile, after))

        val second = ParsedLists(mapOf(FilterList.EASYPRIVACY.id to BlockList.parse(updatedText)), null)
        assertTrue(ParsedListsCache.write(cacheFile, after, second))
        val read = ParsedListsCache.read(cacheFile, after)!!
        assertSameLists(second, read)
        assertTrue(read.lists.getValue(FilterList.EASYPRIVACY.id).anywhere.contains("added.example"))
        assertNull(ParsedListsCache.read(cacheFile, before))
        // Written through a temporary file that is gone afterwards.
        assertEquals(listOf("easyprivacy.txt", "parsed.cache"), folder.list()!!.sorted())
    }

    @Test
    fun aMissingCacheIsAMiss() {
        assertNull(ParsedListsCache.read(File(temporary.root, "absent.cache"), key))
    }

    @Test
    fun theElementRulesAnswerIsTheSameStringAsBefore() {
        val filters = CosmeticFilters.parse(listOf(easylistText))
        val payload = CosmeticPayload(filters)
        val on = ContentBlockingSettings()
        // A site with exceptions to generic rules, and one with its own rules.
        val excepting = filters.exceptions.keys.first { filters.excludedGeneric(it).isNotEmpty() }
        val ownRules = filters.byDomain.keys.first { filters.selectors(it).isNotEmpty() }
        val hosts = listOf(
            null, "", "news.example", "www.youtube.com", "youtube.com", "www.google.com", "sub.$ownRules",
            ownRules, excepting, "www.$excepting",
        )
        for (host in hosts) {
            // The answer as it was built before: one array of all the chunks.
            val before = JSONArray(payload.chunksFor(host)).toString()
            assertEquals("host $host", before, payload.json(host))
            assertEquals("host $host", before, cosmeticCSS(payload, host, null, on))
        }
        assertTrue(payload.json(ownRules).length > payload.json("news.example").length)

        // The small cases: no generic rules, no site rules, neither.
        val siteOnly = CosmeticPayload(CosmeticFilters.parse(listOf("news.example##.promo\n")))
        assertEquals("[\".promo{display:none!important}\"]", siteOnly.json("news.example"))
        assertEquals(JSONArray(siteOnly.chunksFor("news.example")).toString(), siteOnly.json("news.example"))
        assertEquals("[]", siteOnly.json("other.example"))
        assertEquals("[]", CosmeticPayload(CosmeticFilters.parse(listOf(""))).json("news.example"))
        val quoted = CosmeticPayload(CosmeticFilters.parse(listOf("##a[href=\"</x\"]\nnews.example##[title=\"a/b\"]\n")))
        assertEquals(JSONArray(quoted.chunksFor("news.example")).toString(), quoted.json("news.example"))
    }

    private fun withChecksum(body: String): ByteArray {
        val bytes = body.toByteArray(Charsets.UTF_8)
        val crc = CRC32().apply { update(bytes) }.value
        return bytes + ByteBuffer.allocate(Long.SIZE_BYTES).putLong(crc).array()
    }

    private fun assertSameLists(expected: ParsedLists, actual: ParsedLists) {
        assertEquals(expected.lists.keys, actual.lists.keys)
        assertEquals("the map is filled in the same order", expected.lists.keys.toList(), actual.lists.keys.toList())
        for ((id, list) in expected.lists) {
            val other = actual.lists.getValue(id)
            assertEquals(id, list.version, other.version)
            assertEquals(id, list.anywhere, other.anywhere)
            assertEquals(id, list.thirdParty, other.thirdParty)
            assertEquals(id, list.allowedEverywhere, other.allowedEverywhere)
            assertEquals(id, list.allowedFirstParty, other.allowedFirstParty)
            assertEquals(id, list.allowedOn, other.allowedOn)
            assertEquals(id, list.allowedPages, other.allowedPages)
            assertEquals(id, list.ruleCount, other.ruleCount)
        }
        val cosmetic = expected.cosmetic
        if (cosmetic == null) {
            assertNull(actual.cosmetic)
            return
        }
        val other = actual.cosmetic!!
        // Order matters here: it is the order of the rules on the page.
        assertEquals(cosmetic.generic, other.generic)
        assertEquals(cosmetic.byDomain, other.byDomain)
        assertEquals(cosmetic.exceptions, other.exceptions)
        assertFalse(cosmetic.generic.isEmpty())
    }
}
