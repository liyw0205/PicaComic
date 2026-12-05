package com.github.pacalini.pica_comic

import org.json.JSONObject
import org.json.JSONTokener
import java.util.UUID

data class HistoryWidgetLaunch(
    val sessionId: String,
    val sequence: Long,
    val identity: HistoryWidgetIdentity,
) {
    val eventId: String get() = "$sessionId/$sequence"
    fun toMap(): Map<String, Any?> = mapOf("eventId" to eventId, "identity" to identity.toMap())
}

object HistoryWidgetLaunchProtocol {
    const val ACTION = "com.github.pacalini.pica_comic.HISTORY_WIDGET_OPEN"
    const val EXTRA_IDENTITY = "pica_comic.history_widget.identity"
    const val MAX_JSON_BYTES = 8 * 1024

    fun encodeIdentity(identity: HistoryWidgetIdentity): String = JSONObject()
        .put("type", identity.type)
        .put("target", identity.target)
        .put("sourceKey", identity.sourceKey ?: JSONObject.NULL)
        .toString()

    fun decodeIdentity(encoded: String): HistoryWidgetIdentity {
        require(encoded.length <= MAX_JSON_BYTES && encoded.toByteArray(Charsets.UTF_8).size <= MAX_JSON_BYTES)
        val tokener = JSONTokener(encoded)
        val map = tokener.nextValue() as? JSONObject ?: error("Invalid widget launch")
        require(tokener.nextClean() == '\u0000')
        require(map.length() == 3 && map.has("type") && map.has("target") && map.has("sourceKey"))
        return HistoryWidgetIdentity.fromJson(map)
    }
}

class HistoryWidgetLaunchQueue {
    private var sessionId = UUID.randomUUID().toString()
    private var sequence = 0L
    private var pending: HistoryWidgetLaunch? = null

    @Synchronized
    fun offer(encoded: String): HistoryWidgetLaunch {
        val identity = HistoryWidgetLaunchProtocol.decodeIdentity(encoded)
        if (sequence == Long.MAX_VALUE) {
            sessionId = UUID.randomUUID().toString()
            sequence = 0
        }
        return HistoryWidgetLaunch(sessionId, ++sequence, identity).also { pending = it }
    }

    @Synchronized
    fun take(): HistoryWidgetLaunch? = pending.also { pending = null }
}
