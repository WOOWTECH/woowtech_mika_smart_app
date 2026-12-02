#!/bin/bash
set -euo pipefail
scope="${1:?Expected wk or ui}"
case "$scope" in wk|ui) ;; *) exit 2 ;; esac
# The delayed setup UI methods already declare a 300s allowance in the
# startup shard. Preserve it here; the WK cases retain their existing cap.
maximum_case_seconds=240
if [ "$scope" = ui ]; then maximum_case_seconds=300; fi
evidence=build/ipad-candidate
device_id="$(cat "$evidence/simulator-id.txt")"
python3 scripts/ci_ipad_candidate.py filters --scope "$scope" > "$evidence/$scope-filters.txt"
test_filters=()
while IFS= read -r selector; do test_filters+=("$selector"); done < "$evidence/$scope-filters.txt"
test "${#test_filters[@]}" -gt 0
set +e
# Keep XCTest logs, attachments and xcresult; avoid the optional OS diagnostic
# collector that stalled for ten minutes after the local positive control passed.
xcodebuild -project WoowAssistant.xcodeproj -scheme WoowAssistant \
  -destination "platform=iOS Simulator,id=$device_id" -derivedDataPath build/DerivedData \
  -resultBundlePath "$evidence/$scope.xcresult" -parallel-testing-enabled NO \
  -collect-test-diagnostics never \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 180 \
  -maximum-test-execution-time-allowance "$maximum_case_seconds" "${test_filters[@]}" test-without-building \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES 2>&1 | tee "$evidence/$scope.log"
result=${PIPESTATUS[0]}
set -e
printf '%s\n' "$result" > "$evidence/$scope-exit.txt"
if [ -d "$evidence/$scope.xcresult" ]; then
  xcrun xcresulttool get test-results summary --path "$evidence/$scope.xcresult" > "$evidence/$scope-summary.json"
  xcrun xcresulttool get test-results tests --path "$evidence/$scope.xcresult" > "$evidence/$scope-tests.json"
fi
exit "$result"
