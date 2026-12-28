import AppKit
import Testing
@testable import Fast

@MainActor @Suite(.serialized)
struct AppHandoffTests {
    /// Use the registered web handler for the permission check. Never launch it.
    @MainActor private final class World {
        let browser = Browser(windowID: UUID())
        let source = Tab()
        let page = Tab()
        let url = URL(string: "https://handoff.example.test/")!
        var finish: (@MainActor (Bool) -> Void)?
        var launches = 0

        init() {
            _ = NSApplication.shared
            browser.lay([source])
            browser.activeID = source.id
            browser.prepare(page)
            browser.outside.append(page)
        }

        func peek() {
            source.peek = page
            browser.peeking = page
            browser.peekFrom = source.id
        }

        func ask() {
            browser.openElsewhere(url, from: page.page) { [weak self] url, done in
                self?.launches += 1
                self?.finish = done
            }
        }

        func close() {
            LinkWindow.all.first { $0.tab === page }?.window.close()
            browser.dropAsks(page)
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
        }
    }

    @Test func onlyAnAcceptedLaunchClosesThePeek() throws {
        let world = World()
        defer { world.close() }
        world.peek()
        world.ask()
        #expect(world.launches == 0)
        world.browser.answer(world.page, .yes(nil), remember: false)
        let finish = try #require(world.finish)
        #expect(world.launches == 1)
        #expect(world.browser.peeking === world.page)
        finish(true)
        #expect(world.browser.peeking == nil)
        #expect(world.source.peek == nil)
        #expect(world.page.gone)
        #expect(world.browser.active === world.source)
        #expect(!world.source.gone)
    }

    @Test func aRememberedDecisionStillWaitsForTheApp() throws {
        let world = World()
        defer { world.close() }
        world.peek()
        let key = "open.\(Browser.site("This page"))|https"
        let old = Store.settings.object(forKey: key)
        defer { Store.settings.set(old, forKey: key) }
        Store.settings.set(true, forKey: key)
        world.ask()
        #expect(world.page.asks.isEmpty)
        let finish = try #require(world.finish)
        #expect(world.browser.peeking === world.page)
        finish(true)
        #expect(world.page.gone)
    }

    @Test func denialAndLaunchFailureKeepThePeek() throws {
        for deny in [true, false] {
            let world = World()
            defer { world.close() }
            world.peek()
            world.ask()
            world.browser.answer(world.page, deny ? .no : .yes(nil), remember: false)
            if deny {
                #expect(world.launches == 0)
            } else {
                let finish = try #require(world.finish)
                finish(false)
            }
            #expect(world.browser.peeking === world.page)
            #expect(!world.page.gone)
        }
    }

    @Test func aLateAnswerCannotCloseAReplacementOrNavigatedPage() throws {
        for replace in [true, false] {
            let world = World()
            defer { world.close() }
            world.peek()
            world.ask()
            world.browser.answer(world.page, .yes(nil), remember: false)
            let finish = try #require(world.finish)
            if replace {
                let other = Tab()
                world.browser.outside.append(other)
                world.source.peek = other
                world.browser.peeking = other
            } else {
                world.page.restore(url: URL(string: "https://different.example.test/")!, title: "Another page")
            }
            finish(true)
            #expect(world.browser.peeking != nil)
            #expect(world.browser.peeking === world.source.peek)
            #expect(!world.page.gone)
        }
    }

    @Test func aLateAnswerCannotCloseAReloadOfTheSameAddress() throws {
        for committed in [false, true] {
            let world = World()
            defer { world.close() }
            world.peek()
            world.page.restore(url: world.url, title: "Original")
            let page = world.page.page
            if committed { world.page.navigationStarted(nil) }
            world.ask()
            world.browser.answer(world.page, .yes(nil), remember: false)
            let finish = try #require(world.finish)
            // Either the reload starts during launch, or an in-flight reload commits.
            if committed { world.page.navigationCommitted(nil) }
            else { world.page.navigationStarted(nil) }
            #expect(world.page.builtPage === page)
            #expect(world.page.address == world.url)
            finish(true)
            #expect(world.browser.peeking === world.page)
            #expect(!world.page.gone)
        }
    }

    @Test(arguments: ["tel:+12025550123", "mailto:?subject=Test"])
    func aClickedExternalLinkWaitsForSuccessWithoutAsking(_ link: String) throws {
        for accepted in [false, true] {
            let world = World()
            defer { world.close() }
            world.peek()
            let url = try #require(URL(string: link))
            var finish: (@MainActor (Bool) -> Void)?
            world.browser.openElsewhere(url, from: world.page.page, clicked: true) { target, done in
                #expect(target == url)
                finish = done
            }
            #expect(world.page.asks.isEmpty)
            #expect(world.browser.peeking === world.page)
            let reply = try #require(finish)
            reply(accepted)
            #expect(world.page.gone == accepted)
            #expect((world.browser.peeking === world.page) == !accepted)
        }
    }

    @Test func aRegularTabEvenInALivePeekStaysOpen() throws {
        let world = World()
        defer { world.close() }
        world.browser.outside.removeAll()
        world.browser.lay([world.source, world.page])
        world.browser.peeking = world.page
        world.browser.peekFrom = world.source.id
        world.ask()
        world.browser.answer(world.page, .yes(nil), remember: false)
        let finish = try #require(world.finish)
        finish(true)
        #expect(world.browser.peeking === world.page)
        #expect(world.browser.tabs.contains { $0 === world.page })
        #expect(!world.page.gone)
    }

    @Test(.enabled("needs a test screen") { await TestScreen.available })
    func aSuccessfulLaunchClosesOnlyAnOrdinarySmallWindow() throws {
        for popup in [false, true] {
            let world = World()
            defer { world.close() }
            world.page.popup = popup
            LinkWindow.present(world.page, for: world.browser)
            let window = try #require(LinkWindow.all.first { $0.tab === world.page })
            world.ask()
            world.browser.answer(world.page, .yes(nil), remember: false)
            let finish = try #require(world.finish)
            #expect(LinkWindow.all.contains { $0 === window })
            finish(true)
            #expect(LinkWindow.all.contains { $0 === window } == popup)
            #expect(world.page.gone == !popup)
            #expect(!world.source.gone)
        }
    }
}
