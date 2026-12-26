import AppKit
import Foundation
import Testing
import WebKit
import YabCoreClient
@testable import Fast

@MainActor @Suite(.serialized)
struct PageHighlightsTests {
    private func highlight(_ text: String, at address: String = "https://a.test/x", title: String = "A page",
                           note: String = "", made: Double = 0) throws -> PageHighlight {
        let url = try #require(URL(string: address))
        return PageHighlight(url: url, place: try #require(PageHighlights.place(url)), title: title, text: text,
                             exact: text.lowercased(), before: "", after: "", note: note, made: Date(timeIntervalSince1970: made))
    }

    @Test func aPageIsTheSameWhateverItsFragment() {
        let place = PageHighlights.place(URL(string: "https://www.a.test/read?id=2&utm_source=mail#part/3"))
        #expect(place != nil)
        #expect(place == PageHighlights.place(URL(string: "https://a.test/read/?id=2")))
        #expect(place != PageHighlights.place(URL(string: "https://a.test/read?id=3")))
        #expect(PageHighlights.place(URL(string: "about:blank")) == nil)
        #expect(PageHighlights.place(nil) == nil)
    }

    @Test func listedByPageTheNewestFirstAndSearched() throws {
        let all = [try highlight("One", made: 1), try highlight("Two", at: "https://b.test/", title: "Other", made: 2),
                   try highlight("Three", at: "https://a.test/x#end", note: "About the café", made: 3)]
        let pages = PageHighlights.pages(all)
        #expect(pages.map { $0.items.map(\.text) } == [["Three", "One"], ["Two"]])
        #expect(PageHighlights.pages(all, matching: "CAFE three").flatMap(\.items).map(\.text) == ["Three"])
        #expect(PageHighlights.pages(all, matching: "b.test").flatMap(\.items).map(\.text) == ["Two"])
        #expect(PageHighlights.pages(all, matching: "nowhere").isEmpty)
    }

    @Test func aPagesHighlightsCopyAsMarkdown() throws {
        let items = [try highlight("Second", note: "Why?", made: 2), try highlight("First\nand more", made: 1)]
        #expect(PageHighlights.markdown(items) == """
        [A page](https://a.test/x)

        > First
        > and more

        > Second

        Why?

        """)
    }

    @Test func aDamagedFileIsSetAsideNotWrittenOver() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("highlights-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("highlights.json"), damaged = Data("[{\"text\": \"kept".utf8)
        try damaged.write(to: file)
        let store = PageHighlights(file: file)
        #expect(store.all.isEmpty)
        store.add(try highlight("New"))
        PageHighlights.writes.sync {}
        let all = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(all.count == 2)
        #expect(try all.contains { try Data(contentsOf: $0) == damaged })
    }

    @Test func keptInItsFileWithItsNote() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("highlights-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = PageHighlights(file: file)
        let one = try highlight("One"), two = try highlight("Two")
        store.add(one)
        store.add(two)
        store.note("A note", on: two.id)
        #expect(store.remove(one.id) == one)
        #expect(store.remove(one.id) == nil)
        PageHighlights.writes.sync {}
        let again = PageHighlights(file: file).all
        #expect(again.map(\.text) == ["Two"] && again.first?.note == "A note")
    }

    @Test func thePagesMenuOffersItOnlyWhereItCanBeKept() throws {
        func ids(_ fields: [String: JSONValue], website: Bool = true, askable: Bool = true) throws -> [String?] {
            let context = try #require(ChromiumMenuContext(["request": .string("r"), "selection": .string("some words")].merging(fields) { $1 }))
            return ChromiumMenuRow.rows(for: context, searchName: "Kagi", canGoBack: false, canGoForward: false,
                                        askable: askable, website: website).map { $0?.id }
        }
        #expect(try ids([:]).contains(PageHighlights.menuID))
        #expect(try !ids([:], askable: false).contains(PageHighlights.menuID))
        #expect(try !ids(["editable": .bool(true)]).contains(PageHighlights.menuID))
        #expect(try !ids(["selection": .string("")]).contains(PageHighlights.menuID))
    }

    @Test func theListIsFoundAboveHistory() {
        _ = NSApplication.shared
        let window = UUID()
        let browser = Browser(windowID: window)
        let tab = Tab(later: .nonPersistent())
        browser.prepare(tab)
        tab.restore(url: URL(string: "about:blank#1")!, title: "Page")
        browser.lay([tab])
        browser.activeID = tab.id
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
            browser.dismiss()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(window.uuidString).space")
        }
        // Nothing to highlight on a blank page; the list is always there.
        #expect(!Command.highlightSelection.available(in: browser) && Command.highlights.available(in: browser))
        @MainActor func check(_ command: Command, _ names: [String]) {
            browser.history = History([Visit(url: "https://history.test/highlights", key: "history.test/highlights",
                                             title: command.title, count: 200, last: Date(), typed: 100)])
            browser.openFresh()
            for actions in [false, true] {
                browser.query.actionsPage = actions
                for words in [command.title] + names {
                    browser.replaceTyped(words)
                    #expect(browser.offers.first?.kind == .command(command), "\(words)")
                    let suggested = Suggestion(key: words + " browser", title: "", url: nil, kind: .suggested)
                    let merged = SearchSuggestions.merge([suggested], into: browser.offers, lead: browser.query.lead)
                    #expect(merged.list.first?.kind == .command(command), "\(words)")
                }
            }
            browser.query.actionsPage = false
            browser.history = History([])
            browser.replaceTyped("notes")
            if let lead = browser.query.lead, browser.offers.indices.contains(lead) {
                #expect(browser.offers[lead].kind != .command(command))
            }
            browser.dismiss()
        }
        check(.highlights, ["my highlights", "all highlights", "show highlights", "highlights and notes", "page notes"])
        let url = URL(string: "https://a.test/read")!
        tab.restore(url: url, title: "Page")
        _ = tab.page
        #expect(Command.highlightSelection.available(in: browser))
        check(.highlightSelection, ["highlight", "highlight text", "mark text", "annotate"])
        tab.agent = "test"
        #expect(!Command.highlightSelection.available(in: browser))
        tab.agent = nil
        let privateTab = Tab(shy: true, later: .nonPersistent(), engine: .webKit)
        privateTab.restore(url: url, title: "Private")
        _ = privateTab.page
        browser.lay([tab, privateTab])
        browser.activeID = privateTab.id
        #expect(!Command.highlightSelection.available(in: browser))
        #expect(!PageHighlights.canMark(privateTab))
    }

    // MARK: - on a page

    private static let yab = WKContentWorld.world(name: "yab")
    private static let article = """
    <!doctype html><title>Article</title><body>
    <div id="first"><p>The quick <b>brown</b> fox jumps</p><p>over the lazy dog, again and again.</p></div>
    <p id="last">Another dog, elsewhere.</p></body>
    """

    private func page() async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        // Never asks the network: the answer is given here.
        web.loadSimulatedRequest(URLRequest(url: URL(string: "http://127.0.0.1:9/article")!), responseHTML: Self.article)
        try await until("the page is in") { try await run(web, "!!document.getElementById('last') && document.readyState === 'complete'") as? Bool == true }
        _ = try await run(web, PageHighlights.script + "true")
        return web
    }

    private func run(_ web: WKWebView, _ js: String) async throws -> Any? {
        try await web.evaluateJavaScript(js, in: nil, contentWorld: Self.yab)
    }

    private func until(_ what: Comment, _ met: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(8)
        while Date() < end {
            if try await met() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record(what)
    }

    private func marked(_ web: WKWebView) async throws -> [String] {
        try await run(web, "Array.from(CSS.highlights.get('yab-kept') || []).map(function (r) { return r.toString(); })") as? [String] ?? []
    }

    /// "brown fox … lazy dog", across three elements.
    private func take(_ web: WKWebView) async throws -> [String: Any] {
        let found = try await run(web, """
        (function () {
          var r = document.createRange(), p = document.querySelectorAll('#first p');
          r.setStart(p[0].querySelector('b').firstChild, 0);
          r.setEnd(p[1].firstChild, 17);
          getSelection().removeAllRanges();
          getSelection().addRange(r);
          return window.__yabHighlights.take();
        })()
        """)
        return try #require(found as? [String: Any])
    }

    private func set(_ web: WKWebView, _ found: [String: Any]) async throws {
        var mark = found
        mark["id"] = "one"
        mark["note"] = false
        mark["within"] = nil
        _ = try await run(web, "window.__yabHighlights.set(\(BoostScript.json([mark]))); true")
    }

    @Test func anEditableDraftIsNotSavedAsAHighlight() async throws {
        let web = try await page()
        let refused = try await run(web, """
        (function () {
          const field = document.getElementById('first');
          field.contentEditable = 'true';
          getSelection().selectAllChildren(field);
          return window.__yabHighlights.take() === null && !getSelection().isCollapsed;
        })()
        """)
        #expect(refused as? Bool == true)
    }

    @Test func aSelectionAcrossElementsIsTakenAndMarked() async throws {
        let web = try await page()
        let found = try await take(web)
        #expect(found["exact"] as? String == "brownfoxjumpsoverthelazydog")
        #expect(found["before"] as? String == "thequick")
        #expect((found["after"] as? String)?.hasPrefix(",againandagain.") == true)
        try await set(web, found)
        let marks = try await marked(web)
        #expect(marks.count == 1 && marks.first?.hasPrefix("brown fox") == true && marks.first?.hasSuffix("lazy dog") == true)
        #expect(try await run(web, "document.querySelectorAll('mark').length") as? Int == 0)
        // Selected again, it is known for that one.
        #expect(try await take(web)["within"] as? String == "one")
    }

    @Test func aPageDrawnAgainIsMarkedAgainAndAnotherAddressLetsGo() async throws {
        let web = try await page()
        try await set(web, try await take(web))
        #expect(try await marked(web).count == 1)
        _ = try await run(web, "document.getElementById('first').innerHTML = '<i>New.</i> <span>THE QUICK brown fox jumps over the lazy dog, again</span>'; true")
        try await until("marked again") { try await marked(web) == ["brown fox jumps over the lazy dog"] }
        _ = try await run(web, "history.pushState(null, '', '/other'); document.body.append('More'); true")
        try await until("let go") { try await marked(web).isEmpty }
    }
}
