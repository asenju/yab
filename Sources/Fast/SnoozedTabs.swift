import AppKit
import UserNotifications

// A tab snoozed: out of the row until a time, then back in its space by
// itself, at the head of today's tabs, asleep, with the blue dot of
// something not opened yet. In front, Yab says so in the corner; behind, the
// Mac says it, and a click goes to the tab.
//
// It leaves as a tab closed by hand does, so ⌘Z and ⇧⌘T bring it back, and
// then nothing is due any more; once it has come back by itself, Recently
// Closed forgets it, so there is never a second one.
//
// What is out is kept in one file. A tab whose time went by while Yab was
// closed, or the Mac asleep, comes back at the launch or the wake.

@MainActor
final class SnoozedTabs {
    static let shared = SnoozedTabs()

    struct Nap: Codable, Identifiable {
        var id = UUID()
        /// The tab as a session keeps one.
        let tab: Session.Entry
        let space: UUID
        /// The window it was in, nil for the first.
        let window: UUID?
        let until: Date

        var label: String {
            let name = tab.name ?? tab.title
            guard name.isEmpty else { return name.count > 60 ? name.prefix(59) + "…" : name }
            return URL(string: tab.url).map { Address.pretty($0) } ?? tab.url
        }
    }

    private(set) var naps: [Nap] = []
    /// Each one's line in Recently Closed, with the page's own history;
    /// gone with Yab, as Recently Closed is.
    private var ghosts: [UUID: Browser.Ghost] = [:]
    private var timer: Timer?
    private var started = false
    private static var file: URL { Store.file("snoozed.json") }

    init() {
        guard let data = Store.contents(of: Self.file) else { return }
        if let saved = try? JSONDecoder().decode([Nap].self, from: data) { naps = saved } else { Store.quarantine(Self.file) }
    }

    /// Once the launch is over, with the windows and their rows there.
    func start() {
        guard !started else { return }
        started = true
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SnoozedTabs.shared.wake() }
        }
        wake()
    }

    /// Mail's times (MailLater), and three hours from now while that is
    /// before the next of them.
    static func choices(now: Date = Date(), calendar: Calendar = .current) -> [(label: String, at: Date)] {
        var out = MailLater.snoozes(for: nil, meetings: [], now: now, calendar: calendar).compactMap { choice in
            choice.at.map { (label: choice.label == "Later today" ? "This Evening" : choice.label.capitalized, at: $0) }
        }
        let later = now.addingTimeInterval(3 * 3600)
        if calendar.isDate(later, inSameDayAs: now), out.allSatisfy({ later < $0.at }) {
            out.insert((label: "Later Today", at: later), at: 0)
        }
        return out
    }

    /// Save the return times before closing any of the tabs.
    func add(_ new: [Nap]) -> Bool {
        let updated = naps + new
        guard save(updated) else { return false }
        naps = updated
        schedule()
        return true
    }

    /// Match the newly closed tabs to Recently Closed, in row order.
    func remember(_ new: [Nap], closed: [Browser.Ghost]) {
        guard new.count == closed.count else { return }
        for (nap, ghost) in zip(new, closed) { ghosts[nap.id] = ghost }
    }

    /// ⌘Z, ⇧⌘T or the History menu brought these back: not due any more.
    func reopened(_ back: [Browser.Ghost]) {
        let ids = Set(back.map(\.id))
        drop(Set(naps.map(\.id).filter { id in ghosts[id].map { ids.contains($0.id) } ?? false }))
    }

    func drop(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        naps.removeAll { ids.contains($0.id) }
        for id in ids { ghosts[id] = nil }
        _ = save(naps)
        schedule()
    }

    /// Before its time, from the list, and in front. `given`: a test's
    /// browser, which is no window.
    func bringBack(_ id: UUID, in given: Browser? = nil) {
        guard let nap = naps.first(where: { $0.id == id }), let back = take(nap, in: given) else { return }
        drop([id])
        _ = BrowserWindows.shared.reveal(back.tab.id)
    }

    /// Every one whose time has come, back.
    func wake(now: Date = Date(), in given: Browser? = nil) {
        // The first put away ends up on top.
        var back: [(nap: Nap, browser: Browser, tab: Tab)] = []
        for nap in naps.filter({ $0.until <= now }).reversed() {
            guard let found = take(nap, in: given) else { continue }
            found.tab.chatDone = ChatBusy.Done(at: now, word: "Back from snooze")
            back.insert((nap, found.browser, found.tab), at: 0)
        }
        guard !back.isEmpty else { return schedule() }
        drop(Set(back.map(\.nap.id)))
        tell(back)
    }

    /// Nil with no window for it to be in.
    private func take(_ nap: Nap, in given: Browser?) -> (browser: Browser, tab: Tab)? {
        guard let browser = given ?? Self.home(of: nap), let url = URL(string: nap.tab.url) else { return nil }
        let ghost = ghosts[nap.id]
        if let ghost { for window in BrowserWindows.shared.browsers + [browser] { window.forgetGhost(ghost) } }
        return (browser, browser.unsnooze(nap.tab, at: url, in: nap.space, history: ghost?.history))
    }

    /// The window it was in, or the first if that has gone; another in
    /// front for one closed and kept out of sight (BrowserWindows.live).
    private static func home(of nap: Nap) -> Browser? {
        let windows = BrowserWindows.shared
        let open = windows.normalBrowsers.filter { !$0.blank }
        guard let own = open.first(where: { $0.windowID == nap.window }) ?? open.first else { return nil }
        let live = windows.live(own)
        return live.blank ? own : live
    }

    private func tell(_ back: [(nap: Nap, browser: Browser, tab: Tab)]) {
        let id = back[0].tab.id
        let several = back.count > 1 ? "\(back.count) snoozed tabs are back" : nil
        if NSApplication.shared.isActive {
            (BrowserWindows.shared.activeBrowser ?? back[0].browser).toaster.pop(
                several ?? "\u{201C}\(back[0].nap.label)\u{201D} is back", mark: "clock",
                undo: { _ = BrowserWindows.shared.reveal(id) }, act: "Show")
            return
        }
        guard AgentNotices.possible, !Store.testing else { return }
        let words = back.map(\.nap.label).joined(separator: "\n")
        let center = UNUserNotificationCenter.current()
        center.delegate = AgentNotices.shared
        Task {
            let system = MailNotifySystem()
            if await system.permission() == .unasked { await system.ask() }
            guard await system.permission() == .allowed else { return }
            let content = UNMutableNotificationContent()
            content.title = several ?? "Snoozed tab is back"
            content.body = words
            content.sound = .default
            content.userInfo = ["tab": id.uuidString]
            try? await center.add(UNNotificationRequest(identifier: "snooze.\(id.uuidString)", content: content, trigger: nil))
        }
    }

    private func save(_ entries: [Nap]) -> Bool {
        do {
            let data = try JSONEncoder().encode(entries)
            try FileManager.default.createDirectory(at: Store.folder, withIntermediateDirectories: true)
            try data.write(to: Self.file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// One timer, for the next one due. One that is due and still here had
    /// no window to be in: tried again in a minute.
    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard let next = naps.map(\.until).min() else { return }
        let now = Date()
        let timer = Timer(fire: next > now ? next : now.addingTimeInterval(60), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.wake() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

// MARK: - in a window

extension Browser {
    /// A web page of today's, yours and not at work: never a pin, a kept
    /// tab, a private one, an agent's or a call, nor any in a Blank Window.
    func canSnooze(_ tab: Tab) -> Bool {
        !blank && tab.pin == nil && !tab.kept && !tab.shy && !tab.bench && tab.agent == nil
            && !Browser.hosts(tab) && !Agents.shared.sealed(tab) && !tab.onCall && Session.address(of: tab) != nil
    }

    /// Closed as ⌘W closes them, a page holding something typed asked
    /// first, and due back at `until`.
    func snooze(_ group: [Tab], until: Date) {
        let going = group.filter(canSnooze)
        guard !going.isEmpty else { return }
        // Ask about unsaved edits without closing Chromium's pages yet.
        Leaving.each(going, closing: false) { [weak self] leave in
            guard leave, let self else { return }
            let still = self.tabs.filter { tab in !tab.gone && self.canSnooze(tab) && going.contains { $0 === tab } }
            let naps = still.compactMap { tab in
                self.sessionEntry(tab, id: tab.id).map {
                    SnoozedTabs.Nap(tab: $0, space: tab.homeSpace ?? self.spaceID, window: self.windowID, until: until)
                }
            }
            guard !still.isEmpty else { return }
            guard naps.count == still.count, SnoozedTabs.shared.add(naps) else {
                self.toaster.pop("Couldn’t save the snooze. Your tabs are still open.", mark: "clock")
                return
            }
            let known = Set(self.ghosts.map(\.id))
            self.close(still)
            // Half of a split goes a frame later: now, for its ghost.
            self.settleNow()
            let closed = self.ghosts.filter { !known.contains($0.id) }.sorted { $0.index < $1.index }
            SnoozedTabs.shared.remember(naps, closed: closed)
            self.toaster.pop((naps.count > 1 ? "\(naps.count) tabs back " : "Back ") + MailLater.said(until, now: Date()), mark: "clock", undo: { [weak self] in
                guard let self, let ghost = self.ghosts.last(where: { ghost in closed.contains { $0.id == ghost.id } }) else { return }
                self.reopen(from: ghost)
            })
        }
    }

    /// Back in its space, asleep, at the head of today's tabs. A space
    /// gone since, or spaces turned off: the first one.
    func unsnooze(_ entry: Session.Entry, at url: URL, in space: UUID, history: Any?) -> Tab {
        let home = prefs.usesSpaces && spaces.contains { $0.id == space } ? space : homeSpaceID
        let tab = Tab(later: Spaces.store(for: home), engine: entry.restoredEngine)
        prepare(tab)
        tab.restore(url: url, title: entry.title, history: history)
        tab.name = entry.name
        tab.customMark = entry.customMark
        tab.visits = entry.visits ?? 0
        tab.arrive(at: entry.depth)
        if home == spaceID {
            var row = tabs
            row.insert(tab, at: min(keptEnd, row.count))
            lay(row)
            writeSession(now: true)
        } else {
            var row = parked[home] ?? loadRow(home)
            row.tabs.insert(tab, at: row.tabs.lastIndex { $0.pin != nil || $0.kept }.map { $0 + 1 } ?? 0)
            parked[home] = row
            writeRow(row.tabs, active: row.active, space: home, pairs: row.pairs, now: true)
        }
        return tab
    }

    func forgetGhost(_ ghost: Ghost) {
        if ghosts.contains(where: { $0.id == ghost.id }) { keepGhosts(ghosts.filter { $0.id != ghost.id }) }
    }

    /// Snooze…: the times to pick from.
    func askSnooze(_ group: [Tab]) {
        let menu = NSMenu(title: "Snooze Tab")
        for choice in SnoozedTabs.choices() {
            menu.addItem(PageMenuItem("\(choice.label), \(MailLater.said(choice.at, now: Date()))") { [weak self] in
                self?.snooze(group, until: choice.at)
            })
        }
        showInMiddle(menu)
    }

    /// Snoozed Tabs…: each and when it is due, the soonest first.
    func showSnoozed() {
        let menu = NSMenu(title: "Snoozed Tabs")
        for nap in SnoozedTabs.shared.naps.sorted(by: { $0.until < $1.until }) {
            let item = NSMenuItem(title: "\(nap.label), \(MailLater.said(nap.until, now: Date()))", action: nil, keyEquivalent: "")
            let acts = NSMenu()
            acts.addItem(PageMenuItem("Bring Back Now") { SnoozedTabs.shared.bringBack(nap.id) })
            acts.addItem(PageMenuItem("Remove") { SnoozedTabs.shared.drop([nap.id]) })
            item.submenu = acts
            menu.addItem(item)
        }
        showInMiddle(menu)
    }

    /// The field is gone when it appears, as with MenuCommands.choose.
    private func showInMiddle(_ menu: NSMenu) {
        DispatchQueue.main.async { [self] in
            guard !menu.items.isEmpty, let window = MenuCommands.window(self), let view = window.contentView else { return }
            ActionMenu.show(menu, in: window, at: window.convertPoint(toScreen: NSPoint(x: view.bounds.midX, y: view.bounds.midY)))
        }
    }
}

// MARK: - in the command field

extension SnoozedTabs {
    /// Each time by name, "snooze tomorrow morning", and each tab that is
    /// out by its own.
    static func targets(_ operation: Command?, in browser: Browser) -> [MenuCommandTarget] {
        guard !browser.privateBrowsing else { return [] }
        var out: [MenuCommandTarget] = []
        if operation == nil || operation == .snoozeTab, browser.chosen.contains(where: browser.canSnooze) {
            out += choices().map { choice in
                MenuCommandTarget(id: "snoozeTab:" + choice.label, operation: .snoozeTab,
                                  title: "Snooze Until \(choice.label), \(MailLater.said(choice.at, now: Date()))",
                                  aliases: ["snooze until \(choice.label)".lowercased(), "snooze \(choice.label)".lowercased()], symbol: "clock") {
                    $0.snooze($0.chosen, until: choice.at)
                }
            }
        }
        if operation == nil || operation == .snoozedTabs {
            out += shared.naps.map { nap in
                MenuCommandTarget(id: "snoozedTabs:" + nap.id.uuidString, operation: .snoozedTabs,
                                  title: "Bring Back \(nap.label)", symbol: "clock", opens: true) { _ in shared.bringBack(nap.id) }
            }
        }
        return out
    }
}
