import AppKit
import WebKit
import YabCoreClient

// Fast Forward and Rewind, as Opera had them. Fast Forward goes to the page
// after this one: the next of a thread, of a search, of a long article.
// Rewind goes back past every page of this site to the one the person came in
// by.
//
// Fast Forward only follows what the page itself calls next, and only on the
// same site. Two links that both say next and lead to different places are no
// answer, and nothing is made up from the numbers in an address.

@MainActor
enum PageSteps {
    /// The page after `here`, from what the script found.
    static func next(_ value: Any?, from here: URL) -> URL? {
        guard let found = value as? [String: Any] else { return nil }
        func near(_ list: Any?) -> [URL] {
            (list as? [String] ?? []).compactMap { URL(string: $0) }.filter { sameSite($0, here) }
        }
        if let said = near(found["said"]).first { return said }
        for list in found["shown"] as? [Any] ?? [] {
            let places = Set(near(list))
            if places.count == 1 { return places.first }
        }
        return nil
    }

    /// How many steps back the person came to this site, less one: a place in
    /// `back`, the nearest page first. Nil on that page itself.
    static func entry(_ back: [URL], from here: URL?) -> Int? {
        guard let here else { return nil }
        let own = back.prefix(while: { sameSite($0, here) }).count
        return own > 0 ? own - 1 : nil
    }

    static func sameSite(_ one: URL, _ other: URL) -> Bool {
        guard [one, other].allSatisfy({ ["http", "https"].contains($0.scheme?.lowercased() ?? "") }),
              let a = one.host(), let b = other.host() else { return false }
        return Browser.site(a) == Browser.site(b)
    }

    /// `said`: what the page marks as next, for anyone who asks.
    /// `shown`: links in view, the surest kind first. Ones marked as next; ones that read Next or
    /// Older; then in a pager, the one it marks as next in any language; then
    /// a pager's lone arrow, and its double one, which may be the last page.
    static let script = #"""
    (function () {
      var here = location.href.split('#')[0];
      function to(el) {
        try {
          var url = new URL(el.getAttribute('href'), document.baseURI).href;
          return /^https?:/i.test(url) && url.split('#')[0] !== here ? url : null;
        } catch (e) { return null; }
      }
      function places(list) { return Array.from(list).map(to).filter(Boolean).slice(0, 50); }
      function seen(el) {
        var box = el.getBoundingClientRect();
        return box.width > 1 && box.height > 1 && getComputedStyle(el).visibility !== 'hidden'
          && !el.closest('[aria-disabled="true"],.disabled');
      }
      function texts(el) {
        var picture = el.querySelector('img[alt]');
        return [el.getAttribute('aria-label'), el.innerText, picture && picture.alt]
          .filter(Boolean).map(function (text) { return text.trim().toLowerCase(); });
      }
      var arrows = /[<>\u2039\u203a\u00ab\u00bb\u2190-\u21ff\u27f0-\u27ff\u2794-\u27be\u25b6\u25b8\u25ba\u276f\u2026.\s]+/g;
      var word = /^(go to )?(the )?(next|older)( (page|posts?|entries|articles?|chapter|results?))?$/;
      function reads(text) { return word.test(text.replace(arrows, ' ').trim()); }
      var pager = '[class*="pagination" i],[class*="pager" i],[class*="paging" i],[class*="page-nav" i],'
        + '[id*="pagination" i],[id*="pager" i],[aria-label*="pagination" i]';
      var links = Array.from(document.querySelectorAll('a[href]:not([download])')).filter(seen)
        .map(function (el) { return { el: el, texts: texts(el), paged: !!el.closest(pager) }; });
      function shown(test) { return places(links.filter(test).map(function (link) { return link.el; })); }
      return {
        said: places(document.querySelectorAll('link[rel~="next" i][href]')),
        shown: [
          shown(function (link) { return link.el.matches('a[rel~="next" i]'); }),
          shown(function (link) { return link.texts.some(reads); }),
          shown(function (link) {
            return link.paged && (link.el.matches('.next, .next > a, .pagination-next, .pagination-next > a')
              || link.texts.some(function (text) { return reads(text.split('\n')[0]); }));
          }),
          shown(function (link) { return link.paged && link.texts.some(function (text) { return /^[>\u203a\u2192\u27f6\u276f\u25b6\u25b8\u25ba]$/.test(text); }); }),
          shown(function (link) { return link.paged && link.texts.some(function (text) { return /^(>>|\u00bb)$/.test(text); }); })
        ]
      };
    })()
    """#
}

extension Browser {
    /// Whether the page has a next one is only known by asking it, so this is
    /// any web page.
    var canFastForward: Bool {
        guard let tab = peeking ?? active, !tab.isBlank, tab.builtPage != nil else { return false }
        return ["http", "https"].contains(tab.address?.scheme?.lowercased() ?? "")
    }

    func fastForward() {
        guard canFastForward, let tab = peeking ?? active, let page = tab.builtPage, let here = tab.address else { return }
        page.runInYab(PageSteps.script) { [weak self, weak tab, weak page] value in
            // Gone on by itself meanwhile, it is another page's answer.
            guard let self, let tab, let page, tab.builtPage === page, tab.address == here else { return }
            guard let next = PageSteps.next(value, from: here) else {
                self.announce("No next page", mark: "forward.end")
                return
            }
            tab.go(to: next)
        }
    }

    /// Chromium's list is only known by asking for it: there, any page of a
    /// site with something behind it.
    var canRewind: Bool {
        guard canFastForward, let tab = peeking ?? active, let page = tab.builtPage else { return false }
        guard let web = page.webKit else { return page.canGoBack }
        return PageSteps.entry(web.backForwardList.backList.reversed().map(\.url), from: tab.address) != nil
    }

    func rewind() {
        guard canRewind, let tab = peeking ?? active, let page = tab.builtPage, let here = tab.address else { return }
        if let web = page.webKit {
            let back = Array(web.backForwardList.backList.reversed())
            if let at = PageSteps.entry(back.map(\.url), from: here) { web.go(to: back[at]) }
            return
        }
        guard let chromium = page as? ChromiumPage else { return }
        Task { @MainActor [weak self, weak tab, weak chromium] in
            guard let chromium, let history = try? await chromium.navigationHistory(),
                  let self, let tab, tab.builtPage === chromium, tab.address == here else { return }
            let back = history.pages(back: true)
            guard let at = PageSteps.entry(back.map(\.url), from: here) else {
                self.announce("Already at the first page", mark: "backward.end")
                return
            }
            chromium.command("history.go", ["entry": .number(Double(back[at].id))])
        }
    }
}
