<div align="center">

<img src="docs/assets/icon.png" width="120" height="120" alt="Laochen Studio" />

# Laochen Studio
<sub>老陈录屏 · 原生 macOS 15+ 录屏与时间线剪辑工具</sub>

**同时面向人类创作者与 AI Agent 打造的原生 macOS 录屏与剪辑工作室。**

[English](README.md) · 简体中文

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](#快速开始)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](#快速开始)
[![Metal](https://img.shields.io/badge/Renderer-Metal-5E5CE6?style=flat-square)](#架构设计)
[![AI-Native CLI](https://img.shields.io/badge/Interface-AI--Native%20CLI-007AFF?style=flat-square)](#ai-原生工作流)

<br />

<img src="docs/assets/editor-3d.jpg" width="880" alt="Laochen Studio 3D 倾斜编辑器" />

<sub>实时 Metal 舞台渲染、非重叠 3D 倾斜片段、点击自动缩放与交互式画框定位。</sub>

</div>

---

## 为什么选择 Laochen Studio

市面上大多数录屏软件只为鼠标拖拽设计，或者把云端 AI 硬套在封闭的导出流程里。**Laochen Studio** 将每次录制保存为结构清晰的 `.laochen` 项目包，并通过本地 Unix Socket 向图形界面与 `laochen` CLI 暴露**同一套进程内宿主会话**。

- **零内置模型，零 API Key。** 由你已有的 AI Agent（Claude Code、Codex、Antigravity 等）负责理解内容与决策；Laochen Studio 提供干净的独立音视频与光标源轨、精确的源时间—时间线映射、原子级可撤销批量编辑，以及 `render --frame` 单帧视觉验收。
- **人机平等的实时协同。** Agent 通过 `laochen` 发出的每一条修改都会实时刷新到当前打开的画布上，并与手动拖拽共享同一条 `⌘Z` 撤销栈和命名检查点（Checkpoint）。

---

## 核心特性

<table>
<tr>
<td width="50%" valign="top">

### 多源录制与隐私轨道
- **灵活取景**：支持录制整块显示器、Z 序悬停点选窗口，或任意自定义屏幕区域。
- **悬浮单胶囊 HUD**：精简录制胶囊内嵌可展开的实时摄像头预览抽屉，并自动记忆常用设备偏好。
- **独立原始轨道**：分别记录隐藏系统光标的 `screen.mov`、`mic.wav`、`system.wav`、`camera.mov`，以及脱敏的 `cursor.jsonl`（仅记录点击、滚动与快捷键修饰键，绝不记录输入的字符内容）。

</td>
<td width="50%" valign="top">

### 自动缩放与矢量光标
- **智能活动聚焦**：停止录制后自动聚类点击与输入爆发区间，生成临界阻尼弹簧运镜；支持一键`重新生成缩放`。
- **自动跟随或手动定格**：任意缩放片段均可在光标自动跟随与手动定格之间切换，并通过交互式 `ZoomFocusPreview` 或画布框选微调视野。
- **高分矢量光标与静止加速**：矢量重绘光标配合弹簧平滑与点击波纹/脉冲动效，并支持自动识别无操作静止区间（`8×` 加速或波纹剪除）。

</td>
</tr>
<tr>
<td width="50%" valign="top">

### 3D 倾斜片段（3D Motion）
- **片段式 3D 运镜**：基于源时间锚定的非重叠 3D 倾斜片段（而非孤立关键帧），进出片段自动平滑缓动过渡。
- **相邻片段无缝衔接**：间距较近的 3D 片段之间直接平滑过渡姿态，不会中途生硬回正。
- **完整空间控制**：支持独立于缩放的卡片倍率（与当前放大倍率相乘）、X/Y/Z 三轴旋转、透视强度与平面偏移，并可直接在 `TiltStagePreview` 缩略卡片上拖拽旋转。

</td>
<td width="50%" valign="top">

### 摄像头画中画与舞台样式
- **时间线摄像头切换**：在圆角小窗、全屏特写（`full`）与隐藏（`hidden`）片段间平滑切换。
- **精致小窗细节**：支持玻璃边框、缩放时自动缩小（Shrink on Zoom）、镜像翻转、圆角调节、分画幅独立布局，以及基于真实画面的 `CameraFocusPreview` 裁剪定位。
- **壁纸与录制默认项**：内置精选壁纸与 macOS 系统壁纸、纯色/渐变背景、边距/圆角/阴影调节，并自动记住常用样式供下次录制沿用。

</td>
</tr>
<tr>
<td width="50%" valign="top">

### 项目库与 AI 整理
- **逻辑分组视图**：支持`按项目` / `按时间`自由切换，配合顶部分组胶囊筛选、搜索，以及无损重命名或解散分组。
- **一键 AI 整理**：在项目库顶部点击`AI 整理`，即可复制预设提示词交给 Claude Code、Codex 或 OpenCode 批量归类与清理废片。
- **宿主安全的文件管理**：重命名、复制（APFS 克隆几乎不占空间）、分组和移入废纸篓均由宿主统一调度，不破坏正在编辑的会话。

</td>
<td width="50%" valign="top">

### 多画幅 Metal 导出
- **单次任务多比例输出**：一次导出即可同时生成 `source`（原比例）、`16:9`、`4:3`、`1:1`、`3:4`、`9:16` 成片（如 `demo-4x3.mp4`、`demo-3x4.mp4`）。
- **唯一确定性 Metal 管线**：实时预览、`render --frame` 与最终导出共用同一 Metal 渲染器，支持 OKLab 渐变插值、线性光混合与子帧动态模糊。
- **硬件编码与音轨混音**：VideoToolbox H.264 / HEVC 最高支持 4K 120fps，音频变速保留音高，支持自定义导出文件名与记忆输出目录。

</td>
</tr>
</table>

---

## 项目库与 AI 整理

<div align="center">
<img src="docs/assets/library.jpg" width="840" alt="Laochen Studio 项目库视图" />
</div>

无需在磁盘上频繁搬动 `.laochen` 文件夹，即可将成百上千条录屏归类成清晰的系列。逻辑分组 `group` 保存在 `project.json` 中，路径、已打开的编辑器状态与最近记录全程保持不变——无论是在界面中切换到`按项目`视图，还是通过 CLI 批量整理：

```sh
laochen project list --json                                # 查看项目库与分组汇总
laochen project group set "新手教程" --project P --json    # 为项目指定逻辑分组
laochen project list --group "新手教程" --json             # 按分组筛选（或使用 __ungrouped__ 筛选未归类）
laochen project group rename "旧名称" "新名称" --json      # 全库批量重命名分组
```

---

## 架构设计

无论是鼠标拖拽时间线、侧边栏参数调整、`助手`面板派发任务，还是终端 CLI 批量调用，所有写操作都经由本地 Unix Socket（`~/Library/Application Support/LaochenStudio/laochen.sock`）进入正在运行的 `LaochenStudio.app` 宿主进程。

```mermaid
flowchart LR
    Human["人类创作者 (SwiftUI / AppKit 界面)"] --> Host
    Agent["AI Agent (laochen CLI + SKILL.md)"] -->|"Unix Socket JSON IPC"| Host

    subgraph Host["LaochenStudio.app 宿主进程"]
        direction TB
        Session["ProjectSession (校验 · 撤销栈 · 检查点)"]
        Core["LaochenCore (数据模型 · TimeMap · 自动缩放 · 静止检测)"]
        Capture["LaochenCapture (ScreenCaptureKit · 摄像头 · 光标采集)"]
        Render["LaochenRender (Metal 合成器 · 硬件导出)"]
        Session --- Core
        Session --- Capture
        Session --- Render
    end

    Host -->|"读写"| Pkg[".laochen 项目包 (project.json + 原始源轨)"]
    Render -->|"VideoToolbox + AAC"| MP4["多比例 MP4 导出 (原比例 · 16:9 · 3:4 · 9:16 ...)"]
```

- **内置 Agent Skill**：[Resources/Skill/SKILL.md](Resources/Skill/SKILL.md) 完整定义了 Agent 读取轨道、创建检查点、执行原子级 AI 粗剪以及调用 `laochen render --frame` 抽帧复核的标准流程。
- **应用内助手面板**：工具栏中的`助手`按钮会在运行前自动创建安全检查点，并向 **Claude Code**、**Codex** 或 **Antigravity** 自动注入 `LAOCHEN_PROJECT` 与 `LAOCHEN_AUTHOR=agent`。

---

## AI 原生工作流

`laochen` 在首次调用时会自动以 `--background` 方式唤醒同目录下的 `LaochenStudio.app`，因此 macOS 录屏与设备权限只需向 App 授权一次即可。

```sh
# 1. 录制指定窗口，同时采集麦克风、系统声音与摄像头
laochen record start --window "My App" --mic --system-audio --camera --json
# ... 演示操作 ...
laochen record stop --json                              # 生成 project.json 并自动生成缩放

# 2. 创建安全检查点并读取原始源轨路径
laochen checkpoint create "before rough cut" --json
laochen project tracks --json                           # 获取 screen.mov、mic.wav、cursor.jsonl 路径
laochen timemap to-timeline 12.0 19.5 --json            # 将源时间转换为当前时间线位置

# 3. 原子级批量粗剪、添加 3D 倾斜、配置摄像头与壁纸样式
laochen edit idle --mode speed-up --json                # 将无操作静止片段 8x 加速
laochen apply edits.json --dry-run --json               # 先校验批量裁剪与变速操作
laochen apply edits.json --json                         # 作为单步可撤销操作提交
laochen tilt add 3.5 8.0 --rotate-x 10 --rotate-y -14 --scale 0.88 --source --json
laochen camera set --border --shrink-on-zoom --roundness 0.34 --json
laochen style wallpaper current --json

# 4. 抽帧视觉验收并一次性导出多种画幅
laochen render --frame 6.5 --out /tmp/check.png --json
laochen export --out demo.mp4 --codec hevc --aspect 16:9,3:4 --resolution 1080p --fps 60
```

---

## 快速开始

**环境要求：** macOS 15 或更高版本，Xcode / Swift 6 工具链。

```sh
# 编译全部 Target 并运行 5 组测试套件（Core、IPC、Capture、Render、Studio）
swift build && swift test

# 打包 build/LaochenStudio.app 与 build/laochen CLI
scripts/build-app.sh

# 导入已有视频或直接启动应用
build/laochen project new Demo --from-video clip.mov --json
build/laochen zoom add 5 8 --at 0.4,0.3 --scale 2 --source --json
open build/LaochenStudio.app
```

> [!TIP]
> 运行 `build/laochen --help` 或 `build/laochen <子命令> --help` 可查看全部参数说明；`build/laochen app status` 可检查后台宿主状态，`build/laochen app quit` 可退出宿主进程。

---

<details>
<summary><strong>macOS 录制权限与代码签名说明</strong></summary>

所有采集任务均在 `LaochenStudio.app` 内部执行，因此 macOS TCC 权限授予该 App Bundle（运行 `laochen record permissions` 可无弹窗查看当前权限状态）：

- **屏幕与系统音频录制**：录制屏幕、窗口、区域与 `--system-audio` 必需
- **麦克风**：使用 `--mic` 时必需
- **摄像头**：使用 `--camera` 及 HUD 实时预览时必需
- **输入监控 / 辅助功能**：可选，用于在 `cursor.jsonl` 中记录快捷键修饰键（无此权限时鼠标移动与点击仍可正常录制）

授予权限后，请执行一次 `laochen app quit` 使其生效。`scripts/build-app.sh` 会自动从钥匙串选用有效的 **Apple Development**（或 **Developer ID Application**）证书签名，确保重新编译后权限不会失效；若回退为 ad-hoc 签名，macOS 会在每次重新构建后重新请求授权。

</details>

<details>
<summary><strong>仓库目录结构</strong></summary>

```text
laochen-studio/
├── Package.swift
├── Sources/
│   ├── LaochenCore/        # 项目模型、时间映射、编辑操作、校验、撤销栈、项目库与纯算法
│   ├── LaochenCapture/     # ScreenCaptureKit、音视频/摄像头写入、光标事件监听、权限检测
│   ├── LaochenRender/      # 纯逻辑 FrameComposer、弹簧 CameraPath、TiltTrack、Metal 渲染与导出
│   ├── LaochenIPC/         # 基于 Unix Socket 的换行分隔 JSON 协议
│   ├── LaochenStudioKit/   # 宿主会话、IPC 路由、SwiftUI/AppKit 编辑器、项目库与录制 HUD
│   ├── LaochenStudio/      # App 入口
│   └── laochen/            # 轻量 CLI 客户端（swift-argument-parser）
├── Tests/                  # Core、IPC、Capture、Render、Studio 测试套件
├── Resources/
│   ├── AppIcon/            # Icon Composer 图标工程与回退 AppIcon.icns
│   ├── Skill/              # 内置 laochen-studio Agent Skill（SKILL.md）
│   └── Wallpapers/         # 内置精选壁纸（打包进 App Resources）
└── scripts/                # build-app.sh、make-icon.sh、m3-samples.sh、m4-snapshots.sh 等脚本
```

</details>

## 相关文档与许可

- [PRD.md](PRD.md) — 产品需求、`.laochen` 项目包结构、架构细节与实现备忘。
- [Resources/Skill/SKILL.md](Resources/Skill/SKILL.md) — 面向 AI Agent 的完整剪辑 Skill 与 `laochen apply` 操作参考。
- **License：** 暂未选定开源协议。
