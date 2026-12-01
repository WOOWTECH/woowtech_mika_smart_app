#!/bin/sh
set -eu
# KOTLIN_LIB points to an already installed Kotlin compiler distribution's lib directory.
# No Gradle execution, network access, or devices. Use an already obtained pinned jar.
: "${JAVA_BIN:?set JAVA_BIN to a JDK 17+ java executable}"
: "${KOTLIN_LIB:?set KOTLIN_LIB to the existing compiler lib directory}"
: "${TINK_JAR:?set TINK_JAR to the reviewed candidate Tink Android 1.24.0 jar}"
actual_hash=$(python3 - "$TINK_JAR" <<'PY'
import hashlib, pathlib, sys
print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())
PY
)
test "$actual_hash" = 86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e || { echo 'Tink jar digest mismatch' >&2; exit 1; }
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
out=$(mktemp -d "${TMPDIR:-/tmp}/profile-v3.XXXXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM
stdlib="$KOTLIN_LIB/kotlin-stdlib-2.0.20.jar"
annotations="$KOTLIN_LIB/annotations-24.0.1.jar"
source="$root/app/src/main/java/com/wangzan101/mika/woowbot"
candidate="$root/app/src/profileWireTest/java/com/wangzan101/mika/woowbot"
"$JAVA_BIN" -cp "$KOTLIN_LIB/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -jvm-target 17 \
  -classpath "$stdlib:$annotations:$TINK_JAR" -d "$out" \
  "$source/BotOrigin.kt" "$candidate/BotProfileJson.kt" "$candidate/BotSignedProfileVerifier.kt" "$candidate/BotProfileCommit.kt" \
  "$root/tools/signed-profile-wire-v3/VectorRunner.kt" "$root/tools/signed-profile-wire-v3/KnownAnswerRunner.kt" "$root/tools/signed-profile-wire-v3/BoundaryRunner.kt" "$root/tools/signed-profile-wire-v3/OversizeRunner.kt"
"$JAVA_BIN" -cp "$out:$stdlib:$TINK_JAR" com.wangzan101.mika.woowbot.VectorRunnerKt \
  "$root/app/src/test/resources/woowbot/signed-profile-v3/profile-wire-v3-vectors.json"

"$JAVA_BIN" -cp "$out:$stdlib:$TINK_JAR" com.wangzan101.mika.woowbot.KnownAnswerRunnerKt \
  "$root/app/src/test/resources/woowbot/signed-profile-v3/profile-wire-v3-vectors.json"

"$JAVA_BIN" -cp "$out:$stdlib:$TINK_JAR" com.wangzan101.mika.woowbot.BoundaryRunnerKt \
  "$root/app/src/test/resources/woowbot/signed-profile-v3/profile-wire-v3-vectors.json"

"$JAVA_BIN" -Xmx96m -XX:+ExitOnOutOfMemoryError -cp "$out:$stdlib:$TINK_JAR" com.wangzan101.mika.woowbot.OversizeRunnerKt \
  "$root/app/src/test/resources/woowbot/signed-profile-v3/profile-wire-v3-vectors.json"
