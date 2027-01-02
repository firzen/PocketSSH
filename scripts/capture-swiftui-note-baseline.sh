#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
app="$(scripts/capture-swiftui-workspace-baseline.sh note --build-only)"
work="$(dirname "$app")"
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

mkdir -p "$work/示例文件" build/tauri-screenshots
export POCKETSSH_NOTE_FIXTURES="$work/示例文件"
printf '# 示例便签\n' > "$POCKETSSH_NOTE_FIXTURES/示例便签.md"
printf %s 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jXioAAAAASUVORK5CYII=' |
    /usr/bin/base64 -D > "$POCKETSSH_NOTE_FIXTURES/示例图片.png"

for mode in export attachment; do
    rm -f "$work/panel-id"
    /usr/bin/sandbox-exec -D "BASELINE_HOME=$HOME" -p '
        (version 1)
        (allow default)
        (deny network*)
        (deny file-read-data file-write* (subpath (param "BASELINE_HOME")))
    ' "$app/Contents/MacOS/PocketSSH" "--baseline-note-$mode" >"$work/$mode.log" 2>&1 &
    pid=$!
    attempt=0
    while [ ! -s "$work/panel-id" ]; do
        attempt=$((attempt + 1))
        if [ "$attempt" -ge 80 ] || ! kill -0 "$pid" 2>/dev/null; then
            cat "$work/$mode.log" >&2
            printf 'Could not find the baseline note %s panel.\n' "$mode" >&2
            exit 1
        fi
        sleep 0.25
    done
    window_id="$(cat "$work/panel-id")"
    screencapture -x -o -l "$window_id" "$work/$mode.png"
    test -s "$work/$mode.png"
    output="build/tauri-screenshots/swiftui-note-$mode.png"
    mv "$work/$mode.png" "$output"
    printf '%s/%s\n' "$PWD" "$output"
    kill "$pid"
    wait "$pid" 2>/dev/null || true
    pid=
done
