import AppKit
import Combine
import SwiftUI

// Page Outline: the page's headings in a list, set in by their level, the
// section on screen ticked. Typing finds one, and picking one goes to it.
//
// The list is ⌘K's own (ActionMenu), so its search, arrows and Return are the
// ones every list here has. The headings are read when it is asked for, never
// before, and only their words leave the page: which one was picked goes back
// as its place in the list.

struct PageOutline {
    struct Heading: Equatable {
        let level: Int
        let text: String
    }

    let headings: [Heading]
    /// The section being read: the last heading passed.
    let current: Int?

    static func read(_ value: Any?) -> PageOutline? {
        guard let found = value as? [String: Any], let rows = found["rows"] as? [[Any]] else { return nil }
        let headings = rows.compactMap { row -> Heading? in
            guard row.count == 2, let level = (row[0] as? NSNumber)?.intValue, (1...6).contains(level),
                  let text = row[1] as? String, !text.isEmpty else { return nil }
            return Heading(level: level, text: text)
        }
        guard headings.count == rows.count else { return nil }
        let at = (found["at"] as? NSNumber)?.intValue ?? -1
        return PageOutline(headings: headings, current: headings.indices.contains(at) ? at : nil)
    }

    /// Set in from the page's highest level, whichever that is. The thin
    /// space keeps the list from taking a heading's first word for its own:
    /// it draws a line over what begins with Close or Delete.
    var titles: [String] {
        let top = headings.map(\.level).min() ?? 1
        return headings.map { "\u{200A}" + String(repeating: "    ", count: $0.level - top) + $0.text }
    }

    @MainActor func menu(_ pick: @escaping (Int) -> Void) -> NSMenu {
        let menu = OutlineMenu(title: "Page Outline")
        for (index, title) in titles.enumerated() {
            let item = PageMenuItem(title) { pick(index) }
            item.state = index == current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// The headings on screen or a scroll away: none folded up, and none
    /// there for a screen reader alone. In Reading Mode, the article's.
    ///
    /// The page may scroll in a part of it, so a section is passed when its
    /// heading is by the top of whatever it scrolls in.
    static let script = #"""
    (function () {
      function words(el) {
        var picture = el.querySelector('img[alt]');
        var said = el.innerText || el.getAttribute('aria-label') || (picture && picture.alt) || '';
        // The link to itself that some pages put after a heading.
        return said.replace(/\s+/g, ' ').trim().replace(/\s*[¶§]$|\s#$/, '').slice(0, 200);
      }
      function seen(el) {
        var box = el.getBoundingClientRect();
        return box.width > 1 && box.height > 1 && getComputedStyle(el).visibility !== 'hidden';
      }
      function level(el) {
        var own = /^h[1-6]$/.test(el.localName) ? +el.localName[1] : 2;
        return Math.min(6, Math.max(1, parseInt(el.getAttribute('aria-level'), 10) || own));
      }
      function scroller(el) {
        var root = document.scrollingElement || document.documentElement;
        for (var up = el.parentElement; up && up !== root && up !== document.body; up = up.parentElement) {
          if (up.scrollHeight > up.clientHeight + 4 && /auto|scroll|overlay/.test(getComputedStyle(up).overflowY)) return up;
        }
        return root;
      }
      var from = document.getElementById('yab-reader') || document;
      var list = [], rows = [], at = -1, near = -Infinity;
      for (var el of from.querySelectorAll('h1,h2,h3,h4,h5,h6,[role="heading"]')) {
        if (list.length === 500) break;
        var text = seen(el) ? words(el) : '';
        if (!text) continue;
        list.push(el);
        rows.push([level(el), text]);
        // What stands beside the text is not what is being read.
        if (el.closest('nav,aside,footer,[role="navigation"],[role="complementary"],[role="contentinfo"]')) continue;
        var top = el.getBoundingClientRect().top;
        if (top >= near && top <= Math.max(0, scroller(el).getBoundingClientRect().top) + 100) { near = top; at = list.length - 1; }
      }
      window.__yabOutline = function (index) {
        var el = list[index];
        if (!el || !el.isConnected) return;
        el.scrollIntoView({ block: 'start', inline: 'nearest', behavior: 'instant' });
        // Out from under a bar that stays at the top.
        var box = el.getBoundingClientRect();
        var over = document.elementFromPoint(box.left + Math.min(box.width, 40) / 2, box.top + box.height / 2);
        for (; over && !over.contains(el); over = over.parentElement) {
          if (!/fixed|sticky/.test(getComputedStyle(over).position)) continue;
          var foot = over.getBoundingClientRect().bottom;
          if (foot < innerHeight / 2) scroller(el).scrollBy({ top: box.top - foot - 12, behavior: 'instant' });
          break;
        }
      };
      return { rows: rows, at: at };
    })()
    """#
}

private final class OutlineMenu: NSMenu, ActionMenuContent {
    var menuPlaceholder: String { "Search headings…" }
    var menuChanges: AnyPublisher<Void, Never> { Empty().eraseToAnyPublisher() }
}

extension ActionMenu {
    /// Hung in the middle of the top of `tab`'s page.
    static func show(_ menu: NSMenu, over tab: Tab, in browser: Browser) {
        guard let window = BrowserWindows.shared.window(for: browser) else { return }
        var box = window.frame
        if let page = tab.builtPage, page.window === window { box = window.convertToScreen(page.convert(page.bounds, to: nil)) }
        show(menu, in: window, at: NSPoint(x: box.midX - MenuMetrics.widest / 2, y: box.maxY - 32))
    }
}

extension Browser {
    var canOutline: Bool {
        guard let tab = peeking ?? active, !tab.isBlank, !tab.bench, tab.agent == nil,
              !Agents.shared.sealed(tab), tab.builtPage != nil else { return false }
        return ["http", "https", "file"].contains(tab.address?.scheme?.lowercased() ?? "")
    }

    func showOutline() {
        guard canOutline, let tab = peeking ?? active, let page = tab.builtPage else { return }
        let address = page.url
        page.runInYab(PageOutline.script) { [weak self, weak tab, weak page] value in
            guard let self, let tab, let page, self.canOutline, page.url == address,
                  tab.builtPage === page, (self.peeking ?? self.active) === tab else { return }
            guard let outline = PageOutline.read(value), !outline.headings.isEmpty else {
                self.announce("No headings on this page", mark: "list.bullet.indent")
                return
            }
            let menu = outline.menu { [weak self, weak tab, weak page] index in
                guard let self, let tab, let page, self.canOutline, page.url == address,
                      tab.builtPage === page, (self.peeking ?? self.active) === tab else { return }
                page.runInYab("window.__yabOutline && window.__yabOutline(\(index))")
            }
            ActionMenu.show(menu, over: tab, in: self)
        }
    }
}
