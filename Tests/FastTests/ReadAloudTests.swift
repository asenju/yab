import AppKit
import AVFoundation
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct ReadAloudTests {
    private struct Unready: Error {}

    // MARK: - the place in the text

    @Test func aWordIsFoundInItsSentenceByUTF16() throws {
        var text = try #require(AloudText(["sentences": ["A 😀 café is open.", "Next."], "first": 0, "language": "en"] as [String: Any]))
        let whole = text.begin(), word = text.heard(NSRange(location: 5, length: 4))
        #expect(whole == "A 😀 café is open.")
        #expect(word == NSRange(location: 5, length: 4))
        // Said again from the word reached, the voice counts from there.
        let rest = text.begin(), later = text.heard(NSRange(location: 5, length: 2))
        #expect(rest == "café is open.")
        #expect(later == NSRange(location: 10, length: 2))
        let past = text.heard(NSRange(location: 5, length: 40)), none = text.heard(NSRange(location: NSNotFound, length: 0))
        #expect(past == nil && none == nil)
        #expect(text.at == 10)
    }

    @Test func steppingStopsAtTheFirstAndEndsPastTheLast() throws {
        var text = try #require(AloudText(["sentences": ["One.", "Two."], "first": 1] as [String: Any]))
        #expect(text.index == 1)
        let went = [-1, -1, 1, 1].map { by in
            let there = text.step(by)
            return there ? text.index : nil
        }
        #expect(went == [0, 0, 1, nil])
        #expect(text.index == 1)
    }

    @Test func aPageWithNothingToReadGivesNothing() {
        #expect(AloudText(nil) == nil)
        #expect(AloudText(NSNull()) == nil)
        #expect(AloudText(["sentences": [String]()]) == nil)
        #expect(AloudText(["sentences": ["One."], "first": 9] as [String: Any])?.index == 0)
    }

    // MARK: - the voice

    @Test func theLanguageIsThePagesUnlessItsTextSaysOtherwise() {
        let english = "The committee will meet again on Thursday to discuss the plan for the new library."
        let german = "Der Ausschuss trifft sich am Donnerstag wieder, um den Plan für die neue Bibliothek zu besprechen."
        func language(_ page: String, _ sample: String, own: String = "en-US") -> String {
            ReadAloud.language(page: page, sample: sample, own: own)
        }
        #expect(language("en-GB", english) == "en-GB")
        #expect(language("en", english, own: "en-AU") == "en-AU")
        #expect(language("", english) == "en-US")
        #expect(language("en", german) == "de")
        // Too short to tell.
        #expect(language("fr", "Oui.") == "fr")
        #expect(language("zh-Hant", "你好。") == "zh-TW")
    }

    @Test func fasterIsFasterAndTheUsualIsTheVoicesOwn() {
        let rates = ReadAloud.speeds.map(ReadAloud.rate)
        #expect(rates == rates.sorted() && Set(rates).count == rates.count)
        #expect(ReadAloud.rate(1) == AVSpeechUtteranceDefaultSpeechRate)
    }

    // MARK: - the page

    private static let prose = String(repeating: "This goes on for long enough to be an article worth reading, ", count: 8) + "to its end."
    private static let fixture = """
    <!doctype html><html lang="en"><body>
    <nav><p>Navigation that is long enough to be counted as prose, were it not navigation.</p></nav>
    <main id="main"><h1>Title</h1>
    <p id="one">The quick <b>brown</b> fox
       jumps over 😀 the <a href="#">lazy dog</a>.<sup><a href="#n">[1]</a></sup> It sleeps. \(prose)</p>
    <p id="two">Second <span aria-hidden="true">icon</span><span style="display:none">gone</span>paragraph. \(prose)</p>
    <pre>let code = 1. Not read.</pre>
    <p>Third paragraph. \(prose)</p>
    </main><footer><p>Footer words.</p></footer><i id="ready"></i></body></html>
    """

    private func page(_ body: (any PageHandle) async throws -> Void) async throws {
        let tab = Fast.Tab(bench: true)
        defer { tab.page.stopLoading(); tab.close() }
        tab.page.navigate(html: Self.fixture, base: URL(string: "http://127.0.0.1:9/"))
        for _ in 0..<300 {
            if (try? await tab.page.fixtureExpression("document.readyState === 'complete' && !!document.getElementById('ready')")) as? Bool == true {
                try await body(tab.page)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Unready()
    }

    private func open(_ page: any PageHandle) async throws -> AloudText {
        let value = try await page.fixtureExpression(Reader.tools + ReadAloud.script + "window.__yabAloud.open();", world: .yab)
        return try #require(AloudText(value))
    }

    private func mark(_ page: any PageHandle, _ index: Int, _ range: NSRange) async throws -> Bool? {
        try await page.fixtureExpression("window.__yabAloud.mark(\(index), \(range.location), \(range.location + range.length), false);", world: .yab) as? Bool
    }

    private func marked(_ page: any PageHandle, _ name: String = "yab-aloud-word") async throws -> String? {
        try await page.fixtureExpression("CSS.highlights.has('\(name)') ? [...CSS.highlights.get('\(name)')].map(String).join('|') : '';", world: .yab) as? String
    }

    @Test func thePagesOwnWordsAreReadAndNothingAroundThem() async throws {
        try await page { page in
            let text = try await open(page)
            #expect(text.language == "en" && text.index == 0)
            #expect(text.sentences.first == "Title")
            #expect(text.sentences.contains("It sleeps."))
            #expect(text.sentences.contains("Second paragraph."))
            #expect(text.sentences.contains("Third paragraph."))
            let all = text.sentences.joined(separator: " ")
            for word in ["Navigation", "Footer", "code", "icon", "gone", "[1]"] { #expect(!all.contains(word), "\(word)") }
        }
    }

    @Test func everyWordIsMarkedWhereItStands() async throws {
        try await page { page in
            let text = try await open(page)
            let index = try #require(text.sentences.firstIndex { $0.hasPrefix("The quick") })
            let sentence = text.sentences[index] as NSString
            for word in ["quick", "brown", "jumps", "😀", "lazy", "dog"] {
                #expect(try await mark(page, index, sentence.range(of: word)) == true)
                #expect(try await marked(page) == word)
            }
            #expect(try await marked(page, "yab-aloud")?.contains("|brown|") == true)
            // Nothing was put in the page.
            #expect(try await page.fixtureExpression("document.querySelectorAll('#one *').length") as? Int == 4)
            _ = try await page.fixtureExpression("window.__yabAloud.stop();", world: .yab)
            #expect(try await marked(page) == "")
        }
    }

    @Test func aSelectionIsReadAloneAndByItsOwnEnds() async throws {
        try await page { page in
            _ = try await page.fixtureExpression("""
            (function () {
              var range = document.createRange();
              range.setStart(document.querySelector('#one b').firstChild, 0);
              range.setEnd(document.getElementById('two').firstChild, 6);
              getSelection().removeAllRanges();
              getSelection().addRange(range);
            })();
            """)
            let text = try await open(page)
            #expect(text.sentences.first?.hasPrefix("brown fox") == true)
            #expect(text.sentences.last == "Second")
            #expect(try await mark(page, 0, NSRange(location: 0, length: 5)) == true)
            #expect(try await marked(page) == "brown")
        }
    }

    @Test func wordsGoneFromAnotherAddressEndTheReading() async throws {
        try await page { page in
            _ = try await open(page)
            _ = try await page.fixtureExpression("document.getElementById('main').remove();")
            // The same page, drawn again.
            #expect(try await mark(page, 1, NSRange(location: 0, length: 3)) == true)
            _ = try await page.fixtureExpression("history.replaceState(null, '', '?another');")
            #expect(try await mark(page, 1, NSRange(location: 0, length: 3)) == false)
        }
    }

    // MARK: - the command

    @Test func readAloudLeadsHistoryAndTheSearch() {
        _ = NSApplication.shared
        let window = UUID()
        let browser = Browser(windowID: window)
        let tab = Tab(later: .nonPersistent())
        browser.prepare(tab)
        tab.restore(url: URL(string: "http://127.0.0.1:9/")!, title: "Page")
        browser.lay([tab])
        browser.activeID = tab.id
        let suggestions = browser.prefs.searchSuggest, requests = browser.prefs.fieldRequests
        browser.prefs.searchSuggest = false
        browser.prefs.fieldRequests = false
        defer {
            browser.prefs.searchSuggest = suggestions
            browser.prefs.fieldRequests = requests
            browser.dismiss()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(window.uuidString).space")
        }
        // A tab asleep has no page to read.
        #expect(!Command.readAloud.available(in: browser))
        _ = tab.page
        #expect(Command.readAloud.available(in: browser))
        #expect(!Command.stopReadingAloud.available(in: browser) && !Command.pauseReadingAloud.available(in: browser))

        let url = URL(string: "https://aloud.example.test/")!
        browser.history = History([Visit(url: url.absoluteString, key: Address.pretty(url), title: "Read Aloud", count: 200, last: Date(), typed: 100)])
        for words in ["read aloud", "text to speech"] {
            browser.replaceTyped(words)
            #expect(browser.offers.first?.kind == .command(.readAloud), "\(words)")
            let merged = SearchSuggestions.merge([Suggestion(key: words + " chrome", title: "", url: nil, kind: .suggested)],
                                                 into: browser.offers, lead: browser.query.lead)
            #expect(merged.list.first?.kind == .command(.readAloud), "\(words)")
        }
    }
}
