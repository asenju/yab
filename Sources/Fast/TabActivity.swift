import AppKit
import Observation

/// A snapshot of the tabs in normal windows. Holding a row must never keep
/// the tab, a renderer or a window alive, or build a page just to inspect it.
@MainActor @Observable
final class TabActivity {
    enum Column { case cpu, memory }

    struct Entry: Identifiable {
        enum ID: Hashable {
            case live(UUID)
            case stored(UUID?, UUID, Int)
        }
        let id: ID
        let name: String
        let space: String
        var status: String?
        var pid: Int32?
        var icon: NSImage?
        var host: String?
        var sleep: ((@escaping (String) -> Void) -> Void)?
    }

    struct Reading {
        var cpu: Double?
        var bytes: UInt64?
        var shared = false

        func value(_ column: Column) -> Double? {
            column == .cpu ? cpu : bytes.map { Double($0) }
        }

        func text(_ column: Column) -> String {
            guard let value = value(column) else { return "–" }
            if column == .cpu { return String(format: "%.1f%%", value) }
            if value >= 1e9 { return String(format: "%.2f GB", value / 1e9) }
            return String(format: "%.0f MB", value / 1e6)
        }
    }

    struct Group: Identifiable {
        enum ID: Hashable {
            case process(Int32)
            case single(Entry.ID)
        }
        let id: ID
        let reading: Reading
        var entries: [Entry]
        var shared: Bool { entries.count > 1 || reading.shared }
        var asleep: Bool { entries.first?.status == "Asleep" }
    }

    /// 100% is one core. The first sample, a reused process number, and
    /// gaps in the census have no usable baseline.
    struct Sampler {
        struct Counter {
            let born: UInt64
            let seconds: Double
        }
        private var previous: [Int32: Counter] = [:]
        private var recent: [Int32: Double] = [:]
        private var last: TimeInterval = 0

        mutating func update(_ values: [Int32: Counter], now: TimeInterval) -> [Int32: Double] {
            // Completing a Sleep can refresh the inventory just after a
            // timer tick. Don't amplify a few milliseconds into a CPU spike.
            if now > last, now - last < 1 {
                previous = previous.filter { pid, old in values[pid]?.born == old.born }
                return recent.filter { previous[$0.key] != nil }
            }
            var result: [Int32: Double] = [:]
            defer { previous = values; recent = result; last = now }
            // Don't present an average across a long pause as recent use.
            guard now > last, now - last <= 6 else { return [:] }
            for (pid, counter) in values {
                guard let old = previous[pid], counter.born == old.born, counter.seconds >= old.seconds else { continue }
                result[pid] = 100 * (counter.seconds - old.seconds) / (now - last)
            }
            return result
        }
    }

    var filter = ""
    private(set) var column: Column = .memory
    private(set) var descending = true
    private(set) var count = 0
    private(set) var spaceCount = 0
    private(set) var pending: Set<Entry.ID> = []
    private(set) var slept: Set<Entry.ID> = []
    private(set) var message: String?
    private var rows: [Group] = []
    @ObservationIgnored private var sampler = Sampler()
    @ObservationIgnored private var unopened: [UUID?: [UUID: [(url: URL, title: String)]]] = [:]
    @ObservationIgnored var hovering: Entry.ID?

    var query: String { filter.trimmingCharacters(in: .whitespacesAndNewlines) }

    func sort(by next: Column) {
        descending = column != next || !descending
        column = next
    }

    var groups: [Group] {
        let words = query
        return rows.filter { group in
            words.isEmpty || group.entries.contains {
                $0.name.localizedCaseInsensitiveContains(words) || $0.space.localizedCaseInsensitiveContains(words)
                    || $0.host?.localizedCaseInsensitiveContains(words) == true
            }
        }.sorted { a, b in
            if a.asleep != b.asleep { return !a.asleep }
            let lhs = a.reading.value(column), rhs = b.reading.value(column)
            guard let lhs, let rhs else { return lhs != nil }
            return descending ? lhs > rhs : lhs < rhs
        }
    }

    func publish(_ entries: [Entry], readings: [Int32: Reading]) {
        var indices: [Int32: Int] = [:]
        var next: [Group] = []
        for entry in entries {
            if let pid = entry.pid {
                if let index = indices[pid] {
                    next[index].entries.append(entry)
                } else {
                    indices[pid] = next.count
                    next.append(Group(id: .process(pid), reading: readings[pid] ?? Reading(), entries: [entry]))
                }
            } else {
                next.append(Group(id: .single(entry.id), reading: Reading(), entries: [entry]))
            }
        }
        count = entries.count
        spaceCount = Set(entries.map(\.space)).count
        rows = next
    }

    func refresh(_ browsers: [Browser]) {
        var entries: [Entry] = []
        var seen = Set<ObjectIdentifier>()
        var saved: [UUID?: [UUID: [(url: URL, title: String)]]] = [:]
        var spaces = Set<UUID>()
        for browser in browsers where browser.windowPurpose == .normal {
            let owner = browser.windowID
            var names = Dictionary(browser.spaces.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            names[Space.mailID] = Space.mail.name
            names[Space.pinsID] = "All spaces"
            func append(_ tabs: [Tab], in space: UUID) {
                for tab in tabs where Self.included(tab) && seen.insert(ObjectIdentifier(tab)).inserted {
                    if space != Space.pinsID { spaces.insert(space) }
                    let name = tab.everywhere == nil ? names[space] ?? browser.space.name : "All spaces"
                    entries.append(Self.entry(for: tab, owner: browser, space: space, name: name))
                }
            }
            append(browser.tabs, in: browser.spaceID)
            for (space, parked) in browser.parked where space != browser.spaceID {
                append(parked.tabs, in: space)
            }
            // Once per unopened row, never instantiate its tabs or switch spaces.
            guard browser.spacesShown, !browser.blank else { continue }
            for space in browser.spaces where space.id != browser.spaceID && browser.parked[space.id] == nil {
                let pages = unopened[owner]?[space.id] ?? browser.pages(in: space.id)
                saved[owner, default: [:]][space.id] = pages
                if !pages.isEmpty { spaces.insert(space.id) }
                for (index, page) in pages.enumerated() {
                    entries.append(Entry(id: .stored(browser.windowID, space.id, index),
                                         name: page.title.isEmpty ? Address.shown(page.url) : page.title,
                                         space: space.name, status: "Asleep", host: page.url.host()))
                }
            }
        }
        unopened = saved

        let counts = entries.compactMap(\.pid).reduce(into: [Int32: Int]()) { $0[$1, default: 0] += 1 }
        var readings: [Int32: Reading] = [:]
        var counters: [Int32: Sampler.Counter] = [:]
        for process in PageProcesses.census() ?? [] {
            let pid = process.pid
            guard let members = counts[pid], let birth = PageProcessLife.started(pid) else { continue }
            if let seconds = Browser.cpuTime(pid), PageProcessLife.started(pid) == birth {
                counters[pid] = .init(born: birth, seconds: seconds)
            }
            readings[pid] = Reading(bytes: process.footprint, shared: (process.views?.count ?? 0) > members)
        }
        let cpu = sampler.update(counters, now: AwakeClock.now)
        // Keep sampling while the pointer is on an action, but don't move
        // another tab into its place, even when a prior Sleep finishes.
        guard hovering == nil else { return }
        slept.removeAll()
        for (pid, percent) in cpu { readings[pid]?.cpu = percent }
        publish(entries, readings: readings)
        if !spaces.isEmpty { spaceCount = spaces.count }
    }

    private static func included(_ tab: Tab) -> Bool {
        !tab.shy && !tab.gone && !tab.isBlank && !Switcher.agents(tab)
    }

    private static func protection(_ tab: Tab, in browser: Browser) -> String? {
        if tab.asleep { return "Asleep" }
        if browser.onScreen(tab.id) { return tab.id == browser.activeID ? "Current" : "Visible" }
        if tab.onCall { return "On a call" }
        if tab.draft { return "Draft" }
        if tab.worker != nil || tab.peek?.asleep == false { return "In use" }
        if tab.deaf != nil { return "Unresponsive" }
        if tab.loading { return "Loading" }
        if let page = tab.builtPage, page.captureStatus.screen != .none { return "Sharing" }
        switch browser.awake(because: tab, waiving: Browser.byHand) {
        case nil: return nil
        case "on a call": return "On a call"
        case "playing sound", "played sound a moment ago": return "Audio"
        case "downloading": return "Downloading"
        case "answering": return "Answering"
        case "no page", "page activity unavailable": return "Unavailable"
        default: return "In use"
        }
    }

    private static func entry(for tab: Tab, owner: Browser, space: UUID, name: String) -> Entry {
        let page = tab.builtPage
        var result = Entry(id: .live(tab.id), name: tab.label, space: name,
                           status: protection(tab, in: owner), pid: tab.asleep ? nil : page?.contentProcess,
                           icon: tab.displayIcon, host: tab.address?.host())
        guard result.status == nil, let page else { return result }
        let revision = tab.engineNavigationRevision, url = tab.address, visits = tab.visits
        // Recheck the exact document before each asynchronous sleep step.
        // A changed ranking, tab switch or move must never redirect a click.
        let valid = { [weak tab, weak owner, weak page] in
            guard let tab, let owner, let page, included(tab), owner.spaceHolding(tab) == space,
                  tab.builtPage === page, tab.address == url, tab.engineNavigationRevision == revision,
                  tab.visits == visits, !owner.onScreen(tab.id), !tab.draft, !tab.onCall, tab.deaf == nil,
                  tab.worker == nil, tab.peek?.asleep != false, !tab.loading,
                  page.captureStatus.screen == .none else { return false }
            return true
        }
        result.sleep = { [weak owner, weak tab] done in
            guard let owner, let tab, valid() else { done("page changed"); return }
            owner.sleep(tab, waiving: Browser.byHand, byHand: true, reason: .manual, stillRequested: valid, done: done)
        }
        return result
    }

    func sleep(_ entry: Entry, refresh: @escaping () -> Void) {
        guard let action = entry.sleep, !slept.contains(entry.id), pending.insert(entry.id).inserted else { return }
        if hovering == entry.id { hovering = nil }
        message = nil
        let id = entry.id, name = entry.name
        action { [weak self] reason in
            guard let self else { return }
            self.pending.remove(id)
            switch reason {
            case "asleep":
                self.slept.insert(id)
                self.message = "\(name) is asleep."
            case "holding something typed or picked": self.message = "Kept awake because the page has unsaved changes."
            case "page changed": self.message = "The tab changed. Check it again."
            case "not answering": self.message = "The page didn’t respond, so Yab kept it awake."
            default: self.message = "Yab couldn’t put this tab to sleep."
            }
            refresh()
        }
    }
}
