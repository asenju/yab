import AppKit
import Testing
import WebKit
@testable import Fast

@MainActor @Suite(.serialized)
struct WebPanelTests {
    /// Refused at once, and an address a session may write.
    private nonisolated static let site = URL(string: "http://127.0.0.1:9/panel")!

    private func tab(_ url: URL = WebPanelTests.site, shy: Bool = false, bench: Bool = false) -> Tab {
        let tab = Tab(shy: shy, bench: bench, later: .nonPersistent(), engine: .webKit)
        tab.restore(url: url, title: "Panel")
        return tab
    }

    private func browser(_ window: UUID) -> Browser {
        _ = NSApplication.shared
        let browser = Browser(windowID: window)
        let tab = self.tab()
        browser.prepare(tab)
        browser.lay([tab])
        browser.activeID = tab.id
        return browser
    }

    private func done(_ browser: Browser) {
        browser.dismiss()
        browser.letGo()
        browser.dozing?.invalidate()
        browser.stuck.timer?.invalidate()
        browser.pressure?.cancel()
        browser.dropSpare()
    }

    /// A window of one tab. What it leaves in the settings goes with it.
    private func window(_ body: (Browser) async throws -> Void) async throws {
        let id = UUID()
        let width = Store.settings.object(forKey: "chat.width"), dragged = ChatLook.dragged
        let browser = self.browser(id)
        defer {
            done(browser)
            ChatLook.dragged = dragged
            Store.settings.set(width, forKey: "chat.width")
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
            Store.settings.removeObject(forKey: WebPanel.key(id))
        }
        try await body(browser)
    }

    /// The column arrived or gone, and what is told a turn later.
    private func settle(_ browser: Browser) async throws {
        for _ in 0..<300 where browser.chatMoving { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!browser.chatMoving, "the column did not finish")
        try await Task.sleep(for: .milliseconds(50))
    }

    @Test func takesOnlyThePersonsPagesThatOpenAgain() {
        #expect(WebPanel.takes(tab()))
        #expect(WebPanel.takes(tab(shy: true)))
        #expect(!WebPanel.takes(nil))
        #expect(!WebPanel.takes(Tab(later: .nonPersistent())))
        #expect(!WebPanel.takes(tab(URL(string: "about:blank#1")!)))
        #expect(!WebPanel.takes(tab(bench: true)))
        let agents = self.tab()
        agents.agent = "agent"
        #expect(!WebPanel.takes(agents))
    }

    @Test func hiddenItKeepsItsPageAndClosedItKeepsItsAddress() async throws {
        try await window { browser in
            let active = try #require(browser.active)
            browser.webPanel.open(active)
            let page = try #require(browser.webPanel.tab)
            #expect(page !== active && browser.tabs.count == 1)
            #expect(browser.outside.contains { $0 === page })
            #expect(page.store === active.store)
            try await settle(browser)
            #expect(browser.webPanel.front)

            browser.hideChat()
            try await settle(browser)
            #expect(!browser.chatOpen && browser.webPanel.canShow)
            #expect(browser.panelExtension == nil && browser.panelContextID == nil, "the column is the chat's again")
            browser.webPanel.show()
            try await settle(browser)
            #expect(browser.webPanel.front && browser.webPanel.tab === page)

            browser.webPanel.close()
            try await settle(browser)
            #expect(!browser.chatOpen && browser.webPanel.tab == nil)
            #expect(!browser.outside.contains { $0 === page })
            browser.webPanel.show()
            #expect(browser.webPanel.tab?.address == Self.site)
        }
    }

    @Test func onlyOneAtATime() async throws {
        try await window { browser in
            let active = try #require(browser.active)
            browser.webPanel.open(active)
            let first = try #require(browser.webPanel.tab)
            browser.webPanel.open(active)
            #expect(browser.webPanel.tab !== first)
            #expect(!browser.outside.contains { $0 === first })
            #expect(browser.panelExtension == WebPanel.slot)
        }
    }

    @Test func theChatTakesTheColumnAtItsOwnWidth() async throws {
        try await window { browser in
            Store.settings.set(400.0, forKey: "chat.width")
            browser.webPanel.open(try #require(browser.active))
            try await settle(browser)
            browser.chatWidth = 512
            browser.settleChatWidth()
            #expect(ChatLook.stored == 400, "the panel's width is not the chat's")

            let page = browser.webPanel.tab
            browser.showChat(nil)
            try await settle(browser)
            #expect(browser.chatOpen && !browser.webPanel.front)
            #expect(browser.chatWidth == 400)
            #expect(browser.webPanel.tab === page && browser.webPanel.canShow)

            browser.webPanel.show()
            #expect(browser.webPanel.front && browser.chatWidth == 512)
        }
    }

    @Test func aRelaunchedWindowRemembersIt() async throws {
        try await window { browser in
            browser.webPanel.open(try #require(browser.active))
            try await settle(browser)
            browser.chatWidth = 512
            browser.settleChatWidth()
            let kept = try #require(browser.webPanel.kept)
            #expect(kept.url == Self.site && kept.width == 512 && kept.space == browser.spaceID)

            let again = Browser(windowID: browser.windowID)
            defer { done(again) }
            #expect(again.webPanel.kept == kept)
            #expect(again.webPanel.tab == nil && again.panelExtension == nil, "not opened by itself")
            #expect(Command.showWebPanel.available(in: again))
        }
    }

    @Test func aPrivatePageIsNeverWritten() async throws {
        try await window { browser in
            browser.webPanel.open(tab(shy: true))
            #expect(browser.webPanel.tab?.shy == true)
            try await settle(browser)
            browser.chatWidth = 512
            browser.settleChatWidth()
            #expect(browser.webPanel.kept == nil)
            let id = try #require(browser.windowID)
            #expect(Store.settings.data(forKey: WebPanel.key(id)) == nil)
        }
    }

    @Test func itsCommandsFollowIt() async throws {
        try await window { browser in
            #expect(Command.openWebPanel.available(in: browser))
            #expect(!Command.showWebPanel.available(in: browser) && !Command.hideWebPanel.available(in: browser))
            Command.openWebPanel.run(in: browser)
            try await settle(browser)
            #expect(!Command.showWebPanel.available(in: browser) && Command.hideWebPanel.available(in: browser))
            Command.hideWebPanel.run(in: browser)
            try await settle(browser)
            #expect(Command.showWebPanel.available(in: browser) && !Command.hideWebPanel.available(in: browser))
        }
    }

    @Test func aDeletedSpaceCannotReopenInAnotherAccount() async throws {
        try await window { browser in
            let id = try #require(browser.windowID)
            let saved = WebPanel.Kept(url: Self.site, space: UUID(), engine: .webKit, width: 400)
            Store.settings.set(try JSONEncoder().encode(saved), forKey: WebPanel.key(id))
            let again = Browser(windowID: id)
            defer { done(again) }
            #expect(!again.webPanel.canShow)
            again.webPanel.show()
            #expect(again.webPanel.tab == nil)
            #expect(Store.settings.data(forKey: WebPanel.key(id)) == nil)
        }
    }

    @Test func removingTheSpaceForgetsTheOpenPage() async throws {
        try await window { browser in
            let id = try #require(browser.windowID)
            browser.webPanel.open(try #require(browser.active))
            try await settle(browser)
            #expect(browser.webPanel.kept != nil)
            browser.spaces = browser.spaces.filter { $0.id != browser.spaceID }
            try await Task.sleep(for: .milliseconds(50))
            try await settle(browser)
            #expect(browser.webPanel.tab == nil)
            #expect(!browser.webPanel.canShow)
            #expect(Store.settings.data(forKey: WebPanel.key(id)) == nil)
        }
    }

    @Test func resizingAPrivatePanelLeavesTheSavedPanelAlone() async throws {
        try await window { browser in
            browser.webPanel.open(try #require(browser.active))
            try await settle(browser)
            browser.chatWidth = 390
            browser.settleChatWidth()
            let regular = try #require(browser.webPanel.kept)
            browser.webPanel.open(tab(shy: true))
            try await settle(browser)
            browser.chatWidth = 512
            browser.settleChatWidth()
            #expect(browser.webPanel.kept == regular)
            let id = try #require(browser.windowID)
            let data = try #require(Store.settings.data(forKey: WebPanel.key(id)))
            #expect(try JSONDecoder().decode(WebPanel.Kept.self, from: data) == regular)
        }
    }

    @Test func fullNamesBeatHistoryAndSearchSuggestions() async throws {
        try await window { browser in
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
            let history = URL(string: "https://history.example/panel")!
            @MainActor func check(_ command: Command, _ names: [String]) {
                browser.history = History([Visit(url: history.absoluteString, key: Address.pretty(history),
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
                browser.replaceTyped("web")
                if let lead = browser.query.lead, browser.offers.indices.contains(lead) {
                    #expect(browser.offers[lead].kind != .command(command))
                }
                browser.dismiss()
            }
            check(.openWebPanel, ["open in web panel", "dock page", "dock tab", "open in side panel"])
            Command.openWebPanel.run(in: browser)
            try await settle(browser)
            check(.hideWebPanel, ["put away web panel", "hide side panel"])
            Command.hideWebPanel.run(in: browser)
            try await settle(browser)
            check(.showWebPanel, ["web panel", "side panel", "open last web panel"])
            #expect(Command.hideWebPanel.shortcutCommand == .showWebPanel)
        }
    }
}
