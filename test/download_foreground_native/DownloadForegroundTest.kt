package com.github.pacalini.pica_comic

import java.io.File
import org.json.JSONObject

private var passed = 0
private fun test(name: String, body: () -> Unit) { body(); passed++; println("PASS $name") }
private fun invalid(body: () -> Unit) {
    var failed = false
    try { body() } catch (_: Exception) { failed = true }
    check(failed) { "Invalid input was accepted" }
}
private const val SESSION = "bb1fbbbd-3461-466c-b1af-696cc9024f64"
private fun progress() = DownloadForegroundProgress(10, 0, "Preparing", "Tasks")
private fun command(revision: Long, run: Long = 1, operation: DownloadForegroundOperation = DownloadForegroundOperation.START, session: String = SESSION) =
    DownloadForegroundCommand(operation, DownloadForegroundStamp(session, revision, run), if (operation == DownloadForegroundOperation.STOP) null else progress())

private class Driver : DownloadForegroundDriver {
    var present = false
    var stopping = false
    var published = true
    var removed = true
    var launchError = false
    var removeError = false
    var launches = 0
    var removals = 0
    val publications = mutableListOf<DownloadForegroundStamp>()
    val timers = mutableListOf<() -> Unit>()
    var cancelled = 0
    override fun available(): Boolean = present && !stopping
    override fun launch() { launches++; if (launchError) error("Background start denied") }
    override fun publish(stamp: DownloadForegroundStamp, progress: DownloadForegroundProgress): Boolean { check(present); publications.add(stamp); return published }
    override fun remove(): Boolean { removals++; if (removeError) error("Removal failed"); if (removed) stopping = true; return removed }
    override fun after(milliseconds: Long, action: () -> Unit): () -> Unit {
        check(milliseconds == 4000L)
        timers.add(action)
        return { timers.remove(action); cancelled++ }
    }
}

private class Fixture {
    val driver = Driver()
    val events = mutableListOf<DownloadForegroundEvent>()
    val errors = mutableListOf<Exception>()
    val controller = DownloadForegroundController(driver, { events.add(it) }, { errors.add(it) })
    val session = checkNotNull(controller.open())
    val replies = mutableListOf<Boolean>()
    fun send(revision: Long, run: Long = 1, operation: DownloadForegroundOperation = DownloadForegroundOperation.START, session: String = this.session) =
        controller.command(command(revision, run, operation, session)) { replies.add(it) }
    fun started() { driver.present = true; driver.stopping = false; controller.started() }
    fun stamp(revision: Long = 1, run: Long = 1) = DownloadForegroundStamp(session, revision, run)
}

fun main(args: Array<String>) {
    check(args.size == 2)
    val json = JSONObject(File(args[0]).readText())
    val data = json.keys().asSequence().associateWith { key ->
        val value = json.get(key)
        if (value is JSONObject) value.keys().asSequence().associateWith { value.get(it) } else value
    }
    test("real Dart command fixture parses without coercion and native event roundtrips") {
        val start = DownloadForegroundCommand.parse("start", data)
        check(start == command(1))
        check(start.progress!!.completed == 10 && start.progress!!.total == 0)
        val event = DownloadForegroundEvent(start.stamp, "timeout")
        check(event.toMap().keys == setOf("session", "run", "reason"))
        File(args[1]).writeText(JSONObject(event.toMap()).toString())
    }
    test("schema and extra fields cannot smuggle metadata") {
        for (value in listOf(null, emptyMap<String, Any>(), data + ("cookie" to "private"), data - "run")) invalid { DownloadForegroundCommand.parse("start", value) }
        invalid { DownloadForegroundCommand.parse("other", data) }
        invalid { DownloadForegroundCommand.parse("stop", data) }
        check(DownloadForegroundCommand.parse("stop", data - "progress").progress == null)
    }
    test("counters reject float, string, negative and unsafe integer values") {
        for (field in listOf("revision", "run")) {
            for (value in listOf(-1, 1.0, "1", true, 0x20000000000000L)) invalid { DownloadForegroundCommand.parse("start", data + (field to value)) }
        }
        invalid { DownloadForegroundCommand.parse("start", data + ("run" to 0)) }
        invalid { DownloadForegroundCommand.parse("start", data + ("revision" to 0)) }
        check(DownloadForegroundCommand.parse("stop", (data - "progress") + ("run" to 0)).stamp.run == 0L)
    }
    test("sessions and UTF-8 budgets match Dart validation") {
        for (value in listOf("", "../path", SESSION.uppercase(), "$SESSION\n")) invalid { DownloadForegroundCommand.parse("start", data + ("session" to value)) }
        for (title in listOf("", " ", "x\n", "\u00e9".repeat(129))) invalid { DownloadForegroundProgress(0, 0, title, "") }
        invalid { DownloadForegroundProgress(0, 0, "title", "x".repeat(1025)) }
        invalid { DownloadForegroundProgress(0, 0, "title", "x\u007f") }
        check(DownloadForegroundProgress(0, 0, "\u00e9".repeat(128), "x".repeat(1024)).title.length == 128)
        invalid { DownloadForegroundProgress(11, 10, "title", "") }
        val raw = (data["progress"] as Map<*, *>).entries.associate { it.key to it.value }
        for (value in listOf(-1, 1.0, "1", 0x80000000L)) invalid { DownloadForegroundProgress.parse(raw + ("completed" to value)) }
    }
    test("start acknowledgement waits for actual promotion") {
        val f = Fixture(); f.send(1)
        check(f.replies.isEmpty() && f.driver.launches == 1)
        f.started()
        check(f.replies == listOf(true) && f.driver.publications == listOf(f.stamp()))
        check(f.driver.timers.isEmpty())
    }
    test("stop fences pending start before acknowledgement and delayed service cannot publish") {
        val f = Fixture(); f.send(1); f.send(2, operation = DownloadForegroundOperation.STOP)
        check(f.replies == listOf(false, true))
        f.started()
        check(f.driver.publications.isEmpty())
        f.send(1); f.send(3)
        check(f.replies.takeLast(2) == listOf(false, false))
    }
    test("new run survives old start, stop, timeout and destruction") {
        val f = Fixture(); f.send(1); f.started(); f.send(2, operation = DownloadForegroundOperation.STOP)
        f.send(3, run = 2)
        f.controller.timeout(f.stamp()); f.controller.destroyed(f.stamp())
        f.send(100, operation = DownloadForegroundOperation.STOP)
        f.started()
        check(f.replies == listOf(true, true, false, true))
        check(f.driver.publications.last().run == 2L && f.events.isEmpty())
    }
    test("duplicate commands and backwards revisions are rejected without effects") {
        val f = Fixture(); f.send(1); f.started(); val size = f.driver.publications.size
        f.send(1); f.send(1, operation = DownloadForegroundOperation.UPDATE)
        check(f.replies == listOf(true, false, false) && f.driver.publications.size == size)
    }
    test("progress updates retain the run and cannot revive idle service") {
        val f = Fixture(); f.send(1, operation = DownloadForegroundOperation.UPDATE)
        check(f.replies == listOf(false))
        f.send(2); f.started(); f.send(3, operation = DownloadForegroundOperation.UPDATE)
        check(f.replies == listOf(false, true, true))
        f.send(4, operation = DownloadForegroundOperation.STOP); f.send(5, operation = DownloadForegroundOperation.UPDATE)
        check(f.replies.last() == false)
    }
    test("replacement session and obsolete engine close cannot stop the new owner") {
        val f = Fixture(); f.send(1); f.started()
        val next = checkNotNull(f.controller.open())
        check(next != f.session)
        f.send(2, session = f.session)
        f.send(1, session = next)
        val removals = f.driver.removals
        f.controller.close(f.session)
        f.started()
        check(f.driver.removals == removals && f.replies == listOf(true, false, true))
    }
    test("engine close fences all late commands without automatic restart") {
        val f = Fixture(); f.send(1); f.controller.close(f.session); f.started(); f.send(2, run = 2)
        check(f.driver.publications.isEmpty() && f.replies == listOf(false, false))
    }
    test("bounded start timeout rejects late promotion and allows explicit new run") {
        val f = Fixture(); f.send(1); val timeout = f.driver.timers.single(); timeout()
        check(f.replies == listOf(false) && f.driver.timers.isEmpty())
        f.started(); check(f.driver.publications.isEmpty())
        f.send(2); f.send(3, run = 2)
        f.started()
        check(f.replies == listOf(false, false, true))
    }
    test("background start rejection and promotion rejection are false acknowledgements") {
        val f = Fixture(); f.driver.launchError = true; f.send(1)
        check(f.replies == listOf(false) && f.errors.size == 1)
        val g = Fixture(); g.driver.published = false; g.send(1); g.started()
        check(g.replies == listOf(false) && g.events.isEmpty())
    }
    test("unconfirmed removal is not reported as successful stop or open") {
        val f = Fixture(); f.send(1); f.started(); f.driver.removed = false
        f.send(2, operation = DownloadForegroundOperation.STOP)
        check(f.replies == listOf(true, false) && f.controller.open() == null)
        f.driver.removed = true
        check(f.controller.open() != null)
    }
    test("timeout uses session/run rather than progress revision and emits only once") {
        val f = Fixture(); f.send(1); f.started(); f.send(2, operation = DownloadForegroundOperation.UPDATE)
        f.controller.timeout(f.stamp()); f.controller.timeout(f.stamp()); f.controller.destroyed(f.stamp())
        check(f.events.single().reason == "timeout")
        f.send(3); check(f.replies.last() == false)
        f.send(4, run = 2); f.started(); check(f.replies.last() == true)
    }
    test("timeout with unknown removal waits for destruction before fallback event") {
        val f = Fixture(); f.send(1); f.started(); f.driver.removed = false
        f.controller.timeout(f.stamp()); check(f.events.isEmpty())
        f.send(2, run = 2); check(f.replies.last() == false)
        f.controller.destroyed(f.stamp()); check(f.events.single().reason == "timeout")
    }
    test("system destruction emits stopped but explicit stop does not") {
        val f = Fixture(); f.send(1); f.started(); f.controller.destroyed(f.stamp()); f.controller.destroyed(f.stamp())
        check(f.events.single().reason == "stopped")
        val g = Fixture(); g.send(1); g.started(); g.send(2, operation = DownloadForegroundOperation.STOP); g.controller.destroyed(g.stamp())
        check(g.events.isEmpty())
    }
    test("1000 pending starts retain one callback and one timer") {
        val f = Fixture()
        repeat(1000) { f.send(it + 1L) }
        check(f.replies.size == 999 && f.replies.none { it } && f.driver.timers.size == 1 && f.driver.launches == 1)
        f.started(); check(f.replies.last() && f.driver.publications.single().revision == 1000L)
    }
    test("late cancelled timer cannot stop a replacement run") {
        val f = Fixture(); f.send(1); val old = f.driver.timers.single()
        f.send(2, operation = DownloadForegroundOperation.STOP); f.send(3, run = 2); f.started(); old()
        check(f.replies == listOf(false, true, true) && f.events.isEmpty())
    }
    test("notification clicks retain one pending navigation and consume once") {
        val clicks = DownloadForegroundLaunchQueue(); check(!clicks.take())
        repeat(1000) { clicks.offer() }
        check(clicks.take() && !clicks.take())
    }
    test("resume does not promote a lingering stopped service before a fresh system start") {
        val f = Fixture(); f.send(1); f.started(); f.send(2, operation = DownloadForegroundOperation.STOP)
        check(f.driver.present && f.driver.stopping)
        f.send(3, run = 2)
        check(f.driver.launches == 2 && f.driver.publications.size == 1 && f.replies == listOf(true, true))
        f.controller.destroyed(null)
        f.started()
        check(f.replies == listOf(true, true, true) && f.driver.publications.last().run == 2L)
    }
    test("platform removal exceptions are observed without a successful acknowledgement") {
        val f = Fixture(); f.send(1); f.started(); f.driver.removeError = true
        f.send(2, operation = DownloadForegroundOperation.STOP)
        check(f.replies == listOf(true, false) && f.errors.size == 1)
        f.driver.removeError = false
        f.send(3, operation = DownloadForegroundOperation.STOP)
        check(f.replies.last())
    }
    test("throwing diagnostics and delayed replies cannot interrupt cleanup") {
        val driver = Driver()
        val controller = DownloadForegroundController(driver, { error("Event callback failed") }, { error("Diagnostic callback failed") })
        val owner = checkNotNull(controller.open())
        driver.launchError = true
        var replies = 0
        controller.command(command(1, session = owner)) { replies++; error("Reply callback failed") }
        check(replies == 1 && driver.timers.isEmpty() && driver.removals >= 2)
        controller.close(owner)
    }
    println("$passed native download foreground tests passed")
}
