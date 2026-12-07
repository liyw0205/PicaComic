package com.github.pacalini.pica_comic

import java.util.UUID

data class DownloadForegroundProgress(
    val completed: Int,
    val total: Int,
    val title: String,
    val content: String,
) {
    init {
        require(completed >= 0 && total >= 0 && (total == 0 || completed <= total))
        text(title, 256, true)
        text(content, 1024)
    }

    companion object {
        fun parse(value: Any?): DownloadForegroundProgress {
            val map = fields(value, setOf("completed", "total", "title", "content"))
            return DownloadForegroundProgress(
                counter(map["completed"], Int.MAX_VALUE.toLong()).toInt(),
                counter(map["total"], Int.MAX_VALUE.toLong()).toInt(),
                text(map["title"], 256, true),
                text(map["content"], 1024),
            )
        }
    }
}

data class DownloadForegroundStamp(val session: String, val revision: Long, val run: Long) {
    init {
        require(Regex("[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}").matches(session))
        require(revision in 1..MAX_COUNTER && run in 0..MAX_COUNTER)
    }
}

enum class DownloadForegroundOperation { START, UPDATE, STOP }

data class DownloadForegroundCommand(
    val operation: DownloadForegroundOperation,
    val stamp: DownloadForegroundStamp,
    val progress: DownloadForegroundProgress? = null,
) {
    init {
        require(if (operation == DownloadForegroundOperation.STOP) progress == null
            else progress != null && stamp.run > 0)
    }

    companion object {
        fun parse(method: String, value: Any?): DownloadForegroundCommand {
            val operation = when (method) {
                "start" -> DownloadForegroundOperation.START
                "update" -> DownloadForegroundOperation.UPDATE
                "stop" -> DownloadForegroundOperation.STOP
                else -> error("Unknown download foreground command")
            }
            val keys = setOf("session", "revision", "run") +
                if (operation == DownloadForegroundOperation.STOP) emptySet() else setOf("progress")
            val map = fields(value, keys)
            val stamp = DownloadForegroundStamp(
                map["session"] as? String ?: error("Invalid session"),
                counter(map["revision"], positive = true),
                counter(map["run"]),
            )
            val progress = if (operation == DownloadForegroundOperation.STOP) null
                else DownloadForegroundProgress.parse(map["progress"])
            return DownloadForegroundCommand(operation, stamp, progress)
        }
    }
}

data class DownloadForegroundEvent(val stamp: DownloadForegroundStamp, val reason: String) {
    init { require(stamp.run > 0 && reason in setOf("timeout", "stopped")) }
    fun toMap(): Map<String, Any> = mapOf("session" to stamp.session, "run" to stamp.run, "reason" to reason)
}

private const val MAX_COUNTER = 0x1fffffffffffffL

private fun fields(value: Any?, expected: Set<String>): Map<*, *> {
    val map = value as? Map<*, *> ?: error("Invalid foreground fields")
    require(map.keys == expected)
    return map
}

private fun counter(value: Any?, max: Long = MAX_COUNTER, positive: Boolean = false): Long {
    val number = when (value) {
        is Int -> value.toLong()
        is Long -> value
        else -> error("Invalid counter")
    }
    require(number in (if (positive) 1L else 0L)..max)
    return number
}

private fun text(value: Any?, budget: Int, nonEmpty: Boolean = false): String {
    val text = value as? String ?: error("Invalid foreground text")
    require(text.length <= budget && text.toByteArray(Charsets.UTF_8).size <= budget)
    require(text.none { it.code < 32 || it.code == 127 } && (!nonEmpty || text.isNotBlank()))
    return text
}

interface DownloadForegroundDriver {
    fun available(): Boolean
    fun launch()
    fun publish(stamp: DownloadForegroundStamp, progress: DownloadForegroundProgress): Boolean
    fun remove(): Boolean
    fun after(milliseconds: Long, action: () -> Unit): () -> Unit
}

class DownloadForegroundLaunchQueue {
    private var pending = false
    @Synchronized fun offer() { pending = true }
    @Synchronized fun take(): Boolean = pending.also { pending = false }
}

// Called only on the Android main thread. The driver owns platform effects;
// the controller fences them before acknowledging a stop or replacing a session.
class DownloadForegroundController(
    private val driver: DownloadForegroundDriver,
    private val onEvent: (DownloadForegroundEvent) -> Unit,
    private val onError: (Exception) -> Unit,
) {
    private var session: String? = null
    private var revision = 0L
    private var run = 0L
    private var retiredRun = 0L
    private var desired: DownloadForegroundCommand? = null
    private var active: DownloadForegroundStamp? = null
    private var pending: Pending? = null
    private var terminal: DownloadForegroundEvent? = null
    private var launchRequested = false

    private class Pending(val command: DownloadForegroundCommand, val reply: (Boolean) -> Unit) {
        var cancel: (() -> Unit)? = null
    }

    fun open(): String? {
        retire()
        session = null
        terminal = null
        if (!remove()) return null
        session = UUID.randomUUID().toString()
        revision = 0
        run = 0
        retiredRun = 0
        return session
    }

    fun command(command: DownloadForegroundCommand, reply: (Boolean) -> Unit) {
        if (!accept(command)) {
            reply(false)
            return
        }
        when (command.operation) {
            DownloadForegroundOperation.STOP -> {
                retire()
                val removed = remove()
                if (removed) terminal = null
                reply(removed)
            }
            DownloadForegroundOperation.UPDATE -> {
                val published = publish(command)
                if (published) active = command.stamp else fail(command)
                reply(published)
            }
            DownloadForegroundOperation.START -> {
                finish(false)
                val request = Pending(command, reply)
                pending = request
                try {
                    request.cancel = driver.after(4000) {
                        if (pending === request) fail(command)
                    }
                    if (driver.available()) started()
                    else if (!launchRequested) {
                        launchRequested = true
                        driver.launch()
                    }
                } catch (error: Exception) {
                    report(error)
                    fail(command)
                }
            }
        }
    }

    private fun accept(command: DownloadForegroundCommand): Boolean {
        val stamp = command.stamp
        if (stamp.session != session || stamp.revision <= revision || stamp.run < run) return false
        if (command.operation != DownloadForegroundOperation.STOP &&
            (stamp.run <= retiredRun || terminal != null)) return false
        if (command.operation == DownloadForegroundOperation.UPDATE && !sameRun(active, stamp)) return false
        revision = stamp.revision
        run = stamp.run
        desired = if (command.operation == DownloadForegroundOperation.STOP) null else command
        return true
    }

    fun started() {
        launchRequested = false
        val request = pending
        if (request == null) {
            if (desired == null) remove()
            return
        }
        val command = request.command
        if (desired != command) return
        if (publish(command) && desired == command && pending === request) {
            active = command.stamp
            finish(true)
        } else fail(command)
    }

    private fun publish(command: DownloadForegroundCommand): Boolean = try {
        driver.publish(command.stamp, command.progress!!)
    } catch (error: Exception) {
        report(error)
        false
    }

    private fun fail(command: DownloadForegroundCommand) {
        if (desired != command) return
        retire()
        remove()
    }

    fun timeout(stamp: DownloadForegroundStamp) {
        if (!sameRun(active, stamp)) return
        terminal = DownloadForegroundEvent(stamp, "timeout")
        retire()
        if (remove()) deliverTerminal()
    }

    fun destroyed(stamp: DownloadForegroundStamp?) {
        if (stamp == null) return
        if (sameRun(terminal?.stamp, stamp)) {
            deliverTerminal()
            return
        }
        if (!sameRun(active, stamp)) return
        retire()
        emit(DownloadForegroundEvent(stamp, "stopped"))
    }

    fun close(owner: String?) {
        if (owner == null || owner != session) return
        retire()
        session = null
        terminal = null
        remove()
    }

    private fun retire() {
        retiredRun = maxOf(retiredRun, run)
        desired = null
        active = null
        launchRequested = false
        finish(false)
    }

    private fun finish(accepted: Boolean) {
        val request = pending ?: return
        pending = null
        request.cancel?.invoke()
        try {
            request.reply(accepted)
        } catch (error: Exception) {
            report(error)
        }
    }

    private fun remove(): Boolean = try {
        driver.remove()
    } catch (error: Exception) {
        report(error)
        false
    }

    private fun sameRun(first: DownloadForegroundStamp?, second: DownloadForegroundStamp): Boolean =
        first?.session == second.session && first.run == second.run

    private fun deliverTerminal() {
        val event = terminal ?: return
        terminal = null
        emit(event)
    }

    private fun emit(event: DownloadForegroundEvent) {
        try { onEvent(event) } catch (error: Exception) { report(error) }
    }

    private fun report(error: Exception) {
        try { onError(error) } catch (_: Exception) { }
    }
}
