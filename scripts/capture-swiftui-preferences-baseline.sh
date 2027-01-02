#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
case "${1:-preferences}" in
    preferences) modes="settings about" ;;
    sync) modes="sync sync-rebuild quit-sync-error quit-sync-progress" ;;
    *) printf 'Usage: %s [preferences|sync]\n' "$0" >&2; exit 2 ;;
esac
app="$(scripts/capture-swiftui-workspace-baseline.sh empty --build-only)"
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

plist="$app/Contents/Info.plist"
cp macos/Assets/AppIcon.icns "$app/Contents/Resources/"
/usr/libexec/PlistBuddy -c 'Add CFBundleIconFile string AppIcon.icns' "$plist"
for key in CFBundleShortVersionString CFBundleVersion; do
    value="$(sed -n "s|.*<key>$key</key><string>\(.*\)</string>.*|\1|p" scripts/build-macos.sh)"
    [ -n "$value" ]
    /usr/libexec/PlistBuddy -c "Add $key string $value" "$plist"
done
codesign --force --sign - "$app"
swiftc desktop/tests/capture-window.swift -o "$work/window-id"

mkdir -p build/tauri-screenshots
cat >"$work/modal-id.swift" <<'SWIFT'
import CoreGraphics
import Foundation

let pid = Int(CommandLine.arguments[1])
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
for window in windows where window[kCGWindowOwnerPID as String] as? Int == pid {
    guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
          let width = bounds["Width"], width >= 240, width < 700,
          let height = bounds["Height"], height >= 120,
          let number = window[kCGWindowNumber as String] as? Int else { continue }
    print(number)
    exit(0)
}
exit(1)
SWIFT
swiftc "$work/modal-id.swift" -o "$work/modal-id"

find_window() {
    case "$mode" in
        sync-rebuild|quit-sync-error) "$work/modal-id" "$pid" ;;
        quit-sync-progress) "$work/window-id" "$pid" "正在退出 PocketSSH" ;;
        *) "$work/window-id" "$pid" 设置 ;;
    esac
}

for mode in $modes; do
    "$app/Contents/MacOS/PocketSSH" "--baseline-$mode" >"$work/$mode.log" 2>&1 &
    pid=$!
    attempt=0
    while ! window_id="$(find_window)"; do
        attempt=$((attempt + 1))
        if [ "$attempt" -ge 40 ] || ! kill -0 "$pid" 2>/dev/null; then
            cat "$work/$mode.log" >&2
            printf 'Could not find the baseline %s window.\n' "$mode" >&2
            exit 1
        fi
        sleep 0.25
    done
    sleep 0.5
    screencapture -x -o -l "$window_id" "$work/$mode.png"
    test -s "$work/$mode.png"
    case "$mode" in
        settings|about) output="build/tauri-screenshots/swiftui-preferences-$mode.png" ;;
        *) output="build/tauri-screenshots/swiftui-$mode.png" ;;
    esac
    mv "$work/$mode.png" "$output"
    printf '%s/%s\n' "$PWD" "$output"
    kill "$pid"
    wait "$pid" 2>/dev/null || true
    pid=
done
