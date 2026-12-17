import AppKit
import AVFoundation
import LaochenCapture
import LaochenCore
import SwiftUI

/// The small floating live picture of the camera shown while the HUD's camera toggle is on: a rounded square,
/// mirrored like a mirror. Its window is titled `LaochenCameraPreview`, which keeps it out of recordings.
struct CameraPreviewBubble: View {
    enum Content { case live, placeholder }
    var content: Content

    static let side: CGFloat = 176
    static let margin: CGFloat = 16
    static var panelSize: CGFloat { side + margin * 2 }
    private var radius: CGFloat { Self.side * CameraSettings.defaultRoundness }

    var body: some View {
        ZStack {
            switch content {
            case .live: LiveCameraView()
            case .placeholder: placeholder
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.55), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
        .padding(Self.margin)
        .accessibilityLabel("Camera preview")
    }

    /// A stand-in picture for snapshots, where no camera runs.
    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.74, green: 0.80, blue: 0.88), Color(red: 0.52, green: 0.60, blue: 0.74)],
                           startPoint: .top, endPoint: .bottom)
            VStack(spacing: 0) {
                Circle().fill(Color(red: 0.93, green: 0.80, blue: 0.70)).frame(width: 64, height: 64).offset(y: 6)
                Capsule().fill(Color(red: 0.25, green: 0.30, blue: 0.42)).frame(width: 128, height: 100).offset(y: 14)
            }
            .offset(y: 28)
        }
    }
}

/// The running camera session's preview layer, mirrored.
private struct LiveCameraView: NSViewRepresentable {
    func makeNSView(context: Context) -> LayerHostView { LayerHostView() }
    func updateNSView(_ view: LayerHostView, context: Context) { view.attach() }

    final class LayerHostView: NSView {
        private var preview: AVCaptureVideoPreviewLayer?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor(white: 0.9, alpha: 1).cgColor
        }
        required init?(coder: NSCoder) { fatalError() }
        func attach() {
            guard preview == nil, let l = CameraCapture.shared.makePreviewLayer() else { return }
            preview = l
            l.frame = bounds
            layer?.addSublayer(l)
        }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); attach() }
        override func layout() { super.layout(); preview?.frame = bounds }
    }
}
