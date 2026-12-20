import LaochenRender
import SwiftUI

struct ExportSheet: View {
    @Bindable var export: ExportModel
    var onClose: () -> Void
    @FocusState private var isFilenameFocused: Bool

    private static let captionWidth: CGFloat = 80

    /// Preview heights: all selected aspects share one height, fitted into the stage area (captions included).
    private static func previewHeight(aspects: [AspectRatio], sourceSize: [Int]?, in area: CGSize, gap: CGFloat, caption: CGFloat) -> CGFloat {
        var h = min(area.height - caption, 360)
        func total(_ h: CGFloat) -> CGFloat {
            aspects.reduce(0) { $0 + max(h * CGFloat($1.ratio(sourceSize: sourceSize)), captionWidth) } + gap * CGFloat(aspects.count - 1)
        }
        while h > 40, total(h) > area.width { h -= 2 }
        return max(40, h)
    }

    var body: some View {
        HStack(spacing: 24) {
            stage
            controls
        }
        .padding(20)
        .frame(width: 900, height: 560)
        .glass(radius: Radius.sheet)
        .animation(Motion.spring, value: export.aspects)
        .animation(Motion.spring, value: export.format)
        .animation(Motion.spring, value: export.phase)
    }

    private var stage: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .fill(ExportStyle.stageFill)
            GeometryReader { g in
                let area = CGSize(width: g.size.width - 40, height: g.size.height - 40)
                let shown = export.activeAspects
                let h = Self.previewHeight(aspects: shown, sourceSize: export.sourceSize, in: area, gap: 10, caption: 26)
                HStack(alignment: .top, spacing: 10) {
                    ForEach(shown, id: \.self) { a in preview(a, height: h) }
                }
                .frame(width: g.size.width, height: g.size.height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func preview(_ a: AspectRatio, height h: CGFloat) -> some View {
        let w = h * CGFloat(a.ratio(sourceSize: export.sourceSize))
        let c = export.canvas(for: a)
        return VStack(spacing: 10) {
            Group {
                if let img = export.previewImages[a] {
                    Image(decorative: img, scale: 1).resizable().scaledToFill()
                } else {
                    Color.white
                }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .shadow(color: Color.black.opacity(0.12), radius: 10, y: 4)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.black.opacity(0.08)))
            Text(verbatim: "\(c.width) × \(c.height)")
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(Palette.muted)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: max(w, Self.captionWidth))
                .accessibilityLabel("\(a.displayName)，\(c.width) × \(c.height)")
        }
        .frame(width: max(w, Self.captionWidth), height: h + 26, alignment: .top)
        .transition(.opacity)
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                // While exporting, Cancel is the way out (closing would hide a running export).
                IconButton(symbol: "xmark", label: "关闭导出", size: 26) { onClose() }
                    .opacity(export.isBusy ? 0 : 1).allowsHitTesting(!export.isBusy)
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 14) {
                row("film", CapsuleSegmented(items: [
                    SegItem(id: ExportFormat.mp4, title: "MP4", symbol: nil, accessibility: "MP4 视频"),
                    SegItem(id: ExportFormat.gif, title: "GIF", symbol: nil, accessibility: "GIF 动图"),
                ], selection: export.format, height: 28) { export.format = $0 }.frame(width: 2 * 80 + 4))
                if export.format == .mp4 {
                    row("rectangle", aspectToggles)
                    row("cpu", CapsuleSegmented(items: [
                        SegItem(id: ExportCodec.h264, title: "H.264", symbol: nil, accessibility: "H.264"),
                        SegItem(id: ExportCodec.hevc, title: "HEVC", symbol: nil, accessibility: "HEVC"),
                    ], selection: export.codec, height: 28) { export.codec = $0 }.frame(width: 2 * 80 + 4))
                    row("display", CapsuleSegmented(items: ExportResolution.allCases.map {
                        SegItem(id: $0, title: $0.title, symbol: nil, accessibility: $0.title)
                    }, selection: export.resolution, height: 28) { export.resolution = $0 }.frame(width: 3 * 80 + 4))
                    row("speedometer", CapsuleSegmented(items: [
                        SegItem(id: 30, title: "30", symbol: nil, accessibility: "30 帧/秒"),
                        SegItem(id: 60, title: "60", symbol: nil, accessibility: "60 帧/秒"),
                    ], selection: export.fps, height: 28) { export.fps = $0 }.frame(width: 2 * 80 + 4))
                } else {
                    row("rectangle", gifAspectPicker)
                    row("arrow.left.and.right", gifWidthControl)
                    row("speedometer", gifFpsControl)
                    row("square.3.layers.3d", CapsuleSegmented(items: [
                        SegItem(id: RenderLayer.composed, title: "合成", symbol: nil, accessibility: "合成图层"),
                        SegItem(id: RenderLayer.cursor, title: "仅光标", symbol: nil, accessibility: "仅光标图层"),
                        SegItem(id: RenderLayer.clean, title: "纯净", symbol: nil, accessibility: "纯净画面"),
                    ], selection: export.gifLayer, height: 28) { export.gifLayer = $0 }.frame(width: 3 * 80 + 4))
                }
                row("doc.text", filenameField)
                row("folder", outputDirectoryButton)
            }
            .disabled(export.isBusy)
            .opacity(export.isBusy ? 0.5 : 1)
            Spacer(minLength: 0)
            sizeBlock
            Spacer(minLength: 0).frame(height: 18)
            if case .failed(let message) = export.phase {
                Text(message)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.record)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 10)
                    .transition(.opacity)
            }
            exportButton
        }
        .frame(width: 340)
    }

    /// Multi-select version of the aspect switch: same capsule look, each aspect toggles; the last one stays.
    private var aspectToggles: some View {
        HStack(spacing: 0) {
            ForEach(AspectRatio.allCases, id: \.self) { a in
                let on = export.isSelected(a)
                Button { export.toggle(a) } label: {
                    Text(a.displayName).font(.system(size: 11.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundStyle(on ? Palette.ink : Palette.muted)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: Radius.control - 1, style: .continuous).fill(Color.white)
                                    .shadow(color: Color.black.opacity(0.12), radius: 0.5, y: 0.5)
                                    .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityLabel("导出 \(a.displayName)")
                .accessibilityAddTraits(on ? .isSelected : [])
                .help(a.displayName)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.track))
        .frame(maxWidth: .infinity)
    }

    private var gifAspectPicker: some View {
        HStack(spacing: 0) {
            ForEach(AspectRatio.allCases, id: \.self) { a in
                let on = export.gifAspect == a
                Button { export.gifAspect = a } label: {
                    Text(a.displayName).font(.system(size: 11.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundStyle(on ? Palette.ink : Palette.muted)
                        .frame(maxWidth: .infinity).frame(height: 28)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: Radius.control - 1, style: .continuous).fill(Color.white)
                                    .shadow(color: Color.black.opacity(0.12), radius: 0.5, y: 0.5)
                                    .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.97))
                .accessibilityLabel("GIF 画幅 \(a.displayName)")
                .accessibilityAddTraits(on ? .isSelected : [])
                .help(a.displayName)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.track))
        .frame(maxWidth: .infinity)
    }

    private var gifWidthControl: some View {
        HStack(spacing: 8) {
            Slider(
                value: Binding(
                    get: { Double(export.gifWidth) },
                    set: { export.gifWidth = Int(($0 / 10).rounded()) * 10 }
                ),
                in: 160...1920
            )
            .accessibilityLabel("GIF 宽度")
            Text(verbatim: "\(export.gifWidth) px")
                .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                .foregroundStyle(Palette.ink)
                .frame(width: 56, alignment: .trailing)
        }
        .frame(width: 244, height: 28)
    }

    private var gifFpsControl: some View {
        HStack(spacing: 8) {
            Slider(
                value: Binding(
                    get: { Double(export.gifFps) },
                    set: { export.gifFps = Int($0.rounded()) }
                ),
                in: 1...30
            )
            .accessibilityLabel("GIF 帧率")
            Text(verbatim: "\(export.gifFps) fps")
                .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                .foregroundStyle(Palette.ink)
                .frame(width: 56, alignment: .trailing)
        }
        .frame(width: 244, height: 28)
    }

    private var filenameField: some View {
        HStack(spacing: 4) {
            TextField("文件名", text: $export.outputName)
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.ink)
                .focused($isFilenameFocused)
                .accessibilityLabel("导出文件名")
                .help("修改导出文件名")
            Text(verbatim: ".\(export.fileExtension)")
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.faint)
        }
        .padding(.horizontal, 10)
        .frame(width: 244, height: 28)
        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .strokeBorder(isFilenameFocused ? Palette.accent.opacity(0.6) : .clear, lineWidth: 1)
        )
    }

    private var outputDirectoryButton: some View {
        Button { export.chooseOutputDirectory() } label: {
            HStack(spacing: 6) {
                Text(export.outputDirectoryLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 12)
            .frame(width: 244, height: 28, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(Palette.control))
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(PressScale(scale: 0.97))
        .help(export.outputDirectory.path)
        .accessibilityLabel("导出位置 \(export.outputDirectoryLabel)")
    }

    private func row<C: View>(_ symbol: String, _ content: C) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Palette.muted).frame(width: 18)
            content
        }
    }

    private var sizeBlock: some View {
        let t = ExportModel.sizeText(bytes: export.estimatedBytes)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("约").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.muted)
                Text(t.number).font(.system(size: 28, weight: .semibold)).monospacedDigit().tracking(-0.4)
                Text(t.unit).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.muted)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.ink.opacity(0.08))
                    Capsule().fill(Palette.ink.opacity(0.55))
                        .frame(width: max(4, g.size.width * export.sizeFraction))
                }
            }
            .frame(height: 4)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("预计大小 约 \(t.number) \(t.unit)")
    }

    private var exportButton: some View {
        HStack(spacing: 10) {
            Button {
                if export.phase != .running, export.phase != .done { export.start() }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(background)
                    if export.phase == .running {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Palette.primary).frame(width: max(0, g.size.width * export.progress))
                                    .animation(Motion.snap, value: export.progress)
                                Text("\(Int(export.progress * 100))%").font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                                    .foregroundStyle(.white).blendMode(.difference)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous))
                    } else if export.phase == .done {
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                            .transition(.opacity)
                    } else {
                        Text(isFailed ? "重试" : "导出").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    }
                }
                .frame(width: export.phase == .done ? 40 : nil, height: 36)
                .frame(maxWidth: export.phase == .done ? 40 : .infinity)
                .contentShape(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous))
            }
            .buttonStyle(PressScale(scale: 0.97))
            .disabled(export.phase == .running || export.phase == .done)
            .accessibilityLabel(export.phase == .running ? "正在导出" : (export.phase == .done ? "导出完成" : (isFailed ? "重试" : "导出")))
            if export.phase == .running {
                IconButton(symbol: "xmark", label: "取消导出", size: 36, background: Palette.control) { export.cancel() }
            }
            if export.phase == .done {
                Button { export.reveal() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder").font(.system(size: 12.5))
                        Text(export.outputURLs.count > 1 ? "显示文件" : "在访达中显示").font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(Palette.ink).frame(maxWidth: .infinity).frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: Radius.control + 1, style: .continuous).fill(Palette.control))
                }
                .buttonStyle(PressScale(scale: 0.97))
                .transition(.opacity)
                .accessibilityLabel("在访达中显示")
            }
        }
        .frame(height: 36)
    }

    private var isFailed: Bool { if case .failed = export.phase { true } else { false } }

    private var background: Color {
        switch export.phase {
        case .idle: Palette.primary
        case .running: Palette.ink.opacity(0.1)
        case .done: Palette.ok
        case .failed: Palette.record
        }
    }
}

enum ExportStyle {
    static var stageFill: some ShapeStyle {
        Palette.well
    }
}
