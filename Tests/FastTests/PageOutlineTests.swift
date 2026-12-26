import AppKit
import Testing
import WebKit
@testable import Fast

@MainActor @Suite(.serialized)
struct PageOutlineTests {
    /// A window with one tab, asleep at `address`.
    private func window(_ address: String, _ body: (Browser, Tab) throws -> Void) rethrows {
        _ = NSApplication.shared
        let window = UUID()
        let browser = Browser(windowID: window)
        let tab = Tab(later: .nonPersistent())
        browser.prepare(tab)
        tab.restore(url: URL(string: address)!, title: "Page")
        defer {
            browser.dismiss()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(window.uuidString).space")
        }
        browser.lay([tab])
        browser.activeID = tab.id
        try body(browser, tab)
    }

    /// What `script` answers in a page made of `html`.
    private func run(_ script: String, on html: String, then more: String? = nil) async throws -> (Any?, Any?) {
        _ = NSApplication.shared
        let web = PageView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        web.loadHTMLString("<!doctype html><title>ready</title>" + html, baseURL: URL(string: "http://127.0.0.1:9/list?p=2"))
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("document.readyState === 'complete' && document.title")) as? String == "ready" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        func ask(_ js: String) async -> Any? {
            await withCheckedContinuation { go in web.runInYab(js) { go.resume(returning: $0) } }
        }
        let first = await ask(script)
        guard let more else { return (first, nil) }
        return (first, await ask(more))
    }

    // MARK: - Page Outline

    @Test func whatIsNoOutlineIsNone() {
        #expect(PageOutline.read(nil) == nil)
        #expect(PageOutline.read(["rows": [[0, "First"], [7, "Overflow"]]] as [String: Any]) == nil)
        #expect(PageOutline.read(["rows": [[1, ""]]] as [String: Any]) == nil)
        let odd: [[Any]] = [["2", 3]], rows: [[Any]] = [[2, "Close"], [4, "Part"]]
        #expect(PageOutline.read(["rows": odd] as [String: Any]) == nil)
        let outline = PageOutline.read(["rows": rows, "at": 9] as [String: Any])
        #expect(outline?.headings == [.init(level: 2, text: "Close"), .init(level: 4, text: "Part")])
        #expect(outline?.current == nil)
        #expect(outline?.titles == ["\u{200A}Close", "\u{200A}        Part"])
    }

    @Test func headingsAreReadAndGoneToInAnInnerScroller() async throws {
        let html = """
        <body style="margin:0"><div id="box" style="height:600px;overflow:auto">
        <h1>Guide</h1><p style="height:900px"></p><h2>First <b>part</b></h2><p style="height:900px"></p>
        <h2 style="display:none">Folded</h2><div role="heading" aria-level="3">Detail</div><p style="height:2000px"></p>
        </div></body>
        """
        let (read, after) = try await run(PageOutline.script, on: html, then: """
        window.__yabOutline(2);
        [Math.round(document.querySelector('[role=heading]').getBoundingClientRect().top), scrollY]
        """)
        let outline = try #require(PageOutline.read(read))
        #expect(outline.headings == [.init(level: 1, text: "Guide"), .init(level: 2, text: "First part"), .init(level: 3, text: "Detail")])
        #expect(outline.current == 0)
        #expect(after as? [Int] == [0, 0])
    }

    @Test func theCommandsAreFoundAboveHistory() {
        window("http://127.0.0.1:9/") { browser, tab in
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
            #expect(!Command.pageOutline.available(in: browser))
            _ = tab.page
            #expect(Command.pageOutline.available(in: browser))
            let url = URL(string: "https://history.test/outline")!
            browser.history = History([Visit(url: url.absoluteString, key: Address.pretty(url),
                                             title: "Page Outline", count: 200, last: Date(), typed: 100)])
            browser.openFresh()
            for actions in [false, true] {
                browser.query.actionsPage = actions
                for words in [Command.pageOutline.title, "page outline", "outline", "table of contents", "headings", "jump to heading"] {
                    browser.replaceTyped(words)
                    #expect(browser.offers.first?.kind == .command(.pageOutline), "\(words)")
                    let suggestion = Suggestion(key: words + " browser", title: "", url: nil, kind: .suggested)
                    let merged = SearchSuggestions.merge([suggestion], into: browser.offers, lead: browser.query.lead)
                    #expect(merged.list.first?.kind == .command(.pageOutline), "\(words)")
                }
            }
            browser.query.actionsPage = false
            browser.history = History([])
            for words in ["table", "contents"] {
                browser.replaceTyped(words)
                if let lead = browser.query.lead, browser.offers.indices.contains(lead) {
                    #expect(browser.offers[lead].kind != .command(.pageOutline))
                }
            }
            browser.dismiss()
            tab.agent = "test"
            #expect(!Command.pageOutline.available(in: browser))
            tab.agent = nil
        }
    }
}
