#!/bin/bash
# CI simulator projects only. Release and device builds use their own entry points.
set -euo pipefail

lock=Configuration/Xcode16Firebase-Package.resolved
generated=WoowAssistant.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved

case "${1:-}" in
  prepare)
    case "${WOOW_XCODE_VERSION:-}" in
      16.4)
        python3 scripts/firebase_xcode16_candidate.py --sdk iphonesimulator
        xcodegen generate --spec project-xcode16-validation.yml
        if [ -e "$generated" ]; then
          echo 'Generated project already contains a package lock' >&2
          exit 1
        fi
        mkdir -p "$(dirname "$generated")"
        cp "$lock" "$generated"
        cmp "$lock" "$generated"
        ;;
      26.2) xcodegen generate ;;
      *) echo 'Unexpected CI Xcode version' >&2; exit 1 ;;
    esac
    ;;
  verify)
    case "${WOOW_XCODE_VERSION:-}" in
      16.4) cmp "$lock" "$generated" ;;
      26.2) : ;;
      *) echo 'Unexpected CI Xcode version' >&2; exit 1 ;;
    esac
    ;;
  *) echo 'Usage: ci_simulator_project.sh prepare|verify' >&2; exit 2 ;;
esac
