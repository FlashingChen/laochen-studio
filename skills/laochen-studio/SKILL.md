---
name: laochen-studio
description: "Record and edit Laochen Studio (.laochen) screen recording projects live via the laochen CLI: check permissions, list targets, start/pause/resume/stop live recordings (with optional --group), AI rough cuts (delete silences, filler words, retakes), zooms (auto-follow or manual framing), webcam layouts/segments, 3D tilt, backgrounds/wallpapers, cursor and audio styling, aspect ratios (source/16:9/4:3/1:1/3:4/9:16), visual frame checks, checkpoints, and MP4 export. 用于通过 laochen CLI 实时录制、剪辑与导出老陈录屏（Laochen Studio / .laochen 工程）：检查权限、枚举录制目标、开始/暂停/继续/停止录屏（支持 --group 自动归类）、AI 粗剪（去气口、删口误/重说）、缩放片段（自动跟随或手动定位）、摄像头小窗/全屏/隐藏/边框/缩放联动、背景壁纸与样式、光标与音频调节、画幅比例与多比例导出、画面抽帧校验、检查点回滚。"
---

# Laochen Studio CLI Skill

Edit open or closed `.laochen` screen-recording packages safely and live through the `laochen` CLI. Every write goes through the running `LaochenStudio.app` host over IPC (started automatically in the background if needed), so the open editor updates immediately and the shared undo history stays intact.

## Quick Start & Golden Rules

1. **Always pass `--json` when reading data**, and pass `--project <path>` (or set `LAOCHEN_PROJECT=<path>`) so commands always hit the intended `.laochen` package. Optionally set `LAOCHEN_AUTHOR=agent` to tag your steps in the shared history.
2. **NEVER edit `project.json` or source media files (`screen.mov`, `mic.wav`, `system.wav`, `camera.mov`, `cursor.jsonl`) directly.** Every write MUST go through `laochen`.
3. **Always create a checkpoint before batch edits:**
   ```sh
   laochen checkpoint create "before rough cut" --project "$PROJ" --json
   ```
4. **Always verify visually after editing:** render a timeline frame to PNG and inspect the image directly.
   ```sh
   laochen render --frame 12.5 --out /tmp/check.png --project "$PROJ" --json
   ```
5. **Time base convention:** Times accept seconds (`12.5`) or `mm:ss.ms` (`1:02.5`). Edit commands use **timeline time** by default; pass `--source` (or `"source": true` in JSON ops) for **source time** (the original recording).
6. **JSON response envelope:** `--json` prints `{"ok": true, "result": ...}` or `{"ok": false, "error": {"code", "message", "hint"}}` and exits non-zero on failure.

If `laochen` is not on `PATH`, check the path provided in the user prompt (typically `<repo>/build/laochen`).

## Fastest AI Workflow (2–3 Turns)

Minimize round trips by reading everything in one shot, piping edits over `stdin` (`-`), and inspecting an entire timeline in one contact sheet image:

**Editing a project (2–3 turns):**
```sh
# 1. One-shot full snapshot (info, tracks, clips, zooms, tilts, masks, camera, style, cursor, audio, output, checkpoints)
laochen project dump --project "$PROJ" --json

# 2. Checkpoint + pipe all edits as one atomic undoable batch via stdin (`-`)
laochen checkpoint create "before AI edits" --project "$PROJ" --json
laochen apply - --project "$PROJ" --json <<'EOF'
{
  "label": "AI rough cut & polish",
  "ops": [
    { "op": "edit.delete-range", "start": 0.0, "end": 1.8, "source": true },
    { "op": "zoom.add", "start": 3.0, "end": 6.5, "at": [0.5, 0.35], "scale": 2.0, "source": true }
  ]
}
EOF

# 3. Inspect the whole video in ONE timestamped contact sheet (PNG or JPEG), then export
laochen render --frames auto --out /tmp/grid.jpg --project "$PROJ" --json
laochen export --out /tmp/demo.mp4 --project "$PROJ" --json
```

**Organizing the project library (2 turns):**
```sh
# 1. Scan all projects and groups
laochen project list --json

# 2. Execute rename, group.set, group.clear, group.rename, trash in one batch via stdin (`-`)
laochen project batch - --json <<'EOF'
{
  "ops": [
    { "op": "group.set", "project": "/path/to/Demo.laochen", "group": "教程系列" },
    { "op": "rename", "project": "/path/to/Draft.laochen", "name": "Episode 01" },
    { "op": "group.clear", "project": "/path/to/Other.laochen" }
  ]
}
EOF
```

---

## Recording (`laochen record`)

Recording runs inside `LaochenStudio.app`, which holds the macOS TCC permissions.

1. **Check permissions first (never prompts):**
   ```sh
   laochen record permissions --json
   ```
   - Inspect `screenRecording`, `microphone`, `camera`, `accessibility`, `inputMonitoring`, and `app` (path to `LaochenStudio.app`).
   - **Never attempt to bypass TCC.** If `screenRecording` (or `inputMonitoring` / `accessibility` for typing auto-zoom, or `microphone` / `camera` when requested) is missing, stop and instruct the user to grant it in System Settings (`Privacy & Security`) — or drag `LaochenStudio.app` directly into the System Settings list — and then run `laochen app quit` once so macOS applies the grant on next launch.

2. **Discover available targets and devices:**
   ```sh
   laochen record list-targets --json
   ```
   Returns `displays` (`id`, `name`, `frame`, `isMain`), `windows` (`id`, `title`, `app`, `frame`), `microphones`, and `cameras`.

3. **Start recording (`--display`, `--window`, or `--area`):**
   ```sh
   # Record a window with mic, system audio, and auto-assign a project group on stop
   laochen record start --window "My App" --mic --system-audio --group "Demo" --json

   # Or record a display (default: display under pointer), area, or include webcam
   laochen record start --display 1 --system-audio --camera --json
   laochen record start --camera-only --camera --mic --out ~/Movies/Talk.laochen --json  # no screen capture permission
   laochen record start --area 100,100,1280,720 --display 1 --codec hevc --fps 60 --out /tmp/Demo.laochen --json
   ```
   - `--mic` / `--camera` accept an optional device id from `list-targets` (omit the value for the default device).
   - `--group <name>` validates the group name up front and files the finished project into that library group automatically upon stop.

4. **Monitor, pause, or resume:**
   ```sh
   laochen record status --json
   laochen record pause --json
   laochen record resume --json
   ```
   Paused stretches are omitted from all recorded media (`screen.mov`, `mic.wav`, `system.wav`, `camera.mov`, `cursor.jsonl`).
   In camera-only mode `camera.mov` is the primary video source; no `screen.mov` or `cursor.jsonl` is created. It supports the camera device and microphone options, but not screen targets or system audio.

5. **Stop and chain into editing / export:**
   ```sh
   laochen record stop --json
   ```
   - Automatically writes `project.json`, applies auto-zoom from `cursor.jsonl`, applies remembered wallpaper/defaults (when started from GUI), and applies `--group` if specified.
   - The finished `.laochen` package becomes the active project in the host, ready immediately for rough cuts, zoom/camera/style edits, frame checks, and export.

---

## Human-Like Demo Director (`laochen act`)

Any AI agent—even without native Computer Use—can direct smooth, natural product demos with **zero LLM thinking pauses** during capture. `laochen act` executes inside `LaochenStudio.app` (using its macOS Accessibility grant), moving the cursor along curved Bézier trajectories with Fitts-law velocity from its live position so `CursorRecorder` records fluid motion, click ripples, and `AutoZoom` shots automatically.

Before taking over the mouse or keyboard, `LaochenStudio.app` always shows a native top-right approval HUD displaying the estimated total duration and concise action summary. Execution begins only after the user clicks **允许接管** (Approve). Clicking **拒绝** / pressing `Esc` returns `user_denied`; no response within 60 s returns `approval_timeout`. During execution the HUD switches to a compact countdown bar (`AI 演示中 · 剩余 Xs`) with a **停止 / Esc** abort button that stops between steps and returns `action_cancelled`. The CLI raises the IPC socket timeout for `act` commands (`300s` for `act run`, `180s` for single-step commands) so approval wait time plus script execution time will not hit the default 120 s timeout.

1. **Check permissions & get target bounds:**
   ```sh
   laochen record permissions --json     # verify screenRecording + accessibility are true
   laochen record list-targets --json    # read target window frame [x, y, width, height] in screen points
   ```
   Coordinates default to `"screen"` (global screen points from the top-left of the main display). When driving a specific app window, pass `--window "<id|title|app>"` (JSON key `targetWindow`) and optionally `--coordinate-space window` (JSON key `coordinateSpace: "window"`) so `x`, `y`, `toX`, `toY` are normalized `0...1` coordinates relative to the target window. The host raises and verifies the target before prompting and after approval. It returns `window_not_frontmost` without sending input if the window remains covered or cannot be raised, and aborts if the window closed or moved/resized by more than 24 pt. While a recording is active, the result includes `startedAtSourceTime` and `completedAtSourceTime` for trimming the approval wait. Clicks on LaochenStudio panels are excluded from the cursor log.

   > **Input method note:** When using `type` actions with ASCII/English text or shortcuts, switch macOS to an English input source first; leaving a Chinese IME active may intercept keystrokes or trigger candidate popups.

2. **Start recording, run one continuous script, and stop:**
   ```sh
   laochen record start --window "My App" --group "Demo" --json

   laochen act run - --window "My App" --coordinate-space window --json <<'EOF'
   {
     "steps": [
       { "action": "move", "x": 0.35, "y": 0.30 },
       { "action": "click", "x": 0.45, "y": 0.38 },
       { "action": "type", "text": "Hello Laochen Studio!", "wpm": 72 },
       { "action": "key", "key": "return" },
       { "action": "scroll", "dy": -360, "duration": 0.5 },
       { "action": "wait", "seconds": 0.8 }
     ]
   }
   EOF

   laochen record stop --json
   ```

3. **Inspect, polish, and export:**
   ```sh
   laochen render --frames auto --out /tmp/grid.jpg --json
   laochen apply - --json <<'EOF'
   { "label": "polish", "ops": [ { "op": "style.set", "padding": 0.06, "cornerRadius": 18 } ] }
   EOF
   laochen export --out /tmp/demo.mp4 --json
   ```

**Supported `act` actions (`steps` array or bare `[...]`):**
- `move`: `x`, `y` (optional `duration`, `arc`)
- `click` / `doubleClick` / `rightClick`: optional `x`, `y`, `duration`, `arc`, `hoverPause` (default `0.16`s), `afterPause` (default `0.25`s)
- `drag`: `toX`, `toY` (optional `x`, `y`, `duration`, `arc`, `hoverPause`, `afterPause`)
- `scroll`: `dx` and/or `dy` in pixels/points (optional `x`, `y`, `duration` default `0.45`s, `hoverPause`, `afterPause`)
- `type`: `text` (optional `wpm` `10`–`300` default `68`, `afterPause`)
- `key`: `key` (`return`, `tab`, `escape`, `delete`, `space`, `up`, `down`, `left`, `right`, or single letter/digit; optional `modifiers`: `["cmd", "shift", "alt", "ctrl"]`, `afterPause`)
- `wait`: `seconds` (`0`–`60`)

Single-step convenience commands are also available: `laochen act move`, `laochen act click`, `laochen act drag`, `laochen act scroll`, `laochen act type`, `laochen act key`, `laochen act wait`.

---

## Core Workflows

### 1. Inspect Project, Tracks & Time Map

```sh
laochen project dump --project "$PROJ" --json      # full snapshot in 1 call (preferred)
laochen project info --project "$PROJ" --json
laochen project tracks --project "$PROJ" --json
laochen timemap segments --project "$PROJ" --json
laochen edit list --project "$PROJ" --json
```

### 1b. Organize the Project Library (按项目归类 / 整理项目库)

Grouping stores a logical `group` field in `project.json` without moving `.laochen` folders on disk, so open sessions, paths, and recents stay intact.

```sh
# List all projects (each entry includes `group`) and the library `groups` summary
laochen project list --json
laochen project list --folder "$DIR" --group "教程系列" --json
laochen project list --group __ungrouped__ --json

# List, assign, clear, or batch-rename groups
laochen project group list --folder "$DIR" --json
laochen project group set "教程系列" --project "$PROJ" --json
laochen project group clear --project "$PROJ" --json
laochen project group rename "旧归类" "新归类" --folder "$DIR" --json

# Rename or trash projects safely through the host
laochen project rename "新名称" --project "$PROJ" --json
laochen project trash "$PROJ" --json

# Batch library actions from a file or stdin ("-") in one IPC call
# Ops: rename (project, name), group.set (project, group), group.clear (project),
#      group.rename (from, to, optional folder), trash (project)
laochen project batch - --json <<'EOF'
{ "ops": [ { "op": "group.set", "project": "/path/to/A.laochen", "group": "Demo" } ], "stopOnError": false }
EOF
```

- `project tracks` returns absolute paths for `screen`, `mic`, `system`, `cursor`, `camera` (`null` when absent).
- Convert timestamps between source and timeline time when needed:
  ```sh
  laochen timemap to-timeline 12.0 19.5 --project "$PROJ" --json
  laochen timemap to-source 5.0 14.2 --project "$PROJ" --json
  ```

### 2. AI Rough Cut (去气口、删口误 / 重说)

1. Read `mic` path from `laochen project tracks --json`.
2. Transcribe or detect silences / filler words / repeated takes using your own read-only tools (e.g. `whisper-cli`, `ffmpeg silencedetect`). Never overwrite `mic.wav`.
3. Optionally preview cursor-inactivity stretches (no audio analysis; requires `cursor.jsonl`):
   ```sh
   laochen edit idle --list --project "$PROJ" --json
   # Apply if desired (speed-up keeps footage at 8x; cut removes it with ripple):
   laochen edit idle --mode speed-up --min-duration 2 --factor 8 --padding 0.25 --project "$PROJ" --json
   ```
4. Build a JSON batch file for all cuts/speed changes and apply it as **one atomic, undoable step**.
   - `edit.delete-range` accepts `"source": true` (source seconds from `mic.wav`) or `"source": false` (timeline seconds), with `"ripple": true` (the default and only supported mode — gaps always close).
   - **Tip:** When cutting multiple ranges derived from `mic.wav`, always use `"source": true` so earlier deletions do not shift the timestamps of later ones.
   - Ops run sequentially; each op sees the result of previous ops.

   Example `edits.json`:
   ```json
   {
     "label": "AI rough cut",
     "ops": [
       { "op": "edit.delete-range", "start": 0.0, "end": 1.8, "source": true, "ripple": true },
       { "op": "edit.delete-range", "start": 12.4, "end": 15.9, "source": true, "ripple": true },
       { "op": "edit.speed", "start": 40.0, "end": 52.0, "factor": 2.0, "source": true }
     ]
   }
   ```
5. Validate first with `--dry-run`, then apply (pass `-` to read from stdin without a temp file):
   ```sh
   laochen apply edits.json --dry-run --project "$PROJ" --json
   laochen apply edits.json --project "$PROJ" --json
   laochen apply - --project "$PROJ" --json < edits.json
   ```

Single-step edit commands are also available:
- `laochen edit split <time> [--source] --json`
- `laochen edit delete-range <start> <end> [--source] --json`
- `laochen edit trim <clip-id> [--start <src-s>] [--end <src-e>] --json`
- `laochen edit speed <start> <end> <factor> [--source] --json` (factor `0.05`–`100`)

### 3. Zooms (缩放 / 自动跟随与手动定位)

Zoom segments are anchored to source time (so cuts/speed edits do not shift them), may not overlap, use normalized coordinates (`0,0` top-left to `1,1` bottom-right), and scale `1`–`8`.

```sh
laochen zoom list --project "$PROJ" --json

# Regenerate auto zooms from cursor.jsonl (replaces only origin="auto", keeps manual)
laochen zoom regenerate --project "$PROJ" --json
laochen zoom regenerate 5.0 25.0 --scale 2 --pre-roll 0.4 --post-roll 0.8 --min-duration 1.2 --merge-gap 1.5 --source --project "$PROJ" --json

# Add a manual zoom segment
laochen zoom add 4.0 8.5 --at 0.5,0.35 --scale 2.0 --ease inOut --source --project "$PROJ" --json

# Update framing, timing, or tracking mode (--origin auto|manual)
laochen zoom update z1 --origin manual --at 0.42,0.30 --scale 2.2 --ease inOut --project "$PROJ" --json

# Remove a zoom segment
laochen zoom remove z1 --project "$PROJ" --json
```

In `laochen apply`, `zoom.add` and `zoom.update` both accept `"origin": "auto" | "manual"` and `"ease": "linear" | "in" | "out" | "inOut"`.

### 4. Masks (隐私打码: 默认模糊 / 可选马赛克)

Anchored to source time and normalized screen coordinates (`--rect x,y,w,h` in `0...1`). Defaults to smooth frosted **`blur`** (with rounded corners, soft SDF feathering, and `0.22s` smooth fade-in/out); `mosaic` is optional. Applied in the Metal scene shader **before** zoom and 3D tilt, and active across `composed`, `cursor`, and `clean` layers. Overlapping masks are allowed. In the GUI timeline, the 3D Tilt / Mask / Camera auxiliary tracks are collapsed by default and multi-selectable via the **轨道** popover in the timeline toolbar (collapsed tracks still render and export normally).

```sh
laochen mask list --project "$PROJ" --json
laochen mask add 2.0 8.5 --rect 0.65,0.08,0.28,0.09 --style mosaic --intensity 0.6 --source --project "$PROJ" --json
laochen mask add 4.0 6.0 --rect 0.05,0.82,0.22,0.08 --style blur --intensity 0.5 --source --project "$PROJ" --json
laochen mask update m1 --rect 0.64,0.07,0.30,0.10 --style blur --intensity 0.7 --project "$PROJ" --json
laochen mask remove m1 --project "$PROJ" --json
```

### 5. Camera (摄像头小窗 / 全屏 / 隐藏 / 边框 / 缩放联动)

Only available when the project has a recorded `camera.mov` track (`project tracks` -> `camera != null`). Outside every segment the camera is a small rounded window; `full` fills the canvas while fading out the screen card; `hidden` fades the window out. Segments are anchored to source time, non-overlapping, and at least `0.2` s long.

```sh
laochen camera list --project "$PROJ" --json

# Add / update / remove camera segments
laochen camera add 0.0 3.5 --mode full --source --project "$PROJ" --json
laochen camera add 18.0 24.0 --mode hidden --source --project "$PROJ" --json
laochen camera update cam1 --start 0.0 --end 4.0 --mode full --source --project "$PROJ" --json
laochen camera remove cam1 --project "$PROJ" --json

# Per-aspect window placement (--at, --size, --focus, --reset apply to --aspect)
laochen camera set --aspect 3:4 --at 0.5,0.18 --size 0.28 --focus 0.5,0.4 --project "$PROJ" --json
laochen camera set --aspect 16:9 --reset --project "$PROJ" --json

# Global camera look (applies to all aspects)
laochen camera set --mirror --roundness 0.34 --border --shrink-on-zoom --project "$PROJ" --json
laochen camera set --no-mirror --no-border --no-shrink-on-zoom --project "$PROJ" --json
```

Valid ranges: `--size` `0.1`–`0.6` (fraction of canvas short side), `--roundness` `0`–`0.5` (`0.5` = circle, default `0.34`), `--at` / `--focus` normalized `x,y` in `0`–`1`.

### 6. 3D Tilt Segments

```sh
laochen tilt list --project "$PROJ" --json
laochen tilt add 2.0 5.5 --rotate-x 6 --rotate-y -10 --rotate-z 0 --perspective 0.5 --scale 1.0 --offset-x 0 --offset-y 0 --ease inOut --source --project "$PROJ" --json
laochen tilt update t1 --start 2.0 --end 6.0 --rotate-y 0 --scale 1.15 --ease inOut --source --project "$PROJ" --json
laochen tilt remove t1 --project "$PROJ" --json
```

Segments are anchored to source time and may not overlap. Rotations are degrees within `±60`; `--perspective` is `0`–`1`; `--scale` is `0.4`–`4.0`; `--offset-x`/`--offset-y` are `-1`–`1`.

### 6b. Replaceable Core Media Tracks (Screen / Camera / Mic / System)

Laochen Studio keeps a fixed three-track model (**Screen**, **Camera**, **Audio**: `mic`/`system`). You can replace a whole track or a specific time range from another `.laochen` package (for `screen`, its `cursor.jsonl` is cloned automatically too!) or from a standalone media file (`.mov` / `.mp4` / `.wav` / `.m4a` / `.mp3`):

```sh
# Inspect current tracks, media assets, and active overrides
laochen track list --json

# Replace a screen range with a newly recorded `laochen act` package and regenerate auto-zooms
laochen track replace screen --from take2.laochen --start 10 --end 25 --fit speed --regenerate-zoom --json

# Import a webcam video into a project (even if it originally had no camera)
laochen track replace camera --from talking-head.mp4 --all --fit trim --json

# Replace mic or system audio track (supports .wav/.m4a/.mp3/.mp4/.mov or .laochen)
laochen track replace mic --from voiceover.wav --all --fit hold --json

# Revert one override or clear a track back to the original recording
laochen track revert ov1 --json
laochen track clear screen --json
```

Fit modes: `speed` (smoothly adjusts speed to fill the slot exactly, default), `trim` (plays at 1x, trims if longer), `hold` (plays at 1x, freezes last frame / silence if shorter). Imported assets are cloned into `media/` inside the `.laochen` package so undo, redo, and checkpoints never break. External screen videos without cursor data intentionally show no cursor in that range (never bleeding the old recording's pointer or clicks).

### 7. Style, Wallpapers, Cursor & Audio

```sh
# Wallpapers (copies a downscaled image into the package's backgrounds/ folder)
laochen style wallpapers --project "$PROJ" --json
laochen style wallpaper current --project "$PROJ" --json
laochen style wallpaper "<name-or-path>" --project "$PROJ" --json

# Background, padding, corner radius, shadow
laochen style get --project "$PROJ" --json
laochen style set --background "#1f2937,#4b5563" --corner-radius 18 --shadow 40,0.4,20 --project "$PROJ" --json
laochen style set --padding 0.06 --aspect 16:9 --project "$PROJ" --json
# --background accepts: #rrggbb, #c1,#c2,..., image path, or explicit solid:/gradient:/image: prefix.
# --padding: 0–0.4 (3:4 defaults to 0.008). --corner-radius: 0–200. --shadow: radius[,opacity[,offsetY]].

# Cursor appearance (recorded cursor.jsonl is never modified)
laochen cursor get --project "$PROJ" --json
laochen cursor set --smoothing 0.6 --size 1.2 --click-effect ripple --hide-when-idle true --show --project "$PROJ" --json
# --click-effect: none | ripple | pulse. Use --hide or --show (not both).

# Audio track gain (-60 to 12 dB) and mute
laochen audio set --mic-gain 3 --system-gain -6 --project "$PROJ" --json
laochen audio set --mute-system --unmute-mic --project "$PROJ" --json
```

### 8. Aspect Ratio & Export

Supported aspects: `source` (follows recorded screen ratio), `16:9`, `4:3`, `1:1`, `3:4`, `9:16`.

```sh
# Change project output format (updates stage aspect & default export settings)
laochen output set --aspect 16:9 --export-aspects 16:9,3:4 --codec hevc --fps 60 --project "$PROJ" --json

# Single export (progress JSON lines on stderr, final result on stdout)
laochen export --out /tmp/demo.mp4 --aspect 16:9 --resolution 1080p --codec hevc --fps 60 --project "$PROJ" --json

# Multi-aspect export in one job (writes demo-4x3.mp4 and demo-3x4.mp4)
laochen export --out /tmp/demo.mp4 --aspect 4:3,3:4 --resolution 1080p --project "$PROJ" --json

# Optional: range, separate uncropped camera MP4, or async job
laochen export --out /tmp/clip.mp4 --range 2.0 15.0 --resolution 4k --camera-out /tmp/cam.mp4 --no-wait --project "$PROJ" --json
laochen export status --json
laochen export cancel --json
```

`--resolution` accepts `720p`, `1080p`, `1440p`, `4k` (short side) or `WxH` (e.g. `1920x1080`). Clips faster than `2x` are silent in export audio.

### 9. Safety, History & Rollback

```sh
laochen checkpoint list --project "$PROJ" --json
laochen checkpoint create "after rough cut" --note "Removed pauses and retakes" --project "$PROJ" --json
laochen checkpoint restore "before rough cut" --project "$PROJ" --json

laochen history --project "$PROJ" --json
laochen undo --steps 1 --project "$PROJ" --json
laochen redo --steps 1 --project "$PROJ" --json
```

---

## Visual Inspection (`laochen render`)

Render either a single high-res frame (`--frame`), a timestamped contact sheet (`--frames`, PNG or JPEG), or a range contact sheet (`--from`/`--to`/`--every`, capped at 25 frames) using the exact export renderer:

```sh
# Contact sheet of 6 evenly spaced frames (auto, auto:N, or comma-separated times)
laochen render --frames auto --out /tmp/grid.jpg --project "$PROJ" --json
laochen render --frames 1.5,5,9.5,14 --columns 2 --width 640 --out /tmp/grid.png --project "$PROJ" --json

# Single frame check (PNG or JPEG by extension)
laochen render --frame 12.5 --out /tmp/check.png --width 1280 --project "$PROJ" --json
```

---

## Article / Docs Asset Extraction

Extract clean screenshots, click-moment timelines, contact sheets, and native Metal animated GIFs directly for tutorials, blog posts, and product docs without needing `ffmpeg` or image scripts:

```sh
# 1. Find interactive click moments (deduplicated within 0.6s, returning sourceTime & timelineTime)
laochen project moments --kind click --project "$PROJ" --json

# 2. Scan a section cleanly with a range contact sheet (defaults to source aspect, max 25 frames)
laochen render --from 10 --to 60 --every 5 --layer clean --out /tmp/sheet.jpg --project "$PROJ" --json

# 3. Extract a clean full-res screenshot (or --layer cursor to keep vector cursor & click ripples)
laochen render --frame 42.5 --source --layer clean --width 1920 --out /tmp/shot.png --project "$PROJ" --json

# 4. Export a native Metal animated GIF with spring auto-zoom, vector cursor, and click ripples
# Runs as an async export job (supports --no-wait, progress on stderr, `export status`, and `export cancel`)
laochen export --format gif --range 12.0 16.5 --fps 12 --width 900 --out /tmp/demo.gif --project "$PROJ" --json
laochen export --format gif --range 12.0 16.5 --fps 12 --width 900 --no-wait --out /tmp/demo.gif --project "$PROJ" --json
```

**Render layers (`--layer`):**
- `composed` (default): full editor output (background, padding, shadow, rounded corners, zoom, 3D tilt, webcam, cursor).
- `cursor`: clean screen at source aspect + vector cursor & click effects (no background, padding, shadow, zoom, tilt, or webcam).
- `clean`: raw screen frame at source aspect without background, padding, shadow, webcam, tilt, zoom, or cursor.

---

## `laochen apply` Op Reference

Every op uses camelCase keys (unknown keys are rejected):

| Op | Accepted Fields |
|---|---|
| `edit.split` | `time`, `source` |
| `edit.delete-range` | `start`, `end`, `source`, `ripple` |
| `edit.trim` | `clip`, `start`, `end` (source times) |
| `edit.speed` | `start`, `end`, `factor`, `source` |
| `zoom.add` | `start`, `end`, `at` (`[x,y]`), `scale`, `ease`, `source`, `origin` |
| `zoom.update` | `id`, `start`, `end`, `at` (`[x,y]`), `scale`, `ease`, `origin`, `source` |
| `zoom.remove` | `id` |
| `tilt.add` | `start`, `end`, `rotateX`, `rotateY`, `rotateZ`, `perspective`, `scale`, `offsetX`, `offsetY`, `ease`, `source` |
| `tilt.update` | `id`, `start`, `end`, `rotateX`, `rotateY`, `rotateZ`, `perspective`, `scale`, `offsetX`, `offsetY`, `ease`, `source` |
| `tilt.remove` | `id` |
| `mask.add` | `start`, `end`, `rect` (`[x,y,w,h]`), `endRect`, `keyframes`, `style` (`blur`\|`mosaic`), `intensity`, `fadeIn`, `fadeOut`, `source` |
| `mask.update` | `id`, `start`, `end`, `rect` (`[x,y,w,h]`), `endRect`, `keyframes`, `clearKeyframes`, `style` (`blur`\|`mosaic`), `intensity`, `fadeIn`, `fadeOut`, `source` |
| `mask.remove` | `id` |
| `camera.add` | `start`, `end`, `mode` (`full`\|`hidden`), `source` |
| `camera.update` | `id`, `start`, `end`, `mode` (`full`\|`hidden`), `source` |
| `camera.remove` | `id` |
| `camera.set` | `aspect`, `center` (`[x,y]`), `size`, `focus` (`[x,y]`), `reset`, `mirror`, `roundness`, `border`, `shrinkOnZoom` |
| `cursor.set` | `smoothing`, `size`, `clickEffect`, `visible`, `hideWhenIdle` |
| `style.set` | `background` (`{type, colors}` or `{type: "image", path}`), `padding`, `cornerRadius`, `shadow` (`{radius, opacity, offsetY}`), `aspect` |
| `audio.set` | `mic` (`{gain, muted}`), `system` (`{gain, muted}`) |
| `output.set` | `aspect`, `codec`, `fps`, `exportAspects` |
| `track.replace` | `track` (`screen`\|`camera`\|`mic`\|`system`), `assetId`, `start`, `end`, `source`, `sourceStart`, `sourceEnd`, `fit` (`speed`\|`trim`\|`hold`) |
| `track.revert` | `id` |
| `track.clear` | `track` (`screen`\|`camera`\|`mic`\|`system`) |

---

## Standard Agent Checklist

1. Inspect: `project dump --json` (or `project info` / `project tracks` / `timemap segments`).
2. Backup: `checkpoint create "before <task>" --json`.
3. Plan & validate: pipe JSON batch via `apply - --dry-run --json` (or from file).
4. Apply: `apply - --json` (or specific CLI commands).
5. Visual check: `render --frames auto --out /tmp/grid.jpg --json` (or `render --frame <t> --out /tmp/check.png --json`) and inspect the image.
6. Report clearly: summarize edits made, new timeline duration, checkpoint name, and any exported file paths.

Window preparation: `laochen record snapshot --window <id-or-title> --grid --grid-step 100 --out /tmp/window.png --json` captures the window and returns its global frame, point dimensions and pixel dimensions. Grid labels are window-relative points; divide by the returned width and height for `act --coordinate-space window` normalized coordinates. Use `style.set` with `wallpaper` in `laochen apply` or `laochen style set --wallpaper <name-or-path>` to combine wallpaper with other edits in one undo step.
