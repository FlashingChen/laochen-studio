import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import LaochenCore

/// Where each permission is granted. Shown in errors so a person or agent knows what to do.
public enum PermissionPane {
    public static let screenRecording = "System Settings > Privacy & Security > Screen & System Audio Recording"
    public static let microphone = "System Settings > Privacy & Security > Microphone"
    public static let camera = "System Settings > Privacy & Security > Camera"
    public static let accessibility = "System Settings > Privacy & Security > Accessibility"
    public static let inputMonitoring = "System Settings > Privacy & Security > Input Monitoring"

    /// The app that holds the permissions: the .app bundle when running from one, else the executable.
    public static var appPath: String {
        let bundle = Bundle.main.bundleURL
        return bundle.pathExtension == "app" ? bundle.path : (Bundle.main.executablePath ?? bundle.path)
    }
}

/// A snapshot of what the host process may do. Reading it never shows a prompt.
public struct PermissionStatus: Codable, Equatable, Sendable {
    public var screenRecording: Bool
    /// granted, denied, restricted or notDetermined.
    public var microphone: String
    /// granted, denied, restricted or notDetermined.
    public var camera: String
    public var accessibility: Bool
    public var inputMonitoring: Bool
    public var app: String

    public static func current() -> PermissionStatus {
        PermissionStatus(
            screenRecording: CGPreflightScreenCaptureAccess(),
            microphone: microphoneState(),
            camera: cameraState(),
            accessibility: AXIsProcessTrusted(),
            inputMonitoring: CGPreflightListenEventAccess(),
            app: PermissionPane.appPath
        )
    }

    public static func microphoneState() -> String {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: "granted"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "notDetermined"
        @unknown default: "unknown"
        }
    }

    public static func cameraState() -> String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: "granted"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "notDetermined"
        @unknown default: "unknown"
        }
    }

    /// True when the process may capture key events with a listen-only event tap.
    public var canTapEvents: Bool { inputMonitoring || accessibility }
}

public enum Permissions {
    public static func accessibility() -> Bool {
        AXIsProcessTrusted()
    }

    public static func screenRecordingDenied() -> LaochenError {
        LaochenError(.permissionDenied, "Screen recording permission is not granted to Laochen Studio.",
                     hint: "Open \(PermissionPane.screenRecording) and enable \(PermissionPane.appPath), then run `laochen app quit` and try again (macOS applies the change after the app restarts).")
    }

    public static func microphoneDenied() -> LaochenError {
        LaochenError(.permissionDenied, "Microphone permission is not granted to Laochen Studio.",
                     hint: "Open \(PermissionPane.microphone) and enable \(PermissionPane.appPath), then retry. Or record without --mic.")
    }

    public static func cameraDenied() -> LaochenError {
        LaochenError(.permissionDenied, "Camera permission is not granted to Laochen Studio.",
                     hint: "Open \(PermissionPane.camera) and enable \(PermissionPane.appPath), then retry. Or record without --camera.")
    }

    /// Asks for camera access when it has not been decided yet (this shows the macOS prompt, so call it only
    /// when a person or agent asked for the camera). Returns whether it is granted.
    public static func ensureCamera() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    /// Asks for microphone access when it has not been decided yet. Returns whether it is granted.
    public static func ensureMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
}
