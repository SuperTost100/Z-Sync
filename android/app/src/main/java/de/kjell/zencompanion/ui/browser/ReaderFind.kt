package de.kjell.zencompanion.ui.browser

/** One match of the find bar's query in the reader: the text it is in (see [ReaderFind.texts]) and where. */
data class ReaderMatch(val text: Int, val start: Int, val end: Int)

/**
 * The find bar while the reader is up. The reader covers the page, so the web
 * view's own find would count and highlight text nobody sees: the bar searches
 * what the reader shows instead.
 */
data class ReaderFind(
    val matches: List<ReaderMatch> = emptyList(),
    /** The highlighted match, an index into [matches]. */
    val active: Int = 0,
) {
    val activeMatch: ReaderMatch? get() = matches.getOrNull(active)

    val progress: String? get() = findProgress(active, matches.size)

    /** The next or the previous match, round from the last to the first. */
    fun step(forward: Boolean): ReaderFind {
        if (matches.isEmpty()) return this
        return copy(active = Math.floorMod(active + if (forward) 1 else -1, matches.size))
    }

    companion object {
        /** How many of [texts] the reader's header holds, before the blocks. */
        const val HEADER_TEXTS = 3

        /**
         * The reader's text in the order it shows it: the line above the
         * title, the title, the byline, then the blocks. An empty one is not
         * shown and finds nothing.
         */
        fun texts(article: ReaderArticle): List<String> =
            listOf(article.site.ifEmpty { article.title }, article.title, article.byline) +
                article.shownBlocks().map { it.text }

        /** Every match of [query], ignoring case, the way the page's own find counts them. */
        fun search(article: ReaderArticle, query: String): ReaderFind {
            if (query.isEmpty()) return ReaderFind()
            val matches = mutableListOf<ReaderMatch>()
            texts(article).forEachIndexed { index, text ->
                var from = 0
                while (true) {
                    val start = text.indexOf(query, from, ignoreCase = true)
                    if (start < 0) break
                    matches += ReaderMatch(index, start, start + query.length)
                    from = start + query.length
                }
            }
            return ReaderFind(matches)
        }
    }
}
