package com.github.pacalini.pica_comic

import org.json.JSONObject

private var passed = 0

private fun test(name: String, body: () -> Unit) {
    body()
    passed++
    println("PASS $name")
}

private fun invalid(body: () -> Unit) {
    var failed = false
    try { body() } catch (_: Exception) { failed = true }
    check(failed) { "Expected invalid input to fail" }
}

fun main() {
    val identity = HistoryWidgetIdentity(5, "674565", "nhentai")
    fun map() = JSONObject(HistoryWidgetLaunchProtocol.encodeIdentity(identity))

    test("identity-only protocol roundtrips all builtin, local and custom sources") {
        val sources = mapOf(-1L to "local-folder", 0L to "picacg", 1L to "ehentai", 2L to "jm",
            3L to "hitomi", 4L to "htmanga", 5L to "nhentai", 42L to "custom", 43L to null)
        for ((type, source) in sources) {
            val value = HistoryWidgetIdentity(type, "book", source)
            check(HistoryWidgetLaunchProtocol.decodeIdentity(HistoryWidgetLaunchProtocol.encodeIdentity(value)) == value)
        }
        check(map().keySet() == setOf("type", "sourceKey", "target"))
    }
    test("invalid schema, trailing input and coercion are rejected") {
        for (value in listOf("", "[]", "null", "{}", "{broken", map().toString() + " false")) {
            invalid { HistoryWidgetLaunchProtocol.decodeIdentity(value) }
        }
        for (value in listOf(5.5, "5", true, JSONObject.NULL)) {
            invalid { HistoryWidgetLaunchProtocol.decodeIdentity(map().put("type", value).toString()) }
        }
        invalid { HistoryWidgetLaunchProtocol.decodeIdentity(map().toString().replace("\"type\":5", "\"type\":5.0")) }
    }
    test("no progress, credentials or unknown fields are accepted") {
        for (field in listOf("page", "episode", "cookie", "url", "title")) {
            invalid { HistoryWidgetLaunchProtocol.decodeIdentity(map().put(field, "old").toString()) }
        }
        for (field in listOf("type", "sourceKey", "target")) {
            val value = map()
            value.remove(field)
            invalid { HistoryWidgetLaunchProtocol.decodeIdentity(value.toString()) }
        }
    }
    test("existing identity validation is reused without truncation") {
        for (target in listOf("", "a".repeat(2049), "id\u0000")) {
            invalid { HistoryWidgetLaunchProtocol.decodeIdentity(map().put("target", target).toString()) }
        }
        invalid { HistoryWidgetLaunchProtocol.decodeIdentity(map().put("sourceKey", "jm").toString()) }
        invalid { HistoryWidgetLaunchProtocol.decodeIdentity(map().put("sourceKey", 1).toString()) }
    }
    test("escaped maximum-length identity fits the bounded JSON budget") {
        val target = "\"\\".repeat(1024)
        val encoded = HistoryWidgetLaunchProtocol.encodeIdentity(HistoryWidgetIdentity(5, target, "nhentai"))
        check(encoded.toByteArray(Charsets.UTF_8).size > 4096)
        check(HistoryWidgetLaunchProtocol.decodeIdentity(encoded).target == target)
        invalid { HistoryWidgetLaunchProtocol.decodeIdentity(" ".repeat(8193)) }
    }
    test("queue is empty before capture and each take consumes exactly once") {
        val queue = HistoryWidgetLaunchQueue()
        check(queue.take() == null)
        val first = queue.offer(map().toString())
        check(queue.take() == first)
        check(queue.take() == null)
        val second = queue.offer(map().toString())
        check(second.eventId != first.eventId)
        check(second.sequence == first.sequence + 1)
        check(second.sessionId == first.sessionId)
        check(queue.take() == second)
        check(queue.take() == null)
    }
    test("1000 unconsumed captures retain only the latest identity") {
        val queue = HistoryWidgetLaunchQueue()
        var last: HistoryWidgetLaunch? = null
        repeat(1000) { index -> last = queue.offer(map().put("target", index.toString()).toString()) }
        check(queue.take() == last)
        check(last!!.sequence == 1000L && last!!.identity.target == "999")
        check(queue.take() == null)
        check(last!!.toMap().keys == setOf("eventId", "identity"))
    }
    test("invalid capture cannot discard a pending valid launch") {
        val queue = HistoryWidgetLaunchQueue()
        val first = queue.offer(map().toString())
        invalid { queue.offer(map().put("page", 99).toString()) }
        check(queue.take() == first)
        check(queue.take() == null)
    }
    test("independent process queues have different session IDs") {
        val first = HistoryWidgetLaunchQueue().offer(map().toString())
        val second = HistoryWidgetLaunchQueue().offer(map().toString())
        check(first.sessionId != second.sessionId)
        check(first.sequence == 1L && second.sequence == 1L)
        check(Regex("^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}/[1-9][0-9]{0,18}$").matches(first.eventId))
    }
    println("$passed native launch tests passed")
}
