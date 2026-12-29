import AppKit
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct SidebarTilesTests {
    private func withTabs(blank: Int? = nil, _ body: (Browser, [Tab]) -> Void) {
        let id = UUID(), browser = Browser(windowID: id)
        browser.takeOwnFolders()
        browser.lookForMailSignInLink = {}
        let tabs = (0..<7).map { i in
            let tab = Tab()
            browser.prepare(tab)
            if i != blank { tab.restore(url: URL(string: "about:blank#\(i)")!, title: "Tab \(i)") }
            return tab
        }
        defer {
            browser.endTiles()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            tabs.forEach { $0.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }
        browser.lay(tabs)
        browser.activeID = tabs[1].id
        body(browser, tabs)
    }

    @Test(arguments: 2...4)
    func nonAdjacentTabsStayGroupedUntilSeparated(count: Int) {
        // Tiling skips the blank tab between the first two members.
        withTabs(blank: 2) { browser, tabs in
            let members = [1, 3, 4, 5].prefix(count).map { tabs[$0].id }
            let original = tabs.map(\.id)
            let expected = [original[0]] + members + original.dropFirst().filter { !members.contains($0) }
            browser.tileTabs(count)
            #expect(browser.tiles?.ids == members)
            for active in [tabs[1], tabs[3], tabs[6]] {
                browser.activeID = active.id
                let rows = ColumnLayout.live(browser).filter { $0.tab != nil }
                #expect(rows.compactMap { $0.tab?.id } == expected)
                #expect(rows.filter { $0.tile != nil }.compactMap { $0.tab?.id } == members)
                #expect(rows[1].tile?.first == true)
                #expect(rows[count].tile?.last == true)
                #expect(rows.filter { $0.tile?.first == true }.count == 1)
                #expect(rows.filter { $0.tile?.last == true }.count == 1)
                #expect(browser.tabs.map(\.id) == original)
            }
            let parked = Parked(tabs: tabs, active: browser.activeID, tiles: browser.tiles)
            browser.endTiles()
            let saved = ColumnLayout.parked(browser, row: parked, travelling: [], space: browser.space)
            #expect(saved.items.compactMap { $0.tab?.id } == expected)
            #expect(saved.items.filter { $0.tile != nil }.compactMap { $0.tab?.id } == members)
            let rows = ColumnLayout.live(browser)
            #expect(rows.compactMap { $0.tab?.id } == original)
            #expect(rows.allSatisfy { $0.tile == nil })
        }
    }

    @Test func alreadyAdjacentRowsRedrawOnTilingAndClosing() {
        withTabs { browser, tabs in
            let original = ColumnLayout.live(browser)
            browser.tileTabs(4)
            let grouped = ColumnLayout.live(browser)
            #expect(zip(original, grouped).filter { !$0.same($1) }.count == 4)
            browser.lay(tabs.filter { $0 !== tabs[2] })
            let remaining = ColumnLayout.live(browser).filter { $0.tile != nil }
            #expect(remaining.compactMap { $0.tab?.id } == [tabs[1].id, tabs[3].id, tabs[4].id])
            browser.lay(tabs.filter { $0 !== tabs[2] && $0 !== tabs[3] })
            #expect(ColumnLayout.live(browser).allSatisfy { $0.tile == nil })
        }
    }

    @Test(arguments: 2...4)
    func draggingAnyTiledRowCarriesItsBlock(count: Int) {
        withTabs { browser, tabs in
            let members = [1, 3, 4, 5].prefix(count).map { tabs[$0] }
            let ids = members.map(\.id)
            browser.tiles = TabTiles(ids: ids)
            browser.activeID = tabs[6].id
            for member in members {
                #expect(browser.sidebarDragGroup(for: member).map(\.id) == ids)
            }
            #expect(browser.sidebarDragGroup(for: tabs[2]).map(\.id) == [tabs[2].id])
            #expect(browser.gathered.isEmpty)
            browser.endTiles()
            #expect(browser.sidebarDragGroup(for: tabs[1]).map(\.id) == [tabs[1].id])
        }
    }

    @Test func onlyTheMiddleOfALooseRowCreatesTiles() {
        #expect(SidebarTile.center(x: 100, width: 200, dy: 0))
        for x in [CGFloat(20), 180] {
            #expect(!SidebarTile.center(x: x, width: 200, dy: 0))
        }
        for y in [-SideBar.row * 0.4, SideBar.row * 0.4] {
            #expect(!SidebarTile.center(x: 100, width: 200, dy: y))
        }
    }

    @Test func droppingTwoLooseTabsMakesTheTargetTheLeftPane() {
        withTabs { browser, tabs in
            let original = browser.activeID
            browser.addSidebarTile(tabs[0], onto: tabs[4])
            #expect(browser.visibleTiles?.ids == [tabs[4].id, tabs[0].id])
            #expect(browser.visibleTiles?.pattern == .columns)
            #expect(browser.sidebarTabs.map(\.id) == [1, 2, 3, 4, 0, 5, 6].map { tabs[$0].id })
            #expect(browser.activeID == tabs[4].id)
            #expect(browser.undoWindow())
            #expect(browser.tiles == nil)
            #expect(browser.activeID == original)
            #expect(browser.tabs.map(\.id) == tabs.map(\.id))
        }
    }

    @Test func twoNeighboringGroupsSwitchAndChangeIndependently() {
        withTabs { browser, tabs in
            browser.addSidebarTile(tabs[3], onto: tabs[1])
            browser.arrangeTiles(.rows)
            browser.tiles?.shares = [0: 0.36]
            let first = browser.tiles
            browser.addSidebarTile(tabs[4], onto: tabs[2])
            let second = browser.tiles
            #expect(second?.ids == [tabs[2].id, tabs[4].id])
            let tiled = ColumnLayout.live(browser).filter { $0.tile != nil }
            #expect(tiled.compactMap { $0.tab?.id } == [1, 3, 2, 4].map { tabs[$0].id })
            #expect(tiled.filter { $0.tile?.first == true }.count == 2)
            #expect(tiled.filter { $0.tile?.last == true }.count == 2)
            browser.select(tabs[3])
            #expect(browser.visibleTiles == first)
            #expect(Set(browser.stages.compactMap { $0 }) == Set([tabs[1].id, tabs[3].id]))
            browser.select(tabs[4])
            #expect(browser.visibleTiles == second)
            browser.addSidebarTile(tabs[6], onto: tabs[1])
            #expect(browser.visibleTiles == second)
            #expect(browser.sidebarDragGroup(for: tabs[1]).map(\.id) == [1, 3, 6].map { tabs[$0].id })
            browser.swapSidebarTiles(tabs[3], with: tabs[1].id)
            #expect(browser.visibleTiles == second)
            browser.select(tabs[6])
            #expect(browser.visibleTiles?.ids == [3, 1, 6].map { tabs[$0].id })
            browser.detachSidebarTile(tabs[6], to: 6)
            #expect(browser.visibleTiles?.ids == [tabs[3].id, tabs[1].id])
            browser.endTiles()
            browser.select(tabs[2])
            #expect(browser.visibleTiles == second)
        }
    }

    @Test(arguments: 2...4, 2...3)
    func movingOneTileReflowsBothGroupsInOneStep(sourceCount: Int, destinationCount: Int) {
        withTabs { browser, tabs in
            let sourceIDs = tabs.prefix(sourceCount).map(\.id)
            let targetIDs = tabs.suffix(destinationCount).map(\.id)
            var source = TabTiles(ids: sourceIDs)
            source.shares = [0: 0.36]
            var target = TabTiles(ids: targetIDs)
            target.shares = [0: 0.57]
            browser.setTiles(source, previous: tabs)
            browser.otherTileGroups = [target]
            let moving = tabs[1]
            let left = sourceIDs.filter { $0 != moving.id }
            let expanded = targetIDs + [moving.id]
            browser.holdArranging()
            browser.addSidebarTile(moving, onto: tabs.last!)
            browser.letGoArranging()
            #expect(browser.steps.count == 1)
            #expect(browser.activeID == moving.id)
            #expect(browser.visibleTiles == TabTiles(ids: expanded))
            #expect(Set(browser.stages.compactMap { $0 }) == Set(expanded))
            #expect(browser.tileGroup(of: left[0]) == (left.count > 1 ? TabTiles(ids: left) : nil))
            #expect(browser.sidebarTabs.map(\.id) == tabs.filter { $0 !== moving }.map(\.id) + [moving.id])
            #expect(browser.undoWindow())
            #expect(browser.steps.isEmpty)
            #expect(browser.visibleTiles == source)
            #expect(browser.tileGroup(of: targetIDs[0]) == target)
            #expect(browser.tabs.map(\.id) == tabs.map(\.id))
        }
    }

    @Test func movingFirstOfScatteredPairAnchorsSurvivorAndPreservesCustomLayout() {
        withTabs { browser, tabs in
            let source = TabTiles(ids: [tabs[1].id, tabs[4].id])
            var target = TabTiles(ids: [tabs[3].id, tabs[5].id])
            target.pattern = .rows
            browser.tiles = source
            browser.otherTileGroups = [target]
            browser.addSidebarTile(tabs[1], onto: tabs[3])
            #expect(browser.sidebarTabs.map(\.id) == [0, 4, 2, 3, 5, 1, 6].map { tabs[$0].id })
            #expect(browser.tileGroup(of: tabs[4].id) == nil)
            #expect(browser.visibleTiles?.pattern == .rows)
            browser.select(tabs[4])
            #expect(browser.visibleTiles == nil)
            #expect(browser.undoWindow())
            #expect(browser.activeID == tabs[4].id)
            #expect(browser.visibleTiles == source)
            #expect(browser.tileGroup(of: tabs[3].id) == target)
            #expect(browser.sidebarTabs.map(\.id) == [0, 1, 4, 2, 3, 5, 6].map { tabs[$0].id })
        }
    }

    @Test func transferInBackgroundPreservesThirdGroupAndUndoFollowsSelection() {
        withTabs { browser, tabs in
            let first = TabTiles(ids: tabs.prefix(2).map(\.id))
            let source = TabTiles(ids: tabs[2...4].map(\.id))
            let target = TabTiles(ids: tabs.suffix(2).map(\.id))
            browser.tiles = first
            browser.otherTileGroups = [source, target]
            browser.addSidebarTile(tabs[3], onto: tabs[5])
            #expect(browser.visibleTiles == first)
            #expect(browser.sidebarGroups.count == 3)
            browser.select(tabs[6])
            #expect(browser.visibleTiles?.ids == target.ids + [tabs[3].id])
            #expect(browser.undoWindow())
            #expect(browser.visibleTiles == target)
            #expect(browser.tileGroup(of: tabs[3].id) == source)
            #expect(browser.tileGroup(of: tabs[1].id) == first)
        }
    }

    @Test func fullTargetOrChangedSourceDoesNotDetachTheDraggedTab() {
        withTabs { browser, tabs in
            let source = TabTiles(ids: tabs.prefix(3).map(\.id))
            let full = TabTiles(ids: tabs.suffix(4).map(\.id))
            browser.tiles = source
            browser.otherTileGroups = [full]
            browser.addSidebarTile(tabs[1], onto: tabs[5])
            #expect(browser.sidebarGroups == [source, full])
            let drag = SidebarTileDrag(source.ids, held: tabs[1].id)
            let reduced = TabTiles(ids: tabs.prefix(2).map(\.id))
            let target = TabTiles(ids: tabs.suffix(2).map(\.id))
            browser.tiles = reduced
            browser.otherTileGroups = [target]
            browser.addSidebarTile(tabs[1], onto: tabs[5], drag: drag)
            #expect(browser.sidebarGroups == [reduced, target])
            #expect(browser.tabs.map(\.id) == tabs.map(\.id))
            #expect(browser.steps.isEmpty)
        }
    }

    @Test func transferIntoAFolderUndoesPlacementAndBothMemberships() {
        withTabs { browser, tabs in
            let folder = Nest(name: "Reading", open: true)
            for tab in tabs.prefix(2) { tab.kept = true; tab.nest = folder }
            browser.folderBook.refresh()
            let target = TabTiles(ids: tabs.prefix(2).map(\.id))
            let source = TabTiles(ids: tabs.suffix(3).map(\.id))
            browser.tiles = target
            browser.otherTileGroups = [source]
            browser.addSidebarTile(tabs[6], onto: tabs[0])
            #expect(tabs[6].nest === folder && tabs[6].kept)
            #expect(browser.visibleTiles?.ids == target.ids + [tabs[6].id])
            #expect(browser.tileGroup(of: tabs[4].id)?.ids == [tabs[4].id, tabs[5].id])
            #expect(browser.undoWindow())
            #expect(tabs[6].nest == nil && !tabs[6].kept)
            #expect(browser.visibleTiles == target)
            #expect(browser.tileGroup(of: tabs[6].id) == source)
        }
    }

    @Test func undoNewGroupRestoresThePreviousLayoutAndTab() {
        withTabs { browser, tabs in
            browser.addSidebarTile(tabs[5], onto: tabs[1])
            let first = browser.tiles
            let row = browser.tabs.map(\.id)
            browser.holdArranging()
            browser.addSidebarTile(tabs[2], onto: tabs[4])
            browser.letGoArranging()
            #expect(browser.undoWindow())
            #expect(browser.tabs.map(\.id) == row)
            #expect(browser.visibleTiles == first)
            #expect(browser.sidebarDragGroup(for: tabs[4]).count == 1)
            #expect(browser.activeID == tabs[1].id)
        }
    }

    @Test func creatingTilesRejectsBlankSelfAndPairedTabs() {
        withTabs(blank: 0) { browser, tabs in
            browser.pairs = [Pair(first: tabs[2].id, second: tabs[3].id)]
            for (from, to) in [(0, 1), (1, 0), (1, 1), (2, 1), (4, 3)] {
                browser.addSidebarTile(tabs[from], onto: tabs[to])
            }
            #expect(browser.tiles == nil)
            #expect(browser.steps.isEmpty)
        }
    }

    @Test(arguments: 2...3)
    func droppingAnEarlierTabAppendsOnePaneAndUndoesTogether(count: Int) {
        withTabs { browser, tabs in
            let ids = [1, 3, 5].prefix(count).map { tabs[$0].id }
            var group = TabTiles(ids: ids)
            group.shares = [0: 0.42]
            browser.tiles = group
            browser.activeID = tabs[0].id
            let original = browser.sidebarTabs.map(\.id)
            browser.addSidebarTile(tabs[0], onto: tabs[3])
            let expanded = ids + [tabs[0].id]
            #expect(browser.visibleTiles?.ids == expanded)
            #expect(browser.tiles?.pattern == (count == 2 ? TilePattern.left : .grid))
            #expect(browser.tiles?.shares.isEmpty == true)
            #expect(browser.sidebarTabs.prefix(count + 1).map(\.id) == expanded)
            #expect(browser.tabs.filter { $0 !== tabs[0] }.map(\.id) == tabs.dropFirst().map(\.id))
            #expect(browser.activeID == tabs[0].id)
            #expect(browser.undoWindow())
            #expect(browser.tiles == group)
            #expect(browser.sidebarTabs.map(\.id) == original)
            #expect(browser.tabs.map(\.id) == tabs.map(\.id))
        }
    }

    @Test func droppingIntoAFolderKeepsTheChosenLayoutAndCurrentPage() {
        withTabs { browser, tabs in
            let folder = Nest(name: "Research", open: true)
            for tab in tabs[0...1] { tab.kept = true; tab.nest = folder }
            browser.folderBook.refresh()
            browser.tiles = TabTiles(ids: [tabs[0].id, tabs[1].id])
            browser.tiles?.pattern = .rows
            browser.addSidebarTile(tabs[5], onto: tabs[0])
            #expect(browser.visibleTiles?.pattern == .rows)
            #expect(browser.activeID == tabs[1].id)
            #expect(browser.tiles?.ids == [0, 1, 5].map { tabs[$0].id })
            #expect(tabs[5].kept && tabs[5].nest === folder)
            #expect(browser.undoWindow())
            #expect(!tabs[5].kept && tabs[5].nest == nil)
        }
    }

    @Test func fullAndIneligibleDropsLeaveAllTabsAlone() {
        withTabs(blank: 2) { browser, tabs in
            let initial = TabTiles(ids: [tabs[1].id, tabs[3].id])
            browser.tiles = initial
            browser.addSidebarTile(tabs[2], onto: tabs[1])
            browser.addSidebarTile(tabs[1], onto: tabs[3])
            browser.addSidebarTile(tabs[1], onto: tabs[6])
            #expect(browser.tiles == initial)
            #expect(browser.sidebarGroups == [initial])
            let full = TabTiles(ids: [1, 3, 4, 5].map { tabs[$0].id })
            browser.tiles = full
            browser.addSidebarTile(tabs[0], onto: tabs[3])
            #expect(browser.tiles == full)
            #expect(browser.tabs.map(\.id) == tabs.map(\.id))
            #expect(browser.steps.isEmpty)
        }
    }

    @Test(arguments: 2...4)
    func pullingOutTheActiveTileReflowsAndUndoesInOneStep(count: Int) {
        withTabs { browser, tabs in
            let members = [1, 3, 4, 5].prefix(count).map { tabs[$0].id }
            var group = TabTiles(ids: members)
            group.shares = [0: 0.42]
            browser.setTiles(group, previous: tabs)
            let rows = browser.sidebarTabs.map(\.id)
            browser.holdArranging()
            browser.detachSidebarTile(tabs[1], to: 6)
            browser.letGoArranging()
            #expect(browser.sidebarTabs.map(\.id) == rows.filter { $0 != tabs[1].id } + [tabs[1].id])
            #expect(browser.activeID == tabs[3].id)
            if count == 2 {
                #expect(browser.tiles == nil)
            } else {
                #expect(browser.visibleTiles == TabTiles(ids: Array(members.dropFirst())))
            }
            #expect(browser.steps.count == 1)
            #expect(browser.undoWindow())
            #expect(browser.tiles == group)
            #expect(browser.tabs.map(\.id) == tabs.map(\.id))
            #expect(browser.activeID == tabs[1].id)
        }
    }

    @Test func pullingUpFromAParkedGroupKeepsLayoutAndFocus() {
        withTabs { browser, tabs in
            var group = TabTiles(ids: [1, 3, 5].map { tabs[$0].id })
            group.pattern = .rows
            browser.tiles = group
            browser.activeID = tabs[6].id
            browser.detachSidebarTile(tabs[3], to: 0)
            #expect(browser.tiles?.ids == [tabs[1].id, tabs[5].id])
            #expect(browser.tiles?.pattern == .rows)
            #expect(browser.sidebarTabs.map(\.id) == [3, 0, 1, 5, 2, 4, 6].map { tabs[$0].id })
            #expect(browser.activeID == tabs[6].id)
            #expect(browser.undoWindow())
            #expect(browser.activeID == tabs[6].id)
        }
    }

    @Test func detachingAtTheBottomEdgeKeepsTheLastRowAndDropsOnlyItsTile() {
        withTabs { browser, tabs in
            let group = TabTiles(ids: [4, 5, 6].map { tabs[$0].id })
            browser.tiles = group
            browser.activeID = tabs[6].id
            browser.detachSidebarTile(tabs[6], to: 6)
            #expect(browser.tabs.map(\.id) == tabs.map(\.id))
            #expect(browser.visibleTiles?.ids == [tabs[4].id, tabs[5].id])
            #expect(browser.activeID == tabs[5].id)
            #expect(browser.undoWindow())
            #expect(browser.visibleTiles == group)
            #expect(browser.activeID == tabs[6].id)
        }
    }

    @Test(arguments: 2...4)
    func swappingTilesExchangesOnlyTheTwoRowsAndPanes(count: Int) {
        withTabs { browser, tabs in
            let members = [1, 3, 4, 5].prefix(count).map { tabs[$0] }
            var group = TabTiles(ids: members.map(\.id))
            group.shares = [0: 0.38]
            browser.tiles = group
            browser.activeID = tabs[6].id
            let original = browser.sidebarTabs.map(\.id)
            var rows = original
            rows.swapAt(1, count)
            var expected = group
            expected.ids.swapAt(0, count - 1)
            browser.swapSidebarTiles(members[0], with: members[count - 1].id)
            #expect(browser.sidebarTabs.map(\.id) == rows)
            #expect(browser.tiles == expected)
            #expect(browser.activeID == tabs[6].id)
            #expect(browser.tabs[2] === tabs[2])
            #expect(browser.sidebarDragGroup(for: members[0]).map(\.id) == expected.ids)
            #expect(browser.undoWindow())
            #expect(browser.tiles == group)
            #expect(browser.sidebarTabs.map(\.id) == original)
            #expect(browser.tabs.map(\.id) == tabs.map(\.id))
        }
    }

    @Test func swappingInsideAFolderPreservesTheHeaderAndOtherSections() {
        withTabs { browser, tabs in
            let folder = Nest(name: "Research", open: true)
            for tab in tabs[0...2] { tab.kept = true; tab.nest = folder }
            browser.folderBook.refresh()
            browser.tiles = TabTiles(ids: [0, 2, 4, 6].map { tabs[$0].id })
            browser.swapSidebarTiles(tabs[0], with: tabs[4].id)
            browser.swapSidebarTiles(tabs[0], with: tabs[1].id)
            #expect(browser.tabs.map(\.id) == tabs.map(\.id))
            browser.swapSidebarTiles(tabs[0], with: tabs[2].id)
            #expect(browser.tiles?.ids == [2, 0, 4, 6].map { tabs[$0].id })
            #expect(browser.folderBook.place(of: tabs[2])?.head == true)
            #expect(tabs[0...2].allSatisfy { $0.nest === folder })
            #expect(ColumnLayout.live(browser).compactMap { $0.tab?.id } == [2, 0, 1, 3, 4, 6, 5].map { tabs[$0].id })
        }
    }

    @Test func explicitSelectionTakesPriorityOverTiling() {
        withTabs { browser, tabs in
            let sidebar = browser.prefs.sidebar
            defer { browser.prefs.sidebar = sidebar }
            browser.prefs.sidebar = true
            browser.tiles = TabTiles(ids: [1, 3, 5].map { tabs[$0].id })
            browser.extend(to: tabs[3])
            let picked = [tabs[1].id, tabs[3].id]
            #expect(browser.sidebarDragGroup(for: tabs[3]).map(\.id) == picked)
            #expect(browser.gathered == Set(picked))
        }
    }

    @Test func selectionAndDropUseTheDisplayedOrder() {
        withTabs { browser, tabs in
            let sidebar = browser.prefs.sidebar
            defer { browser.prefs.sidebar = sidebar }
            browser.prefs.sidebar = true
            let ids = [1, 3, 5].map { tabs[$0].id }
            browser.tiles = TabTiles(ids: ids)
            browser.extend(to: tabs[5])
            #expect(browser.gathered == Set(ids))
            _ = browser.unpick()
            browser.moveSidebarTab(tabs[3], to: 3)
            #expect(browser.sidebarTabs.map(\.id) == [0, 1, 5, 3, 2, 4, 6].map { tabs[$0].id })
            browser.moveSidebarTab(tabs[3], to: 2)
            browser.moveSidebarTab(tabs[6], to: 4)
            #expect(browser.sidebarTabs.map(\.id) == [0, 1, 3, 5, 6, 2, 4].map { tabs[$0].id })
            browser.prefs.sidebar = false
            browser.extend(to: tabs[5])
            #expect(browser.gathered == Set(browser.tabs.dropFirst().map(\.id)))
        }
    }

    @Test func groupingKeepsPinsAndFoldersIntact() {
        withTabs { browser, tabs in
            let folder = Nest(name: "Research", open: true)
            tabs[0].pin = "A"
            for tab in tabs[1...3] { tab.kept = true; tab.nest = folder }
            browser.folderBook.refresh()
            browser.tiles = TabTiles(ids: [0, 1, 3, 5].map { tabs[$0].id })
            let rows = ColumnLayout.live(browser)
            #expect(rows.compactMap { $0.tab?.id } == [1, 3, 2, 4, 5, 6].map { tabs[$0].id })
            #expect(rows.filter { $0.tile != nil }.compactMap { $0.tab?.id } == [1, 3, 5].map { tabs[$0].id })
            #expect(rows.first { $0.tab === tabs[5] }?.tile == SidebarTile(first: true, last: true))
            #expect(ColumnLayout.head(browser).first { $0.tab === tabs[0] }?.tile != nil)
            #expect(browser.sidebarDragGroup(for: tabs[3]).map(\.id) == [tabs[1].id, tabs[3].id])
            #expect(browser.sidebarDragGroup(for: tabs[5]).map(\.id) == [tabs[5].id])
            #expect(browser.sidebarDragGroup(for: tabs[0]).map(\.id) == [tabs[0].id])
            #expect(tabs[0].pin == "A")
            #expect(tabs[1...3].allSatisfy { $0.nest === folder })
        }
    }
}
