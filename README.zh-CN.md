<div align="center">

<img src="docs/assets/icon.png" width="112" height="112" alt="Laochen Studio" />

# Laochen Studio
<sub>老陈录屏 · 开源免费 macOS 录屏与口播轻剪软件（Screen Studio 开源替代，6.8 MB 原生应用）</sub>

**同步录真人出镜、屏幕操作与人声口播，既能自己在界面里顺手调，也能让手头 AI（Claude Code / Codex / Antigravity / Orca 等）帮你自动去气口、删口误重说、切摄像头与排缩放，且共享同一个可视化时间线与撤销历史。**

[官网](https://studio.chenyuxia.com/zh-cn/) · [English](README.md) · 简体中文

[![官网](https://img.shields.io/badge/%E5%AE%98%E7%BD%91-studio.chenyuxia.com-111111?style=flat-square)](https://studio.chenyuxia.com/zh-cn/)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](#快速开始)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](#快速开始)
[![Metal](https://img.shields.io/badge/Renderer-Metal-5E5CE6?style=flat-square)](#架构设计)
[![v0.6.0](https://img.shields.io/badge/v0.6.0-6.8%20MB%20DMG-34C759?style=flat-square)](#快速开始)
[![MIT License](https://img.shields.io/badge/License-MIT-007AFF?style=flat-square)](LICENSE)

<br />

<img src="docs/assets/editor-3d.jpg" width="880" alt="Laochen Studio 编辑器界面：真人出镜画中画、屏幕录制、3D 倾斜与可视化时间线" />

<sub>真人出镜、屏幕操作与声音在同一块实时 Metal 舞台上同步编排：自动缩放、3D 倾斜、摄像头片段与共享撤销历史一目了然。</sub>

</div>

---

## 为什么做这个项目

做口播教程和产品演示时，最消耗时间的往往不是录制本身，而是录完后一遍遍删气口、剪口误重说、切摄像头、调放大位置。市面上大多数 macOS 录屏工具，要么只能全靠鼠标手动硬剪，要么把素材塞进封闭云端 AI 黑盒里。

**Laochen Studio** 是开源免费的本地 macOS 录屏与轻剪工具，**零内置模型、零 API Key**。你照常录毛片，既可以在简洁的原生界面里随时微调，也可以直接让手头已有的 AI（**Claude Code**、**Codex**、**Antigravity** 或 **Orca**）替你干掉机械粗剪——所有改动直接落在同一个时间线上，想改哪里随时接手。

---

## 核心亮点

### 1. 人 + 屏幕 + 声音同步录，全屏出镜与圆角画中画自由切
开场和讲结论时一键切到全屏出镜，切回实操画面时平滑缩成圆角画中画小窗，需要展示完整界面时也能随时隐藏。镜头放大时摄像头会自动缩小避让，而且每个导出画幅（横屏/竖屏）都可以独立摆位，互不打架。

### 2. 你录毛片，手头 AI 干掉机械粗剪——非黑盒、随时可微调
直接叫你手头的 AI 帮你自动去气口、删口误和重说（留最好的一遍）、加速空白等待、切摄像头布局、排好缩放节奏。所有改动都实时同步在可视化时间线上，**共享同一套 `⌘Z` 撤销历史与安全检查点**，不满意随时回退或手动微调。菜单栏点一下（`Laochen Studio → 安装命令行工具 (laochen)…`）就能装好命令行工具。

### 3. 自动跟焦放大、3D 倾斜与跟着滚动/缩放走的柔和隐私模糊
录完自动根据点击与输入生成顺滑的跟焦放大与自然 3D 倾斜；演示后台、账单、邮箱或 API Key 时框一下即可打码，**默认柔和磨砂模糊并带淡入淡出**（也可切马赛克），能跟着滚动或移动的画面走，镜头怎么放大或倾斜都不露底。

### 4. 一次录完，同时导出多画幅与 4K MP4 / 轻量 GIF
一次录制即可同时导出多平台画幅——**抖音 `4:3`、小红书 `3:4`、B 站与 YouTube `16:9`、竖屏 `9:16`（以及 `1:1` 与原比例）**，最高 4K 120fps MP4 或轻量动态 GIF。安装包仅 **6.8 MB**（Apple Silicon 原生应用，不套 Electron 壳子、**无需 ffmpeg**），取消或导出失败绝不误删原有的好视频。

### 5. 顺带支持：不想出镜时，让 AI 经你点头后帮你录纯软件演示
作为补充能力，偶尔你不想出镜、只想快速补一段纯软件操作演示，也可以交给手头 AI 来录。它动手前会先在右上角弹窗标明预计时长，必须由你亲手点选「允许接管」才开跑（弹窗绝不入镜）；中途随时按 `Esc` 急停，绑定窗口后一旦窗口移位也会自动停手不乱点。

<div align="center">
<img src="docs/assets/laochen-act-demo.gif" width="820" alt="补充能力：Laochen Studio 由 laochen act 自动驱动并经原生 Metal 导出的纯软件演示 GIF" />
<br />
<sub>补充能力示例：15 秒纯软件演示由 <code>laochen act</code> 驱动光标、输入与滚动，自动缩放并经原生 Metal 直接导出 GIF——无 ffmpeg。</sub>
</div>

---

## 常规录屏与剪辑能力

常规功能保持克制，界面与命令行都能调用：

- **多源采集与隐私轨道**：支持显示器、窗口（Z 序悬停点选）、自定义区域录制；单胶囊 HUD 内嵌摄像头预览；独立输出 `screen.mov`、`mic.wav`、`system.wav`、`camera.mov` 与脱敏 `cursor.jsonl`（只记修饰键，绝不记输入的字符内容）。
- **自动缩放、矢量光标与静止加速**：基于点击与输入活动自动聚类生成临界阻尼弹簧运镜（支持自动跟随或手动定格）；高分矢量光标与点击波纹/脉冲；`laochen edit idle` 自动加速（`8×`）或剪除无操作片段。
- **3D 倾斜片段**：锚定源时间的非重叠 3D 变换（`rotateX/Y/Z`、透视、缩放倍率、X/Y 偏移），相邻片段平滑过渡。
- **摄像头画中画与样式**：圆角小窗 / `full` / `hidden` 片段切换，支持玻璃边框、缩放时自动缩小；纯色、OKLab 渐变、内置或系统壁纸，自动记忆默认样式。
- **隐私打码不露底**：默认柔和模糊、可选马赛克，平滑淡入淡出且支持跟着画面移动；怎么放大或 3D 倾斜都不会偏，截图和导出全都保护到位（CLI 支持 `--end-rect` / `--keyframes`）。
- **多比例导出**：一次导出 `source`、`16:9`、`4:3`、`1:1`、`3:4`、`9:16`，最高 4K 120fps，也能在界面和 CLI 直接导 GIF；取消或失败都不会删掉原有好视频。
- **逻辑分组项目库**：界面或 `laochen project batch` 管理分组、重命名、APFS 克隆复制与移入废纸篓，不搬动磁盘文件夹。

<div align="center">
<img src="docs/assets/library.jpg" width="820" alt="Laochen Studio 项目库视图" />
<br />
<sub>逻辑分组项目库：支持分组整理、APFS 秒级克隆与无损管理。</sub>
</div>

---

## 底层能力：CLI 与自动化参考

### 单写路径 Unix Socket IPC（56 个方法）
无论是 GUI 拖拽、侧边栏参数、助手面板还是 CLI 调用，所有写操作都经由本地 Unix Socket（`~/Library/Application Support/LaochenStudio/laochen.sock`）进入 `LaochenStudio.app` 宿主会话。人类和 Agent 100% 平权共享同一条 `⌘Z` 撤销栈（`LAOCHEN_AUTHOR=user|agent|cli`）、命名检查点，以及通过 `laochen apply -`（stdin JSON，支持 `--dry-run`）提交的原子级批量编辑。

### 双向 `source-to-timeline TimeMap`
缩放片段、3D 倾斜片段、摄像头片段与光标事件都锚定在**源时间**上。Agent 基于原始轨（`screen.mov`、`mic.wav`、`system.wav`、`cursor.jsonl`）做粗剪或变速时，`timemap` 负责在源时间与时间线时间之间精确双向换算，剪完不错位：

```sh
laochen timemap segments --json
laochen timemap to-timeline 12.0 19.5 --json
laochen timemap to-source 6.5 --json
```

### 原生 Metal GIF 导出与分层抽帧检查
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

### 补充：`laochen act` —— 类人 AI 演示导演
不想出镜、只想快速补一段纯软件演示时，`laochen act` 在 `LaochenStudio.app` 宿主进程内执行（复用 macOS 辅助功能权限），按二次 Bézier 曲线轨迹、Fitts 定律时长与五次缓动发真实 `CGEvent`，支持悬停停顿、自然 WPM 打字和平滑像素滚动，录制过程中**零 LLM 思考停顿**。`CursorRecorder` 全程记录轨迹，停录后直接触发 `AutoZoom` 与点击波纹。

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
