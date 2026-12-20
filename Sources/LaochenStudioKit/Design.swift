import AppKit
import LaochenCore
import SwiftUI

// MARK: - Tokens

/// Light and quiet, after Google's surfaces with Apple's details ("Google frame + Apple details", chosen from the
/// style canvas): a #F8FAFD window, white cards without shadows, system blue for selection, focus, the playhead
/// and primary buttons, capsule controls. The video is the only colorful thing on screen.
enum Palette {
    static let ink = Color(hex: 0x1D1D1F)
    static let muted = Color(hex: 0x5E5E63)
    static let faint = Color(hex: 0xAEAEB2)
    /// Apple system blue: selection, focus, the playhead.
    static let accent = Color(hex: 0x007AFF)
    /// Fill of primary buttons (Export, Record, Send).
    static let primary = Color(hex: 0x007AFF)
    /// Zoom segments on the timeline (system purple), so zooms read apart from the selection blue.
    static let zoom = Color(hex: 0xAF52DE)
    static let zoomInk = Color(hex: 0x8E3DB8)
    /// 3D tilt segments on the timeline and preview card (calm teal), distinct from blue selection and purple zoom.
    static let tilt = Color(hex: 0x0D8A8A)
    static let tiltInk = Color(hex: 0x0B6B6B)
    /// Tonal fill of secondary buttons and pressed / selected rows.
    static let control = Color(hex: 0xEDF2FA)
    static let record = Color(hex: 0xD1243A)
    static let ok = Color(hex: 0x12805C)
    /// The groove of segmented controls and sliders.
    static let track = Color(hex: 0x000000, opacity: 0.06)
    static let groupFill = Color(hex: 0x1D1D1F, opacity: 0.03)
    static let hairline = Color(hex: 0xE1E3E1)
    /// Empty timeline lanes and the wave strip of a clip.
    static let lane = Color(hex: 0xF0F4F9)
    /// Window ground (toolbar, stage) and raised cards (inspector, timeline, popovers).
    static let chrome = Color(hex: 0xF8FAFD)
    static let well = Color(hex: 0xF8FAFD)
    static let surface = Color.white
}

/// Corner radii: cards are 16, controls are capsules (a 14 radius on 26-32 pt controls).
enum Radius {
    static let control: CGFloat = 14
    static let card: CGFloat = 16
    static let sheet: CGFloat = 16
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: opacity)
    }

    /// `#rrggbb` text from project.json.
    init?(hexString: String) {
        let d = hexString.dropFirst()
        guard hexString.hasPrefix("#"), d.count == 6 || d.count == 8, let v = UInt32(d.prefix(6), radix: 16) else { return nil }
        self.init(hex: v)
    }
}

/// Springy motion, switched off when the system asks for reduced motion.
enum Motion {
    /// Set by the snapshot tool: an offscreen window has no display link, so animations would freeze mid-way.
    nonisolated(unsafe) static var snapshotMode = false
    static var reduced: Bool { snapshotMode || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Settles without visible overshoot: calm, not bouncy.
    static var spring: Animation { reduced ? .linear(duration: 0.01) : .spring(response: 0.4, dampingFraction: 0.9) }
    /// Quick press feedback.
    static var snap: Animation { reduced ? .linear(duration: 0.01) : .spring(response: 0.25, dampingFraction: 0.85) }
    static var fade: Animation { reduced ? .linear(duration: 0.01) : .easeOut(duration: 0.22) }
}

// MARK: - Surfaces

/// A raised surface for popovers, sheets and HUDs: white, a hairline, one soft neutral shadow.
struct GlassBackground: View {
    var radius: CGFloat
    var tint: Color = .white
    var opacity = 1.0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(tint.opacity(opacity))
            .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.05), radius: 1, y: 1)
            .shadow(color: Color.black.opacity(0.08), radius: 14, y: 8)
    }
}

extension View {
    /// Raised surface. Large legacy radii are capped so containers stay rectangles; capsules (radius = height / 2
    /// of small HUD pieces) pass through when asked for with `capsuleGlass`.
    func glass(radius: CGFloat = Radius.card) -> some View {
        background(GlassBackground(radius: min(radius, Radius.sheet)))
    }
    func capsuleGlass() -> some View { background(GlassBackground(radius: 999)) }
    /// A 1 pt line on one edge, for docked panes.
    func hairline(_ edge: Edge) -> some View {
        overlay(alignment: edge.alignment) {
            Palette.hairline.frame(width: edge.isHorizontal ? nil : 1, height: edge.isHorizontal ? 1 : nil)
        }
    }
}

private extension Edge {
    var isHorizontal: Bool { self == .top || self == .bottom }
    var alignment: Alignment {
        switch self { case .top: .top; case .bottom: .bottom; case .leading: .leading; case .trailing: .trailing }
    }
}

/// The plain backdrop behind windows and HUD previews.
struct Wallpaper: View {
    var body: some View { Palette.chrome.ignoresSafeArea() }
}

// MARK: - Buttons

struct PressScale: ButtonStyle {
    var scale: CGFloat = 0.94
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(Motion.snap, value: configuration.isPressed)
    }
}

/// A square icon button with a neutral hover fill.
struct IconButton: View {
    var symbol: String
    var label: String
    var size: CGFloat = 30
    var tint: Color = Palette.ink
    var background: Color? = nil
    var enabled = true
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: min(15, size * 0.46), weight: .regular))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(hover && enabled ? Palette.ink.opacity(0.08) : (background ?? .clear)))
                .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(PressScale())
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .onHover { hover = $0 }
        .animation(Motion.fade, value: hover)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// A short button (28 pt): neutral by default, ink when prominent.
struct PillButton: View {
    var title: String?
    var symbol: String?
    var label: String? = nil
    var prominent = false
    var tint: Color = Palette.ink
    var fullWidth = false
    var enabled = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .medium)) }
                if let title { Text(title).font(.system(size: 12.5, weight: .medium)) }
            }
            .foregroundStyle(prominent ? Color.white : tint)
            .padding(.horizontal, 12)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(prominent ? (tint == Palette.ink ? Palette.primary : tint) : Palette.control))
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(PressScale(scale: 0.97))
        .opacity(enabled ? 1 : 0.4)
        .disabled(!enabled)
        .accessibilityLabel(label ?? title ?? symbol ?? "")
    }
}

// MARK: - Segmented capsule with a sliding thumb

struct SegItem<ID: Hashable>: Identifiable {
    var id: ID
    var title: String?
    var symbol: String?
    var accessibility: String
    var enabled = true
}

struct CapsuleSegmented<ID: Hashable>: View {
    var items: [SegItem<ID>]
    var selection: ID?
    var height: CGFloat = 26
    var onSelect: (ID) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                let on = item.id == selection
                Button { onSelect(item.id) } label: {
                    HStack(spacing: 5) {
                        if let s = item.symbol { Image(systemName: s).font(.system(size: 12, weight: .regular)) }
                        if let t = item.title { Text(t).font(.system(size: 12, weight: on ? .semibold : .medium)).lineLimit(1) }
                    }
                    .foregroundStyle(on ? Palette.ink : Palette.muted)
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .background {
                        if on {
                            Capsule().fill(Color.white)
                                .shadow(color: Color.black.opacity(0.12), radius: 0.5, y: 0.5)
                                .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
                                .matchedGeometryEffect(id: "thumb", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale(scale: 0.97))
                .disabled(!item.enabled)
                .opacity(item.enabled ? 1 : 0.35)
                .accessibilityLabel(item.accessibility)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Palette.track))
        .animation(Motion.spring, value: selection)
    }
}

// MARK: - Slider capsule

/// Thin track, small white thumb, ink fill. `onBegin` / `onEnd` bracket a drag so the editor can show a
/// live draft and commit ONE undo step when the mouse goes up.
struct CapsuleSlider: View {
    var value: Double
    var range: ClosedRange<Double>
    var step: Double = 0
    var label: String
    var onBegin: () -> Void = {}
    var onChange: (Double) -> Void
    var onEnd: (Double) -> Void

    @State private var dragging = false
    @State private var local: Double?

    private let thumb: CGFloat = 16

    var body: some View {
        GeometryReader { g in
            let shown = local ?? value
            let span = range.upperBound - range.lowerBound
            let frac = span > 0 ? min(max((shown - range.lowerBound) / span, 0), 1) : 0
            let travel = max(1, g.size.width - thumb)
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.ink.opacity(0.12)).frame(height: 4)
                Capsule().fill(Palette.accent).frame(width: thumb / 2 + travel * frac, height: 4)
                Circle().fill(Color.white)
                    .frame(width: thumb, height: thumb)
                    .overlay(Circle().strokeBorder(Palette.ink.opacity(0.14), lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(0.18), radius: 1.5, y: 1)
                    .scaleEffect(dragging ? 1.1 : 1)
                    .offset(x: travel * frac)
            }
            .frame(height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if !dragging { dragging = true; onBegin() }
                    let v = valueFor(x: drag.location.x, width: g.size.width)
                    local = v
                    onChange(v)
                }
                .onEnded { drag in
                    let v = valueFor(x: drag.location.x, width: g.size.width)
                    dragging = false
                    local = nil
                    onEnd(v)
                })
            .animation(Motion.snap, value: dragging)
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(String(format: "%.2f", value))
        .accessibilityAdjustableAction { dir in
            let delta = step > 0 ? step : (range.upperBound - range.lowerBound) / 20
            let v = min(max(value + (dir == .increment ? delta : -delta), range.lowerBound), range.upperBound)
            onBegin(); onChange(v); onEnd(v)
        }
    }

    private func valueFor(x: CGFloat, width: CGFloat) -> Double {
        let travel = max(1, width - thumb)
        let f = min(max((x - thumb / 2) / travel, 0), 1)
        var v = range.lowerBound + (range.upperBound - range.lowerBound) * Double(f)
        if step > 0 { v = (v / step).rounded() * step }
        return min(max(v, range.lowerBound), range.upperBound)
    }
}

struct CapsuleToggle: View {
    var isOn: Bool
    var label: String
    var onToggle: (Bool) -> Void

    var body: some View {
        Button { onToggle(!isOn) } label: {
            ZStack(alignment: .leading) {
                Capsule().fill(isOn ? Palette.accent : Palette.ink.opacity(0.16))
                Circle().fill(Color.white).frame(width: 16, height: 16)
                    .shadow(color: Color.black.opacity(0.2), radius: 1, y: 1)
                    .offset(x: isOn ? 16 : 2)
            }
            .frame(width: 34, height: 20)
            .animation(Motion.spring, value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "on" : "off")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Layout helpers

/// One section of the inspector: plain, separated from the next by a hairline.
struct ControlGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hairline(.bottom)
    }
}

/// A label on the left, a tabular value on the right.
struct FieldHeader: View {
    var title: String
    var value: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.ink)
            Spacer()
            if let value { Text(value).font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.muted) }
        }
    }
}

extension Image {
    /// Symbol at a fixed size, used for plain icons.
    static func symbol(_ name: String) -> Image { Image(systemName: name) }
}

// MARK: - Agent glyphs

extension AgentKind {
    var symbol: String {
        switch self {
        case .claude: "asterisk"
        case .codex: "chevron.right.2"
        case .antigravity: "triangle"
        }
    }
    var glyphBackground: Color {
        switch self {
        case .claude: Color(hex: 0xFBE7DD)
        case .codex: Color(hex: 0xE3E8FB)
        case .antigravity: Color(hex: 0xDDF2E8)
        }
    }
    var glyphForeground: Color {
        switch self {
        case .claude: Color(hex: 0xB4440F)
        case .codex: Color(hex: 0x2F3FA8)
        case .antigravity: Color(hex: 0x0F7A4F)
        }
    }
}

struct AgentGlyph: View {
    var kind: AgentKind
    var size: CGFloat = 32
    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(kind.glyphForeground)
            .frame(width: size, height: size)
            .background(Circle().fill(kind.glyphBackground))
    }
}

extension EditAuthor {
    var symbol: String {
        switch self {
        case .user: "person.fill"
        case .agent: "asterisk"
        case .cli: "terminal"
        }
    }
    var badgeBackground: Color {
        switch self {
        case .user: Color(hex: 0xE6E8F5)
        case .agent: Color(hex: 0xFBE7DD)
        case .cli: Color(hex: 0xE3F0EA)
        }
    }
    var badgeForeground: Color {
        switch self {
        case .user: Color(hex: 0x2B3350)
        case .agent: Color(hex: 0xB4440F)
        case .cli: Color(hex: 0x0F6B4A)
        }
    }
    var accessibilityName: String {
        switch self {
        case .user: "You"
        case .agent: "Agent"
        case .cli: "Command line"
        }
    }
}
