import SwiftUI

extension Browser {
    /// Gather the rows only in the sidebar. The tab strip, session and
    /// folders keep their order, including while a different tab is in front.
    var sidebarTabs: [Tab] {
        sidebarGroups.reduce(tabs) { $1.sidebarOrder($0) }
    }

    var sidebarGroups: [TabTiles] { tileGroups(tiles, in: spaceID) }

    /// Drag the rows joined by the blue line without changing the selection.
    /// Explicitly picking several rows still lets the user choose the stack.
    func sidebarDragGroup(for tab: Tab) -> [Tab] {
        if isPicked(tab) { return sidebarTabs.filter { $0.pin == nil && isPicked($0) } }
        guard tab.pin == nil, let group = tileGroup(of: tab.id) else { return [tab] }
        return tabs.filter { group.ids.contains($0.id) && tab.sharesSidebarSection(with: $0) }
    }

    /// A full block still owns the drop, so lingering over it cannot turn
    /// a pair of rows into a folder or replace an existing pane.
    func sidebarTileTarget(for tab: Tab, over row: Tab?) -> Tab? {
        guard let row, row.id != tab.id, row.pin == nil,
              tab.pin == nil, tab.shy == row.shy, !isPicked(tab),
              !inMail, !splitBook.frozen, !splitting, !splitHeld,
              (!row.kept && row.nest == nil) || tab.keepable,
              canTile(tab, pairs: pairs), canTile(row, pairs: pairs) else { return nil }
        if let source = tileGroup(of: tab.id) {
            guard !source.ids.contains(row.id), tileGroup(of: row.id) != nil else { return nil }
        }
        return row
    }

    func addSidebarTile(_ tab: Tab, onto member: Tab, drag: SidebarTileDrag? = nil) {
        let source = tileGroup(of: tab.id)
        let group = tileGroup(of: member.id)
        let ids = group?.ids ?? [member.id]
        guard ids.count < 4,
              sidebarTileTarget(for: tab, over: member) != nil,
              self.tab(id: member.id) === member, self.tab(id: tab.id) === tab else { return }
        if let drag {
            guard source != nil, group != nil, sidebarDragGroup(for: tab).map(\.id) == drag.ids else { return }
        }
        // Keep the source anchored at its first visible row, even when
        // unrelated tabs sit between its members in the saved session.
        var row = source?.sidebarOrder(tabs) ?? tabs
        row.removeAll { $0 === tab }
        guard let last = row.lastIndex(where: { ids.contains($0.id) && member.sharesSidebarSection(with: $0) })
        else { return }
        // Append in this section even when the source was above the group.
        let before = RowShape(self)
        let previousActive = activeID
        row.insert(tab, at: last + 1)
        tab.kept = member.kept
        tab.nest = member.nest
        folderBook.moving.insert(tab.id)
        lay(row)
        folderBook.refresh()
        let expanded = group?.adding(tab.id) ?? TabTiles(ids: [member.id, tab.id])
        if let source, let group {
            let left = source.ids.filter { $0 != tab.id }
            let reduced = left.count >= 2 ? source.resized(to: left) : nil
            let affected = Set(source.ids + group.ids)
            setTransferredGroups(reduced, expanded, replacing: affected)
            did { [weak self] in
                guard let self else { return }
                if self.spaceID != before.space {
                    guard self.spaces.contains(where: { $0.id == before.space }) else { return }
                    self.switchSpace(to: before.space)
                }
                guard self.tileGroup(of: tab.id)?.ids == expanded.ids,
                      left.allSatisfy({ self.tileGroup(of: $0)?.ids == reduced?.ids }),
                      affected.allSatisfy({ self.tab(id: $0) != nil && self.pair(of: $0) == nil }) else { return }
                // put writes the session, so restore both layouts first.
                self.setTransferredGroups(source, group, replacing: affected)
                self.put(before)
            }
            return
        }
        replaceTileGroup(group, with: expanded)
        if activeID == tab.id { showTileGroup(containing: tab.id) }
        let bringForward = group == nil && activeID != tab.id && activeID != member.id
        if bringForward { select(member) }
        if visibleTiles?.ids == expanded.ids, let active {
            wakePartner(of: active)
        }
        rememberSession()
        did { [weak self] in
            guard let self else { return }
            self.put(before)
            self.replaceTileGroup(expanded, with: group)
            if bringForward, self.activeID == member.id, let previousActive,
               let previous = self.tab(id: previousActive) { self.select(previous) }
        }
    }

    /// Update both memberships before restaging. Installing the larger
    /// layout first would evict the group that still owns the moved tab.
    private func setTransferredGroups(_ source: TabTiles?, _ destination: TabTiles, replacing ids: Set<Tab.ID>) {
        var groups = sidebarGroups.filter { ids.isDisjoint(with: $0.ids) }
        if let source { groups.append(source) }
        groups.append(destination)
        let front = activeID.flatMap { id in groups.firstIndex { $0.ids.contains(id) } } ?? 0
        let current = groups.remove(at: front)
        otherTileGroups = groups
        setTiles(current, previous: tabs)
        if let active, ids.contains(active.id), showingTiles { wakePartner(of: active) }
        rememberSession()
    }

    /// Leave the other panes on screen even if the row in the hand was
    /// active. Removing one of two tiles leaves two independent tabs.
    func detachSidebarTile(_ tab: Tab, to index: Int) {
        guard let group = tileGroup(of: tab.id), let pane = group.ids.firstIndex(of: tab.id),
              tab.pin == nil, !isPicked(tab), tabs.indices.contains(index),
              !splitBook.frozen, !splitting, !splitHeld else { return }
        let block = sidebarDragGroup(for: tab)
        guard block.count > 1, block.contains(where: { $0 === tab }),
              let start = tabs.firstIndex(where: { $0 === block.first }),
              index <= start || index >= start + block.count - 1,
              tab.sharesSidebarSection(with: sidebarTabs[index]) else { return }

        let before = RowShape(self)
        let left = group.ids.filter { $0 != tab.id }
        let reduced = left.count >= 2 ? group.resized(to: left) : nil
        let next = activeID == tab.id ? left[min(pane, left.count - 1)] : nil
        if let next, let survivor = self.tab(id: next) { focus(survivor) }

        // Materialize only this block, which can span unrelated session
        // entries. Its first row can leave without shifting the others.
        let ids = Set(block.map(\.id))
        var row = tabs.filter { !ids.contains($0.id) }
        row.insert(contentsOf: block.filter { $0 !== tab }, at: start)
        row.insert(tab, at: index)
        lay(row)
        folderBook.refresh()
        replaceTileGroup(group, with: reduced)
        rememberSession()
        did { [weak self] in
            guard let self else { return }
            self.put(before)
            guard self.tileGroup(of: left[0])?.ids == reduced?.ids, self.tileGroup(of: tab.id) == nil,
                  group.ids.allSatisfy({ self.tab(id: $0) != nil && self.pair(of: $0) == nil }) else { return }
            self.replaceTileGroup(reduced, with: group)
            if let active = self.activeID { self.showTileGroup(containing: active) }
            if let next, self.activeID == next { self.focus(tab) }
        }
    }

    /// The session can have unrelated tabs between these rows, and the
    /// main pane can already have changed. Exchange the same two IDs in both.
    func swapSidebarTiles(_ tab: Tab, with other: Tab.ID) {
        guard tab.id != other, tab.pin == nil, var group = tileGroup(of: tab.id),
              let first = group.ids.firstIndex(of: tab.id), let second = group.ids.firstIndex(of: other),
              let a = tabs.firstIndex(where: { $0 === tab }), let b = tabs.firstIndex(where: { $0.id == other }),
              tab.sharesSidebarSection(with: tabs[b]) else { return }
        let before = RowShape(self)
        let previous = group
        group.ids.swapAt(first, second)
        var row = tabs
        row.swapAt(a, b)
        lay(row)
        replaceTileGroup(previous, with: group)
        folderBook.refresh()
        rememberSession()
        let swapped = group
        did { [weak self] in
            guard let self else { return }
            self.put(before)
            guard var current = self.tileGroup(of: tab.id), current.ids == swapped.ids else { return }
            current.ids = previous.ids
            self.replaceTileGroup(swapped, with: current)
        }
    }

    /// A drop points at a visible row. Translate that position back to the
    /// session's order without moving the rest of the group.
    func moveSidebarTab(_ tab: Tab, to index: Int) {
        guard tiles != nil else { return move(tab, to: index) }
        let rows = sidebarTabs
        guard rows.indices.contains(index), let from = rows.firstIndex(where: { $0 === tab }),
              from != index, let here = tabs.firstIndex(where: { $0 === tab }) else { return }
        // Within the group the members keep their relative session order.
        // Its next untiled row, though, might precede the last member.
        if tileGroup(of: tab.id)?.ids.contains(rows[index].id) == true, let target = tabs.firstIndex(where: { $0 === rows[index] }) {
            return move(tab, to: target)
        }
        let next = index + (from < index ? 1 : 0)
        guard rows.indices.contains(next), let insertion = tabs.firstIndex(where: { $0 === rows[next] }) else {
            return move(tab, to: tabs.count - 1)
        }
        move(tab, to: insertion - (here < insertion ? 1 : 0))
    }
}

/// The blue line carries the block. A row swaps places inside it and
/// leaves the group past either end, even at the very end of the list.
struct SidebarTileDrag {
    let ids: [Tab.ID]
    private let origin: Int
    private(set) var detaching = false

    /// Allow a few points of slack around the three-point line.
    static func onLine(_ x: CGFloat) -> Bool { (-4...14).contains(x) }

    init?(_ ids: [Tab.ID], held: Tab.ID) {
        guard ids.count > 1, let origin = ids.firstIndex(of: held) else { return nil }
        self.ids = ids
        self.origin = origin
    }

    @MainActor mutating func landing(at distance: CGFloat, step: CGFloat, from: Int, in browser: Browser) -> Int {
        let offset = Int((distance / step).rounded())
        detaching = !ids.indices.contains(origin + offset)
        if !detaching { return from + offset }

        // Leave room immediately beside the block before passing the
        // next row. Keep a split pair together and stay in this section.
        let rows = browser.sidebarTabs.dropFirst(browser.pinnedCount)
        let start = rows.startIndex + from
        guard rows.indices.contains(start), rows[start].id == ids[origin] else { return from }
        let direction = offset < 0 ? -1 : 1
        var index = start
        for _ in 0..<Int(abs(distance) / step) {
            let next = index + direction
            guard rows.indices.contains(next), rows[start].sharesSidebarSection(with: rows[next]) else { break }
            index = next
            if let mate = browser.partner(of: rows[index]), rows.indices.contains(index + direction),
               rows[index + direction] === mate { index += direction }
        }
        return index - rows.startIndex
    }

    func destination(_ offset: Int) -> Tab.ID? {
        guard offset != 0, ids.indices.contains(origin + offset) else { return nil }
        return ids[origin + offset]
    }

    @MainActor func drop(_ tab: Tab, from: Int, to target: Int, in browser: Browser) {
        guard browser.sidebarDragGroup(for: tab).map(\.id) == ids else { return }
        if detaching {
            browser.detachSidebarTile(tab, to: target + browser.pinnedCount)
        } else if let other = destination(target - from) {
            browser.swapSidebarTiles(tab, with: other)
        }
    }
}

private extension Tab {
    func sharesSidebarSection(with other: Tab) -> Bool {
        (pin != nil) == (other.pin != nil) && kept == other.kept && nest === other.nest
    }
}

extension TabTiles {
    /// Pull each section's members up to its first one. Keep their relative
    /// order so a folder's header stays with the tab that owns it.
    @MainActor func sidebarOrder(_ tabs: [Tab]) -> [Tab] {
        var remaining = tabs.filter { ids.contains($0.id) }
        guard remaining.count > 1 else { return tabs }
        var result: [Tab] = []
        result.reserveCapacity(tabs.count)
        for tab in tabs {
            guard ids.contains(tab.id) else { result.append(tab); continue }
            guard remaining.contains(where: { $0 === tab }) else { continue }
            let section = remaining.filter { tab.sharesSidebarSection(with: $0) }
            result.append(contentsOf: section)
            remaining.removeAll { member in section.contains { $0 === member } }
        }
        return result
    }
}

/// Only neighboring rows share a line. A folder header, a pin or the
/// divider between kept and ordinary tabs breaks it.
struct SidebarTile: Equatable {
    let first: Bool
    let last: Bool

    static let single = SidebarTile(first: true, last: true)

    /// Leave the top and bottom for rearranging and either end for the
    /// existing New Folder and Split View choices.
    @MainActor static func center(x: CGFloat, width: CGFloat, dy: CGFloat) -> Bool {
        x > width * 0.22 && x < width * 0.78 && abs(dy) < SideBar.row * 0.3
    }

    @MainActor static func bands(_ rows: [Tab?], groups: [TabTiles]) -> [Tab.ID: SidebarTile] {
        guard !groups.isEmpty else { return [:] }
        var membership: [Tab.ID: Int] = [:]
        for (index, group) in groups.enumerated() {
            for id in group.ids { membership[id] = index }
        }
        var result: [Tab.ID: SidebarTile] = [:]
        for (i, row) in rows.enumerated() {
            guard let tab = row, let group = membership[tab.id] else { continue }
            func joins(_ index: Int) -> Bool {
                guard rows.indices.contains(index), let other = rows[index] else { return false }
                return membership[other.id] == group && tab.sharesSidebarSection(with: other)
            }
            result[tab.id] = tab.pin != nil ? .single : SidebarTile(first: !joins(i - 1), last: !joins(i + 1))
        }
        return result
    }

    @MainActor static func mark(_ items: inout [ColumnItem], groups: [TabTiles]) {
        guard !groups.isEmpty else { return }
        let bands = bands(items.map { $0.height > 0 ? $0.tab : nil }, groups: groups)
        for i in items.indices {
            if let tab = items[i].tab { items[i].tile = bands[tab.id] }
        }
    }
}

struct SidebarTileBand: ViewModifier {
    let tile: SidebarTile?
    var pin = false

    @ViewBuilder func body(content: Content) -> some View {
        if let tile {
            let top = tile.first ? SideBar.radius : 0
            let bottom = tile.last ? SideBar.radius : 0
            content
                .padding(.leading, pin ? 0 : 8)
                .background(alignment: .leading) {
                    UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                           bottomTrailingRadius: bottom, topTrailingRadius: top)
                        .fill(Color.blue.opacity(0.07))
                        .overlay(alignment: .leading) {
                            UnevenRoundedRectangle(topLeadingRadius: tile.first ? 2 : 0,
                                                   bottomLeadingRadius: tile.last ? 2 : 0,
                                                   bottomTrailingRadius: tile.last ? 2 : 0,
                                                   topTrailingRadius: tile.first ? 2 : 0)
                                .fill(Color.blue)
                                .frame(width: 3)
                                .padding(.leading, 4)
                                .padding(.top, tile.first ? 6 : 0)
                                .padding(.bottom, tile.last ? 6 : 0)
                        }
                        .padding(.bottom, tile.last ? 0 : -SideBar.gap)
                        .allowsHitTesting(false)
                }
                .accessibilityValue("Tiled")
        } else {
            content
        }
    }
}
