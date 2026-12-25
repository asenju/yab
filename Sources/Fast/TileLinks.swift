import AppKit

// Tiles that work together.
//
// A tile's plain link clicks can open in another tile, so a list stays put
// while what it lists changes beside it. Tiles can be chained: list, article,
// reference. And tiles can scroll together, each at the same way down its own
// page.
//
// Both are done by one small script in Yab's own world, there only in a tile
// that needs it and put in again with each document. It takes the click before
// the page does, because a site that changes its page by script never asks the
// browser where a link goes.

/// What a tile's page is asked to tell.
struct TileRole: OptionSet {
    let rawValue: Int
    /// Its plain link clicks, which open in another tile.
    static let links = TileRole(rawValue: 1)
    /// How far down it is scrolled, which the other tiles follow.
    static let scroll = TileRole(rawValue: 2)
}

enum TileWord {
    case link(URL)
    case scrolled(Double)
}

final class TileRelay: NSObject, PageScriptReceiving {
    static let name = "yabTiles"
    weak var tab: Tab?

    func receive(_ message: PageScriptMessage) {
        guard message.frame.isMain, let body = message.body as? [String: Any],
              let word = Self.read(body) else { return }
        MainActor.assumeIsolated {
            guard let tab else { return }
            tab.onTile?(tab, word)
        }
    }

    static func read(_ body: [String: Any]) -> TileWord? {
        switch body["k"] as? String {
        case "link":
            guard let text = body["url"] as? String, let url = URL(string: text),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return .link(url)
        case "scroll":
            guard let at = body["at"] as? Double, at.isFinite else { return nil }
            return .scrolled(min(1, max(0, at)))
        default:
            return nil
        }
    }

    /// Left to the page: a click with a key held, a link that is really a
    /// button, a download, and a place on the same page.
    ///
    /// Only the page under the hand leads the scrolling. One that follows
    /// stops leading, so following is never taken for scrolling.
    static let script = #"""
    (function () {
      if (window.__yabTiles) return;
      var links = false, scroll = false, leading = false, queued = false, inner = null;
      function post(body) { try { window.webkit.messageHandlers.yabTiles.postMessage(body); } catch (e) {} }
      function button(el) {
        return /^(button|input|select|textarea|label|summary)$/.test(el.localName) || el.getAttribute('role') === 'button'
          || el.hasAttribute('aria-haspopup') || el.hasAttribute('aria-expanded');
      }
      function clicked(e) {
        for (var el of e.composedPath()) {
          if (el.nodeType !== 1) continue;
          if (button(el)) return null;
          if (el.localName === 'a' && typeof el.href === 'string' && el.href) {
            return el.hasAttribute('download') || el.isContentEditable ? null : el.href;
          }
        }
        return null;
      }
      window.addEventListener('click', function (e) {
        if (!links || !e.isTrusted || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
        // Something on the page is being pointed at, to hide or to clip.
        if (window.__yabVeil && window.__yabVeil.busy()) return;
        var to = clicked(e);
        if (!to || !/^https?:/i.test(to) || to.split('#')[0] === location.href.split('#')[0]) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        post({ k: 'link', url: to });
      }, true);

      function room(el) { return el.scrollHeight - el.clientHeight; }
      // The page itself, or in an app that scrolls a part of it, that part.
      function main() {
        var root = document.scrollingElement || document.documentElement;
        if (room(root) > 4 && getComputedStyle(root).overflowY !== 'hidden') return root;
        if (inner && inner.isConnected && room(inner) > 4) return inner;
        inner = null;
        for (var el = document.elementFromPoint(innerWidth / 2, innerHeight / 2); el && el !== root; el = el.parentElement) {
          if (room(el) > 4 && el.clientHeight > innerHeight / 2 && /auto|scroll|overlay/.test(getComputedStyle(el).overflowY)) return inner = el;
        }
        return root;
      }
      function tell() {
        var el = main(), far = room(el);
        if (far > 0) post({ k: 'scroll', at: el.scrollTop / far });
      }
      ['wheel', 'keydown', 'pointerdown', 'touchstart'].forEach(function (kind) {
        window.addEventListener(kind, function (e) { if (e.isTrusted) leading = true; }, { capture: true, passive: true });
      });
      document.addEventListener('scroll', function (e) {
        if (!scroll || !leading || queued) return;
        var el = main();
        if (e.target !== el && !(e.target === document && el === document.scrollingElement)) return;
        queued = true;
        requestAnimationFrame(function () { queued = false; if (leading) tell(); });
      }, true);
      window.__yabTiles = {
        set: function (l, s) { links = l; scroll = s; if (!s) leading = false; },
        lead: function () { leading = true; tell(); },
        follow: function (at) {
          leading = false;
          var el = main();
          el.scrollTo({ top: at * room(el), behavior: 'instant' });
        }
      };
    })();
    """#
}

/// The place a tile was last asked to scroll to. One ask is out at a time, and
/// only the latest of those that came meanwhile follows it.
struct TileFollow {
    var wanted: Double?
    var asked: Date?
}

extension Tab {
    func pushTileRole() {
        let js = "window.__yabTiles && window.__yabTiles.set(\(tileRole.contains(.links)), \(tileRole.contains(.scroll)));"
        if !tileRole.isEmpty { tileTold = true }
        builtPage?.run(tileRole.isEmpty ? js : TileRelay.script + js, in: .yab, gesture: false)
    }

    /// A new document has none of the script, and one gone back to has it as
    /// it was left.
    func tileRoleAgain() {
        tileFollow = TileFollow()
        if tileTold { pushTileRole() }
    }

    func leadTiles() {
        builtPage?.run("window.__yabTiles && window.__yabTiles.lead()", in: .yab, gesture: false)
    }

    func followTiles(to place: Double) {
        tileFollow.wanted = place
        // A page that went while asked never answers.
        if let asked = tileFollow.asked, Date().timeIntervalSince(asked) < 1 { return }
        guard let page = builtPage else { return }
        tileFollow.asked = Date()
        tileFollow.wanted = nil
        page.run("window.__yabTiles && window.__yabTiles.follow(\(place))", in: .yab, gesture: false) { [weak self] _ in
            guard let self else { return }
            tileFollow.asked = nil
            if let next = tileFollow.wanted { followTiles(to: next) }
        }
    }
}

extension Browser {
    // MARK: - links from tile to tile

    /// The tiles `tab`'s links could open in. A pin keeps its own page.
    func tileLinkTargets(of tab: Tab) -> [Tab] {
        guard let group = visibleTiles, group.ids.contains(tab.id) else { return [] }
        return group.ids.filter { $0 != tab.id }.compactMap { id in tabs.first { $0.id == id && $0.pin == nil && !$0.gone } }
    }

    func tileLinkTarget(of tab: Tab) -> Tab? {
        guard let id = tiles?.links[tab.id] else { return nil }
        return tileLinkTargets(of: tab).first { $0.id == id }
    }

    /// The tile after `tab` in the layout's order, round to the first.
    func nextLinkTile(after tab: Tab) -> Tab? {
        let targets = tileLinkTargets(of: tab)
        guard let ids = tiles?.ids, let at = ids.firstIndex(of: tab.id) else { return nil }
        let order = ids[(at + 1)...] + ids[..<at]
        return order.lazy.compactMap { id in targets.first { $0.id == id } }.first
    }

    func linkTile(_ tab: Tab, to target: Tab?) {
        guard isTiled(tab.id) else { return }
        guard let target else { tiles?.links[tab.id] = nil; return }
        guard tileLinkTargets(of: tab).contains(where: { $0 === target }) else { return }
        tiles?.links[tab.id] = target.id
    }

    func heardTile(_ tab: Tab, _ word: TileWord) {
        switch word {
        case .link(let url):
            if let clip = LiveClip.of(tab) {
                clip.open(url)
            } else if let target = tileLinkTarget(of: tab) {
                target.go(to: url)
            } else {
                // The click was kept from the page: never lost, whatever
                // became of the tile it was meant for.
                tab.go(to: url)
            }
        case .scrolled(let place):
            guard let group = visibleTiles, group.scrollsTogether, group.ids.contains(tab.id) else { return }
            for other in tabs where other !== tab && group.ids.contains(other.id) { other.followTiles(to: place) }
        }
    }

    // MARK: - scrolling together

    func scrollTilesTogether(_ on: Bool) {
        guard visibleTiles != nil, tiles?.scrollsTogether != on else { return }
        tiles?.scrollsTogether = on
        // The rest come to where the one in front is.
        if on { active?.leadTiles() }
    }

    // MARK: - a link as a tile

    /// ⌥-click on a link in a tile: its page is one more tile, or with four
    /// already, takes the next one's place, whose tab stays open. False when
    /// the link isn't from a tile.
    func openInTile(_ url: URL, from source: Tab) -> Bool {
        guard let group = visibleTiles, let at = group.ids.firstIndex(of: source.id) else { return false }
        let opened = open(url, foreground: false, from: source, linked: true)
        if group.ids.count < 4 {
            setTiles(group.adding(opened.id), previous: tabs)
        } else {
            setTiles(group.replacing(group.ids[(at + 1) % group.ids.count], with: opened.id), previous: tabs)
        }
        if !opened.wake(), opened.builtPage != nil { opened.revive() }
        opened.touch()
        return true
    }

    // MARK: - one search in every tile

    /// Each tile is asked in its own way: one on a site the field can search
    /// (Google, YouTube, ChatGPT) with that site's search, any other with
    /// `url` as it is. An address goes to all of them alike.
    func openInEveryTile(_ url: URL) {
        guard visibleTiles != nil else { open(url, foreground: true, from: active); return }
        for (tab, own) in everyTile(url) { tab.go(to: own) }
    }

    /// Where each tile goes for `url`, in the row's order.
    func everyTile(_ url: URL) -> [(Tab, URL)] {
        guard let group = visibleTiles else { return [] }
        let engine = searchEngine
        let words = Engine.host(of: engine.template).flatMap { host in
            Scope(id: host, name: engine.name, template: engine.template).words(in: url)
        }
        return tabs.filter { group.ids.contains($0.id) }.compactMap { tab in
            let own = words.flatMap { words in tab.address.flatMap(Browser.tileScope)?.url(for: words) }
            // A pin keeps to its own site.
            if tab.pin != nil, own == nil, tab.address?.host() != url.host() { return nil }
            return (tab, own ?? url)
        }
    }

    /// Whether the field lists a tab already open: Split View's only one that
    /// can go beside the page, the tiles' none.
    func fieldTakes(_ tab: Tab) -> Bool {
        switch asked {
        case .split: splitTakes(tab)
        case .tiles: false
        default: true
        }
    }

    /// The site a tile shows, if the field can search it: the closest by
    /// host, so Google Maps is Maps and not Google.
    static func tileScope(_ url: URL) -> Scope? {
        guard let host = url.host()?.lowercased() else { return nil }
        func fit(_ scope: Scope) -> Int? {
            scope.allHosts.filter { host == $0 || host.hasSuffix("." + $0) }.map(\.count).max()
        }
        return Scopes.on.filter { $0.extensionID == nil }
            .compactMap { scope in fit(scope).map { (scope, $0) } }
            .max { $0.1 < $1.1 }?.0
    }

    // MARK: - what the pages are told

    /// The tiles changed: each page in them told what to say, one no longer
    /// in them told to stop.
    func tellTiles(from old: TabTiles?) {
        guard old?.ids != tiles?.ids || old?.links != tiles?.links || old?.scrollsTogether != tiles?.scrollsTogether else { return }
        let either = Set(old?.ids ?? []).union(tiles?.ids ?? [])
        for tab in everyTab where either.contains(tab.id) {
            tab.tileRole = tiles?.role(of: tab.id) ?? []
        }
    }
}
