package de.kjell.zencompanion

import de.kjell.zencompanion.ui.browser.BlockedCountBatcher
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class BlockedCountBatcherTests {
    /** The main thread: runnables wait here until a test runs them. */
    private val pending = ArrayDeque<Runnable>()

    /** The page's document, as `PageSession` checks it before taking a count. */
    private var currentGeneration = 1
    private val shown = mutableListOf<Int>()

    private val batcher = BlockedCountBatcher(
        schedule = { pending.addLast(it) },
        deliver = { generation, count -> if (generation == currentGeneration) shown += count },
    )

    private fun runMain() {
        while (pending.isNotEmpty()) pending.removeFirst().run()
    }

    @Test
    fun aBurstOfCountsReachesThePageOnceWithTheLastCount() {
        batcher.offer(1, 0)
        for (count in 1..150) batcher.offer(1, count)
        assertEquals(1, pending.size)
        runMain()
        assertEquals(listOf(150), shown)
    }

    @Test
    fun countsAfterADeliveryScheduleTheNextOne() {
        for (count in 1..10) batcher.offer(1, count)
        runMain()
        for (count in 11..20) batcher.offer(1, count)
        runMain()
        assertEquals(listOf(10, 20), shown)
        assertTrue(pending.isEmpty())
    }

    @Test
    fun aCountOfferedWhileOneIsDeliveredIsNotLost() {
        // A request thread offers right after the main thread took the count.
        lateinit var racing: BlockedCountBatcher
        racing = BlockedCountBatcher(
            schedule = { pending.addLast(it) },
            deliver = { _, count ->
                shown += count
                if (count == 1) racing.offer(1, 2)
            },
        )
        racing.offer(1, 1)
        runMain()
        assertEquals(listOf(1, 2), shown)
    }

    @Test
    fun aCountOfTheLastDocumentIsDropped() {
        batcher.offer(1, 7)
        // The next document started on the main thread before the count went out.
        currentGeneration = 2
        runMain()
        assertEquals(emptyList<Int>(), shown)
    }

    @Test
    fun aLateCountOfTheLastDocumentDoesNotHideTheNewOne() {
        batcher.offer(1, 40)
        currentGeneration = 2
        batcher.offer(2, 0)
        // A request thread of the old document reports after the new one started.
        batcher.offer(1, 41)
        runMain()
        assertEquals(listOf(0), shown)
    }

    @Test
    fun aLowerCountFromAnotherThreadDoesNotReplaceAHigherOne() {
        batcher.offer(1, 6)
        batcher.offer(1, 5)
        runMain()
        assertEquals(listOf(6), shown)
    }

    @Test
    fun aLowerCountAfterADeliveryIsNotShown() {
        batcher.offer(1, 7)
        runMain()
        batcher.offer(1, 6)
        assertTrue(pending.isEmpty())
        runMain()
        assertEquals(listOf(7), shown)
    }

    /**
     * The old path posted every count on its own; the page then showed the
     * last one whose document was still current. Batched, the page ends on
     * the same number, whenever the main thread gets to run.
     */
    @Test
    fun settlesOnTheSameCountAsPostingEachOne() {
        // generation, count, and whether the main thread runs after it.
        val events = listOf(
            Triple(1, 0, false), Triple(1, 1, false), Triple(1, 2, true), Triple(1, 3, false),
            Triple(2, 0, false), Triple(2, 1, true), Triple(2, 2, false), Triple(2, 3, false),
            Triple(2, 4, true), Triple(2, 5, false), Triple(3, 0, true), Triple(3, 1, false),
            Triple(3, 2, false), Triple(3, 3, false),
        )
        val oldPosts = ArrayDeque<Runnable>()
        val oldShown = mutableListOf<Int>()
        for ((generation, count, mainRuns) in events) {
            currentGeneration = generation
            oldPosts.addLast(Runnable { if (generation == currentGeneration) oldShown += count })
            batcher.offer(generation, count)
            if (mainRuns) {
                while (oldPosts.isNotEmpty()) oldPosts.removeFirst().run()
                runMain()
            }
        }
        while (oldPosts.isNotEmpty()) oldPosts.removeFirst().run()
        runMain()
        assertEquals(oldShown.last(), shown.last())
        assertEquals(3, shown.last())
        assertTrue(shown.size < oldShown.size)
    }
}
