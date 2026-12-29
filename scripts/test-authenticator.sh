#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
scratch_dir=$(mktemp -d)
trap 'rm -rf "$scratch_dir"' EXIT HUP INT TERM
cargo build --release --locked
src=macos/Sources/PocketSSH
swiftc -O -whole-module-optimization -parse-as-library "$src/Localization.swift" "$src/LocalizationCatalog.swift" \
    "$src/Core.swift" "$src/Vault.swift" "$src/PostgresProfile.swift" "$src/AuthenticatorProfile.swift" "$src/AuthenticatorQR.swift" \
    "$src/Attachments.swift" "$src/Notes.swift" "$src/WorkspaceTree.swift" scripts/tests/authenticator.swift \
    target/release/libpocketssh_core.a -framework Security -framework SystemConfiguration -lresolv -o "$scratch_dir/authenticator-tests"
"$scratch_dir/authenticator-tests"
