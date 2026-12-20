<div align="center">

<img src="docs/assets/icon.png" width="112" height="112" alt="Laochen Studio" />

# Laochen Studio
<sub>老陈录屏 · 开源的 macOS 录屏与自动演示基础设施</sub>

**同时面向人类与 AI Agent 的开源录屏和自动演示基础设施。**

[English](README.md) · 简体中文

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](#快速开始)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](#快速开始)
[![Metal](https://img.shields.io/badge/Renderer-Metal-5E5CE6?style=flat-square)](#架构设计)
[![v0.6.0](https://img.shields.io/badge/v0.6.0-6.8%20MB%20DMG-34C759?style=flat-square)](#快速开始)
[![MIT License](https://img.shields.io/badge/License-MIT-007AFF?style=flat-square)](LICENSE)

<br />

<img src="docs/assets/laochen-act-demo.gif" width="880" alt="Laochen Studio 由 laochen act 自动驱动并经原生 Metal 导出的演示 GIF" />

<sub>这段 15 秒 Demo 完全由 <code>laochen act</code> 驱动光标、输入与滚动，自动缩放并直接用原生 Metal 导出 GIF——零人工干预、无 ffmpeg。</sub>

</div>

---

**v0.6.0 核心更新**

- **UV 空间动态隐私打码（Track 4）：** 默认磨砂柔焦模糊、可选马赛克，0.22 秒平滑淡入淡出，支持动态位置关键帧追踪（`--end-rect` / `--keyframes` 及画布关键帧编辑）。在 Zoom 与 3D 倾斜之前施加于源 UV 空间绝不漂移，`clean` / `cursor` / `composed` 三层均生效，防 API Key、IP、邮箱泄密。
- **AI 控屏安全机制（`laochen act`）：** 执行前估算总耗时并在右上角弹出原生审批浮窗（`sharingType = .none` 不录进画面、必须鼠标点击「允许接管」防回车误触、60 秒未确认自动取消）；执行中切换为倒计时条，随时按 `Esc` 在 50 ms 内中止；支持 `--window` 窗口相对坐标与 24 pt 漂移中止。
- **极轻量原生 macOS 体积：** Swift 6 + Metal + 硬件 HEVC，`v0.6.0` arm64 安装包仅约 **6.8 MB DMG / 6.1 MB ZIP**（没有动辄百 MB 的 Electron）。原生 Metal GIF 已同时支持 **GUI 导出面板**与 **CLI 异步进度/取消**，MP4/GIF 均采用临时文件原子替换防误删。
- **菜单一键安装 CLI：** 打开 App 后直接点 **`Laochen Studio → 安装命令行工具 (laochen)…`** 即可完成配置。

---

## 为什么做这个项目

写完功能后反复录 Demo、剪气口、压 GIF 很费时间。市面上大多数 macOS 录屏工具只面向鼠标手动剪辑，或者在封闭导出流程里套一层云端模型。

**Laochen Studio** 把每次录制存成干净的 `.laochen` 项目包，通过本地开放协议暴露给图形界面与外部 Agent。**零内置模型、零 API Key**——直接接入你手头已有的 **Claude Code**、**Codex**、**Antigravity** 或 **Orca**，共享同一套进程内会话。

---

## 四个核心差异

### 1. `laochen act` —— 类人 AI 演示导演
写完代码后，一句话让 AI 一次性跑完完整演示脚本，录制过程中**零 LLM 思考停顿**。`laochen act` 在 `LaochenStudio.app` 宿主进程内执行（复用 macOS 辅助功能权限），按二次 Bézier 曲线轨迹、Fitts 定律时长与五次缓动发真实 `CGEvent`，支持悬停停顿、自然 WPM 打字和平滑像素滚动。`CursorRecorder` 全程记录轨迹，停录后直接触发 `AutoZoom` 与点击波纹。

```sh
# 查权限并获取目标窗口的全局屏幕坐标 [x, y, width, height]
laochen record permissions --json
laochen record list-targets --json

# 启动录制 → 连续执行脚本 → 停止录制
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

支持的 `action`：`move`、`click`、`doubleClick`、`rightClick`、`drag`、`scroll`、`type`、`key`、`wait`（也提供单步子命令如 `laochen act click`、`laochen act scroll`）。传入 `--window` 可使用窗口相对坐标并启用 24 pt 漂移中止；每次执行前都会弹出不入画的右上角审批浮窗（鼠标点击「允许接管」，60 秒自动取消，执行中按 `Esc` 可在 50 ms 内中止）。

### 2. 原生 Metal GIF 导出与分层抽帧检查
直接复用与实时预览、MP4 导出完全一致的 Metal 渲染器生成动画 GIF，**无需 ffmpeg**。同时提供一次调用即可看清全片或提取干净截图的工具链：

```sh
# 一次性拉取项目快照与去重后的交互时刻
laochen project dump --json
laochen project moments --kind click --json

# 生成全片拼图（Contact Sheet）、区间扫描或单帧高清截图
laochen render --frames auto --out /tmp/grid.jpg --json
laochen render --from 0 --to 18 --every 3 --layer clean --out /tmp/sheet.jpg --json
laochen render --frame 6.5 --source --layer cursor --width 1280 --out /tmp/check.png --json

# 导出原生 Metal GIF（width 160-1920，fps 1-30，单画幅；支持 --no-wait / status / cancel）
laochen export --format gif --range 0 18 --fps 12 --width 900 --layer composed --out /tmp/demo.gif --json
```

渲染分层（`--layer`）：`composed`（完整成片效果）、`cursor`（纯净画面 + 矢量光标与点击波纹）、`clean`（原始录屏帧，无背景/缩放/倾斜/光标）。隐私打码在三层均生效。

### 3. 单写路径 Unix Socket IPC（56 个方法）
无论是 GUI 拖拽、侧边栏参数、助手面板还是 CLI 调用，所有写操作都经由本地 Unix Socket（`~/Library/Application Support/LaochenStudio/laochen.sock`）进入 `LaochenStudio.app` 宿主会话。人类和 Agent 100% 平权共享同一条 `⌘Z` 撤销栈（`LAOCHEN_AUTHOR=user|agent|cli`）、命名检查点，以及通过 `laochen apply -`（stdin JSON，支持 `--dry-run`）提交的原子级批量编辑。

### 4. 双向 `source-to-timeline TimeMap`
缩放片段、3D 倾斜片段、摄像头片段与光标事件都锚定在**源时间**上。Agent 基于原始轨（`screen.mov`、`mic.wav`、`system.wav`、`cursor.jsonl`）做粗剪或变速时，`timemap` 负责在源时间与时间线时间之间精确双向换算，剪完不错位：

```sh
laochen timemap segments --json
laochen timemap to-timeline 12.0 19.5 --json
laochen timemap to-source 6.5 --json
```

---

## 常规录屏与剪辑能力

常规功能保持克制，UI 与 CLI 都能调用：

- **多源采集与隐私轨道**：支持显示器、窗口（Z 序悬停点选）、自定义区域录制；单胶囊 HUD 内嵌摄像头预览；独立输出 `screen.mov`、`mic.wav`、`system.wav`、`camera.mov` 与脱敏 `cursor.jsonl`（只记修饰键，绝不记输入的字符内容）。
- **自动缩放、矢量光标与静止加速**：基于点击与输入活动自动聚类生成临界阻尼弹簧运镜（支持自动跟随或手动定格）；高分矢量光标与点击波纹/脉冲；`laochen edit idle` 自动加速（`8×`）或剪除无操作片段。
- **3D 倾斜片段**：锚定源时间的非重叠 3D 变换（`rotateX/Y/Z`、透视、缩放倍率、X/Y 偏移），相邻片段平滑过渡。
- **摄像头画中画与样式**：圆角小窗 / `full` / `hidden` 片段切换，支持玻璃边框、缩放时自动缩小；纯色、OKLab 渐变、内置或系统壁纸，自动记忆默认样式。
- **UV 空间隐私打码（Track 4）**：默认磨砂柔焦模糊、可选马赛克，0.22 秒淡入淡出，支持动态关键帧追踪（`--end-rect` / `--keyframes` 及画布关键帧编辑）；在 Zoom 与 3D 倾斜之前施加于源 UV 空间，在 `clean` / `cursor` / `composed` 三层均生效，防 API Key、IP、邮箱泄密。
- **多比例硬件导出**：单次 `export.start` 任务输出 `source`、`16:9`、`4:3`、`1:1`、`3:4`、`9:16`，VideoToolbox H.264/HEVC 最高 4K 120fps（同时支持 GUI 导出面板与异步 CLI 导出原生 Metal GIF），音频变速 `2×` 内保留音高，临时文件原子替换确保失败或取消不误删已有成片。
- **逻辑分组项目库**：界面或 `laochen project batch` 管理分组、重命名、APFS 克隆复制与移入废纸篓，不搬动磁盘文件夹。

<div align="center">
<img src="docs/assets/editor-3d.jpg" width="820" alt="Laochen Studio 编辑器与 Metal 舞台" />
<br />
<sub>实时 Metal 舞台：点击驱动的自动缩放与 3D 倾斜片段。</sub>
<br /><br />
<img src="docs/assets/library.jpg" width="820" alt="Laochen Studio 项目库视图" />
</div>

---

## 架构设计

```mermaid
flowchart LR
    Human["人类创作者 (SwiftUI / AppKit 界面)"] --> Host
    Agent["AI Agent (Claude Code · Codex · Antigravity · Orca)"] -->|"Unix Socket JSON IPC (56 个方法)"| Host

    subgraph Host["LaochenStudio.app 宿主进程"]
        direction TB
        Session["ProjectSession (校验 · 撤销栈 · 检查点)"]
        Core["LaochenCore (数据模型 · TimeMap · HumanMotion · 自动缩放 · 静止检测)"]
        Capture["LaochenCapture (ScreenCaptureKit · ActionRunner · 光标采集)"]
        Render["LaochenRender (Metal 合成器 · GifExporter · VideoToolbox)"]
        Session --- Core
        Session --- Capture
        Session --- Render
    end

    Host -->|"读写"| Pkg[".laochen 项目包 (project.json + 原始源轨)"]
    Render -->|"导出"| Out["4K MP4 (多比例) · 原生 Metal GIF"]
```

- **Agent Skill**：[Resources/Skill/SKILL.md](Resources/Skill/SKILL.md) 完整记录剪辑流程、`laochen act` 与 `laochen apply` 参数规范。
- **应用内助手**：运行前自动创建安全检查点，并向外部 Agent 注入 `LAOCHEN_PROJECT` 与 `LAOCHEN_AUTHOR=agent`。

---

## 快速开始

**环境要求：** macOS 15+，Xcode / Swift 6 工具链（或直接从 Releases 下载预编译 DMG/ZIP）。

**预编译版本放行：** `v0.6.0` arm64 安装包仅约 **6.8 MB DMG / 6.1 MB ZIP**。当前 GitHub Release 的 DMG/ZIP 采用 ad-hoc 签名、暂未做 Apple 公证。首次打开若被 Gatekeeper 拦截（「无法验证开发者」或「已损坏」），终端执行一次放行即可（或在「系统设置 → 隐私与安全性」里点「仍要打开」）：

```sh
xattr -cr /Applications/LaochenStudio.app
```

**安装 `laochen` CLI（推荐）：** 启动 `LaochenStudio.app` 后，直接点菜单栏 **`Laochen Studio → 安装命令行工具 (laochen)…`** 一键安装。手动备选：

```sh
ln -sf /Applications/laochen /usr/local/bin/laochen   # 或 /opt/homebrew/bin/laochen
```

**从源码构建：**

```sh
# 编译全部 Target 并运行 5 组测试套件（Core、IPC、Capture、Render、Studio）
swift build && swift test

# 打包 build/LaochenStudio.app 与 build/laochen CLI
scripts/build-app.sh

# 无弹窗检查权限状态
build/laochen record permissions --json

# 或者直接导入已有视频并导出 4K 成片
build/laochen project new Demo --from-video clip.mov --json
build/laochen zoom add 5 8 --at 0.4,0.3 --scale 2 --source --json
build/laochen export --out /tmp/demo.mp4 --codec hevc --aspect 16:9 --resolution 4k --fps 60 --json
```

<details>
<summary><strong>macOS 权限说明与当前已知限制</strong></summary>

录制与 `laochen act` 都在 `LaochenStudio.app` 内执行，TCC 权限归属该 App Bundle：

- **屏幕与系统音频录制**：录屏、窗口/区域选择与 `--system-audio` 必需
- **辅助功能（Accessibility）**：`laochen act`（发送 `CGEvent`）及记录按键修饰键必需
- **麦克风 / 摄像头**：仅在使用 `--mic` / `--camera` 时需要
- **输入监控**：可选，用于被动记录快捷键修饰键

授权后执行一次 `build/laochen app quit` 使其生效。`scripts/build-app.sh` 会自动选用钥匙串里有效的 **Apple Development** 或 **Developer ID Application** 证书签名，避免每次重编译后权限失效。

当前版本的真实限制（自动化前先留意）：
- `GifExporter` 目前使用 ImageIO 默认 GIF 调色板量化，细微渐变背景可能出现轻微色带；发 X 视频建议直接用 4K HEVC MP4。
- 不加 `--window` 调用 `laochen act` 时仍使用全局屏幕点位坐标（需从 `record list-targets --json` 读取窗口坐标），且不做窗口漂移检测。

</details>

<details>
<summary><strong>仓库目录结构</strong></summary>

```text
laochen-studio/
├── Package.swift
├── LICENSE
├── Sources/
│   ├── LaochenCore/        # 项目模型、TimeMap、HumanMotion、自动缩放、静止检测、编辑操作、项目库
│   ├── LaochenCapture/     # ScreenCaptureKit、ActionRunner、音视频/摄像头写入、光标监听、权限
│   ├── LaochenRender/      # 纯逻辑 FrameComposer、CameraPath、TiltTrack、Metal 渲染与 GifExporter
│   ├── LaochenIPC/         # Unix Socket 换行分隔 JSON 协议
│   ├── LaochenStudioKit/   # 宿主会话、IPC 路由（56 个方法）、SwiftUI/AppKit 界面与录制 HUD
│   ├── LaochenStudio/      # App 入口
│   └── laochen/            # 轻量 CLI 客户端（swift-argument-parser）
├── Tests/                  # Core、IPC、Capture、Render、Studio 测试套件
├── Resources/
│   ├── AppIcon/            # Icon Composer 图标工程与回退 AppIcon.icns
│   ├── Skill/              # 内置 Agent Skill（SKILL.md）
│   └── Wallpapers/         # 内置壁纸
└── scripts/                # build-app.sh、make-icon.sh、采样与快照脚本
```

</details>

## 文档与协议

- [PRD.md](PRD.md) — 产品需求、`.laochen` 格式与实现备忘。
- [Resources/Skill/SKILL.md](Resources/Skill/SKILL.md) — 完整 Agent Skill 与 `laochen apply` 操作参考。
- **License：** [MIT](LICENSE)
