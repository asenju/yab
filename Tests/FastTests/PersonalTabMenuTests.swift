import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Fast

@MainActor @Suite(.serialized)
struct PersonalTabMenuTests {
    private func fixture(_ check: (Browser, Fast.Tab, UserDefaults) throws -> Void) throws {
        try #require(Store.testing && Store.world != nil && Store.settings !== UserDefaults.standard)
        let suite = "test.personal-menu." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        let id = UUID(), browser = Browser(windowID: id)
        let tab = Fast.Tab(bench: true)
        let was = (browser.prefs.aiUse, Agents.assumedInTests, browser.prefs.searchSuggest,
                   browser.prefs.fieldRequests, FieldUnder.shared.commands, browser.prefs.aiRowsHidden)
        let original = Store.settings.object(forKey: "field.tabMenu")
        defer {
            browser.closeReadingGuide()
            browser.dismiss()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            browser.prefs.aiUse = was.0
            Agents.assumedInTests = was.1
            browser.prefs.searchSuggest = was.2
            browser.prefs.fieldRequests = was.3
            FieldUnder.shared.commands = was.4
            browser.prefs.aiRowsHidden = was.5
            Store.settings.set(original, forKey: "field.tabMenu")
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
        }
        Store.settings.removeObject(forKey: "field.tabMenu")
        browser.prefs.aiUse = .on
        browser.prefs.aiRowsHidden = false
        Agents.assumedInTests = true
        browser.prefs.searchSuggest = false
        browser.prefs.fieldRequests = false
        FieldUnder.shared.commands = true
        browser.pageRowSettings = prefs
        browser.favorites = FieldFavorites(defaults: prefs)
        browser.history = History([])
        browser.lookForMailSignInLink = {}
        tab.restore(url: URL(string: "https://article.invalid/story")!, title: "Article")
        browser.lay([tab])
        browser.activeID = tab.id
        try check(browser, tab, prefs)
    }

    private func menu(_ browser: Browser, _ tab: Fast.Tab) -> ActionMenuList {
        ActionMenuList(menu: NSHostingMenu(rootView: TabMenu(browser: browser, tab: tab, close: {})), falls: true)
    }

    @Test func shortMenuAndSearch() throws {
        try fixture { browser, tab, _ in
            let list = menu(browser, tab)
            #expect(list.lines.map(\.title) == ["Ask Agent…", "Reading Guide", "Copy Link", "Open as Split",
                                              "Duplicate", "Close", "Customize Menu…"])
            for (words, title) in [("emoji", "Change Icon…"), ("refresh site", "Refresh Site Icon"),
                                   ("ask about tab", "Ask Agent…"), ("evidence", "Reading Guide")] {
                list.query = words
                #expect(list.lines.first?.title == title)
                #expect(list.lines.filter { $0.title == title }.count == 1)
            }
            list.query = "ai"
            #expect(Set(list.lines.map(\.title)).isSuperset(of: ["Ask Agent…", "Reading Guide"]))
        }
    }

    @Test func optionKeepsTargetsInPlaceAndSearchStaysOnScreen() throws {
        try fixture { browser, tab, _ in
            for falls in [true, false] {
                let list = ActionMenuList(menu: NSHostingMenu(rootView: TabMenu(browser: browser, tab: tab, close: {})), falls: falls)
                let original = list.lines.map(\.title)
                list.modifiers(.option)
                #expect(list.lines.map(\.title) == original.map {
                    $0 == "Copy Link" ? "Copy Markdown Link" : ($0 == "Close" ? "Close and Keep" : $0)
                })
                list.modifiers([])
                #expect(list.lines.map(\.title) == original)
                let screen = NSRect(x: -1440, y: 30, width: 1440, height: 800)
                let click = NSPoint(x: -100, y: falls ? 300 : 690)
                @MainActor func frame() -> NSRect {
                    ActionMenu.rootFrame(at: click, falls: falls,
                        size: CGSize(width: list.width, height: ActionMenuView.height(list)), screen: screen)
                }
                let initial = frame()
                list.query = "c"
                #expect(frame().height > initial.height)
                #expect(screen.insetBy(dx: 8, dy: 8).contains(frame()))
                list.query = ""
                #expect(frame() == initial)
            }
            TabMenuAction.shown = [.markdown, .copy]
            let both = menu(browser, tab)
            both.modifiers(.option)
            #expect(both.lines.map(\.title) == ["Copy Markdown Link", "Copy Link", "Customize Menu…"])
        }
    }

    @Test func oldOrdersKeepBothToolsAlongsidePageAndDeveloperActions() throws {
        try fixture { _, _, settings in
            let old: [FieldPageRows.Kind] = [.reader, .floatVideo, .extensionButtons, .userscriptCommands]
            settings.set(old.map(\.id), forKey: FieldPageRows.orderKey)
            @MainActor func chosen(_ kinds: [FieldPageRows.Kind]) -> [FieldPageRows.Kind] {
                let input = kinds.map { kind in
                    FieldPageRows.Candidate(id: kind.id, kind: kind,
                        row: Suggestion(key: kind.title, title: "", url: nil, kind: .page(kind.id)))
                }
                return FieldPageRows.choose(input, in: settings).site.map(\.kind)
            }
            let crowded = old + [.askAgent, .readingGuide]
            #expect(chosen(crowded) == [.reader, .floatVideo, .extensionButtons, .askAgent, .readingGuide])
            #expect(chosen(crowded + [.inspectElement]) == [.inspectElement, .askAgent, .readingGuide])
            FieldPageRows.hide(.askAgent, in: settings)
            #expect(!chosen(crowded).contains(.askAgent))
            #expect(settings.stringArray(forKey: FieldPageRows.orderKey) == old.map(\.id))
        }
    }

    @Test func emptyNewTabFollowsMenuAndAvoidsDuplicateFavorites() throws {
        try fixture { browser, _, _ in
            let sections = FieldSections.shared, style = browser.prefs.fieldStyle
            let now = sections.isOn(.now), favorites = sections.isOn(.favorites)
            defer {
                browser.prefs.fieldStyle = style
                sections.set(.now, on: now)
                sections.set(.favorites, on: favorites)
            }
            sections.set(.now, on: true)
            sections.set(.favorites, on: true)
            @MainActor func tools() -> [String] {
                browser.quietRows().filter { $0.kind == .command(.askAgent) || $0.kind == .command(.readingGuide) }.map(\.key)
            }
            browser.prefs.compactField = true
            browser.pressOpenAddress()
            let first = browser.offers.prefix(Omnibox.compactRows).map(\.key)
            #expect(first.contains("Ask Agent…") && first.contains("Reading Guide"))
            browser.dismiss()
            browser.pressNewTab()
            #expect(browser.offers.contains { $0.kind == .command(.readingGuide) })
            #expect(browser.offers.contains { $0.kind == .command(.askAgent) })
            if let index = browser.query.lead { #expect(!browser.startsWork(browser.offers[index])) }
            for small in [true, false] {
                browser.prefs.compactField = small
                TabMenuAction.shown = [.guide, .ask]
                #expect(tools() == ["Reading Guide", "Ask Agent…"])
                TabMenuAction.shown = [.guide]
                #expect(tools() == ["Reading Guide"])
                sections.set(.now, on: false)
                #expect(tools().isEmpty)
                sections.set(.now, on: true)
            }
            let row = try #require(browser.quietRows().first { $0.kind == .command(.readingGuide) })
            browser.favorites.all = [try #require(FieldFavorite.of(row))]
            #expect(tools() == ["Reading Guide"])
            TabMenuAction.shown = []
            #expect(tools() == ["Reading Guide"])
            browser.replaceTyped("ask an agent")
            #expect(browser.offers.first?.kind == .command(.askAgent))
        }
    }

    @Test func menuWakesTheClickedArticleBeforeHighlighting() async throws {
        let article = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        try "<article><p>The study found that an additional bus reduced waiting time by 28% on the busiest route.</p></article>"
            .write(to: article, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: article) }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let target = Fast.Tab(bench: true, configuration: config, engine: .webKit)
        let current = Fast.Tab(bench: true), id = UUID(), browser = Browser(windowID: id)
        let saved = Store.settings.object(forKey: TabMenuAction.key)
        defer {
            browser.closeReadingGuide()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            current.close()
            target.close()
            Store.settings.set(saved, forKey: TabMenuAction.key)
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
        }
        browser.lookForMailSignInLink = {}
        TabMenuAction.shown = [.guide]
        browser.prepare(target)
        target.restore(url: article, title: "Transit")
        browser.lay([current, target])
        browser.activeID = current.id
        let list = menu(browser, target)
        #expect(target.asleep && target.builtPage == nil)
        let index = try #require(list.lines.firstIndex { $0.title == "Reading Guide" })
        list.take(index)
        for _ in 0..<900 {
            if browser.readingGuide?.snapshot != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(browser.active === target && !target.asleep)
        let guide = try #require(browser.readingGuide)
        #expect(guide.tab === target)
        #expect((guide.snapshot?.count ?? 0) > 0)
        #expect(current.builtPage == nil)
        target.reload()
        for _ in 0..<250 {
            if browser.readingGuide == nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(browser.readingGuide == nil)
    }

    @Test func bothFieldsFindToolsByIntent() throws {
        try fixture { browser, tab, _ in
            browser.query.here = tab.address
            browser.editing = true
            browser.replaceTyped(Address.whole(tab.address!))
            let actions = browser.quietRows().map(\.key)
            #expect(actions.contains("Ask Agent…"))
            #expect(actions.contains("Reading Guide"))
            browser.dismiss()
            browser.replaceTyped("ai")
            let matches = browser.offers.prefix(Omnibox.compactRows)
            #expect(matches.contains { $0.kind == .command(.askAgent) })
            #expect(matches.contains { $0.kind == .command(.readingGuide) })
            for (words, title) in [("ask an agent", "Ask Agent…"), ("ask about tab", "Ask Agent…"),
                                   ("customize menu", "Customize Tab Menu…"), ("evidence", "Reading Guide")] {
                let url = URL(string: "https://history.invalid/")!
                browser.history = History([Visit(url: url.absoluteString, key: Address.pretty(url),
                    title: words, count: 200, last: Date(), typed: 100)])
                browser.replaceTyped(words)
                let merged = SearchSuggestions.merge([
                    Suggestion(key: words + " web", title: "", url: nil, kind: .suggested)
                ], into: browser.offers, lead: browser.query.lead)
                #expect(browser.offers.first?.key == title)
                #expect(merged.list.first?.key == title)
            }
        }
    }

    @Test func hiddenActionsStillWorkAndTheEditorIsAlwaysReachable() throws {
        try fixture { browser, tab, _ in
            TabMenuAction.shown = [.icon, .rename, .copy, .rename, .markdown, .bookmark, .siteControls]
            TabMenuAction.move(.copy, to: 0)
            #expect(Store.settings.stringArray(forKey: TabMenuAction.key) ==
                ["copy", "icon", "rename", "markdown", "bookmark", "siteControls"])
            let picked = menu(browser, tab)
            #expect(picked.lines.map(\.title) == ["Copy Link", "Change Icon…", "Rename…",
                "Copy Markdown Link", "Bookmark This Page", "Site Controls", "Customize Menu…"])
            #expect(picked.lines.map(\.id) == Array(picked.lines.indices))
            TabMenuAction.shown = []
            let empty = menu(browser, tab)
            #expect(empty.lines.map(\.title) == ["Customize Menu…"])
            #expect(empty.lines.first?.boundary == nil)
            empty.query = "rename"
            try #require(empty.lines.first?.title == "Rename…")
            empty.take()
            #expect(browser.editingTab == tab.id)
            browser.cancelTabEdit()
            empty.query = "evidence"
            empty.take()
            #expect(browser.readingGuide?.tab === tab)
            empty.query = ""
            #expect(empty.lines.map(\.title) == ["Customize Menu…"])
            browser.closeReadingGuide()
            TabMenuAction.shown = TabMenuAction.original
            let original = menu(browser, tab).lines.map(\.title)
            #expect(original.first == "Pin")
            #expect(original.contains("Change Icon…") && original.contains("Refresh Site Icon"))
            #expect(!original.contains("Reading Guide"))
        }
    }

    @Test func savedActionsAndToggleStatesFollowAvailability() throws {
        try fixture { browser, tab, defaults in
            browser.replaceTyped("ask an agent")
            let ask = try #require(browser.offers.first)
            #expect(ask.kind == .command(.askAgent))
            #expect(ask.title == Keymap.shared.text(.agentAsk))
            browser.replaceTyped("reading guide")
            let guide = try #require(browser.offers.first)
            #expect(guide.kind == .command(.readingGuide))
            browser.favorites.all = try [ask, guide].map { row in try #require(FieldFavorite.of(row)) }
            #expect(browser.favoriteRows(now: Date()).map(\.kind) == [.command(.askAgent), .command(.readingGuide)])
            browser.takePageAction(.readingGuide, on: tab)
            #expect(browser.readingGuide?.tab === tab)
            #expect(menu(browser, tab).lines.contains { $0.title == "Close Reading Guide" })
            #expect(browser.favoriteRows(now: Date()).last?.kind == .command(.closeReadingGuide))
            FieldPageRows.hide(.readingGuide, in: defaults)
            #expect(!browser.pageRows(on: tab).contains { $0.key == "Close Reading Guide" })
            browser.takePageAction(.closeReadingGuide, on: tab)
            #expect(browser.readingGuide == nil)
            #expect(!browser.pageRows(on: tab).contains { $0.key == "Reading Guide" })
            browser.prefs.aiRowsHidden = true
            #expect(!browser.pageRows(on: tab).contains { $0.key == "Ask Agent…" })
            browser.prefs.aiUse = .off
            #expect(!Command.askAgent.available(in: browser))
            #expect(!menu(browser, tab).lines.contains { $0.title == "Ask Agent…" })
            #expect(browser.favoriteRows(now: Date()).map(\.kind) == [.command(.readingGuide)])
            browser.fieldGuest = Fast.Tab(bench: true)
            defer { browser.fieldGuest = nil }
            #expect(!Command.readingGuide.available(in: browser))
        }
    }

    @Test func reorderedMenuTargetsTheClickedTabAndHonorsPrivacy() throws {
        try fixture { browser, current, _ in
            let background = Fast.Tab(bench: true)
            background.restore(url: URL(string: "https://other.invalid/")!, title: "Background")
            browser.lay([current, background])
            browser.activeID = current.id
            TabMenuAction.shown = [.guide, .rename, .ask]
            let list = menu(browser, background)
            let rename = try #require(list.lines.firstIndex { $0.title == "Rename…" })
            list.take(rename)
            #expect(browser.editingTab == background.id && browser.activeID == current.id)
            browser.cancelTabEdit()
            TabMenuAction.shown = [.guide, .ask]
            let hidden = menu(browser, background)
            #expect(!hidden.lines.contains { $0.title == "Rename…" })
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .control],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
            #expect(hidden.press(key))
            #expect(browser.editingTab == background.id && browser.activeID == current.id)
            browser.cancelTabEdit()
            let ask = try #require(list.lines.firstIndex { $0.title == "Ask Agent…" })
            list.take(ask)
            #expect(browser.chatAttach.items(for: nil) == [.tab(background.id)])
            #expect(browser.activeID == current.id)
            browser.takePageAction(.readingGuide, on: background)
            #expect(browser.readingGuide == nil)
            let secret = Fast.Tab(shy: true, bench: true)
            secret.restore(url: URL(string: "https://private.invalid/")!, title: "Private")
            browser.lay([secret])
            browser.activeID = secret.id
            let privateMenu = menu(browser, secret)
            let privateAsk = try #require(privateMenu.lines.firstIndex { $0.title == "Ask Agent…" })
            privateMenu.take(privateAsk)
            #expect(browser.chatAttach.items(for: nil).isEmpty)
            #expect(!browser.pageRows(on: secret).contains { $0.key == "Ask Agent…" })
        }
    }

    @Test func keptAndPinnedTabsOnlyShowApplicableActions() throws {
        try fixture { browser, tab, _ in
            tab.kept = true
            TabMenuAction.shown = [.keep, .home, .close, .discard]
            #expect(menu(browser, tab).lines.map(\.title) == ["Don't Keep Tab", "Edit Kept Page",
                "Close and Keep", "Close and Don't Keep", "Customize Menu…"])
            tab.kept = false
            tab.pin = "P"
            TabMenuAction.shown = [.pin, .letter, .home, .discard, .close]
            #expect(menu(browser, tab).lines.map(\.title) == ["Unpin", "Change Letter",
                "Edit Pinned Page", "Close", "Customize Menu…"])
        }
    }

    @Test func validatedSettingsRoundTripAndInvalidWritesLeaveLayoutAlone() throws {
        try fixture { browser, _, _ in
            let entry = try #require(NativeSetting.all.first { $0.id == "tab-menu" })
            let before = entry.read(browser.prefs)
            let order = NativeValue.array([.string("guide"), .string("ask")])
            try entry.write(browser.prefs, order)
            #expect(entry.saved == order)
            #expect(TabMenuAction.shown == [.guide, .ask])
            for bad in [NativeValue.array([.string("bogus")]), .array([.string("ask"), .string("ask")]), .array([.bool(true)])] {
                #expect(throws: NativeFailure.self) { try entry.write(browser.prefs, bad) }
                #expect(entry.read(browser.prefs) == order)
            }
            try entry.write(browser.prefs, before)
            #expect(TabMenuAction.shown == TabMenuAction.short)
        }
    }
}
