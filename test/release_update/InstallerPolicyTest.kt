package com.github.pacalini.pica_comic

fun main() {
    val target = setOf("AA")
    check(updateSignerStatus(target, "aa", target, emptySet()) == null)
    check(updateSignerStatus(target, "AA", setOf("BB"), setOf("AA", "BB")) == null)
    check(updateSignerStatus(target, "AA", setOf("BB"), setOf("AA")) == "signature")
    check(updateSignerStatus(target, "BB", target, target) == "invalid")
    check(updateSignerStatus(emptySet(), "AA", target, target) == "invalid")
    check(updateSignerStatus(target, "AA", emptySet(), target) == "signature")
    check(updateSignerStatus(target, "AA", setOf("AA", "BB"), target) == "signature")
}
