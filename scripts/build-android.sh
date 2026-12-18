#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}"
export ANDROID_SDK_ROOT
if [ -z "${JAVA_HOME:-}" ] && [ -x /usr/libexec/java_home ]; then
    JAVA_HOME="$(/usr/libexec/java_home -v 21)"
    export JAVA_HOME
fi
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$ANDROID_SDK_ROOT/ndk/28.2.13676358/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android26-clang"
export CC_aarch64_linux_android="$CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER"
export AR_aarch64_linux_android="$ANDROID_SDK_ROOT/ndk/28.2.13676358/toolchains/llvm/prebuilt/darwin-x86_64/bin/llvm-ar"
cargo build --locked --release --features database --target aarch64-linux-android
mkdir -p android/app/src/main/jniLibs/arm64-v8a
cp target/aarch64-linux-android/release/libpocketssh_core.so android/app/src/main/jniLibs/arm64-v8a/
cd android
# Recreate the APK to avoid unused ZIP space left by incremental native-library updates.
./gradlew :app:clean :app:assembleDebug "$@"

cp ../build/app/outputs/apk/debug/app-debug.apk ../build/PocketSSH-android-arm64-debug.apk
printf 'APK: %s/build/PocketSSH-android-arm64-debug.apk\n' "$(cd .. && pwd)"
