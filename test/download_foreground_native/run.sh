#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
: "${JSON_JAR:?Set JSON_JAR to a test-only host org.json implementation}"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT HUP INT TERM
compile() {
    if [ -n "${KOTLIN_COMPILER_CLASSPATH:-}" ]; then
        "${JAVA_HOME:+$JAVA_HOME/bin/}java" -cp "$KOTLIN_COMPILER_CLASSPATH" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler "$@"
    else
        "${KOTLINC:-kotlinc}" "$@"
    fi
}
cd "$root"
"${DART:-dart}" run test/download_foreground_native/prepare_fixture.dart prepare "$build/command.json"
if [ -n "${KOTLIN_STDLIB:-}" ]; then
    compile -no-stdlib -no-reflect -Werror -classpath "$JSON_JAR:$KOTLIN_STDLIB" -jvm-target 17 -d "$build/classes" \
        android/app/src/main/kotlin/com/github/pacalini/pica_comic/DownloadForegroundProtocol.kt \
        test/download_foreground_native/DownloadForegroundTest.kt
    runtime="$build/classes:$JSON_JAR:$KOTLIN_STDLIB"
else
    compile -Werror -classpath "$JSON_JAR" -include-runtime -jvm-target 17 -d "$build/tests.jar" \
        android/app/src/main/kotlin/com/github/pacalini/pica_comic/DownloadForegroundProtocol.kt \
        test/download_foreground_native/DownloadForegroundTest.kt
    runtime="$build/tests.jar:$JSON_JAR"
fi
"${JAVA_HOME:+$JAVA_HOME/bin/}java" -cp "$runtime" com.github.pacalini.pica_comic.DownloadForegroundTestKt "$build/command.json" "$build/event.json"
"${DART:-dart}" run test/download_foreground_native/prepare_fixture.dart check "$build/event.json"
