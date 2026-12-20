# laochen-studio

A macOS screen recorder and editor, built so that people and AI agents can both use it fully.

Record a screen, a window or an area. Edit it with automatic zooms, cursor smoothing, a 3D tilt of the screen card and backgrounds. Export it. Anything you can do in the app, an agent can do through the `laochen` CLI.

See [PRD.md](PRD.md) for requirements and architecture.

## Features

- Record a display, window or area (with visual hover-to-pick window/display overlays and a floating live camera preview drawer), with mic, system audio and webcam as separate tracks.
- Auto-zoom generated from clicks and typing, editable afterwards (auto-follow or manual framing, plus one-click `重新生成缩放`).
- Cursor hidden during capture and redrawn in high resolution, with smoothing, size and click effects.
- Idle compression, because agents (and people) pause.
- 3D tilt of the screen card with perspective, shadow and keyframes.
- Webcam as a movable small window (with optional glass border and shrink-on-zoom) or full picture, switchable along the timeline, with a real-frame focus preview.
- Bundled and Mac wallpapers, solid/gradient backgrounds, padding, rounded corners, shadow.
- Timeline editor (Simplified Chinese UI): cut, split (`S`), ripple-trim (`Q`/`W`), speed.
- Full CLI with JSON output, batch edits, shared undo and named checkpoints.
- In-app assistant panel that hands requests to a local agent you already have (Claude Code, Codex or Antigravity). No API keys, no accounts.
- Export to MP4 (H.264 or HEVC) matching the source (`source` / `原比例`) or in 16:9, 4:3, 1:1, 3:4 or 9:16, several aspects in one export, with custom filename and remembered output folder.

laochen does not include transcription or AI models. The agent does the thinking. laochen gives it clean source files, a source-to-timeline time map, and `render --frame` to check its own work.

## For humans

Open `LaochenStudio.app`, record, and edit on the timeline. Zooms are placed for you when recording stops. If you ask the assistant panel for an edit, you can watch it happen live, press Cmd+Z to undo any step, or restore a named checkpoint.

## For agents

The agent operates the Mac with its own computer-use ability. laochen only records and edits. Read `laochen --help`.

Example session:

```sh
laochen record start --window "My App" --mic --system-audio --json
# ... agent uses the app through computer use ...
laochen record stop --json                      # auto-zoom is generated
laochen checkpoint create "before cleanup" --json
laochen project tracks --json                   # file paths: screen, mic, system, cursor
# agent transcribes mic.wav itself, finds a dead section at source 12.0-19.5
laochen timemap to-timeline 12.0 19.5 --json
laochen edit idle --mode speed-up --json
laochen apply edits.json --json                 # one atomic, undoable step
laochen render --frame 8.0 --out check.png      # look at the result
laochen export --out demo.mp4 --codec hevc --aspect 4:3,3:4
```

The CLI sends every command to the running app (it starts it in the background if needed), so the macOS screen-recording permission only has to be granted to the app. Agents may read project files directly but must write only through the CLI.

## Build and try it

```sh
swift build && swift test        # or: make build test
scripts/build-app.sh             # or: make app; builds build/LaochenStudio.app and build/laochen
cd /tmp && /path/to/build/laochen project new Demo --from-video clip.mov
/path/to/build/laochen zoom add 5 8 --at 0.4,0.3 --scale 2 --json
```

`laochen` starts `LaochenStudio.app` (found next to it) in the background on first use. `laochen app status|quit` controls it.

### Recording permissions

Recording runs inside `LaochenStudio.app`, so macOS permissions go to that app (path shown by `laochen record permissions`): Screen & System Audio Recording (required), Microphone (for `--mic`), Camera (for `--camera`), and Input Monitoring or Accessibility (for key events; without them clicks and mouse still work). After granting, run `laochen app quit` once so the grant applies. `scripts/build-app.sh` signs with a working Apple Development identity when the keychain has one, so the grants survive rebuilds; with an ad-hoc signature macOS asks again after every rebuild.

## Requirements

- macOS 15 or later.

## Repository layout

```
laochen-studio/
  Package.swift
  Sources/LaochenCore/       project model, time map, edit ops, undo, package I/O
  Sources/LaochenCapture/    screen, audio, camera and cursor recording
  Sources/LaochenRender/     Metal renderer and export
  Sources/LaochenIPC/        socket protocol, client and server
  Sources/LaochenStudioKit/  the app: host and GUI
  Sources/LaochenStudio/     app entry point
  Sources/laochen/           the CLI (thin client to the host)
  Tests/
  Resources/
    AppIcon/                 Icon Composer app icon and fallback AppIcon.icns
    Wallpapers/              bundled wallpapers copied into the app bundle
  scripts/build-app.sh       assembles build/LaochenStudio.app
```

Project files are packages named `Name.laochen/` (see the PRD for the contents).

## Documentation

- [PRD.md](PRD.md): requirements, architecture, CLI overview, project format and implementation notes.

## License

No license has been chosen yet.
