#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch_dir=$(mktemp -d)
trap 'rm -rf "$scratch_dir"' EXIT HUP INT TERM
swiftc -parse-as-library macos/Sources/PocketSSH/Localization.swift macos/Sources/PocketSSH/LocalizationCatalog.swift scripts/tests/language-behavior.swift -o "$scratch_dir/localization-tests"
"$scratch_dir/localization-tests" -AppleLanguages '(en-US)' --expect-english
"$scratch_dir/localization-tests" -AppleLanguages '(zh-Hans-CN)' --expect-chinese
