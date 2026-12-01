#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/woow-audio-handoff.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
sources=("$root/Sources/AssistantDocuments/AudioMixAuthorization.swift"
         "$root/Sources/AssistantDocuments/AudioSpeechMixer.swift"
         "$root/Sources/AssistantDocuments/AudioMixSelectedSource.swift"
         "$root/Sources/AssistantDocuments/AudioMixRenderSession.swift"
         "$root/Sources/AssistantDocuments/AudioSpeechTemporaryFiles.swift")

swiftc -swift-version 5 -parse-as-library "${sources[0]}" \
    "$root/Tests/AudioMixAuthorizationStandalone/AudioMixCommitChecks.swift" -o "$scratch/commit"
"$scratch/commit"
swiftc -swift-version 5 -parse-as-library "${sources[@]}" \
    "$root/Tests/AudioMixAuthorizationStandalone/AudioMixSourceChecks.swift" -o "$scratch/source"
"$scratch/source"
swiftc -swift-version 5 -parse-as-library "${sources[@]}" \
    "$root/Tests/AudioMixAuthorizationStandalone/AudioMixRenderChecks.swift" -o "$scratch/render"
"$scratch/render"
swiftc -swift-version 5 -parse-as-library -emit-module -emit-library -module-name AssistantDocuments \
    "${sources[@]}" -emit-module-path "$scratch/AssistantDocuments.swiftmodule" -o "$scratch/libAssistantDocuments.dylib"
swiftc -swift-version 5 -parse-as-library -I "$scratch" -L "$scratch" -lAssistantDocuments \
    "$root/Sources/App/ChatAudioSourceApproval.swift" \
    "$root/Tests/ChatAudioApprovalStandalone/ChatAudioApprovalChecks.swift" -o "$scratch/approval"
DYLD_LIBRARY_PATH="$scratch" "$scratch/approval"
swiftc -swift-version 5 -parse-as-library -I "$scratch" -L "$scratch" -lAssistantDocuments \
    "$root/Sources/App/AppText.swift" "$root/Sources/App/ChatAudioSourceApproval.swift" \
    "$root/Sources/App/ChatAudioMix.swift" \
    "$root/Tests/ChatAudioApprovalStandalone/ChatAudioMixFlowChecks.swift" -o "$scratch/flow"
DYLD_LIBRARY_PATH="$scratch" "$scratch/flow"

# Check the actual SwiftUI view and host against the iOS 17 simulator target.
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
mkdir "$scratch/ios"
swiftc -swift-version 5 -target arm64-apple-ios17.0-simulator -sdk "$sdk" \
    -parse-as-library -emit-module -module-name AssistantDocuments "${sources[@]}" \
    -emit-module-path "$scratch/ios/AssistantDocuments.swiftmodule"
swiftc -swift-version 5 -target arm64-apple-ios17.0-simulator -sdk "$sdk" \
    -parse-as-library -typecheck -I "$scratch/ios" \
    "$root/Sources/App/AppText.swift" "$root/Sources/App/AppLanguage.swift" \
    "$root/Sources/App/AppLanguagePreferences.swift" "$root/Sources/App/AppLanguageStore.swift" \
    "$root/Sources/App/AppLocalizer.swift" "$root/Sources/App/AppLanguageEnvironment.swift" \
    "$root/Sources/App/ChatAudioMix.swift" "$root/Sources/App/ChatAudioSourceApproval.swift" \
    "$root/Sources/App/ChatAudioSourceApprovalView.swift"
printf '%s\n' 'iOS 17 simulator audio approval sources typechecked'
printf '%s\n' 'PASS audio mix handoff full standalone checks'
