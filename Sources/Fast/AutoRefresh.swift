import AppKit
import SwiftUI

// Auto Refresh: a tab that loads its page again every so many minutes until
// it is turned off. A queue, a dashboard, a page of results.
//
// It never takes anything from the person. While there is something typed and
// not sent, a video or a song playing, a call, or a click or a key a moment
// ago, the load waits and comes once that is over. A tab asleep stays asleep.
// A page that came of a sent form is not loaded again, which would send the
// form again.
//
// It is no visit either: History and the diary count the page once, when it
// was opened. It goes on until turned off, the tab is closed or Yab quits.

@MainActor
final class AutoRefresh: ObservableObject {
    static let shared = AutoRefresh()
    /// In minutes.
    static let intervals = [1, 5, 15, 30]

    private struct Turn {
        weak var tab: Tab?
        var last: Date
        /// The page being loaded again, until that load has ended.
        var reloading: URL?
        /// When the page was asked whether it can go.
        var asked: Date?
    }

    /// The tabs that refresh, and how often.
    @Published private(set) var minutes: [Tab.ID: Int] = [:]
    private var turns: [Tab.ID: Turn] = [:]
    private var clock: Timer?

    /// Zero turns it off.
    func set(_ every: Int, for tab: Tab) {
        guard every > 0 else { stop(tab.id); return }
        minutes[tab.id] = every
        turns[tab.id] = Turn(tab: tab, last: Date())
        guard clock == nil else { return }
        clock = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        clock?.tolerance = 1
    }

    private func stop(_ id: Tab.ID) {
        minutes[id] = nil
        turns[id] = nil
        guard turns.isEmpty else { return }
        clock?.invalidate()
        clock = nil
    }

    func tick(now: Date = Date()) {
        for (id, turn) in turns {
            guard let tab = turn.tab, !tab.gone else { stop(id); continue }
            if turn.reloading != nil, !tab.loading, now.timeIntervalSince(turn.last) > 5 { turns[id]?.reloading = nil }
            // Woken, it has a page as fresh as any.
            if tab.asleep { turns[id]?.last = now; continue }
            // The person's own reload, or going elsewhere, starts the wait again.
            let last = max(turn.last, tab.loadStarted)
            if Self.due(last, every: minutes[id] ?? 0, now: now), !Self.busy(tab) { ask(tab) }
        }
    }

    nonisolated static func due(_ last: Date, every minutes: Int, now: Date) -> Bool {
        minutes > 0 && now.timeIntervalSince(last) >= Double(minutes) * 60
    }

    /// What Yab already knows of that a load would cut short.
    static func busy(_ tab: Tab) -> Bool {
        if tab.loading || tab.draft || tab.noisy || tab.onCall || tab.reader { return true }
        if tab.floating || tab.pictureInPicture || tab.documentPiP.showing || tab.chatBusy != nil { return true }
        guard let input = tab.builtPage?.lastInput else { return false }
        // The caret stays in a box long after the last key, and some pages
        // put it there themselves: it only makes the wait longer.
        return ProcessInfo.processInfo.systemUptime - input < (tab.typing ? 60 : 10)
    }

    /// The page is asked for the rest: something playing without sound, and
    /// what stands typed in its forms.
    private func ask(_ tab: Tab) {
        let id = tab.id
        // One that never came has nothing to lose.
        if tab.failure != nil { reload(tab); return }
        guard let page = tab.builtPage else { return }
        // A page with a dialog up answers nothing until it is closed.
        if let asked = turns[id]?.asked, Date().timeIntervalSince(asked) < 10 { return }
        turns[id]?.asked = Date()
        // Only what the person touched can hold something of theirs.
        let touched = page.lastInput.map { ProcessInfo.processInfo.systemUptime - $0 < Date().timeIntervalSince(tab.loadStarted) } ?? false
        let script = touched ? "(\(Self.playing)) || (\(Self.held))" : Self.playing
        page.run(script, in: .yab, gesture: false) { [weak self, weak tab] answer in
            let value = try? answer.get()
            guard let self, let tab else { return }
            self.turns[id]?.asked = nil
            guard value as? Bool != true else { return }
            tab.unsaved(within: Browser.pageAnswer) { [weak self, weak tab] typed in
                guard let self, let tab, typed == false, self.turns[id] != nil,
                      tab.builtPage === page, !Self.busy(tab) else { return }
                self.reload(tab)
            }
        }
    }

    /// Not a silent loop that is only the page's decoration.
    static let playing = """
    Array.from(document.querySelectorAll('video,audio')).some(function (m) {
      return !m.paused && !m.ended && !(m.muted && (m.loop || m.autoplay));
    })
    """

    /// What forms.js does not count: a file or a date picked, and what is
    /// typed in a frame. Another site's frame can't be read, so the caret in
    /// it is enough.
    static let held = #"""
    (function () {
      function edited(root) {
        return Array.from(root.querySelectorAll('input,textarea')).some(function (el) {
          if (el.type === 'file') return el.files.length > 0;
          if (/^(date|time|datetime-local|month|week)$/.test(el.type)) return !!el.form && el.value !== el.defaultValue;
          if (el.type === 'password') return el.value !== el.defaultValue;
          return root !== document && /^(text|textarea|email|url|tel|number)$/.test(el.type)
            && el.value.trim() !== '' && el.value !== el.defaultValue;
        });
      }
      if (edited(document)) return true;
      var at = document.activeElement;
      if (at && /^I?FRAME$/.test(at.tagName)) return true;
      return Array.from(document.querySelectorAll('iframe,frame')).some(function (el) {
        var doc = null;
        try { doc = el.contentDocument; } catch (e) {}
        if (!doc || !doc.body) return false;
        return ((doc.designMode === 'on' || doc.body.isContentEditable) && (doc.body.innerText || '').trim() !== '') || edited(doc);
      });
    })()
    """#

    private func reload(_ tab: Tab) {
        // Chromium asks about sending a form again before any navigation
        // starts, so `resends` never hears of it.
        if let posted = tab.posted, posted == tab.address { stop(tab.id); return }
        began(tab)
        tab.notePlace()
        tab.reload()
    }

    func began(_ tab: Tab) {
        guard let url = tab.address else { return }
        turns[tab.id]?.last = Date()
        turns[tab.id]?.reloading = url
        // The diary takes it for the same arrival (DiaryPage.fresh).
        DiaryPage.noted[tab.id] = (url, Date())
    }

    /// Whether `url` coming in is this tab loading its own page again, which
    /// is no visit. A page it was sent on to is one.
    func reloading(_ tab: Tab, to url: URL?) -> Bool {
        url != nil && turns[tab.id]?.reloading == url
    }

    /// Its own load asking "Leave this page?": the page stays, nobody is
    /// asked, and the wait starts again.
    func stays(_ tab: Tab) -> Bool {
        guard turns[tab.id]?.reloading != nil else { return false }
        turns[tab.id]?.reloading = nil
        return true
    }

    /// Whether loading the page again would send a form again. Then it is
    /// turned off instead.
    func resends(_ action: PageAction, in tab: Tab?) -> Bool {
        guard let tab, turns[tab.id]?.reloading != nil, [.reload, .formResubmitted].contains(action.kind),
              (action.request.httpMethod ?? "GET").uppercased() != "GET" else { return false }
        stop(tab.id)
        return true
    }
}

/// On a tab that refreshes, before its name.
struct RefreshMark: View {
    let tab: Tab
    let tint: Color
    @ObservedObject private var refresh = AutoRefresh.shared

    var body: some View {
        if let every = refresh.minutes[tab.id] {
            Symbol("arrow.clockwise", size: 9)
                .foregroundStyle(tint.opacity(0.7))
                .accessibilityLabel("Refresh " + ClipBar.words(every))
        }
    }
}

/// In the View menu.
struct AutoRefreshMenu: View {
    @ObservedObject var browser: Browser
    @ObservedObject private var refresh = AutoRefresh.shared

    var body: some View {
        Menu("Auto Refresh") {
            Picker("Auto Refresh", selection: Binding(
                get: { browser.active.flatMap { refresh.minutes[$0.id] } ?? 0 },
                set: { every in if let tab = browser.active { refresh.set(every, for: tab) } }
            )) {
                ForEach([0] + AutoRefresh.intervals, id: \.self) { Text(ClipBar.words($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .disabled(!browser.menuCan(.autoRefresh))
    }
}

extension Browser {
    var canAutoRefresh: Bool {
        guard let tab = active, !tab.isBlank, !tab.bench else { return false }
        return ["http", "https", "file"].contains(tab.address?.scheme?.lowercased() ?? "")
    }

    var autoRefreshes: Bool { active.map { AutoRefresh.shared.minutes[$0.id] != nil } ?? false }

    /// How often, picked from a list over the page.
    func chooseAutoRefresh() {
        guard canAutoRefresh, let tab = active else { return }
        let menu = NSMenu(title: "Auto Refresh")
        for every in [0] + AutoRefresh.intervals {
            let item = PageMenuItem(ClipBar.words(every)) { [weak tab] in
                if let tab { AutoRefresh.shared.set(every, for: tab) }
            }
            item.state = every == AutoRefresh.shared.minutes[tab.id] ?? 0 ? .on : .off
            menu.addItem(item)
        }
        ActionMenu.show(menu, over: tab, in: self)
    }
}
