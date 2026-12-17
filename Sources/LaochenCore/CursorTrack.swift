import Foundation

// MARK: - cursor.jsonl (PRD section 9)
//
// One JSON object per line. The first line is a `meta` record, the rest are events on the
// video's clock (`t` = seconds since the first video frame). Coordinates:
//   x, y     pixels of the captured video (origin top-left)
//   nx, ny   the same position normalized to the captured area (0...1); outside the range
//            when the pointer was outside the captured area
//
// Privacy: key events never contain typed characters. They only say that
// a key went down, which modifiers were held, and, for navigation keys, which one.

/// First line of `cursor.jsonl`.
public struct CursorMeta: Codable, Equatable, Sendable {
    public var type: String
    public var version: Int
    /// Pixel size of the captured video.
    public var captureSize: [Int]
    /// Captured area in global screen points: x, y, width, height (origin top-left of the main display).
    public var area: [Double]
    /// Pixels per point of the captured area.
    public var scale: Double
    /// `eventTap` (mouse, scroll and keys) or `nsevent` (mouse and scroll only).
    public var source: String
    public var keyEventsCaptured: Bool
    public var cursorShapesCaptured: Bool

    public init(captureSize: [Int], area: [Double], scale: Double, source: String,
                keyEventsCaptured: Bool, cursorShapesCaptured: Bool) {
        self.type = "meta"
        self.version = 1
        self.captureSize = captureSize
        self.area = area
        self.scale = scale
        self.source = source
        self.keyEventsCaptured = keyEventsCaptured
        self.cursorShapesCaptured = cursorShapesCaptured
    }
}

public enum CursorEventType: String, Codable, Sendable {
    case move, click, scroll, key, cursor
}

public struct CursorEvent: Codable, Equatable, Sendable {
    public var t: Double
    public var type: CursorEventType
    public var x: Double?
    public var y: Double?
    public var nx: Double?
    public var ny: Double?
    /// click: `left`, `right` or `other`.
    public var button: String?
    /// click: `down` or `up`.
    public var state: String?
    /// scroll deltas in points.
    public var dx: Double?
    public var dy: Double?
    /// key: return, tab, escape, delete, forwardDelete, left, right, up, down. Nil for any other key.
    public var special: String?
    /// key: held modifiers, from `cmd`, `shift`, `option`, `control`.
    public var mods: [String]?
    /// cursor: arrow, ibeam, pointingHand, closedHand, openHand, crosshair, resizeLeftRight, resizeUpDown, notAllowed, other.
    public var shape: String?

    public init(t: Double, type: CursorEventType, x: Double? = nil, y: Double? = nil, nx: Double? = nil, ny: Double? = nil,
                button: String? = nil, state: String? = nil, dx: Double? = nil, dy: Double? = nil,
                special: String? = nil, mods: [String]? = nil, shape: String? = nil) {
        self.t = t; self.type = type; self.x = x; self.y = y; self.nx = nx; self.ny = ny
        self.button = button; self.state = state; self.dx = dx; self.dy = dy
        self.special = special; self.mods = mods; self.shape = shape
    }

    public static func move(t: Double, nx: Double, ny: Double) -> CursorEvent {
        CursorEvent(t: t, type: .move, nx: nx, ny: ny)
    }

    public static func click(t: Double, nx: Double, ny: Double, button: String = "left", down: Bool = true) -> CursorEvent {
        CursorEvent(t: t, type: .click, nx: nx, ny: ny, button: button, state: down ? "down" : "up")
    }

    public static func key(t: Double, special: String? = nil, mods: [String] = []) -> CursorEvent {
        CursorEvent(t: t, type: .key, special: special, mods: mods.isEmpty ? nil : mods)
    }

    /// True for events that carry a pointer position.
    public var hasPosition: Bool { nx != nil && ny != nil }

    /// Rounds for compact output: milliseconds, tenth of a pixel, 5 decimals normalized.
    func rounded() -> CursorEvent {
        func r(_ v: Double?, _ scale: Double) -> Double? { v.map { ($0 * scale).rounded() / scale } }
        var e = self
        e.t = (t * 1000).rounded() / 1000
        e.x = r(x, 10); e.y = r(y, 10); e.nx = r(nx, 100_000); e.ny = r(ny, 100_000)
        e.dx = r(dx, 10); e.dy = r(dy, 10)
        return e
    }
}

public struct CursorTrack: Equatable, Sendable {
    public var meta: CursorMeta?
    /// Sorted by time.
    public var events: [CursorEvent]
    /// Lines that could not be read (kept so callers can warn, never fatal).
    public var skippedLines: Int

    public init(meta: CursorMeta? = nil, events: [CursorEvent] = [], skippedLines: Int = 0) {
        self.meta = meta
        self.events = events
        self.skippedLines = skippedLines
    }

    // MARK: Parsing

    /// Parses `cursor.jsonl`. Unreadable lines and unknown event types are skipped. Events missing
    /// `nx`/`ny` get them from `x`/`y` and the meta capture size when it is known.
    public static func parse(_ data: Data) -> CursorTrack {
        let decoder = JSONDecoder()
        struct Probe: Decodable { var type: String? }
        var meta: CursorMeta?
        var events: [CursorEvent] = []
        var skipped = 0
        for slice in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            let line = Data(slice)
            guard let probe = try? decoder.decode(Probe.self, from: line), let type = probe.type else {
                skipped += 1
                continue
            }
            if type == "meta" {
                if meta == nil, let m = try? decoder.decode(CursorMeta.self, from: line) { meta = m } else { skipped += 1 }
                continue
            }
            guard CursorEventType(rawValue: type) != nil else { continue } // future event types
            guard var e = try? decoder.decode(CursorEvent.self, from: line), e.t.isFinite else {
                skipped += 1
                continue
            }
            if let size = meta?.captureSize, size.count == 2, size[0] > 0, size[1] > 0 {
                if e.nx == nil, let x = e.x { e.nx = x / Double(size[0]) }
                if e.ny == nil, let y = e.y { e.ny = y / Double(size[1]) }
            }
            events.append(e)
        }
        if !isSorted(events) { events.sort { $0.t < $1.t } }
        return CursorTrack(meta: meta, events: events, skippedLines: skipped)
    }

    private static func isSorted(_ events: [CursorEvent]) -> Bool {
        zip(events, events.dropFirst()).allSatisfy { $0.t <= $1.t }
    }

    // MARK: Writing

    /// The `cursor.jsonl` bytes: the meta line, then one line per event.
    public func jsonlData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var out = Data()
        if let meta {
            out.append(try encoder.encode(meta))
            out.append(0x0A)
        }
        for e in events {
            out.append(try encoder.encode(e.rounded()))
            out.append(0x0A)
        }
        return out
    }

    // MARK: Queries

    /// Events that count as user activity for idle detection (everything except cursor shape changes).
    public var activityTimes: [Double] {
        events.filter { $0.type != .cursor }.map(\.t)
    }

    public var keyEventCount: Int { events.lazy.filter { $0.type == .key }.count }
    public var clickCount: Int { events.lazy.filter { $0.type == .click && $0.state != "up" }.count }
}

extension ProjectPackage {
    /// Reads and parses the project's `cursor.jsonl`.
    public func loadCursorTrack(for project: Project) throws -> CursorTrack {
        guard let file = project.sources.cursor?.file else {
            throw LaochenError(.noCursorData, "This project has no cursor data.",
                               hint: "Cursor and key data exists only for projects made with `laochen record start`.")
        }
        let url = self.url.appendingPathComponent(file)
        guard let data = try? Data(contentsOf: url) else {
            throw LaochenError(.noCursorData, "Cannot read \(file) in the project.",
                               hint: "Cursor and key data exists only for projects made with `laochen record start`.")
        }
        return CursorTrack.parse(data)
    }
}
