#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION="0.1.1"
APP_NAME="AURA"
BUILD_DIR="$SCRIPT_DIR/build"
DIST_DIR="$SCRIPT_DIR/dist"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
DMG_STAGING="$BUILD_DIR/dmg-staging"
DMG_PATH="$DIST_DIR/AURA-macOS-$VERSION.dmg"
if [ -d "$SCRIPT_DIR/Native/vendor/soxr/src" ]; then
    SOXR_SRC="$SCRIPT_DIR/Native/vendor/soxr/src"
else
    SOXR_SRC="$ROOT_DIR/app/src/main/cpp/vendor/soxr/src"
fi
NATIVE_DIR="$SCRIPT_DIR/Native"
ARCH="$(uname -m)"

if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
    SDK_PATH="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
else
    SDK_PATH="$(xcrun --show-sdk-path)"
fi

mkdir -p "$BUILD_DIR/module-cache" "$BUILD_DIR/tmp" "$DIST_DIR"
export TMPDIR="$BUILD_DIR/tmp"
export CLANG_MODULE_CACHE_PATH="$BUILD_DIR/module-cache"

echo "==> 1. Building native libsoxr 64-bit static library ($ARCH)..."
SOXR_FILES=(soxr.c data-io.c dbesi0.c filter.c fft4g64.c cr.c cr32.c fft4g32.c cr64.c)
HOST_ARCH="$ARCH"
build_native() {
    mkdir -p "$BUILD_DIR/soxr-$ARCH"
for f in "${SOXR_FILES[@]}"; do
    clang -O3 -arch "$ARCH" -isysroot "$SDK_PATH" -mmacosx-version-min=14.0 \
        -DSOXR_LIB -I"$NATIVE_DIR" -I"$SOXR_SRC" \
        -c "$SOXR_SRC/$f" -o "$BUILD_DIR/soxr-$ARCH/${f%.c}.o"
done
clang -O3 -arch "$ARCH" -isysroot "$SDK_PATH" -mmacosx-version-min=14.0 \
    -I"$NATIVE_DIR" -I"$SOXR_SRC" \
    -c "$NATIVE_DIR/AuraSoxBridge.c" -o "$BUILD_DIR/soxr-$ARCH/AuraSoxBridge.o"
ar rcs "$BUILD_DIR/libsoxr_aura-$ARCH.a" "$BUILD_DIR/soxr-$ARCH/"*.o

}

build_native
echo "==> 2. Running macOS AURA full core unit tests (SDK: $SDK_PATH)..."
swiftc -j 4 -D AURA_CORE_TEST -swift-version 5 -module-cache-path "$BUILD_DIR/module-cache" \
    -import-objc-header "$NATIVE_DIR/AuraSoxBridge.h" \
    -sdk "$SDK_PATH" -target "${ARCH}-apple-macosx14.0" \
    "$SCRIPT_DIR/Sources/Models.swift" \
    "$SCRIPT_DIR/Sources/DsdDecoder.swift" \
    "$SCRIPT_DIR/Sources/DspEngine.swift" \
    "$SCRIPT_DIR/Sources/LibraryManager.swift" \
    "$SCRIPT_DIR/Sources/LyricsEngine.swift" \
    "$SCRIPT_DIR/Sources/DriveManager.swift" \
    "$SCRIPT_DIR/Sources/NetworkServers.swift" \
    "$SCRIPT_DIR/Sources/UpdateManager.swift" \
    "$SCRIPT_DIR/Sources/AudioPlayer.swift" \
    "$SCRIPT_DIR/Sources/AppAudioTapEngine.swift" -framework MediaPlayer -framework CoreAudio -framework AudioToolbox \
    "$SCRIPT_DIR/Tests/AuraCoreTests.swift" \
    "$BUILD_DIR/libsoxr_aura-$ARCH.a" \
    -framework Foundation -framework AVFoundation -framework AppKit -framework CoreImage -framework CryptoKit -framework UserNotifications \
    -o "$BUILD_DIR/AuraCoreTests"
(cd "$ROOT_DIR" && "$BUILD_DIR/AuraCoreTests")

echo "==> 3. Generating AppIcon.icns..."
python3 "$SCRIPT_DIR/generate-icon.py" "$BUILD_DIR/AppIcon.icns"

echo "==> 4. Compiling $APP_NAME (arm64 + x86_64, macOS 14.0+)..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

for ARCH in arm64 x86_64; do
    if [[ "$ARCH" != "$HOST_ARCH" ]]; then
        build_native
    fi
swiftc -j 4 -O -swift-version 5 -module-cache-path "$BUILD_DIR/module-cache" \
    -import-objc-header "$NATIVE_DIR/AuraSoxBridge.h" \
    -sdk "$SDK_PATH" -target "${ARCH}-apple-macosx14.0" \
    "$SCRIPT_DIR/Sources/Models.swift" \
    "$SCRIPT_DIR/Sources/DsdDecoder.swift" \
    "$SCRIPT_DIR/Sources/DspEngine.swift" \
    "$SCRIPT_DIR/Sources/DriveManager.swift" \
    "$SCRIPT_DIR/Sources/NetworkServers.swift" \
    "$SCRIPT_DIR/Sources/UpdateManager.swift" \
    "$SCRIPT_DIR/Sources/AudioPlayer.swift" \
    "$SCRIPT_DIR/Sources/AppAudioTapEngine.swift" \
    "$SCRIPT_DIR/Sources/LibraryManager.swift" \
    "$SCRIPT_DIR/Sources/LyricsEngine.swift" \
    "$SCRIPT_DIR/Sources/Theme.swift" \
    "$SCRIPT_DIR/Sources/Views_Network.swift" \
    "$SCRIPT_DIR/Sources/Views_Main.swift" \
    "$SCRIPT_DIR/Sources/Views_Audio.swift" \
    "$SCRIPT_DIR/Sources/Views_Player.swift" \
    "$SCRIPT_DIR/Sources/AuraApp.swift" \
    "$BUILD_DIR/libsoxr_aura-$ARCH.a" \
    -framework SwiftUI \
    -framework AppKit \
    -framework Foundation \
    -framework AVFoundation \
    -framework CoreAudio \
    -framework AudioToolbox \
    -framework MediaPlayer \
    -framework CoreImage \
    -framework CryptoKit \
    -framework UserNotifications \
    -o "$BUILD_DIR/AURA-$ARCH"

done
lipo -create "$BUILD_DIR/AURA-arm64" "$BUILD_DIR/AURA-x86_64" -output "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
architectures="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/$APP_NAME")"
[[ " $architectures " == *" arm64 "* && " $architectures " == *" x86_64 "* ]] || exit 1

cp "$SCRIPT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$BUILD_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
printf "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

echo "==> 5. Code signing $APP_BUNDLE..."
if [[ -n "${AURA_SIGN_IDENTITY:-}" ]]; then
    : "${AURA_NOTARY_PROFILE:?Set a notarytool keychain profile}"
    codesign --force --options runtime --timestamp --sign "$AURA_SIGN_IDENTITY" "$APP_BUNDLE"
else
    codesign --force --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> 6. Preparing DMG staging ($DMG_STAGING)..."
rm -rf "$DMG_STAGING"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/$APP_NAME.app"
ln -s /Applications "$DMG_STAGING/Applications"

if [ "${1:-}" = "--app-only" ]; then
    echo "APP READY: $APP_BUNDLE (staging: $DMG_STAGING)"
    exit 0
fi

echo "==> 7. Packaging DMG ($DMG_PATH)..."
hdiutil create \
    -volname "$APP_NAME $VERSION" \
    -srcfolder "$DMG_STAGING" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

if [[ -n "${AURA_SIGN_IDENTITY:-}" ]]; then
    codesign --timestamp --sign "$AURA_SIGN_IDENTITY" "$DMG_PATH"
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$AURA_NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
fi
echo "==> 8. Verifying DMG..."
hdiutil verify "$DMG_PATH"
shasum -a 256 "$DMG_PATH"
ls -lh "$DMG_PATH"
echo "DONE: $DMG_PATH"
