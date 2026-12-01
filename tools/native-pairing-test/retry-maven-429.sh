#!/usr/bin/env bash
# Retry only builds rejected by Maven rate limiting; all other errors fail immediately.
set -uo pipefail
if [ "$#" -eq 0 ]; then
  echo 'A build command is required' >&2
  exit 2
fi
log_file=$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/maven-build-429.XXXXXX") || exit 1
trap 'rm -f "$log_file"' EXIT
for attempt in 1 2 3; do
  "$@" 2>&1 | tee "$log_file"
  results=("${PIPESTATUS[@]}")
  result=${results[0]}
  if [ "${results[1]}" -ne 0 ]; then exit "${results[1]}"; fi
  if [ "$result" -eq 0 ]; then exit 0; fi
  if [ "$attempt" -eq 3 ] || ! grep -q 'Received status code 429' "$log_file"; then
    exit "$result"
  fi
  echo "Maven returned HTTP 429; retrying build after backoff (attempt $attempt of 3)." >&2
  sleep $((attempt * 20))
done
