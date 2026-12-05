#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
: "${JSON_JAR:?Set JSON_JAR to a host org.json implementation (test-only)}"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT HUP INT TERM

compile() {
    if [ -n "${KOTLIN_COMPILER_CLASSPATH:-}" ]; then
        "${JAVA_HOME:+$JAVA_HOME/bin/}java" -cp "$KOTLIN_COMPILER_CLASSPATH" \
            org.jetbrains.kotlin.cli.jvm.K2JVMCompiler "$@"
    else
        "${KOTLINC:-kotlinc}" "$@"
    fi
}

if [ -n "${KOTLIN_STDLIB:-}" ]; then
    compile -no-stdlib -no-reflect -classpath "$JSON_JAR:$KOTLIN_STDLIB" \
        -jvm-target 17 -d "$build/classes" \
        "$root/android/app/src/main/kotlin/com/github/pacalini/pica_comic/HistoryWidgetSnapshot.kt" \
        "$root/android/app/src/main/kotlin/com/github/pacalini/pica_comic/HistoryWidgetLaunch.kt" \
        "$root/test/history_widget_native/HistoryWidgetSnapshotTest.kt" \
        "$root/test/history_widget_native/HistoryWidgetLaunchTest.kt"
    runtime="$build/classes:$JSON_JAR:$KOTLIN_STDLIB"
else
    compile -classpath "$JSON_JAR" -include-runtime -jvm-target 17 -d "$build/tests.jar" \
        "$root/android/app/src/main/kotlin/com/github/pacalini/pica_comic/HistoryWidgetSnapshot.kt" \
        "$root/android/app/src/main/kotlin/com/github/pacalini/pica_comic/HistoryWidgetLaunch.kt" \
        "$root/test/history_widget_native/HistoryWidgetSnapshotTest.kt" \
        "$root/test/history_widget_native/HistoryWidgetLaunchTest.kt"
    runtime="$build/tests.jar:$JSON_JAR"
fi
"${JAVA_HOME:+$JAVA_HOME/bin/}java" -cp "$runtime" \
    com.github.pacalini.pica_comic.HistoryWidgetSnapshotTestKt \
    "$root/test/history_widget_native/snapshot.json"
"${JAVA_HOME:+$JAVA_HOME/bin/}java" -cp "$runtime" \
    com.github.pacalini.pica_comic.HistoryWidgetLaunchTestKt
