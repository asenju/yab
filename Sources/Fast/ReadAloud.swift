import AVFoundation
import NaturalLanguage
import SwiftUI

// Read Aloud: the page, or what is selected on it, in the Mac's own voices.
//
// The words come from the page's own text nodes, a sentence at a time, and
// every sentence keeps where in those nodes it lies. The voice says which of
// its UTF-16 units it is at, which is what a script counts in too, so the word
// being said is marked where it stands. The marks are CSS highlights: nothing
// is put in the page or taken out of it.
//
// One page is read at a time. It goes on while another tab is in front, and
// ends with its document or its tab.

/// The sentences a page gave, and how far the voice has come.
struct AloudText: Equatable {
    let sentences: [String]
    /// The page's own word on its language, which can be wrong or missing.
    let language: String
    private(set) var index: Int
    /// The word being said, in UTF-16 units of its sentence: where a pause or
    /// another speed goes on from.
    private(set) var at = 0
    /// Where in its sentence the voice was last set going. It counts from there.
    private var from = 0

    /// What the page answered, nil when it has nothing to read.
    init?(_ value: Any?) {
        guard let answer = value as? [String: Any], let sentences = answer["sentences"] as? [String], !sentences.isEmpty else { return nil }
        self.sentences = sentences
        language = answer["language"] as? String ?? ""
        index = min(max(0, (answer["first"] as? NSNumber)?.intValue ?? 0), sentences.count - 1)
    }

    /// What to say now: the sentence, or the rest of it from the word reached.
    mutating func begin() -> String {
        from = at
        return (sentences[index] as NSString).substring(from: at)
    }

    /// The word the voice is at, in the whole sentence.
    mutating func heard(_ said: NSRange) -> NSRange? {
        guard said.location != NSNotFound, said.length > 0,
              from + said.location + said.length <= (sentences[index] as NSString).length else { return nil }
        at = from + said.location
        return NSRange(location: at, length: said.length)
    }

    /// To another sentence, the first at the least. False past the last.
    mutating func step(_ by: Int) -> Bool {
        let to = max(0, index + by)
        guard to < sentences.count else { return false }
        index = to
        at = 0
        return true
    }
}

@MainActor
final class ReadAloud: NSObject, ObservableObject {
    static let shared = ReadAloud()
    static let speeds: [Double] = [0.75, 1, 1.25, 1.5, 2]
    private static let speedKey = "aloud.speed"

    /// The tab being read, playing or paused.
    @Published private(set) var tab: Tab?
    @Published private(set) var playing = false
    @Published var speed = ReadAloud.speeds.first { $0 == Store.settings.object(forKey: ReadAloud.speedKey) as? Double } ?? 1 {
        didSet {
            guard speed != oldValue else { return }
            Store.settings.set(speed, forKey: Self.speedKey)
            // A voice keeps the speed it was set going at.
            if playing { say() }
        }
    }

    private var text: AloudText?
    private var voice: AVSpeechSynthesisVoice?
    private var asked = 0
    /// What is being said. One that was cut short still says that it finished,
    /// so only this one is listened to.
    private var current: AVSpeechUtterance?
    private lazy var synthesizer: AVSpeechSynthesizer = {
        let made = AVSpeechSynthesizer()
        made.delegate = self
        return made
    }()

    /// `tab`'s selection, or its page from what is in view. `none` when there
    /// is no text on it.
    func read(_ tab: Tab, none: @escaping @MainActor () -> Void) {
        stop()
        guard let page = tab.builtPage else { return }
        asked += 1
        let ask = asked
        page.run(Reader.tools + Self.script + "window.__yabAloud.open();", in: .yab, gesture: false) { [weak self, weak tab] value in
            guard let self, ask == self.asked, let tab, tab.builtPage != nil else { return }
            guard let text = AloudText(try? value.get()) else { none(); return }
            self.text = text
            voice = Self.voice(for: text)
            self.tab = tab
            playing = true
            say()
            mark(near: true)
        }
    }

    func toggle() {
        guard tab != nil else { return }
        playing.toggle()
        // Not the synthesizer's own pause, which holds on to the speed.
        if playing { say() } else { hush() }
    }

    /// Back a sentence, or on one.
    func step(_ by: Int) {
        guard text?.step(by) == true else { stop(); return }
        if playing { say() }
        mark(near: true)
    }

    func stop() {
        asked += 1
        guard let was = tab else { return }
        hush()
        tab = nil
        text = nil
        playing = false
        was.builtPage?.run("window.__yabAloud && window.__yabAloud.stop();", in: .yab, gesture: false)
    }

    /// `tab` has another document, or none.
    func left(_ tab: Tab) {
        if self.tab === tab { stop() }
    }

    private func say() {
        hush()
        guard let words = text?.begin() else { return }
        let utterance = AVSpeechUtterance(string: words)
        utterance.voice = voice
        utterance.rate = Self.rate(speed)
        // A check is read in silence.
        if Store.testing || Store.unitTests { utterance.volume = 0 }
        current = utterance
        synthesizer.speak(utterance)
    }

    private func hush() {
        guard current != nil else { return }
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// The sentence marked on the page, and `word` in it. `near` brings it
    /// into view even when the person had scrolled away.
    private func mark(_ word: NSRange? = nil, near: Bool = false) {
        guard let text, let tab, let page = tab.builtPage else { return }
        let from = word?.location ?? 0, to = from + (word?.length ?? 0)
        // Not as the person's own gesture, which every word would renew.
        page.run("!!window.__yabAloud && window.__yabAloud.mark(\(text.index), \(from), \(to), \(near));", in: .yab, gesture: false) { [weak self, weak tab] answer in
            // No answer is a page too busy to say. A no is another page.
            guard let self, let tab, (try? answer.get()) as? Bool == false else { return }
            left(tab)
        }
    }

    private func heard(_ id: ObjectIdentifier, _ said: NSRange) {
        guard let current, ObjectIdentifier(current) == id, let word = text?.heard(said) else { return }
        mark(word)
    }

    private func finished(_ id: ObjectIdentifier) {
        guard let current, ObjectIdentifier(current) == id else { return }
        self.current = nil
        guard text?.step(1) == true else { stop(); return }
        say()
        mark()
    }

    // MARK: - the voice

    /// The voice's own scale runs from 0 to 1 and isn't a multiple of
    /// anything: these are the places on it that take as much less time as
    /// they say, measured on Samantha.
    nonisolated static func rate(_ speed: Double) -> Float {
        switch speed {
        case 0.75: 0.25
        case 1.25: 0.54
        case 1.5: 0.59
        case 2: 0.67
        default: AVSpeechUtteranceDefaultSpeechRate
        }
    }

    /// The better voice of the page's language, if the person has downloaded
    /// one. Siri's is left out: it says every word is being said the moment it
    /// begins, so there would be no following it.
    private static func voice(for text: AloudText) -> AVSpeechSynthesisVoice? {
        let sample = String(text.sentences.prefix(40).joined(separator: " ").prefix(2_000))
        let tag = language(page: text.language, sample: sample, own: AVSpeechSynthesisVoice.currentLanguageCode())
        guard let usual = AVSpeechSynthesisVoice(language: tag) else { return nil }
        let better = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language == usual.language && $0.quality != .default && $0.identifier.hasPrefix("com.apple.voice.")
        }
        return better.max { $0.quality.rawValue < $1.quality.rawValue } ?? usual
    }

    /// The language to read in: the page's word for it where the text agrees,
    /// or is too short to tell, and otherwise the text's. With no country said,
    /// the person's own, if it is their language.
    nonisolated static func language(page: String, sample: String, own: String) -> String {
        func base(_ tag: String) -> String? { Locale.Language(identifier: tag).languageCode?.identifier }
        let heard = sample.utf16.count < 40 && !page.isEmpty ? nil : NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue
        let tag = heard.flatMap { base($0) == base(page) ? nil : $0 } ?? (page.isEmpty ? own : page)
        // The Mac takes this one for the simplified.
        if tag == "zh-Hant" { return "zh-TW" }
        return Locale.Language(identifier: tag).region == nil && base(tag) == base(own) ? own : tag
    }

    // MARK: - the page

    /// The words, and the marks on them. Run after Reader's script, which
    /// knows where a page's article is.
    ///
    /// Each sentence is kept as places in the page's text nodes. Every unit of
    /// a node is one unit of the sentence, white space included, so nothing
    /// has to be found again.
    static let script = #"""
    (function () {
      if (window.__yabAloud) return;
      var NEVER = /^(script|style|noscript|template|textarea|input|select|iframe|object|canvas|video|audio|svg|math)$/;
      var AROUND = /^(nav|aside|footer|dialog|button|pre)$/;
      var ROLES = /^(navigation|complementary|banner|contentinfo|search|dialog|alertdialog|menu|menubar|toolbar|tablist|button)$/;
      var SAID = /[\p{L}\p{N}]/u;
      // Kept clear at the top, where sites have a bar, and at the foot, where
      // Yab has its own.
      var TOP = 64, FOOT = 72;
      var list = [], shown = -1, node = null, away = false, ours = 0, url = '', ears = null, sheet = null;

      function here() { return location.href.split('#')[0]; }

      function page() {
        var articles = document.getElementsByTagName('article');
        return window.__yabReader.article() || document.querySelector('main, [role="main"]') ||
          (articles.length === 1 ? articles[0] : document.body);
      }

      function gather(root, range) {
        var text = '', parts = [], words, unpicked = getComputedStyle(root).webkitUserSelect === 'none';
        var language = (root.closest('[lang]') || document.documentElement).lang || '';
        try { words = new Intl.Segmenter(language || undefined, { granularity: 'sentence' }); }
        catch (e) { words = new Intl.Segmenter(undefined, { granularity: 'sentence' }); }

        // A block's end is a sentence's.
        function flush() {
          if (SAID.test(text)) {
            for (var piece of words.segment(text)) {
              var said = piece.segment.trim();
              if (SAID.test(said)) list.push({ text: said, at: piece.index + piece.segment.length - piece.segment.trimStart().length, parts: parts });
            }
          }
          text = '';
          parts = [];
        }
        function take(n, style) {
          if (style.visibility !== 'visible' || (range && !range.intersectsNode(n))) return;
          var from = range && n === range.startContainer ? range.startOffset : 0;
          var to = range && n === range.endContainer ? range.endOffset : n.length;
          if (from >= to) return;
          var data = n.data.slice(from, to);
          parts.push({ node: n, from: from, at: text.length, length: data.length });
          // A line's end in the source is a space, and ends no sentence.
          text += /^(pre|break)/.test(style.whiteSpace) ? data : data.replace(/[\t\n\r\f]/g, ' ');
        }
        function enter(el) {
          var tag = el.localName;
          if (NEVER.test(tag) || el.getAttribute('aria-hidden') === 'true') return;
          if (range ? !range.intersectsNode(el) : AROUND.test(tag) || ROLES.test(el.getAttribute('role'))) return;
          // A footnote's number, the site over Reading Mode's title, and a
          // table of facts.
          if ((tag === 'sup' && /^\s*\[.*\]\s*$/.test(el.textContent)) || el.classList.contains('yab-from')) return;
          if (!range && tag === 'table' && el.querySelector('th')) return;
          if (tag === 'br') return flush();
          var style = getComputedStyle(el);
          if (style.display === 'none') return;
          // Not for picking, as an Edit beside a heading, or for screen
          // readers alone.
          if (!range && ((!unpicked && style.webkitUserSelect === 'none') || (style.position === 'absolute' && el.offsetWidth <= 1))) return;
          var block = !/^(inline|contents|ruby)/.test(style.display);
          if (block) flush();
          walk(el, style);
          if (block) flush();
        }
        function walk(el, style) {
          var inside = range ? el.childNodes : el.shadowRoot ? el.shadowRoot.childNodes
            : el.localName === 'slot' ? el.assignedNodes({ flatten: true }) : el.childNodes;
          for (var n of inside) {
            if (n.nodeType === 3) take(n, style);
            else if (n.nodeType === 1) enter(n);
          }
        }
        walk(root, getComputedStyle(root));
        flush();
        return language;
      }

      // Units `from` to `to` of a sentence, as they lie on the page now.
      function ranges(i, from, to) {
        var s = list[i], out = [];
        from += s.at;
        to += s.at;
        for (var p of s.parts) {
          var a = Math.max(from, p.at), b = Math.min(to, p.at + p.length);
          if (a >= b || !p.node.isConnected) continue;
          try {
            var r = new Range();
            r.setStart(p.node, p.from + a - p.at);
            r.setEnd(p.node, p.from + b - p.at);
            var box = r.getBoundingClientRect();
            if (box.width || box.height) out.push(r);
          } catch (e) {} // The page has shortened it.
        }
        return out;
      }

      // WebKit paints a highlight out only when it is cleared, not when it is
      // replaced (Find.swift).
      function put(name, found, priority) {
        var old = CSS.highlights.get(name);
        if (old) old.clear();
        CSS.highlights.delete(name);
        if (!found.length) return;
        if (!sheet) {
          sheet = new CSSStyleSheet();
          sheet.replaceSync('::highlight(yab-aloud){background-color:rgba(255,204,0,.28)}' +
            '::highlight(yab-aloud-word){background-color:rgb(255,204,0);color:rgb(0,0,0)}');
        }
        for (var r of found) {
          var root = r.startContainer.getRootNode();
          try { if (!root.adoptedStyleSheets.includes(sheet)) root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet]; } catch (e) {}
        }
        var made = new Highlight(...found);
        made.priority = priority;
        CSS.highlights.set(name, made);
      }

      function scroller(el) {
        for (; el && el !== document.body && el !== document.documentElement; el = el.parentElement || el.getRootNode().host) {
          if (el.scrollHeight > el.clientHeight + 4 && /auto|scroll|overlay/.test(getComputedStyle(el).overflowY)) return el;
        }
        return document.scrollingElement || document.documentElement;
      }

      // Followed until the person scrolls away, and again once what is being
      // read is back in view.
      function follow(range) {
        var box = range.getBoundingClientRect();
        node = range.startContainer;
        if (box.top >= TOP && box.bottom <= innerHeight - FOOT) { away = false; return; }
        if (away || performance.now() < ours) return;
        ours = performance.now() + 1000;
        var still = document.hidden || matchMedia('(prefers-reduced-motion: reduce)').matches;
        scroller(node.parentElement).scrollBy({ top: box.top - innerHeight / 3, behavior: still ? 'instant' : 'smooth' });
      }

      function stop() {
        if (ears) ears.abort();
        ears = null;
        put('yab-aloud', []);
        put('yab-aloud-word', []);
        list = [];
        shown = -1;
        node = null;
      }

      function open() {
        stop();
        var picked = getSelection(), range = picked.rangeCount && !picked.isCollapsed ? picked.getRangeAt(0) : null, root, language = '';
        if (range) {
          root = range.commonAncestorContainer;
          if (root.nodeType !== 1) root = root.parentElement || root.host || document.documentElement;
          language = gather(root, range);
        }
        if (!list.length) {
          range = null;
          root = page();
          if (root) language = gather(root, null);
        }
        if (!list.length) return null;
        // From where the person is on the page.
        var first = range ? 0 : list.findIndex(function (s, i) {
          var found = ranges(i, 0, s.text.length);
          return found.length && found[found.length - 1].getBoundingClientRect().bottom > 0;
        });
        url = here();
        away = false;
        ours = 0;
        ears = new AbortController();
        var how = { capture: true, passive: true, signal: ears.signal };
        window.addEventListener('wheel', function () { away = true; }, how);
        document.addEventListener('scroll', function (e) {
          if (node && performance.now() > ours && e.target.contains(node)) away = true;
        }, how);
        // Gone back to, the page would still have its marks.
        window.addEventListener('pagehide', stop, how);
        return { sentences: list.map(function (s) { return s.text; }), first: Math.max(0, first), language: language };
      }

      window.__yabAloud = {
        open: open,
        stop: stop,
        // False when the words are no longer on the page and it has moved on
        // to another address, as an app of a site does.
        mark: function (i, from, to, near) {
          if (!list[i]) return false;
          if (near) { away = false; ours = 0; }
          var sentence = ranges(i, 0, list[i].text.length), word = ranges(i, from, to);
          if (i !== shown || !sentence.length) put('yab-aloud', sentence, 0);
          shown = i;
          put('yab-aloud-word', word, 1);
          if (!sentence.length) return here() === url;
          follow(word[0] || sentence[0]);
          return true;
        }
      };
    })();
    """#
}

extension ReadAloud: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        DispatchQueue.main.async { MainActor.assumeIsolated { ReadAloud.shared.heard(id, characterRange) } }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        DispatchQueue.main.async { MainActor.assumeIsolated { ReadAloud.shared.finished(id) } }
    }
}

extension Browser {
    /// A page that isn't the one being read.
    var canReadAloud: Bool {
        guard let tab = active, !tab.isBlank, !tab.bench, tab.builtPage != nil else { return false }
        return ReadAloud.shared.tab !== tab
    }

    func readAloud() {
        guard canReadAloud, let tab = active else { return }
        ReadAloud.shared.read(tab) { [weak self] in self?.toaster.pop("No text to read on this page") }
    }
}

/// The voice's dock at the page's foot, in Measure's plate (MeasureDock.swift).
struct AloudDock: View {
    @ObservedObject var tab: Tab
    @ObservedObject var aloud: ReadAloud

    private var hud: HUD.Surface { HUD.surface(over: tab.under) }

    var body: some View {
        HStack(spacing: 4) {
            button("backward.end.fill", "Previous Sentence") { aloud.step(-1) }
            button(aloud.playing ? "pause.fill" : "play.fill", aloud.playing ? "Pause" : "Play") { aloud.toggle() }
            button("forward.end.fill", "Next Sentence") { aloud.step(1) }
            Menu {
                Picker("Speed", selection: $aloud.speed) {
                    ForEach(ReadAloud.speeds, id: \.self) { Text(Self.words($0)).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(Self.words(aloud.speed)).monospacedDigit()
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.yab(.quiet, .regular, surface: hud))
            .fixedSize()
            .accessibilityLabel("Speed")
            .accessibilityValue(Self.words(aloud.speed))
            .keyTip("Speed", side: .above)
            button("xmark", "Stop Reading Aloud") { aloud.stop() }
        }
        .padding(4)
        .fixedSize()
        .background { HUD.plate(MeasureDock.corner, surface: hud) }
        .environment(\.colorScheme, hud == .light ? .light : .dark)
        .environment(\.hudSurface, hud)
    }

    static func words(_ speed: Double) -> String { "\(speed.formatted())×" }

    private func button(_ symbol: String, _ title: String, act: @escaping () -> Void) -> some View {
        Button(action: act) { Symbol(symbol, size: 11) }
            .buttonStyle(.yab(.quiet, .regular, surface: hud, icon: .square))
            .focusable(false)
            .accessibilityLabel(title)
            .keyTip(title, side: .above)
    }
}

/// Read Aloud in the View menu, a view of its own to follow the voice.
struct ReadAloudMenu: View {
    let browser: Browser
    @ObservedObject private var aloud = ReadAloud.shared

    var body: some View {
        item(.readAloud)
        if aloud.tab != nil {
            item(aloud.playing ? .pauseReadingAloud : .resumeReadingAloud)
            item(.stopReadingAloud)
        }
    }

    private func item(_ command: Command) -> some View {
        Button(command.title) { command.run(in: browser) }
            .disabled(!command.available(in: browser))
    }
}
