import Foundation
import Testing
import WebKit
@testable import Fast

@MainActor
struct ReadingGuideTests {
    private func settle(_ guide: ReadingGuide) async throws {
        for _ in 0..<250 {
            if !guide.busy && !guide.thinking { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Reading guide did not finish")
    }

    @Test func sidebarActionsUseTheSameWebKitDocumentAndClearOnClose() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let tab = Tab(bench: true, configuration: config, engine: .webKit)
        defer { tab.close() }
        let page = tab.page
        page.frame = CGRect(x: 0, y: 0, width: 640, height: 380)
        let html = """
        <article><h1>Faster trips</h1>
        <p>We argue that the city should run more buses along the busiest routes.</p>
        <p>The transit agency found that the change reduced waiting time by 28%.</p>
        <p>On this route, the <em>headway</em> fell as more buses came into service.</p>
        <p>However, the study lasted only one summer.</p>
        <p>Critics argue that additional buses would make congestion worse.</p></article>
        """
        _ = try await page.call("document.body.innerHTML = html", arguments: ["html": html], in: .yab)
        let guide = ReadingGuide(tab: tab, analyze: { _ in nil }, explain: { term, context in
            #expect(term == "headway" && context.contains("more buses came"))
            return "The time between two buses got shorter."
        })
        guide.start { Issue.record("Unexpected navigation") }
        try await settle(guide)
        let snapshot = try #require(guide.snapshot)
        #expect(snapshot.count > 0)
        #expect(guide.detail == .none && !guide.thinking && guide.seconds == 30 && !guide.evidence)
        guide.choose(90)
        try await settle(guide)
        guide.choose(300)
        try await settle(guide)
        #expect(guide.seconds == 300)
        guide.setEvidence(true)
        try await settle(guide)
        #expect(try await page.run("CSS.highlights.get('yab-guide-number').size", in: .yab) as? Int == 1)
        guide.step(1)
        try await settle(guide)
        #expect(guide.snapshot?.index == 0)
        guide.showMap()
        try await settle(guide)
        #expect(guide.detail == .map && guide.inference == nil)
        let objection = try #require(guide.snapshot?.map.counter)
        guide.jump(objection)
        try await settle(guide)
        #expect(try await page.run("CSS.highlights.get('yab-guide-focus').size", in: .yab) as? Int == 1)
        guide.dismissDetail()
        _ = try await page.run("getSelection().selectAllChildren(document.querySelector('em'))", in: .yab)
        guide.explainSelection()
        try await settle(guide)
        #expect(guide.explanation == "The time between two buses got shorter.")
        guide.stop()
        #expect(guide.detail == .none && guide.explanation == nil)
        #expect(try await page.run("CSS.highlights.size", in: .yab) as? Int == 0)
    }

    @Test func emptyShortReadKeepsLongerDurationsAndRevalidatesModelResults() async throws {
        let tab = Tab(bench: true)
        defer { tab.close() }
        var valid = true
        let guide = ReadingGuide(tab: tab, request: { message, reply in
            if message["action"] as? String == "selection" {
                return reply(["term": "buses", "context": "There should be more buses."])
            }
            if !valid { return reply(nil) }
            let count = message["seconds"] as? Int == 30 ? 0 : 1
            reply(["count": count, "index": -1, "words": count * 130,
                   "map": ["evidence": []], "samples": []])
        }, explain: { _, _ in "Old page" })
        guide.start {}
        #expect(guide.snapshot?.count == 0 && guide.failure == nil)
        guide.choose(90)
        #expect(guide.snapshot?.count == 1)
        guide.explainSelection()
        valid = false
        try await settle(guide)
        #expect(guide.explanation == nil && guide.failure != nil)
        guide.stop()
    }

    @Test func noAutomaticInferenceOrStaleResultAfterClosing() async throws {
        let tab = Tab(bench: true)
        defer { tab.close() }
        let quote = ["id": "s1", "text": "There should be more buses."]
        let snapshot: [String: Any] = ["count": 1, "index": -1, "words": 5,
            "map": ["thesis": quote, "evidence": []] as [String: Any], "samples": [quote]]
        var messages = [String]()
        var receive: (@MainActor (Any?) -> Void)?
        let guide = ReadingGuide(tab: tab, request: { message, reply in
            let action = message["action"] as? String ?? ""
            messages.append(action)
            if action == "selection" { receive = reply } else { reply(snapshot) }
        }, analyze: { _ in Issue.record("Unrequested inference"); return nil },
           explain: { _, _ in Issue.record("Stale selection"); return nil })
        guide.start {}
        guide.choose(90)
        guide.setEvidence(true)
        #expect(messages == ["start", "time", "evidence"])
        guide.explainSelection()
        guide.stop()
        receive?(["term": "buses", "context": "There should be more buses."])
        #expect(guide.selection == nil && guide.detail == .none)
        #expect(messages.suffix(2) == ["selection", "stop"])
    }
}
