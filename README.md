<div align="center">

<img src="docs/assets/icon.png" width="120" height="120" alt="Laochen Studio" />

# Laochen Studio

**Native macOS 15+ screen recorder and timeline editor built equally for humans and AI agents.**

English · [简体中文](README.zh-CN.md)

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](#quick-start)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](#quick-start)
[![Metal](https://img.shields.io/badge/Renderer-Metal-5E5CE6?style=flat-square)](#architecture)
[![AI-Native CLI](https://img.shields.io/badge/Interface-AI--Native%20CLI-007AFF?style=flat-square)](#ai-native-workflow)

<br />

<img src="docs/assets/editor-3d.jpg" width="880" alt="Laochen Studio 3D Motion Editor" />

<sub>Real-time Metal stage, non-overlapping 3D Motion segments, automatic click-driven zooms, and interactive spatial framing.</sub>

</div>

---

## Why Laochen Studio

Most screen recorders are built only for mouse-driven timelines—or wrap cloud AI around brittle exports. **Laochen Studio** stores every recording as a clean, self-contained `.laochen` package and exposes the exact same in-process editor to both the native SwiftUI/AppKit interface and the `laochen` CLI over a local Unix socket.

- **Zero API keys, zero built-in models.** Your existing coding agent (Claude Code, Codex, Antigravity) brings the intelligence; Laochen Studio provides raw tracks, a lossless source-to-timeline time map, atomic undoable batch edits, and `render --frame` visual inspection.
- **Equal first-class clients.** Edits made by an agent via `laochen` appear live in the open canvas and share the exact same `⌘Z` undo stack and named checkpoints as manual timeline drags.

---

## Capabilities

<table>
<tr>
<td width="50%" valign="top">

### Capture & Tracks
- **Flexible targeting**: Record a full display, a window via front-to-back Z-order hover overlay, or an arbitrary screen area.
- **Floating capsule HUD**: Single-capsule recorder with an expandable live webcam preview drawer and remembered device preferences.
- **Isolated source tracks**: Captures `screen.mov` (with system cursor hidden), `mic.wav`, `system.wav`, `camera.mov`, and privacy-safe `cursor.jsonl` (clicks, scrolls, key modifiers—never typed characters).

</td>
<td width="50%" valign="top">

### Auto-Zoom & Vector Cursor
- **Smart activity zooming**: Automatically clusters clicks and typing bursts into smooth, critically damped spring camera moves on stop—with one-click regenerate.
- **Auto-follow or manual framing**: Switch any segment between cursor auto-follow and manual framing via the interactive `ZoomFocusPreview` or stage box.
- **High-DPI cursor & idle speed-up**: Vector-redrawn pointer with smoothing and click ripples/pulses, plus automatic idle-stretch compression (`8×` or ripple-cut).

</td>
</tr>
<tr>
<td width="50%" valign="top">

### 3D Motion Segments
- **Segment-based 3D transforms**: Non-overlapping 3D Motion segments anchored to source time (not isolated keyframes), with smooth spring/eased entry and exit.
- **Adjacent-segment blending**: Closely spaced 3D segments blend smoothly pose-to-pose without snapping flat in between.
- **Full spatial control**: Independent card scale (multiplicative with active zoom), X/Y/Z rotation, perspective, and X/Y plane offset—previewed and dragged directly on `TiltStagePreview`.

</td>
<td width="50%" valign="top">

### Webcam & Styling
- **Dynamic webcam track**: Switch between rounded Picture-in-Picture, full-screen (`full`), and `hidden` segments along the timeline.
- **Polished PiP look**: Subtle glass border, automatic shrink-on-zoom, mirroring, adjustable roundness, per-aspect placement, and real-frame `CameraFocusPreview` crop targeting.
- **Wallpapers & remembered defaults**: Bundled and macOS desktop wallpapers, solid/gradient backdrops, padding, corner radius, and shadow—remembered automatically for future recordings.

</td>
</tr>
<tr>
<td width="50%" valign="top">

### Project Library & AI Organization
- **Logical project grouping**: Toggle between **By Project** (`按项目`) and **By Date** (`按时间`) views with instant filter capsules, search, and non-destructive group rename/dissolve.
- **One-click AI Organize**: Copy a ready-to-run prompt for Claude Code, Codex, or OpenCode straight from the library toolbar.
- **Host-safe library ops**: Rename, duplicate (APFS clone), group, and trash packages safely through the host without breaking open sessions.

</td>
<td width="50%" valign="top">

### Multi-Aspect Metal Export
- **One-pass multi-aspect rendering**: Export `source` (`原比例`), `16:9`, `4:3`, `1:1`, `3:4`, and `9:16` in a single job (`demo-4x3.mp4`, `demo-3x4.mp4`, etc.).
- **Single deterministic Metal pipeline**: Preview, `render --frame`, and export share one Metal renderer with OKLab gradients, linear-light compositing, and sub-frame motion blur.
- **Hardware encoding & audio mix**: VideoToolbox H.264/HEVC up to 4K 120 fps, pitch-preserved audio stretching, custom filenames, and remembered output directory.

</td>
</tr>
</table>

---

## Project Library & AI Organization

<div align="center">
<img src="docs/assets/library.jpg" width="840" alt="Laochen Studio Project Library" />
</div>

Organize dozens of screen recordings into clean series without moving `.laochen` folders on disk. Logical `group` metadata lives in `project.json`, keeping file paths, open editor sessions, and recent history intact—whether managed via the **By Project** (`按项目`) UI or scripted by an agent:

```sh
laochen project list --json                                # inspect library & group summary
laochen project group set "Tutorials" --project P --json   # assign logical group
laochen project list --group "Tutorials" --json            # filter by group (or __ungrouped__)
laochen project group rename "Old" "New" --json            # batch rename across the library
```

---

## Architecture

Every edit—GUI drag, Inspector slider, Assistant prompt, or CLI batch—flows through the running `LaochenStudio.app` host session over a local Unix socket (`~/Library/Application Support/LaochenStudio/laochen.sock`).

```mermaid
flowchart LR
    Human["Human (SwiftUI / AppKit GUI)"] --> Host
    Agent["AI Agent (laochen CLI + SKILL.md)"] -->|"Unix Socket JSON IPC"| Host

    subgraph Host["LaochenStudio.app Host Process"]
        direction TB
        Session["ProjectSession (Validation · Undo · Checkpoints)"]
        Core["LaochenCore (Model · TimeMap · AutoZoom · Idle)"]
        Capture["LaochenCapture (ScreenCaptureKit · Camera · Cursor)"]
        Render["LaochenRender (Metal Compositor · Export)"]
        Session --- Core
        Session --- Capture
        Session --- Render
    end

    Host -->|"Read / Write"| Pkg[".laochen Package (project.json + raw tracks)"]
    Render -->|"VideoToolbox + AAC"| MP4["Multi-Aspect MP4s (source · 16:9 · 3:4 · 9:16 ...)"]
```

- **Bundled Agent Skill**: [Resources/Skill/SKILL.md](Resources/Skill/SKILL.md) teaches agents how to inspect tracks, create safety checkpoints, apply atomic rough cuts, and visually verify edits via `laochen render --frame`.
- **In-App Assistant**: The toolbar **Assistant** (`助手`) panel snapshots a checkpoint before running or handing off prompts to **Claude Code**, **Codex**, or **Antigravity** (`LAOCHEN_PROJECT` and `LAOCHEN_AUTHOR=agent` wired automatically).

---

## AI-Native Workflow

Because `laochen` starts `LaochenStudio.app` in the background on first use (`--background`), macOS permissions only need to be granted once to the app bundle.

```sh
# 1. Record a window with mic, system audio, and webcam
laochen record start --window "My App" --mic --system-audio --camera --json
# ... interact with the app ...
laochen record stop --json                              # writes project.json + auto-zooms

# 2. Protect state & inspect raw source tracks
laochen checkpoint create "before rough cut" --json
laochen project tracks --json                           # paths to screen.mov, mic.wav, cursor.jsonl
laochen timemap to-timeline 12.0 19.5 --json            # map source timestamps to timeline

# 3. Apply atomic rough cuts, 3D motion, webcam PiP, and styling
laochen edit idle --mode speed-up --json                # compress cursor-idle stretches (8x)
laochen apply edits.json --dry-run --json               # validate batch cuts/speeds first
laochen apply edits.json --json                         # apply as one undoable step
laochen tilt add 3.5 8.0 --rotate-x 10 --rotate-y -14 --scale 0.88 --source --json
laochen camera set --border --shrink-on-zoom --roundness 0.34 --json
laochen style wallpaper current --json

# 4. Visually verify & export multiple aspects in one pass
laochen render --frame 6.5 --out /tmp/check.png --json
laochen export --out demo.mp4 --codec hevc --aspect 16:9,3:4 --resolution 1080p --fps 60
```

---

## Quick Start

**Requirements:** macOS 15 or later, Xcode / Swift 6 toolchain.

```sh
# Build and run all 5 test suites (Core, IPC, Capture, Render, Studio)
swift build && swift test

# Assemble build/LaochenStudio.app and build/laochen CLI
scripts/build-app.sh

# Import an existing video or launch the app
build/laochen project new Demo --from-video clip.mov --json
build/laochen zoom add 5 8 --at 0.4,0.3 --scale 2 --source --json
open build/LaochenStudio.app
```

> [!TIP]
> Check `build/laochen --help` or `build/laochen <subcommand> --help` for the complete flag reference. Run `build/laochen app status` to inspect the background host or `build/laochen app quit` to stop it.

---

<details>
<summary><strong>macOS Recording Permissions & Code Signing</strong></summary>

Recording runs inside `LaochenStudio.app`, so macOS TCC permissions apply to that bundle (check status without prompting via `laochen record permissions`):

- **Screen & System Audio Recording** — required for display/window/area capture and `--system-audio`
- **Microphone** — required for `--mic`
- **Camera** — required for `--camera` and live HUD preview
- **Input Monitoring / Accessibility** — optional, enables key-modifier capture in `cursor.jsonl` (mouse and clicks work without it)

After granting permissions, run `laochen app quit` once so they take effect. `scripts/build-app.sh` automatically selects a valid **Apple Development** (or **Developer ID Application**) identity from your keychain so TCC grants survive rebuilds; an ad-hoc signature causes macOS to re-prompt after each rebuild.

</details>

<details>
<summary><strong>Repository Layout</strong></summary>

```text
laochen-studio/
├── Package.swift
├── Sources/
│   ├── LaochenCore/        # Project model, time map, edit ops, validation, undo, library & pure algorithms
│   ├── LaochenCapture/     # ScreenCaptureKit, audio/webcam writers, cursor event tap, permissions
│   ├── LaochenRender/      # Pure FrameComposer, Spring CameraPath, TiltTrack, Metal renderer & exporter
│   ├── LaochenIPC/         # Codable newline-delimited JSON protocol over Unix socket
│   ├── LaochenStudioKit/   # Host session, IPC router, SwiftUI/AppKit editor, library & HUD
│   ├── LaochenStudio/      # App executable entry point
│   └── laochen/            # Thin CLI client (swift-argument-parser)
├── Tests/                  # Core, IPC, Capture, Render, and Studio test targets
├── Resources/
│   ├── AppIcon/            # Icon Composer asset & fallback AppIcon.icns
│   ├── Skill/              # Bundled laochen-studio Agent Skill (SKILL.md)
│   └── Wallpapers/         # Bundled studio wallpapers copied into the app bundle
└── scripts/                # build-app.sh, make-icon.sh, m3-samples.sh, m4-snapshots.sh, perf scripts
```

</details>

## Documentation & License

- [PRD.md](PRD.md) — product requirements, `.laochen` package format, architecture, and implementation notes.
- [Resources/Skill/SKILL.md](Resources/Skill/SKILL.md) — full AI agent editing skill and `laochen apply` op reference.
- **License:** No license has been chosen yet.
