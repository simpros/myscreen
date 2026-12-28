This is a Blood package (`package.blood` + `.blood` files).
Run `blood guide` for syntax/laws, `blood guide std` for typed stdlib signatures, and `blood guide list` for all topics.
Run `blood check` and `blood test` after edits (both auto-sync disk).

## This project

- Blood owns logic (`plan.blood`, `layout.blood`); `mac/*.m` is the native AppKit/ScreenCaptureKit shell, compiled via `Ffi.macos.c_sources`.
- Native code calls Blood only through the `@export`s in `main.blood`, only on the main thread. `mac/render.m` holds weak fallbacks for them because test binaries drop exports.
- Verify rendering without permissions: `blood build myscreen.main -o build/myscreen && ./build/myscreen --selftest DIR`, then look at the PNGs.
- Ship: `./scripts/bundle.sh` -> `build/MyScreen.app`.
