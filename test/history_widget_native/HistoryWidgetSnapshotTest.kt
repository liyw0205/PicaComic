package com.github.pacalini.pica_comic

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.file.Files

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

fun main(args: Array<String>) {
    val root = Files.createTempDirectory("history-widget-native-").toFile()
    try {
        val fixture = File(args.single()).readText()
        fun map(): JSONObject = JSONObject(fixture)
        fun entry(): JSONObject = map().getJSONArray("entries").getJSONObject(0)

        test("private directory is fixed and cannot follow a widget symlink") {
            val directory = HistoryWidgetSnapshot.directory(root)
            check(directory == File(root.canonicalFile, "history_widget"))
            val target = File(root, "other").apply { mkdir() }
            Files.createSymbolicLink(directory.toPath(), target.toPath())
            invalid { HistoryWidgetSnapshot.directory(root) }
            directory.delete()
            directory.writeText("not a directory")
            invalid { HistoryWidgetSnapshot.directory(root) }
            directory.delete()
        }

        test("Dart snapshot and all builtin identities roundtrip") {
            val snapshot = HistoryWidgetSnapshot.decode(fixture)
            check(snapshot.entries.size == 6)
            check(snapshot.entries.map { it.identity.type } == listOf(0L, 1L, 2L, 3L, 4L, 5L))
            check(snapshot.entries.last().identity.sourceKey == "nhentai")
            check(snapshot.entries.first().title == "Title 中文")
            check(snapshot.entries.first().episode == 3L && snapshot.entries.first().page == 17L)
            check(snapshot.updatedAt == 1796428800000L)
        }
        test("empty snapshot and missing file") {
            check(HistoryWidgetSnapshot.read(root).entries.isEmpty())
            check(HistoryWidgetSnapshot.decode(map().put("entries", JSONArray()).toString()).entries.isEmpty())
        }
        test("real file read and replacement reflect new snapshot") {
            val file = File(root, "snapshot.json")
            file.writeText(fixture)
            check(HistoryWidgetSnapshot.read(root).entries.size == 6)
            file.writeText(map().put("entries", JSONArray()).toString())
            check(HistoryWidgetSnapshot.read(root).entries.isEmpty())
            file.delete()
        }
        test("integer schema never coerces strings or decimals") {
            invalid { HistoryWidgetSnapshot.decode(fixture.replace("\"version\":1", "\"version\":1.0")) }
            for (bad in listOf(1.5, "1", true, JSONObject.NULL, 2)) {
                invalid { HistoryWidgetSnapshot.decode(map().put("version", bad).toString()) }
            }
            for (field in listOf("episode", "page", "lastReadAt")) {
                invalid { HistoryWidgetSnapshot.decode(fixture.replace("\"$field\":${if (field == "episode") 3 else if (field == "page") 17 else 1}", "\"$field\":1.0")) }
                for (bad in listOf(1.5, "1", true, JSONObject.NULL)) {
                    invalid {
                        HistoryWidgetSnapshot.decode(map().put("entries", JSONArray().put(entry().put(field, bad))).toString())
                    }
                }
            }
        }
        test("timestamp overflow and negative progress are rejected") {
            for (bad in listOf(Long.MIN_VALUE, Long.MAX_VALUE, 8640000000000001L, -8640000000000001L)) {
                invalid { HistoryWidgetSnapshot.decode(map().put("updatedAt", bad).toString()) }
            }
            for (field in listOf("episode", "page")) {
                invalid {
                    HistoryWidgetSnapshot.decode(map().put("entries", JSONArray().put(entry().put(field, -1))).toString())
                }
            }
        }
        test("builtin mismatch, empty, oversized and control identities fail") {
            for (bad in listOf("", "a".repeat(2049), "id\u0000")) {
                val item = entry()
                item.getJSONObject("identity").put("target", bad)
                invalid { HistoryWidgetSnapshot.decode(map().put("entries", JSONArray().put(item)).toString()) }
            }
            val item = entry()
            item.getJSONObject("identity").put("sourceKey", "jm")
            invalid { HistoryWidgetSnapshot.decode(map().put("entries", JSONArray().put(item)).toString()) }
        }
        test("custom missing source and local library retain typed identity") {
            val item = entry()
            item.getJSONObject("identity").put("type", 123456).put("sourceKey", JSONObject.NULL)
            val custom = HistoryWidgetSnapshot.decode(map().put("entries", JSONArray().put(item)).toString()).entries.single()
            check(custom.identity.sourceKey == null && custom.identity.type == 123456L)
            item.getJSONObject("identity").put("type", -1).put("sourceKey", "local-folder")
            check(HistoryWidgetSnapshot.decode(map().put("entries", JSONArray().put(item)).toString()).entries.single().identity.sourceKey == "local-folder")
        }
        test("duplicate identity and entry limits fail") {
            invalid { HistoryWidgetSnapshot.decode(map().put("entries", JSONArray().put(entry()).put(entry())).toString()) }
            val entries = JSONArray()
            repeat(7) { entries.put(entry()) }
            invalid { HistoryWidgetSnapshot.decode(map().put("entries", entries).toString()) }
        }
        test("Unicode counts use codepoints, not UTF-16 length") {
            val title = "\uD83D\uDE00".repeat(256)
            val encoded = map().put("entries", JSONArray().put(entry().put("title", title))).toString()
            check(HistoryWidgetSnapshot.decode(encoded).entries.single().title == title)
            invalid {
                HistoryWidgetSnapshot.decode(map().put("entries", JSONArray().put(entry().put("title", title + "a"))).toString())
            }
            invalid {
                HistoryWidgetSnapshot.decode(map().put("entries", JSONArray().put(entry().put("sourceName", "a".repeat(65)))).toString())
            }
        }
        test("malformed/trailing and oversized JSON fail") {
            for (bad in listOf("{}", "[]", fixture + "{}", "x".repeat(65537))) {
                invalid { HistoryWidgetSnapshot.decode(bad) }
            }
        }
        test("snapshot file rejects oversize, directories, symlinks and invalid UTF-8") {
            val file = File(root, "snapshot.json")
            file.writeText("a".repeat(65537))
            invalid { HistoryWidgetSnapshot.read(root) }
            file.writeBytes(byteArrayOf(0xC3.toByte(), 0x28))
            invalid { HistoryWidgetSnapshot.read(root) }
            file.delete()
            file.mkdir()
            invalid { HistoryWidgetSnapshot.read(root) }
            file.delete()
            val target = File(root, "real.json").apply { writeText(fixture) }
            Files.createSymbolicLink(file.toPath(), target.toPath())
            invalid { HistoryWidgetSnapshot.read(root) }
            file.delete()
        }
        test("thumbnail filename, file kind and byte budget are enforced") {
            val name = "a".repeat(64) + ".png"
            File(root, name).writeBytes(byteArrayOf(1, 2, 3))
            check(HistoryWidgetSnapshot.readThumbnail(root, name).contentEquals(byteArrayOf(1, 2, 3)))
            for (bad in listOf("../other.png", "/outside.png", "a.png", "A".repeat(64) + ".png")) {
                invalid { HistoryWidgetSnapshot.readThumbnail(root, bad) }
                invalid {
                    HistoryWidgetSnapshot.decode(map().put("entries", JSONArray().put(entry().put("thumbnail", bad))).toString())
                }
            }
            File(root, name).writeBytes(ByteArray(HistoryWidgetSnapshot.MAX_THUMBNAIL_BYTES + 1))
            invalid { HistoryWidgetSnapshot.readThumbnail(root, name) }
        }
        println("History widget native: $passed tests passed")
    } finally {
        root.deleteRecursively()
    }
}
