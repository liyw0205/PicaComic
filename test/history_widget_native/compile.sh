#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
: "${ANDROID_JAR:?Set ANDROID_JAR to the compile SDK android.jar}"
: "${FLUTTER_JAR:?Set FLUTTER_JAR to the Flutter engine flutter.jar}"
resource_jar=${ANDROID_RESOURCE_JAR:-$ANDROID_JAR}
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

cd "$root"
"${DART:-dart}" run test/history_widget_native/prepare_manifest.dart \
    android/app/src/main/AndroidManifest.xml com.github.pacalini.pica_comic "$build/AndroidManifest.xml"
"${AAPT2:-aapt2}" compile --dir android/app/src/main/res -o "$build/resources.zip"
"${AAPT2:-aapt2}" link -I "$resource_jar" --manifest "$build/AndroidManifest.xml" \
    --java "$build/generated" -o "$build/resources.apk" "$build/resources.zip"
"${JAVA_HOME:+$JAVA_HOME/bin/}javac" --release 17 -d "$build/classes" \
    "$build/generated/com/github/pacalini/pica_comic/R.java"

classpath="$ANDROID_JAR:$FLUTTER_JAR:$build/classes"
if [ -n "${KOTLIN_STDLIB:-}" ]; then
    set -- -no-stdlib -no-reflect
    classpath="$classpath:$KOTLIN_STDLIB"
else
    set --
fi
compile "$@" -Werror -classpath "$classpath" -jvm-target 17 -d "$build/classes" \
    android/app/src/main/kotlin/com/github/pacalini/pica_comic/HistoryWidgetSnapshot.kt \
    android/app/src/main/kotlin/com/github/pacalini/pica_comic/HistoryWidgetLaunch.kt \
    android/app/src/main/kotlin/com/github/pacalini/pica_comic/HistoryWidget.kt \
    android/app/src/main/kotlin/com/github/pacalini/pica_comic/HistoryWidgetBridge.kt \
    android/app/src/main/kotlin/com/github/pacalini/pica_comic/DownloadForegroundProtocol.kt \
    android/app/src/main/kotlin/com/github/pacalini/pica_comic/DownloadForegroundService.kt \
    android/app/src/main/kotlin/com/github/pacalini/pica_comic/DownloadForegroundBridge.kt
printf 'History widget and download foreground Kotlin modules compiled: %s\nResources linked: %s\n' "$ANDROID_JAR" "$resource_jar"

if [ -n "${ANDROID_APP_CLASSPATH:-}" ]; then
    compile "$@" -classpath "$classpath:$ANDROID_APP_CLASSPATH" -jvm-target 17 -d "$build/activity" \
        android/app/src/main/kotlin/com/github/pacalini/pica_comic/*.kt \
        android/app/src/main/kotlin/com/github/pacalini/pica_comic/*.java \
        android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java
    test -f "$build/activity/com/github/pacalini/pica_comic/MainActivity.class"
    printf 'MainActivity and application Kotlin sources compiled against real Android dependencies.\n'
fi
