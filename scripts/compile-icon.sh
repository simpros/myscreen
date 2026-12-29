#!/bin/sh
# Compile assets/AppIcon.icon (Icon Composer) with Xcode 26+'s actool into build/icon:
# Assets.car (the Liquid Glass icon, CFBundleIconName) and AppIcon.icns (CFBundleIconFile).
# Also refreshes the committed assets/AppIcon.icns, which bundle.sh uses when actool is missing.
set -eu
cd "$(dirname "$0")/.."
# Absolute paths: actool hands off to a long-lived agent that resolves relative ones against its own cwd.
ROOT=$(pwd)
OUT="$ROOT/build/icon"
rm -rf "$OUT"
mkdir -p "$OUT"
xcrun actool "$ROOT/assets/AppIcon.icon" --compile "$OUT" --platform macosx \
    --minimum-deployment-target 26.0 --app-icon AppIcon --standalone-icon-behavior all \
    --output-partial-info-plist "$OUT/partial.plist" \
    --output-format human-readable-text --errors --warnings >"$OUT/actool.log" 2>&1 || {
    cat "$OUT/actool.log" >&2
    exit 1
}
[ -f "$OUT/Assets.car" ] && [ -f "$OUT/AppIcon.icns" ] || { cat "$OUT/actool.log" >&2; exit 1; }
cp "$OUT/AppIcon.icns" assets/AppIcon.icns
echo "compiled $OUT/Assets.car and assets/AppIcon.icns"
