import AppKit

extension Command {
    /// The command that tiles this many tabs.
    static func tile(_ count: Int) -> Command? {
        [2: .tileTwoTabs, 3: .tileThreeTabs, 4: .tileFourTabs][count]
    }
}

extension Browser {
    func isTiled(_ id: Tab.ID) -> Bool { tiles?.ids.contains(id) == true }

    var showingTiles: Bool {
        guard let activeID, stagePair == nil else { return false }
        return isTiled(activeID)
    }

    var visibleTiles: TabTiles? { showingTiles ? tiles : nil }

    /// An explicit selection is exact. Otherwise start from the current tab,
    /// take neighbors to the right, then fill from its left.
    private func tileCandidates(_ count: Int) -> [Tab] {
        guard (2...4).contains(count), tabs.count >= count,
              !inMail, !splitBook.frozen, !splitting, !splitHeld,
              let active, let start = tabs.firstIndex(where: { $0 === active }) else { return [] }
        func eligible(_ tab: Tab) -> Bool {
            !tab.isBlank && !tab.gone && !tab.floating && !tab.bench && tab.shy == active.shy
                && pair(of: tab.id) == nil && !folderBook.theirs(tab) && !Agents.shared.sealed(tab)
                && !MailPage.isMail(tab.address)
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
    private func standing(_ group: TabTiles) -> TabTiles? {
        let remaining = group.ids.filter { id in
            tabs.contains { $0.id == id && !$0.gone } && pair(of: id) == nil
        }
        return group.keeping(remaining)
    }

    func reconcileTiles(previous: [Tab]) {
        guard let tiles else { return }
        let kept = standing(tiles)
        if kept != tiles { setTiles(kept, previous: previous) }
        // A tab made again under the same id was told nothing yet.
        if let kept { for tab in tabs where kept.ids.contains(tab.id) { tab.tileRole = kept.role(of: tab.id) } }
    }

    /// The tiles parked with a space (`Parked`), as it comes back. Its tabs
    /// kept their tiled zoom while away; one no longer in a tile lets it go.
    func bringBackTiles(_ parked: TabTiles?) {
        if let group = parked.flatMap(standing) { setTiles(group, previous: tabs) }
        for tab in tabs where !isTiled(tab.id) { tab.setTiledZoom(false) }
    }

    func setTiles(_ group: TabTiles?, previous: [Tab]) {
        let old = tiles?.ids ?? []
        let new = group?.ids ?? []
        for tab in previous where old.contains(tab.id) && !new.contains(tab.id) {
            tab.setTiledZoom(false)
            tab.tileRole = []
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
