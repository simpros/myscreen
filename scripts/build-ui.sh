#!/bin/sh
# Build build/libMyScreenUI.dylib: the native engine (mac/*.m) plus the SwiftUI interface (ui/*.swift).
# The Blood executable loads it at launch (mac/shim.c).
set -eu
cd "$(dirname "$0")/.."
TARGET=arm64-apple-macos26.0
OBJ=build/obj
mkdir -p "$OBJ"
for m in mac/*.m; do
    xcrun clang -c "$m" -o "$OBJ/$(basename "$m" .m).o" -target $TARGET -fobjc-arc -fmodules -O2 \
        -Wall -Wno-unused-parameter -Imac
done
xcrun swiftc -emit-library -o build/libMyScreenUI.dylib -module-name MyScreenUI -target $TARGET -O \
    -swift-version 5 -import-objc-header mac/ms.h -Xlinker -install_name -Xlinker @rpath/libMyScreenUI.dylib \
    ui/*.swift "$OBJ"/*.o \
    -framework AppKit -framework SwiftUI -framework AVFoundation -framework AVKit -framework Carbon \
    -framework CoreImage -framework CoreMedia -framework CoreVideo -framework QuartzCore \
    -framework ServiceManagement -framework ScreenCaptureKit -framework UniformTypeIdentifiers -framework Vision
