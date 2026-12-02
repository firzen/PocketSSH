#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --release
binary_dir="$(swift build --package-path macos -c release --show-bin-path)"
# SwiftPM does not track the Rust archive passed through unsafe linker flags.
# Remove only the generated executable when necessary so the new core is linked.
if [ target/release/libpocketssh_core.a -nt "$binary_dir/PocketSSH" ]; then
    rm -f "$binary_dir/PocketSSH"
fi
swift build --package-path macos -c release
app_path="build/macos/PocketSSH.app"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp macos/Assets/AppIcon.icns "$app_path/Contents/Resources/AppIcon.icns"
cp "$binary_dir/PocketSSH" "$app_path/Contents/MacOS/PocketSSH"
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
<key>CFBundleShortVersionString</key><string>0.2.1</string>
<key>CFBundleVersion</key><string>3</string>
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
swift scripts/relaunch-macos.swift "$PWD/$app_path"
