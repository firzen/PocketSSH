#!/bin/sh
set -eu

usage() {
    printf 'Usage: %s [empty|chooser|mixed|note|sql|auth|auth-edit|ssh-form|upload] [--build-only]\n' "$0"
}
mode=${1:-empty}
case "$mode" in
    empty|chooser|mixed|note|sql|auth|auth-edit|ssh-form|upload) ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
case "${2:-}" in
    ''|--build-only) ;;
    *) usage >&2; exit 2 ;;
esac
[ "$#" -le 2 ] || { usage >&2; exit 2; }
[ "$(uname -s)" = Darwin ] || { printf 'macOS is required.\n' >&2; exit 1; }

cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/pocketssh-baseline.XXXXXXXX")"
work="$(cd "$work" && pwd -P)"
identifier="com.example.pocketssh.baseline.$(/usr/bin/uuidgen | tr '[:upper:]' '[:lower:]')"
# SwiftPM requires an archive path. Baseline Swift code never invokes Rust.
export POCKETSSH_CORE_ARCHIVE="$work/libbaseline.a"
printf 'void pocketssh_baseline_archive(void) {}\n' | xcrun clang -x c -c -o "$work/baseline.o" -
xcrun ar rcs "$POCKETSSH_CORE_ARCHIVE" "$work/baseline.o"

swift build --package-path macos --scratch-path "$work/swift" -Xswiftc -DWORKSPACE_BASELINE >&2
bin="$(swift build --package-path macos --scratch-path "$work/swift" -Xswiftc -DWORKSPACE_BASELINE --show-bin-path)"
app="$work/PocketSSH SwiftUI Baseline.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/PocketSSH" "$app/Contents/MacOS/PocketSSH"
cp -R "$bin/PocketSSH_PocketSSH.bundle" "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PocketSSH</string>
<key>CFBundleIdentifier</key><string>$identifier</string>
<key>CFBundleName</key><string>PocketSSH SwiftUI Baseline</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
printf '%s\n' "$app"
if [ "${2:-}" != --build-only ]; then
    # The separate instance can be captured with the macOS window screenshot shortcut.
    open -n "$app" --args "--baseline-$mode"
fi
