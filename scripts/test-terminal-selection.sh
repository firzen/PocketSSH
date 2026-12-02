#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
scratch_dir=$(mktemp -d)
trap 'rm -rf "$scratch_dir"' EXIT HUP INT TERM
swiftc -parse-as-library macos/Sources/PocketSSH/Localization.swift macos/Sources/PocketSSH/LocalizationCatalog.swift macos/Sources/PocketSSH/TerminalView.swift macos/Sources/PocketSSH/AppPreferences.swift scripts/tests/terminal-selection.swift -o "$scratch_dir/terminal-selection-tests"
"$scratch_dir/terminal-selection-tests"
