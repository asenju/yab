import AppKit
import Testing
@testable import Fast

@MainActor @Suite(.serialized, .spacesListAlone)
struct SnoozedTabsTests {
    /// A window of `count` tabs asleep, the first in front.
    private func window(_ count: Int, _ body: (Browser, [Tab]) throws -> Void) rethrows {
        _ = NSApplication.shared
        let window = UUID()
        let browser = Browser(windowID: window)
        let tabs = (0..<count).map { n -> Tab in
            let tab = Tab(later: .nonPersistent())
            browser.prepare(tab)
            tab.restore(url: URL(string: "http://127.0.0.1:9/\(n)")!, title: "Page \(n)")
            return tab
        }
        let naps = SnoozedTabs.shared
        naps.drop(Set(naps.naps.map(\.id)))
        defer {
            naps.drop(Set(naps.naps.map(\.id)))
            browser.dismiss()
            for tab in browser.tabs { tab.close() }
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(window.uuidString).space")
        }
        browser.lay(tabs)
        browser.activeID = tabs[0].id
        try body(browser, tabs)
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func labels(_ day: Int, _ hour: Int) -> [String] {
        // December 21, 2026 is a Monday.
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: 30))!
        let choices = SnoozedTabs.choices(now: now, calendar: calendar)
        #expect(choices.allSatisfy { $0.at > now })
        return choices.map(\.label)
    }

    @Test func theTimesFitTheHourAndTheDay() {
        #expect(labels(21, 10) == ["Later Today", "This Evening", "Tomorrow Morning", "This Weekend", "Next Week"])
        // Three hours on is past six: the evening alone.
        #expect(labels(21, 16) == ["This Evening", "Tomorrow Morning", "This Weekend", "Next Week"])
        #expect(labels(21, 19) == ["Later Today", "Tomorrow Morning", "This Weekend", "Next Week"])
        #expect(labels(21, 22) == ["Tomorrow Morning", "This Weekend", "Next Week"])
        #expect(labels(26, 10) == ["Later Today", "This Evening", "Tomorrow Morning", "Next Week"])
    }

    @Test func aTabGoesAndComesBackOnTimeAsleep() throws {
        try window(3) { browser, tabs in
            let until = Date().addingTimeInterval(3600)
            tabs[2].name = "Mine"
            browser.snooze([tabs[2]], until: until)
            #expect(browser.tabs.map(\.id) == [tabs[0].id, tabs[1].id])
            #expect(browser.ghosts.count == 1)

            SnoozedTabs.shared.wake(now: until.addingTimeInterval(-1), in: browser)
            #expect(browser.tabs.count == 2)

            SnoozedTabs.shared.wake(now: until, in: browser)
            let back = try #require(browser.tabs.first)
            #expect(browser.tabs.count == 3)
            #expect(back.address == URL(string: "http://127.0.0.1:9/2"))
            #expect(back.name == "Mine" && back.asleep && back.chatDone?.word == "Back from snooze")
            #expect(browser.activeID == tabs[0].id)
            #expect(SnoozedTabs.shared.naps.isEmpty)
            // ⇧⌘T has no second one to give.
            #expect(browser.ghosts.isEmpty)
        }
    }

    @Test func severalComeBackInTheirOrder() {
        window(4) { browser, tabs in
            let until = Date().addingTimeInterval(3600)
            browser.snooze([tabs[1], tabs[2]], until: until)
            #expect(SnoozedTabs.shared.naps.count == 2)
            SnoozedTabs.shared.wake(now: until, in: browser)
            #expect(browser.tabs.map(\.title) == ["Page 1", "Page 2", "Page 0", "Page 3"])
            #expect(browser.ghosts.isEmpty)
        }
    }

    @Test func undoLeavesNothingDue() {
        window(4) { browser, tabs in
            let until = Date().addingTimeInterval(3600)
            browser.snooze([tabs[1]], until: until)
            browser.toaster.undo?()
            #expect(browser.tabs.count == 4)
            #expect(SnoozedTabs.shared.naps.isEmpty)

            // The same for two at once, from Recently Closed.
            browser.snooze([tabs[2], tabs[3]], until: until)
            #expect(SnoozedTabs.shared.naps.count == 2)
            if let ghost = browser.ghosts.last { browser.reopen(from: ghost) }
            #expect(browser.tabs.count == 4)
            SnoozedTabs.shared.wake(now: until, in: browser)
            #expect(browser.tabs.count == 4)
        }
    }

    @Test func pinnedKeptPrivateAndAgentTabsStay() {
        window(3) { browser, tabs in
            let shy = Tab(shy: true), bench = Tab(bench: true)
            for tab in [shy, bench] { tab.restore(url: URL(string: "http://127.0.0.1:9/x")!, title: "X") }
            tabs[1].pin = "P"
            #expect(browser.canSnooze(tabs[0]) && browser.canSnooze(tabs[2]))
            #expect(!browser.canSnooze(tabs[1]) && !browser.canSnooze(shy) && !browser.canSnooze(bench))
            #expect(!browser.canSnooze(Tab(later: .nonPersistent())))
            browser.lay([tabs[0], shy, tabs[2]])
            browser.snooze([shy], until: Date().addingTimeInterval(3600))
            #expect(SnoozedTabs.shared.naps.isEmpty && browser.tabs.contains { $0 === shy })
            tabs[1].pin = nil
        }
    }

    /// A directory in place of the file makes an atomic write fail even as root.
    private func withBlockedSave(_ body: () throws -> Void) throws {
        let files = FileManager.default
        let file = Store.file("snoozed.json")
        let saved = Store.file(UUID().uuidString)
        let exists = files.fileExists(atPath: file.path)
        if exists { try files.moveItem(at: file, to: saved) }
        defer { if exists { try? files.moveItem(at: saved, to: file) } }
        try files.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: file) }
        try body()
    }

    @Test func aFailedSaveLeavesTheTabsOpen() throws {
        try window(3) { browser, tabs in
            try withBlockedSave {
                browser.snooze([tabs[1], tabs[2]], until: Date().addingTimeInterval(3600))
                #expect(browser.tabs.map(\.id) == tabs.map(\.id))
                #expect(browser.ghosts.isEmpty)
                #expect(SnoozedTabs.shared.naps.isEmpty)
                #expect(browser.toaster.undo == nil)
                #expect(!browser.toaster.words.contains("back "))
            }
            #expect(SnoozedTabs().naps.isEmpty)
        }
    }

    @Test func aFailedRemovalKeepsTheSnoozeUntilItCanBeSaved() throws {
        try window(3) { browser, tabs in
            let until = Date().addingTimeInterval(3600)
            browser.snooze([tabs[1]], until: until)
            let snoozed = SnoozedTabs.shared
            let id = try #require(snoozed.naps.first?.id)
            try withBlockedSave {
                browser.toaster.undo?()
                #expect(browser.tabs.count == 2 && browser.ghosts.count == 1)
                #expect(browser.toaster.shown && browser.toaster.mark == "exclamationmark.triangle")
                browser.toaster.dismiss()
                #expect(!snoozed.drop([id], reportingTo: browser))
                #expect(browser.toaster.shown && browser.toaster.mark == "exclamationmark.triangle")
                #expect(snoozed.naps.map(\.id) == [id])
                snoozed.bringBack(id, in: browser)
                snoozed.wake(now: until, in: browser)
                #expect(browser.tabs.count == 2 && browser.ghosts.count == 1)
                #expect(snoozed.naps.map(\.id) == [id])
            }
            #expect(SnoozedTabs().naps.map(\.id) == [id])
            snoozed.wake(now: until, in: browser)
            #expect(browser.tabs.count == 3 && browser.ghosts.isEmpty)
            #expect(SnoozedTabs().naps.isEmpty)
        }
    }

    @Test func aFailedWindowUndoCanBeRetriedBeforeEarlierEdits() throws {
        try window(3) { browser, tabs in
            var earlierUndone = false
            browser.did { earlierUndone = true }
            browser.snooze([tabs[1]], until: Date().addingTimeInterval(3600))
            browser.toaster.dismiss()
            let id = try #require(SnoozedTabs.shared.naps.first?.id)
            try withBlockedSave {
                #expect(browser.undoWindow())
                #expect(browser.toaster.shown && browser.toaster.mark == "exclamationmark.triangle")
                browser.toaster.dismiss()
                SnoozedTabs.shared.bringBack(id, in: browser)
                #expect(browser.toaster.shown && browser.toaster.mark == "exclamationmark.triangle")
                browser.toaster.dismiss()
                #expect(browser.tabs.count == 2 && browser.ghosts.count == 1)
            }
            #expect(browser.undoWindow())
            #expect(!earlierUndone)
            #expect(browser.tabs.count == 3 && browser.ghosts.isEmpty)
            #expect(SnoozedTabs().naps.isEmpty)
            #expect(browser.undoWindow())
            #expect(earlierUndone)
        }
    }

    @Test func theyOutliveAQuit() throws {
        try window(3) { browser, tabs in
            let until = Date().addingTimeInterval(3600)
            browser.snooze([tabs[1]], until: until)
            // Another launch: the file alone, the time gone by meanwhile.
            let next = SnoozedTabs()
            #expect(next.naps.map(\.label) == ["Page 1"])
            #expect(next.naps.first?.space == browser.spaceID)
            next.wake(now: until.addingTimeInterval(60), in: browser)
            #expect(browser.tabs.first?.title == "Page 1")
            #expect(SnoozedTabs().naps.isEmpty)
        }
    }

    @Test func itComesBackToItsOwnSpace() {
        window(2) { browser, tabs in
            let spaces = browser.prefs.usesSpaces
            browser.prefs.usesSpaces = true
            defer { browser.prefs.usesSpaces = spaces }
            let other = Space(id: UUID(), name: "Other", icon: "📁", ownSignIns: false)
            browser.spaces.append(other)
            let there = Tab(later: .nonPersistent())
            there.restore(url: URL(string: "http://127.0.0.1:9/there")!, title: "There")
            browser.parked[other.id] = Parked(tabs: [there], active: there.id)
            defer {
                browser.parked[other.id] = nil
                for file in (try? FileManager.default.contentsOfDirectory(at: Store.folder, includingPropertiesForKeys: nil)) ?? []
                where file.lastPathComponent.contains(other.id.uuidString) { try? FileManager.default.removeItem(at: file) }
            }
            guard let entry = browser.sessionEntry(tabs[1], id: tabs[1].id) else { Issue.record("no entry"); return }
            let nap = SnoozedTabs.Nap(tab: entry, space: other.id, window: browser.windowID, until: Date().addingTimeInterval(3600))
            #expect(SnoozedTabs.shared.add([nap]))
            SnoozedTabs.shared.wake(now: nap.until, in: browser)
            #expect(browser.tabs.count == 2)
            #expect(browser.parked[other.id]?.tabs.map(\.title) == ["Page 1", "There"])
        }
    }

    /// With spaces off no other space is ever on screen: it would be lost.
    @Test func withSpacesOffItComesBackWhereItIsSeen() {
        window(2) { browser, tabs in
            let spaces = browser.prefs.usesSpaces
            defer { browser.prefs.usesSpaces = spaces }
            let other = Space(id: UUID(), name: "Other", icon: "📁", ownSignIns: false)
            browser.spaces.append(other)
            browser.prefs.usesSpaces = false
            guard let entry = browser.sessionEntry(tabs[1], id: tabs[1].id) else { Issue.record("no entry"); return }
            let nap = SnoozedTabs.Nap(tab: entry, space: other.id, window: browser.windowID, until: Date().addingTimeInterval(3600))
            #expect(SnoozedTabs.shared.add([nap]))
            SnoozedTabs.shared.wake(now: nap.until, in: browser)
            #expect(browser.parked[other.id] == nil)
            #expect(browser.tabs.count == 3 || browser.parked[browser.homeSpaceID]?.tabs.count == 1)
        }
    }

    @Test func bringBackAndRemoveFromTheList() {
        window(3) { browser, tabs in
            browser.snooze([tabs[1], tabs[2]], until: Date().addingTimeInterval(3600))
            let naps = SnoozedTabs.shared.naps
            #expect(naps.count == 2)
            SnoozedTabs.shared.bringBack(naps[0].id, in: browser)
            #expect(browser.tabs.map(\.title) == ["Page 1", "Page 0"])
            SnoozedTabs.shared.drop([naps[1].id])
            #expect(SnoozedTabs.shared.naps.isEmpty)
            // Only dropped: Recently Closed still has it.
            #expect(browser.ghosts.map(\.title) == ["Page 2"])
        }
    }

    @Test func theCommandsAreFoundAboveHistory() {
        window(3) { browser, tabs in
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
            #expect(!Command.snoozedTabs.available(in: browser))
            browser.snooze([tabs[2]], until: Date().addingTimeInterval(3600))
            for (command, alias) in [(Command.snoozeTab, "snooze"), (.snoozedTabs, "show snoozed tabs")] {
                #expect(command.available(in: browser))
                let url = URL(string: "https://history.test/\(command.rawValue)")!
                browser.history = History([Visit(url: url.absoluteString, key: Address.pretty(url),
                    title: command.title, count: 200, last: Date(), typed: 100)])
                browser.openFresh()
                for words in [command.title, alias] {
                    browser.replaceTyped(words)
                    #expect(browser.offers.first?.kind == .command(command))
                    let merged = SearchSuggestions.merge([
                        Suggestion(key: words + " browser", title: "", url: nil, kind: .suggested)
                    ], into: browser.offers, lead: browser.query.lead)
                    #expect(merged.list.first?.kind == .command(command))
                }
                browser.dismiss()
            }
            let times = SnoozedTabs.targets(.snoozeTab, in: browser)
            #expect(times.contains { $0.matchesExactly("snooze until tomorrow morning") })
            #expect(SnoozedTabs.targets(.snoozedTabs, in: browser).map(\.title) == ["Bring Back Page 2"])
        }
    }
}
