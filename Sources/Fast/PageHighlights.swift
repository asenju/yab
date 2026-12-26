import AppKit

// Highlights: words marked on a page, there again whenever the page is, each
// with a note if you give it one.
//
// A highlight is kept as its own words and a little of what stands before and
// after them, never as a place in the page's markup, so it is found again when
// the page is built another way. The words are compared as Landing compares
// them: case, accents and white space set aside. One small script in Yab's own
// world finds them and marks them with the system's highlight, drawn over the
// page without touching its nodes. It looks again while the page changes, and
// lets go of everything once the page's script moves to another address.
//
// Nothing is kept from a private tab, and nothing is marked in one: a page can
// ask what is marked on it.

struct PageHighlight: Codable, Identifiable, Equatable {
    var id = UUID()
    let url: URL
    /// The address as it is compared (PageHighlights.place).
    let place: String
    let title: String
    /// The words as they were selected, to read.
    let text: String
    /// The words as they are looked for, and what stood around them.
    let exact: String
    let before: String
    let after: String
    var note = ""
    var made = Date()
}

@MainActor
final class PageHighlights: ObservableObject {
    static let shared = PageHighlights()
    static let writes = DispatchQueue(label: "yab.highlights", qos: .utility)
    /// The row in a page's menu, on both engines.
    static let command = SelectionCommand(id: "yab-highlight", name: "Highlight", prompt: "", executor: "local")
    static let menuID = "YabHighlight"

    @Published private(set) var all: [PageHighlight]
    private let file: URL?
    /// Pages marked since Yab started: told when their last highlight goes.
    private var told: Set<String> = []

    init(file: URL? = Store.unitTests ? nil : Store.file("highlights.json")) {
        self.file = file
        let data = file.flatMap { Store.contents(of: $0) }
        let saved = data.flatMap { try? JSONDecoder().decode([PageHighlight].self, from: $0) }
        // One that doesn't decode is set aside, or the next save writes over it.
        if data != nil, saved == nil, let file { Store.quarantine(file) }
        all = saved ?? []
    }

    /// Which page an address is: no fragment, no tracking parameters. Nil for
    /// what isn't a web page or a file.
    nonisolated static func place(_ url: URL?) -> String? {
        guard let url, ["http", "https", "file"].contains(url.scheme?.lowercased() ?? ""),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.fragment = nil
        return parts.string.map { Hints.place($0) }
    }

    func add(_ highlight: PageHighlight) {
        all.append(highlight)
        changed(highlight.place)
    }

    @discardableResult
    func remove(_ id: UUID) -> PageHighlight? {
        guard let at = all.firstIndex(where: { $0.id == id }) else { return nil }
        let gone = all.remove(at: at)
        changed(gone.place)
        return gone
    }

    func note(_ words: String, on id: UUID) {
        guard let at = all.firstIndex(where: { $0.id == id }), all[at].note != words else { return }
        let first = all[at].note.isEmpty != words.isEmpty
        all[at].note = words
        // The page only shows that there is one.
        if first { changed(all[at].place) } else { save() }
    }

    private func changed(_ place: String) {
        save()
        for browser in BrowserWindows.shared.browsers {
            for tab in browser.everyTab where Self.place(tab.builtPage?.url) == place { mark(tab) }
        }
    }

    private func save() {
        guard let file else { return }
        let all = self.all
        Self.writes.async {
            guard let data = try? JSONEncoder().encode(all) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: - on the page

    static func canMark(_ tab: Tab) -> Bool {
        !tab.shy && !tab.bench && tab.agent == nil && !Agents.shared.sealed(tab)
    }

    /// The page's highlights, marked on it. With each document, and each
    /// address a page's script moves to.
    func mark(_ tab: Tab) {
        guard !all.isEmpty || !told.isEmpty, Self.canMark(tab),
              let page = tab.builtPage, let place = Self.place(page.url) else { return }
        let here = all.filter { $0.place == place }
        guard !here.isEmpty || told.contains(place) else { return }
        told.insert(place)
        let list = here.map {
            ["id": $0.id.uuidString, "exact": $0.exact, "before": $0.before, "after": $0.after, "note": !$0.note.isEmpty] as [String: Any]
        }
        page.run(Self.script + "window.__yabHighlights.set(\(BoostScript.json(list)))", in: .yab, gesture: false)
    }

    /// Scrolled to, once the page has the words: again for about six seconds,
    /// as a page drawn by script fills in, unless you have taken it over.
    static func show(_ highlight: PageHighlight, in tab: Tab, tries: Int = 0) {
        guard let page = tab.builtPage, place(tab.address) == highlight.place,
              tries == 0 || !AgentFeed.shared.touchedLately(tab) else { return }
        let js = "!!window.__yabHighlights && window.__yabHighlights.show(\(BoostScript.json(highlight.id.uuidString)))"
        page.run(js, in: .yab, gesture: false) { [weak tab] result in
            guard let tab, (try? result.get()) as? Bool != true, tries < 12 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { show(highlight, in: tab, tries: tries + 1) }
        }
    }

    // MARK: - lists

    struct Page: Identifiable {
        let id: String
        /// The newest first.
        let items: [PageHighlight]
    }

    /// By page, the newest first, with every one of `words` in the text, the
    /// note, the title or the address.
    nonisolated static func pages(_ all: [PageHighlight], matching words: String = "") -> [Page] {
        let words = words.split(whereSeparator: \.isWhitespace)
        let found = all.filter { item in
            let text = [item.text, item.note, item.title, item.url.absoluteString].joined(separator: "\n")
            return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        return Dictionary(grouping: found, by: \.place)
            .map { Page(id: $0.key, items: $0.value.sorted { $0.made > $1.made }) }
            .sorted { $0.items[0].made > $1.items[0].made }
    }

    /// One page's highlights as Markdown, in the order they were made: its
    /// link, then each a quote with its note under it.
    nonisolated static func markdown(_ items: [PageHighlight]) -> String {
        let items = items.sorted { $0.made < $1.made }
        guard let last = items.last else { return "" }
        let title = last.title.isEmpty ? Address.pretty(last.url) : last.title
        return ([MarkdownLink.markdown(MarkdownLink.Page(title: title, url: last.url))] + items.map { item -> String in
            let quote = item.text.split(whereSeparator: \.isNewline).map { "> \($0)" }.joined(separator: "\n")
            return item.note.isEmpty ? quote : quote + "\n\n" + item.note
        }).joined(separator: "\n\n") + "\n"
    }

    // MARK: - the script

    /// `take` is the selection as a highlight, `set` marks a page's own, and
    /// `show` scrolls to one.
    nonisolated static let script = #"""
    (function () {
      if (window.__yabHighlights) return;
      var AROUND = 32, MOST = 20000;
      var marks = [], here = '', sheet = null, observer = null, timer = 0, wait = 500;

      function fold(s) { return s.normalize('NFD').replace(/[\u0300-\u036f\s\u00ad\u200b]+/g, '').toLowerCase(); }

      // The page's words, folded into one line, and where each node's start.
      function read() {
        var nodes = [], starts = [], parts = [], length = 0;
        var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        for (var node = walker.nextNode(); node; node = walker.nextNode()) {
          if (/^(script|style|noscript|template|textarea)$/i.test(node.parentNode.nodeName)) continue;
          var part = fold(node.data);
          if (!part) continue;
          nodes.push(node); starts.push(length); parts.push(part);
          length += part.length;
        }
        return { nodes: nodes, starts: starts, text: parts.join('') };
      }

      // The letter in the page that is the one at `at` in its line.
      function spot(page, at) {
        var low = 0, high = page.nodes.length - 1;
        while (low < high) {
          var mid = (low + high + 1) >> 1;
          if (page.starts[mid] <= at) low = mid; else high = mid - 1;
        }
        var node = page.nodes[low], left = at - page.starts[low];
        for (var i = 0; i < node.data.length; i++) {
          left -= fold(node.data[i]).length;
          if (left < 0) return [node, i];
        }
        return [node, node.data.length];
      }

      function range(page, start, end) {
        var first = spot(page, start), last = spot(page, end - 1), r = document.createRange();
        r.setStart(first[0], first[1]);
        r.setEnd(last[0], Math.min(last[1] + 1, last[0].data.length));
        return r;
      }

      // Of the places with the words, the one whose surroundings are most
      // alike; of two alike, one that shows. A few words, which could be
      // anywhere, need some of their surroundings.
      function find(page, mark) {
        var best = null, most = -1, exact = mark.exact, before = mark.before, after = mark.after;
        var need = exact.length >= 24 ? 0 : Math.min(8, before.length + after.length);
        for (var at = page.text.indexOf(exact); at >= 0; at = page.text.indexOf(exact, at + 1)) {
          var end = at + exact.length, alike = 0;
          for (var i = 1; i <= before.length && page.text[at - i] === before[before.length - i]; i++) alike++;
          for (var j = 0; j < after.length && page.text[end + j] === after[j]; j++) alike++;
          if (alike < need || alike < most) continue;
          if (alike === most && best.getClientRects().length) continue;
          most = alike;
          best = range(page, at, end);
        }
        return best;
      }

      // WebKit draws a change only when a highlight is itself emptied or
      // made, not when one takes another's name (Find.swift).
      function put(name, ranges) {
        var old = CSS.highlights.get(name);
        if (old) { old.clear(); CSS.highlights.delete(name); }
        if (ranges.length) CSS.highlights.set(name, new Highlight(...ranges));
      }

      function paint() {
        // A sheet made in script, which a page's policy can't refuse.
        if (!sheet) {
          sheet = new CSSStyleSheet();
          sheet.replaceSync('::highlight(yab-kept),::highlight(yab-noted){background-color:rgba(255,204,0,.38)}'
            + '::highlight(yab-noted){text-decoration:underline dotted}');
        }
        if (!document.adoptedStyleSheets.includes(sheet)) document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
        var found = marks.filter(function (m) { return m.range; });
        put('yab-kept', found.filter(function (m) { return !m.note; }).map(function (m) { return m.range; }));
        put('yab-noted', found.filter(function (m) { return m.note; }).map(function (m) { return m.range; }));
      }

      // Those the page has changed under are looked for again, and those not
      // found less and less often.
      function check(all) {
        clearTimeout(timer);
        timer = 0;
        var lost = marks.filter(function (m) { return !m.range || m.range.toString() !== m.words; });
        var moved = all;
        if (lost.length && document.body) {
          var page = read();
          lost.forEach(function (m) {
            var had = m.range;
            m.range = find(page, m);
            m.words = m.range ? m.range.toString() : '';
            if (had || m.range) moved = true;
          });
        }
        if (moved) paint();
        var soon = document.readyState !== 'complete' || marks.every(function (m) { return m.range; });
        wait = soon ? 500 : Math.min(wait * 2, 5000);
      }

      function address() { return location.href.split('#')[0]; }

      function clear() {
        if (observer) observer.disconnect();
        observer = null;
        marks = [];
        check(true);
      }

      window.__yabHighlights = {
        take: function () {
          var chosen = getSelection();
          if (!chosen || !chosen.rangeCount || chosen.isCollapsed) return null;
          var r = chosen.getRangeAt(0);
          function editable(node) {
            var element = node.nodeType === 1 ? node : node.parentElement;
            return element && (element.isContentEditable || element.closest('input,textarea'));
          }
          if (editable(r.startContainer) || editable(r.endContainer) || r.cloneContents().querySelector('[contenteditable],input,textarea')) return null;
          var page = read(), start = -1, end = -1;
          page.nodes.forEach(function (node, i) {
            if (!r.intersectsNode(node)) return;
            if (start < 0) start = page.starts[i] + (node === r.startContainer ? fold(node.data.slice(0, r.startOffset)).length : 0);
            end = page.starts[i] + fold(node === r.endContainer ? node.data.slice(0, r.endOffset) : node.data).length;
          });
          var text = chosen.toString().trim();
          if (!text || end <= start || end - start > MOST) return null;
          var tight = range(page, start, end);
          var within = marks.find(function (m) {
            return m.range && m.range.compareBoundaryPoints(Range.START_TO_START, tight) <= 0
              && m.range.compareBoundaryPoints(Range.END_TO_END, tight) >= 0;
          });
          // The mark is seen once the selection is off it.
          chosen.removeAllRanges();
          return { text: text, exact: page.text.slice(start, end), within: within ? within.id : null,
                   before: page.text.slice(Math.max(0, start - AROUND), start), after: page.text.slice(end, end + AROUND) };
        },
        set: function (list) {
          if (!list.length) { clear(); return; }
          here = address();
          marks = list;
          wait = 500;
          if (!observer) {
            observer = new MutationObserver(function () {
              if (address() !== here) clear();
              else if (!timer) timer = setTimeout(check, wait);
            });
            observer.observe(document, { childList: true, characterData: true, subtree: true });
          }
          check(true);
        },
        show: function (id) {
          var mark = marks.find(function (m) { return m.id === id; });
          if (mark && !mark.range) check();
          if (!mark || !mark.range) return false;
          var box = mark.range.getBoundingClientRect();
          if (box.top < 80 || box.bottom > innerHeight - 80) {
            mark.range.startContainer.parentElement.scrollIntoView({ block: 'center', behavior: 'instant' });
            // In a block taller than the page, its middle isn't the words.
            box = mark.range.getBoundingClientRect();
            if (box.top < 0 || box.top > innerHeight) scrollBy({ top: box.top - innerHeight / 2, behavior: 'instant' });
          }
          return true;
        }
      };
    })();
    """#
}

extension Browser {
    /// A page of yours whose words can be kept.
    func highlightable(_ tab: Tab) -> Bool {
        PageHighlights.canMark(tab) && tab.builtPage != nil && PageHighlights.place(tab.address) != nil
    }

    /// The selection on `tab`'s page, highlighted. In one highlighted
    /// already, that highlight taken off. `selected`: asked for from the
    /// menu over selected words.
    func highlight(in tab: Tab, selected: Bool = false) {
        guard highlightable(tab), let page = tab.builtPage, let url = tab.address, let place = PageHighlights.place(url) else { return }
        page.run(PageHighlights.script + "window.__yabHighlights.take()", in: .yab, gesture: false) { [weak self, weak tab] result in
            guard let self, let tab, self.highlightable(tab), tab.builtPage === page,
                  PageHighlights.place(page.url) == place, PageHighlights.place(tab.address) == place else { return }
            let store = PageHighlights.shared
            guard let found = (try? result.get()) as? [String: Any], let text = found["text"] as? String,
                  let exact = found["exact"] as? String, !exact.isEmpty else {
                announce(selected ? "This text can't be highlighted" : "Select some text to highlight", mark: "highlighter")
                return
            }
            if let id = (found["within"] as? String).flatMap({ UUID(uuidString: $0) }),
               store.all.contains(where: { $0.id == id && $0.place == place }), let old = store.remove(id) {
                store.mark(tab)
                toaster.pop("Highlight removed", mark: "highlighter", undo: { store.add(old) })
                return
            }
            let new = PageHighlight(url: url, place: place, title: tab.title, text: text, exact: exact,
                                    before: found["before"] as? String ?? "", after: found["after"] as? String ?? "")
            store.add(new)
            // A small window's page is in no window's tabs.
            store.mark(tab)
            toaster.pop("Highlighted", mark: "highlighter", undo: { [weak self] in
                if let self { HighlightsWindow.show(for: self, noting: new.id) }
            }, act: "Add Note")
        }
    }

    /// Its page, in a tab that has it already or a new one, at the words.
    func openHighlight(_ highlight: PageHighlight) {
        let tab: Tab
        if let there = tabs.first(where: { PageHighlights.canMark($0) && PageHighlights.place($0.address) == highlight.place }) {
            tab = there
            select(there)
        } else {
            tab = open(highlight.url, foreground: true)
        }
        BrowserWindows.shared.window(for: self)?.makeKeyAndOrderFront(nil)
        Fast.Landing.loaded(tab, at: highlight.url) { PageHighlights.show(highlight, in: tab) }
    }
}
