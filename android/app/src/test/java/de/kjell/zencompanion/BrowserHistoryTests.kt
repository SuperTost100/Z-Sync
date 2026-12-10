package de.kjell.zencompanion

import de.kjell.zencompanion.data.BrowserVisit
import de.kjell.zencompanion.data.SearchSuggestions
import de.kjell.zencompanion.data.cleanedHistory
import de.kjell.zencompanion.data.historyAddress
import de.kjell.zencompanion.data.searchVisits
import de.kjell.zencompanion.data.visitSuggestions
import de.kjell.zencompanion.data.withVisit
import de.kjell.zencompanion.data.withVisitTitle
import de.kjell.zencompanion.ui.screens.dayOf
import java.util.Calendar
import java.util.TimeZone
import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class BrowserHistoryTests {
    private fun List<BrowserVisit>.with(url: String, title: String = "") = withVisit(this, url, title, now = 1L)

    @Test
    fun onlyWebPagesAreKept() {
        assertNull(historyAddress("about:blank"))
        assertNull(historyAddress("blob:https://example.com/1"))
        assertNull(historyAddress(null))
        val visits = emptyList<BrowserVisit>()
        assertSame(visits, withVisit(visits, "data:text/plain,hi", "", 1L))
    }

    @Test
    fun anAddressNeverKeepsItsPassword() {
        assertEquals("https://example.com/private", historyAddress("https://reader:secret@example.com/private"))
        assertEquals("https://example.com/a@b", historyAddress("https://example.com/a@b"))
        assertEquals("example.com/private", BrowserVisit("https://example.com/private", "", 1L, 1).displayAddress)
    }

    @Test
    fun aStoredEntryNeverKeepsItsPassword() {
        val stored = listOf(
            BrowserVisit("https://reader:secret@example.com/private", "Private", 2L, 1),
            BrowserVisit("about:blank", "", 3L, 1),
        )
        assertEquals(listOf(BrowserVisit("https://example.com/private", "Private", 2L, 1)), cleanedHistory(stored))
    }

    @Test
    fun twoStoredEntriesOfOnePageBecomeOne() {
        val stored = listOf(
            BrowserVisit("https://reader:secret@example.com/a", "Old", 1L, 2),
            BrowserVisit("https://b.example", "B", 2L, 1),
            BrowserVisit("https://example.com/a", "", 5L, 3),
        )
        assertEquals(
            listOf(
                BrowserVisit("https://example.com/a", "Old", 5L, 5),
                BrowserVisit("https://b.example", "B", 2L, 1),
            ),
            cleanedHistory(stored),
        )
    }

    @Test
    fun aCleanListNeedsNoRewrite() {
        val clean = listOf(BrowserVisit("https://example.com/a", "A", 1L, 1))
        assertNull(cleanedHistory(clean))
    }

    @Test
    fun aJumpInsideAPageIsThePage() {
        val visits = emptyList<BrowserVisit>().with("https://example.com/a#one").with("https://example.com/a#two")
        assertEquals(listOf("https://example.com/a"), visits.map { it.url })
        assertEquals(2, visits.first().visits)
    }

    @Test
    fun aReturnMovesThePageToTheTopAndKeepsItsTitle() {
        val visits = emptyList<BrowserVisit>()
            .with("https://a.example", "A")
            .with("https://b.example", "B")
            .with("https://a.example")
        assertEquals(listOf("https://a.example", "https://b.example"), visits.map { it.url })
        assertEquals("A", visits.first().title)
    }

    @Test
    fun theOldestPagesGoFirst() {
        var visits = emptyList<BrowserVisit>()
        repeat(4) { visits = withVisit(visits, "https://example.com/$it", "", 1L, limit = 3) }
        assertEquals(3, visits.size)
        assertTrue(visits.none { it.url.endsWith("/0") })
    }

    @Test
    fun searchNeedsEveryWordInTitleOrAddress() {
        val visits = emptyList<BrowserVisit>()
            .with("https://news.example/rust", "Hello Rust")
            .with("https://news.example/go", "Hello Go")
        assertEquals(listOf("Hello Rust"), searchVisits(visits, "hello RUST").map { it.title })
        assertEquals(2, searchVisits(visits, "").size)
        assertTrue(searchVisits(visits, "python").isEmpty())
    }

    @Test
    fun suggestionsPutTheSiteNameFirstThenTheMostVisited() {
        val visits = emptyList<BrowserVisit>()
            .with("https://other.example/github", "About GitHub")
            .with("https://github.com/a", "A")
            .with("https://github.com/b", "B")
            .with("https://github.com/b", "B")
        assertEquals(
            listOf("https://github.com/b", "https://github.com/a", "https://other.example/github"),
            visitSuggestions(visits, "git", limit = 3).map { it.url },
        )
        assertEquals(2, visitSuggestions(visits, "git").size)
    }

    @Test
    fun onlyARealMatchIsSuggested() {
        val visits = emptyList<BrowserVisit>().with("https://github.com/login?next=rust", "Sign in to GitHub")
        assertEquals(1, visitSuggestions(visits, "sign").size)
        assertEquals(1, visitSuggestions(visits, "https://www.github").size)
        assertEquals(1, visitSuggestions(visits, "log").size)
        assertTrue(visitSuggestions(visits, "hub").isEmpty())
        assertTrue(visitSuggestions(visits, "rust").isEmpty())
        assertTrue(visitSuggestions(visits, "g").isEmpty())
        assertTrue(visitSuggestions(visits, "sign python").isEmpty())
    }

    @Test
    fun theListNeverPassesEightRows() {
        val eight = (1..8).map(Int::toString)
        assertEquals(8, SearchSuggestions.fitting(eight, 0).size)
        assertEquals(eight.take(6), SearchSuggestions.fitting(eight, 2))
        assertEquals(listOf("a"), SearchSuggestions.fitting(listOf("a"), 2))
    }

    @Test
    fun suggestionsLeaveOutTheOpenPageAndBlankText() {
        val visits = emptyList<BrowserVisit>().with("https://example.com/", "Example")
        assertTrue(visitSuggestions(visits, "example", current = "https://example.com/").isEmpty())
        assertTrue(visitSuggestions(visits, "   ").isEmpty())
    }

    @Test
    fun aLateTitleReplacesTheOldOneButEmptyDoesNot() {
        val visits = emptyList<BrowserVisit>().with("https://a.example", "Old")
        assertEquals("New", withVisitTitle(visits, "https://a.example", "New").first().title)
        assertSame(visits, withVisitTitle(visits, "https://a.example", ""))
        assertSame(visits, withVisitTitle(visits, "https://b.example", "New"))
    }

    @Test
    fun aHostDropsItsWww() {
        assertEquals("example.com", BrowserVisit("https://www.example.com/a?b", "", 1L, 1).host)
    }

    @Test
    fun theShownAddressTellsPagesOfASiteApart() {
        assertEquals("example.com/a?b=1", BrowserVisit("https://www.example.com/a?b=1", "", 1L, 1).displayAddress)
        assertEquals("example.com", BrowserVisit("https://example.com/", "", 1L, 1).displayAddress)
    }

    @Test
    fun visitsOfOneDayShareAGroup() {
        val calendar = Calendar.getInstance(TimeZone.getTimeZone("UTC"))
        val morning = 1_800_000_000_000L
        assertEquals(dayOf(morning, calendar), dayOf(morning + 60_000L, calendar))
        assertNotEquals(dayOf(morning, calendar), dayOf(morning + 24 * 60 * 60_000L, calendar))
    }

    @Test
    fun cleaningInOnePassGivesTheListTheOldWayGave() {
        assertNull(cleanedHistory(emptyList()))
        for (seed in 0 until 50) {
            val stored = storedHistory(Random(seed), size = seed * 20)
            assertEquals("seed $seed", cleanedTheOldWay(stored), cleanedHistory(stored))
        }
    }

    @Test
    fun keptWordsSuggestWhatSplittingOnEveryKeystrokeDid() {
        val queries = listOf(
            "", " ", "g", "ex", "EX", "Exa", "github", "GIT HUB", "sign in", "sign python", "café", "CAFÉ",
            "cafe", "ÉCOLE", "naïve", "über straße", "日本", "https://www.exa", "http://", "www.", "a1",
            "news rust", "login", "page 3", "example.com/a", "?", "q=rust",
        )
        for (seed in 0 until 10) {
            val random = Random(seed)
            val stored = storedHistory(random, size = 300)
            val visits = cleanedHistory(stored) ?: stored
            val current = visits.getOrNull(random.nextInt(visits.size + 1))?.url
            queries.forEach { query ->
                assertEquals(
                    "seed $seed, \"$query\"",
                    suggestedTheOldWay(visits, query, current, limit = 5),
                    visitSuggestions(visits, query, current, limit = 5),
                )
            }
        }
    }

    @Test
    fun aNewTitleIsSuggestedByItsOwnWords() {
        val visits = emptyList<BrowserVisit>().with("https://a.example/page", "Old name")
        assertEquals(1, visitSuggestions(visits, "old").size)
        val renamed = withVisitTitle(visits, "https://a.example/page", "Fresh")
        assertTrue(visitSuggestions(renamed, "old").isEmpty())
        assertEquals(1, visitSuggestions(renamed, "fresh").size)
    }

    /** History as older builds may have stored it: logins, jumps, repeats, pages that are not web pages. */
    private fun storedHistory(random: Random, size: Int): List<BrowserVisit> {
        val hosts = listOf("example.com", "www.example.com", "github.com", "news.example", "café.example", "日本.example")
        val schemes = listOf("https://", "http://", "HTTPS://", "about:", "data:text/plain,", "blob:https://")
        val titles = listOf("", "Example", "GitHub - Sign in", "Café Crème", "École naïve", "Über Straße", "日本語", "Page 3")
        return List(size) {
            val login = if (random.nextInt(6) == 0) "reader:secret@" else ""
            val path = listOf("", "/", "/a", "/a/b", "/login?next=rust", "/a#top", "/search?q=rust#r", "/a@b")
                .random(random)
            BrowserVisit(
                url = schemes.random(random) + login + hosts.random(random) + path,
                title = titles.random(random),
                lastVisited = random.nextLong(0, 10),
                visits = random.nextInt(1, 5),
            )
        }
    }

    /** `cleanedHistory` as it was before it kept an index of the addresses it had seen. */
    private fun cleanedTheOldWay(visits: List<BrowserVisit>): List<BrowserVisit>? {
        val cleaned = mutableListOf<BrowserVisit>()
        visits.forEach { visit ->
            val address = historyAddress(visit.url) ?: return@forEach
            val at = cleaned.indexOfFirst { it.url == address }
            if (at < 0) {
                cleaned += visit.copy(url = address)
                return@forEach
            }
            val kept = cleaned[at]
            val visitIsNewer = visit.lastVisited >= kept.lastVisited
            val newer = if (visitIsNewer) visit else kept
            val older = if (visitIsNewer) kept else visit
            cleaned[at] = kept.copy(
                title = newer.title.ifEmpty { older.title },
                lastVisited = newer.lastVisited,
                visits = kept.visits + visit.visits,
            )
        }
        return if (cleaned == visits) null else cleaned
    }

    /** `visitSuggestions` as it was when it split every page into words on each keystroke. */
    private fun suggestedTheOldWay(visits: List<BrowserVisit>, text: String, current: String?, limit: Int): List<BrowserVisit> {
        val nonWord = Regex("[^\\p{L}\\p{N}]+")
        fun tokens(text: String) = text.lowercase().split(nonWord).filter { it.isNotEmpty() }
        var value = text.trim().lowercase()
        listOf("https://", "http://", "www.").forEach { value = value.removePrefix(it) }
        val typed = tokens(value)
        if (typed.sumOf { it.length } < 2) return emptyList()
        val open = historyAddress(current)
        return visits
            .filter { visit ->
                val pageWords = tokens(visit.title) + tokens(visit.displayAddress.substringBefore('?'))
                visit.url != open && typed.all { word -> pageWords.any { it.startsWith(word) } }
            }
            .map { it to it.host.lowercase().startsWith(typed.first()) }
            .sortedWith(compareByDescending<Pair<BrowserVisit, Boolean>> { it.second }.thenByDescending { it.first.visits })
            .take(limit)
            .map { it.first }
    }
}
