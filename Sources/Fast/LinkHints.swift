import AppKit

// Link hints: every link, button and field on screen gets a letter or two,
// and typing them presses it. In every tile and both halves at once.
//
// With Shift held on the last letter a link opens in a tab behind and the
// letters stay, so several can be opened in a row. Escape, a click or a scroll
// puts them away.
//
// The page is asked where things are, once, and told what letters to draw. The
// keys never reach it: they are taken where the window's other keys are
// (ContentView.take), and what presses is a click of the person's own, sent to
// the page's view as the mouse would send it.

@MainActor
final class LinkHints {
    private(set) static var current: LinkHints?
    private static var watch: Any?
    /// Keys taken while hinting and not let go of yet: the page never had
    /// them pressed, so it isn't told of their coming up either.
    private static var down: Set<UInt16> = []

    /// The home row, the strongest fingers first, by where the keys are.
    nonisolated static let row: [UInt16] = [3, 38, 2, 40, 1, 37, 0, 5, 4]

    /// One page on screen and what is in it.
    private struct Shown {
        let tab: Tab
        /// How many things it has to press, nil until it says.
        var count: Int?
        var labels: [String] = []
    }

    private weak var browser: Browser?
    private var shown: [Shown]
    /// What each key types, in the layout in use.
    private let letters: [UInt16: String]
    private(set) var labeled = false
    /// The page still glides from a scroll made before the letters were
    /// asked for: they wait until it stands.
    private var gliding = false
    private(set) var typed = ""

    // MARK: - coming and going

    static func start(in browser: Browser) {
        current?.end()
        let tabs = browser.hintTabs
        guard !tabs.isEmpty else { return }
        let hints = LinkHints(tabs, in: browser)
        current = hints
        listen()
        hints.look()
    }

    private init(_ tabs: [Tab], in browser: Browser) {
        self.browser = browser
        shown = tabs.map { Shown(tab: $0) }
        letters = Self.letters(on: .current)
    }

    func end() {
        if Self.current === self { Self.current = nil }
        for one in shown { ask(one.tab, "window.__yabHints && window.__yabHints.off()") }
    }

    /// A click or a scroll, wherever it is, puts the letters away and goes on.
    private static func listen() {
        guard watch == nil else { return }
        watch = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyUp]) { event in
            if event.type == .keyUp { return down.remove(event.keyCode) == nil ? event : nil }
            // Fingers scrolling now would have ended these already.
            if event.type == .scrollWheel, !event.momentumPhase.isEmpty, let hints = current {
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                    if let browser = hints.browser { start(in: browser) }
                } else {
                    hints.gliding = true
                }
                return event
            }
            if event.type != .scrollWheel || event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 { current?.end() }
            return event
        }
    }

    // MARK: - the letters

    nonisolated static func letters(on board: KeyBoard) -> [UInt16: String] {
        Dictionary(uniqueKeysWithValues: row.compactMap { code in
            (board.key(code, command: false) ?? KeyLayout.physical[code]).map { (code, $0) }
        })
    }

    /// `count` labels of the fewest letters in all, none the start of another:
    /// a label is only made longer when there are none left to give.
    nonisolated static func labels(_ count: Int, of letters: [String]) -> [String] {
        var words = [""]
        var next = 0
        while next == 0 || words.count - next < count {
            let stem = words[next]
            words += letters.map { stem + $0 }
            next += 1
        }
        return Array(words[next..<(next + count)])
    }

    private func look() {
        for (at, one) in shown.enumerated() {
            ask(one.tab, Self.script) { hints, value in
                hints.shown[at].count = (value as? NSNumber)?.intValue ?? 0
                if hints.shown.allSatisfy({ $0.count != nil }) { hints.label() }
            }
        }
        // A page too busy to answer goes without.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, Self.current === self else { return }
            label()
        }
    }

    private func label() {
        guard !labeled, !gliding else { return }
        labeled = true
        let counts = shown.map { $0.count ?? 0 }
        let total = counts.reduce(0, +)
        guard total > 0 else { NSSound.beep(); end(); return }
        var words = Self.labels(total, of: Self.row.compactMap { letters[$0] })[...]
        for (at, count) in counts.enumerated() where count > 0 {
            guard let page = shown[at].tab.builtPage else { continue }
            shown[at].labels = Array(words.prefix(count))
            words = words.dropFirst(count)
            ask(shown[at].tab, "window.__yabHints && window.__yabHints.show(\(BoostScript.json(shown[at].labels)), \(page.bounds.width))")
        }
    }

    // MARK: - the keys

    /// Whether a key pressed in `browser`'s window was for the hints.
    static func take(_ event: NSEvent, in browser: Browser) -> Bool {
        // Pressed anew: whatever became of its last coming up is over.
        if !event.isARepeat { down.remove(event.keyCode) }
        guard let current, current.browser === browser else { return false }
        // A question in the middle of the page or the window has the keys.
        let asking = ([browser.active].compactMap { $0 } + current.shown.map(\.tab)).contains { tab in
            tab.asks.first.map { $0.centered && !$0.parked } ?? false
        }
        let question = Questions.shared.current.map { $0.place != .settings && Questions.shared.stands(in: event.window) } ?? false
        if asking || question { current.end(); return false }
        return current.take(event, in: browser)
    }

    private func take(_ event: NSEvent, in browser: Browser) -> Bool {
        // Another tab came in front by some other way.
        guard browser.hintTabs.map(\.id) == shown.map(\.tab.id) else { end(); return false }
        if event.isARepeat { return true }
        if !event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            end()
            // The shortcut that brings the letters puts them away.
            return Keymap.shared.command(for: event) == .linkHints
        }
        Self.down.insert(event.keyCode)
        if event.keyCode == 53 {
            end()
        } else if event.keyCode == 51 {
            narrow(to: String(typed.dropLast()))
        } else if let letter = letters[event.keyCode] {
            let word = typed + letter
            if let (tab, at) = found(word) {
                typed = word
                act(on: at, in: tab, behind: event.modifierFlags.contains(.shift))
            } else if shown.contains(where: { $0.labels.contains { $0.hasPrefix(word) } }) {
                narrow(to: word)
            }
        }
        return true
    }

    private func found(_ word: String) -> (Tab, Int)? {
        for one in shown {
            if let at = one.labels.firstIndex(of: word) { return (one.tab, at) }
        }
        return nil
    }

    private func narrow(to word: String) {
        typed = word
        for one in shown where !one.labels.isEmpty {
            // A page that went somewhere else has no letters any more.
            ask(one.tab, "window.__yabHints ? window.__yabHints.type(\(BoostScript.json(word))) : false") { hints, value in
                if value as? Bool != true { hints.end() }
            }
        }
    }

    /// Asked where it is again, now that it is to be pressed: what moved is
    /// pressed where it went, and what is gone or covered isn't at all.
    private func act(on at: Int, in tab: Tab, behind: Bool) {
        ask(tab, "window.__yabHints && window.__yabHints.at(\(at))") { hints, value in
            guard let browser = hints.browser, let place = Self.place(value) else { hints.end(); return }
            if behind, let url = place.link {
                if !browser.routePageLink(url, from: tab, foreground: false) { browser.openBeside(url, from: tab, foreground: false) }
                hints.narrow(to: "")
            } else {
                hints.end()
                browser.focus(tab)
                if let page = tab.builtPage { Self.press(page, at: place.point) }
            }
        }
    }

    /// What the page answered: a place in it, as shares of its width, and
    /// where its link goes if it is one to a web page.
    nonisolated static func place(_ value: Any?) -> (point: CGPoint, link: URL?)? {
        guard let said = value as? [Any], said.count == 3,
              let x = (said[0] as? NSNumber)?.doubleValue, let y = (said[1] as? NSNumber)?.doubleValue,
              x.isFinite, y.isFinite, x >= 0, x <= 1, y >= 0 else { return nil }
        let link = (said[2] as? String).flatMap { URL(string: $0) }
        return (CGPoint(x: x, y: y), ["http", "https"].contains(link?.scheme?.lowercased() ?? "") ? link : nil)
    }

    private static func press(_ page: any PageHandle, at share: CGPoint) {
        guard let window = page.window else { return }
        let width = page.bounds.width, down = share.y * width
        let point = NSPoint(x: share.x * width, y: page.isFlipped ? down : page.bounds.height - down)
        guard page.bounds.contains(point) else { return }
        window.makeFirstResponder(page)
        func event(_ type: NSEvent.EventType, _ pressure: Float) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: page.convert(point, to: nil), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: pressure)
        }
        guard let press = event(.leftMouseDown, 1), let release = event(.leftMouseUp, 0) else { return }
        page.mouseDown(with: press)
        page.mouseUp(with: release)
    }

    /// Without the gesture a script otherwise counts as: looking gives a page
    /// no leave to play or to open a window. Answered only while these hints
    /// are the ones up.
    private func ask(_ tab: Tab, _ script: String, then: (@MainActor (LinkHints, Any?) -> Void)? = nil) {
        tab.builtPage?.run(script, in: .yab, gesture: false) { [weak self] answer in
            guard let self, Self.current === self else { return }
            then?(self, try? answer.get())
        }
    }

    // MARK: - in the page

    /// Finds what can be pressed and keeps it, and answers how many.
    ///
    /// Only what is in view and would get the click itself: each is tried at
    /// a point or three, and one that something else lies over is left out.
    static let script = #"""
    (function () {
      if (window.__yabHints) window.__yabHints.off();
      var PICK = 'a[href], button, input:not([type="hidden"]), select, textarea, summary, label, [onclick], ' +
        '[contenteditable]:not([contenteditable="false"]), ' +
        ['button', 'link', 'checkbox', 'radio', 'switch', 'tab', 'option', 'menuitem', 'menuitemcheckbox', 'menuitemradio',
         'treeitem', 'combobox', 'textbox', 'searchbox', 'spinbutton', 'slider'].map(function (r) { return '[role="' + r + '"]'; }).join(', ');
      var found = [], places = [], tags = [], host = null;

      // How wide the view is in the page's own pixels, pinched or not.
      function wide() {
        var v = window.visualViewport;
        return v && v.scale !== 1 ? v.width * v.scale : innerWidth;
      }

      // A point in a frame as a point in the page, or null where the frame
      // is out of view or something lies over it.
      function outside(view, x, y) {
        if (view === window) return [x, y];
        var frame = view.frameElement, r = frame.getBoundingClientRect();
        x += r.left + frame.clientLeft;
        y += r.top + frame.clientTop;
        return frame.getRootNode().elementFromPoint(x, y) === frame ? outside(frame.ownerDocument.defaultView, x, y) : null;
      }

      function gets(el, root, x, y) {
        var hit = root.elementFromPoint(x, y);
        if (!hit) return false;
        // Words put into a component from outside it belong to the page, not
        // to the button round them inside.
        if (hit === root.host) return root.elementsFromPoint(x, y).indexOf(el) >= 0;
        return hit.closest(PICK) === el;
      }

      function spot(el) {
        var root = el.getRootNode(), view = el.ownerDocument.defaultView;
        // A link can have no box of its own, only what is in it.
        for (var box of [el, el.firstElementChild]) {
          if (!box) continue;
          for (var r of box.getClientRects()) {
            var left = Math.max(0, r.left), top = Math.max(0, r.top);
            var w = Math.min(view.innerWidth, r.right) - left, h = Math.min(view.innerHeight, r.bottom) - top;
            if (w < 3 || h < 3) continue;
            var dx = Math.min(6, w / 4), dy = Math.min(6, h / 4);
            for (var p of [[left + w / 2, top + h / 2], [left + dx, top + dy], [left + w - dx, top + h - dy]]) {
              var at = gets(el, root, p[0], p[1]) ? outside(view, p[0], p[1]) : null;
              if (at) return { x: at[0], y: at[1], left: at[0] - p[0] + left, top: at[1] - p[1] + top };
            }
          }
        }
        return null;
      }

      function scan(root) {
        for (var el of root.querySelectorAll(PICK)) {
          // More than anyone could read.
          if (found.length >= 1000) return;
          if (el.disabled) continue;
          // A label stands in for a box that is hidden, never beside one.
          if (el.localName === 'label' && (!el.control || spot(el.control))) continue;
          var at = spot(el);
          if (at) { found.push(el); places.push(at); }
        }
        for (var frame of root.querySelectorAll('iframe, frame')) {
          if (frame.contentDocument) scan(frame.contentDocument);
        }
        for (var any of root.querySelectorAll('*')) {
          if (any.shadowRoot) scan(any.shadowRoot);
        }
      }

      window.__yabHints = {
        // `width`: the view's, in points. The letters are the same size on
        // the screen whatever the page's zoom.
        show: function (words, width) {
          var k = wide() / width;
          host = document.createElement('div');
          host.setAttribute('aria-hidden', 'true');
          host.setAttribute('popover', 'manual');
          host.style.cssText = 'all:initial!important;display:block!important;position:fixed!important;inset:0!important;' +
            'z-index:2147483647!important;pointer-events:none!important';
          var root = host.attachShadow({ mode: 'closed' });
          tags = words.map(function (word, i) {
            var tag = document.createElement('span'), at = places[i];
            tag.style.cssText = 'position:absolute;white-space:nowrap;background:#1c1c1e;color:#fff;' +
              'font:600 ' + 11 * k + 'px/' + 14 * k + 'px -apple-system,BlinkMacSystemFont,sans-serif;' +
              'padding:' + k + 'px ' + 4 * k + 'px;border-radius:' + 4 * k + 'px;' +
              'box-shadow:0 0 0 ' + k + 'px rgba(255,255,255,.7),0 ' + k + 'px ' + 4 * k + 'px rgba(0,0,0,.4)';
            tag.style.left = Math.max(2 * k, Math.min(at.left, innerWidth - (10 + 9 * word.length) * k)) + 'px';
            tag.style.top = Math.max(2 * k, Math.min(at.top, innerHeight - 18 * k)) + 'px';
            for (var letter of word) {
              var mark = document.createElement('span');
              mark.textContent = letter.toUpperCase();
              tag.appendChild(mark);
            }
            root.appendChild(tag);
            return { word: word, el: tag };
          });
          document.documentElement.appendChild(host);
          // Over a dialog and a full screen video too, which no z-index is.
          try { host.showPopover(); } catch (e) {}
        },
        type: function (typed) {
          tags.forEach(function (tag) {
            tag.el.style.display = tag.word.indexOf(typed) === 0 ? '' : 'none';
            Array.from(tag.el.children).forEach(function (mark, i) { mark.style.opacity = i < typed.length ? .45 : 1; });
          });
          return !!host && host.isConnected;
        },
        at: function (i) {
          var at = found[i] && spot(found[i]);
          if (!at) return null;
          var v = window.visualViewport, link = found[i].closest('a[href]');
          return [(at.x - (v ? v.offsetLeft : 0)) * (v ? v.scale : 1) / wide(), (at.y - (v ? v.offsetTop : 0)) * (v ? v.scale : 1) / wide(),
            link && typeof link.href === 'string' ? link.href : ''];
        },
        off: function () {
          if (host) host.remove();
          delete window.__yabHints;
        }
      };
      scan(document);
      return found.length;
    })()
    """#
}

extension Browser {
    /// A web page there is something to press in.
    var canHint: Bool { active.map { !$0.isBlank && !MailPage.isMail($0.address) } ?? false }

    /// The pages on screen, the one in front first, which gets the shortest
    /// letters. Under a peek, only the peek.
    var hintTabs: [Tab] {
        let front = [peeking ?? active].compactMap { $0 }
        let beside = peeking == nil ? tabs.filter { $0 !== active && onScreen($0.id) } : []
        return (front + beside).filter { !$0.isBlank && !MailPage.isMail($0.address) && $0.builtPage?.window != nil }
    }
}
