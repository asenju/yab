import Foundation
import Testing
import WebKit
@testable import Fast

@MainActor
struct ReadingGuidePageTests {
    // No window, network or persistent data. Run every request through the same
    // isolated world and argument bridge as the sidebar.
    private func page(_ html: String) async throws -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 320), configuration: config)
        _ = try await web.callAsyncJavaScript("""
        document.body.innerHTML = html;
        window.original = document.body.innerHTML;
        window.marked = kind => Array.from(CSS.highlights.get('yab-guide-' + kind) || [], bounds => {
            const range = document.createRange();
            range.setStart(bounds.startContainer, bounds.startOffset);
            range.setEnd(bounds.endContainer, bounds.endOffset);
            return range.toString();
        });
        window.select = selector => {
            const range = document.createRange();
            range.selectNodeContents(document.querySelector(selector));
            getSelection().removeAllRanges();
            getSelection().addRange(range);
        };
        """, arguments: ["html": html], contentWorld: Web.world)
        return web
    }

    private func run(_ web: WKWebView, _ script: String) async throws -> Any? {
        try await web.callAsyncJavaScript(script, contentWorld: Web.world)
    }

    private func ask(_ web: WKWebView, _ action: String, token: String = "first",
                     seconds: Int = 30, evidence: Bool = false, delta: Int = 1, id: String = "") async throws -> [String: Any]? {
        let request: [String: Any] = ["action": action, "token": token, "seconds": seconds,
                                      "evidence": evidence, "delta": delta, "id": id]
        return try await web.callAsyncJavaScript(Reader.guide, arguments: ["request": request],
                                                  contentWorld: Web.world) as? [String: Any]
    }

    private let article = """
    <article><h1>Shade for bus riders</h1>
    <p>On Tuesday, the planning board met in its usual room at city hall.</p>
    <p>We argue that the city should plant <em>shade trees</em> at every bus stop.</p>
    <p>The city's <a href="https://doi.org/10.1000/example">original <b>study</b></a> found that riders reported 32.5% fewer heat complaints.</p>
    <p>The recommendation assumes that the test stops represent the whole network.</p>
    <p>However, the study lasted only one summer.</p>
    <p>Critics argue that the cost is high.</p>
    <p>The strongest objection is that the shaded stops also faced away from the afternoon sun.</p>
    <p>See our <a href="https://example.org/blog">other stories</a> here.</p>
    </article>
    """

    @Test func exactPassagesPreservePageLinksSelectionAndUnrelatedMarks() async throws {
        let web = try await page(article)
        _ = try await run(web, """
        select('em');
        window.link = document.querySelector('a');
        window.other = new CSSStyleSheet();
        document.adoptedStyleSheets = [other];
        CSS.highlights.set('site', new Highlight(getSelection().getRangeAt(0)));
        """)
        let result = try #require(try await ask(web, "start", evidence: true))
        let map = try #require(result["map"] as? [String: Any])
        #expect((map["thesis"] as? [String: String])?["text"] == "We argue that the city should plant shade trees at every bus stop.")
        #expect((map["evidence"] as? [[String: String]])?.map { $0["id"] } == ["s3"])
        #expect((map["assumption"] as? [String: String])?["id"] == "s4")
        #expect((map["counter"] as? [String: String])?["id"] == "s7")
        #expect(try await run(web, "return marked('number')") as? [String] == ["32.5%"])
        #expect(try await run(web, "return marked('source')") as? [String] == ["original study"])
        #expect(try await run(web, "return marked('finding')[0].includes('32.5%')") as? Bool == true)
        #expect(try await run(web, "return marked('caveat')") as? [String] == ["However, the study lasted only one summer."])
        _ = try await ask(web, "jump", id: "s7")
        #expect(try await run(web, "return marked('focus')[0].startsWith('The strongest objection')") as? Bool == true)
        _ = try await ask(web, "evidence", evidence: false)
        #expect(try await run(web, "return marked('number').length === 0 && marked('read').length > 0") as? Bool == true)
        #expect(try await web.evaluateJavaScript("typeof window.__yabReadingGuide") as? String == "undefined")
        _ = try await ask(web, "stop")
        let intact = try await run(web, """
        return original === document.body.innerHTML && link === document.querySelector('a') &&
            String(getSelection()) === 'shade trees' && CSS.highlights.size === 1 && CSS.highlights.has('site') &&
            document.adoptedStyleSheets.length === 1 && document.adoptedStyleSheets[0] === other;
        """)
        #expect(intact as? Bool == true)
    }

    @Test func timedSetsAreNestedOrderedAndBounded() async throws {
        let detail = (1...110).map { i in
            "<p>A rider in district \(i) described how children wait for the morning bus outside the station each weekday.</p>"
        }.joined()
        let html = article.replacingOccurrences(of: "</article>", with: detail + """
        <p>In short, shelter at bus stops can keep riders safe in summer.</p></article>
        """)
        let web = try await page(html)
        var previous = [String]()
        for duration in [30, 90, 300] {
            let result = try #require(try await ask(web, previous.isEmpty ? "start" : "time", seconds: duration))
            let texts = try #require(try await run(web, "return marked('read')") as? [String])
            #expect(texts.count > previous.count)
            #expect(texts.filter { previous.contains($0) } == previous)
            #expect(texts.contains { $0.hasPrefix("We argue") })
            #expect(texts.last?.hasPrefix("In short") == true)
            let words = try #require(result["words"] as? Int)
            #expect((duration * 3...duration * 4).contains(words))
            #expect(result["count"] as? Int == texts.count)
            #expect(result["index"] as? Int == -1)
            let samples = try #require(result["samples"] as? [[String: String]])
            let passages = samples.compactMap { $0["text"] }
            #expect(passages.count <= 32 && passages.joined().utf16.count <= 5000)
            #expect(passages.allSatisfy { $0.utf16.count <= 900 })
            let map = try #require(result["map"] as? [String: Any])
            var mapped = map["evidence"] as? [[String: String]] ?? []
            mapped += ["thesis", "counter", "assumption"].compactMap { map[$0] as? [String: String] }
            #expect(mapped.allSatisfy { samples.contains($0) })
            previous = texts
        }
        #expect(try await ask(web, "step")?["index"] as? Int == 0)
        #expect(try await ask(web, "step", delta: -1)?["index"] as? Int == previous.count - 1)
        #expect(try await run(web, "return window.scrollY > 0") as? Bool == true)
    }

    @Test func selectionIsFromVisibleArticleOnlyAndStaleRequestsCannotChangeNewSession() async throws {
        let web = try await page("""
        <nav>outside</nav><article>
        <p>Here <b>headway</b> means the time between two buses. The wait was short.</p>
        <p>We walked to the station before sunrise. The streets were quiet as we passed the park.</p>
        <p hidden>secret</p><p style="opacity:0">secret</p><p class="comments">secret</p>
        <p contenteditable="true">secret</p><form><p id="field">secret</p></form>
        <p id="long">\(String(repeating: "Long sentence. ", count: 150))</p>
        </article>
        """)
        _ = try await ask(web, "start")
        let result = try #require(try await ask(web, "start", token: "second"))
        let map = try #require(result["map"] as? [String: Any])
        #expect(map["counter"] == nil && map["assumption"] == nil)
        #expect((map["evidence"] as? [[String: String]])?.isEmpty == true)
        #expect(try await ask(web, "stop") == nil)
        _ = try await run(web, "select('b')")
        #expect(try await ask(web, "selection") == nil)
        let selected = try #require(try await ask(web, "selection", token: "second"))
        #expect(selected["term"] as? String == "headway")
        #expect(selected["definition"] as? String == "the time between two buses.")
        let context = try #require(selected["context"] as? String)
        #expect(context.contains("headway") && context.utf16.count <= 1400)
        #expect(!context.contains("secret") && !context.contains("outside"))
        for selector in ["nav", "[hidden]", "[style]", ".comments", "[contenteditable]", "#field", "#long"] {
            _ = try await run(web, "select('\(selector)')")
            #expect(try await ask(web, "selection", token: "second") == nil)
        }
        _ = try await run(web, "document.querySelector('article').innerHTML = '<p>Replacement article</p>'")
        #expect(try await ask(web, "status", token: "second") == nil)
        #expect(try await run(web, "return CSS.highlights.size + document.adoptedStyleSheets.length") as? Int == 0)
    }

    @Test func nestedBlocksStayInOrderAndHiddenTextCannotReturnInSamples() async throws {
        let web = try await page("""
        <article><p>The schedule at the station changed on Monday.</p>
        <blockquote>First observation.<p>Second observation, inside the quotation.</p>Third observation.</blockquote>
        <p>Everyone arrived by <em>train</em> before noon.</p></article>
        """)
        let result = try #require(try await ask(web, "start"))
        let samples = try #require(result["samples"] as? [[String: String]])
        #expect(samples.compactMap { $0["text"]?.split(separator: " ").first } == ["The", "First", "Second", "Third", "Everyone"])
        _ = try await run(web, "document.querySelector('em').hidden = true")
        #expect(try await ask(web, "status") == nil)
        #expect(try await run(web, "return CSS.highlights.size") as? Int == 0)
    }

    @Test func xArticleIgnoresRepliesAndOversizedPassages() async throws {
        let web = try await page("""
        <section data-testid="twitterArticleReadView">
        <div data-testid="twitter-article-title">Station service</div>
        <div data-testid="longformRichTextComponent">
        <div data-block="true">Service changed at the station on Monday. The new schedule adds early morning trains to the city.</div>
        <div data-block="true">\(String(repeating: "x", count: 1000))</div>
        <div data-block="true">The council approved the new trains on Friday.</div>
        </div></section>
        <p>Replies say the schedule does not suit everyone.</p>
        """)
        let result = try #require(try await ask(web, "start"))
        let samples = try #require(result["samples"] as? [[String: String]])
        #expect(samples.count == 3)
        #expect(samples.last?["text"] == "The council approved the new trains on Friday.")
    }

    @Test func alternativeCauseIsNotSupportAndUnitsAreNotDefinitions() async throws {
        let web = try await page("""
        <article><p>We argue that shorter shifts reduce errors.</p>
        <p>Extra training could explain the 30% decline in errors.</p>
        <p>The <em>headway</em> (in minutes) fell to 12.</p></article>
        """)
        let result = try #require(try await ask(web, "start"))
        let map = try #require(result["map"] as? [String: Any])
        #expect((map["evidence"] as? [[String: String]])?.isEmpty == true)
        #expect((map["counter"] as? [String: String])?["id"] == "s2")
        _ = try await run(web, "select('em')")
        let selected = try #require(try await ask(web, "selection"))
        #expect(selected["definition"] == nil)
    }

    @Test func measuredChangeInsideASourceSentenceKeepsAllThreeMarks() async throws {
        let web = try await page("""
        <article><p>We argue that the city should plant shade trees at its bus stops.</p>
        <p>In the city’s <a href="https://example.invalid/report">original study</a> of 84 stops,
        riders under trees reported 32% fewer heat complaints.</p></article>
        """)
        _ = try await ask(web, "start", evidence: true)
        #expect(try await run(web, "return marked('finding').some(t => t.includes('fewer heat complaints'))") as? Bool == true)
        #expect(try await run(web, "return marked('number')") as? [String] == ["84", "32%"])
        #expect(try await run(web, "return marked('source')") as? [String] == ["original study"])
    }

    @Test func datesAndIdentifiersInANarrativeAreNumbersButNotArguments() async throws {
        let web = try await page("""
        <article><p>In 2024, I took the train to the next town.</p>
        <p>I found a seat in car 9 near the back of the train.</p>
        <p>The morning train stopped at platform 6.</p></article>
        """)
        let result = try #require(try await ask(web, "start", evidence: true))
        let map = try #require(result["map"] as? [String: Any])
        #expect(map["thesis"] == nil)
        #expect((map["evidence"] as? [[String: String]])?.isEmpty == true)
        #expect(try await run(web, "return marked('number')") as? [String] == ["2024", "9", "6"])
        #expect(try await run(web, "return marked('finding').length") as? Int == 0)
    }
}
