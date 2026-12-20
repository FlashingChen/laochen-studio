<div align="center">

<img src="docs/assets/icon.png" width="112" height="112" alt="Laochen Studio" />

# Laochen Studio

**Open-source macOS screen recording and automated demo infrastructure for humans and AI agents.**

English · [简体中文](README.zh-CN.md)

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](#quick-start)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](#quick-start)
[![Metal](https://img.shields.io/badge/Renderer-Metal-5E5CE6?style=flat-square)](#architecture)
[![v0.6.0](https://img.shields.io/badge/v0.6.0-6.8%20MB%20DMG-34C759?style=flat-square)](#quick-start)
[![MIT License](https://img.shields.io/badge/License-MIT-007AFF?style=flat-square)](LICENSE)

<br />

<img src="docs/assets/laochen-act-demo.gif" width="880" alt="Laochen Studio automated demo recorded with laochen act and exported via native Metal GIF" />

<sub>15-second demo driven end to end by <code>laochen act</code> (cursor, typing, scrolling), auto-zoomed, and exported directly to GIF via native Metal — zero manual intervention, no ffmpeg.</sub>

</div>

---

**Highlights in v0.6.0**

- **UV-space dynamic privacy masks (Track 4):** Frosted blur (default) or mosaic with 0.22 s fade-in/out and keyframe tracking (`--end-rect` / `--keyframes` + canvas keyframes). Applied before zoom and 3D tilt so redactions never drift, across `clean`, `cursor`, and `composed` layers.
- **Guarded AI screen control (`laochen act`):** Estimates total runtime up front and opens a top-right approval HUD (`sharingType = .none`, excluded from capture; mouse-click only, Return won't confirm; 60 s auto-cancel). Turns into a countdown bar with `Esc` abort within 50 ms, plus `--window` relative coordinates and 24 pt drift abort.
- **Tiny native macOS footprint:** Built with Swift 6 + Metal + hardware HEVC — the `v0.6.0` arm64 release is **~6.8 MB DMG / 6.1 MB ZIP**, no Electron. Native Metal GIF export runs in both the **GUI Export Sheet** and **async CLI** with progress/cancel, and exports replace existing files atomically via a temp file.
- **One-click CLI install:** After launching the app, install `laochen` straight from **`Laochen Studio → 安装命令行工具 (laochen)…`**.

---

## Why This Exists

Recording a clean product demo after shipping a feature is repetitive. Most macOS recorders are built strictly for manual mouse editing, or wrap closed cloud models around fragile exports.

**Laochen Studio** is an open, local-first recording and editing host designed around an open Agent protocol. There are no built-in LLMs and no API keys. Bring your existing coding agent — **Claude Code**, **Codex**, **Antigravity**, or **Orca** — and drive the exact same in-process session that the native SwiftUI/AppKit UI uses.

---

## What Makes It Different

### 1. `laochen act` — Human-Like AI Demo Director
Any agent can script and record a product demo in one shot with **zero LLM thinking pauses** between actions. `laochen act` runs inside `LaochenStudio.app` using macOS Accessibility (`AXIsProcessTrusted()`) and posts real `CGEvent`s along quadratic Bézier paths with Fitts-law velocity, quintic ease-in-out timing, hover pauses, natural WPM typing, and smooth pixel scrolling. `CursorRecorder` captures the motion live so `AutoZoom` and click ripples work automatically.

```sh
# Read permissions and global window bounds [x, y, width, height]
laochen record permissions --json
laochen record list-targets --json

# Record a target window, play one continuous script, and stop
laochen record start --window "Feature Flags" --group "Demo" --fps 60 --codec hevc --json
laochen act run - --json <<'EOF'
{
  "steps": [
    { "action": "move", "x": 320, "y": 240, "duration": 0.45, "arc": 0.14 },
    { "action": "click", "x": 560, "y": 290, "hoverPause": 0.18, "afterPause": 0.25 },
    { "action": "type", "text": "ship laochen act demo", "wpm": 72 },
    { "action": "key", "key": "return", "afterPause": 0.8 },
    { "action": "scroll", "x": 640, "y": 520, "dy": -380, "duration": 0.6 },
    { "action": "wait", "seconds": 0.8 }
  ]
}
EOF
laochen record stop --json
```

Supported `act` actions: `move`, `click`, `doubleClick`, `rightClick`, `drag`, `scroll`, `type`, `key`, `wait` (single-step subcommands like `laochen act click` and `laochen act scroll` are also available). Pass `--window` to use window-relative coordinates with automatic 24 pt drift abort; every run shows a non-captured top-right approval HUD (mouse click to allow, 60 s auto-cancel, `Esc` aborts within 50 ms).

### 2. Native Metal GIF Export & Layered Visual Inspection
Generate animated GIFs directly from the same deterministic Metal renderer used by live preview and MP4 export — no `ffmpeg` pipeline required. Agents can inspect an entire timeline or extract clean screenshots in a single call.

```sh
# One-shot full project snapshot & deduplicated interaction moments
laochen project dump --json
laochen project moments --kind click --json

# Contact sheet of evenly spaced frames, range scan, or clean full-res frame
laochen render --frames auto --out /tmp/grid.jpg --json
laochen render --from 0 --to 18 --every 3 --layer clean --out /tmp/sheet.jpg --json
laochen render --frame 6.5 --source --layer cursor --width 1280 --out /tmp/check.png --json

# Export native Metal GIF (width 160-1920, fps 1-30, single aspect; supports --no-wait / status / cancel)
laochen export --format gif --range 0 18 --fps 12 --width 900 --layer composed --out /tmp/demo.gif --json
```

Render layers (`--layer`): `composed` (full output with backdrop, zoom, tilt, webcam, cursor), `cursor` (clean screen + vector cursor & click ripples), and `clean` (raw screen frame). Privacy masks apply to all three layers.

### 3. Single Write Path over Unix Socket IPC (56 Methods)
Every edit — GUI drag, Inspector control, Assistant prompt, or CLI call — flows through `LaochenStudio.app` over a local Unix socket (`~/Library/Application Support/LaochenStudio/laochen.sock`). Humans and agents are equal clients sharing one `⌘Z` undo stack (`LAOCHEN_AUTHOR=user|agent|cli`), named checkpoints, and atomic batch edits via `laochen apply -` (stdin JSON, with `--dry-run` validation).

### 4. Bidirectional Source-to-Timeline `TimeMap`
Zoom segments, 3D tilt segments, camera segments, and recorded events live in **source time**. When an agent cuts or speeds up clips from raw tracks (`screen.mov`, `mic.wav`, `system.wav`, `cursor.jsonl`), `timemap` converts cleanly between source time and timeline time without drifting edits:

```sh
laochen timemap segments --json
laochen timemap to-timeline 12.0 19.5 --json
laochen timemap to-source 6.5 --json
```

---

## Standard Recording & Editing Features

Everything else you expect from a native macOS recorder stays out of the way and works from both the GUI and CLI:

- **Capture targets & tracks**: Display, window (front-to-back hover picker), or area capture; single-capsule HUD with live camera drawer; isolated `screen.mov`, `mic.wav`, `system.wav`, `camera.mov`, and privacy-safe `cursor.jsonl` (modifiers only, never typed characters).
- **Auto-zoom, cursor & idle compression**: Click/typing activity clusters into critically damped spring camera moves (auto-follow or manual framing); vector cursor redraw with click ripples/pulses; automatic idle speed-up (`8×`) or cut via `laochen edit idle`.
- **3D tilt segments**: Non-overlapping source-time 3D motion segments (`rotateX/Y/Z`, perspective, scale, X/Y offset) with adjacent-segment blending.
- **Webcam & styling**: Rounded PiP, `full`, and `hidden` camera segments with border and shrink-on-zoom; solid, OKLab gradient, bundled, or macOS desktop wallpapers with remembered defaults.
- **UV-space privacy masks (Track 4)**: Blur (default) or mosaic redactions with 0.22 s smooth fade-in/out and dynamic keyframes (`--end-rect` / `--keyframes` or canvas editing); rendered before zoom and 3D tilt across `clean`, `cursor`, and `composed` layers so API keys, IPs, and emails never leak.
- **Multi-aspect hardware export**: One `export.start` job renders `source`, `16:9`, `4:3`, `1:1`, `3:4`, and `9:16` via VideoToolbox H.264/HEVC up to 4K 120 fps (or native Metal GIF from the GUI and async CLI), with pitch-preserved audio stretching up to `2×` and atomic temp-file replacement so failed or cancelled runs never delete existing files.
- **Logical project library**: Group, rename, duplicate (APFS clone), and trash `.laochen` packages via UI or `laochen project batch` without moving files on disk.

<div align="center">
<img src="docs/assets/editor-3d.jpg" width="820" alt="Laochen Studio editor and Metal stage" />
<br />
<sub>Real-time Metal stage with click-driven zoom and 3D tilt segments.</sub>
<br /><br />
<img src="docs/assets/library.jpg" width="820" alt="Laochen Studio project library" />
</div>

---

## Architecture

```mermaid
flowchart LR
    Human["Human (SwiftUI / AppKit UI)"] --> Host
    Agent["AI Agent (Claude Code · Codex · Antigravity · Orca)"] -->|"Unix Socket JSON IPC (56 methods)"| Host

    subgraph Host["LaochenStudio.app Host Process"]
        direction TB
        Session["ProjectSession (Validation · Undo · Checkpoints)"]
        Core["LaochenCore (Model · TimeMap · HumanMotion · AutoZoom · Idle)"]
        Capture["LaochenCapture (ScreenCaptureKit · ActionRunner · Cursor)"]
        Render["LaochenRender (Metal Compositor · GifExporter · VideoToolbox)"]
        Session --- Core
        Session --- Capture
        Session --- Render
    end

    Host -->|"Read / Write"| Pkg[".laochen Package (project.json + raw tracks)"]
    Render -->|"Export"| Out["4K MP4 (multi-aspect) · Native Metal GIF"]
```

- **Agent Skill**: [Resources/Skill/SKILL.md](Resources/Skill/SKILL.md) documents the editing workflow, `laochen act`, and full `laochen apply` op schema.
- **In-App Assistant**: Creates a safety checkpoint before running headless coding agents with `LAOCHEN_PROJECT` and `LAOCHEN_AUTHOR=agent`.

---

## Quick Start

**Requirements:** macOS 15+, Xcode / Swift 6 toolchain (or download the prebuilt DMG/ZIP from Releases).

**Prebuilt Release:** The `v0.6.0` arm64 release is **~6.8 MB DMG / 6.1 MB ZIP**. GitHub Release builds are ad-hoc signed and not Apple-notarized yet. On first launch, if Gatekeeper warns that the app can't be verified or is damaged, clear quarantine once (or click **Open Anyway** in System Settings → Privacy & Security):

```sh
xattr -cr /Applications/LaochenStudio.app
```

**Install the `laochen` CLI (recommended):** Launch `LaochenStudio.app` and choose **`Laochen Studio → 安装命令行工具 (laochen)…`** from the menu bar to link the CLI automatically. Manual fallback:

```sh
ln -sf /Applications/laochen /usr/local/bin/laochen   # or /opt/homebrew/bin/laochen
```

**Build from source:**

```sh
# Build and run all 5 test suites (Core, IPC, Capture, Render, Studio)
swift build && swift test

# Assemble build/LaochenStudio.app and build/laochen CLI
scripts/build-app.sh

# Check permissions (no prompt)
build/laochen record permissions --json

# Or import an existing video and export a clip
build/laochen project new Demo --from-video clip.mov --json
build/laochen zoom add 5 8 --at 0.4,0.3 --scale 2 --source --json
build/laochen export --out /tmp/demo.mp4 --codec hevc --aspect 16:9 --resolution 4k --fps 60 --json
```

<details>
<summary><strong>macOS Permissions & Known Constraints</strong></summary>

Recording and `laochen act` run inside `LaochenStudio.app`, so TCC grants belong to the app bundle:

- **Screen & System Audio Recording** — display, window, area capture, and `--system-audio`
- **Accessibility** — required for `laochen act` (`CGEvent` posting) and key-modifier capture in `cursor.jsonl`
- **Microphone / Camera** — only needed for `--mic` / `--camera`
- **Input Monitoring** — optional alternative to Accessibility for passive key-modifier logging

After granting permissions, run `build/laochen app quit` once so they take effect. `scripts/build-app.sh` picks a valid **Apple Development** or **Developer ID Application** identity from your keychain so grants survive rebuilds (ad-hoc fallback causes re-prompts on every rebuild).

Current limitations to know before automating:
- `GifExporter` currently uses ImageIO's default GIF palette quantization, so subtle gradients can band compared to the 4K HEVC MP4 export.
- When running `laochen act` without `--window`, coordinates are global screen points (read window bounds from `record list-targets --json`) and there is no drift check.

</details>

<details>
<summary><strong>Repository Layout</strong></summary>

```text
laochen-studio/
├── Package.swift
├── LICENSE
├── Sources/
│   ├── LaochenCore/        # Project model, TimeMap, HumanMotion, AutoZoom, Idle, edit ops, library
│   ├── LaochenCapture/     # ScreenCaptureKit, ActionRunner, webcam/audio writers, cursor tap, TCC
│   ├── LaochenRender/      # Pure FrameComposer, CameraPath, TiltTrack, Metal renderer, GifExporter
│   ├── LaochenIPC/         # Codable newline-delimited JSON protocol over Unix socket
│   ├── LaochenStudioKit/   # Host session, IPC router (56 methods), SwiftUI/AppKit UI & HUD
│   ├── LaochenStudio/      # App entry point
│   └── laochen/            # Thin CLI client (swift-argument-parser)
├── Tests/                  # Core, IPC, Capture, Render, Studio test suites
├── Resources/
│   ├── AppIcon/            # Icon Composer asset & fallback AppIcon.icns
│   ├── Skill/              # Bundled Agent Skill (SKILL.md)
│   └── Wallpapers/         # Bundled studio wallpapers
└── scripts/                # build-app.sh, make-icon.sh, sample & snapshot scripts
```

</details>

## Docs & License

- [PRD.md](PRD.md) — product requirements, `.laochen` format, and implementation notes.
- [Resources/Skill/SKILL.md](Resources/Skill/SKILL.md) — full Agent Skill and `laochen apply` op reference.
- **License:** [MIT](LICENSE)
