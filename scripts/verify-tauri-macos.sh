#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

name="${1:-macos-development}"
case "$name" in
    *[!a-zA-Z0-9_-]*) printf 'Invalid screenshot name\n' >&2; exit 1 ;;
esac

mkdir -p build/tauri-screenshots
cargo fmt --manifest-path desktop/Cargo.toml --check
cargo test --locked --manifest-path desktop/Cargo.toml
cargo build --locked --manifest-path desktop/Cargo.toml
swiftc -parse-as-library desktop/tests/workspace-smoke.swift -o build/tauri-workspace-smoke
build/tauri-workspace-smoke "$PWD/desktop/ui" "$PWD/build/tauri-screenshots/$name-fixture.png"
swiftc desktop/tests/capture-window.swift -o build/tauri-capture-window

surface="${2:---workspace-preview}"
case "$surface" in
    --workspace-preview|--editor-preview|--about-preview|--settings-preview|--settings-about-preview|--settings-sync-preview|--settings-sync-rebuild-preview|--settings-quit-sync-preview|--settings-quit-sync-error-preview|--chooser-preview|--startup-preview|--mixed-preview|--mixed-note-preview|--note-import-preview|--note-export-preview|--note-attachment-preview|--mixed-sql-preview|--mixed-auth-preview|--mixed-auth-edit-preview|--ssh-form-preview|--ssh-key-preview|--upload-preview|--upload-conflict-preview|--auth-qr-preview) ;;
    *) printf 'Invalid preview surface\n' >&2; exit 1 ;;
esac
capture_log=$(mktemp)
desktop/target/debug/pocketssh-desktop "$surface" >"$capture_log" 2>&1 &
capture_pid=$!
title="PocketSSH Desktop Development"

case "$surface" in
    --about-preview) title="关于 PocketSSH" ;;
    --settings-preview|--settings-about-preview|--settings-sync-preview|--settings-sync-rebuild-preview|--settings-quit-sync-preview|--settings-quit-sync-error-preview) title="设置" ;;
esac
trap 'kill "$capture_pid" 2>/dev/null || true; wait "$capture_pid" 2>/dev/null || true; rm -f "$capture_log"' EXIT
attempt=0
while :; do
    ready=true
    case "$surface" in
        --workspace-preview|--editor-preview|--chooser-preview|--startup-preview|--mixed-preview|--mixed-note-preview|--note-import-preview|--note-export-preview|--note-attachment-preview|--mixed-sql-preview|--mixed-auth-preview|--mixed-auth-edit-preview|--ssh-form-preview|--ssh-key-preview|--upload-preview|--upload-conflict-preview|--auth-qr-preview)
            scenario="${surface#--}"
            scenario="${scenario%-preview}"
            grep -q "^Interface preview ready: $scenario$" "$capture_log" || ready=false ;;
    esac
    if "$ready" &&
        window_id=$(build/tauri-capture-window "$capture_pid" "$title") &&
        screencapture -x -o -l "$window_id" "build/tauri-screenshots/$name.png" 2>/dev/null &&
        test -s "build/tauri-screenshots/$name.png"; then
        break
    fi
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 40 ]; then
        cat "$capture_log" >&2
        printf 'Unable to capture the Tauri development window\n' >&2
        exit 1
    fi
    sleep 0.25
done
printf 'Screenshot: %s/build/tauri-screenshots/%s.png\n' "$PWD" "$name"
