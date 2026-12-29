import AppKit
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct TabTilesTests {
    @Test func framesContainEveryPaneAndDividerExactlyOnce() {
        for count in 2...4 {
            let ids = (0..<count).map { _ in UUID() }
            let layouts = TilePattern.available(count)
            #expect(layouts.count >= (count == 2 ? 2 : 4))
            #expect(layouts.contains(TabTiles(ids: ids).pattern))
            for pattern in layouts {
                for size in [CGSize.zero, CGSize(width: 15, height: 7), CGSize(width: 1267, height: 807)] {
                    let bounds = CGRect(origin: CGPoint(x: 15, y: 33), size: size)
                    var group = TabTiles(ids: ids)
                    group.pattern = pattern
                    for fraction: CGFloat in [0.5, 0.1, 0.9] {
                        let plan = group.plan(in: bounds)
                        #expect(plan.frames.count == count)
                        let parts = plan.frames + plan.handles.map(\.frame)
                        let area = parts.reduce(CGFloat.zero) { $0 + $1.width * $1.height }
                        #expect(abs(area - bounds.width * bounds.height) < 0.01)
                        for (i, rect) in parts.enumerated() {
                            #expect(rect.minX >= bounds.minX && rect.maxX <= bounds.maxX + 0.01)
                            #expect(rect.minY >= bounds.minY && rect.maxY <= bounds.maxY + 0.01)
                            #expect(!parts.prefix(i).contains { $0.intersects(rect) && !rect.intersection($0).isEmpty })
                            if size.width > 1000 { #expect(!rect.isEmpty) }
                        }
                        for (i, handle) in plan.handles.enumerated() {
                            group.shares[i] = handle.clamped(fraction)
                        }
                    }
                }
            }
        }
    }

    @Test func tileFocusSwitchingAndClosureKeepTabsAlive() throws {
        let window = UUID()
        let browser = Browser(windowID: window)
        let tabs = (0..<5).map { n -> Tab in
            let t = Tab()
            browser.prepare(t)
            t.restore(url: URL(string: "about:blank#\(n)")!, title: "Page \(n)")
            return t
        }
        defer {
            browser.endTiles()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            for tab in tabs { tab.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(window.uuidString).space")
        }
        browser.lay(tabs)
        browser.activeID = tabs[0].id
        browser.extend(to: tabs[3])
        #expect(!browser.canTileTabs(3))
        #expect(browser.canTileTabs(4))
        browser.tileTabs(4)
        #expect(!browser.several)
        let ids = Array(tabs.prefix(4).map(\.id))
        #expect(browser.tiles?.ids == ids)
        #expect(Set(browser.stages.compactMap { $0 }) == Set(ids))
        let stages = browser.stages
        let pages = tabs.prefix(4).map { ObjectIdentifier($0.page) }
        browser.focus(tabs[2])
        #expect(browser.activeID == ids[2])
        browser.arrangeTiles(.columns)
        #expect(browser.tiles?.pattern == .columns)
        #expect(browser.stages == stages)
        #expect(ids.allSatisfy { browser.onScreen($0) })
        browser.activeID = tabs[4].id
        #expect(!browser.showingTiles)
        #expect(browser.stages.compactMap { $0 } == [tabs[4].id])
        browser.activeID = ids[0]
        #expect(browser.showingTiles)
        #expect(tabs.prefix(4).map { ObjectIdentifier($0.page) } == pages)
        browser.lay(tabs.filter { $0 !== tabs[3] })
        #expect(browser.tiles?.ids == Array(ids.prefix(3)))
        #expect(browser.stages.compactMap { $0 }.count == 3)
        browser.lay(tabs.filter { $0 !== tabs[3] && $0 !== tabs[1] })
        #expect(browser.tiles == nil)
        #expect(browser.stages.compactMap { $0 } == [tabs[0].id])
        #expect(browser.tabs.count == 3)
    }

    /// Picked tabs go straight into the layout chosen in their menu, and into
    /// another one when they are picked again.
    @Test(arguments: 2...4) func pickedTabsTileInTheLayoutChosen(count: Int) {
        acrossSpaces { browser, _, _, tabs in
            for pattern in TilePattern.available(count) {
                browser.activeID = tabs[0].id
                browser.extend(to: tabs[count - 1])
                #expect(browser.canTileTabs(count))
                browser.tileTabs(count, as: pattern)
                #expect(!browser.several)
                #expect(browser.visibleTiles?.pattern == pattern)
                #expect(browser.tiles?.ids == tabs.prefix(count).map(\.id))
                #expect(browser.stages.compactMap { $0 }.count == count)
            }
        }
    }

    /// Three or four tiles in a space of their own, and a second space to go
    /// to and come back from.
    private func acrossSpaces(_ body: (Browser, UUID, UUID, [Tab]) throws -> Void) rethrows {
        let saved = Store.settings.object(forKey: "spaces")
        let window = UUID()
        let browser = Browser(windowID: window)
        browser.prefs.usesSpaces = true
        let previousFolders = Folders.shared.browser
        Folders.shared.browser = browser
        let home = browser.spaceID
        let away = Space(id: UUID(), name: "away", icon: "🎙️", ownSignIns: false)
        browser.spaces.append(away)
        Spaces.sharing.insert(away.id)
        func made(_ prefix: String, _ count: Int) -> [Tab] {
            (0..<count).map { n in
                let tab = Tab()
                browser.prepare(tab)
                tab.restore(url: URL(string: "about:blank#\(prefix)\(n)")!, title: "\(prefix) \(n)")
                return tab
            }
        }
        let tabs = made("home", 5), others = made("away", 1)
        defer {
            browser.endTiles()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            for tab in tabs + others { tab.close() }
            Folders.shared.browser = previousFolders
            Spaces.sharing.remove(away.id)
            Spaces.pageCounts[away.id] = nil
            Store.settings.set(saved, forKey: "spaces")
            for space in [home, away.id] {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString)-\(space.uuidString).json"))
            }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(window.uuidString).space")
        }
        browser.lay(tabs)
        browser.activeID = tabs[0].id
        browser.parked[away.id] = Parked(tabs: others, active: others[0].id)
        try body(browser, home, away.id, tabs)
    }

    @Test(arguments: [false, true])
    func puttingDownATileKeepsItsRowButLeavesTheGrid(pinned: Bool) {
        acrossSpaces { browser, _, _, tabs in
            let first = tabs[0]
            if pinned { first.pin = "K" } else { first.kept = true }
            browser.tileTabs(4)
            browser.focus(tabs[1])
            first.magnify(to: 1.5)
            #expect(browser.visibleTiles?.ids.count == 4)

            browser.close(first)

            let remaining = tabs[1...3].map(\.id)
            #expect(browser.tabs.contains { $0 === first })
            #expect(first.asleep)
            #expect(first.zoom == 1)
            #expect(browser.activeID == tabs[1].id)
            #expect(browser.visibleTiles?.ids == remaining)
            #expect(Set(browser.stages.compactMap { $0 }) == Set(remaining))
        }
    }

    @Test func puttingDownSeveralTilesClearsTheGroup() {
        acrossSpaces { browser, _, _, tabs in
            tabs[0].pin = "K"
            tabs[1].kept = true
            browser.tileTabs(4)
            browser.focus(tabs[2])
            #expect(browser.visibleTiles?.ids.count == 4)

            browser.close([tabs[0], tabs[1]])

            #expect(tabs[0].asleep && tabs[1].asleep)
            #expect(browser.tiles == nil)
            #expect(browser.stages.compactMap { $0 } == [tabs[2].id])
        }
    }

    @Test func optionClickingATileFromAPairSelectsItsGroup() {
        acrossSpaces { browser, _, _, tabs in
            browser.splitBook.place = CGRect(x: 0, y: 0, width: 1440, height: 900)
            browser.tileTabs(3)
            let pair = Pair(first: tabs[3].id, second: tabs[4].id)
            browser.pairs = [pair]
            browser.select(tabs[3])
            #expect(browser.stagePair == pair)

            browser.splitClick(tabs[1])

            #expect(browser.activeID == tabs[1].id)
            #expect(browser.visibleTiles?.ids == tabs.prefix(3).map(\.id))
            #expect(browser.pairs == [pair])
        }
    }

    @Test func multipleTileGroupsComeBackWithTheirSpace() {
        acrossSpaces { browser, home, away, tabs in
            browser.addSidebarTile(tabs[1], onto: tabs[0])
            browser.arrangeTiles(.rows)
            let first = browser.tiles
            browser.addSidebarTile(tabs[3], onto: tabs[2])
            let second = browser.tiles
            browser.switchSpace(to: away)
            #expect(browser.sidebarGroups.isEmpty)
            browser.switchSpace(to: home)
            #expect(browser.visibleTiles == second)
            #expect(browser.sidebarGroups.count == 2)
            browser.select(tabs[0])
            #expect(browser.visibleTiles == first)
            browser.close(tabs[3])
            #expect(browser.visibleTiles == first)
            #expect(browser.sidebarGroups.count == 1)
        }
    }

    @Test func transferAndUndoRestoreTheCorrectGroupsOnReload() throws {
        try acrossSpaces { browser, home, _, tabs in
            let source = TabTiles(ids: tabs.prefix(3).map(\.id))
            let target = TabTiles(ids: tabs.suffix(2).map(\.id))
            browser.setTiles(source, previous: tabs)
            browser.otherTileGroups = [target]
            for (i, tab) in tabs.enumerated() {
                tab.restore(url: URL(string: "https://example.invalid/\(i)")!, title: "Page \(i)")
            }
            @MainActor func readGroups() throws -> [[Int]] {
                let previous = browser.otherTileGroups
                let row = browser.loadRow(home)
                defer {
                    browser.otherTileGroups = previous
                    row.tabs.forEach { $0.close() }
                }
                try #require(row.tabs.count == 5)
                return browser.tileGroups(row.tiles, in: home).map { group in
                    group.ids.compactMap { id in
                        Int(row.tabs.first { $0.id == id }?.address?.lastPathComponent ?? "")
                    }
                }
            }
            browser.addSidebarTile(tabs[1], onto: tabs[4])
            Session.land { browser.writeSession(now: true) }
            let moved = try readGroups()
            #expect(moved == [[0, 2], [3, 4, 1]])
            #expect(browser.undoWindow())
            let restored = try readGroups()
            #expect(restored == [[0, 1, 2], [3, 4]])
        }
    }

    @Test func groupsSurviveSessionReloadWithFreshTabIDs() throws {
        try acrossSpaces { browser, home, _, tabs in
            browser.addSidebarTile(tabs[1], onto: tabs[0])
            browser.arrangeTiles(.rows)
            browser.tiles?.shares = [0: 0.41]
            browser.addSidebarTile(tabs[3], onto: tabs[2])
            for (i, tab) in tabs.enumerated() {
                tab.restore(url: URL(string: "https://example.invalid/\(i)")!, title: "Page \(i)")
            }
            Session.land { browser.writeSession(now: true) }
            let saved = Session.read(space: home, window: browser.windowID)
            #expect(saved.tabs.count == 5)
            let row = browser.loadRow(home)
            defer { row.tabs.forEach { $0.close() } }
            let groups = browser.tileGroups(row.tiles, in: home)
            try #require(groups.count == 2 && row.tabs.count == 5)
            #expect(groups[0].ids == [row.tabs[2].id, row.tabs[3].id])
            #expect(groups[1].ids == [row.tabs[0].id, row.tabs[1].id])
            #expect(groups[1].pattern == .rows)
            #expect(groups[1].shares == [0: 0.41])
            #expect(row.tabs[0].id != tabs[0].id)
        }
    }

    @Test func tilesComeBackWithTheirSpace() {
        for count in 3...4 {
            acrossSpaces { browser, home, away, tabs in
                browser.tileTabs(count)
                browser.arrangeTiles(.columns)
                browser.tiles?.shares[0] = 0.4
                let group = browser.tiles
                #expect(group?.ids.count == count)
                tabs[1].magnify(to: 1.5)

                browser.switchSpace(to: away)
                #expect(browser.spaceID == away)
                #expect(browser.tiles == nil)
                #expect(browser.stages.compactMap { $0 }.count == 1)

                browser.switchSpace(to: home)
                #expect(browser.tiles == group)
                #expect(browser.showingTiles)
                #expect(Set(browser.stages.compactMap { $0 }) == Set(group?.ids ?? []))
                #expect(abs(tabs[1].zoom - 1.5) < 0.004)
            }
        }
    }

    /// One closed while its space was away goes as it does on screen: four
    /// become three, three become ordinary tabs with their site's own zoom.
    @Test func tilesClosedWhileAwayDoNotLeaveEmptyStages() {
        acrossSpaces { browser, home, away, tabs in
            browser.tileTabs(4)
            browser.switchSpace(to: away)
            browser.closeParked(tabs[3], in: home)
            browser.switchSpace(to: home)
            #expect(browser.tiles?.ids == tabs.prefix(3).map(\.id))

            tabs[1].magnify(to: 1.5)
            browser.switchSpace(to: away)
            browser.closeParked(tabs[2], in: home)
            browser.switchSpace(to: home)
            #expect(browser.tiles == nil)
            #expect(browser.stages.compactMap { $0 } == [tabs[0].id])
            #expect(tabs[1].zoom == 1)
        }
    }
}
