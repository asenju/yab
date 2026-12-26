import AppKit
import Testing
@testable import Fast

@MainActor
struct ChromiumPeekInputTests {
    private final class Listener: PageEvents {
        var actions: [PageAction] = []
        func page(_ page: any PageHandle, navigation event: PageNavigationEvent) { }
        func page(_ page: any PageHandle, decide action: PageAction,
                  reply: @escaping @MainActor (PagePolicy) -> Void) {
            actions.append(action)
            reply(.cancel)
        }
        func page(_ page: any PageHandle, decide response: PageDocumentResponse,
                  reply: @escaping @MainActor (PagePolicy) -> Void) { reply(.cancel) }
    }

    @Test func foregroundDispositionDoesNotInventShiftForNativeLinkPresses() throws {
        _ = NSApplication.shared
        let tab = Tab(shy: true), page = ChromiumPage(tab: tab), listener = Listener()
        page.events = listener
        defer { page.retire(call: false, pictureInPicture: false); tab.close() }
        let url = URL(string: "https://www.ithome.com/0/123/456.htm")!
        for flags: NSEvent.ModifierFlags in [[], .option, .shift, .command, [.command, .shift], [.option, .shift]] {
            for foreground in [false, true] {
                page.lastPress = (flags, 0, ProcessInfo.processInfo.systemUptime)
                page.receiveOpenLink(["url": .string(url.absoluteString), "foreground": .bool(foreground), "gesture": .bool(true)])
                let action = try #require(listener.actions.last)
                #expect(action.modifierFlags == flags)
                #expect(action.kind == .linkActivated)
                #expect(Browser.shouldPeek(url, from: nil, pinned: false, flags: action.modifierFlags,
                                           button: action.buttonNumber, peekClick: .option) == (flags == .option))
                #expect(Browser.shouldPeek(url, from: nil, pinned: false, flags: action.modifierFlags,
                                           button: action.buttonNumber, peekClick: .shift) == (flags == .shift))
            }
        }
        #expect(listener.actions.count == 12)
    }

    @Test func aLinkWithoutARecentPressRetainsTheDispositionFallback() throws {
        _ = NSApplication.shared
        let tab = Tab(shy: true), page = ChromiumPage(tab: tab), listener = Listener()
        page.events = listener
        defer { page.retire(call: false, pictureInPicture: false); tab.close() }
        for stale in [false, true] {
            page.lastPress = stale ? (.option, 0, ProcessInfo.processInfo.systemUptime - 3) : nil
            for foreground in [false, true] {
                page.receiveOpenLink(["url": .string("https://example.com/article"), "foreground": .bool(foreground)])
                let flags = try #require(listener.actions.last).modifierFlags
                #expect(flags == (foreground ? [.command, .shift] : [.command]))
            }
        }
    }

    /// #1245: DevTools' "Open in new tab" is a tab of the window's; the
    /// frontend's own page never goes there.
    @Test func devToolsOpensItsLinksAsTabsOfTheWindow() throws {
        _ = NSApplication.shared
        let window = UUID(), browser = Browser(windowID: window), events = ChromiumDevEvents()
        let tab = Tab(shy: true), page = ChromiumPage(tab: tab)
        events.browser = browser
        page.events = events
        page.isDevToolsFrontend = true
        defer {
            page.retire(call: false, pictureInPicture: false); tab.close()
            for tab in browser.tabs { tab.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString).json"))
        }
        let before = browser.tabs.count
        page.receiveOpenLink(["url": .string("http://127.0.0.1:9/image.png"), "foreground": .bool(true), "gesture": .bool(true)])
        #expect(browser.tabs.count == before + 1)
        #expect(browser.tabs.last?.address?.absoluteString == "http://127.0.0.1:9/image.png")
        #expect(tab.address?.host() != "127.0.0.1")
        page.receiveOpenLink(["url": .string("devtools://devtools/bundled/x.html"), "foreground": .bool(true)])
        #expect(browser.tabs.count == before + 1)
    }
}
