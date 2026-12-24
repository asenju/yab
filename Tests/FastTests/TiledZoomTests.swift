import AppKit
import Testing
import WebKit
@testable import Fast

@MainActor @Suite(.serialized)
struct TiledZoomTests {
    init() throws {
        try #require(Store.testing && Store.world != nil && Store.settings !== UserDefaults.standard)
        _ = NSApplication.shared
    }

    private func tab(at host: String) -> Tab {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let tab = Tab(configuration: configuration, engine: .webKit, factory: .webKitOnly)
        tab.restore(url: URL(string: "https://\(host)/page")!, title: "Zoom")
        return tab
    }

    @Test func fourCopiesKeepSeparateZoomThroughCommitAndReset() {
        let host = "tiled-" + UUID().uuidString.lowercased() + ".test"
        let key = "zoom." + host
        Store.settings.set(1.25, forKey: key)
        let tabs = (0..<4).map { _ in tab(at: host) }
        defer {
            for tab in tabs { tab.close() }
            Store.settings.removeObject(forKey: key)
        }

        for tab in tabs { tab.setTiledZoom(true) }
        #expect(tabs.allSatisfy { $0.builtPage == nil })
        tabs[0].stepZoom(increasing: true)
        tabs[1].stepZoom(increasing: false)
        tabs[2].magnify(to: 1.5)
        tabs[3].resetZoom()

        let expected: [CGFloat] = [1.35, 1.15, 1.5, CGFloat(PageAppearance.defaultZoom())]
        for (tab, value) in zip(tabs, expected) {
            tab.setTiledZoom(true)
            tab.applyRememberedZoom()
            #expect(abs(tab.page.pageZoom - value) < 0.004)
            #expect(abs(tab.zoom - value) < 0.004)
        }
        #expect(Store.settings.double(forKey: key) == 1.25)
    }

    @Test func untileResumesTheCurrentSitesSavedZoomAndNormalPersistence() {
        let host = "untiled-" + UUID().uuidString.lowercased() + ".test"
        let other = "other-" + host
        let first = tab(at: host), second = tab(at: other)
        defer {
            first.close()
            second.close()
            for site in [host, other] { Store.settings.removeObject(forKey: "zoom." + site) }
        }

        first.magnify(to: 1.5)
        first.setTiledZoom(true)
        first.magnify(to: 0.8)
        second.magnify(to: 1.25)
        first.restore(url: URL(string: "https://\(other)/next")!, title: "Next")
        first.applyRememberedZoom()
        #expect(abs(first.page.pageZoom - 0.8) < 0.004)
        #expect(second.page.pageZoom == 1.25)
        #expect(Store.settings.double(forKey: "zoom." + host) == 1.5)

        first.setTiledZoom(false)
        #expect(first.page.pageZoom == 1.25)
        first.magnify(to: 1.75)
        #expect(Store.settings.double(forKey: "zoom." + other) == 1.75)
        first.resetZoom()
        #expect(Store.settings.object(forKey: "zoom." + other) == nil)
    }

    /// Chromium draws every tab of a site at one zoom. Tiles of one site ask
    /// it for the same, whatever their own, and are drawn at the rest.
    @Test func chromiumTilesOfOneSiteLeaveItsZoomAlone() throws {
        let host = "chromium-tiled-" + UUID().uuidString.lowercased() + ".test"
        let key = "zoom." + host
        Store.settings.set(1.25, forKey: key)
        let factory = PageEngineFactory(kinds: [.chromium]) { tab, _ in ChromiumPage(tab: tab, profile: "fixture-profile") }
        let tabs = (0..<3).map { _ in
            let tab = Tab(engine: .chromium, factory: factory)
            tab.restore(url: URL(string: "https://\(host)/page")!, title: "Zoom")
            return tab
        }
        defer {
            for tab in tabs { tab.close() }
            Store.settings.removeObject(forKey: key)
        }
        let pages = try tabs.map { try #require($0.page as? ChromiumPage) }
        #expect(pages.allSatisfy { $0.sharedZoom == 1.25 && $0.ownZoom == 1 })

        for tab in tabs.prefix(2) { tab.setTiledZoom(true) }
        tabs[0].magnify(to: 1.5)
        tabs[1].magnify(to: 1)
        #expect(tabs.map(\.zoom) == [1.5, 1, 1.25])
        #expect(pages.allSatisfy { $0.sharedZoom == 1.25 })
        #expect(pages.map(\.ownZoom) == [1.2, 0.8, 1])

        // The site zoomed in the ordinary tab: that tab's zoom is the site's,
        // and the tiles stay as they are.
        tabs[2].magnify(to: 2)
        for tab in tabs.prefix(2) { tab.siteZoomed(to: 2, in: "fixture-profile") }
        #expect(tabs.map(\.zoom) == [1.5, 1, 2])
        #expect(pages.allSatisfy { $0.sharedZoom == 2 })
        #expect(pages.map(\.ownZoom) == [0.75, 0.5, 1])

        // Out of the tiles, a tab is at its site's zoom, and follows it.
        tabs[0].setTiledZoom(false)
        #expect(tabs[0].zoom == 2 && pages[0].sharedZoom == 2 && pages[0].ownZoom == 1)
        tabs[0].siteZoomed(to: 1.1, in: "another-profile")
        #expect(tabs[0].zoom == 2)
        tabs[0].siteZoomed(to: 1.1, in: "fixture-profile")
        #expect(tabs[0].zoom == 1.1 && pages[0].sharedZoom == 1.1)
    }
}
