import AppKit

extension Command {
    /// The command that tiles this many tabs.
    static func tile(_ count: Int) -> Command? {
        [2: .tileTwoTabs, 3: .tileThreeTabs, 4: .tileFourTabs][count]
    }
}

extension Browser {
    /// Only the current group supplies panes, zoom and link routing. A row
    /// in another group still belongs to that group for sidebar operations.
    func isTiled(_ id: Tab.ID) -> Bool { tiles?.ids.contains(id) == true }

    var otherTileGroups: [TabTiles] {
        get { splitBook.otherTiles[spaceID] ?? [] }
        set { splitBook.otherTiles[spaceID] = newValue.isEmpty ? nil : newValue }
    }

    func tileGroup(of id: Tab.ID) -> TabTiles? {
        isTiled(id) ? tiles : otherTileGroups.first { $0.ids.contains(id) }
    }

    func tileGroups(_ current: TabTiles?, in space: UUID) -> [TabTiles] {
        [current].compactMap { $0 } + (splitBook.otherTiles[space] ?? [])
    }

    func restoreGroups(_ saved: [TabTiles], in space: UUID, entries: [Session.Entry],
                       made: [Int: UUID], pairs: [Pair], primary: TabTiles?) -> TabTiles? {
        splitBook.otherTiles[space] = nil
        guard !saved.isEmpty else { return primary }
        var ids: [UUID: UUID] = [:]
        for (i, entry) in entries.enumerated() {
            if let id = entry.id.flatMap(UUID.init(uuidString:)) { ids[id] = made[i] }
        }
        var groups = [primary].compactMap { $0 }
        var taken = Set(pairs.flatMap { [$0.first, $0.second] } + (primary?.ids ?? []))
        for layout in saved {
            guard let group = layout.mapped({ ids[$0] }), taken.isDisjoint(with: group.ids) else { continue }
            groups.append(group)
            taken.formUnion(group.ids)
        }
        if groups.count > 1 { splitBook.otherTiles[space] = Array(groups.dropFirst()) }
        return groups.first
    }

    /// Switch before restaging, including keyboard and history selection.
    func showTileGroup(containing id: Tab.ID) {
        guard let current = tiles, !current.ids.contains(id),
              let next = otherTileGroups.firstIndex(where: { $0.ids.contains(id) }) else { return }
        let group = otherTileGroups.remove(at: next)
        otherTileGroups.append(current)
        setTiles(group, previous: tabs)
    }

    /// A change made in the sidebar can belong to a background group.
    /// Match by membership at the time of the edit, even for Undo after
    /// selecting a different group.
    func replaceTileGroup(_ old: TabTiles?, with group: TabTiles?) {
        if let old, tiles?.ids != old.ids {
            guard let index = otherTileGroups.firstIndex(where: { $0.ids == old.ids }) else { return }
            if let group { otherTileGroups[index] = group }
            else { otherTileGroups.remove(at: index) }
            rememberSession()
            return
        }
        if old == nil, let current = tiles { otherTileGroups.append(current) }
        setTiles(group, previous: tabs)
    }

    var showingTiles: Bool {
        guard let activeID, stagePair == nil else { return false }
        return isTiled(activeID)
    }

    var visibleTiles: TabTiles? { showingTiles ? tiles : nil }

    func canTile(_ tab: Tab, pairs: [Pair]) -> Bool {
        !tab.isBlank && !tab.gone && !tab.floating && !tab.bench
            && !pairs.contains { $0.contains(tab.id) } && !folderBook.theirs(tab)
            && !Agents.shared.sealed(tab) && !MailPage.isMail(tab.address)
    }

    /// An explicit selection is exact. Otherwise start from the current tab,
    /// take neighbors to the right, then fill from its left.
    private func tileCandidates(_ count: Int) -> [Tab] {
        guard (2...4).contains(count), tabs.count >= count,
              !inMail, !splitBook.frozen, !splitting, !splitHeld,
              let active, let start = tabs.firstIndex(where: { $0 === active }) else { return [] }
        func eligible(_ tab: Tab) -> Bool {
            tab.shy == active.shy && canTile(tab, pairs: pairs)
        }
        if several {
            let selection = chosen
            return selection.count == count && selection.allSatisfy(eligible) ? selection : []
        }
        guard eligible(active) else { return [] }
        var result = [active]
        for tab in tabs.dropFirst(start + 1) where eligible(tab) {
            result.append(tab)
            if result.count == count { return result }
        }
        for tab in tabs.prefix(start).reversed() where eligible(tab) {
            result.insert(tab, at: 0)
            if result.count == count { return result }
        }
        return []
    }

    func canTileTabs(_ count: Int) -> Bool {
        !tileCandidates(count).isEmpty
    }

    /// In `pattern`, or in the usual one for that many.
    func tileTabs(_ count: Int, as pattern: TilePattern? = nil) {
        let selected = tileCandidates(count)
        guard selected.count == count else { return }
        let ids = selected.map(\.id)
        cancelTabEdit()
        _ = unpick()
        if tiles?.ids != ids {
            setTiles(TabTiles(ids: ids), previous: tabs)
        }
        if let pattern { arrangeTiles(pattern) }
        for tab in selected {
            if !tab.wake(), tab.builtPage != nil { tab.revive() }
            tab.touch()
        }
    }

    func endTiles() {
        if tiles != nil { setTiles(nil, previous: tabs) }
    }

    /// A closed or moved tab never leaves an empty stage. Four can become
    /// three. Below three, show the remaining tabs normally without closing any.
    private func standing(_ group: TabTiles, excluding closed: Set<Tab.ID> = []) -> TabTiles? {
        let remaining = group.ids.filter { id in
            !closed.contains(id) && tabs.contains { $0.id == id && !$0.gone } && pair(of: id) == nil
        }
        guard remaining != group.ids else { return group }
        return remaining.count >= 3 ? TabTiles(ids: remaining) : nil
    }

    func reconcileTiles(previous: [Tab], closing: Set<Tab.ID> = []) {
        guard let tiles else { return }
        if !otherTileGroups.isEmpty {
            let rest = otherTileGroups.compactMap { standing($0, excluding: closing) }
            if rest != otherTileGroups { otherTileGroups = rest }
        }
        let kept = standing(tiles, excluding: closing)
        if kept != tiles { setTiles(kept, previous: previous) }
    }

    /// The tiles parked with a space (`Parked`), as it comes back. Its tabs
    /// kept their tiled zoom while away; one no longer in a tile lets it go.
    func bringBackTiles(_ parked: TabTiles?) {
        if !otherTileGroups.isEmpty {
            otherTileGroups = otherTileGroups.compactMap { standing($0) }
        }
        if let parked, let group = standing(parked) { setTiles(group, previous: tabs) }
        else if tiles == nil, !otherTileGroups.isEmpty { setTiles(nil, previous: tabs) }
        if let activeID { showTileGroup(containing: activeID) }
        for tab in tabs where !isTiled(tab.id) { tab.setTiledZoom(false) }
    }

    func setTiles(_ group: TabTiles?, previous: [Tab]) {
        var group = group
        if !otherTileGroups.isEmpty {
            if let group {
                otherTileGroups.removeAll { $0.ids.contains(where: group.ids.contains) }
            } else {
                group = otherTileGroups.removeFirst()
            }
        }
        let old = tiles?.ids ?? []
        let new = group?.ids ?? []
        for tab in previous where old.contains(tab.id) && !new.contains(tab.id) {
            tab.setTiledZoom(false)
        }
        for tab in tabs where new.contains(tab.id) && !old.contains(tab.id) {
            tab.setTiledZoom(true)
        }
        tiles = group
        restage()
        player.restage()
    }

    func arrangeTiles(_ pattern: TilePattern) {
        guard var group = visibleTiles, TilePattern.available(group.ids.count).contains(pattern) else { return }
        group.pattern = pattern
        group.shares.removeAll()
        tiles = group
    }

    func moveTileToFront(_ id: Tab.ID) {
        guard var group = visibleTiles, let index = group.ids.firstIndex(of: id), index > 0 else { return }
        group.ids.swapAt(0, index)
        tiles = group
    }
}
