#!/bin/bash
set -euo pipefail

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/lc-shortcut-tests.XXXXXX")"
trap 'rm -rf -- "$test_dir"' EXIT
cd "$project_root"

target="$(uname -m)-apple-macos14.2"
xcrun swiftc -parse-as-library -swift-version 5 -target "$target" \
    LaunchAppExtension/GuestShortcutCatalog.swift \
    LaunchAppExtension/GuestShortcutArguments.swift \
    LaunchAppExtension/MergeGuestArgumentsIntent.swift \
    TweakLoader/ShortcutBridgeLogger.swift \
    Tests/GuestShortcutTests.swift \
    -o "$test_dir/guest-tests"
"$test_dir/guest-tests"

xcrun swiftc -parse-as-library -swift-version 5 -target "$target" \
    TweakLoader/ShortcutBridgeLogger.swift \
    TweakLoader/ShortcutBridgeRunner.swift \
    Tests/ShortcutBridgeRuntimeTests.swift \
    -o "$test_dir/runtime-tests"
"$test_dir/runtime-tests"

xcrun swiftc -parse-as-library -swift-version 5 -target "$target" \
    LaunchAppExtension/GuestShortcutRequestFiles.swift \
    Tests/GuestShortcutRequestFilesTests.swift \
    -o "$test_dir/request-files-tests"
"$test_dir/request-files-tests"

xcrun clang -fobjc-arc -fblocks -framework Foundation \
    Tests/ShortcutBridgeTransportTests.m \
    -o "$test_dir/transport-tests"
"$test_dir/transport-tests"
