package de.kjell.zencompanion

import de.kjell.zencompanion.ui.browser.ReaderArticle
import de.kjell.zencompanion.ui.browser.ReaderBlock
import de.kjell.zencompanion.ui.browser.ReaderFind
import de.kjell.zencompanion.ui.browser.ReaderMatch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The find bar searches the reader's own text while the reader covers the page. */
class ReaderFindTests {
    private val article = ReaderArticle(
        title = "Cats and dogs",
        site = "",
        byline = "By a cat person",
        blocks = listOf(
            // Repeats the title: the reader drops it, so find must not count it.
            ReaderBlock("h1", "Cats and dogs"),
            ReaderBlock("p", "A CAT sleeps. Another cat eats."),
            ReaderBlock("p", "Dogs bark."),
        ),
    )

    @Test
    fun textsFollowWhatTheReaderShows() {
        assertEquals(
            listOf("Cats and dogs", "Cats and dogs", "By a cat person", "A CAT sleeps. Another cat eats.", "Dogs bark."),
            ReaderFind.texts(article),
        )
    }

    @Test
    fun matchesIgnoreCaseInReadingOrder() {
        val find = ReaderFind.search(article, "cat")

        assertEquals(
            listOf(
                // The line above the title falls back to the title without a site.
                ReaderMatch(0, 0, 3),
                ReaderMatch(1, 0, 3),
                ReaderMatch(2, 5, 8),
                ReaderMatch(3, 2, 5),
                ReaderMatch(3, 22, 25),
            ),
            find.matches,
        )
        assertEquals("1/5", find.progress)
        assertEquals(ReaderMatch(0, 0, 3), find.activeMatch)
    }

    @Test
    fun matchesDoNotOverlap() {
        val find = ReaderFind.search(article.copy(blocks = listOf(ReaderBlock("p", "aaaa"))), "aa")

        assertEquals(listOf(ReaderMatch(3, 0, 2), ReaderMatch(3, 2, 4)), find.matches)
    }

    @Test
    fun stepsGoRoundBothWays() {
        val find = ReaderFind.search(article, "dogs")
        assertEquals(3, find.matches.size)

        assertEquals("2/3", find.step(forward = true).progress)
        assertEquals("1/3", find.step(true).step(true).step(true).progress)
        assertEquals("3/3", find.step(forward = false).progress)
    }

    @Test
    fun nothingFoundHasNoCounter() {
        val find = ReaderFind.search(article, "horse")

        assertNull(find.progress)
        assertNull(find.activeMatch)
        assertEquals(find, find.step(forward = true))
        assertNull(ReaderFind.search(article, "").progress)
    }
}
