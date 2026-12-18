#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
build_arch="${POCKETSSH_MACOS_ARCH:-$(uname -m)}"
case "$build_arch" in
    arm64) rust_target=aarch64-apple-darwin; swift_target=arm64-apple-macosx14.0 ;;
    x86_64) rust_target=x86_64-apple-darwin; swift_target=x86_64-apple-macosx14.0 ;;
    *) printf 'Unsupported macOS architecture: %s\n' "$build_arch" >&2; exit 1 ;;
esac
rustup target add "$rust_target"
cargo build --locked --release --features database --target "$rust_target"
export POCKETSSH_CORE_ARCHIVE="$PWD/target/$rust_target/release/libpocketssh_core.a"
binary_dir="$(swift build --package-path macos -c release --triple "$swift_target" --show-bin-path)"
# SwiftPM does not track the Rust archive passed through unsafe linker flags.
if [ "$POCKETSSH_CORE_ARCHIVE" -nt "$binary_dir/PocketSSH" ]; then
    rm -f "$binary_dir/PocketSSH"
fi
swift build --package-path macos -c release --triple "$swift_target"
app_path="build/macos/PocketSSH.app"
if [ "$build_arch" != "$(uname -m)" ]; then app_path="build/macos-$build_arch/PocketSSH.app"; fi
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp macos/Assets/AppIcon.icns "$app_path/Contents/Resources/AppIcon.icns"
cp "$binary_dir/PocketSSH" "$app_path/Contents/MacOS/PocketSSH"
cp -R "$binary_dir/PocketSSH_PocketSSH.bundle" "$app_path/Contents/Resources/"
cat > "$app_path/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PocketSSH</string>
<key>CFBundleIdentifier</key><string>com.example.pocketssh</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLSchemes</key><array><string>msauth.com.example.pocketssh</string></array></dict></array>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string><string>zh-Hant</string></array>
<key>CFBundleName</key><string>PocketSSH</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.3.9</string>
<key>CFBundleVersion</key><string>13</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
if otool -L "$app_path/Contents/MacOS/PocketSSH" | grep -q 'libpocketssh_core.dylib'; then
    printf '%s\n' 'Error: Rust core must be linked statically for distribution.' >&2
    exit 1
fi
codesign --force --sign - "$app_path"
codesign --verify --deep --strict "$app_path"
printf '%s\n' "$app_path"
if [ "$build_arch" = "$(uname -m)" ] && [ "${POCKETSSH_SKIP_RELAUNCH:-0}" != 1 ]; then
    swift scripts/relaunch-macos.swift "$PWD/$app_path"
else
    printf 'Built %s; native launch verification requires a matching Mac.\n' "$build_arch"
fi
