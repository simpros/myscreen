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

if pgrep -xq MyScreen; then
    osascript -e 'quit app id "app.myscreen"' 2>/dev/null || pkill -x MyScreen || true
    while pgrep -xq MyScreen; do sleep 0.2; done
fi

rm -rf "$DEST"
cp -R build/MyScreen.app "$DEST"
echo "installed $DEST"
open "$DEST"
