#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s)" != Darwin ]]; then
    printf 'The macOS Tauri bundle must be built on macOS.\n' >&2
    exit 1
fi

export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_INCREMENTAL=0
export CARGO_PROFILE_RELEASE_DEBUG=0
temporary_target=
staging=
cleanup() {
    if [[ -n "$temporary_target" ]]; then rm -rf -- "$temporary_target"; fi
    if [[ -n "$staging" ]]; then rm -rf -- "$staging"; fi
}
trap cleanup EXIT

if [[ -z "${CARGO_TARGET_DIR:-}" ]]; then
    temporary_target=$(mktemp -d "${TMPDIR:-/tmp}/pocketssh-tauri-package.XXXXXX")
    export CARGO_TARGET_DIR="$temporary_target"
fi
mkdir -p "$CARGO_TARGET_DIR"
export CARGO_TARGET_DIR="$(cd "$CARGO_TARGET_DIR" && pwd -P)"
version=$(sed -nE 's/^version = "([0-9]+\.[0-9]+\.[0-9]+)"$/\1/p' desktop/Cargo.toml)
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf 'Unable to determine the bundle version from desktop/Cargo.toml.\n' >&2
    exit 1
fi
build_number="${POCKETSSH_TAURI_BUILD_NUMBER:-$version}"
if [[ ! "$build_number" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
    printf 'Invalid macOS bundle build number.\n' >&2
    exit 1
fi
cargo build --locked --release --manifest-path desktop/Cargo.toml

destination="$PWD/build/tauri-macos"
mkdir -p "$destination"
staging=$(mktemp -d "$destination/.staging.XXXXXX")
app="$staging/PocketSSH.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$CARGO_TARGET_DIR/release/pocketssh-desktop" "$app/Contents/MacOS/PocketSSH"
install -m 644 macos/Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PocketSSH</string>
<key>CFBundleIdentifier</key><string>com.pocketssh.desktop.development</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundleName</key><string>PocketSSH</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$build_number</string>
<key>LSMinimumSystemVersion</key><string>$MACOSX_DEPLOYMENT_TARGET</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
output=$(mktemp -d "$destination/$version-$(uname -m).XXXXXX")
mv "$app" "$output/"
printf '%s/PocketSSH.app\n' "$output"
