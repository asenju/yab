import Foundation
import CoreGraphics

enum TilePattern: String, CaseIterable, Equatable {
    case grid = "Grid"
    case left = "Main on Left"
    case right = "Main on Right"
    case top = "Main on Top"
    case bottom = "Main on Bottom"
    case columns = "Columns"
    case rows = "Rows"

    static func available(_ count: Int) -> [Self] {
        // Two have no main one: beside it is Columns, under it is Rows.
        count == 2 ? [.columns, .rows] : allCases.filter { $0 != .grid || count == 4 }
    }

    var symbol: String {
        switch self {
        case .grid: "rectangle.split.2x2"
        case .left: "rectangle.lefthalf.filled"
        case .right: "rectangle.righthalf.filled"
        case .top: "rectangle.tophalf.filled"
        case .bottom: "rectangle.bottomhalf.filled"
        case .columns: "rectangle.split.2x1"
        case .rows: "rectangle.split.1x2"
        }
    }
}

/// The tab order is independent of the keyboard focus and the tab strip.
/// Changing layout never takes a web view away from its stage.
struct TabTiles: Equatable {
    var ids: [UUID]
    var pattern: TilePattern
    var shares: [Int: CGFloat] = [:]
    /// Which tile a tile's plain link clicks open in (TileLinks.swift).
    var links: [UUID: UUID] = [:]
    var scrollsTogether = false

    init(ids: [UUID]) {
        self.ids = ids
        pattern = ids.count == 4 ? .grid : ids.count == 2 ? .columns : .left
    }

    /// The group without the ones that went, what the rest do together kept.
    /// Four can become three. Below three there is no group.
    func keeping(_ left: [UUID]) -> TabTiles? {
        guard left != ids else { return self }
        guard left.count >= 3 else { return nil }
        return with(left)
    }

    /// One more, in the layout chosen if it was chosen.
    func adding(_ id: UUID) -> TabTiles {
        var group = with(ids + [id])
        if pattern != TabTiles(ids: ids).pattern, TilePattern.available(group.ids.count).contains(pattern) { group.pattern = pattern }
        return group
    }

    /// `new` in `old`'s place, links into it and out of it with it.
    func replacing(_ old: UUID, with new: UUID) -> TabTiles {
        let swap = { (id: UUID) in id == old ? new : id }
        var group = self
        group.ids = ids.map(swap)
        group.links = Dictionary(uniqueKeysWithValues: links.map { (swap($0.key), swap($0.value)) })
        return group
    }

    private func with(_ ids: [UUID]) -> TabTiles {
        var group = TabTiles(ids: ids)
        group.links = links.filter { ids.contains($0.key) && ids.contains($0.value) }
        group.scrollsTogether = scrollsTogether
        return group
    }

    func role(of id: UUID) -> TileRole {
        guard ids.contains(id) else { return [] }
        var role: TileRole = []
        if links[id] != nil { role.insert(.links) }
        if scrollsTogether { role.insert(.scroll) }
        return role
    }

    struct Handle {
        let frame: CGRect
        let vertical: Bool
        let value: CGFloat
        let range: ClosedRange<CGFloat>
        let length: CGFloat

        func clamped(_ fraction: CGFloat) -> CGFloat {
            min(range.upperBound, max(range.lowerBound, fraction))
        }
    }

    struct Plan {
        let frames: [CGRect]
        let handles: [Handle]
    }

    /// Split each band into cells, reserving the gutters before measuring
    /// the cuts. Layout probes can give us a room smaller than one gutter.
    func plan(in bounds: CGRect) -> Plan {
        var handles: [Handle] = []
        func divide(_ area: CGRect, columns: Bool, count: Int) -> [CGRect] {
            let length = columns ? area.width : area.height
            let gap = min(8, floor(length / CGFloat(count - 1)))
            let span = length - gap * CGFloat(count - 1)
            let minimum = min(columns ? 180 : 110, floor(span / CGFloat(count)))
            let offset = handles.count
            var points: [CGFloat] = [0]
            for i in 1..<count {
                let fraction = shares[offset+i-1] ?? CGFloat(i) / CGFloat(count)
                let high = span - minimum * CGFloat(count - i)
                points.append(min(high, max(points[i-1] + minimum, (span * fraction).rounded())))
            }
            points.append(span)
            func part(_ start: CGFloat, _ size: CGFloat) -> CGRect {
                if columns {
                    return CGRect(x: area.minX+start, y: area.minY, width: size, height: area.height)
                }
                return CGRect(x: area.minX, y: area.minY+start, width: area.width, height: size)
            }
            for i in 1..<count {
                let denominator = max(1, span)
                let low = (points[i-1] + minimum) / denominator
                let high = (points[i+1] - minimum) / denominator
                handles.append(Handle(frame: part(points[i]+CGFloat(i-1)*gap, gap), vertical: columns,
                                      value: points[i] / denominator, range: low...max(low, high), length: denominator))
            }
            return (0..<count).map { i in part(points[i]+CGFloat(i)*gap, points[i+1]-points[i]) }
        }

        let cells: [CGRect]
        switch pattern {
        case .grid:
            let rows = divide(bounds, columns: false, count: 2)
            cells = rows.flatMap { divide($0, columns: true, count: 2) }
        case .columns, .rows:
            cells = divide(bounds, columns: pattern == .columns, count: ids.count)
        case .left, .right, .top, .bottom:
            let side = pattern == .left || pattern == .right
            let main = pattern == .right || pattern == .bottom ? 1 : 0
            let halves = divide(bounds, columns: side, count: 2)
            cells = [halves[main]] + divide(halves[1-main], columns: !side, count: ids.count-1)
        }
        return Plan(frames: cells, handles: handles)
    }
}

// MARK: - kept across a relaunch

extension TabTiles {
    func saved(at written: [UUID: Int]) -> Session.Tiles? {
        let whole = Session.Tiles(tabs: Array(ids.indices), pattern: pattern.rawValue, shares: shares.mapValues(Double.init),
                                  links: Dictionary(uniqueKeysWithValues: links.compactMap { from, to in
                                      ids.firstIndex(of: from).flatMap { a in ids.firstIndex(of: to).map { (a, $0) } }
                                  }), together: scrollsTogether)
        return whole.moved { written[ids[$0]] }
    }

    init?(_ saved: Session.Tiles, made: [Int: UUID]) {
        let ids = saved.tabs.compactMap { made[$0] }
        guard (2...4).contains(ids.count), Set(ids).count == ids.count else { return nil }
        self.init(ids: ids)
        if let pattern = TilePattern(rawValue: saved.pattern), TilePattern.available(ids.count).contains(pattern) {
            self.pattern = pattern
            shares = saved.shares.mapValues { CGFloat($0) }
        }
        for (from, to) in saved.links {
            if let a = made[from], let b = made[to], a != b, ids.contains(a), ids.contains(b) { links[a] = b }
        }
        scrollsTogether = saved.together
    }
}
