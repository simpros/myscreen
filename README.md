# MyScreen

Polished screenshots and screen recordings for macOS, for showing new features to stakeholders.

- **Capture bar** in native Liquid Glass (macOS 26+): pick the entire screen, a window (hover and click), or an area (drag).
- **Screenshots** land in an editor. Out of the box you get the plain capture; switch on **Background** for a backdrop (gradients, mesh gradients, a solid color, your desktop picture, or the capture itself blurred), padding, rounded corners, a soft shadow, and optionally a macOS-style **window frame** with traffic lights.
- **Crop** (C) by dragging over the part to keep (Reset in the inspector), and **zoom** the view with a pinch or ⌘+ / ⌘− / ⌘0.
- **Annotate** from the tools in the window toolbar: Rectangle (R; outline, filled or highlighter), Circle (O), Arrow (A), Text (T; click and type, with a halo so it reads anywhere), numbered Steps (N; click to drop 1, 2, 3…, they renumber when one goes), Redact (B; pixelate or blur, destroyed in the exported pixels, not just covered) and Spotlight (S; dims everything else). Drag to draw or click for a default size; select to move, resize by the handles, nudge with the arrow keys, ⌫ to delete. Color, width and style in the inspector; your last choice is used for the next one. **Undo/redo** (⌘Z / ⇧⌘Z) covers marks, crop and look.
- **Get it out**: Copy (⌘C), Export as PNG, JPEG or HEIC, or drag the image into another app from the toolbar's handle, by ⌥-dragging the canvas, or straight from the floating thumbnail after a capture.
- **Recordings** hide the real cursor and redraw a smoothed one that fades out when idle. The camera **zooms toward your clicks** and, while you type, **toward the text caret**, looking ahead so it lands as the click happens, without swinging. Click ripples, subtle **motion blur** on camera moves, a glass **keystroke** pill for shortcuts (never typed text or passwords), **microphone and system audio**, and an optional **webcam** bubble in the corner of your choice. The recording controls sit at the bottom right and never end up in the video.
- **Video timeline** under the player: filmstrip, ruler and a red playhead to scrub (Space plays, J/K/L shuttle, ←/→ step a frame, pinch or ⌘+ / ⌘− / ⌘0 to zoom the timeline).
  - **Trim** by dragging the ends of the clip; **split** at the playhead with S or ⌘B, select a piece and press ⌫ to cut it out (the rest closes up).
  - **Zoom segments** sit on their own track as pills, starting from the automatic ones: drag to move, drag the ends to resize, double-click empty track (or Z) to add, ⌫ to delete. Per zoom: amount and focus (Auto follows clicks and the caret, Pick Point holds a spot you click on the video). Reset to Auto in the inspector.
  - **Speed-ups** get their own track. **Speed up idle moments** finds stretches without clicks, typing or movement (you set how long counts as idle and the default speed). Drag a speed-up to move it or drag its ends to resize it. Double-click the track (or press F) to add one, and ⌫ deletes the selected one. Each one has its own speed, from 1.5× to 16×. Sped-up stretches show hatched on the clip, and above 2× their sound fades out.
  - Everything is undoable (⌘Z) and saved with the recording, so it reopens as you left it.
- **Export** a recording as MP4 (1080p, 1440p, 4K, with its sound) or as an animated **GIF** (640–1280 px, 10–20 fps). **Copy** (⌘C) renders a temporary MP4 or GIF (pick in the Copy button's menu) and puts the file on the clipboard, ready to paste into Slack, Mail or Finder.
- Native SwiftUI interface: System Settings-style Settings, a Preview-style editor with toolbar tools and an inspector, Liquid Glass capture bar and HUD.

Press **⇧⌘6** anywhere to open the capture bar, or to stop a recording. In Settings (⌘,) you can record any shortcut, add direct ones (screenshot an area, window or the screen; record an area or the screen), and set launch at login, the countdown, and what happens after a screenshot (open the editor, copy, or save). **Save as Default** in the editor makes the current look the starting point for new captures. Raw recordings go to `~/Movies/MyScreen` (also changeable in Settings), each with a `.myscreen.json` cursor track, so you can reopen them and restyle later.

## Agents (MCP)

AI agents can edit your recordings through MCP. Turn on **Settings › Agents › Allow agents to edit recordings**. The pane shows the command and setup snippets for Claude Code, Claude Desktop, Cursor and OpenCode. For example:

```sh
claude mcp add myscreen -- /Applications/MyScreen.app/Contents/MacOS/MyScreen --mcp
```

The tools: `list_recordings`, `get_recording` (the edits, plus what happens in the recording: clicks, typing with the typed text, idle stretches), `render_frames` (styled frames of the edited video, so the agent can look at its work), `trim`, `cut` / `restore`, zoom segments (`set_zooms`, `add_zoom`, `update_zoom`, `delete_zoom`, `reset_zooms`), speed-ups (`set_speedups`, `add_speedup`, `update_speedup`, `delete_speedup`, `reset_speedups`, `idle_speedup`), `undo` / `redo` and `export` (MP4 or GIF). They go through the editor's own model, so edits are checked, undoable and saved to the sidecar, just like yours. All times are seconds into the raw recording.

**Live editing**: while MyScreen runs, `--mcp` connects to it (over a socket only you can open, in `~/Library/Application Support/MyScreen`), and the agent edits in the editor window: it opens the recording, and each change selects what changed, moves the playhead there and says what it did. ⌘Z undoes it like your own edits. Extra tools: `list_open`, `open_recording`, `seek`, `play`, `pause`. If MyScreen isn't running, the command starts it in the background. If it quits, the agent carries on headless.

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
MYSCREEN_AGENT=1 ./build/myscreen --mcp      # the MCP server on stdio, with agent control on
```

`MS_SETTINGS_PANE=agents` makes `--selftest` capture that Settings pane. `MYSCREEN_AGENT_SOCKET=path` moves the live socket, so you can try a dev build next to the installed app.

`MS_WINDOW_TEST=1` makes `--selftest` screenshot the frontmost window the way the picker does; it needs Screen Recording, so run it through the app: `open -W -n --env MS_WINDOW_TEST=1 ~/Applications/MyScreen.app --args --selftest /tmp/ms`.

`--selftest` alone needs no permissions. It writes `still.png`, `export.mp4`, extracted frames, real captures of the Settings and editor windows, and marked-up exports (`marked.png/.jpg/.heic` with every annotation tool, `bg-*.png` with the other backdrops), so you can check changes by eye. It also edits a recording with a cut and a sped-up stretch and checks the composition, `timeline.mp4` (with audio) and `timeline.gif` durations and frame counts, drives the video editor (split, cut, undo, persistence) and captures it as `window-timeline.png`.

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
| Editor | `ui/Editor.swift`, `ui/Marks.swift`, `ui/Share.swift` | Canvas with live vector marks, toolbar tools, inspector, undo, PNG/JPEG/HEIC export, drag out |
| Video editor | `ui/VideoEditor.swift`, `ui/Timeline.swift`, `ui/VideoEffects.swift` | Edits (trims, cuts, speed-ups, zoom segments) saved in the sidecar, the timeline, effects, MP4/GIF export and copy |
| Capture | `mac/capture.m` | Window/area picker, ScreenCaptureKit screenshots and `SCRecordingOutput` recording (screen, system audio, mic, webcam), cursor and keystroke tracking |
| Rendering | `mac/render.m`, `mac/engine.m`, `mac/still.m`, `mac/effects.m` | One Core Image pipeline, used for preview (`AVVideoCompositing`) and export; backdrops, window frame and redaction; cursor fade, motion blur, keystroke pill and webcam bubble. `MSEditedMovie` turns the kept pieces and their speeds into one composition (every audio track, the webcam aligned); the compositor maps its time back to the recording's. GIFs get one movie-wide palette and only the changed rectangle per frame |
| Prefs, shortcuts | `mac/prefs.m`, `mac/shortcut.m` | Preferences, global hotkeys, shortcut storage |

Blood calls into `ms_app_run`. The native side calls back into the Blood exports on the main thread only. The compositor reads a precomputed frame track, so Blood code never runs on AVFoundation's render threads.
