import AppKit
import Testing
import WebKit
@testable import Fast

@MainActor @Suite(.serialized)
struct PageToolsTests {
    /// A window with one tab, asleep at `address`.
    private func window(_ address: String, _ body: (Browser, Tab) throws -> Void) rethrows {
        _ = NSApplication.shared
        let window = UUID()
        let browser = Browser(windowID: window)
        let tab = Tab(later: .nonPersistent())
        browser.prepare(tab)
        tab.restore(url: URL(string: address)!, title: "Page")
        defer {
            AutoRefresh.shared.set(0, for: tab)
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

    // MARK: - Auto Refresh

    @Test func aRefreshIsDueAfterItsMinutes() {
        let start = Date()
        #expect(!AutoRefresh.due(start, every: 5, now: start.addingTimeInterval(299)))
        #expect(AutoRefresh.due(start, every: 5, now: start.addingTimeInterval(300)))
        #expect(!AutoRefresh.due(start, every: 0, now: start.addingTimeInterval(9000)))
    }

    @Test func aTabAsleepStaysAsleep() {
        window("http://127.0.0.1:9/") { _, tab in
            AutoRefresh.shared.set(1, for: tab)
            AutoRefresh.shared.tick(now: Date().addingTimeInterval(600))
            #expect(tab.asleep && tab.builtPage == nil)
            #expect(AutoRefresh.shared.minutes[tab.id] == 1)
        }
    }

    @Test func aDraftOrAVideoPutsItOff() {
        window("http://127.0.0.1:9/") { _, tab in
            #expect(!AutoRefresh.busy(tab))
            tab.draft = true
            #expect(AutoRefresh.busy(tab))
            tab.draft = false
            tab.floating = true
            #expect(AutoRefresh.busy(tab))
            tab.floating = false
            #expect(!AutoRefresh.busy(tab))
        }
    }

    @Test func onlyItsOwnLoadIsNoVisit() {
        window("http://127.0.0.1:9/") { _, tab in
            let refresh = AutoRefresh.shared, here = tab.address
            refresh.set(5, for: tab)
            #expect(!refresh.reloading(tab, to: here))
            refresh.began(tab)
            #expect(refresh.reloading(tab, to: here))
            #expect(!refresh.reloading(tab, to: URL(string: "http://127.0.0.1:9/sign-in")))
            #expect(!refresh.reloading(tab, to: nil))
            refresh.tick(now: Date().addingTimeInterval(10))
            #expect(!refresh.reloading(tab, to: here))
        }
    }

    @Test func aSentFormIsNotSentAgain() {
        window("http://127.0.0.1:9/") { _, tab in
            @MainActor func load(_ method: String) -> PageAction {
                var request = URLRequest(url: tab.address!)
                request.httpMethod = method
                return PageAction(request: request, kind: .reload, targetIsMainFrame: true, source: nil,
                                  modifierFlags: [], buttonNumber: 0, shouldPerformDownload: false, userInitiated: false)
            }
            let refresh = AutoRefresh.shared
            refresh.set(5, for: tab)
            // The person's own reload is theirs to answer for.
            #expect(!refresh.resends(load("POST"), in: tab))
            refresh.began(tab)
            #expect(!refresh.resends(load("GET"), in: tab))
            #expect(refresh.resends(load("POST"), in: tab))
            #expect(refresh.minutes[tab.id] == nil)
        }
    }

    // MARK: - Page Outline

    @Test func whatIsNoOutlineIsNone() {
        #expect(PageOutline.read(nil) == nil)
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

    // MARK: - Fast Forward and Rewind

    private let here = URL(string: "http://127.0.0.1:9/list?p=2")!

    private func next(_ html: String) async throws -> String? {
        let (found, _) = try await run(PageSteps.script, on: html)
        return PageSteps.next(found, from: here)?.absoluteString
    }

    @Test func theNextPageIsTheOneThePageNames() async throws {
        #expect(try await next("<link rel=next href='?p=3'><a href='/other'>Next</a>") == "http://127.0.0.1:9/list?p=3")
        #expect(try await next("<a href='?p=4' rel='nofollow next'>4</a>") == "http://127.0.0.1:9/list?p=4")
        #expect(try await next("<a href='?p=1'>Previous</a><a href='?p=3'>Older posts →</a>") == "http://127.0.0.1:9/list?p=3")
        #expect(try await next("<ul class=pagination><li><a href='?p=3' aria-label='Next page'>›</a></ul>") == "http://127.0.0.1:9/list?p=3")
        #expect(try await next("<ul class=pagination><li><a href='?p=3'>›</a><li><a href='?p=9'>»</a></ul>") == "http://127.0.0.1:9/list?p=3")
        #expect(try await next("<div class=pager><li class=next><a href='?p=3'>Weiter</a></div>") == "http://127.0.0.1:9/list?p=3")
    }

    @Test func nothingIsGuessed() async throws {
        for html in ["<a href='?p=3'>Next steps for your team</a>", "<a href='?p=3'>›</a>", "<a href='#'>Next</a>",
                     "<a href='?p=3' style='display:none'>Next</a>", "<a href='javascript:void 0'>Next</a>",
                     "<a href='/a'>Next</a><a href='/b'>Next</a>", "<a rel=next href='https://elsewhere.example/'>Next</a>",
                     "<a rel=next href='?p=3'>3</a><a rel=next href='/other'>4</a>",
                     "<a rel=next href='?p=3' style='display:none'>3</a>"] {
            #expect(try await next(html) == nil, "\(html)")
        }
    }

    @Test func rewindStopsWhereTheSiteWasEntered() {
        let urls = { (list: [String]) in list.map { URL(string: $0)! } }
        let page = URL(string: "https://www.example.com/c")
        #expect(PageSteps.entry(urls(["https://example.com/b", "https://shop.example.com/a", "https://search.test/", "https://example.com/old"]), from: page) == 1)
        #expect(PageSteps.entry(urls(["https://search.test/"]), from: page) == nil)
        #expect(PageSteps.entry([], from: page) == nil)
        #expect(PageSteps.entry(urls(["about:blank"]), from: URL(string: "about:blank")) == nil)
    }

    // MARK: - in the command field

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
            @MainActor func leads(_ command: Command, _ names: [String]) {
                #expect(command.available(in: browser))
                let url = URL(string: "https://history.test/\(command.rawValue)")!
                browser.history = History([Visit(url: url.absoluteString, key: Address.pretty(url),
                    title: command.title, count: 200, last: Date(), typed: 100)])
                browser.openFresh()
                for words in names {
                    browser.replaceTyped(words)
                    #expect(browser.offers.first?.kind == .command(command), "\(words)")
                }
                browser.dismiss()
            }
            // Asleep, there is no page to ask.
            for command in [Command.pageOutline, .fastForward, .rewind, .stopAutoRefresh] {
                #expect(!command.available(in: browser))
            }
            leads(.autoRefresh, ["auto refresh", "auto reload"])
            AutoRefresh.shared.set(5, for: tab)
            leads(.stopAutoRefresh, [Command.stopAutoRefresh.title])
            Command.stopAutoRefresh.run(in: browser)
            #expect(!Command.stopAutoRefresh.available(in: browser))

            _ = tab.page
            leads(.pageOutline, ["page outline", "table of contents"])
            leads(.fastForward, [Command.fastForward.title])
            // A word that only begins one of their names is a search.
            browser.history = History([])
            browser.openFresh()
            for word in ["table", "contents", "listen", "speech", "notes", "letter", "minutes", "clip", "dock"] {
                browser.replaceTyped(word)
                let lead = browser.query.lead.flatMap { browser.offers.indices.contains($0) ? browser.offers[$0].kind : nil }
                if case .command(let command) = lead { Issue.record("\(word) runs \(command.title)") }
            }
            browser.dismiss()
            #expect(!Command.rewind.available(in: browser))
            #expect(Command.rewind.matchesExactly("back to start of site") && Command.fastForward.matchesExactly("next page"))
        }
    }
}
