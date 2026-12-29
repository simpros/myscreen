# MyScreen

Polished screenshots and screen recordings for macOS, for showing new features to stakeholders.

- **Capture bar** in native Liquid Glass (macOS 26+): pick the entire screen, a window (hover and click), or an area (drag).
- **Screenshots** land in an editor. Out of the box you get the plain capture; switch on **Background** for a gradient, padding, rounded corners and a soft shadow.
- **Crop** (C) by dragging over the part to keep (Reset in the inspector), and **zoom** the view with a pinch or ⌘+ / ⌘− / ⌘0.
- **Circles and arrows** from the tools in the window toolbar (keys V, O, A): drag to draw, select to move or reshape by the handles, ⌫ to delete. Color and line width in the inspector; your last choice is used for the next one.
- **Recordings** hide the real cursor and redraw a smoothed one. The camera **zooms toward your clicks automatically** and eases back out. Click ripples show where you clicked. Zoom amount, zoom speed and how long it lingers are adjustable. Export as MP4 at 1080p, 1440p or 4K.
- Native SwiftUI interface: System Settings-style Settings, a Preview-style editor with toolbar tools and an inspector, Liquid Glass capture bar and HUD.

Press **⇧⌘6** anywhere to open the capture bar, or to stop a recording. In Settings (⌘,) you can record any shortcut, add direct ones (screenshot an area, window or the screen; record an area or the screen), and set launch at login, the countdown, and what happens after a screenshot (open the editor, copy, or save). **Save as Default** in the editor makes the current look the starting point for new captures. Raw recordings go to `~/Movies/MyScreen` (also changeable in Settings), each with a `.myscreen.json` cursor track, so you can reopen them and restyle later.

## Requirements

- macOS 26+ on Apple Silicon
- Xcode (Swift 6 toolchain, macOS 26 SDK)
- [Blood](https://github.com/anomalyco/blood) 0.0.25+

## Build and run

```sh
./scripts/install.sh   # build, install to /Applications (or ~/Applications), relaunch
```

Run it again after pulling changes. `./scripts/bundle.sh` only builds `build/MyScreen.app`.

The first capture asks for **Screen & System Audio Recording** permission. To keep that permission across rebuilds, run this once (no admin rights or Apple account needed):

```sh
./scripts/setup-signing.sh   # self-signed identity in its own keychain; builds then sign with it
```

To use a real certificate instead, set `MYSCREEN_SIGN_ID="Apple Development: …"`.

## Develop

```sh
blood test                                   # planner + layout tests
blood check && blood lint                    # before committing
blood build myscreen.main -o build/myscreen
./scripts/build-ui.sh                        # build/libMyScreenUI.dylib (engine + SwiftUI)
./build/myscreen --selftest /tmp/ms          # render synthetic captures through the real pipeline
```

`MS_WINDOW_TEST=1` makes `--selftest` screenshot the frontmost window the way the picker does; it needs Screen Recording, so run it through the app: `open -W -n --env MS_WINDOW_TEST=1 ~/Applications/MyScreen.app --args --selftest /tmp/ms`.

`--selftest` alone needs no permissions. It writes `still.png`, `export.mp4`, extracted frames, real captures of the Settings and editor windows, and a marked-up export (`marked.png`), so you can check changes by eye.

The app icon is an Icon Composer document, `assets/AppIcon.icon`, generated in code: `xcrun swift scripts/make-icon.swift && ./scripts/compile-icon.sh` (open it in Icon Composer to tweak the glass). `bundle.sh` compiles it into the Liquid Glass `Assets.car`.

## How it's built

| Part | Where | Does |
|---|---|---|
| Camera planner | `plan.blood` | Groups clicks and typing bursts into zoom segments (or takes them from the editor), runs critically damped springs for the camera and cursor, and computes click pulses, cursor fade and camera motion. Finds idle stretches. Writes one record per frame. |
| Layout | `layout.blood` | Places the content on the canvas for the chosen padding and aspect ratio |
| Exports | `main.blood` | `ms_plan`, `ms_plan_segments`, `ms_plan_with`, `ms_idle_ranges`, `ms_layout`: the C ABI the native layer calls (kept linked by `mac/shim.c`) |
| Launcher | `mac/shim.c` | Loads `libMyScreenUI.dylib` from the app bundle and hands over |
| App shell | `ui/App.swift` | Menu bar item, Liquid Glass capture bar, countdown, recording HUD, hotkeys |
| Settings | `ui/Settings.swift` | System Settings-style window: sidebar, grouped forms, shortcut recorder |
| Editor | `ui/Editor.swift` | Canvas with live vector circles/arrows, toolbar tools, inspector, PNG/MP4 export |
| Capture | `mac/capture.m` | Window/area picker, ScreenCaptureKit screenshots and `SCRecordingOutput` recording, cursor tracking |
| Rendering | `mac/render.m`, `mac/engine.m` | One Core Image pipeline, used for preview (`AVVideoCompositing`) and export |
| Prefs, shortcuts | `mac/prefs.m`, `mac/shortcut.m` | Preferences, global hotkeys, shortcut storage |

Blood calls into `ms_app_run`. The native side calls back into the Blood exports on the main thread only. The compositor reads a precomputed frame track, so Blood code never runs on AVFoundation's render threads.
