import AppKit
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct TileLinkTests {
    /// A window of `count` tabs, the first `tiled` of them tiled.
    private func window(_ count: Int, tiled: Int, _ body: (Browser, [Tab]) throws -> Void) rethrows {
        _ = NSApplication.shared
        let window = UUID()
        let browser = Browser(windowID: window)
        let tabs = (0..<count).map { n -> Tab in
            let tab = Tab(later: .nonPersistent())
            browser.prepare(tab)
            tab.restore(url: URL(string: "about:blank#\(n)")!, title: "Page \(n)")
            return tab
        }
        defer {
            browser.dismiss()
            browser.endTiles()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(window.uuidString).space")
        }
        browser.splitBook.place = CGRect(x: 0, y: 0, width: 1440, height: 900)
        browser.lay(tabs)
        browser.activeID = tabs[0].id
        browser.extend(to: tabs[tiled - 1])
        browser.tileTabs(tiled)
        #expect(browser.showingTiles)
        try body(browser, tabs)
    }

    @Test func linksChainAndFollowTheTilesThatStay() {
        window(5, tiled: 4) { browser, tabs in
            browser.linkTile(tabs[0], to: tabs[1])
            browser.linkTile(tabs[1], to: tabs[2])
            browser.linkTile(tabs[3], to: tabs[0])
            #expect(browser.tileLinkTarget(of: tabs[0]) === tabs[1])
            #expect(browser.tileLinkTarget(of: tabs[1]) === tabs[2])
            #expect(tabs[0].tileRole == .links && tabs[2].tileRole == [])
            // Not to itself, nor out of the tiles.
            browser.linkTile(tabs[2], to: tabs[2])
            browser.linkTile(tabs[2], to: tabs[4])
            #expect(browser.tileLinkTarget(of: tabs[2]) == nil)

            // One tile goes: the links between the others stay.
            browser.lay(tabs.filter { $0 !== tabs[3] })
            #expect(browser.tiles?.ids == tabs.prefix(3).map(\.id))
            #expect(browser.tiles?.links == [tabs[0].id: tabs[1].id, tabs[1].id: tabs[2].id])
            #expect(tabs[3].tileRole == [])

            browser.endTiles()
            #expect(tabs.allSatisfy { $0.tileRole == [] })
        }
    }

    @Test func nextTileGoesRoundAndSkipsAPin() {
        window(3, tiled: 3) { browser, tabs in
            #expect(browser.nextLinkTile(after: tabs[0]) === tabs[1])
            #expect(browser.nextLinkTile(after: tabs[2]) === tabs[0])
            tabs[1].pin = "P"
            #expect(browser.nextLinkTile(after: tabs[0]) === tabs[2])
            browser.linkTile(tabs[0], to: tabs[1])
            #expect(browser.tileLinkTarget(of: tabs[0]) == nil)
            tabs[1].pin = nil
        }
    }

    @Test func aClickTakenFromThePageIsNeverLost() {
        window(3, tiled: 3) { browser, tabs in
            let url = URL(string: "http://127.0.0.1:9/a")!
            browser.linkTile(tabs[0], to: tabs[1])
            browser.heardTile(tabs[0], .link(url))
            #expect(tabs[1].address == url)
            #expect(tabs[0].address != url)
            // The tile it was meant for no longer takes it.
            tabs[1].pin = "P"
            let other = URL(string: "http://127.0.0.1:9/b")!
            browser.heardTile(tabs[0], .link(other))
            #expect(tabs[0].address == other)
            #expect(tabs[1].address == url)
            // Free again, it takes them again.
            tabs[1].pin = nil
            browser.heardTile(tabs[0], .link(url))
            #expect(tabs[1].address == url && tabs[0].address == other)
        }
    }

    @Test func aTabMadeAgainUnderItsIdIsToldAgain() {
        window(3, tiled: 3) { browser, tabs in
            browser.linkTile(tabs[0], to: tabs[1])
            let again = Tab(id: tabs[0].id, later: .nonPersistent())
            browser.prepare(again)
            again.restore(url: URL(string: "about:blank#again")!, title: "Again")
            browser.lay([again, tabs[1], tabs[2]])
            #expect(again.tileRole == .links)
        }
    }

    @Test func scrollingTogetherIsAskedOfEveryTile() {
        window(4, tiled: 3) { browser, tabs in
            #expect(Command.scrollTilesTogether.available(in: browser))
            Command.scrollTilesTogether.run(in: browser)
            #expect(tabs.prefix(3).allSatisfy { $0.tileRole == .scroll })
            #expect(tabs[3].tileRole == [])
            #expect(!Command.scrollTilesTogether.available(in: browser))
            Command.scrollTilesApart.run(in: browser)
            #expect(tabs.allSatisfy { $0.tileRole == [] })
        }
    }

    @Test func onlyWebLinksAndPlacesAreRead() {
        #expect(TileRelay.read(["k": "link", "url": "javascript:alert(1)"]) == nil)
        #expect(TileRelay.read(["k": "link", "url": "file:///etc/hosts"]) == nil)
        #expect(TileRelay.read(["k": "scroll", "at": Double.nan]) == nil)
        guard case .scrolled(let far)? = TileRelay.read(["k": "scroll", "at": 3.0]) else { Issue.record("no place"); return }
        #expect(far == 1)
        guard case .link(let url)? = TileRelay.read(["k": "link", "url": "https://a.test/b"]) else { Issue.record("no link"); return }
        #expect(url.absoluteString == "https://a.test/b")
    }

    @Test func aLinkBecomesATileAndThenTakesTheNextOnesPlace() {
        window(3, tiled: 3) { browser, tabs in
            browser.arrangeTiles(.columns)
            browser.linkTile(tabs[0], to: tabs[1])
            browser.splitLink(URL(string: "about:blank#new")!, from: tabs[0])
            let four = browser.tiles?.ids ?? []
            #expect(four.count == 4 && Array(four.prefix(3)) == tabs.map(\.id))
            #expect(browser.tiles?.pattern == .columns)
            #expect(browser.activeID == tabs[0].id)

            browser.splitLink(URL(string: "about:blank#newer")!, from: tabs[0])
            let after = browser.tiles?.ids ?? []
            #expect(after.count == 4 && after[0] == four[0] && after[1] != four[1] && after[2...] == four[2...])
            // The tab it took the place of is still open, and the link into
            // that tile still goes there.
            #expect(browser.tabs.contains { $0 === tabs[1] })
            #expect(browser.tiles?.links == [tabs[0].id: after[1]])
        }
    }

    @Test func aTileOnScreenStaysAwake() {
        window(4, tiled: 3) { browser, tabs in
            #expect(browser.awake(because: tabs[2]) == "on screen, in a tile")
            #expect(browser.awake(because: tabs[3]) != "on screen, in a tile")
            browser.activeID = tabs[3].id
            #expect(browser.awake(because: tabs[2]) != "on screen, in a tile")
        }
    }

    // MARK: - one search in every tile

    @Test func eachTileSearchesItsOwnSite() {
        window(4, tiled: 4) { browser, tabs in
            let places = ["https://chatgpt.com/c/1", "https://www.youtube.com/watch?v=1", "https://example.com/", "https://maps.google.com/x"]
            for (tab, place) in zip(tabs, places) { tab.restore(url: URL(string: place)!, title: place) }
            let asked = browser.searchEngine.url(for: "red pandas & co")!
            #expect(browser.everyTile(asked).map { $0.1.absoluteString } == [
                "https://chatgpt.com/?q=red%20pandas%20%26%20co",
                "https://www.youtube.com/results?search_query=red%20pandas%20%26%20co",
                asked.absoluteString,
                "https://www.google.com/maps/search/red%20pandas%20%26%20co",
            ])

            // An address is the same for all, and a pin keeps to its site.
            tabs[2].pin = "P"
            let place = URL(string: "https://swift.org/")!
            #expect(browser.everyTile(place).map { $0.0 === tabs[2] } == [false, false, false])
            #expect(browser.everyTile(place).allSatisfy { $0.1 == place })
            tabs[2].pin = nil
        }
    }

    // MARK: - in the command field

    @Test func theCommandsAreFoundAboveHistory() {
        window(4, tiled: 3) { browser, _ in
            let prefs = browser.prefs
            let saved = (prefs.searchSuggest, prefs.fieldRequests, prefs.menuCommands, FieldUnder.shared.commands)
            let menuSetting = Store.settings.object(forKey: MenuCommands.key)
            prefs.searchSuggest = false
            prefs.fieldRequests = false
            prefs.menuCommands = false
            FieldUnder.shared.commands = true
            defer {
                prefs.searchSuggest = saved.0
                prefs.fieldRequests = saved.1
                prefs.menuCommands = saved.2
                Store.settings.set(menuSetting, forKey: MenuCommands.key)
                FieldUnder.shared.commands = saved.3
            }
            for (command, alias) in [(Command.linkNextTile, "link tiles"), (.unlinkTile, "unlink tile"),
                                     (.scrollTilesTogether, "sync scroll"), (.scrollTilesApart, "stop sync scroll"),
                                     (.searchEveryTile, "search all tiles")] {
                #expect(command.available(in: browser))
                let url = URL(string: "https://history.test/\(command.rawValue)")!
                browser.history = History([Visit(url: url.absoluteString, key: Address.pretty(url),
                    title: command.title, count: 200, last: Date(), typed: 100)])
                browser.openFresh()
                for words in [command.title, alias] {
                    browser.replaceTyped(words)
                    #expect(browser.offers.first?.kind == .command(command))
                    let merged = SearchSuggestions.merge([
                        Suggestion(key: words + " browser", title: "", url: nil, kind: .suggested)
                    ], into: browser.offers, lead: browser.query.lead)
                    #expect(merged.list.first?.kind == .command(command))
                }
                browser.dismiss()
                if command != .searchEveryTile { command.run(in: browser) }
            }
            // On, then off again: each offered only where it changes something.
            #expect(browser.tiles?.links == [:] && browser.tiles?.scrollsTogether == false)
            browser.endTiles()
            #expect(!Command.linkNextTile.available(in: browser) && !Command.searchEveryTile.available(in: browser))
        }
    }

    @Test func theFieldForEveryTileListsNoOpenTabs() {
        window(5, tiled: 3) { browser, tabs in
            browser.openFresh(.tiles)
            #expect(tabs.allSatisfy { !browser.fieldTakes($0) })
            #expect(browser.openWords(browser.asking) == "Open in Every Tile")
            browser.place(URL(string: "http://127.0.0.1:9/all")!, browser.asking, from: nil)
            #expect(tabs.prefix(3).allSatisfy { $0.address?.host() == "127.0.0.1" })
            #expect(tabs[3].address?.host() != "127.0.0.1")
        }
    }

    // MARK: - kept across a relaunch

    @Test func tilesComeBackFromTheFile() throws {
        let ids = (0..<4).map { _ in UUID() }
        var group = TabTiles(ids: ids)
        group.pattern = .left
        group.shares = [0: 0.6]
        group.links = [ids[0]: ids[1]]
        group.scrollsTogether = true
        // Written in a row whose order isn't the tiles'.
        let written = [ids[2]: 0, ids[0]: 3, ids[1]: 5, ids[3]: 6]
        let saved = try #require(group.saved(at: written))
        let shape = Session.Shape(tabs: [], front: nil, tiles: saved)
        let read = try JSONDecoder().decode(Session.Shape.self, from: JSONEncoder().encode(shape))
        let made = Dictionary(uniqueKeysWithValues: written.map { ($0.value, $0.key) })
        #expect(TabTiles(try #require(read.tiles), made: made) == group)

        // One whose tab wasn't written: three come back, in their own layout.
        let three = try #require(group.saved(at: written.filter { $0.key != ids[3] }))
        #expect(TabTiles(three, made: made)?.ids == Array(ids.prefix(3)))
        // Two are no group.
        #expect(group.saved(at: written.filter { $0.key == ids[0] || $0.key == ids[1] }) == nil)
        // A file from before says nothing of tiles.
        let old = try JSONDecoder().decode(Session.Shape.self, from: Data(#"{"tabs":[],"active":0}"#.utf8))
        #expect(old.tiles == nil)
    }

    @Test func aWindowWritesItsTilesAndReadsThemBack() throws {
        try window(4, tiled: 3) { browser, tabs in
            for (n, tab) in tabs.enumerated() { tab.restore(url: URL(string: "http://127.0.0.1:9/\(n)")!, title: "Page \(n)") }
            browser.arrangeTiles(.top)
            browser.linkTile(tabs[0], to: tabs[2])
            Session.land { browser.writeSession(now: true) }
            let shape = Session.read(space: browser.spaceID, window: browser.windowID)
            #expect(shape.tiles?.tabs == [0, 1, 2])
            let row = browser.loadRow(browser.spaceID)
            defer { row.tabs.forEach { $0.close() } }
            let back = try #require(row.tiles)
            #expect(back.ids == row.tabs.prefix(3).map(\.id))
            #expect(back.pattern == .top)
            #expect(back.links == [back.ids[0]: back.ids[2]])
        }
    }
}

@MainActor
struct LiveClipTests {
    @Test func theOpeningIsThePartsOwnSizeWithinThePage() {
        let page = CGSize(width: 1200, height: 800)
        #expect(LiveClip.size(of: CGSize(width: 320.2, height: 200), in: page) == CGSize(width: 321, height: 200))
        #expect(LiveClip.size(of: CGSize(width: 20, height: 10), in: page) == CGSize(width: 180, height: 60))
        #expect(LiveClip.size(of: CGSize(width: 3000, height: 9000), in: page) == page)
    }

    @Test func thePageLiesSoThePartIsAtTheCornerAndNothingIsBare() {
        let page = CGSize(width: 1200, height: 800), size = CGSize(width: 300, height: 200)
        #expect(LiveClip.origin(for: CGRect(x: 100, y: 50, width: 300, height: 200), showing: size, of: page) == CGPoint(x: -100, y: -50))
        #expect(LiveClip.origin(for: CGRect(x: 1100, y: 790, width: 100, height: 10), showing: size, of: page) == CGPoint(x: -900, y: -600))
        #expect(LiveClip.origin(for: CGRect(x: -5, y: -5, width: 300, height: 200), showing: size, of: page) == CGPoint(x: 0, y: 0))
    }

    @Test func aBoxIsFourNumbersWithASize() {
        #expect(LiveClip.box([1, 2.5, 30, 40, 800], across: 800) == CGRect(x: 1, y: 2.5, width: 30, height: 40))
        // Zoomed to twice the size: half as many of the page's pixels across.
        #expect(LiveClip.box([1, 2.5, 30, 40, 400], across: 800) == CGRect(x: 2, y: 5, width: 60, height: 80))
        #expect(LiveClip.box([1, 2, 0, 40, 800], across: 800) == nil)
        #expect(LiveClip.box([1, 2, 30, 40], across: 800) == nil)
        #expect(LiveClip.box(nil, across: 800) == nil)
    }
}
