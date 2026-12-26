# laochen-studio: Product Requirements Document

This document describes what laochen-studio does and how it is built. Section 8 gives an overview of the CLI; `laochen --help` is the exact reference. Values in examples are illustrative.

## 1. Overview and vision

laochen-studio is a macOS screen recorder and editor. You record a screen, a window or an area, then edit the recording with automatic zooms, cursor smoothing, a 3D tilt of the screen card and backgrounds, and export it as a video.

It is built so that humans and AI agents can both use it fully. An agent (Claude Code, Codex, Antigravity, or any agent with computer use) can record demo videos and edit projects just as a person can.

The core principle: **anything a person can do in the app, an agent can do through the CLI.**

laochen-studio does not ship "AI features" such as a built-in "AI rough cut". The agent brings the intelligence. laochen gives it complete, reliable "eyes and hands": clean raw material to read, precise commands to edit with, and a way to render a frame to check its own work.

The example that must work: a user says to an agent, "Make a rough cut of this video, remove the dead footage, and where I repeated something keep only the best take." The agent does this using laochen's CLI plus its own reasoning (for example its own transcription of the audio).

## 2. Target users

1. **People who make demos and tutorials.** They record their screen, polish the result and export it. They use the GUI.
2. **AI agents that record and edit demos for those people.** Examples are Claude Code, Codex, Antigravity, or any agent with computer use. They use the `laochen` CLI.

Both work on the same project at the same time if needed. A person can watch an agent edit and then fix things by hand.

## 3. Principles

1. **GUI/CLI parity.** Every operation available in the GUI is available in the CLI.
2. **The project file is the single source of truth.** The GUI and the CLI are two equal ways of editing it.
3. **One write path.** Every change, from a person or an agent, goes through the app. No write conflicts, one undo history.
4. **WYSIWYG.** Preview and export use the same Metal renderer.
5. **The agent perceives, laochen executes.** laochen does not transcribe, detect silence or analyze scenes. It exposes clean raw material and a source-to-timeline time mapping.
6. **Built-in human-like demo director (`laochen act`).** Alongside agents using their own computer-use ability, `laochen act` provides an Accessibility-gated demo director inside the host app that executes continuous pointer, scroll, typing, and key scripts with zero LLM pauses between steps. It is scoped to demo recording, not general-purpose desktop automation.
7. **Safe by default.** Shared undo plus named checkpoints, so an agent's mistakes are cheap to reverse.
8. **No lock-in to a model or vendor.** No API keys, no backend, no accounts.

## 4. User stories

### 4.1 People

- P1. I record a window, an area or the full screen, with optional mic and system audio.
- P2. When I stop recording, zooms are already placed on the timeline from my clicks and typing, and the cursor looks smooth.
- P3. I adjust, delete or regenerate zoom segments by hand.
- P4. I tilt the screen card in 3D with tilt segments, with perspective, scale, offset and shadow.
- P5. I choose a background, padding, corner radius and shadow.
- P6. I cut, split, trim and speed up parts of the recording on a timeline. Long idle stretches are compressed for me.
- P7. I export to MP4 in 16:9, 4:3, 1:1, 3:4 or 9:16, several at once.
- P8. I ask the in-app assistant for an edit in plain language. It runs my local agent and I watch its progress.
- P9. I watch an agent edit my project live, press Cmd+Z to undo any step, or restore a named checkpoint in one step.

### 4.2 Agents

- A1. **Rough cut.** "Make a rough cut of this video, remove the dead footage, and where I repeated something keep only the best take."
  The agent: (1) creates a checkpoint such as "before rough cut"; (2) reads the project's track files (`laochen project tracks --json`), including `mic.wav` and `cursor.jsonl`; (3) transcribes the audio with its own tools and finds dead sections and repeated takes; (4) converts its findings from source time to timeline time using `laochen timemap`; (5) applies the cuts as one atomic batch with `laochen apply edits.json`; (6) checks the result with `laochen render --frame` at several moments; (7) reports to the user, who can restore the checkpoint or press Cmd+Z.
- A2. **Record a demo of a feature the agent just built.** The agent starts the feature, runs `laochen record start --window ...`, operates the Mac itself with its own computer-use ability (real clicks and typing), runs `laochen record stop`, and then lets auto-zoom, cursor smoothing and idle compression do their work. It adjusts the result, renders frames to check it, and exports the video.
- A3. **Verify its own edits.** The agent renders any timeline moment to a PNG with all effects applied and looks at the image.
- A4. **Work safely.** The agent creates a named checkpoint before each batch of changes.
- A5. **Discover the tool.** The agent reads `laochen --help` and the separately installed skill and can operate the product without further guidance.

## 5. Functional requirements

Priority: all requirements below are in v1 scope unless a note says otherwise.

### 5.1 Recording (REC)

- REC-1. Record a full display, a single window, or a user-defined area, using ScreenCaptureKit.
- REC-2. Record the microphone and system audio as **separate tracks**, each as its own file, each optional.
- REC-3. Hide the system cursor from the captured video. Record cursor position, clicks and key events separately with timestamps in `cursor.jsonl`.
- REC-4. Record on macOS 15 or later only.
- REC-5. Recording can be started, stopped and queried from both the GUI and the CLI (`laochen record start|stop|status`), with the same options in both.
- REC-6. The recording is saved into a `Name.laochen/` project package (see section 7.3), with each source track as a separate file.
- REC-7. The app handles macOS screen-recording permission. Because the permission (TCC) is granted per app, recording always runs inside the app (see section 7.2).
- REC-8. Recording is the same for people and agents. Agent computer-use clicks are real macOS input events, so cursor and click tracking work identically.

### 5.2 Auto-zoom and cursor (ZOOM, CUR)

- ZOOM-1. When a recording ends, zoom segments are generated automatically from clicks and typing and placed on the timeline.
- ZOOM-2. A person or an agent can list, add, update and remove zoom segments, and can regenerate them (all, or within a time range).
- ZOOM-3. Zoom segments are ordinary project data, visible and editable on the timeline.
- CUR-1. Draw a high-resolution cursor back into the rendered video afterwards, using the recorded cursor data.
- CUR-2. Cursor smoothing: turn jumps in cursor position into natural motion. This is required because agent cursors teleport.
- CUR-3. Cursor size can be changed.
- CUR-4. A click effect can be chosen and configured.
- CUR-5. Cursor and click data is read-only source material. Settings change how it is rendered, not the recorded data.

### 5.3 Idle handling (IDLE)

- IDLE-1. The app can detect idle stretches from the recorded cursor and key activity and compress them, either by speeding them up or by cutting them. This is required because agents pause for seconds between actions.
- IDLE-2. Idle compression is an editable operation (applied per range and undoable), available from the GUI and the CLI (`laochen edit idle`).
- IDLE-3. Idle detection here is based on recorded input activity only. It is not scene or audio analysis (see Principle 5).

### 5.4 3D tilt (TILT)

- TILT-1. The screen recording is shown as a card that can be tilted and rotated in 3D, with perspective and shadow.
- TILT-2. Tilt is controlled by non-overlapping segments anchored to source time (rotation, perspective, scale, offset and ease). Entering a segment eases smoothly into its pose and holds; leaving eases back to flat. Adjacent or closely spaced segments blend directly between poses.
- TILT-3. Tilt segments can be listed, added, updated and removed from the GUI and the CLI.
- TILT-4. Not in v1: virtual camera moves (dolly, orbit, depth of field) and device mockups.

### 5.5 Style (STYLE)

- STYLE-1. Background: solid color, gradient or image, including the Mac's own wallpapers.
- STYLE-2. Padding around the card, corner radius, and shadow, all adjustable.
- STYLE-3. All style settings are available in the GUI and through `laochen style`.

### 5.6 Timeline editor (TL)

- TL-1. A timeline UI (AppKit) showing the screen track, audio tracks, zoom segments and tilt segments.
- TL-2. Edit operations: cut, delete a range, split, trim, change speed, compress idle time.
- TL-3. Audio tracks follow the video edits so picture and sound stay in sync.
- TL-4. The timeline is non-destructive. Source files are never modified.
- TL-5. Preview uses the same Metal renderer as export.
- TL-6. The app watches the project and updates live when an agent (CLI) edits it.
- TL-7. Every operation in the timeline UI has a CLI equivalent (see section 8).

### 5.7 Agent interface / CLI (CLI)

- CLI-1. `laochen` is a thin client. It sends every command to the running app over local IPC.
- CLI-2. If the app is not running, the CLI starts it in the background without a window.
- CLI-3. Every command supports `--json` output and returns clear errors (a stable error code, a message, and a hint where useful).
- CLI-4. The CLI can do everything the GUI does.
- CLI-5. Batch edits: `laochen apply edits.json` runs a list of operations as **one atomic, undoable step**. If any operation fails, nothing is applied.
- CLI-6. Expose raw material for agents: `laochen project tracks` returns the file paths of each source track (screen video, mic audio, system audio, cursor/click events).
- CLI-7. Expose an explicit mapping between source time and timeline time (`laochen timemap`), so an agent that transcribes audio can turn findings into timeline edits.
- CLI-8. `laochen render --frame <time> --out x.png` renders any timeline moment with all effects (zoom, tilt, background, cursor) applied. This exists so an agent can verify its edits. It is the only "perception" feature in laochen.
- CLI-9. `laochen --help` (and per-command help) is thorough enough for an agent to use the tool without other documentation.
- CLI-10. Agents may read project files directly, but must write only through the CLI, which validates every change.
- CLI-11. No MCP server in v1.

### 5.8 In-app assistant (AI)

- AI-1. A chat panel in the app.
- AI-2. The panel does not include or call any model itself.
- AI-3. It hands the user's request to a **local agent the user already has installed** (Claude Code, Codex or Antigravity), run headless (for example `claude -p`), with the laochen skill.
- AI-4. That agent uses the same CLI as any other agent. The panel shows its progress live.
- AI-5. No API keys, no backend, no accounts.
- AI-6. The panel creates a checkpoint before handing off a request (so the user can always roll back). The agent is also told to create its own named checkpoints.
- AI-7. If no supported local agent is found, the panel says so and explains how to install one. It does not fall back to any hosted service.

### 5.9 Undo and checkpoints (UNDO)

- UNDO-1. One undo history shared by people and agents. Cmd+Z in the GUI undoes an agent's action.
- UNDO-2. `laochen undo` and `laochen redo` use the same history.
- UNDO-3. A `laochen apply` batch is one undo step.
- UNDO-4. Named checkpoints: create, list and restore (`laochen checkpoint ...`). An agent creates one before each batch of changes (for example "before rough cut"). A person can restore it in one step in the GUI.
- UNDO-5. Checkpoints are stored inside the project package in `checkpoints/`.
- UNDO-6. Restoring a checkpoint is itself undoable.

### 5.10 Export (EXP)

- EXP-1. Export to MP4 with H.264 or HEVC, using hardware encoding (VideoToolbox/AVFoundation).
- EXP-2. Framing: 16:9, 4:3, 1:1, 3:4 and 9:16.
- EXP-3. Resolution and frame rate choices.
- EXP-4. Export uses the same renderer as preview.
- EXP-5. Export is available from the GUI and `laochen export`, with progress reporting.
- EXP-6. Animated GIF export is supported via the CLI (`laochen export --format gif`) and IPC (`export.gif`), using the same Metal renderer (fps 1–30, default 12; width 160–1920, default 900; optional `--range`, single `--aspect`, and `--layer composed|cursor|clean`). Not in v1: ProRes.

### 5.11 Camera, masks and several aspects (CAM, MASK, ASP)

Record once, set up once, export a 4:3 and a 3:4 video in one go. Motion graphics stay outside laochen: an agent can add them to the exported videos.

**Timeline tracks**

| # | Track | Content | State |
|---|---|---|---|
| 1 | Video | The recording: cut, split, trim, speed | Built |
| 2 | Zoom | Zoom segments | Built |
| 3 | 3D effect | Tilt segments | Built |
| 4 | Mask | Mosaic or blur over a region for a time range | Built |
| 5 | Camera | The person's webcam: small window, full or hidden | Built |

Track 5 is the webcam. It is not the virtual camera moves (dolly, orbit) of TILT-4, which stay out of scope.

**Camera (CAM)**

- CAM-1. Record the webcam as its own source file, uncropped, on the same clock as the screen and audio. Cropping happens only when rendering, so it can always be changed. A 4:3 camera format is preferred when the device has one, because full mode then needs almost no cropping in 4:3 and 3:4.
- CAM-2. The camera has two modes, small window and full, and can switch between them along the timeline. The switch is one continuous move: the small window grows into the full camera while the screen card fades out, and the reverse on the way back. The background does not move. The camera can also be hidden.
- CAM-3. Small window: the default in every aspect. A rounded square. In 3:4 it sits by default at the top right, straddling the top edge of the screen card (about 60% above it), and the card is nearly as wide as the canvas and a little above the middle, which leaves room below for captions. It can be dragged anywhere on the stage.
- CAM-4. Full in 3:4: the screen content is not shown. The camera spans the full canvas width at the height of the screen card, with rounded corners, and the background stays visible above and below. It keeps the camera's own shape, so a 4:3 camera is not cropped and takes about 56% of the canvas height.
- CAM-5. Full in 4:3: the camera fills the canvas.
- CAM-6. Where full mode crops the camera, each aspect has its own crop, draggable on the stage.

**Mask (MASK)**

- MASK-1. Add, move, resize and remove a mosaic or blur region for a time range.
- MASK-2. A mask is anchored to the screen content and to source time, so it stays on what it hides through zoom, tilt, cuts and speed changes. Overlaps are allowed.
- MASK-3. Applied in the Metal scene shader before zoom and 3D tilt, and kept active across `composed`, `cursor`, and `clean` render layers so preview, MP4, GIF, and `render --frame/--frames` all redact consistently.

**Several aspects (ASP)**

- ASP-1. 4:3 and 3:4 next to 16:9, 1:1 and 9:16.
- ASP-2. Shared by all aspects: clips, audio, zoom, tilt and mask timing, and when the camera switches mode. Stored per aspect: camera position, size and crop.
- ASP-3. One export action (GUI and CLI) writes every selected aspect. The files have the same frame count, frame rate and audio, so captions and animation timings made for one fit the other.
- ASP-4. Optionally also export the uncropped camera with the same cuts and timing, for use in other graphics.

Every operation here follows the same rules as the rest: a CLI equivalent, one write path, shared undo, one renderer.

## 6. Non-functional requirements

- NFR-1. macOS 15 or later. Native Swift. No cross-platform layer.
- NFR-2. Preview and export results must match (same renderer).
- NFR-3. Every CLI write is validated before it changes the project. Invalid input returns an error and leaves the project unchanged.
- NFR-4. The app stays responsive while an agent sends commands, and the GUI reflects changes live.

## 7. Architecture

### 7.1 Components

| Component | Type | Responsibility |
|---|---|---|
| `LaochenCore` | Library | Project model, edit operations, validation, undo, time map, package I/O |
| `LaochenCapture` | Library | Screen, audio, camera and cursor recording |
| `LaochenRender` | Library | Metal renderer and export |
| `LaochenIPC` | Library | Socket protocol, client and server |
| `LaochenStudio.app` | macOS app | GUI. SwiftUI for the app shell, AppKit for the timeline. Hosts the IPC server and owns the capture permission |
| `laochen` | CLI | Thin client. Sends commands to the app over IPC |

Technology:

- ScreenCaptureKit for capture.
- Metal for rendering. Preview and export use the same renderer.
- VideoToolbox/AVFoundation for hardware encoding.
- SwiftUI for the shell and AppKit for the timeline.

### 7.2 CLI to app IPC

- macOS screen-recording permission (TCC) is granted per app. So the `laochen` CLI never captures anything itself. It sends every command to the running `LaochenStudio.app` over local IPC.
- If the app is not running, the CLI starts it in the background without a window, waits until it is ready, then sends the command.
- All changes go through one path inside the app: validate, apply to the project, push onto the undo history, persist, notify the UI. This gives no write conflicts and one shared undo history.
- IPC is a local Unix domain socket.
- Every response is structured so the CLI can print it as `--json`.

### 7.3 Project package layout

A folder package `Name.laochen/` that Finder shows as a single file:

```
Name.laochen/
  project.json      timeline, zoom segments, tilt segments, cursor settings,
                    background, export settings
  screen.mov        screen video (source)
  mic.wav           microphone audio (source), optional
  system.wav        system audio (source), optional
  camera.mov        webcam video (source), optional
  cursor.jsonl      cursor positions, clicks, key events, with timestamps (source)
  checkpoints/      named snapshots of project state
```

- Source files (`screen.mov`, `camera.mov`, `mic.wav`, `system.wav`, `cursor.jsonl`) are never modified after recording.
- Agents may read any of these files directly. They must write only through the CLI, which validates every change.
- A checkpoint stores a copy of the project state only, since sources never change.

### 7.4 Live updates

- `project.json` is the source of truth. The app is the only writer.
- When the app applies a change (from the GUI or from a CLI command), the timeline, preview and inspector update immediately.
- The user sees an agent's edits appear live and can edit by hand afterwards. Hand edits and agent edits are the same kind of change in the same history.
- The app also watches the package on disk. Direct edits to `project.json` made outside the CLI are not supported (agents must use the CLI). When it happens, the app offers to reload the file or keep its own version.

### 7.5 Source-to-timeline time map

The timeline is made of clips that point to ranges of the source files, possibly with a speed factor. Because of cuts, deletions and speed changes, a moment in the source recording is not the same as a moment on the timeline.

- `laochen timemap` exposes the mapping in both directions.
- Source to timeline: for a source time, return the timeline time, or report that the moment has been cut out.
- Timeline to source: for a timeline time, return the source time and the speed at that point.
- Whole map: return the list of segments (source range, timeline range, speed), so an agent can convert many findings at once.
- Typical use: the agent transcribes `mic.wav` (source time), finds that a repeated take is at source 41.0 to 55.5, asks `timemap` where that is on the timeline, then issues delete-range edits. (Times here are illustrative.)
- The map must be consistent with what the renderer shows. It is computed from the same project data.

## 8. CLI command overview

The CLI covers all GUI operations. See `laochen <group> --help` for every flag.

Global conventions:

- `--json` on every command: machine-readable output. Without it, human-readable output.
- Errors: non-zero exit code, and with `--json` an object `{ "ok": false, "error": { "code": "...", "message": "...", "hint": "..." } }`.
- `--project <path>` selects a project. Default is the project currently open in the app.
- Times are accepted as seconds (`12.5`) or `mm:ss.ms`. Whether times refer to timeline or source time is stated by the command; a `--source` flag selects source time where it makes sense.
- Every write command is one undoable step.

### record

```
laochen record start [--display <id> | --window <id|title> | --area x,y,w,h]
                     [--mic [device]] [--system-audio] [--camera]
                     [--out <Name.laochen>] [--json]
laochen record stop [--json]
laochen record status [--json]
laochen record list-targets [--json]     # displays and windows that can be recorded
```

`start` returns the project path. `stop` returns the project path and triggers auto-zoom generation.

### project

```
laochen project new [name]
laochen project open <path>
laochen project info                     # name, durations, tracks, settings summary
laochen project tracks                   # absolute file paths of each source track
laochen project dump                     # full project snapshot in one JSON call
laochen project moments [--kind click|zoom|tilt|all] [--from <t>] [--to <t>] [--source] [--dedupe <s>]
laochen project batch <file|-> [--stop-on-error]
laochen project group list | set | clear | rename
laochen project close
```

`tracks` returns: screen video, mic audio, system audio, cursor/click events, each with its file path (or null if absent).

### timemap

```
laochen timemap segments                          # full map: source range, timeline range, speed
laochen timemap to-timeline <source-time> [...]   # source time(s) -> timeline time(s) or "cut"
laochen timemap to-source <timeline-time> [...]   # timeline time(s) -> source time(s) and speed
```

### edit

```
laochen edit split <time>
laochen edit delete-range <start> <end> [--source] [--ripple]
laochen edit trim <clip> [--start <t>] [--end <t>]
laochen edit speed <start> <end> <factor>
laochen edit idle [<start> <end>] [--mode speed-up|cut] [--min-duration <s>] [--factor <n>]
laochen edit list                                         # clips with ids and ranges
```

`--source` means the times are source times (converted with the time map). `--ripple` closes the gap after deleting.

### zoom

```
laochen zoom list
laochen zoom add <start> <end> --at x,y --scale <n> [--ease ...]
laochen zoom update <id> [--start <t>] [--end <t>] [--at x,y] [--scale <n>]
laochen zoom remove <id>
laochen zoom regenerate [<start> <end>]     # regenerate from clicks and typing
```

### camera

```
laochen camera list
laochen camera add <start> <end> --mode full|hidden
laochen camera update <id> [...]
laochen camera remove <id>
laochen camera set [--at x,y] [--size <n>] [--aspect <a>] [--mirror] [--roundness <n>]
```

### tilt

```
laochen tilt list
laochen tilt add <start> <end> [--rotate-x <deg>] [--rotate-y <deg>] [--rotate-z <deg>]
                 [--perspective <n>] [--scale <n>] [--offset-x <n>] [--offset-y <n>]
                 [--ease ...] [--source]
laochen tilt update <id> [--start <t>] [--end <t>] [--rotate-x <deg>] [--rotate-y <deg>]
                    [--rotate-z <deg>] [--perspective <n>] [--scale <n>] [--offset-x <n>]
                    [--offset-y <n>] [--ease ...] [--source]
laochen tilt remove <id>
```

### cursor

```
laochen cursor set [--smoothing <0..1>] [--size <scale>] [--click-effect none|ripple|...] [--hide]
laochen cursor get
```

### style

```
laochen style set [--background <color|gradient|image path>] [--padding <n>]
                  [--corner-radius <n>] [--shadow <spec>]
laochen style get
```

### undo, redo

```
laochen undo [--steps <n>]
laochen redo [--steps <n>]
laochen history                    # list recent undo steps
```

### checkpoint

```
laochen checkpoint create <name> [--note <text>]
laochen checkpoint list
laochen checkpoint restore <name>
```

### apply (batch)

```
laochen apply <edits.json|-> [--dry-run]
```

Runs all operations as one atomic, undoable step. Example:

```json
{
  "label": "rough cut",
  "ops": [
    { "op": "edit.delete-range", "start": 12.0, "end": 19.5, "source": true, "ripple": true },
    { "op": "edit.speed", "start": 40.0, "end": 50.0, "factor": 2 },
    { "op": "zoom.remove", "id": "z3" }
  ]
}
```

`op` names mirror the CLI commands. `--dry-run` validates and reports what would change without applying.

### render

```
laochen render --frame <time> --out x.png [--width <px>] [--aspect <a>]
               [--layer composed|cursor|clean] [--source]
laochen render --frames <times|auto[:N]> --out grid.jpg [--columns <n>] [--width <px>]
               [--aspect <a>] [--layer composed|cursor|clean] [--source]
laochen render --from <t> --to <t> --every <s> --out sheet.jpg [--columns <n>] [--width <px>]
               [--aspect <a>] [--layer composed|cursor|clean] [--source]
```

Renders one moment (PNG/JPEG) or a contact sheet grid (capped at 25 frames) with the same renderer. Used by agents to check their work.

### export

```
laochen export --out video.mp4 [--format mp4|gif] [--codec h264|hevc] [--aspect 4:3,3:4]
               [--resolution <WxH>] [--width <px>] [--fps <n>] [--range <start> <end>]
               [--layer composed|cursor|clean] [--camera-out cam.mp4] [--no-wait]
```

Reports progress and the final file path. For `--format gif`, `--fps` is 1–30 (default 12), `--width` is 160–1920 (default 900), `--aspect` takes a single aspect, and `--layer` selects `composed` (default), `cursor`, or `clean`; `--codec`, `--resolution`, multi-aspect, and `--camera-out` apply to MP4 only.

### act

```
laochen act run <file|->                                # execute a JSON action script sequentially
laochen act move <x> <y> [--duration <s>] [--arc <n>]
laochen act click [<x> <y>] [--right | --double] [--duration <s>]
laochen act drag <fromX> <fromY> <toX> <toY> [--duration <s>]
laochen act scroll <dy> [--dx <n>] [--at x,y] [--duration <s>]
laochen act type <text> [--wpm <n>]
laochen act key <key> [--modifiers cmd,shift,alt,ctrl]
laochen act wait <seconds>
```

Runs human-like mouse movement, scrolling, typing and key events inside `LaochenStudio.app` using global screen coordinates (points). Requires Accessibility permission.

### Other

```
laochen app start | quit | status    # control the background app
laochen --help, laochen <group> --help
```

## 9. `project.json` example

A shortened example.

```json
{
  "schemaVersion": 1,
  "name": "Feature demo",
  "sources": {
    "screen": { "file": "screen.mov", "size": [2560, 1440], "fps": 60, "duration": 93.4 },
    "mic": { "file": "mic.wav" },
    "system": { "file": "system.wav" },
    "cursor": { "file": "cursor.jsonl" }
  },
  "timeline": {
    "clips": [
      { "id": "c1", "sourceStart": 0.0, "sourceEnd": 12.0, "speed": 1.0 },
      { "id": "c2", "sourceStart": 19.5, "sourceEnd": 40.0, "speed": 1.0 },
      { "id": "c3", "sourceStart": 40.0, "sourceEnd": 50.0, "speed": 2.0 }
    ]
  },
  "zoomSegments": [
    { "id": "z1", "start": 3.2, "end": 6.0, "center": [0.42, 0.31], "scale": 2.0,
      "origin": "auto" }
  ],
  "tiltSegments": [
    { "id": "t1", "start": 0.0, "end": 4.0, "rotateX": 8, "rotateY": -12, "rotateZ": 0,
      "perspective": 0.5, "scale": 1.0, "offsetX": 0.0, "offsetY": 0.0, "ease": "inOut" }
  ],
  "cursor": {
    "visible": true,
    "smoothing": 0.6,
    "size": 1.2,
    "clickEffect": "ripple"
  },
  "style": {
    "background": { "type": "gradient", "colors": ["#1f2937", "#4b5563"] },
    "padding": 0.08,
    "cornerRadius": 16,
    "shadow": { "radius": 40, "opacity": 0.4, "offsetY": 20 }
  },
  "audio": {
    "mic": { "gain": 0, "muted": false },
    "system": { "gain": 0, "muted": false }
  },
  "export": {
    "codec": "hevc",
    "aspect": "16:9",
    "resolution": [1920, 1080],
    "fps": 60
  }
}
```

Notes:

- Clips reference source time and carry a speed. The timeline position of a clip is derived from the order and durations of the clips. This is what makes the time map computable.
- Zoom centers are normalized (0 to 1) so they do not depend on resolution.
- Items that can be edited individually have stable `id`s so the CLI can refer to them.
- Zoom segments and tilt segments are anchored to **source time**, not timeline time, so cuts and speed changes don't shift them out of place. The CLI accepts timeline time and converts it with the time map (or source time with `--source`).
- `origin` on a zoom segment records whether it was auto-generated or added by hand, so `regenerate` can replace auto segments without touching manual ones.
- `schemaVersion` allows later migrations.

`cursor.jsonl` is one JSON object per line, for example:

```
{"t":1.532,"type":"move","x":812,"y":440}
{"t":1.980,"type":"click","button":"left","x":812,"y":440}
{"t":2.400,"type":"key","modifiers":["cmd"]}
```

Typed characters are never recorded, only that a key went down.

## 10. Non-goals (not in v1)

- Virtual camera moves (dolly, orbit, depth of field).
- Device mockups.
- ProRes export. (Video export is MP4 H.264/HEVC; animated GIF export is supported via CLI/IPC.)
- MCP server.
- Built-in transcription, silence detection, scene analysis, or any built-in AI model.
- General-purpose desktop automation platforms. (`laochen act` is scoped to demo recording via Accessibility-gated scripts.)
- Windows, Linux, or any platform other than macOS 15+.
- Accounts, billing, cloud sync, backend services.

## Implementation notes

- Window snapshots support an optional point-coordinate grid; style batches accept named wallpapers in one undo step.
- Action execution raises and checks the target before and after approval, fails closed if it remains obscured, and reports recording source times. Cursor recording excludes clicks on the app’s own windows.

### Project and editing

- IPC is a Unix domain socket: `~/Library/Application Support/LaochenStudio/laochen.sock`, mode 0600, newline-delimited JSON. `LAOCHEN_SUPPORT_DIR` overrides the folder.
- Zoom segments and tilt segments are stored in source time. `zoom list` and `tilt list` also show timeline time, or null when the segment was cut.
- `edit delete-range` always ripples. `--no-ripple` (leaving a gap) returns `not_supported`.
- `edit trim <clip> --start/--end` take source times (the clip's new edges) and can extend a clip back out.
- A checkpoint stores a copy of the project state (`checkpoints/<name>.json`), and restoring one is a single undoable step.
- Zoom segments may not overlap, and tilt segments may not overlap (validation errors `zoom_overlap`, `tilt_overlap`).
- Items get ids from per-kind counters stored in `project.json` (`idCounters`), so an id is never reused after a delete.

### Recording

- `laochen record start` creates the package itself. `project new` needs `--from-video`. The new package has no `project.json` while recording (a project needs a video duration): it holds `checkpoints/`, the growing files and a `recording.json` marker, and `record stop` writes `project.json` (one clip over the whole recording) and deletes the marker. A crash mid-recording leaves a package without `project.json` and an unfinalized `screen.mov`; there is no recovery command yet.
- Capture library `LaochenCapture` (ScreenCaptureKit, AVFoundation, event taps), separate from `LaochenCore`, which stays free of capture code.
- Video: `screen.mov`, HEVC by default (`--codec h264` available), 60 fps target, native pixel size (even dimensions), BT.709 / sRGB, `showsCursor = false`. Frames are re-stamped onto the recording clock. Window recordings keep the window's size at start; if the window resizes the stream scales to the original size.
- Audio: `mic.wav` and `system.wav` are 32-bit float WAV at the device rate (system audio 48 kHz stereo). They are written already aligned: padded with silence at the start and in any gap, trimmed before time zero, padded at the end to the video length. So `project.json` needs no start offsets and none are stored. The microphone comes from SCStream's microphone output (macOS 15), on the same clock as the video.
- `--mic` takes an optional device id (`--mic` alone = default microphone). swift-argument-parser has no optional-value options, so the CLI rewrites a bare `--mic` to `--mic default` before parsing. `list-targets` also lists microphones.
- `record pause` / `record resume` are implemented: the paused stretch is removed from video, audio and cursor events. Extra commands: `record permissions` (state of screen recording, microphone, accessibility, input monitoring; never prompts). `app quit` is refused with `recording_active` while recording.
- `--area x,y,w,h` is in points from the top-left of the chosen display (`--display`, default: the display under the pointer). Windows are matched by id or by a part of the title or app name; several matches are an error that names them.
- Permissions: a missing screen-recording grant returns `permission_denied` with a hint naming the System Settings pane and the app path (`record start` also triggers the macOS prompt once). Key events use a listen-only CGEventTap when Input Monitoring or Accessibility is granted; otherwise NSEvent global monitors give mouse, click and scroll only, a warning is returned by `record start`/`stop` and `record status`, and `cursor.jsonl` meta has `keyEventsCaptured: false`.
- Key events store only that a key went down (auto-repeat ignored), the modifier flags (`cmd`, `shift`, `option`, `control`) and, for return, tab, escape, delete, forward delete and the arrows, a `special` name. Typed characters are never read or stored.
- `cursor.jsonl` format: first line `{"type":"meta", captureSize, area, scale, source, keyEventsCaptured, cursorShapesCaptured}`; events `move`, `click` (`button`, `state` down/up), `scroll` (`dx`, `dy`), `key`, `cursor` (`shape`: arrow, ibeam, pointingHand, closedHand, openHand, crosshair, resizeLeftRight, resizeUpDown, notAllowed, contextMenu, other). Positions have `x`,`y` (video pixels, top-left) and `nx`,`ny` (0 to 1, outside the range when the pointer was outside the captured area). Moves are throttled to about 120 Hz. For window recordings the window frame is polled at 20 Hz so `nx`,`ny` follow a moving window. Cursor shapes are polled at 30 Hz with `NSCursor.currentSystem` (best effort, unverified on a real recording).
- Auto-zoom (`AutoZoomParameters`, all defaults in one struct): clicks (button down) and typing bursts (at least 3 keys without cmd/control, gaps under 1.0 s) are clustered when closer than 1.5 s in time and 0.3 of the frame in space; a segment starts 0.4 s before the first action, ends 0.8 s after the last, lasts at least 1.2 s, scale 2.0 (reduced to fit the activity's bounding box at 85% of the view, no zoom when that is below 1.4), centered on the centroid and clamped so the zoomed rectangle stays in frame. Typing is placed at the last known pointer position. Overlaps with a neighbouring segment are resolved by shortening the earlier one, else dropping the later. Segments are stored with `origin: auto`; `zoom.add` gained an optional `origin` field for this. `zoom regenerate [<start> <end>] [--source]` replaces only auto segments intersecting the range, never touches or overlaps manual ones (drafts are cut around them), as one undo step. `record stop` runs it and reports `autoZoom` in its result; its history entry is "auto-zoom".
- Idle compression (`IdleParameters`): input activity is any move, click, scroll or key; cursor shape changes do not count. A stretch with no input for longer than `--min-duration` (default 2 s) is idle, minus 0.25 s kept at normal speed beside real input; the recording start and end are unpadded boundaries. `edit idle` emits `edit.speed` (default 8x, skipped where a clip is already that fast) or `edit.delete-range` ops in source time, so footage already cut is ignored and the whole run is one undo step. `--list` reports the ranges and the seconds saved without changing anything. Cutting all footage fails with `empty_timeline` and changes nothing.
- Human-like demo director (`laochen act`): pure trajectory, Fitts-law duration, hover pause, natural WPM typing, and smooth scroll math live in `LaochenCore/HumanMotion.swift` (`ActionStep` validates bounds for `move`, `click`, `doubleClick`, `rightClick`, `drag`, `scroll`, `type`, `key`, `wait`). `LaochenCapture/ActionRunner.swift` executes scripts sequentially in one `act.run` IPC call via `CGEvent` (90 fps Bézier cursor path, default `coordinateSpace: "screen"` in global points, default arc `0.12`, default scroll duration `0.45 s`, default typing `68` WPM). Optional `targetWindow` (`--window "<id|title|app>"`) activates the target window before prompting, supports `coordinateSpace: "window"` (normalized `0...1` coordinates relative to the window frame), and re-checks existence/drift (default 24 pt threshold) after approval before sending any events. When using `type` actions with ASCII text, switch macOS to an English input source first to avoid Chinese IME interception. It is strictly gated by `Permissions.accessibility()` (returning `permission_denied` if not granted) and returns `ActionRunReport` (`steps`, `duration`, `endX`, `endY`).
- Error codes: `permission_denied`, `already_recording`, `not_recording`, `recording_active`, `target_not_found`, `capture_failed`, `no_cursor_data`.
- Projects imported with `--from-video` have no `cursor.jsonl`, so `zoom regenerate` and `edit idle` answer `no_cursor_data` for them.
- ScreenCaptureKit only delivers frames when the screen changes, so `screen.mov` is variable frame rate (about 20 fps on a mostly static screen) and `ffprobe` reports the video stream about 0.2 s shorter than the project duration, which comes from the container (`VideoProbe`).

### Rendering and export

- `LaochenRender` (Metal, AVFoundation); pure composition code lives next to it and is tested without a GPU. Shaders are compiled at runtime from a source string, so `swift build` does not need the Metal toolchain.
- Zoom: a camera zoom on the composition (the background stays fixed). Scale `s` shows `1/s` of the card width. Zoom segments are source-anchored; a segment with parts cut out is mapped to the timeline span of what is left.
- Tilt: non-overlapping segments mapped from source time onto the timeline (`TiltTrack`). Outside any segment the card is flat. Entering a segment eases into its pose (default 0.45 s, clamped to half the segment length) and holds; leaving eases back to flat. Segments within 0.15 s on the timeline bridge directly between poses using the incoming segment's `ease`. `rotateX > 0` tilts the top away, `rotateY > 0` turns the right edge away, `rotateZ` rotates in the plane (each within +/-60°). `perspective` 0 is orthographic; 1 is a close camera (distance = card width). `scale` is 0.4 to 4.0 (default 1.0); `offsetX`/`offsetY` are -1 to 1 (default 0).
- Cursor: smoothed with a critically damped spring (`omega = 80 * 0.06^smoothing` rad/s; smoothing 0 = raw), simulated at 240 Hz over the whole track so any frame is a pure function of time. Cursor art (arrow, I-beam, hand, crosshair) is drawn from vector paths at runtime; `closedHand`/`openHand` use the hand, other shapes the arrow. The click effects are `ripple` (ring) and `pulse` (disc), 0.55 s. A press shrinks the cursor a little. Cursor position is normalized to the card, so it follows zoom and tilt.
- Aspect: `AspectRatio.source` (`"原比例"`) follows the recorded screen aspect alongside `16:9`, `4:3`, `1:1`, `3:4` and `9:16`. The screen card is fitted into the canvas minus padding (padding is a fraction of the SHORT side). In 9:16 and 1:1 the card fits the width and the background fills the rest; zooms still center on the zoom center, blended 50% toward the smoothed cursor on canvases narrower than 1.3:1 so the pointer stays in view. Named resolutions are the short side (`1080p` with 9:16 is 1080x1920).
- Export: constant fps (whole number, 1 to 120), BT.709 tags, bitrate from pixel count (HEVC 0.05, H.264 0.08 bits per pixel per frame). `export` overwrites the output file. Exports run as host jobs on a snapshot of the project; the CLI polls `export.status` and prints progress to stderr (JSON lines with `--json`), the result goes to stdout. `export --no-wait`, `export status [--job]`, `export cancel [--job]` exist. `app quit` is refused while an export runs.
- Export audio: mic and system mixed with `project.audio` gain (dB) and mute; clips up to 2x are time-stretched keeping pitch, clips faster than 2x are SILENT (idle compression at 8x would otherwise be noise); the result says so in `audioNote`. Audio is padded or trimmed to the video length.
- Animated GIF export (`GifExporter`, IPC `export.gif`, CLI `laochen export --format gif`): uses the same `ProjectRenderer` and `ImageIO` (`UTType.gif`, infinite loop, atomic temp-file write). Defaults: `fps` 12 (allowed 1–30), `width` 900 (allowed 160–1920), `layer` `composed` (`cursor` and `clean` also supported), optional timeline `range` and single `aspect`, shutter `shutterFraction / fps`.
- `render --frame` defaults to 1280 px wide (720 for 9:16) so the PNG is cheap to look at; `--width` and `--aspect` override. The result reports the source time, zoom and tilt at that moment.
- Image backgrounds are read from `style.background.path` (absolute, or relative to the package).
- Gaps: no gradient angle option, one linear 135-degree gradient; cursor shapes from real recordings are unverified.

### App and GUI

- App structure: the app is a SwiftUI `App` (`MenuBarExtra`, menu commands) with an AppKit-managed editor window and record HUD. Code lives in the library `LaochenStudioKit`; `LaochenStudio` is a one-line executable. The CLI starts the app with `--background` (accessory, no window); opening it normally, a `.laochen` document or the Dock icon makes it a regular app.
- `project.json` changed on disk: the host's in-memory project stays the truth and is never replaced silently. The package folder is watched; a change that is not the host's own last write and decodes to a different valid project shows a small capsule with Reload and Keep mine. Reload applies the disk version as one undoable step ("reload from disk"). Keep mine writes the host version back over the file. An unreadable file shows the capsule without Reload. Any later host write replaces the file, which also clears the offer.
- History: each undo step has an author (`user`, `agent`, `cli`). IPC `author` is optional (default `cli`); the CLI forwards `LAOCHEN_AUTHOR`. Checkpoints do not record an author.
- Op `audio.set` (gain dB -60...12, mute per track) and `laochen audio set`.
- Recording HUD windows are excluded from the capture by title (`CaptureTargets.hudWindowTitles`). The mic toggle shows a real level (AVAudioEngine tap while idle); the system audio toggle only animates.
- `laochen act` approval HUD (`ActApprovalHUDController`, window title `LaochenActApprovalHUD`, `sharingType = .none` and excluded from captures): before posting any `CGEvent`, `act.run` validates the script, estimates exact total duration and action summary via `HumanMotion.estimate(steps:from:)`, and opens a native top-right non-activating `NSPanel` (`.statusBar` level) asking the user to click **允许接管** (Approve — Return/Enter never auto-approves) or **拒绝** (`Esc`). Denial returns `user_denied`; no response within 60 s returns `approval_timeout` without touching pointer or keyboard. Once approved, the HUD switches to a compact countdown capsule (`AI 演示中 · 剩余 Xs`) with **停止 / Esc** cooperative cancellation (`ActionCancellationToken`, returning `action_cancelled`). CLI `act` commands use an extended IPC timeout (`300s` for `act run`, `180s` for single-step commands).
- Agents: Claude Code (`claude`), Codex (`codex exec --json`, run with `-s danger-full-access` because the sandbox blocks the Unix socket the CLI needs) and Antigravity (`agy`, `--mode auto`). The Antigravity invocation and its stream format are assumed to match Claude Code's and are not verified. Detection looks on PATH, `~/.local/bin`, `~/.claude/local`, Homebrew, npm/volta/bun/nvm bins.
- The editor window is resizable (min 1100x720).
- Export from the GUI uses a real `Button` with inline error display, an editable filename (`outputName`), and a persisted output folder picker (`laochen.export.outputDirectory`, default `~/Movies/Laochen Studio`), then offers Reveal in Finder.

### Camera motion and look

- Camera: zoom segments are targets for one continuous camera (`CameraPath`), not ramps. Critically damped springs chase the magnification (in log space) and the framing center; the spring frequency comes from the segment's `ease` (Soft about 0.4 s, Snap about 0.28 s). The zoom-out starts 0.35 s before a segment ends (at most 40% of it). Segments less than 1.2 s apart are bridged by a pan instead of dipping to 1x. While fully zoomed out the camera already aims at the next segment, so a zoom grows from its point. Auto segments are a few steady shots planned ahead from the recorded cursor (`ShotPlan`): the path is cut into stretches that fit 55% of the view, each framed on where the cursor spends its time, places it only rushes through are skipped, and a framing is kept while the cursor stays in its middle 60%. A move starts 0.15 s before the cursor leaves and speeds up if the cursor nears the view edge. When a close pair involves a manual segment, the first framing is held until the cursor leaves it (at most until the second starts). Manual segments keep their framing. Every point of the card moves on a straight line between the full view and the settled framing, with a single speed peak; only the settled framing is clamped to the card.
- Motion blur on the card and the cursor: sub-frame exposures across a shutter of 0.35 of a frame, one per 1.5 px of travel, up to 16 for the card and 24 for the cursor. Still frames take one sample. `render --frame` uses the 60 fps shutter.
- Look: compositing in linear light, gradients interpolated in OKLab and dithered, a two-layer shadow (ambient plus contact) from the same `style.shadow` values, and a faint light hairline inside the card edge.
- Cursor: the arrow leans up to 12 degrees against its horizontal motion. Setting `cursor.hideWhenIdle` (default on; older projects decode with it on): the cursor fades out 2 s after the last pointer move or press and fades back in just before the next. `cursor.set` takes `hideWhenIdle`; the CLI flag is `laochen cursor set --hide-when-idle true|false`. Recorded moves more than 0.1 s apart are held, not interpolated, so a still pointer stays still and an agent's teleport glides through the smoothing spring.

### Direct manipulation on the stage

- Principle: what you see is what you get, the UI is the operation. Spatial values are edited where they show. Every gesture is a draft while dragging and one undo step (an ordinary op) on release, so GUI/CLI parity holds at the op level.
- Zoom framing: selecting a zoom segment while paused shows the flat card (no zoom, no tilt) with the segment's framing box, which is exactly what the camera shows once settled (`ZoomFraming`, same `Camera.solve`). Drag the box to move the center (kept where the view stays on the card), drag a corner or pinch to scale (1.1x to 8x, about the center), click elsewhere on the card to re-aim, click off the card or press Esc to leave. Selecting a segment moves the playhead to its middle when it is elsewhere. For auto segments the box is the starting framing; playback then follows the cursor.
- Card: on a flat, unzoomed frame, hovering the stage shows grips on the card edges (padding) and inside the top-left corner (corner radius, 0 to 80); a double-click on the card adds a 2 s, 2x manual zoom looking at that point and selects it.

### Style

- The editor is one docked, light window with a Simplified Chinese UI. There is a 46 pt toolbar (no empty `NSToolbar`; includes a `‹ 项目` back button, editable title, undo/redo/history, `录制` (`⌘R`), `助手` and `导出` (`⌘E`)), the stage well with a 300 pt inspector on its right, and the timeline across the bottom. System blue `#007AFF` marks selection, focus, the playhead and primary buttons (`导出`).
- Video backgrounds come from the Mac or the app bundle: the current desktop picture (the default for new recordings), bundled wallpapers in `Resources/Wallpapers/` (copied into the app by `scripts/build-app.sh`), or `/System/Library/Desktop Pictures`, picked from a thumbnail grid in the Style tab or with `laochen style wallpapers` / `laochen style wallpaper`. The picture is copied into the package (`backgrounds/*.jpg`, at most 4096 px), so the project stays portable. The color swatches are muted (Graphite, Ink, Moss, Clay, Fog, Paper, Slate), and the default without a wallpaper is Graphite.

### Adding on the timeline

- Zooms, tilt segments and camera segments are added on the timeline itself. Hovering free space on the zoom, tilt or camera lane shows a dot where a segment would start; pressing there and dragging draws it (kept inside the free stretch; zooms aim at the mean recorded pointer position) and selects it on release, so the stage or inspector shows it. A plain click adds nothing (it only drops the selection), and Esc during the drag cancels it. Drags on the timeline snap to the playhead, clip edges, cuts, and other segments (7 pt, guide line; Command held drags freely). A segment's body can be dragged to move it (same source length, stopped by its neighbours), and its edges resize it. Delete and the context menu remove segments. Dragging a clip or empty space scrubs the playhead (no range-selection box in `TimelineView`); `Q` / `W` ripple-trim to the playhead (`trimLeft` / `trimRight`); `TimelineBar` includes `重新生成缩放` (disabled when `cursorTrack` is absent).
- The video track shows a filmstrip of the recording; sped-up clips are washed out and striped, with their speed on a label.
- Idle stretches (no pointer or key input, the same detection as `laochen edit idle`) are dimmed on the video track, with a badge showing their length. A click on the badge speeds that stretch up 8x as one undo step; a click on a fast clip's speed label puts it back to normal speed.
- Skimming: while paused, moving the pointer over the timeline shows that moment on the stage; leaving the timeline (or pressing) returns to the playhead. Skimming is off while a zoom is being framed.

### Which display is recorded

- The display under the pointer is the default for the CLI and agents. The compact single-capsule HUD (no inline `cameraList`/`displayList`) opens on the pointer's screen and persists `mic`, `systemAudio`, `camera`, `cameraID`, and `source` via `RecordHUDPrefs` (`suspendCameraPreview` stops capture without clearing the saved camera preference). Multi-display picking uses `DisplayPickerNSView`, window picking uses a visual front-to-back Z-order hover-to-pick `WindowPickerNSView` (`CaptureTargets.sortFrontToBack`), and area selection uses a non-activating `AreaOverlayNSView`. While idle, a split camera pill expands a full-frame live camera preview and device picker drawer above the capsule while keeping the bottom-right `CameraPreviewBubble`; entering/leaving the HUD smoothly morphs the editor window down to the capsule and restores it.
- When Input Monitoring is not granted, the HUD says so (typing makes no zooms without it) and opens the right Settings pane.

### Selection and output

- One selection at a time (zoom segment, 3D tilt segment, camera segment or webcam window, clip, range); Delete acts on it, Esc closes floating panels first and then clears it. Playing clears a zoom selection; a click on a zoomed stage selects that zoom.
- Tilt segments can be selected, moved, resized and deleted. Click and key markers sit under the video track.
- Op `output.set` (aspect including `source`, codec, fps): the stage has an aspect switch, and export settings are saved in the project.
- Inspector: animated `SidebarTabs` (icon + selected-only label) shows persistent tabs `样式` (default `.style`, `photo.on.rectangle`, with Cursor merged in), `摄像头` (when present) and `音频`. `缩放` and `倾斜` are contextual panels entered on selection (with `‹ 返回` restoring `lastPersistentTab`); `ZoomPanel` supports `origin` auto-follow vs manual (`ZoomUpdateOp.origin`) and an interactive `ZoomFocusPreview`. `TiltPanel` shows an interactive `TiltStagePreview` (drag card to orbit, handle to offset, plus scale/perspective/presets/easing), both shadow controls sit in Style, and Agent is only in the toolbar. Export: closing is hidden while exporting, a finished export cannot be re-run by tapping the checkmark, and changing a setting resets it.

### Camera and 4:3 + 3:4 export

- One export writes every chosen aspect, plus an optional plain camera file. Same cut, sound and camera segments; only the layout differs per aspect.
- Webcam recording: toggle in the HUD, floating mirrored preview, `--camera` in the CLI. The largest 4:3 format is used, or 16:9 when the 4:3 ones are under 720 px high. If the camera is lost, the recording goes on.
- Editing: drag and resize the window on the stage (stored for the aspect shown), double-click for full, a camera lane on the timeline, a Camera tab with an interactive real-frame `CameraFocusPreview`, mirror, roundness (default `0.34`), glass `border` (default `true`), `shrinkOnZoom` (default `true`; Metal `webcamFS`, CLI `--border` / `--shrink-on-zoom`) and reset. After a double-click the playhead moves to where full has settled.
- New recordings from the HUD start with the aspects and camera look last chosen in the editor.
- Privacy masks (Track 4): `MaskSegment` (`id`, source-time `start`/`end`, normalized `[x, y, w, h]` `rect`, `style: blur|mosaic` defaulting to `blur`, `intensity` in `0.05...1.0`, smooth `0.22s` fade-in/out clamped to 45% of segment length; overlaps allowed), `mask.add`/`mask.update`/`mask.remove` ops & IPC, `laochen mask list|add|update|remove`, Metal shader frosted isotropic blur (37-tap golden-angle Gaussian disk) & rounded-rect SDF feathering before zoom/tilt across all layers (`composed`/`cursor`/`clean`), Inspector panel, and interactive stage rectangle overlay. Timeline auxiliary lanes (3D tilt / Mask / Camera) are collapsed by default and multi-selectable from the **Tracks** popover in the timeline toolbar (fixed order: Tilt -> Mask -> Camera; preview/export remain active when collapsed).

### Project library
- The window opens on a library when no project is shown: every package in the projects folder plus recently opened ones stored elsewhere (`recents.json` in Application Support, 20 at most, missing ones pruned), newest change first, grouped Today / Yesterday / This Week / This Month / per month. Each card is a styled poster frame from the one renderer (a quarter into the timeline, cached in `~/Library/Caches/LaochenStudio/Thumbnails` by path and `project.json` change time), the duration, date, size and zoom count. Search matches every word of the name.
- Card actions: click selects, double-click or Return opens, a click on the selected card's name or the context menu renames, Duplicate, Show in Finder, Move to Trash (Cmd-Delete). Dropping a `.laochen` opens it; dropping a .mov/.mp4/.m4v makes a project from it in the projects folder.
- States: `ready`, `recording` (the package being recorded into), `incomplete` (no `project.json`: a recording that did not stop; it can be revealed or trashed, not opened), `unreadable`.
- Rename changes both the project name and the folder (`<name>.laochen`). It is a file operation, not an undo step: an open project is moved with its session and undo history, and the new name is written into every history step so undo never brings the old one back. Refused while the package is recorded into, while an export runs, or while the in-app agent edits it. Duplicate copies next to the original as "<name> copy" (an APFS clone) and does not open it. Trash goes to the macOS Trash; an open project is closed first. `project trash` always needs an explicit path.
- The projects folder (where new recordings go) defaults to `~/Movies/Laochen Studio` and can be changed from the library's folder menu.
- The editor toolbar has a Projects button back to the library and an editable title. File menu: Open Recent, Projects (Shift-Cmd-L), Close Project (Shift-Cmd-W); the Dock menu lists recent projects.
- CLI: `laochen project list [--folder]`, `project rename <name>`, `project duplicate [--name]`, `project trash <path>`.
- Editor performance (measured on a 3024x1964 HEVC recording, keyframes every 2 s): a jump in the video costs 50-120 ms of decoding, so the preview renders on a background queue and keeps only the newest request; the decoder starts 0.15 s before a jump target (1 s cost about 50 ms more). Playback and drags keep the main thread under one frame (timer latency p95 under 3 ms, debug and release): the timeline redraws only what changed, labels and icons are cached images, and SwiftUI views do not observe the playhead or the whole project.

### Replaceable core media tracks
- Fixed three-track model (Screen, Camera, Audio: `mic`/`system`), not an arbitrary multi-track NLE. Each track supports whole-track and source-time-range non-overlapping overrides (`TrackOverride`) referencing immutable cloned assets stored in the package's `media/` directory (`MediaAsset`).
- Replacing `screen` with another `.laochen` package clones both its `screen.mov` and `cursor.jsonl`; `effectiveCursorTrack` splices cursor tracks per slot so replaced external videos without cursor data never inherit stale pointer/click events. `zoom.regenerate` evaluates the effective cursor track.
- Fit-to-slot modes: `speed` (linear rate to fill the slot exactly), `trim` (1x, trims or falls back after media ends), `hold` (1x, trims or freezes last frame / silence).
- All writes go through `ProjectSession` / `Router` (`track.list`, `track.replace`, `track.revert`, `track.clear`; `laochen track ...` and `laochen apply` ops `track.replace` / `track.revert` / `track.clear`), with shared undo/redo and checkpoints. Live preview, PNG/contact-sheet renders, MP4 export, native Metal GIF export, and audio mix export (`>2x` silence rule preserved) all read from the active overrides.
