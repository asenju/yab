import AppKit
import Testing
import WebKit
@testable import Fast

@MainActor @Suite(.serialized)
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
        #expect(LiveClip.box([1, "no", 2, 30, 40, 800], across: 800) == nil)
        #expect(LiveClip.box([1, 2, 30, 40, 800], across: 0) == nil)
        #expect(LiveClip.box([1, 2, 30, 40, Double.leastNonzeroMagnitude], across: 800) == nil)
    }

    @Test func linksStayOnThePageOnlyForItsOwnAnchors() {
        let page = URL(string: "https://board.example/status#start")!
        #expect(LiveClip.destination("https://board.example/results", from: page) == URL(string: "https://board.example/results"))
        #expect(LiveClip.destination("https://board.example/status#end", from: page) == nil)
        #expect(LiveClip.destination("javascript:void(0)", from: page) == nil)
        #expect(LiveClip.destination("file:///tmp/data", from: page) == nil)
        #expect(LiveClip.destination("https:relative", from: page) == nil)
    }

    @Test func thePickerIsOfferedOnlyForAnOpenPageAndLeadsHistoryAndWebSuggestions() {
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
        let tab = Tab(later: .nonPersistent())
        browser.prepare(tab)
        let page = URL(string: "https://board.example/status")!
        tab.restore(url: page, title: "Board")
        defer {
            browser.dismiss()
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
        #expect(!Command.liveClip.available(in: browser))
        browser.lay([tab])
        browser.activeID = tab.id
        #expect(!Command.liveClip.available(in: browser))
        _ = tab.page
        #expect(Command.liveClip.available(in: browser))
        #expect(Command.liveClip.opens(in: browser))
        let history = URL(string: "https://history.example/clip")!
        browser.history = History([Visit(url: history.absoluteString, key: Address.pretty(history),
                                         title: "New Live Clip", count: 200, last: Date(), typed: 100)])
        browser.openFresh()
        for actions in [false, true] {
            browser.query.actionsPage = actions
            for words in ["New Live Clip", "live clip", "clip part of page", "float part of page", "pin part of page", "live capture"] {
                browser.replaceTyped(words)
                #expect(browser.offers.first?.kind == .command(.liveClip), "\(words)")
                let suggested = Suggestion(key: words + " browser", title: "", url: nil, kind: .suggested)
                let merged = SearchSuggestions.merge([suggested], into: browser.offers, lead: browser.query.lead)
                #expect(merged.list.first?.kind == .command(.liveClip), "\(words)")
            }
        }
        browser.query.actionsPage = false
        browser.history = History([])
        browser.replaceTyped("clip")
        if let lead = browser.query.lead, browser.offers.indices.contains(lead) {
            #expect(browser.offers[lead].kind != .command(.liveClip))
        }
        browser.dismiss()
        tab.agent = "clip-test"
        #expect(!Command.liveClip.available(in: browser))
        tab.agent = nil
        let privateTab = Tab(shy: true)
        privateTab.restore(url: page, title: "Private")
        _ = privateTab.page
        browser.lay([tab, privateTab])
        browser.activeID = privateTab.id
        #expect(!Command.liveClip.available(in: browser))
    }
}
