#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
binary="$(mktemp -t bot-web-media)"
trap 'rm -f "$binary"' EXIT
swiftc -parse-as-library -strict-concurrency=complete -warnings-as-errors \
    "$root/Sources/App/BotWebMediaGate.swift" \
    "$root/Tests/BotWebMediaStandalone/BotWebMediaChecks.swift" -o "$binary"
"$binary"
