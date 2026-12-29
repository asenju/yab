import Foundation
import SQLite3
import Testing
@testable import Fast

@Suite(.serialized)
struct CrossBrowserHistoryTests {
    private let stamp: Int64 = 13_437_573_600_000_000
    private let create = """
    CREATE TABLE urls(url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER, hidden INTEGER);
    """
    private let link = "https://github.com/example/yab/graphs/contributors"

    private func request(_ words: String, host: String? = nil, since: Double? = nil) -> CrossBrowserHistory.Request {
        .init(Diary.Filter(host: host, words: words), since: since)
    }

    @Test func lockedBrowserSupportsNewVisitsAndDeletesWithoutImport() throws {
        let fixture = ImportFixture()
        defer { fixture.remove() }
        let source = fixture.source(CrossBrowserHistory.codex)
        let db = try fixture.database("History", """
        PRAGMA locking_mode=EXCLUSIVE;
        \(create)
        INSERT INTO urls VALUES('\(link)', 'Contributors to example/yab', 1, \(stamp), 0);
        """)
        defer { sqlite3_close(db) }
        let file = fixture.root.appendingPathComponent("History")
        let original = try Data(contentsOf: file)
        for words in ["yab github contribution", "github yab contributors", "yab contrib", "graphs contributors"] {
            let found = CrossBrowserHistory.find(request(words), in: [source])
            #expect(found.map(\.url.absoluteString) == [link])
            #expect(found.first?.browser == "Codex")
        }
        #expect(try Data(contentsOf: file) == original)
        #expect(sqlite3_exec(db, "DELETE FROM urls", nil, nil, nil) == SQLITE_OK)
        #expect(CrossBrowserHistory.find(request("yab"), in: [source]).isEmpty)
        #expect(sqlite3_exec(db, "INSERT INTO urls VALUES('https://example.org/notes', 'Revised budget', 1, \(stamp), 0)", nil, nil, nil) == SQLITE_OK)
        #expect(CrossBrowserHistory.find(request("budget notes"), in: [source]).count == 1)
        #expect(CrossBrowserHistory.find(request("notes"), in: [source], canceled: { true }).isEmpty)
        #expect(!Chromium.known.contains { $0.name == "Codex" })
    }

    @Test func walProfilesFiltersAndPrivateAddresses() throws {
        let fixture = ImportFixture()
        defer { fixture.remove() }
        let chrome = fixture.source(try #require(Chromium.known.first { $0.name == "Chrome" }))
        let db = try fixture.database("Default/History", """
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        \(create)
        INSERT INTO urls VALUES('\(link)', 'Contributors', 1, \(stamp), 0),
            ('https://example.invalid/yab', 'Hidden', 1, \(stamp), 1),
            ('https://example.invalid/yab-empty', 'Never visited', 0, \(stamp), 0),
            ('https://example.invalid/login', 'Yab', 1, \(stamp), 0),
            ('https://user@example.invalid/yab', 'User', 1, \(stamp), 0),
            ('file:///tmp/yab', 'Local', 1, \(stamp), 0),
            ('https://other.invalid/yab', 'Another', 1, \(stamp - 2_000_000), 0);
        """)
        defer { sqlite3_close(db) }
        let other = try fixture.database("Profile 2/History", """
        \(create)
        INSERT INTO urls VALUES('\(link)?utm_source=fixture', 'Older', 2, \(stamp - 1_000_000), 0);
        """)
        defer { sqlite3_close(other) }
        let guest = try fixture.database("Guest Profile/History", """
        \(create)
        INSERT INTO urls VALUES('https://guest.invalid/yab', 'Guest', 1, \(stamp), 0);
        """)
        defer { sqlite3_close(guest) }
        let wal = fixture.root.appendingPathComponent("Default/History-wal")
        let before = try Data(contentsOf: wal)
        let all = CrossBrowserHistory.find(request("yab"), in: [chrome])
        #expect(all.map(\.title) == ["Contributors", "Another"])
        #expect(CrossBrowserHistory.find(request("yab", host: "github.com"), in: [chrome]).count == 1)
        #expect(CrossBrowserHistory.find(request("yab", host: "hub.com"), in: [chrome]).isEmpty)
        let since = Double(stamp) / 1_000_000 - 11_644_473_600 - 1
        #expect(CrossBrowserHistory.find(request("yab", since: since), in: [chrome]).count == 1)
        #expect(try Data(contentsOf: wal) == before)
    }

    @MainActor @Test func historyFieldUsesOptInAndKeepsOtherVisitsReadOnly() async throws {
        try #require(Store.testing)
        let fixture = ImportFixture()
        defer { fixture.remove() }
        let source = fixture.source(CrossBrowserHistory.codex)
        let db = try fixture.database("History", """
        \(create)
        INSERT INTO urls VALUES('\(link)', 'Contributors to example/yab', 1, \(stamp), 0);
        """)
        defer { sqlite3_close(db) }
        let settings = Store.settings
        let old = settings.object(forKey: OtherHistory.key)
        let previous = Chromium.standIns.withLock { sources in
            let saved = sources
            sources = [source]
            return saved
        }
        let browser = Browser(windowID: UUID())
        browser.history = History([])
        let privateWindow = Browser(windowID: UUID(), purpose: .privateOnly)
        let page = try #require(URL(string: link))
        defer {
            settings.set(old, forKey: OtherHistory.key)
            Chromium.standIns.withLock { $0 = previous }
            Diary.shared.forget(keys: [Diary.key(page)])
            for window in [browser, privateWindow] {
                window.close()
                window.letGo()
                window.dozing?.invalidate()
                window.stuck.timer?.invalidate()
                window.pressure?.cancel()
            }
        }
        func search(_ window: Browser, words: String) async throws -> [PlaceItem] {
            window.query.place = .history
            window.typed = words
            window.askHistory()
            let deadline = Date().addingTimeInterval(4)
            while !window.query.stock.ended && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try #require(window.query.stock.ended)
            await withCheckedContinuation { done in
                CrossBrowserHistory.queue.async { DispatchQueue.main.async { done.resume() } }
            }
            return window.placeItems
        }
        settings.set(["Codex": false], forKey: OtherHistory.key)
        #expect(try await search(browser, words: "yab github contribution").allSatisfy { !$0.externalVisit })
        settings.set(["Codex": true], forKey: OtherHistory.key)
        if OtherHistory.ownOnly {
            #expect(CrossBrowserHistory.sources.isEmpty)
            return
        }
        let rows = try await search(browser, words: "yab github contribution")
        let first = try #require(rows.first)
        #expect(first.externalVisit && first.tag == "Codex")
        #expect(!PlacePicks.takes(first))
        #expect(browser.placeActions(first).contains { $0.id == "open" })
        #expect(!browser.placeActions(first).contains { $0.id == "delete" })
        #expect(try await search(privateWindow, words: "yab github contribution").allSatisfy { !$0.externalVisit })
        settings.set(["Codex": false], forKey: OtherHistory.key)
        #expect(try await search(browser, words: "yab github contribution").allSatisfy { !$0.externalVisit })
        settings.set(["Codex": true], forKey: OtherHistory.key)
        Diary.shared.visit(page, title: "Contributors to example/yab", tab: UUID(), quiet: true)
        let again = try await search(browser, words: "contributors")
        let matching = again.filter { if case .visit(let url, _, _, _, _) = $0.what { return url == page }; return false }
        #expect(matching.count == 1)
        #expect(matching.first?.externalVisit == false)
    }
}
