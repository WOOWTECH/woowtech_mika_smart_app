#!/bin/bash
# B1: checks the settings sheet's size (Sources/App/SettingsSheetLayout.swift) against Play 0.1.37-play.10.
# Needs swiftc: run it on a GitHub macOS runner or a Mac that is allowed to build.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
build="$(mktemp -d -t woow-settings-sheet)"
trap 'rm -rf "$build"' EXIT
swiftc -swift-version 5 -warnings-as-errors -parse-as-library \
  "$root/Sources/App/SettingsSheetLayout.swift" \
  "$root/Tests/SettingsSheetLayoutStandalone/SettingsSheetLayoutChecks.swift" -o "$build/checks"
"$build/checks"
