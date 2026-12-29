import AppKit
import YabCoreClient
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct TabActivityTests {
    @Test func cpuUsesElapsedTimeAndDoesNotMixProcesses() {
        var sampler = TabActivity.Sampler()
        func read(_ seconds: Double, _ now: Double, born: UInt64 = 42) -> Double? {
            sampler.update([7: .init(born: born, seconds: seconds)], now: now)[7]
        }
        #expect(read(1, 0) == nil)
        #expect(read(1.5, 2) == 25)
        #expect(read(1.9, 2.1) == 25)
        #expect(read(4, 4) == 125)
        #expect(read(9, 6, born: 43) == nil)
        #expect(read(8, 8, born: 43) == nil)
        #expect(read(9, 8, born: 43) == nil)
        _ = sampler.update([:], now: 10)
        #expect(read(10, 12, born: 43) == nil)
        #expect(read(21, 60, born: 43) == nil)
    }

    @Test func displaysByteCountsAsNumbers() {
        let large = TabActivity.Reading(cpu: 0, bytes: 1_740_000_000)
        #expect(large.value(.memory) == 1_740_000_000)
        #expect(large.text(.memory) == "1.74 GB")
        #expect(large.text(.cpu) == "0.0%")
        #expect(TabActivity.Reading(bytes: 396_000_000).text(.memory) == "396 MB")
        #expect(TabActivity.Reading().text(.memory) == "–")
    }

    @Test func completingSleepWhilePointingAtAnotherButtonDefersReordering() throws {
        let model = TabActivity()
        var finish: ((String) -> Void)?
        let a = TabActivity.Entry(id: .live(UUID()), name: "A", space: "Work", pid: 1, sleep: { finish = $0 })
        let b = TabActivity.Entry(id: .live(UUID()), name: "B", space: "Work", pid: 2)
        model.publish([a, b], readings: [1: .init(bytes: 200), 2: .init(bytes: 100)])
        model.sleep(a) { model.refresh([]) }
        model.hovering = b.id
        let done = try #require(finish)
        done("asleep")
        #expect(model.groups.map { $0.entries[0].name } == ["A", "B"])
        #expect(model.slept.contains(a.id))
        model.hovering = nil
        model.refresh([])
        #expect(model.groups.isEmpty && model.slept.isEmpty)
    }

    @Test func groupedReadingsSortFilterAndKeepSleepersLast() throws {
        let model = TabActivity()
        func entry(_ name: String, _ space: String, _ pid: Int32?, _ status: String? = nil) -> TabActivity.Entry {
            .init(id: .live(UUID()), name: name, space: space, status: status, pid: pid)
        }
        let a = entry("Methods", "Lab", 1), b = entry("Appendix", "Work", 1)
        let c = entry("Maps", "Travel", 2), d = entry("Saved", "Lab", nil, "Asleep")
        let e = entry("New", "Work", nil)
        model.publish([a, b, c, d, e], readings: [
            1: .init(cpu: 5, bytes: 500), 2: .init(cpu: 50, bytes: 100)
        ])
        #expect(model.groups.count == 4)
        #expect(model.groups.compactMap(\.reading.bytes) == [500, 100])
        #expect(model.groups.first?.entries.map(\.name) == ["Methods", "Appendix"])
        model.sort(by: .cpu)
        #expect(model.groups.map { $0.entries[0].name } == ["Maps", "Methods", "New", "Saved"])
        model.sort(by: .cpu)
        #expect(model.groups.map { $0.entries[0].name } == ["Methods", "Maps", "New", "Saved"])
        for filter in ["appendix", " LAB "] {
            model.filter = filter
            let first = try #require(model.groups.first)
            #expect(first.entries.count == 2)
            #expect(first.reading.bytes == 500)
        }
        model.filter = "missing"
        #expect(model.groups.isEmpty)
    }
}

extension TabActivityTests {
    @Test func inventoryIncludesUnopenedAndParkedSpacesWithoutLoadingPages() throws {
        let id = UUID(), browser = Browser(windowID: id)
        let other = Browser(windowID: UUID()), concealed = Browser(windowID: UUID(), purpose: .privateOnly)
        let parked = Space(id: UUID(), name: "Parked", icon: "house", ownSignIns: false)
        let disk = Space(id: UUID(), name: "On disk", icon: "house", ownSignIns: false)
        let was = browser.prefs.usesSpaces
        defer {
            browser.prefs.usesSpaces = was
            for window in [browser, other, concealed] {
                for page in window.everyTab { page.close() }
                window.letGo()
                if let key = window.windowID {
                    for suffix in ["", "-\(disk.id.uuidString)", "-\(parked.id.uuidString)"] {
                        try? FileManager.default.removeItem(at: Store.file("session-window-\(key.uuidString)\(suffix).json"))
                    }
                }
            }
        }
        browser.prefs.usesSpaces = true
        browser.spaces = [browser.space, parked, disk]
        func resting(_ title: String, shy: Bool = false, bench: Bool = false) -> Tab {
            let tab = Tab(shy: shy, bench: bench)
            tab.restore(url: URL(string: "https://local.example.test/\(title)")!, title: title)
            return tab
        }
        let first = resting("First"), second = resting("Background")
        browser.lay([first, resting("Hidden", shy: true), resting("Agent", bench: true)])
        browser.parked[parked.id] = Parked(tabs: [second], active: second.id)
        other.lay([resting("SecondWindow")])
        concealed.lay([resting("PrivateWindow")])
        Session.write(now: true, space: disk.id, window: id,
                      .init(tabs: [.init(url: "https://example.test/saved", title: "Stored")], active: 0))
        let model = TabActivity()
        for _ in 0..<2 {
            model.refresh([browser, other, concealed])
            #expect(Set(model.groups.flatMap(\.entries).map(\.name)) == ["First", "Background", "SecondWindow", "Stored"])
            #expect(model.groups.flatMap(\.entries).allSatisfy { $0.status == "Asleep" && $0.sleep == nil })
            #expect(model.count == 4)
            #expect(browser.parked[disk.id] == nil)
            #expect(first.builtPage == nil && second.builtPage == nil)
            #expect(browser.spaceID == Space.firstID)
        }
        #expect(!Command.tabActivity.available(in: concealed))
        browser.parked[disk.id] = Parked(tabs: [], active: nil)
        model.refresh([browser])
        #expect(model.count == 2)
    }

    @Test func rendererReadingsAndManualSleepRespectTheOriginalDocument() async throws {
        let id = UUID(), browser = Browser(windowID: id)
        let space = Space(id: UUID(), name: "Elsewhere", icon: "house", ownSignIns: false)
        browser.spaces = [browser.space, space]
        defer {
            for page in browser.everyTab { page.close() }
            browser.letGo()
            for suffix in ["", "-\(space.id.uuidString)"] {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString)\(suffix).json"))
            }
        }
        let tab = browser.open(URL(string: "data:text/html,<title>Activity</title><p>Sample</p>")!, foreground: true)
        let front = browser.open(URL(string: "about:blank#here")!, foreground: true)
        for _ in 0..<200 where tab.loading || tab.builtPage?.contentProcess == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        let model = TabActivity()
        func entry(_ target: Tab) throws -> TabActivity.Entry {
            try #require(model.groups.flatMap(\.entries).first { $0.id == .live(target.id) })
        }
        model.refresh([browser])
        let old = try entry(tab)
        let pid = try #require(old.pid)
        #expect(try entry(front).status == "Current")
        #expect(try entry(front).sleep == nil)
        let initial = try #require(model.groups.first { $0.id == .process(pid) })
        #expect((initial.reading.bytes ?? 0) > 0)
        #expect(initial.reading.cpu == nil)
        let web = try #require(tab.builtPage)
        try await Task.sleep(for: .milliseconds(1050))
        _ = try await web.run("window.__yabForms = {unsaved(){return false}}; true", in: .yab, gesture: false)
        model.refresh([browser])
        let next = try #require(model.groups.first { $0.id == .process(pid) })
        #expect(next.reading.cpu != nil)
        print("ACTIVITY_SAMPLE bytes=\(next.reading.bytes ?? 0) cpu=\(next.reading.cpu ?? -1)")
        tab.draft = true
        model.refresh([browser])
        #expect(try entry(tab).status == "Draft")
        #expect(try entry(tab).sleep == nil)
        tab.draft = false
        let peek = Tab()
        peek.draft = true
        tab.peek = peek
        model.refresh([browser])
        #expect(try entry(tab).status == "In use")
        #expect(try entry(tab).sleep == nil)
        let earlier = try #require(old.sleep)
        let refused = await withCheckedContinuation { reply in earlier { reply.resume(returning: $0) } }
        #expect(refused != "asleep" && !tab.asleep && peek.draft)
        tab.peek = nil
        peek.close()
        tab.guest = "test"
        model.refresh([browser])
        #expect(try entry(tab).status == "In use")
        #expect(try entry(tab).sleep == nil)
        tab.guest = nil
        tab.pretendCall(true)
        model.refresh([browser])
        #expect(try entry(tab).status == "On a call")
        #expect(try entry(tab).sleep == nil)
        tab.pretendCall(false)
        tab.noisy = true
        model.refresh([browser])
        #expect(try entry(tab).sleep == nil)
        tab.noisy = false
        tab.heardAt = nil
        browser.lay([front])
        browser.parked[space.id] = Parked(tabs: [tab], active: tab.id)
        let stale = try #require(old.sleep)
        let moved = await withCheckedContinuation { reply in stale { reply.resume(returning: $0) } }
        #expect(moved == "page changed" && !tab.asleep)
        model.refresh([browser])
        let parked = try entry(tab)
        #expect(parked.space == "Elsewhere")
        let request = try #require(parked.sleep)
        _ = try await web.run("window.__yabForms = {unsaved(){return true}}; true", in: .yab, gesture: false)
        let held = await withCheckedContinuation { reply in request { reply.resume(returning: $0) } }
        #expect(held == "holding something typed or picked" && !tab.asleep)
        _ = try await web.run("window.__yabForms = {unsaved(){return false}}; true", in: .yab, gesture: false)
        let changed = await withCheckedContinuation { reply in
            request { reply.resume(returning: $0) }
            tab.draft = true
        }
        #expect(changed != "asleep" && !tab.asleep)
        tab.draft = false
        model.sleep(parked) { model.refresh([browser]) }
        for _ in 0..<200 where !model.pending.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(model.pending.isEmpty && tab.asleep && tab.builtPage == nil)
        #expect(browser.activeID == front.id && browser.spaceHolding(tab) == space.id)
        #expect(try entry(tab).status == "Asleep")
        #expect(try entry(tab).pid == nil)
    }
}

extension TabActivityTests {
    /// Use the test process as the reported renderer. No engine is started.
    @Test func chromiumGroupsSharedRenderersAcrossSpacesAndDropsDiscardedPIDs() throws {
        let browser = Browser(windowID: UUID())
        let space = Space(id: UUID(), name: "Second", icon: "house", ownSignIns: false)
        browser.spaces = [browser.space, space]
        let factory = PageEngineFactory(kinds: [.chromium]) { tab, _ in ChromiumPage(tab: tab) }
        let here = Tab(engine: .chromium, factory: factory), there = Tab(engine: .chromium, factory: factory)
        let hidden = Tab(shy: true, engine: .chromium, factory: factory)
        let tabs = [here, there, hidden]
        defer {
            for tab in tabs {
                ChromiumProcess.shared.detach(tab.id.uuidString)
                tab.close()
            }
            browser.letGo()
        }
        for tab in tabs {
            let page = try #require(tab.prepareChromiumPageForAdoption(profile: "local-test"))
            ChromiumProcess.shared.attach(page, id: tab.id.uuidString)
            tab.setAddressOptimistically(URL(string: "https://local.example.test/\(tab.id)")!)
            page.receive(YabCoreEvent(name: "page.state", params: ["rendererPID": .number(Double(getpid()))]))
            try #require(page.contentProcess == getpid())
        }
        browser.lay([here, hidden])
        browser.parked[space.id] = Parked(tabs: [there], active: there.id)
        let model = TabActivity()
        model.refresh([browser])
        #expect(model.count == 2 && model.groups.count == 1)
        let shared = try #require(model.groups.first)
        #expect(shared.shared && shared.entries.map(\.id) == [.live(here.id), .live(there.id)])
        #expect((shared.reading.bytes ?? 0) > 0)
        (there.builtPage as? ChromiumPage)?.receiveSleep(["discarded": .bool(true)])
        model.refresh([browser])
        let current = try #require(model.groups.first)
        #expect(current.shared && current.entries.map(\.id) == [.live(here.id)])
        #expect(model.groups.compactMap(\.reading.bytes).count == 1)
        #expect(model.groups.last?.reading.bytes == nil)
    }
}
