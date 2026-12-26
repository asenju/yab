import AppKit

/// Copy Link to Highlight: the page's address with the selected words in it
/// (`#:~:text=`), as a Chromium browser and Arc copy it. Whoever opens the link lands on
/// the words, marked. The menu's row on both engines, and the field's command.
enum HighlightLink {
    static let title = "Copy Link to Highlight"
    static let id = "YabCopyLinkToHighlight"

    /// The words selected in the page itself, whole at both ends: a text
    /// fragment matches only whole words, so half a word would lead nowhere.
    /// Nothing for a field's own text, or a frame's: the address is the
    /// page's, and a browser looks for the words in the page alone.
    static let selected = """
    (function () {
      var el = document.activeElement;
      if (el && (/^(INPUT|TEXTAREA|IFRAME|FRAME)$/.test(el.tagName) || el.isContentEditable)) return '';
      var s = getSelection();
      if (!s || !s.rangeCount || s.isCollapsed) return '';
      var text = s.toString(), r = s.getRangeAt(0);
      if (!text.trim()) return '';
      // Chinese, Japanese, Thai and the like put no space between words.
      var letter = function (c) { return !!c && /[\\p{L}\\p{N}\\p{M}_]/u.test(c)
        && !/[\\p{Script=Han}\\p{Script=Hiragana}\\p{Script=Katakana}\\p{Script=Thai}\\p{Script=Lao}\\p{Script=Khmer}\\p{Script=Myanmar}]/u.test(c); };
      var head = '', tail = '', from = r.startContainer, to = r.endContainer;
      if (from.nodeType === 3 && letter(text[0]) && letter(from.data[r.startOffset]))
        for (var i = r.startOffset - 1; i >= 0 && letter(from.data[i]); i--) head = from.data[i] + head;
      if (to.nodeType === 3 && letter(text[text.length - 1]) && letter(to.data[r.endOffset - 1]))
        for (var j = r.endOffset; j < to.data.length && letter(to.data[j]); j++) tail += to.data[j];
      return head + text + tail;
    })()
    """

    /// Only a web page has an address another browser can open at the words.
    /// Never a private one: Yab keeps what is copied (Clips), and the words
    /// of a private page must not stay there.
    @MainActor static func offered(on tab: Tab) -> Bool {
        !tab.shy && !tab.isBlank && ["http", "https"].contains(tab.address?.scheme?.lowercased() ?? "")
    }

    static func address(_ url: URL, words: String) -> String {
        AgentClip.fragment(Diary.shareable(url).absoluteString, quote: words)
    }

    /// Reads the words and puts the link on the clipboard. False where the
    /// page has none to link to; the clipboard is then left as it was.
    @MainActor static func copy(from tab: Tab, to board: NSPasteboard = .general, done: @escaping @MainActor (Bool) -> Void) {
        guard offered(on: tab), let page = tab.builtPage, let url = tab.address else { done(false); return }
        page.run(selected, in: .client, gesture: false) { [weak tab] result in
            let words = (try? result.get()) as? String ?? ""
            // The page may have gone elsewhere meanwhile.
            guard let tab, offered(on: tab), tab.address == url,
                  !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { done(false); return }
            board.clearContents()
            board.setString(address(url, words: words), forType: .string)
            done(true)
        }
    }

    /// The same, said in the corner of the window it was asked in.
    @MainActor static func copy(from tab: Tab, saying toaster: Toaster) {
        copy(from: tab) { [weak toaster] copied in
            if copied { toaster?.pop("Link to highlight copied", mark: "link", feedback: .success) }
            else { toaster?.pop("Select text on the page first", mark: "yab.text") }
        }
    }
}

extension Browser {
    /// The field's command and its key. Over ⌘T the selection is known
    /// (watchSelection), and the command waits for one; from ⌘L or a key
    /// the page is asked as it runs.
    var canCopyHighlightLink: Bool {
        guard let tab = peeking ?? active, HighlightLink.offered(on: tab) else { return false }
        guard editing, asked == .tab, peeking == nil else { return true }
        return fieldSelection.map { !$0.text.isEmpty && !$0.editable } ?? false
    }

    func copyHighlightLink() {
        guard let tab = peeking ?? active else { return }
        HighlightLink.copy(from: tab, saying: toaster)
    }
}
