import AppKit
import Testing
import SyncKit
@testable import Fast

/// A page on this Mac pinned, a start page of your own, comes back after a
/// relaunch and after its window closes, as a web page's pin does
/// (feedback #214).
@MainActor
@Suite(.serialized)
struct SessionFilePinTests {
    @Test func aPinnedFileComesBack() {
        let id = UUID(), browser = Browser(windowID: id)
        defer {
            for tab in browser.tabs + browser.parkedTabs { tab.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }
        let file = URL(fileURLWithPath: "/Users/someone/Start/index.html")
        let pin = Tab(), page = Tab()
        browser.prepare(pin)
        browser.prepare(page)
        pin.restore(url: file, title: "Start")
        pin.pin = "S"
        page.restore(url: URL(string: "https://example.com/")!, title: "Example")
        browser.lay([pin, page])
        browser.activeID = page.id
        browser.writeSession(now: true)
        let ids = [pin.id, page.id]
        for tab in [pin, page] { tab.close() }
        browser.lay([])
        let row = browser.loadRow(Space.firstID)
        defer { for tab in row.tabs { tab.close() } }
        #expect(row.tabs.map(\.id) == ids)
        #expect(row.tabs.first?.pending == file)
        #expect(row.tabs.first?.pin == "S")
    }

    @Test func onlyPagesAreWritten() {
        #expect(Session.writes(URL(fileURLWithPath: "/tmp/a.html")))
        #expect(Session.writes(URL(string: "https://example.com")!))
        #expect(!Session.writes(URL(string: "about:blank")!))
        #expect(!Session.writes(URL(string: "data:text/html,hi")!))
    }

    @Test func keptFileSurvivesBlankSyncBeforeFirstWake() throws {
        SyncShapes.register()
        let space = Space.firstID, id = UUID().uuidString
        let file = "file:///tmp/Research%20notes.html#papers"
        let web = "https://example.org/"
        func row(_ url: String, home: String, kept: Bool = true) -> Session.Shape {
            Session.Shape(tabs: [Session.Entry(url: url, title: "Notes", kept: kept,
                                               id: id, home: home, homeTitle: "Notes")], active: 0)
        }
        func incoming(_ url: String, home: String = file, kept: Bool = true, here: Session.Shape) throws -> Session.Entry {
            let fields = SyncShapes.rows([space: row(url, home: home, kept: kept)], orders: [:]).tabs
            let records = fields.map { SyncKit.Record(collection: SyncShapes.tab, id: $0.key, fields: $0.value.filter { !$0.value.isNull }) }
            let result = SyncShapes.row(space, tabs: records, folders: [], pairs: [], here: here)
            return try #require(result.tabs.first)
        }
        let local = row(file, home: file)
        let entry = try incoming("about:blank", here: local)
        let tab = Tab()
        defer { tab.close() }
        tab.restore(url: try #require(URL(string: entry.url)), title: entry.title)
        #expect(tab.pending?.absoluteString == file)
        #expect(entry.home == file && entry.id == id)
        #expect(try incoming(web, here: local).url == web)
        #expect(try incoming("about:blank", home: web, here: row(web, home: web)).url == "about:blank")
        #expect(try incoming("about:blank", here: row(web, home: file)).url == "about:blank")
        #expect(try incoming("about:blank", kept: false, here: local).url == "about:blank")
        #expect(try incoming("about:blank", here: Session.Shape(tabs: [], front: nil)).url == "about:blank")
    }
}
