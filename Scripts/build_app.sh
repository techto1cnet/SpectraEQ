#!/bin/bash
# Builds SpectraEQ.app and packages it into a distributable .dmg.
#
#   Scripts/build_app.sh [--skip-tests] [--skip-verify] [--no-dmg]
#
# Produces:
#   build/SpectraEQ.app
#   build/SpectraEQ-<version>.dmg
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

APP_NAME="SpectraEQ"
BUNDLE_ID="com.spectraeq.app"
VERSION="1.4.2"
BUILD_NUMBER="$(date +%Y%m%d)"
MIN_MACOS="14.2"

ARCHS=(--arch arm64 --arch x86_64)

BUILD_DIR="$ROOT/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
STAGING="$BUILD_DIR/dmg-staging"
DMG_PATH="$BUILD_DIR/$APP_NAME-$VERSION.dmg"

SKIP_TESTS=0
SKIP_VERIFY=0
MAKE_DMG=1
for argument in "$@"; do
    case "$argument" in
        --skip-tests) SKIP_TESTS=1 ;;
        --skip-verify) SKIP_VERIFY=1 ;;
        --no-dmg) MAKE_DMG=0 ;;
        *) echo "unknown option: $argument" >&2; exit 2 ;;
    esac
done

step() { printf "\n\033[1m==> %s\033[0m\n" "$1"; }

# ---------------------------------------------------------------- tests ----
if [[ $SKIP_TESTS -eq 0 ]]; then
    step "Running unit tests"
    # The Command Line Tools do not ship XCTest, so the suite runs under swift-testing.
    swift test --disable-xctest 2>&1 | grep -Ev "^\[|ld: warning" | tail -20
fi

# ---------------------------------------------------------------- build ----
step "Building release binaries"
swift build -c release "${ARCHS[@]}" 2>&1 | grep -Ev "^\[|ld: warning" | tail -5
BIN_PATH="$(swift build -c release "${ARCHS[@]}" --show-bin-path)"

for binary in "$APP_NAME" spectraeq-verify; do
    if [[ ! -x "$BIN_PATH/$binary" ]]; then
        echo "error: $BIN_PATH/$binary was not produced" >&2
        exit 1
    fi
done

# ------------------------------------------------------------- assemble ----
step "Assembling $APP_NAME.app"
rm -rf "$APP_BUNDLE" "$STAGING"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources/Profiles"

cp "$BIN_PATH/$APP_NAME" "$CONTENTS/MacOS/$APP_NAME"
cp "$BIN_PATH/spectraeq-verify" "$CONTENTS/MacOS/spectraeq-verify"
chmod +x "$CONTENTS/MacOS/$APP_NAME" "$CONTENTS/MacOS/spectraeq-verify"
# Save symbols first so crash reports can still be read, then drop local symbols, which roughly
# halves the binaries. Must happen before signing.
for binary in "$APP_NAME" spectraeq-verify; do
    rm -rf "$BUILD_DIR/$binary-$VERSION.dSYM"
    dsymutil "$CONTENTS/MacOS/$binary" -o "$BUILD_DIR/$binary-$VERSION.dSYM"
done
strip -x "$CONTENTS/MacOS/$APP_NAME" "$CONTENTS/MacOS/spectraeq-verify"

if [[ ! -f "$ROOT/Resources/AutoEq.speqpack" ]]; then
    echo "error: Resources/AutoEq.speqpack is missing — run Scripts/build_profile_pack.sh first" >&2
    exit 1
fi
cp "$ROOT/Resources/AutoEq.speqpack" "$CONTENTS/Resources/Profiles/AutoEq.speqpack"
cp "$ROOT/LICENSE" "$CONTENTS/Resources/LICENSE"
[[ -f "$ROOT/README.md" ]] && cp "$ROOT/README.md" "$CONTENTS/Resources/README.md"

step "Rendering the application icon"
ICON_WORK="$BUILD_DIR/icon"
rm -rf "$ICON_WORK"
mkdir -p "$ICON_WORK"
swift "$ROOT/Scripts/make_icon.swift" "$ICON_WORK" >/dev/null
iconutil -c icns "$ICON_WORK/$APP_NAME.iconset" -o "$CONTENTS/Resources/$APP_NAME.icns"

step "Writing Info.plist"
cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MIN_MACOS</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHumanReadableCopyright</key>
    <string>MIT licensed. Headphone profiles courtesy of the AutoEq project.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>$APP_NAME captures the audio your Mac is playing so it can apply the equaliser before the sound reaches your output device.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>$APP_NAME needs this only if you choose an input source, such as a Bluetooth device, to play through the equaliser. Nothing is recorded or saved.</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$CONTENTS/PkgInfo"

# ---------------------------------------------------------------- sign ----
step "Signing"
ENTITLEMENTS="$BUILD_DIR/$APP_NAME.entitlements"
cat > "$ENTITLEMENTS" <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.audio-input</key>
    <true/>
</dict>
</plist>
ENT

# Ad-hoc signature. A Developer ID identity can be substituted via CODESIGN_IDENTITY.
IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --sign "$IDENTITY" --timestamp=none \
    "$CONTENTS/MacOS/spectraeq-verify"
codesign --force --sign "$IDENTITY" --timestamp=none \
    --entitlements "$ENTITLEMENTS" \
    "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=1 "$APP_BUNDLE" 2>&1 | sed 's/^/    /'

# -------------------------------------------------------------- verify ----
if [[ $SKIP_VERIFY -eq 0 ]]; then
    step "Verifying the packaged build"
    # The live engine section interrupts whatever is playing, so it is opt-in: VERIFY_LIVE=1.
    if [[ "${VERIFY_LIVE:-0}" == 1 ]]; then
        "$CONTENTS/MacOS/spectraeq-verify"
    else
        "$CONTENTS/MacOS/spectraeq-verify" --no-engine
    fi
    step "Checking the window and background mode"
    "$CONTENTS/MacOS/$APP_NAME" --self-test "$BUILD_DIR"
    step "Checking the front panel controls"
    "$CONTENTS/MacOS/$APP_NAME" --self-test "$BUILD_DIR" --controls
    rm -f "$BUILD_DIR/main.png" "$BUILD_DIR/settings.png" "$BUILD_DIR/controls.png"
fi

# ----------------------------------------------------------------- dmg ----
if [[ $MAKE_DMG -eq 1 ]]; then
    step "Building the disk image"
    rm -f "$DMG_PATH"
    mkdir -p "$STAGING"
    cp -R "$APP_BUNDLE" "$STAGING/"
    ln -s /Applications "$STAGING/Applications"
    cp "$ROOT/LICENSE" "$STAGING/LICENSE.txt"
    [[ -f "$ROOT/README.md" ]] && cp "$ROOT/README.md" "$STAGING/README.md"

    hdiutil create \
        -volname "$APP_NAME $VERSION" \
        -srcfolder "$STAGING" \
        -fs HFS+ \
        -format UDZO \
        -imagekey zlib-level=9 \
        -ov \
        "$DMG_PATH" | sed 's/^/    /'

    rm -rf "$STAGING"

    step "Checking the disk image"
    hdiutil verify "$DMG_PATH" 2>&1 | tail -3 | sed 's/^/    /'
    printf "\n\033[1;32mDone.\033[0m\n"
    printf "  app: %s\n" "$APP_BUNDLE"
    printf "  dmg: %s (%s)\n" "$DMG_PATH" "$(du -h "$DMG_PATH" | cut -f1 | tr -d ' ')"
else
    printf "\n\033[1;32mDone.\033[0m\n  app: %s\n" "$APP_BUNDLE"
fi
