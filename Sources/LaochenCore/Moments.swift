import Foundation

public enum MomentKind: String, Codable, Sendable, CaseIterable {
    case click, zoom, tilt, all
}

public struct Moment: Codable, Equatable, Sendable {
    public var kind: String
    public var sourceTime: Double
    public var sourceEnd: Double?
    public var timelineTime: Double?
    public var timelineEnd: Double?
    public var x: Double?
    public var y: Double?
    public var button: String?
    public var clickCount: Int?
    public var scale: Double?
    public var id: String?

    public init(
        kind: String,
        sourceTime: Double,
        sourceEnd: Double? = nil,
        timelineTime: Double? = nil,
        timelineEnd: Double? = nil,
        x: Double? = nil,
        y: Double? = nil,
        button: String? = nil,
        clickCount: Int? = nil,
        scale: Double? = nil,
        id: String? = nil
    ) {
        self.kind = kind
        self.sourceTime = sourceTime
        self.sourceEnd = sourceEnd
        self.timelineTime = timelineTime
        self.timelineEnd = timelineEnd
        self.x = x
        self.y = y
        self.button = button
        self.clickCount = clickCount
        self.scale = scale
        self.id = id
    }
}

public enum ProjectMoments {
    public static func extract(
        project: Project,
        cursor: CursorTrack?,
        kind: MomentKind = .all,
        from: Double? = nil,
        to: Double? = nil,
        source: Bool = false,
        dedupeWindow: Double = 0.6
    ) -> [Moment] {
        let map = project.timeMap
        var items: [Moment] = []

        if (kind == .click || kind == .all), let cursor {
            items.append(contentsOf: extractClicks(cursor: cursor, map: map, dedupeWindow: dedupeWindow))
        }

        if kind == .zoom || kind == .all {
            for z in project.zoomSegments {
                let spans = map.spans(forSource: z.start, z.end)
                items.append(Moment(
                    kind: "zoom",
                    sourceTime: z.start,
                    sourceEnd: z.end,
                    timelineTime: spans.first?.timelineStart,
                    timelineEnd: spans.last?.timelineEnd,
                    x: z.center.count > 0 ? z.center[0] : nil,
                    y: z.center.count > 1 ? z.center[1] : nil,
                    scale: z.scale,
                    id: z.id
                ))
            }
        }

        if kind == .tilt || kind == .all {
            for t in project.tiltSegments {
                let spans = map.spans(forSource: t.start, t.end)
                items.append(Moment(
                    kind: "tilt",
                    sourceTime: t.start,
                    sourceEnd: t.end,
                    timelineTime: spans.first?.timelineStart,
                    timelineEnd: spans.last?.timelineEnd,
                    scale: t.scale,
                    id: t.id
                ))
            }
        }

        if from != nil || to != nil {
            items = items.filter { matchesRange($0, from: from, to: to, source: source) }
        }

        items.sort { lhs, rhs in
            let lt = lhs.timelineTime ?? lhs.sourceTime
            let rt = rhs.timelineTime ?? rhs.sourceTime
            if lt != rt { return lt < rt }
            if lhs.sourceTime != rhs.sourceTime { return lhs.sourceTime < rhs.sourceTime }
            return (lhs.id ?? "") < (rhs.id ?? "")
        }

        return items
    }

    private static func extractClicks(cursor: CursorTrack, map: TimeMap, dedupeWindow: Double) -> [Moment] {
        let downs = cursor.events
            .filter { $0.type == .click && ($0.state ?? "down") == "down" }
            .sorted { $0.t < $1.t }

        var grouped: [(first: CursorEvent, lastTime: Double, count: Int)] = []
        for event in downs {
            if dedupeWindow > 0, let last = grouped.last, event.t - last.lastTime <= dedupeWindow {
                grouped[grouped.count - 1].lastTime = event.t
                grouped[grouped.count - 1].count += 1
            } else {
                grouped.append((first: event, lastTime: event.t, count: 1))
            }
        }

        return grouped.map { group in
            let first = group.first
            let timelineTime: Double? = switch map.timeline(forSource: first.t) {
            case .at(let t, _, _): t
            case .cut: nil
            }
            return Moment(
                kind: "click",
                sourceTime: first.t,
                timelineTime: timelineTime,
                x: first.nx,
                y: first.ny,
                button: first.button,
                clickCount: group.count
            )
        }
    }

    private static func matchesRange(_ m: Moment, from: Double?, to: Double?, source: Bool) -> Bool {
        let start: Double
        let end: Double
        if source {
            start = m.sourceTime
            end = m.sourceEnd ?? m.sourceTime
        } else {
            guard let t = m.timelineTime else { return false }
            start = t
            end = m.timelineEnd ?? t
        }
        let isSegment = end > start
        if let from {
            if isSegment {
                if end <= from { return false }
            } else if start < from {
                return false
            }
        }
        if let to {
            if isSegment {
                if start >= to { return false }
            } else if start > to {
                return false
            }
        }
        return true
    }
}
