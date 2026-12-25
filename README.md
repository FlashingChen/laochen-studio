<div align="center">

<img src="docs/assets/icon.png" width="112" height="112" alt="Laochen Studio" />

# Laochen Studio

**A free, open-source macOS screen recorder and Screen Studio alternative — under 7 MB, MIT licensed, with no subscriptions or export paywalls.**

<sub>Record your webcam and screen together, add scrolling-safe local privacy blur, then make AI rough cuts and multi-aspect exports on the same native timeline. Replace screen, camera, or audio tracks in a full take or just a time range.</sub>

[Website](https://studio.chenyuxia.com) · English · [简体中文](README.zh-CN.md)

[![Website](https://img.shields.io/badge/Website-studio.chenyuxia.com-111111?style=flat-square)](https://studio.chenyuxia.com)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](#quick-start)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](#quick-start)
[![Metal](https://img.shields.io/badge/Renderer-Metal-5E5CE6?style=flat-square)](#architecture)
[![v0.7.0](https://img.shields.io/badge/v0.7.0-7.0%20MB%20DMG-34C759?style=flat-square)](#quick-start)
[![MIT License](https://img.shields.io/badge/License-MIT-007AFF?style=flat-square)](LICENSE)

<br />

<img src="docs/assets/editor-3d.jpg" width="880" alt="Laochen Studio editor with webcam PiP, screen recording, 3D tilt, auto-zoom timeline, and interactive stage" />

<sub>Native Metal stage with webcam framing, spring-damped auto-zoom, 3D tilt, and a timeline you and your AI share directly.</sub>

</div>

---

## Core Highlights

### 1. One Native Timeline, Shared by You and Your AI
No built-in paid models and no API keys. Bring your existing AI (Claude Code, Codex, Antigravity, or Orca) to trim dead air, remove retakes, speed up idle waits, switch camera cuts, and organize your project library. Nothing is a black box: every edit lands directly on the native timeline with a shared `⌘Z` undo stack and safety checkpoints—tweak or revert anything anytime. Install the CLI in one click from **`Laochen Studio → 安装命令行工具 (laochen)…`**.

### 2. Replace Screen, Camera & Audio Tracks Without Re-Recording Everything
Replace a whole screen, camera, or audio track, or just the time slot that needs a new take. Fit-to-slot matches the replacement duration automatically. Replacing a screen track from another `.laochen` project brings along its own cursor track, so the pointer stays with the right take. Record your narration first and let AI fill in the software demo, or redo just the 20 seconds affected by a UI update.

### 3. Studio-Ready Camera Framing, Auto-Zoom & 3D Tilt
Switch smoothly between full-screen camera and rounded picture-in-picture, shrink out of the way automatically during zooms, and remember separate camera placement per aspect ratio. Spring-damped auto-zoom, vector cursor redraw, and subtle 3D tilt segments give walkthroughs polish on the first pass—drag them by hand on the stage, or let your AI arrange them to match your pacing.

### 4. Scrolling-Safe Local Privacy Blur
Cover API keys, emails, billing dashboards, or DMs with a soft frosted blur (default, with gentle fade-in/out) or mosaic. Masks follow scrolling and moving content, stay locked through zooms and 3D tilts, and render 100% locally—nothing leaves your Mac.

### 5. Under 7 MB, Multi-Aspect 4K & GIF, Zero Paywalls
No Electron, no ffmpeg. Export `16:9`, `4:3`, `3:4`, `9:16`, `1:1`, and `source`—up to 4K 60 fps MP4 or lightweight GIF—from a single recording. Cancelling or failing an export never deletes an existing file. Completely free and MIT licensed.

### 6. UI Changed? Click Allow and Let Your AI Re-Record the Demo
When a UI update would otherwise force ten retakes, your AI can drive and record a clean software demo on its own. A non-captured top-right approval prompt shows the estimated duration and waits for your click to allow; press `Esc` anytime to stop immediately.

<div align="center">
<img src="docs/assets/laochen-act-demo.gif" width="820" alt="Automated demo recorded with laochen act and exported via native Metal GIF" />
<br />
<sub>A 15-second demo driven by <code>laochen act</code> (cursor, typing, scrolling), auto-zoomed, and exported directly to GIF via native Metal—no ffmpeg.</sub>
</div>

---

## Recording & Editing Features

Everything else stays native, fast, and accessible from both the GUI and CLI:

- **Capture, webcam & replaceable tracks**: Display, window (front-to-back hover picker), or area capture; record your webcam and screen together; replace whole screen, camera, mic, or system audio tracks, or just a time range. Duration fits the slot automatically, and a screen take from another `.laochen` project keeps its separate cursor track. Raw media and privacy-safe `cursor.jsonl` (modifiers only, never typed characters) stay isolated.
- **Auto-zoom, cursor & idle compression**: Click/typing activity clusters into critically damped spring camera moves (auto-follow or manual framing); vector cursor redraw with click ripples/pulses; automatic idle speed-up (`8×`) or cut via `laochen edit idle`.
- **3D tilt segments**: Non-overlapping source-time 3D motion segments (`rotateX/Y/Z`, perspective, scale, X/Y offset) with adjacent-segment blending.
- **Webcam & styling**: Rounded PiP, `full`, and `hidden` camera segments with border and shrink-on-zoom; solid, OKLab gradient, bundled, or macOS desktop wallpapers with remembered defaults.
- **Privacy masks that stay put**: Blur (default) or mosaic redactions with smooth fade-in/out that can follow moving content; stays locked through zooms and 3D tilts across screenshots and exports (`--end-rect` / `--keyframes` available via CLI).
- **Multi-aspect export**: Export `source`, `16:9`, `4:3`, `1:1`, `3:4`, and `9:16` up to 4K 120 fps, or animated GIF directly from the app and CLI—existing files are never deleted if an export is cancelled or fails.
- **Logical project library**: Group, rename, duplicate (APFS clone), and trash `.laochen` packages via UI or `laochen project batch` without moving files on disk.

<div align="center">
<img src="docs/assets/library.jpg" width="820" alt="Laochen Studio project library" />
<br />
<sub>Logical project library with groups, instant APFS cloning, and non-destructive organization.</sub>
</div>

---

## Under the Hood: CLI & Automation Reference

### Single Write Path over Unix Socket IPC (60 Methods)
Every edit — GUI drag, Inspector control, Assistant prompt, or CLI call — flows through `LaochenStudio.app` over a local Unix socket (`~/Library/Application Support/LaochenStudio/laochen.sock`). Humans and agents are equal clients sharing one `⌘Z` undo stack (`LAOCHEN_AUTHOR=user|agent|cli`), named checkpoints, and atomic batch edits via `laochen apply -` (stdin JSON, with `--dry-run` validation).

Manage replaceable tracks from the CLI with `laochen track list`, `laochen track replace`, `laochen track revert`, and `laochen track clear`.

### Bidirectional Source-to-Timeline `TimeMap`
Zoom segments, 3D tilt segments, camera segments, and recorded events live in **source time**. When an agent cuts or speeds up clips from raw tracks (`screen.mov`, `mic.wav`, `system.wav`, `cursor.jsonl`), `timemap` converts cleanly between source time and timeline time without drifting edits:

```sh
laochen timemap segments --json
laochen timemap to-timeline 12.0 19.5 --json
laochen timemap to-source 6.5 --json
```

### Native Metal GIF Export & Layered Visual Inspection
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

### Bonus: `laochen act` — Human-Like AI Demo Director
When you want a pure-software demo without recording manually, `laochen act` runs inside `LaochenStudio.app` using macOS Accessibility (`AXIsProcessTrusted()`) and posts real `CGEvent`s along quadratic Bézier paths with Fitts-law velocity, quintic ease-in-out timing, hover pauses, natural WPM typing, and smooth pixel scrolling—zero LLM thinking pauses between actions. `CursorRecorder` captures the motion live so `AutoZoom` and click ripples work automatically.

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

---

## Architecture

```mermaid
flowchart LR
    Human["Human (SwiftUI / AppKit UI)"] --> Host
    Agent["AI Agent (Claude Code · Codex · Antigravity · Orca)"] -->|"Unix Socket JSON IPC (60 methods)"| Host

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

**One-line installs:** Homebrew installs the app and `laochen` CLI; `npx skills` installs the Agent Skill for Claude Code, Codex, Cursor, Antigravity, and other supported agents.

```sh
brew install --cask flashingchen/tap/laochen-studio
npx skills add FlashingChen/laochen-studio
```

**Prebuilt Release:** The `v0.7.0` arm64 release DMG is **6.7 MiB / 7.0 MB** (ZIP: **6.0 MiB / 6.3 MB**). GitHub Release builds are ad-hoc signed and not Apple-notarized yet. On first launch, if Gatekeeper warns that the app can't be verified or is damaged, clear quarantine once (or click **Open Anyway** in System Settings → Privacy & Security):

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
│   ├── LaochenStudioKit/   # Host session, IPC router (60 methods), SwiftUI/AppKit UI & HUD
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
