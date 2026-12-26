import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import LaochenCore
@preconcurrency import ScreenCaptureKit

public struct WindowSnapshot: Codable, Sendable {
    public var frame: [Double]
    public var width: Double
    public var height: Double
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var coordinateSpace: String

    public init(frame: [Double], width: Double, height: Double, pixelWidth: Int, pixelHeight: Int, coordinateSpace: String) {
        self.frame = frame; self.width = width; self.height = height
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.coordinateSpace = coordinateSpace
    }
}

// MARK: - Listing

public struct DisplayTarget: Codable, Equatable, Sendable {
    public var id: UInt32
    public var name: String?
    /// x, y, width, height in global screen points (origin top-left of the main display).
    public var frame: [Double]
    /// Native pixel size.
    public var pixelSize: [Int]
    public var scale: Double
    public var isMain: Bool
}

public struct WindowTarget: Codable, Equatable, Sendable {
    public var id: UInt32
    public var title: String?
    public var app: String?
    public var bundleId: String?
    public var pid: Int32?
    public var frame: [Double]
    public var onScreen: Bool
    public var display: UInt32?

    public init(id: UInt32, title: String? = nil, app: String? = nil, bundleId: String? = nil, pid: Int32? = nil,
                frame: [Double], onScreen: Bool, display: UInt32? = nil) {
        self.id = id
        self.title = title
        self.app = app
        self.bundleId = bundleId
        self.pid = pid
        self.frame = frame
        self.onScreen = onScreen
        self.display = display
    }
}

public struct MicrophoneTarget: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var isDefault: Bool
}

public struct TargetListing: Codable, Equatable, Sendable {
    public var displays: [DisplayTarget]
    public var windows: [WindowTarget]
    public var microphones: [MicrophoneTarget]
    public var cameras: [CameraTarget] = []
}

/// What to record, as given on the command line.
public enum CaptureTargetSpec: Sendable, Equatable {
    case display(id: UInt32?)
    /// A window id (digits) or a case-insensitive part of its title or app name.
    case window(String)
    /// x, y, width, height in points relative to the display's top-left corner.
    case area(x: Double, y: Double, width: Double, height: Double, display: UInt32?)
}

/// A target resolved to something ScreenCaptureKit can capture, plus the geometry the cursor log needs.
public struct ResolvedTarget: @unchecked Sendable {
    public var filter: SCContentFilter
    /// Display-local points to capture, for `area` targets.
    public var sourceRect: CGRect?
    /// Captured area in global points.
    public var areaRect: CGRect
    public var pixelSize: CGSize
    public var scale: Double
    public var windowID: CGWindowID?
    public var summary: String
}

public enum CaptureTargets {
    // MARK: List

    @MainActor
    public static func list() async throws -> TargetListing {
        guard CGPreflightScreenCaptureAccess() else { throw Permissions.screenRecordingDenied() }
        let content = try await shareableContent()
        let displays = content.displays.map(displayTarget).sorted { $0.id < $1.id }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let rawWindows: [WindowTarget] = content.windows.compactMap { w in
            guard w.windowLayer == 0, w.frame.width >= 40, w.frame.height >= 40,
                  w.owningApplication?.processID != myPID else { return nil }
            let center = CGPoint(x: w.frame.midX, y: w.frame.midY)
            let display = content.displays.first { $0.frame.contains(center) }
            return WindowTarget(id: w.windowID, title: w.title, app: w.owningApplication?.applicationName,
                                bundleId: w.owningApplication?.bundleIdentifier, pid: w.owningApplication?.processID,
                                frame: rectArray(w.frame), onScreen: w.isOnScreen, display: display?.displayID)
        }
        // Preserve front-to-back stacking order so visual window hit-testing picks the topmost window under the pointer.
        let windows = sortFrontToBack(rawWindows, zOrder: windowZOrder())
        return TargetListing(displays: displays, windows: windows, microphones: microphones(), cameras: CameraDevices.list())
    }

    /// Sorts windows from frontmost to backmost using a `windowID -> zIndex` map (smaller index = closer to front).
    public static func sortFrontToBack(_ windows: [WindowTarget], zOrder: [UInt32: Int]) -> [WindowTarget] {
        windows.sorted { a, b in
            let za = zOrder[a.id] ?? Int.max
            let zb = zOrder[b.id] ?? Int.max
            if za != zb { return za < zb }
            return (a.app ?? "", a.title ?? "", a.id) < (b.app ?? "", b.title ?? "", b.id)
        }
    }

    private static func windowZOrder() -> [UInt32: Int] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var order: [UInt32: Int] = [:]
        order.reserveCapacity(info.count)
        for (index, entry) in info.enumerated() {
            if let num = entry[kCGWindowNumber as String] as? NSNumber {
                order[num.uint32Value] = index
            }
        }
        return order
    }

    public static func microphones() -> [MicrophoneTarget] {
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
        let defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID
        return session.devices.map { MicrophoneTarget(id: $0.uniqueID, name: $0.localizedName, isDefault: $0.uniqueID == defaultID) }
    }

    // MARK: Resolve

    @MainActor
    public static func resolve(_ spec: CaptureTargetSpec) async throws -> ResolvedTarget {
        guard CGPreflightScreenCaptureAccess() else { throw Permissions.screenRecordingDenied() }
        let content = try await shareableContent()
        switch spec {
        case .display(let id):
            let display = try pickDisplay(content, id: id)
            let t = displayTarget(display)
            return ResolvedTarget(
                filter: SCContentFilter(display: display, excludingWindows: ownHUDWindows(content)),
                sourceRect: nil, areaRect: display.frame, pixelSize: evenSize(Double(t.pixelSize[0]), Double(t.pixelSize[1])),
                scale: t.scale, windowID: nil, summary: "display \(display.displayID)")

        case .area(let x, let y, let w, let h, let displayID):
            let display = try pickDisplay(content, id: displayID)
            let t = displayTarget(display)
            let bounds = CGRect(x: 0, y: 0, width: display.frame.width, height: display.frame.height)
            let requested = CGRect(x: x, y: y, width: w, height: h)
            let clipped = requested.intersection(bounds)
            guard w > 0, h > 0, !clipped.isNull, clipped.width >= 16, clipped.height >= 16 else {
                throw LaochenError(.invalidValue, "The area \(Int(x)),\(Int(y)),\(Int(w)),\(Int(h)) is outside display \(display.displayID) (\(Int(bounds.width))x\(Int(bounds.height)) points).",
                                   hint: "Use x,y,w,h in points from the display's top-left corner. See `laochen record list-targets`.")
            }
            let global = clipped.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
            return ResolvedTarget(
                filter: SCContentFilter(display: display, excludingWindows: ownHUDWindows(content)),
                sourceRect: clipped, areaRect: global, pixelSize: evenSize(clipped.width * t.scale, clipped.height * t.scale),
                scale: t.scale, windowID: nil,
                summary: "area \(Int(clipped.minX)),\(Int(clipped.minY)),\(Int(clipped.width)),\(Int(clipped.height)) of display \(display.displayID)")

        case .window(let query):
            let window = try pickWindow(content, query: query)
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            let display = content.displays.first { $0.frame.contains(center) } ?? content.displays.first
            let scale = display.map { displayTarget($0).scale } ?? 2
            let label = [window.owningApplication?.applicationName, window.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " - ")
            return ResolvedTarget(
                filter: SCContentFilter(desktopIndependentWindow: window),
                sourceRect: nil, areaRect: window.frame,
                pixelSize: evenSize(window.frame.width * scale, window.frame.height * scale),
                scale: scale, windowID: window.windowID, summary: "window \(window.windowID) (\(label))")
        }
    }

    /// Resolves a single target window by numeric id or title/app substring and returns its live metadata and frame.
    @MainActor
    public static func findWindow(query: String) async throws -> WindowTarget {
        guard CGPreflightScreenCaptureAccess() else { throw Permissions.screenRecordingDenied() }
        let content = try await shareableContent()
        let window = try pickWindow(content, query: query)
        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        let display = content.displays.first { $0.frame.contains(center) }
        return WindowTarget(
            id: window.windowID,
            title: window.title,
            app: window.owningApplication?.applicationName,
            bundleId: window.owningApplication?.bundleIdentifier,
            pid: window.owningApplication?.processID,
            frame: rectArray(window.frame),
            onScreen: window.isOnScreen,
            display: display?.displayID
        )
    }

    /// Validate before asking for screen permission or beginning a capture.
    public static func validateSnapshot(query: String, gridStep: Double, output: String) throws {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LaochenError(.invalidValue, "Snapshot window must be a window id or title.")
        }
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ["png", "jpg", "jpeg"].contains(URL(fileURLWithPath: output).pathExtension.lowercased()) else {
            throw LaochenError(.invalidValue, "Snapshot output must end in .png, .jpg, or .jpeg.")
        }
        guard gridStep.isFinite, (10...2000).contains(gridStep) else {
            throw LaochenError(.invalidValue, "Grid step must be between 10 and 2000 points.")
        }
    }

    /// Captures a target window at its native backing scale and optionally annotates point coordinates.
    @MainActor
    public static func snapshotWindow(query: String, grid: Bool, gridStep: Double, output: URL) async throws -> WindowSnapshot {
        try validateSnapshot(query: query, gridStep: gridStep, output: output.path)
        guard CGPreflightScreenCaptureAccess() else { throw Permissions.screenRecordingDenied() }
        let content = try await shareableContent()
        let window = try pickWindow(content, query: query)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((window.frame.width * CGFloat(filter.pointPixelScale)).rounded()))
        config.height = max(1, Int((window.frame.height * CGFloat(filter.pointPixelScale)).rounded()))
        config.showsCursor = false
        let image: CGImage
        do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }
        catch { throw mapCaptureError(error) }
        let finalImage = try grid ? drawSnapshotGrid(image, frame: window.frame, step: gridStep) : image
        let ext = output.pathExtension.lowercased()
        guard let type = ext == "png" ? UTType.png : (["jpg", "jpeg"].contains(ext) ? UTType.jpeg : nil) else {
            throw LaochenError(.invalidValue, "Snapshot output must end in .png, .jpg, or .jpeg.")
        }
        guard let dest = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else {
            throw LaochenError(.ioError, "Cannot create snapshot at \(output.path).")
        }
        CGImageDestinationAddImage(dest, finalImage, nil)
        guard CGImageDestinationFinalize(dest) else { throw LaochenError(.ioError, "Cannot write snapshot at \(output.path).") }
        return WindowSnapshot(frame: rectArray(window.frame), width: window.frame.width, height: window.frame.height,
                              pixelWidth: finalImage.width, pixelHeight: finalImage.height, coordinateSpace: "window")
    }

    @MainActor
    static func drawSnapshotGrid(_ image: CGImage, frame: CGRect, step: Double) throws -> CGImage {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw LaochenError(.captureFailed, "Cannot allocate snapshot grid image.")
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let sx = CGFloat(image.width) / frame.width, sy = CGFloat(image.height) / frame.height
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.45))
        ctx.setLineWidth(max(1, sx))
        for x in stride(from: 0.0, through: frame.width, by: step) {
            ctx.move(to: CGPoint(x: x * sx, y: 0)); ctx.addLine(to: CGPoint(x: x * sx, y: CGFloat(image.height)))
        }
        for y in stride(from: 0.0, through: frame.height, by: step) {
            ctx.move(to: CGPoint(x: 0, y: CGFloat(image.height) - y * sy)); ctx.addLine(to: CGPoint(x: CGFloat(image.width), y: CGFloat(image.height) - y * sy))
        }
        ctx.strokePath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 11 * sx, weight: .bold),
                                                     .foregroundColor: NSColor.white, .backgroundColor: NSColor.black.withAlphaComponent(0.7)]
        for x in stride(from: 0.0, through: frame.width, by: step) {
            for y in stride(from: 0.0, through: frame.height, by: step) {
                ("\(Int(x)),\(Int(y))" as NSString).draw(at: CGPoint(x: x * sx + 2, y: max(0, CGFloat(image.height) - y * sy - 16 * sy)), withAttributes: attrs)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let result = ctx.makeImage() else { throw LaochenError(.captureFailed, "Cannot create snapshot grid image.") }
        return result
    }

    /// Raises the specific AX window, then verifies activation and the visible window stack.
    @MainActor
    public static func activateWindow(_ target: WindowTarget) async -> Bool {
        guard let pid = target.pid, target.frame.count == 4,
              let app = NSRunningApplication(processIdentifier: pid) else { return false }
        let element = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return false }
        let expected = CGRect(x: target.frame[0], y: target.frame[1], width: target.frame[2], height: target.frame[3])
        let match = windows.first { window in
            var position: CFTypeRef?
            var size: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
                  AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
                  let position, let size,
                  CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return false }
            var point = CGPoint.zero
            var dimensions = CGSize.zero
            guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
                  AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return false }
            return abs(point.x - expected.minX) < 2 && abs(point.y - expected.minY) < 2 &&
                abs(dimensions.width - expected.width) < 2 && abs(dimensions.height - expected.height) < 2
        }
        guard let match else { return false }
        _ = app.activate(options: [.activateAllWindows])
        _ = AXUIElementPerformAction(match, kAXRaiseAction as CFString)
        _ = AXUIElementSetAttributeValue(match, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(match, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        for attempt in 0...12 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && windowIsUnobscured(target) { return true }
            if attempt < 12 { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        return false
    }

    private static func windowIsUnobscured(_ target: WindowTarget) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              target.frame.count == 4 else { return false }
        let rect = CGRect(x: target.frame[0], y: target.frame[1], width: target.frame[2], height: target.frame[3])
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for info in list {
            guard let id = info[kCGWindowNumber as String] as? UInt32 else { continue }
            if id == target.id { return true }
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let other = CGRect(dictionaryRepresentation: bounds), other.intersects(rect) else { continue }
            return false
        }
        return false
    }

    // MARK: Helpers

    /// Titles of the app's own recording HUD and area overlay. They never appear in a recording.
    public static let hudWindowTitles: Set<String> = ["LaochenRecordHUD", "LaochenAreaOverlay", "LaochenCameraPreview", "LaochenActApprovalHUD"]

    private static func ownHUDWindows(_ content: SCShareableContent) -> [SCWindow] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.filter { $0.owningApplication?.processID == myPID && hudWindowTitles.contains($0.title ?? "") }
    }

    private static func shareableContent() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw mapCaptureError(error)
        }
    }

    /// Turns ScreenCaptureKit failures into stable errors. A declined permission is `permission_denied`.
    public static func mapCaptureError(_ error: Error) -> LaochenError {
        if let e = error as? LaochenError { return e }
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.userDeclined.rawValue {
            return Permissions.screenRecordingDenied()
        }
        return LaochenError(.captureFailed, "Screen capture failed: \(ns.localizedDescription) (\(ns.domain) \(ns.code)).")
    }

    private static func pickDisplay(_ content: SCShareableContent, id: UInt32?) throws -> SCDisplay {
        if let id {
            guard let d = content.displays.first(where: { $0.displayID == id }) else {
                throw LaochenError(.targetNotFound, "No display with id \(id).", hint: "Run `laochen record list-targets`.")
            }
            return d
        }
        // No display named: the one the pointer is on (where the person is working), else the main one.
        if let mouse = CGEvent(source: nil)?.location, let d = content.displays.first(where: { $0.frame.contains(mouse) }) {
            return d
        }
        let main = CGMainDisplayID()
        guard let d = content.displays.first(where: { $0.displayID == main }) ?? content.displays.first else {
            throw LaochenError(.targetNotFound, "No display is available to record.")
        }
        return d
    }

    private static func pickWindow(_ content: SCShareableContent, query: String) throws -> SCWindow {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let candidates = content.windows.filter { $0.windowLayer == 0 && $0.owningApplication?.processID != myPID }
        if let id = UInt32(query.trimmingCharacters(in: .whitespaces)) {
            guard let w = candidates.first(where: { $0.windowID == id }) else {
                throw LaochenError(.targetNotFound, "No window with id \(id).", hint: "Run `laochen record list-targets`. Window ids change when windows are closed and reopened.")
            }
            return w
        }
        let needle = query.lowercased()
        let exact = candidates.filter { ($0.title ?? "").lowercased() == needle }
        let matches = !exact.isEmpty ? exact : candidates.filter {
            ($0.title ?? "").lowercased().contains(needle) || ($0.owningApplication?.applicationName ?? "").lowercased().contains(needle)
        }
        let onScreen = matches.filter(\.isOnScreen)
        let pool = onScreen.isEmpty ? matches : onScreen
        guard let first = pool.first else {
            throw LaochenError(.targetNotFound, "No window matches \"\(query)\".", hint: "Run `laochen record list-targets` and pass a window id.")
        }
        if pool.count > 1 {
            let list = pool.prefix(5).map { "\($0.windowID) (\($0.owningApplication?.applicationName ?? "?"): \($0.title ?? ""))" }.joined(separator: ", ")
            throw LaochenError(.targetNotFound, "\"\(query)\" matches \(pool.count) windows: \(list).", hint: "Pass the window id instead.")
        }
        return first
    }

    static func displayTarget(_ d: SCDisplay) -> DisplayTarget {
        var pixel = [Int(d.width), Int(d.height)]
        var scale = 1.0
        if let mode = CGDisplayCopyDisplayMode(d.displayID), mode.width > 0 {
            pixel = [mode.pixelWidth, mode.pixelHeight]
            scale = Double(mode.pixelWidth) / Double(mode.width)
        }
        let name = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == d.displayID
        }?.localizedName
        return DisplayTarget(id: d.displayID, name: name, frame: rectArray(d.frame), pixelSize: pixel, scale: scale,
                             isMain: d.displayID == CGMainDisplayID())
    }

    static func rectArray(_ r: CGRect) -> [Double] { [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)].map { ($0 * 10).rounded() / 10 } }

    static func evenSize(_ w: Double, _ h: Double) -> CGSize {
        CGSize(width: max(2, (Int(w.rounded()) / 2) * 2), height: max(2, (Int(h.rounded()) / 2) * 2))
    }
}
