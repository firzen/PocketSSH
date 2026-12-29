#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --release --locked
scratch_dir=$(mktemp -d)
trap 'rm -rf "$scratch_dir"' EXIT HUP INT TERM
swiftc -parse-as-library macos/Sources/PocketSSH/Localization.swift macos/Sources/PocketSSH/LocalizationCatalog.swift macos/Sources/PocketSSH/Core.swift macos/Sources/PocketSSH/Vault.swift macos/Sources/PocketSSH/PostgresProfile.swift macos/Sources/PocketSSH/AuthenticatorProfile.swift \
    macos/Sources/PocketSSH/Attachments.swift macos/Sources/PocketSSH/Notes.swift macos/Sources/PocketSSH/AutoSync.swift macos/Sources/PocketSSH/SyncSuccessNotice.swift scripts/tests/auto-sync.swift target/release/libpocketssh_core.a \
    -framework Security -framework SystemConfiguration -lresolv -o "$scratch_dir/auto-sync-tests"
"$scratch_dir/auto-sync-tests"
