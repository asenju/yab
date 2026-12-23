import AppKit
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct TileCommandTests {
    @Test(arguments: [3, 4])
    func tileSelectionAndSeparateInTheCommandField(count: Int) {
        _ = NSApplication.shared
        let window = UUID()
        let browser = Browser(windowID: window)
        let prefs = browser.prefs
        let saved = (prefs.searchSuggest, prefs.fieldRequests, prefs.menuCommands, FieldUnder.shared.commands)
        let menuSetting = Store.settings.object(forKey: MenuCommands.key)
        prefs.searchSuggest = false
        prefs.fieldRequests = false
        prefs.menuCommands = false
        FieldUnder.shared.commands = true
        let tabs = (0..<4).map { index in
            let tab = Tab(later: .nonPersistent())
            tab.restore(url: URL(string: "about:blank#tile-\(index)")!, title: "Page \(index)")
            browser.prepare(tab)
            return tab
        }
        defer {
            browser.dismiss()
            if browser.showingTiles { browser.endTiles() }
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            prefs.searchSuggest = saved.0
            prefs.fieldRequests = saved.1
            prefs.menuCommands = saved.2
            Store.settings.set(menuSetting, forKey: MenuCommands.key)
            FieldUnder.shared.commands = saved.3
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(window.uuidString).space")
        }
        browser.splitBook.place = CGRect(x: 0, y: 0, width: 1440, height: 900)
        browser.lay(tabs)
        browser.activeID = tabs[0].id
        let tile: Command = count == 3 ? .tileThreeTabs : .tileFourTabs
        let other: Command = count == 3 ? .tileFourTabs : .tileThreeTabs
        #expect(!Command.separateTiledTabs.available(in: browser))
        browser.extend(to: tabs[count - 1])
        #expect(tile.available(in: browser))
        #expect(!other.available(in: browser))

        for command in [tile, Command.separateTiledTabs] {
            let url = URL(string: "https://history.test/\(command.rawValue)")!
            browser.history = History([Visit(url: url.absoluteString, key: Address.pretty(url),
                title: command.title, count: 200, last: Date(), typed: 100)])
            browser.openFresh()
            for words in [command.title, command == tile ? "tile \(count) tabs" : "untile tabs"] {
                browser.replaceTyped(words)
                #expect(browser.offers.first?.kind == .command(command))
                let merged = SearchSuggestions.merge([
                    Suggestion(key: words + " browser", title: "", url: nil, kind: .suggested)
                ], into: browser.offers, lead: browser.query.lead)
                #expect(merged.list.first?.kind == .command(command))
            }
            browser.dismiss()
            command.run(in: browser)
            #expect(browser.showingTiles == (command == tile))
            #expect(Command.splitView.available(in: browser) == (command == .separateTiledTabs))
        }
        #expect(browser.tabs.map(\.id) == tabs.map(\.id))
    }
}
