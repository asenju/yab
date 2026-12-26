import AppKit
import Testing
import WebKit
@testable import Fast

/// Copy Link to Highlight (feedback 3378, 3344): the menu's row on WebKit
/// tabs, the words read from the page, the link copied, and the field's
/// command. The Chromium menu's row is in ChromiumContextMenuTests.
@MainActor @Suite(.serialized)
struct HighlightLinkTests {
    private func loaded(_ html: String, shy: Bool = false, at url: URL = URL(string: "https://highlight.example/page")!) async throws -> Fast.Tab {
        _ = NSApplication.shared
        let tab = shy ? Fast.Tab(shy: true) : Fast.Tab(bench: true)
        tab.page.navigate(html: html, base: url)
        for _ in 0..<200 {
            if (try? await tab.page.run("document.getElementById('a') != null")) as? Bool == true, tab.address == url { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        return tab
    }

    private func words(_ tab: Fast.Tab, _ select: String) async throws -> String? {
        _ = try await tab.page.run("(() => { const s = getSelection(); s.removeAllRanges(); \(select); return true })()")
        return try await tab.page.run(HighlightLink.selected, in: .client, gesture: false) as? String
    }

    private static let page = """
    <p id=a>Leave room for ambition here</p><p id=b>Second block</p><p id=c>\u{6771}\u{4EAC}\u{90FD}\u{306E}\u{5929}\u{6C17}</p>
    <input id=f value="field words">
    """

    private static func pick(_ from: String, _ start: Int, _ to: String, _ end: Int) -> String {
        "s.setBaseAndExtent(\(from).firstChild, \(start), \(to).firstChild, \(end))"
    }

    @Test func readsWholeWordsOfThePageAndNothingOfAField() async throws {
        let tab = try await loaded(Self.page)
        defer { tab.close() }
        #expect(try await words(tab, "") == "")
        // "oom for ambi": both ends made whole.
        #expect(try await words(tab, Self.pick("a", 7, "a", 19)) == "room for ambition")
        #expect(try await words(tab, Self.pick("a", 6, "a", 14)) == "room for")
        // No spaces between words: only what was selected.
        #expect(try await words(tab, Self.pick("c", 1, "c", 3)) == "\u{4EAC}\u{90FD}")
        let two = try await words(tab, Self.pick("a", 15, "b", 6)) ?? ""
        #expect(two.split(whereSeparator: \.isNewline).map(String.init) == ["ambition here", "Second"])
        #expect(try await words(tab, "f.focus(); f.select()") == "")
    }

    @Test func copiesTheAddressWithTheWordsAndLeavesTheClipboardWithoutThem() async throws {
        let tab = try await loaded(Self.page, at: URL(string: "https://highlight.example/page?id=7&utm_source=x")!)
        defer { tab.close() }
        let board = NSPasteboard(name: .init("dev.serafim.fast.test.highlight-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("before", forType: .string)
        func copy() async throws -> Bool {
            var answer: Bool?
            HighlightLink.copy(from: tab, to: board) { answer = $0 }
            for _ in 0..<200 where answer == nil { try await Task.sleep(for: .milliseconds(10)) }
            return try #require(answer)
        }
        #expect(try await copy() == false)
        #expect(board.string(forType: .string) == "before")
        _ = try await words(tab, Self.pick("a", 6, "a", 23))
        #expect(try await copy())
        #expect(board.string(forType: .string) == "https://highlight.example/page?id=7#:~:text=room%20for%20ambition")
    }

    /// Yab keeps what is copied, so a private page's words never go there.
    @Test func aPrivatePageIsNeverLinkedTo() async throws {
        let tab = try await loaded(Self.page, shy: true)
        defer { tab.close() }
        #expect(!HighlightLink.offered(on: tab))
        _ = try await words(tab, Self.pick("a", 6, "a", 23))
        var answer: Bool?
        let board = NSPasteboard(name: .init("dev.serafim.fast.test.highlight-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        HighlightLink.copy(from: tab, to: board) { answer = $0 }
        #expect(answer == false)
        #expect(board.string(forType: .string) == nil)
    }

    @Test func webKitsMenuHasTheRowUnderCopyForThePagesOwnWordsOnly() {
        _ = NSApplication.shared
        let web = PageView(frame: .zero, configuration: WKWebViewConfiguration())
        func ids(_ rows: [(String, String?)]) -> [String] {
            let menu = PageMenuMarksTests.menu(rows)
            menu.autoenablesItems = false
            web.highlightHere(menu)
            return menu.items.compactMap { $0.identifier?.rawValue }
        }
        let words: [(String, String?)] = [("Search with Google", "SearchWeb"), ("Copy", "Copy"), ("Share", "ShareMenu")]
        #expect(!ids(words).contains(HighlightLink.id))
        var copied = 0
        web.onHighlightLink = { { copied += 1 } }
        #expect(ids(words) == ["WKMenuItemIdentifierSearchWeb", "WKMenuItemIdentifierCopy", HighlightLink.id, "WKMenuItemIdentifierShareMenu"])
        // WebKit's own row for the same gives way, and stays where ours isn't.
        let theirs = ("Copy Link with Highlight", Optional("CopyLinkWithHighlight"))
        #expect(ids([words[0], words[1], theirs, words[2]]) == ids(words))
        #expect(ids([words[1], theirs]).contains("WKMenuItemIdentifierCopyLinkWithHighlight"))
        #expect(!ids(words + [("Paste", "Paste")]).contains(HighlightLink.id))
        #expect(!ids([("Copy Link", "CopyLink")]).contains(HighlightLink.id))
        let menu = PageMenuMarksTests.menu(words)
        web.highlightHere(menu)
        let row = PageMenuMarksTests.item(menu, "Copy Link to Highlight")
        #expect(row.image === MenuMark.image("link"))
        _ = NSApp.sendAction(row.action!, to: row.target, from: row)
        #expect(copied == 1)
        web.onHighlightLink = { nil }
        #expect(!ids(words).contains(HighlightLink.id))
    }

    private func withPage(shy: Bool = false, _ body: (Browser, Fast.Tab) throws -> Void) rethrows {
        _ = NSApplication.shared
        let browser = Browser(windowID: UUID())
        let tab = shy ? Fast.Tab(shy: true) : Fast.Tab(later: .nonPersistent())
        let url = URL(string: "https://highlight.example/page")!
        tab.restore(url: url, title: "Fixture")
        browser.lay([tab])
        browser.activeID = tab.id
        let suggest = browser.prefs.searchSuggest, requests = browser.prefs.fieldRequests, commands = FieldUnder.shared.commands
        browser.prefs.searchSuggest = false
        browser.prefs.fieldRequests = false
        FieldUnder.shared.commands = true
        browser.history = History([Visit(url: url.absoluteString, key: Address.pretty(url),
                                         title: "Copy Link to Highlight", count: 200, last: Date(), typed: 100)])
        defer {
            tab.close(); browser.dismiss(); browser.letGo()
            browser.dozing?.invalidate(); browser.stuck.timer?.invalidate(); browser.pressure?.cancel()
            browser.prefs.searchSuggest = suggest
            browser.prefs.fieldRequests = requests
            FieldUnder.shared.commands = commands
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            }
        }
        try body(browser, tab)
    }

    private func snapshot(_ tab: Fast.Tab, editable: Bool = false) throws -> SelectionSnapshot {
        try #require(SelectionSnapshot(["text": "room for ambition", "editable": editable,
                                        "rect": ["x": 0.0, "y": 0.0, "width": 10.0, "height": 10.0]] as [String: Any], tab: tab))
    }

    @Test func theFieldFindsItAboveHistoryAndSuggestions() throws {
        try withPage { browser, tab in
            browser.openFresh()
            // Nothing selected: nothing to link to, so no row.
            browser.fieldSelection = nil
            #expect(!Command.copyHighlightLink.available(in: browser))
            browser.replaceTyped("Copy Link to Highlight")
            #expect(!browser.offers.contains { $0.kind == .command(.copyHighlightLink) })

            browser.fieldSelection = try snapshot(tab, editable: true)
            #expect(!Command.copyHighlightLink.available(in: browser))

            browser.fieldSelection = try snapshot(tab)
            #expect(Command.copyHighlightLink.available(in: browser))
            for words in ["Copy Link to Highlight", "copy link with highlight", "link to highlight"] {
                browser.replaceTyped(words)
                #expect(browser.offers.first?.kind == .command(.copyHighlightLink), "\(words)")
                let merged = SearchSuggestions.merge([Suggestion(key: words + " chrome", title: "", url: nil, kind: .suggested)],
                                                     into: browser.offers, lead: browser.query.lead)
                #expect(merged.list.first?.kind == .command(.copyHighlightLink), "\(words)")
            }
            // A key asks the page as it runs.
            browser.dismiss()
            #expect(Command.copyHighlightLink.available(in: browser))
        }
    }

    @Test func aPrivatePageOffersNoCommand() throws {
        try withPage(shy: true) { browser, tab in
            #expect(!Command.copyHighlightLink.available(in: browser))
            browser.openFresh()
            browser.fieldSelection = try snapshot(tab)
            #expect(!Command.copyHighlightLink.available(in: browser))
        }
    }
}
