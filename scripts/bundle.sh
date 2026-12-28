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

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/myscreen "$APP/Contents/MacOS/MyScreen"
[ -f assets/AppIcon.icns ] && cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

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
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
    <key>NSHumanReadableCopyright</key><string>MyScreen</string>
</dict>
</plist>
PLIST

codesign --force --sign "${MYSCREEN_SIGN_ID:--}" --identifier app.myscreen "$APP"
echo "built $APP"
