package com.github.pacalini.pica_comic

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction

data class HistoryWidgetIdentity(val type: Long, val target: String, val sourceKey: String?) {
    init {
        require(target.isNotEmpty() && target.toByteArray(Charsets.UTF_8).size <= 2048)
        require(target.none { it.code < 32 })
        require(sourceKey == null || (sourceKey.isNotEmpty() && sourceKey.toByteArray(Charsets.UTF_8).size <= 128))
        require(!builtinKeys.containsKey(type) || builtinKeys[type] == sourceKey)
    }

    fun toMap(): Map<String, Any?> = mapOf("type" to type, "target" to target, "sourceKey" to sourceKey)

    companion object {
        private val builtinKeys = mapOf(
            -1L to "local-folder", 0L to "picacg", 1L to "ehentai", 2L to "jm",
            3L to "hitomi", 4L to "htmanga", 5L to "nhentai",
        )

        fun fromJson(map: JSONObject): HistoryWidgetIdentity {
            val type = when (val value = map.opt("type")) {
                is Int -> value.toLong()
                is Long -> value
                else -> error("Invalid widget integer")
            }
            val target = map.opt("target") as? String ?: error("Invalid widget target")
            val sourceKey = when (val value = map.opt("sourceKey")) {
                null, JSONObject.NULL -> null
                is String -> value
                else -> error("Invalid widget source")
            }
            return HistoryWidgetIdentity(type, target, sourceKey)
        }
    }
}

data class HistoryWidgetEntry(
    val identity: HistoryWidgetIdentity,
    val title: String,
    val sourceName: String,
    val lastReadAt: Long,
    val episode: Long,
    val page: Long,
    val thumbnail: String?,
)

data class HistoryWidgetSnapshot(val updatedAt: Long, val entries: List<HistoryWidgetEntry>) {
    companion object {
        const val MAX_JSON_BYTES = 64 * 1024
        const val MAX_ENTRIES = 6
        const val MAX_THUMBNAIL_BYTES = 96 * 1024
        const val MAX_THUMBNAIL_WIDTH = 120
        const val MAX_THUMBNAIL_HEIGHT = 168
        private const val MAX_TIME = 8640000000000000L
        private val thumbnailName = Regex("^[a-f0-9]{64}\\.png$")

        fun directory(filesDirectory: File): File {
            val directory = File(filesDirectory.canonicalFile, "history_widget")
            require(directory.canonicalFile == directory.absoluteFile)
            require(!directory.exists() || directory.isDirectory)
            return directory
        }

        fun read(directory: File): HistoryWidgetSnapshot {
            val file = File(directory.canonicalFile, "snapshot.json")
            require(file.canonicalFile == file.absoluteFile)
            if (!file.exists()) return HistoryWidgetSnapshot(0, emptyList())
            val bytes = readBoundedFile(file, MAX_JSON_BYTES)
            val decoder = Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
            return decode(decoder.decode(ByteBuffer.wrap(bytes)).toString())
        }

        fun decode(encoded: String): HistoryWidgetSnapshot {
            require(encoded.toByteArray(Charsets.UTF_8).size <= MAX_JSON_BYTES)
            val tokener = JSONTokener(encoded)
            val map = tokener.nextValue() as? JSONObject ?: error("Invalid widget snapshot")
            require(tokener.nextClean() == '\u0000')
            require(integer(map, "version") == 1L)
            val updatedAt = time(map, "updatedAt")
            val entries = map.opt("entries") as? JSONArray ?: error("Invalid widget entries")
            require(entries.length() <= MAX_ENTRIES)
            val identities = HashSet<HistoryWidgetIdentity>()
            val result = (0 until entries.length()).map { index ->
                val item = entries.opt(index) as? JSONObject ?: error("Invalid widget entry")
                val identityMap = item.opt("identity") as? JSONObject ?: error("Invalid widget identity")
                val identity = HistoryWidgetIdentity.fromJson(identityMap)
                require(identities.add(identity))
                val title = string(item, "title")
                val sourceName = string(item, "sourceName")
                require(title.codePointCount(0, title.length) <= 256)
                require(sourceName.codePointCount(0, sourceName.length) <= 64)
                val episode = integer(item, "episode")
                val page = integer(item, "page")
                require(episode >= 0 && page >= 0)
                val thumbnail = nullableString(item, "thumbnail")
                require(thumbnail == null || thumbnailName.matches(thumbnail))
                HistoryWidgetEntry(identity, title, sourceName, time(item, "lastReadAt"), episode, page, thumbnail)
            }
            return HistoryWidgetSnapshot(updatedAt, result)
        }

        fun readThumbnail(directory: File, name: String): ByteArray {
            require(thumbnailName.matches(name))
            return readBoundedFile(File(directory.canonicalFile, name), MAX_THUMBNAIL_BYTES)
        }

        private fun readBoundedFile(file: File, limit: Int): ByteArray {
            require(file.isFile && file.canonicalFile == file.absoluteFile)
            require(file.length() in 1..limit.toLong())
            file.inputStream().use { input ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(4096)
                while (true) {
                    val count = input.read(buffer, 0, minOf(buffer.size, limit + 1 - output.size()))
                    if (count < 0) return output.toByteArray()
                    output.write(buffer, 0, count)
                    require(output.size() <= limit)
                }
            }
        }

        private fun integer(map: JSONObject, key: String): Long = when (val value = map.opt(key)) {
            is Int -> value.toLong()
            is Long -> value
            else -> error("Invalid widget integer")
        }

        private fun time(map: JSONObject, key: String): Long = integer(map, key).also {
            require(it in -MAX_TIME..MAX_TIME)
        }

        private fun string(map: JSONObject, key: String): String =
            map.opt(key) as? String ?: error("Invalid widget string")

        private fun nullableString(map: JSONObject, key: String): String? = when (val value = map.opt(key)) {
            null, JSONObject.NULL -> null
            is String -> value
            else -> error("Invalid widget string")
        }
    }
}
