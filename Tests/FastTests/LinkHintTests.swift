import AppKit
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct LinkHintTests {
    // MARK: - the letters

    @Test func labelsAreTheFewestLettersAndNoneStartsAnother() {
        let letters = ["f", "j", "d", "k", "s", "l", "a", "g", "h"]
        #expect(LinkHints.labels(0, of: letters).isEmpty)
        #expect(LinkHints.labels(1, of: letters) == ["f"])
        #expect(LinkHints.labels(9, of: letters) == letters)
        for count in [2, 9, 10, 17, 18, 81, 82, 1000] {
            let labels = LinkHints.labels(count, of: letters)
            #expect(labels.count == count && Set(labels).count == count)
            let lengths = labels.map(\.count)
            #expect(lengths == lengths.sorted())
            #expect(lengths.last! - lengths.first! <= 1)
            for label in labels {
                #expect(!labels.contains { $0 != label && $0.hasPrefix(label) })
            }
        }
        // One letter gives way to nine longer ones, and no more than needed do.
        #expect(LinkHints.labels(10, of: letters).filter { $0.count == 1 }.count == 8)
        #expect(LinkHints.labels(18, of: letters).filter { $0.count == 1 }.count == 7)
    }

    @Test func lettersAreTheHomeRowOfTheLayoutInUse() throws {
        let us = LinkHints.letters(on: try #require(KeyBoard("com.apple.keylayout.ABC")))
        #expect(LinkHints.row.compactMap { us[$0] }.joined() == "fjdkslagh")
        let french = LinkHints.letters(on: try #require(KeyBoard("com.apple.keylayout.French")))
        #expect(french[0] == "q" && french[3] == "f")
        // No Latin letters to type: the ones a shortcut would be read as.
        let russian = LinkHints.letters(on: try #require(KeyBoard("com.apple.keylayout.Russian")))
        #expect(russian[3] == "f")
    }

    @Test func onlyAPlaceInThePageAndAWebLinkAreRead() throws {
        let place = try #require(LinkHints.place([0.5, 0.25, "https://a.test/b"]))
        #expect(place.point == CGPoint(x: 0.5, y: 0.25) && place.link?.absoluteString == "https://a.test/b")
        #expect(LinkHints.place([0.5, 0.25, "javascript:alert(1)"])?.link == nil)
        #expect(LinkHints.place([0.5, 0.25, "file:///etc/hosts"])?.link == nil)
        #expect(LinkHints.place([1.5, 0.25, ""]) == nil)
        #expect(LinkHints.place([Double.nan, 0.25, ""]) == nil)
        #expect(LinkHints.place([0.5, 0.25]) == nil)
        #expect(LinkHints.place(nil) == nil)
    }

    // MARK: - on a page

    /// A window with one page in it, holding `html`.
    private func page(_ html: String, _ body: (Browser, Tab, any PageHandle) async throws -> Void) async throws {
        _ = NSApplication.shared
        let id = UUID()
        let browser = Browser(windowID: id)
        let tab = Tab(later: .nonPersistent(), engine: .webKit)
        browser.prepare(tab)
        tab.restore(url: URL(string: "about:blank#hints")!, title: "Hints")
        browser.lay([tab])
        browser.activeID = tab.id
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        tab.wake()
        let page = tab.page
        page.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView?.addSubview(page)
        defer {
            LinkHints.current?.end()
            browser.dismiss()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            window.close()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }
        let put = "location.hash === '#hints' && document.readyState === 'complete' && !!document.body && (document.body.innerHTML = \(BoostScript.json(html)), innerWidth > 0)"
        try #require(await until { (try? await page.run(put, in: .yab)) as? Bool == true })
        try await body(browser, tab, page)
    }

    private func until(_ met: () async -> Bool) async -> Bool {
        for _ in 0..<200 {
            if await met() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    private func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                      context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    @Test func onlyWhatIsInViewAndCanBePressedIsFound() async throws {
        try await page("""
            <a href="http://127.0.0.1:9/a">A link</a> <button>Press</button> <button disabled>Not</button>
            <input> <input type="hidden"> <label><input type="checkbox"> Seen</label>
            <div style="position:relative;width:200px"><a href="/under">Under</a><div style="position:absolute;inset:0;background:#fff"></div></div>
            <div style="height:3000px"></div><a href="/below">Below</a>
            """) { _, _, page in
            let count = try await page.run(LinkHints.script, in: .yab) as? NSNumber
            // The link, the button, the box to type in and the one to tick.
            #expect(count?.intValue == 4)
            let place = LinkHints.place(try await page.run("window.__yabHints.at(0)", in: .yab))
            #expect(place?.link?.absoluteString == "http://127.0.0.1:9/a")
            // Nothing of it can be seen by the page's own scripts.
            #expect(try await page.run("typeof window.__yabHints", in: .page) as? String == "undefined")
            // Gone since: nothing to press.
            _ = try await page.run("document.querySelector('a').remove()", in: .yab)
            #expect(LinkHints.place(try await page.run("window.__yabHints.at(0)", in: .yab)) == nil)
        }
    }

    @Test func shiftOpensBehindAndTheLettersStayUntilEscape() async throws {
        try await page("<a href=\"http://127.0.0.1:9/one\">One</a> <a href=\"http://127.0.0.1:9/two\">Two</a>") { browser, tab, _ in
            let view = ContentView(browser: browser)
            #expect(!LinkHints.take(try key(3, "f"), in: browser))
            LinkHints.start(in: browser)
            let hints = try #require(LinkHints.current)
            #expect(await until { hints.labeled })
            // No label starts with S: kept from the page, and nothing done.
            #expect(view.take(try key(1, "s")))
            #expect(hints.typed.isEmpty && browser.tabs.count == 1)
            for (code, letter, count) in [(UInt16(3), "F", 2), (38, "J", 3)] {
                #expect(view.take(try key(code, letter, .shift)))
                #expect(await until { browser.tabs.count == count && hints.typed.isEmpty })
                #expect(LinkHints.current === hints && browser.activeID == tab.id)
            }
            let opened = Set(browser.tabs.compactMap { $0.address?.path() })
            #expect(opened.isSuperset(of: ["/one", "/two"]))
            #expect(view.take(try key(53, "\u{1b}")))
            #expect(LinkHints.current == nil)
        }
    }

    @Test func theLettersAloneAreAClick() async throws {
        try await page("<button onclick=\"this.textContent = 'pressed'\">Press</button>") { browser, _, page in
            LinkHints.start(in: browser)
            let hints = try #require(LinkHints.current)
            #expect(await until { hints.labeled })
            #expect(LinkHints.take(try key(3, "f"), in: browser))
            #expect(await until { LinkHints.current == nil })
            #expect(await until { (try? await page.run("document.querySelector('button').textContent", in: .yab)) as? String == "pressed" })
        }
    }

    // MARK: - as a command

    @Test func theShortcutIsNobodyElses() throws {
        _ = NSApplication.shared
        let key = try #require(Command.linkHints.defaultHotkey)
        #expect(!Shortcut.system.contains(key) && Shortcut.also[key] == nil)
        #expect(!Shortcut.items.contains { $0.key == key || $0.holds.contains(key) })
        #expect(Keymap.resolveAll(chosen: [:]).commands[.linkHints] == key)
    }

    @Test func theCommandIsFoundAboveHistory() {
        _ = NSApplication.shared
        let id = UUID()
        let browser = Browser(windowID: id)
        #expect(!Command.linkHints.available(in: browser))
        let tab = Tab(later: .nonPersistent())
        browser.prepare(tab)
        tab.restore(url: URL(string: "about:blank#hints")!, title: "Hints")
        browser.lay([tab])
        browser.activeID = tab.id
        let prefs = browser.prefs
        let saved = (prefs.searchSuggest, prefs.fieldRequests, prefs.menuCommands, FieldUnder.shared.commands)
        let menuSetting = Store.settings.object(forKey: MenuCommands.key)
        prefs.searchSuggest = false
        prefs.fieldRequests = false
        prefs.menuCommands = false
        FieldUnder.shared.commands = true
        defer {
            prefs.searchSuggest = saved.0
            prefs.fieldRequests = saved.1
            prefs.menuCommands = saved.2
            Store.settings.set(menuSetting, forKey: MenuCommands.key)
            FieldUnder.shared.commands = saved.3
            browser.dismiss()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }
        let command = Command.linkHints
        #expect(command.available(in: browser))
        let url = URL(string: "https://history.test/hints")!
        browser.history = History([Visit(url: url.absoluteString, key: Address.pretty(url),
            title: command.title, count: 200, last: Date(), typed: 100)])
        browser.openFresh()
        for words in [command.title, "link hints", "keyboard links"] {
            browser.replaceTyped(words)
            #expect(browser.offers.first?.kind == .command(command))
            let merged = SearchSuggestions.merge([
                Suggestion(key: words + " browser", title: "", url: nil, kind: .suggested)
            ], into: browser.offers, lead: browser.query.lead)
            #expect(merged.list.first?.kind == .command(command))
        }
    }
}
