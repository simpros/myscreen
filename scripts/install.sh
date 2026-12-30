#!/bin/sh
# Build MyScreen, install it to /Applications (or $MYSCREEN_INSTALL_DIR) and relaunch it.
set -eu
cd "$(dirname "$0")/.."

# /Applications if writable, otherwise ~/Applications (no admin needed; Spotlight and Launchpad still find it).
if [ -n "${MYSCREEN_INSTALL_DIR:-}" ]; then
    DEST_DIR=$MYSCREEN_INSTALL_DIR
elif [ -w /Applications ]; then
    DEST_DIR=/Applications
else
    DEST_DIR="$HOME/Applications"
fi
mkdir -p "$DEST_DIR"
DEST="$DEST_DIR/MyScreen.app"
export PATH="$HOME/.blood/bin:$PATH"

./scripts/bundle.sh

# Only the app itself: agent sessions run `MyScreen --mcp` under the same name and keep going.
APP_PROC='MyScreen\.app/Contents/MacOS/MyScreen$'
if pgrep -fq "$APP_PROC"; then
    osascript -e 'quit app id "app.myscreen"' 2>/dev/null || pkill -f "$APP_PROC" || true
    # It can ignore the quit (e.g. with agents connected): give it 5 s, then force it.
    i=0
    while pgrep -fq "$APP_PROC"; do
        i=$((i + 1))
        [ "$i" -eq 25 ] && pkill -f "$APP_PROC"
        [ "$i" -eq 50 ] && pkill -9 -f "$APP_PROC"
        sleep 0.2
    done
fi

rm -rf "$DEST"
cp -R build/MyScreen.app "$DEST"
echo "installed $DEST"
open "$DEST"
