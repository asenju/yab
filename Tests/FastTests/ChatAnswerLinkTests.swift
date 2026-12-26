import AppKit
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct ChatAnswerLinkTests {
    /// #367: a site in an answer is a tab of the window the chat is in, never
    /// handed to macOS; what isn't a site still is.
    @Test func aSiteInAnAnswerOpensAsATab() throws {
        _ = NSApplication.shared
        let window = UUID(), browser = Browser(windowID: window)
        defer {
            for tab in browser.tabs { tab.close() }
            browser.letGo()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString).json"))
        }
        let before = Set(browser.tabs.map(\.id))
        #expect(browser.openFromAnswer(try #require(URL(string: "http://127.0.0.1:9/answer"))))
        let made = browser.tabs.filter { !before.contains($0.id) }
        #expect(made.count == 1)
        #expect((made.first?.pending ?? made.first?.address)?.path == "/answer")
        #expect(browser.activeID == made.first?.id)
        #expect(!browser.openFromAnswer(try #require(URL(string: "mailto:a@example.test"))))
        #expect(browser.tabs.count == before.count + 1)
    }
}
