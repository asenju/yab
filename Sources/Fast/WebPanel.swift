import Combine
import SwiftUI
import WebKit

// A site docked beside the page, whatever tab or space is on screen: a chat,
// a player, notes. One in a window.
//
// It has no room of its own. It is a third tenant of the column the chat and
// the extensions' panels share (ChatColumn.swift): the one asked for last
// stands in it, and the others keep what they had. The column brings the
// slide, the edge and the side of the window.
//
// Its page is a Tab in `outside`, as a small window's is, so the window still
// answers for it (passwords, questions, downloads) and the row doesn't have it.

@MainActor @Observable
final class WebPanel {
    /// What `Browser.panelExtension` says while the web panel has the column:
    /// no extension's id.
    static let slot = "yab.web-panel"

    /// What a relaunch needs. Never written for a private page.
    struct Kept: Codable, Equatable {
        var url: URL
        /// Whose sign-ins it is open with.
        var space: UUID
        var engine: PageEngineKind
        var width: Double
    }

    @ObservationIgnored private unowned let browser: Browser
    @ObservationIgnored private let key: String
    @ObservationIgnored private var watches: [AnyCancellable] = []
    @ObservationIgnored private var space: UUID?
    @ObservationIgnored private var width: CGFloat
    /// Closed, not hidden: the page goes once the column is away.
    @ObservationIgnored private var closing = false

    /// The page, alive while the panel is hidden too.
    private(set) var tab: Tab?
    private(set) var kept: Kept?

    init(of browser: Browser) {
        self.browser = browser
        key = Self.key(browser.windowID ?? BrowserWindows.primaryID)
        let read = Store.settings.data(forKey: key).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }
        width = read.map { CGFloat($0.width) } ?? ChatLook.normal
        kept = read
        forgetMissingSpace(in: browser.spaces)
    }

    static func key(_ window: UUID) -> String { "window.\(window.uuidString).panel" }

    /// In the column, and the column out.
    var front: Bool { browser.panelExtension == Self.slot && browser.chatOpen }
    var canShow: Bool {
        guard !front else { return false }
        if tab != nil { return true }
        guard let kept else { return false }
        return kept.space == Space.pinsID || browser.spaces.contains { $0.id == kept.space }
    }

    /// A tab the person has, on a page that can be opened again.
    static func takes(_ tab: Tab?) -> Bool {
        guard let tab, !tab.isBlank, !tab.bench, tab.agent == nil,
              !Agents.shared.sealed(tab), let url = tab.address else { return false }
        return Session.writes(url)
    }

    // MARK: - opened, shown, put away

    func open(_ source: Tab) {
        guard Self.takes(source), let url = source.address else { return }
        let home = [source.homeSpace, browser.spaceID, Space.pinsID].compactMap { $0 }
            .first { Spaces.store(for: $0) === source.store }
        put(Tab(shy: source.shy, configuration: Web.configuration(shy: source.shy, store: source.store), engine: source.engineKind),
            at: url, space: home ?? browser.spaceID)
    }

    func show() {
        if let tab { tab.revive(); return raise() }
        forgetMissingSpace(in: browser.spaces)
        guard let kept else { return }
        let space = kept.space
        let engine = EngineRules.restored(saved: kept.engine, url: kept.url, standard: PageEngineFactory.requestedEngine)
        put(Tab(configuration: Web.configuration(store: Spaces.store(for: space)), engine: engine), at: kept.url, space: space)
    }

    /// The page goes. Its address stays for Show Web Panel.
    func close() {
        guard front else { return letGo() }
        closing = true
        browser.hideChat()
    }

    /// The address it is on now, as a tab in front, with the same sign-ins.
    func openAsTab() {
        guard let tab, let url = tab.address else { return }
        if !tab.shy, Spaces.store(for: browser.spaceID) !== tab.store {
            guard let home = linkSpace(for: tab) else { return }
            browser.switchSpace(to: home)
            guard Spaces.store(for: browser.spaceID) === tab.store else { return }
        }
        browser.open(url, foreground: true, from: tab.shy ? tab : nil)
    }

    /// Where a link from the panel goes when the space on screen has other
    /// sign-ins.
    func linkSpace(for source: Tab?) -> UUID? {
        guard let tab, source === tab, !tab.shy, browser.windowPurpose == .normal, browser.prefs.usesSpaces,
              Spaces.store(for: browser.spaceID) !== tab.store else { return nil }
        let same = browser.spaces.map(\.id).filter { Spaces.store(for: $0) === tab.store }
        return same.first { $0 == space } ?? same.first
    }

    private func put(_ made: Tab, at url: URL, space: UUID) {
        letGo()
        tab = made
        self.space = space
        browser.prepare(made)
        browser.outside.append(made)
        made.go(to: url)
        keep(url)
        watches = [
            made.changes(\.address).dropFirst().debounce(for: .seconds(1), scheduler: DispatchQueue.main)
                .sink { [weak self] in self?.keep($0) },
            // The chat or an extension's panel has the column now: at the
            // width the column has for them. Told before it is so.
            browser.changes(\.panelExtension).dropFirst().sink { [weak self] next in
                guard next != Self.slot, self?.browser.panelExtension == Self.slot else { return }
                DispatchQueue.main.async { self?.yielded() }
            },
            browser.changes(\.chatMoving).dropFirst().filter { !$0 }.receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.settled() },
        ]
        raise()
    }

    private func raise() {
        closing = false
        browser.panelTabID = nil
        browser.panelContextID = Self.slot
        browser.panelExtension = Self.slot
        browser.chatWidth = width
        // The chat's field can't keep the keys under the panel.
        if let column = browser.chatColumnView, let window = column.window,
           (window.firstResponder as? NSView)?.isDescendant(of: column) == true {
            if let page = browser.chatPage?.builtPage, page.window === window { window.makeFirstResponder(page) }
            else { window.makeFirstResponder(nil) }
        }
        browser.moveChat(open: true)
    }

    /// Away, it leaves the column to the chat, whose key it shares.
    private func settled() {
        guard !browser.chatOpen, !browser.chatMoving else { return }
        if closing { letGo() } else { leave() }
    }

    private func leave() {
        guard browser.panelExtension == Self.slot else { return }
        browser.panelExtension = nil
        browser.panelContextID = nil
    }

    /// Never restore a page under another space's sign-ins, even after a relaunch.
    func forgetMissingSpace(in spaces: [Space]) {
        func gone(_ id: UUID) -> Bool { id != Space.pinsID && !spaces.contains { $0.id == id } }
        if let kept, gone(kept.space) {
            self.kept = nil
            Store.settings.removeObject(forKey: key)
        }
        if let space, tab?.shy == false, gone(space) {
            if front { browser.hideChat() }
            letGo()
        }
    }

    private func yielded() {
        if browser.panelExtension != Self.slot { browser.chatWidth = ChatLook.stored }
    }

    private func letGo() {
        closing = false
        // Before the watches go: the column's own width comes back by one.
        leave()
        watches = []
        guard let old = tab else { return }
        tab = nil
        browser.letGo(outside: old)
    }

    // MARK: - remembered

    private func keep(_ url: URL?) {
        guard let tab, !tab.shy, let url, let space, Session.writes(url) else { return }
        kept = Kept(url: url, space: space, engine: tab.engineKind, width: Double(width))
        write()
    }

    private func write() {
        guard let kept, let data = try? JSONEncoder().encode(kept) else { return }
        Store.settings.set(data, forKey: key)
    }

    /// The column's edge let go: true while the width is the panel's to keep,
    /// not the chat's.
    func keepsWidth() -> Bool {
        guard front else { return false }
        guard tab?.shy == false else { return true }
        width = browser.chatWidth
        kept?.width = Double(width)
        write()
        return true
    }

    // MARK: - its keys

    /// The keyboard is in its page.
    var focused: Bool {
        guard front, let page = tab?.builtPage else { return false }
        return (page.window?.firstResponder as? NSView)?.isDescendant(of: page) == true
    }

    /// The caret is in something its page lets you type in.
    var typing: Bool {
        guard focused, let tab else { return false }
        return tab.typing || tab.webKitOnly("Native editable input context", build: false)?.inputContext != nil
    }

    /// What is typed in the panel is its page's, not a key for the tab beside
    /// it. Nil for a key that isn't the panel's: the window's shortcuts.
    func take(_ event: NSEvent) -> Bool? {
        guard focused, let tab else { return nil }
        if browser.askKey(event, on: tab) || browser.autofillKey(event, on: tab) { return true }
        if PageSnippets.shared.call?.tab == tab.id, PageSnippets.shared.key(event, browser: browser) { return true }
        return event.modifierFlags.intersection([.command, .control, .option]).isEmpty ? false : nil
    }
}

/// The extensions' panels' look (ChromiumSidePanelColumn), round a site.
struct WebPanelColumn: View {
    let browser: Browser
    let tab: Tab
    let width: CGFloat
    @Environment(\.tabTitleSize) private var titleSize
    private static let inset: CGFloat = 4
    private static var button: ButtonSize { SideBar.row >= ButtonSize.regular.height + 8 ? .regular : .small }
    private static var pageCorner: CGFloat { Radius.surface - inset } // design: concentric with the column's own corner, the inset in

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: SideBar.markGap) {
                Mark(icon: tab.displayIcon, letter: tab.monogram, size: SideBar.mark)
                Text(tab.label)
                    .font(.system(size: titleSize, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    act("Back", "yab.back") { tab.back() }
                        .disabled(!tab.canGoBack)
                    act("Reload", "arrow.clockwise") { tab.reload() }
                    act("Open as Tab", "arrow.up.right") { browser.webPanel.openAsTab() }
                    act("Close", "xmark") { browser.webPanel.close() }
                }
            }
            .padding(.leading, (SideBar.row - SideBar.mark) / 2) // design: the mark's middle half a row in
            .padding(.trailing, (SideBar.row - Self.button.height) / 2) // design: the cross's middle half a row in
            .frame(height: SideBar.row)
            .padding([.horizontal, .top], Self.inset)
            Page(tab: tab, corner: Self.pageCorner, holding: browser.chatSizing, tracking: browser.chatSizing)
                .overlay(alignment: .topLeading) { PageSuggestions(browser: browser, tab: tab) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding([.horizontal, .bottom], Self.inset)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: Radius.surface, style: .continuous))
        .background { HUD.plate(Radius.surface, surface: .page) }
        .overlay(alignment: browser.chatLeads ? .trailing : .leading) {
            ChatEdge(browser: browser)
                .offset(x: browser.chatLeads ? Backdrop.inset : -Backdrop.inset)
        }
    }

    private func act(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Symbol(symbol, size: 13) }
            .buttonStyle(.yab(.quiet, Self.button, tint: Palette.ink, icon: .square))
            .focusable(false)
            .keyTip(title)
            .accessibilityLabel(title)
    }
}

/// What the panel's page asks, an alert or the camera, over the panel. Laid
/// over the whole window, in whose terms AskLayer places a card.
struct WebPanelAsks: View {
    let browser: Browser

    var body: some View {
        if browser.webPanel.front, let tab = browser.webPanel.tab {
            AskLayer(browser: browser, page: tab).ignoresSafeArea()
        }
    }
}
