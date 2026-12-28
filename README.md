# MyScreen

Polished screenshots and screen recordings for macOS, for showing new features to stakeholders.

- **Capture bar** in native Liquid Glass (macOS 26+): pick the entire screen, a window (hover and click), or an area (drag).
- **Screenshots** land in an editor. Out of the box you get the plain capture; switch on **Background** for a gradient, padding, rounded corners and a soft shadow.
- **Effects** from the floating glass palette under the image: **Glass** (Apple-style liquid glass: sharp 1:1 center, refracting rim), **Frost** (frosted panel, also for hiding sensitive data), **Spotlight** (dims everything else) and **Highlight** (highlighter pen). Drag to add; select, move, resize, ⌫ to delete. Keys: V G F S H. Every effect is tunable in the inspector (glass: liquid edge and roundness; frost: blur, whiteness, edge light, shadow; spotlight: dim, blur, feather; highlighter color and opacity); the look you set becomes the default for the next one.
- **Recordings** hide the real cursor and redraw a smoothed one. The camera **zooms toward your clicks automatically** and eases back out. Click ripples show where you clicked. Zoom amount, zoom speed and how long it lingers are adjustable. Export as MP4 at 1080p, 1440p or 4K.
- Native AppKit throughout: menu bar item, inspector, unified toolbar, AVKit player.

Press **⇧⌘6** anywhere to open the capture bar, or to stop a recording. In Settings (⌘,) you can record any shortcut, add direct ones (screenshot an area, window or the screen; record an area or the screen), and set launch at login, the countdown, and what happens after a screenshot (open the editor, copy, or save). **Save as Default** in the editor makes the current look the starting point for new captures. Raw recordings go to `~/Movies/MyScreen` (also changeable in Settings), each with a `.myscreen.json` cursor track, so you can reopen them and restyle later.

## Requirements

- macOS 15+ on Apple Silicon (Liquid Glass needs macOS 26; older systems get a vibrant material instead)
- Xcode Command Line Tools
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
./build/myscreen --selftest /tmp/ms          # render synthetic captures through the real pipeline
```

`--selftest` needs no permissions. It writes `still.png`, `export.mp4` and a few extracted frames, so you can check rendering changes by eye.

## How it's built

| Part | Where | Does |
|---|---|---|
| Camera planner | `plan.blood` | Groups clicks into zoom segments, runs critically damped springs for the camera and cursor, and computes click pulses. Writes one record per frame. |
| Layout | `layout.blood` | Places the content on the canvas for the chosen padding and aspect ratio |
| Exports | `main.blood` | `ms_plan`, `ms_layout`: the C ABI the native layer calls |
| Settings | `mac/settings.m`, `mac/form.m` | Preferences; System Settings-style window (sidebar + grouped forms) |
| Shortcuts | `mac/shortcut.m` | Configurable global shortcuts and the click-to-record field |
| Effects | `mac/annotate.m` | Glass, frost, spotlight and highlight effects, rendered with Core Image |
| App shell | `mac/app.m` | Menu bar item, glass capture bar, countdown, recording HUD, hotkey |
| Capture | `mac/capture.m` | Window/area picker, ScreenCaptureKit screenshots and `SCRecordingOutput` recording, cursor tracking |
| Rendering | `mac/render.m` | One Core Image pipeline, used for preview (`AVVideoCompositing`) and export |
| Editor | `mac/editor.m` | Split view with inspector, toolbar, PNG/MP4 export |

Blood calls into `ms_app_run`. The native side calls back into the Blood exports on the main thread only. The compositor reads a precomputed frame track, so Blood code never runs on AVFoundation's render threads.
