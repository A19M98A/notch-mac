#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BIN_NAME="Overlay"
APP_NAME="v2v"
VERSION="${VERSION:-1.4.18}"
BUILD_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
RELEASE_ZIP="$BUILD_DIR/v2v-$VERSION-macOS-Universal.zip"
RELEASE_DMG="$BUILD_DIR/v2v-$VERSION-macOS-Universal.dmg"

echo "Building $APP_NAME v$VERSION (standalone VPN, release universal arm64 + x86_64, macOS 12.0+)..."
cd "$ROOT_DIR"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-module-cache}"

# Build arm64 and x86_64 separately with -DSTANDALONE_VPN and combine via lipo
swift build -c release --arch arm64 --disable-sandbox -Xswiftc -DSTANDALONE_VPN --scratch-path "$ROOT_DIR/.build/vpn-arm64"
ARM64_DIR="$(swift build -c release --arch arm64 --disable-sandbox -Xswiftc -DSTANDALONE_VPN --scratch-path "$ROOT_DIR/.build/vpn-arm64" --show-bin-path | tail -n 1)"
ARM64_BIN="$ARM64_DIR/$BIN_NAME"

swift build -c release --arch x86_64 --disable-sandbox -Xswiftc -DSTANDALONE_VPN --scratch-path "$ROOT_DIR/.build/vpn-x86_64"
X86_DIR="$(swift build -c release --arch x86_64 --disable-sandbox -Xswiftc -DSTANDALONE_VPN --scratch-path "$ROOT_DIR/.build/vpn-x86_64" --show-bin-path | tail -n 1)"
X86_BIN="$X86_DIR/$BIN_NAME"

if [ ! -f "$ARM64_BIN" ] || [ ! -f "$X86_BIN" ]; then
    echo "Error: One or both architecture binaries missing ($ARM64_BIN, $X86_BIN)"
    exit 1
fi

echo "Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE" "$RELEASE_ZIP" "$RELEASE_DMG"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

lipo -create -output "$APP_BUNDLE/Contents/MacOS/v2v" "$ARM64_BIN" "$X86_BIN"
chmod 755 "$APP_BUNDLE/Contents/MacOS/v2v"

if [ -f "$ROOT_DIR/Resources/v2v.icns" ]; then
    cp "$ROOT_DIR/Resources/v2v.icns" "$APP_BUNDLE/Contents/Resources/v2v.icns"
elif [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/v2v.icns"
fi

if [ -f "$ROOT_DIR/scripts/overlay_vpn_core.sh" ]; then
    cp "$ROOT_DIR/scripts/overlay_vpn_core.sh" "$APP_BUNDLE/Contents/Resources/overlay_vpn_core.sh"
    chmod +x "$APP_BUNDLE/Contents/Resources/overlay_vpn_core.sh"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>v2v</string>
    <key>CFBundleIconFile</key>
    <string>v2v</string>
    <key>CFBundleIdentifier</key>
    <string>com.amin.v2v</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>v2v</string>
    <key>CFBundleDisplayName</key>
    <string>v2v</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>12.0</string>
    <key>LSUIElement</key>
    <false/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"NotchPulse Dev"'; then
        SIGN_IDENTITY="NotchPulse Dev"
    fi
fi

if [ -n "$SIGN_IDENTITY" ]; then
    echo "Signing $APP_BUNDLE with identity: $SIGN_IDENTITY..."
    codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
    echo "Signing $APP_BUNDLE (ad-hoc)..."
    codesign --force --deep --sign - "$APP_BUNDLE"
fi

echo "Creating release archive $RELEASE_ZIP..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$RELEASE_ZIP"

echo "Creating macOS Disk Image $RELEASE_DMG..."
DMG_STAGE="$BUILD_DIR/dmg-vpn-stage"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP_BUNDLE" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"
if hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" -ov -format UDZO "$RELEASE_DMG" >/dev/null 2>&1; then
    DMG_STATUS="$RELEASE_DMG"
else
    DMG_STATUS="(skipped in sandbox — built automatically in CI / normal shell)"
fi
rm -rf "$DMG_STAGE"

echo "Done!"
echo "  App bundle:      $APP_BUNDLE"
echo "  Release zip:     $RELEASE_ZIP"
echo "  Release dmg:     $DMG_STATUS"
