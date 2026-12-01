#!/bin/sh
set -eu
# KOTLIN_LIB points to an already installed Kotlin compiler distribution's lib directory.
# No Gradle execution, network access, devices, or downloaded dependencies.
: "${JAVA_BIN:?set JAVA_BIN to a JDK 17+ java executable}"
: "${KOTLIN_LIB:?set KOTLIN_LIB to the existing compiler lib directory}"
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d "${TMPDIR:-/tmp}/profile-v3.XXXXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM
stdlib="$KOTLIN_LIB/kotlin-stdlib-2.0.20.jar"
annotations="$KOTLIN_LIB/annotations-24.0.1.jar"
source="$root/app/src/main/java/com/wangzan101/mika/woowbot"
"$JAVA_BIN" -cp "$KOTLIN_LIB/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -jvm-target 17 \
  -classpath "$stdlib:$annotations" -d "$out" \
  "$source/BotOrigin.kt" "$source/BotProfileJson.kt" "$source/BotSignedProfileVerifier.kt" "$source/BotProfileCommit.kt" \
  "$root/tools/signed-profile-wire-v3/VectorRunner.kt" "$root/tools/signed-profile-wire-v3/BoundaryRunner.kt" "$root/tools/signed-profile-wire-v3/OversizeRunner.kt"
"$JAVA_BIN" -cp "$out:$stdlib" com.wangzan101.mika.woowbot.VectorRunnerKt \
  "$root/app/src/test/resources/woowbot/signed-profile-v3/profile-wire-v3-vectors.json"

"$JAVA_BIN" -cp "$out:$stdlib" com.wangzan101.mika.woowbot.BoundaryRunnerKt \
  "$root/app/src/test/resources/woowbot/signed-profile-v3/profile-wire-v3-vectors.json"

"$JAVA_BIN" -Xmx96m -XX:+ExitOnOutOfMemoryError -cp "$out:$stdlib" com.wangzan101.mika.woowbot.OversizeRunnerKt \
  "$root/app/src/test/resources/woowbot/signed-profile-v3/profile-wire-v3-vectors.json"
