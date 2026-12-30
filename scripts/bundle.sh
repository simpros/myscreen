#!/bin/sh
# Build myscreen and wrap it in build/MyScreen.app.
#
# macOS grants Screen Recording to a signed app identity. An ad-hoc signature changes on every
# build, so you'd be asked again each time; set MYSCREEN_SIGN_ID to a stable identity
# (e.g. "Apple Development: you@example.com") to avoid that.
set -eu
cd "$(dirname "$0")/.."

APP=build/MyScreen.app
VERSION=$(sed -n 's/^ *version: "\(.*\)"/\1/p' package.blood | head -n 1)

blood build myscreen.main -o build/myscreen
./scripts/build-ui.sh

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp build/libMyScreenUI.dylib "$APP/Contents/Frameworks/"
cp build/myscreen "$APP/Contents/MacOS/MyScreen"
# The icon is assets/AppIcon.icon (Icon Composer). Xcode 26+'s actool compiles it into the Liquid Glass
# Assets.car; without actool, ship the committed AppIcon.icns.
if xcrun --find actool >/dev/null 2>&1 && ./scripts/compile-icon.sh >/dev/null; then
    cp build/icon/Assets.car build/icon/AppIcon.icns "$APP/Contents/Resources/"
else
    cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>app.myscreen</string>
    <key>CFBundleName</key><string>MyScreen</string>
    <key>CFBundleDisplayName</key><string>MyScreen</string>
    <key>CFBundleExecutable</key><string>MyScreen</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
    <key>NSHumanReadableCopyright</key><string>MyScreen</string>
    <key>NSMicrophoneUsageDescription</key><string>MyScreen records your voice with a recording when you turn on Record microphone.</string>
    <key>NSCameraUsageDescription</key><string>MyScreen records your camera alongside a recording when you turn on Camera.</string>
    <!-- Finder "Open With": the movies AVFoundation plays. Alternate, so it doesn't take over as the default player. -->
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Movie</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.apple.quicktime-movie</string>
                <string>public.mpeg-4</string>
                <string>com.apple.m4v-video</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

# A stable identity keeps the Screen Recording permission across rebuilds (scripts/setup-signing.sh).
KC="$HOME/Library/Keychains/myscreen-signing.keychain-db"
if [ -n "${MYSCREEN_SIGN_ID:-}" ]; then
    codesign --force --sign "$MYSCREEN_SIGN_ID" --identifier app.myscreen --deep "$APP"
elif [ -f "$KC" ]; then
    security unlock-keychain -p myscreen "$KC"
    codesign --force --sign "MyScreen Local Signing" --keychain "$KC" --identifier app.myscreen --deep "$APP"
else
    echo "note: signing ad hoc; macOS will ask for Screen Recording again after every build."
    echo "      Run ./scripts/setup-signing.sh once to fix that."
    codesign --force --sign - --identifier app.myscreen --deep "$APP"
fi
echo "built $APP"
