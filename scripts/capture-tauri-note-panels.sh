#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

cargo build --locked --manifest-path desktop/Cargo.toml
work=$(mktemp -d)
pid=
cleanup() {
    if [ -n "$pid" ]; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
swiftc desktop/tests/capture-window.swift -o "$work/capture-window"
mkdir -p "$work/home" "$work/示例文件" build/tauri-screenshots
export POCKETSSH_NOTE_FIXTURES="$work/示例文件"
printf '# 示例便签\n' > "$POCKETSSH_NOTE_FIXTURES/示例便签.md"
printf %s 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jXioAAAAASUVORK5CYII=' |
    /usr/bin/base64 -D > "$POCKETSSH_NOTE_FIXTURES/示例图片.png"

for mode in export attachment; do
    HOME="$work/home" CFFIXED_USER_HOME="$work/home" desktop/target/debug/pocketssh-desktop \
        "--note-$mode-preview" >"$work/$mode.log" 2>&1 &
    pid=$!
    attempt=0
    until panel_bounds=$("$work/capture-window" "$pid" --note-panel); do
        attempt=$((attempt + 1))
        if [ "$attempt" -ge 80 ] || ! kill -0 "$pid" 2>/dev/null; then
            cat "$work/$mode.log" >&2
            printf 'Could not find the native note %s panel.\n' "$mode" >&2
            exit 1
        fi
        sleep 0.25
    done
    sleep 0.5
    panel_bounds=$("$work/capture-window" "$pid" --note-panel)
    screencapture -x -o -R "$panel_bounds" "$work/$mode.png"
    test -s "$work/$mode.png"
    output="build/tauri-screenshots/macos-native-note-$mode.png"
    mv "$work/$mode.png" "$output"
    printf '%s/%s\n' "$PWD" "$output"
    kill "$pid"
    wait "$pid" 2>/dev/null || true
    pid=
done
