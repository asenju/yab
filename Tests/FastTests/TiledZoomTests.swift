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
}
