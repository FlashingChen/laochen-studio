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
            case .live: LiveCameraView(isLive: true, videoGravity: .resizeAspectFill, backgroundColor: NSColor(white: 0.9, alpha: 1))
            case .placeholder: Self.placeholderView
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
    static var placeholderView: some View {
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
/// Multiple instances can safely coexist on the same `AVCaptureSession`.
struct LiveCameraView: NSViewRepresentable {
    var isLive: Bool = true
    var deviceID: String? = nil
    var videoGravity: AVLayerVideoGravity = .resizeAspectFill
    var backgroundColor: NSColor = NSColor(white: 0.08, alpha: 1)

    func makeNSView(context: Context) -> LayerHostView {
        let view = LayerHostView()
        view.videoGravity = videoGravity
        view.layer?.backgroundColor = backgroundColor.cgColor
        return view
    }

    func updateNSView(_ view: LayerHostView, context: Context) {
        view.videoGravity = videoGravity
        view.layer?.backgroundColor = backgroundColor.cgColor
        view.sync(isLive: isLive, deviceID: deviceID)
    }

    final class LayerHostView: NSView {
        var videoGravity: AVLayerVideoGravity = .resizeAspectFill {
            didSet { preview?.videoGravity = videoGravity }
        }
        private var preview: AVCaptureVideoPreviewLayer?
        private var attachedDeviceID: String?
        private var desiredDeviceID: String?
        private var lastIsLive = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        }

        required init?(coder: NSCoder) { fatalError() }

        func sync(isLive: Bool, deviceID: String?) {
            lastIsLive = isLive
            desiredDeviceID = deviceID
            guard isLive else {
                detach()
                return
            }
            if preview != nil, attachedDeviceID != deviceID {
                detach()
            }
            attach(deviceID: deviceID)
        }

        private func attach(deviceID: String?) {
            guard preview == nil, let l = CameraCapture.shared.makePreviewLayer() else { return }
            l.videoGravity = videoGravity
            l.frame = bounds
            preview = l
            attachedDeviceID = deviceID
            layer?.addSublayer(l)
        }

        private func detach() {
            preview?.removeFromSuperlayer()
            preview = nil
            attachedDeviceID = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, lastIsLive {
                attach(deviceID: desiredDeviceID)
            }
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview?.frame = bounds
            CATransaction.commit()
        }
    }
}
