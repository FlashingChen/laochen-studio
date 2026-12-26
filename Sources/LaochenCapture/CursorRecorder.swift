import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import LaochenCore

/// Maps global screen points to the captured area. A window's frame can move while recording.
final class CaptureGeometry: @unchecked Sendable {
    private let lock = NSLock()
    private var rect: CGRect
    let pixelSize: CGSize
    let scale: Double
    let windowID: CGWindowID?

    init(rect: CGRect, pixelSize: CGSize, scale: Double, windowID: CGWindowID?) {
        self.rect = rect
        self.pixelSize = pixelSize
        self.scale = scale
        self.windowID = windowID
    }

    var currentRect: CGRect {
        lock.lock(); defer { lock.unlock() }
        return rect
    }

    func update(_ r: CGRect) {
        lock.lock(); defer { lock.unlock() }
        if r.width > 1, r.height > 1 { rect = r }
    }

    /// Normalized and pixel position of a global point.
    func map(_ p: CGPoint) -> (nx: Double, ny: Double, x: Double, y: Double) {
        let r = currentRect
        let nx = (p.x - r.minX) / r.width
        let ny = (p.y - r.minY) / r.height
        return (nx, ny, nx * pixelSize.width, ny * pixelSize.height)
    }
}

/// Thread-safe buffer of events stamped on the host clock. They get video time when the recording stops,
/// because the video's time zero (its first frame) is only known after the stream has started.
final class CursorLog: @unchecked Sendable {
    private struct Raw { var abs: Double; var event: CursorEvent }
    private let lock = NSLock()
    private var raw: [Raw] = []

    func append(_ event: CursorEvent, at abs: Double) {
        lock.lock(); defer { lock.unlock() }
        raw.append(Raw(abs: abs, event: event))
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return raw.count
    }

    /// Events on the recording clock, within `0...duration`. The last position-carrying event from before
    /// time zero is kept as a move at 0 so the cursor has a starting point.
    func events(clock: RecordingClock, duration: Double) -> [CursorEvent] {
        lock.lock()
        let all = raw
        lock.unlock()
        var out: [CursorEvent] = []
        var startingPoint: CursorEvent?
        var startingShape: CursorEvent?
        for r in all {
            guard let t = clock.relative(r.abs) else { continue }
            var e = r.event
            if t < 0 {
                if e.type == .cursor { startingShape = e }
                else if e.hasPosition, e.type != .scroll { startingPoint = e }
                continue
            }
            guard t <= duration + 0.05 else { continue }
            e.t = min(t, duration)
            out.append(e)
        }
        if var s = startingShape {
            s.t = 0
            out.insert(s, at: 0)
        }
        if var s = startingPoint {
            s.t = 0
            s.type = .move
            s.button = nil; s.state = nil; s.dx = nil; s.dy = nil
            out.insert(s, at: 0)
        }
        return out.sorted { $0.t < $1.t }
    }
}

/// Records mouse, scroll, key and cursor-shape events while a recording runs.
///
/// With Input Monitoring or Accessibility permission it uses a listen-only CGEventTap (mouse, scroll and
/// keys). Without it, NSEvent global monitors give mouse and scroll only, and `keyEventsCaptured` stays false.
/// Keys are stored as "a key was pressed" plus modifiers and navigation keys: never the typed character.
final class CursorRecorder: @unchecked Sendable {
    private let log: CursorLog
    private let geometry: CaptureGeometry
    private let isOwnClick: @Sendable (CGPoint) -> Bool
    private let lock = NSLock()
    private var lastMove = 0.0
    private var lastShape: String?

    private(set) var source = "none"
    private(set) var keyEventsCaptured = false
    private(set) var shapesCaptured = false

    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var tapPort: CFMachPort?
    private var monitors: [Any] = []
    private var shapeTimer: Timer?
    private var windowTimer: Timer?

    static let moveInterval = 1.0 / 120.0

    init(log: CursorLog, geometry: CaptureGeometry,
         isOwnClick: @escaping @Sendable (CGPoint) -> Bool = CursorRecorder.isOwnWindowClickOnScreen) {
        self.log = log
        self.geometry = geometry
        self.isOwnClick = isOwnClick
    }

    // MARK: Start / stop

    @MainActor
    func start(permissions: PermissionStatus) {
        let initial = CGEvent(source: nil)?.location
        if let p = initial { emitPosition(.move, at: p, abs: hostSeconds()) }

        if permissions.canTapEvents, startEventTap() {
            source = "eventTap"
            keyEventsCaptured = true
        } else {
            startMonitors()
            source = "nsevent"
            keyEventsCaptured = false
        }
        startShapePolling()
        startWindowTracking()
    }

    @MainActor
    func stop() {
        shapeTimer?.invalidate(); shapeTimer = nil
        windowTimer?.invalidate(); windowTimer = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        stopEventTap()
    }

    // MARK: Event tap

    private static let tapTypes: [CGEventType] = [
        .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
        .scrollWheel, .keyDown,
    ]

    private func startEventTap() -> Bool {
        let mask = Self.tapTypes.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        final class Ready: @unchecked Sendable {
            let semaphore = DispatchSemaphore(value: 0)
            var ok = false
        }
        let ready = Ready()
        let refconAddress = Int(bitPattern: Unmanaged.passUnretained(self).toOpaque())
        let thread = Thread { [self] in
            let callback: CGEventTapCallBack = { _, type, event, refcon in
                if let refcon {
                    Unmanaged<CursorRecorder>.fromOpaque(refcon).takeUnretainedValue().handleTap(type: type, event: event)
                }
                return Unmanaged.passUnretained(event)
            }
            guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                               eventsOfInterest: mask, callback: callback,
                                               userInfo: UnsafeMutableRawPointer(bitPattern: refconAddress)) else {
                ready.semaphore.signal()
                return
            }
            let runLoop = CFRunLoopGetCurrent()
            lock.lock()
            tapPort = port
            tapRunLoop = runLoop
            lock.unlock()
            let sourceRef = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            CFRunLoopAddSource(runLoop, sourceRef, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            ready.ok = true
            ready.semaphore.signal()
            CFRunLoopRun()
        }
        thread.name = "laochen.cursor.tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = ready.semaphore.wait(timeout: .now() + 3)
        if ready.ok { tapThread = thread }
        return ready.ok
    }

    private func stopEventTap() {
        lock.lock()
        let port = tapPort, runLoop = tapRunLoop
        tapPort = nil
        tapRunLoop = nil
        lock.unlock()
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let runLoop { CFRunLoopStop(runLoop) }
        tapThread = nil
    }

    fileprivate func handleTap(type: CGEventType, event: CGEvent) {
        let now = hostSeconds()
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            lock.lock()
            let port = tapPort
            lock.unlock()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            emitMove(at: event.location, abs: now)
        case .leftMouseDown: emitClick("left", down: true, at: event.location, abs: now)
        case .leftMouseUp: emitClick("left", down: false, at: event.location, abs: now)
        case .rightMouseDown: emitClick("right", down: true, at: event.location, abs: now)
        case .rightMouseUp: emitClick("right", down: false, at: event.location, abs: now)
        case .otherMouseDown: emitClick("other", down: true, at: event.location, abs: now)
        case .otherMouseUp: emitClick("other", down: false, at: event.location, abs: now)
        case .scrollWheel:
            let dy = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            let dx = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)
            emitScroll(dx: dx, dy: dy, at: event.location, abs: now)
        case .keyDown:
            // Only the key code and modifiers are read. The typed character is never looked at.
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            emitKey(code: code, flags: event.flags, abs: now)
        default:
            break
        }
    }

    // MARK: NSEvent fallback (mouse and scroll only)

    @MainActor
    private func startMonitors() {
        let masks: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel,
        ]
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: masks) { [self] event in
            let now = hostSeconds()
            let p = Self.globalPoint(NSEvent.mouseLocation)
            switch event.type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: emitMove(at: p, abs: now)
            case .leftMouseDown: emitClick("left", down: true, at: p, abs: now)
            case .leftMouseUp: emitClick("left", down: false, at: p, abs: now)
            case .rightMouseDown: emitClick("right", down: true, at: p, abs: now)
            case .rightMouseUp: emitClick("right", down: false, at: p, abs: now)
            case .otherMouseDown: emitClick("other", down: true, at: p, abs: now)
            case .otherMouseUp: emitClick("other", down: false, at: p, abs: now)
            case .scrollWheel: emitScroll(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, at: p, abs: now)
            default: break
            }
        }
        if let monitor { monitors.append(monitor) }
    }

    /// AppKit mouse location (origin bottom-left of the main display) to global top-left coordinates.
    private static func globalPoint(_ p: NSPoint) -> CGPoint {
        CGPoint(x: p.x, y: CGDisplayBounds(CGMainDisplayID()).height - p.y)
    }

    // MARK: Emit

    private func emitPosition(_ type: CursorEventType, at p: CGPoint, abs: Double) {
        let m = geometry.map(p)
        log.append(CursorEvent(t: 0, type: type, x: m.x, y: m.y, nx: m.nx, ny: m.ny), at: abs)
    }

    private func emitMove(at p: CGPoint, abs: Double) {
        lock.lock()
        let skip = abs - lastMove < Self.moveInterval
        if !skip { lastMove = abs }
        lock.unlock()
        if !skip { emitPosition(.move, at: p, abs: abs) }
    }

    /// Ignore clicks delivered to our own panels, while preserving clicks on windows above them.
    static func isOwnWindowClick(at point: CGPoint, windows: [[String: Any]], ownPID: Int32) -> Bool {
        for info in windows {
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.contains(point),
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let layer = info[kCGWindowLayer as String] as? Int, layer >= 0,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0 else { continue }
            if pid == ownPID { return true }
            if layer == 0 { return false }
        }
        return false
    }

    private static func isOwnWindowClickOnScreen(_ point: CGPoint) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        return isOwnWindowClick(at: point, windows: windows, ownPID: ProcessInfo.processInfo.processIdentifier)
    }

    func emitClick(_ button: String, down: Bool, at p: CGPoint, abs: Double) {
        if isOwnClick(p) { return }
        let m = geometry.map(p)
        log.append(CursorEvent(t: 0, type: .click, x: m.x, y: m.y, nx: m.nx, ny: m.ny, button: button, state: down ? "down" : "up"), at: abs)
    }

    private func emitScroll(dx: Double, dy: Double, at p: CGPoint, abs: Double) {
        guard dx != 0 || dy != 0 else { return }
        let m = geometry.map(p)
        log.append(CursorEvent(t: 0, type: .scroll, x: m.x, y: m.y, nx: m.nx, ny: m.ny, dx: dx, dy: dy), at: abs)
    }

    private func emitKey(code: Int, flags: CGEventFlags, abs: Double) {
        var mods: [String] = []
        if flags.contains(.maskCommand) { mods.append("cmd") }
        if flags.contains(.maskShift) { mods.append("shift") }
        if flags.contains(.maskAlternate) { mods.append("option") }
        if flags.contains(.maskControl) { mods.append("control") }
        log.append(CursorEvent.key(t: 0, special: Self.specialKey(code), mods: mods), at: abs)
    }

    /// Navigation and editing keys only. Every other key is just "a key".
    static func specialKey(_ code: Int) -> String? {
        switch code {
        case 36, 76: "return"
        case 48: "tab"
        case 53: "escape"
        case 51: "delete"
        case 117: "forwardDelete"
        case 123: "left"
        case 124: "right"
        case 125: "down"
        case 126: "up"
        default: nil
        }
    }

    // MARK: Cursor shape and window tracking

    @MainActor
    private func startShapePolling() {
        shapesCaptured = true
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [self] _ in
            MainActor.assumeIsolated { pollShape() }
        }
        RunLoop.main.add(timer, forMode: .common)
        shapeTimer = timer
        pollShape()
    }

    @MainActor
    private func pollShape() {
        let name = Self.shapeName(NSCursor.currentSystem)
        lock.lock()
        let changed = name != lastShape
        if changed { lastShape = name }
        lock.unlock()
        if changed { log.append(CursorEvent(t: 0, type: .cursor, shape: name), at: hostSeconds()) }
    }

    @MainActor
    static func shapeName(_ cursor: NSCursor?) -> String {
        guard let cursor else { return "arrow" }
        let known: [(String, NSCursor)] = [
            ("arrow", .arrow), ("ibeam", .iBeam), ("pointingHand", .pointingHand), ("closedHand", .closedHand),
            ("openHand", .openHand), ("crosshair", .crosshair), ("resizeLeftRight", .columnResize),
            ("resizeUpDown", .rowResize), ("notAllowed", .operationNotAllowed), ("contextMenu", .contextualMenu),
        ]
        return known.first { $0.1 == cursor }?.0 ?? "other"
    }

    @MainActor
    private func startWindowTracking() {
        guard let id = geometry.windowID else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [geometry] _ in
            guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
                  let bounds = info.first?[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return }
            geometry.update(rect)
        }
        RunLoop.main.add(timer, forMode: .common)
        windowTimer = timer
    }
}
