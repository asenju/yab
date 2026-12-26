import Testing
import YabCoreClient
@testable import Fast

/// #1259: the helper holds a hidden tab's load until it is answered, and
/// nothing answered for Yab's own, so each waited out ten seconds.
struct ChromiumHiddenTabsTests {
    private func event(_ name: String, tab: String, _ more: [String: JSONValue] = [:]) -> YabCoreEvent {
        YabCoreEvent(name: name, params: more.merging(["tab": .string(tab)]) { a, _ in a })
    }

    @Test func aHiddenTabsLoadIsAllowedAtOnce() {
        var hidden = ChromiumHiddenTabs()
        hidden.insert("7")
        let asked = event("page.action", tab: "7", ["request": .string("token"), "url": .string("chrome://extensions/")])
        let heard = hidden.take(asked)
        #expect(heard)
        #expect(ChromiumHiddenTabs.reply(to: asked) == ["tab": .string("7"), "request": .string("token"), "allow": .bool(true)])
        let state = event("page.state", tab: "7")
        let kept = hidden.take(state)
        #expect(kept)
        #expect(ChromiumHiddenTabs.reply(to: state) == nil)
    }

    /// A page adopted a moment later still has its own questions kept for it.
    @Test func anUnknownTabIsNotAnsweredFor() {
        var hidden = ChromiumHiddenTabs()
        hidden.insert("7")
        let heard = hidden.take(event("page.action", tab: "8", ["request": .string("token")]))
        #expect(!heard)
    }

    @Test func aClosedTabIsForgotten() {
        var hidden = ChromiumHiddenTabs()
        hidden.insert("7")
        let closed = hidden.take(event("tab.closed", tab: "7"))
        let after = hidden.take(event("page.action", tab: "7", ["request": .string("token")]))
        #expect(closed && !after)
    }
}
