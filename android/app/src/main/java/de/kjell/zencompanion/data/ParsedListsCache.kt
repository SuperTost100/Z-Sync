package de.kjell.zencompanion.data

import de.kjell.zencompanion.util.moveOver
import java.io.File
import java.nio.ByteBuffer
import java.util.zip.CRC32

/** What one load of the lists produces: the parsed lists by id, and the ad list's element rules. */
internal class ParsedLists(
    val lists: Map<String, BlockList>,
    val cosmetic: CosmeticFilters?,
    /** False when a file that is there could not be read: such a result is never cached. */
    val complete: Boolean = true,
)

/**
 * The parsed lists from the last load, kept so a launch reads them back
 * instead of parsing the list texts again, which costs seconds on a phone
 * while the first page's requests wait for the lists.
 *
 * The file is lines of UTF-8 (no rule contains a line break), each set as its
 * size and then its entries, followed by a CRC32 of all of it. It is only used
 * when its format and key match exactly; the key names every input of the
 * parse, so anything else means the lists are parsed from their texts again.
 */
internal object ParsedListsCache {
    /** Raise when the layout or what a parser produces changes. */
    const val FORMAT = 1
    private const val MAGIC = "zsync-parsed-lists"

    /**
     * Everything a load's result depends on: this build of the app (its
     * bundled lists and its parsers) and each downloaded file's size and
     * modification time. A list update writes a new file, so it changes the key.
     */
    fun key(appVersion: Int, installedAt: Long, downloads: List<Pair<String, File>>): String = buildString {
        append("app ").append(appVersion).append(' ').append(installedAt)
        for ((id, file) in downloads) {
            append(' ').append(id).append('=')
            if (file.exists()) append(file.length()).append(':').append(file.lastModified()) else append('-')
        }
    }

    /** The cached result for [key], or null when the file is missing, stale or damaged. */
    fun read(file: File, key: String): ParsedLists? =
        runCatching { file.readBytes() }.getOrNull()?.let { decode(it, key) }

    /** Writes next to the cache and renames over it, so a reader never sees half a file. */
    fun write(file: File, key: String, parsed: ParsedLists): Boolean {
        val bytes = runCatching { encode(key, parsed) }.getOrNull() ?: return false
        file.parentFile?.mkdirs()
        val partial = File(file.parentFile, "${file.name}.part")
        if (runCatching { partial.writeBytes(bytes) }.isSuccess && partial.moveOver(file)) return true
        partial.delete()
        return false
    }

    fun encode(key: String, parsed: ParsedLists): ByteArray {
        val out = StringBuilder()
        fun line(value: String) {
            // A break inside a value would shift every line after it.
            require('\n' !in value)
            out.append(value).append('\n')
        }
        fun strings(values: Collection<String>) {
            line(values.size.toString())
            values.forEach(::line)
        }
        fun optional(value: String?) {
            if (value == null) line("0") else {
                line("1")
                line(value)
            }
        }
        line("$MAGIC $FORMAT")
        line(key)
        // In the table's order, so a read fills its map in the order a parse does.
        val ids = FilterList.all.map { it.id }.filter { it in parsed.lists }
        require(ids.size == parsed.lists.size)
        line(ids.size.toString())
        for (id in ids) {
            val list = parsed.lists.getValue(id)
            line(id)
            optional(list.version)
            strings(list.anywhere)
            strings(list.thirdParty)
            strings(list.allowedEverywhere)
            strings(list.allowedFirstParty)
            line(list.allowedOn.size.toString())
            for ((domain, sites) in list.allowedOn) {
                line(domain)
                strings(sites)
            }
            strings(list.allowedPages)
        }
        val cosmetic = parsed.cosmetic
        line(if (cosmetic == null) "0" else "1")
        if (cosmetic != null) {
            strings(cosmetic.generic)
            line(cosmetic.byDomain.size.toString())
            for ((domain, selectors) in cosmetic.byDomain) {
                line(domain)
                strings(selectors)
            }
            line(cosmetic.exceptions.size.toString())
            for ((domain, selectors) in cosmetic.exceptions) {
                line(domain)
                strings(selectors)
            }
        }
        val body = out.toString().toByteArray(Charsets.UTF_8)
        val crc = CRC32().apply { update(body) }.value
        return body + ByteBuffer.allocate(Long.SIZE_BYTES).putLong(crc).array()
    }

    /** Null for anything but a whole file of this format and [key]: a damaged file is a miss, never a crash. */
    fun decode(bytes: ByteArray, key: String): ParsedLists? = runCatching decode@{
        if (bytes.size < Long.SIZE_BYTES) return@decode null
        val end = bytes.size - Long.SIZE_BYTES
        val crc = CRC32().apply { update(bytes, 0, end) }.value
        if (ByteBuffer.wrap(bytes, end, Long.SIZE_BYTES).long != crc) return@decode null
        val reader = Lines(bytes, end)
        if (reader.next() != "$MAGIC $FORMAT" || reader.next() != key) return@decode null

        val lists = HashMap<String, BlockList>()
        repeat(reader.count()) {
            // Read in the order `encode` wrote them.
            val id = reader.next()
            val version = reader.optional()
            val anywhere = reader.strings(HashSet())
            val thirdParty = reader.strings(HashSet())
            val allowedEverywhere = reader.strings(HashSet())
            val allowedFirstParty = reader.strings(HashSet())
            val allowedOn = HashMap<String, Set<String>>()
            repeat(reader.count()) { allowedOn[reader.next()] = reader.strings(HashSet()) }
            val allowedPages = reader.strings(HashSet())
            lists[id] = BlockList(
                anywhere = anywhere,
                thirdParty = thirdParty,
                allowedEverywhere = allowedEverywhere,
                allowedFirstParty = allowedFirstParty,
                allowedOn = allowedOn,
                allowedPages = allowedPages,
                version = version,
            )
        }
        val cosmetic = when (reader.next()) {
            "0" -> null
            "1" -> {
                val generic = reader.strings(ArrayList())
                val byDomain = HashMap<String, List<String>>()
                repeat(reader.count()) { byDomain[reader.next()] = reader.strings(ArrayList()) }
                val exceptions = HashMap<String, Set<String>>()
                repeat(reader.count()) { exceptions[reader.next()] = reader.strings(HashSet()) }
                CosmeticFilters(generic = generic, byDomain = byDomain, exceptions = exceptions)
            }
            else -> return@decode null
        }
        // Anything left over means the counts and the lines disagree.
        if (!reader.atEnd) return@decode null
        ParsedLists(lists, cosmetic)
    }.getOrNull()

    /** Reads the body line by line; running past its end throws, which [decode] turns into a miss. */
    private class Lines(private val bytes: ByteArray, private val end: Int) {
        private var position = 0

        val atEnd: Boolean get() = position == end

        fun next(): String {
            var stop = position
            while (stop < end && bytes[stop] != NEWLINE) stop++
            check(stop < end) { "cache ends inside a line" }
            val value = String(bytes, position, stop - position, Charsets.UTF_8)
            position = stop + 1
            return value
        }

        /** A size; each entry takes at least one byte, so a damaged one can't ask for more memory than the file holds. */
        fun count(): Int {
            val count = next().toInt()
            check(count in 0..(end - position))
            return count
        }

        fun optional(): String? = when (next()) {
            "0" -> null
            "1" -> next()
            else -> throw IllegalStateException("bad optional value")
        }

        fun <C : MutableCollection<String>> strings(into: C): C {
            repeat(count()) { into.add(next()) }
            return into
        }

        private companion object {
            const val NEWLINE = '\n'.code.toByte()
        }
    }
}
