#!/bin/bash
# Build MacsteamApp and package it into macSteam+.app, ad-hoc signed.
set -euo pipefail

cd "$(dirname "$0")"

APP="macSteam+.app"
BIN_NAME="MacsteamApp"
BUNDLE_ID="com.macsteam.app"
ICON_SRC="AppIcon.icon"

# Version and build number come from src/version.h.
MS_VERSION=$(sed -n 's/.*MACSTEAM_VERSION[[:space:]]*"\(.*\)".*/\1/p' ../src/version.h)
MS_BUILD=$(sed -n 's/.*MACSTEAM_BUILD[[:space:]]*\([0-9][0-9]*\).*/\1/p' ../src/version.h)
if [ -z "$MS_VERSION" ] || [ -z "$MS_BUILD" ]; then
    echo "error: could not read MACSTEAM_VERSION / MACSTEAM_BUILD from src/version.h" >&2
    exit 1
fi

# Record the real SDK version in the binary. SwiftPM otherwise stamps the
# deployment target (13.0) as the SDK, and AppKit then runs the app in
# compatibility mode: no Liquid Glass, opaque title bars, hard dividers.
# Name Xcode's macOS SDK for the build and the stamp: plain `xcrun --show-sdk-*`
# can pick the Command Line Tools SDK, which a newer Xcode's xcodebuild can't read.
export SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
SDK_VERSION=$(xcrun --sdk "$SDKROOT" --show-sdk-version)
swift build -c release \
    -Xlinker -platform_version -Xlinker macos -Xlinker 13.0 -Xlinker "$SDK_VERSION"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"
mkdir -p "$APP/Contents/Frameworks"

cp ".build/release/$BIN_NAME" "$APP/Contents/MacOS/$BIN_NAME"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/$BIN_NAME"
# Compile the Icon Composer icon: Assets.car is what macOS 26 and later show, and
# AppIcon.icns is the fallback for older macOS. With only the old hand-drawn .icns,
# macOS 26 shrank the icon onto a light plate. actool needs absolute paths (its
# helper resolves relative ones elsewhere) and can exit 0 even when it fails, so
# check its status and output files, and show its report (written to stdout).
ICON_PLIST=$(mktemp -t macsteam-icon)
ACTOOL_STATUS=0
ACTOOL_LOG=$(xcrun actool "$PWD/$ICON_SRC" --compile "$PWD/$APP/Contents/Resources" \
    --output-partial-info-plist "$ICON_PLIST" \
    --app-icon AppIcon --platform macosx --target-device mac \
    --minimum-deployment-target 13.0 --enable-on-demand-resources NO \
    --development-region en --output-format human-readable-text \
    --errors --warnings) || ACTOOL_STATUS=$?
rm -f "$ICON_PLIST"
if [ "$ACTOOL_STATUS" -ne 0 ] || [ ! -f "$APP/Contents/Resources/Assets.car" ] \
    || [ ! -f "$APP/Contents/Resources/AppIcon.icns" ]; then
    printf '%s\n' "$ACTOOL_LOG" >&2
    echo "error: actool did not compile $ICON_SRC (needs Xcode 26 or later)" >&2
    exit 1
fi
cp ../THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"

# Built by the top-level Makefile (make rebuild).
DYLIB_SRC="../out/macsteam.dylib"
if [ -f "$DYLIB_SRC" ]; then
    cp "$DYLIB_SRC" "$APP/Contents/Resources/macsteam.dylib"
    printf '%s' "$MS_VERSION" > "$APP/Contents/Resources/macsteam.dylib.version"
else
    echo "warning: $DYLIB_SRC missing -- Install pane will report no payload" >&2
fi

SIG_SRC="../signatures"
if [ -d "$SIG_SRC" ]; then
    cp -R "$SIG_SRC" "$APP/Contents/Resources/signatures"
else
    echo "warning: $SIG_SRC missing -- hooks won't resolve without signatures" >&2
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>macSteam+</string>
    <key>CFBundleDisplayName</key>     <string>macSteam+</string>
    <key>CFBundleIdentifier</key>      <string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key>      <string>$BIN_NAME</string>
    <key>CFBundleIconFile</key>        <string>AppIcon</string>
    <key>CFBundleIconName</key>        <string>AppIcon</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>$MS_VERSION</string>
    <key>CFBundleVersion</key>         <string>$MS_BUILD</string>
    <key>LSMinimumSystemVersion</key>  <string>13.0</string>
    <key>LSApplicationCategoryType</key> <string>public.app-category.utilities</string>
    <key>NSHumanReadableCopyright</key> <string>© 2026 Selectively11</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSExceptionDomains</key>
        <dict>
            <key>167.235.229.108</key>
            <dict>
                <key>NSExceptionAllowsInsecureHTTPLoads</key> <true/>
            </dict>
        </dict>
    </dict>
    <key>NSPrincipalClass</key>        <string>NSApplication</string>
    <key>SUFeedURL</key>               <string>https://raw.githubusercontent.com/notsonata/macsteamplus/main/appcast.xml</string>
    <key>SUPublicEDKey</key>           <string>C4SaDdyqA2aooky81lxjP4qNXoR3Y8krPGKl+6Mxykg=</string>
</dict>
</plist>
PLIST

SPARKLE_FW=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [ -d "$SPARKLE_FW" ]; then
    cp -R "$SPARKLE_FW" "$APP/Contents/Frameworks/Sparkle.framework"
else
    echo "warning: Sparkle.framework not found -- auto-update disabled at runtime" >&2
fi

echo "APPL????" > "$APP/Contents/PkgInfo"

touch "$APP"

# Local builds use the stable identity from scripts/setup-local-signing.sh when it
# exists, so macOS keeps Keychain and removable-volume permissions across rebuilds.
# Releases (MACSTEAM_ADHOC=1) and machines without it are signed ad hoc.
SIGN_DIR="$HOME/Library/Application Support/macSteam-dev"
SIGN_KEYCHAIN="$SIGN_DIR/signing.keychain-db"
if [ "${MACSTEAM_ADHOC:-0}" != "1" ] && [ -f "$SIGN_KEYCHAIN" ] && [ -f "$SIGN_DIR/signing.pass" ]; then
    security unlock-keychain -p "$(cat "$SIGN_DIR/signing.pass")" "$SIGN_KEYCHAIN"
    codesign -f --keychain "$SIGN_KEYCHAIN" -s "macSteam+ Local Signing" "$APP"
else
    codesign -fs - "$APP"
fi

echo "Built $APP"
codesign -dv "$APP" 2>&1 | head -3 || true
