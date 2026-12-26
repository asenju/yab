import AppKit
import SwiftUI

/// Every highlight, by page, the newest first (PageHighlights.swift).
@MainActor
enum HighlightsWindow {
    private(set) static var window: NSWindow?

    /// `noting`: the highlight whose note is to be written.
    static func show(for browser: Browser, noting: UUID? = nil) {
        let window = Self.window ?? make()
        window.contentView = WindowHosting.content(HighlightsView(browser: browser, noting: noting))
        window.makeKeyAndOrderFront(nil)
    }

    private static func make() -> NSWindow {
        let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        made.title = "Highlights"
        made.isReleasedWhenClosed = false
        made.contentMinSize = NSSize(width: 360, height: 240)
        made.backgroundColor = Palette.NS.ground
        made.opensOnActiveSpace()
        made.center()
        window = made
        return made
    }
}

struct HighlightsView: View {
    weak var browser: Browser?
    @ObservedObject var store = PageHighlights.shared
    @State var noting: UUID?
    @State private var words = ""
    @State private var gone: PageHighlight?
    @State private var copied: String?
    @FocusState private var focus: UUID?

    var body: some View {
        let pages = PageHighlights.pages(store.all, matching: words)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Symbol("magnifyingglass", size: 11).foregroundStyle(Palette.muted)
                TextField("Search highlights", text: $words)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(Palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .padding(16)
            if pages.isEmpty {
                Text(store.all.isEmpty ? "No highlights yet" : "No highlights found")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ThreadScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(pages) { page($0) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
            if let gone {
                HStack(spacing: 8) {
                    Text("Highlight deleted")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.muted)
                    Spacer(minLength: 0)
                    Button("Undo") {
                        store.add(gone)
                        self.gone = nil
                    }
                    .buttonStyle(.yab(.secondary, .small))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.ground)
        .onAppear { if let noting { write(noting) } }
        // Its field stays while it is written in, emptied too.
        .onChange(of: focus) { _, id in if let id { noting = id } }
    }

    private func page(_ page: PageHighlights.Page) -> some View {
        let last = page.items[0], host = last.url.host() ?? ""
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Mark(icon: Favicons.shared.pageIcon(last.url) ?? Favicons.shared.cached(host),
                     letter: host.first.map { String($0).uppercased() } ?? "•", size: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(last.title.isEmpty ? Address.pretty(last.url) : last.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                    Text(Address.pretty(last.url))
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                button(copied == page.id ? "checkmark" : "yab.copyframe.doc", "Copy as Markdown") { copy(page.id) }
            }
            ForEach(page.items) { row($0) }
        }
    }

    private func row(_ item: PageHighlight) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Rectangle().fill(Palette.hairline).frame(width: 2)
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    // The window it was opened from may be closed since, or
                    // private, where nothing is marked.
                    let windows = BrowserWindows.shared, open = windows.normalBrowsers
                    (open.first { $0 === browser } ?? open.first { $0 === windows.activeBrowser } ?? open.first)?.openHighlight(item)
                } label: {
                    Text(item.text)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(6)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !item.note.isEmpty || noting == item.id {
                    TextField("Note", text: Binding(get: { item.note }, set: { store.note($0, on: item.id) }), axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                        .focused($focus, equals: item.id)
                        .onSubmit { focus = nil }
                }
            }
            button("square.and.pencil", item.note.isEmpty ? "Add Note" : "Edit Note") { write(item.id) }
            button("trash", "Delete") { gone = store.remove(item.id) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ symbol: String, _ title: String, act: @escaping () -> Void) -> some View {
        Button(action: act) { Symbol(symbol, size: 11) }
            .buttonStyle(.yab(.quiet, .small, icon: .square))
            .accessibilityLabel(title)
            .keyTip(title)
    }

    /// The field first, then the caret in it.
    private func write(_ id: UUID) {
        noting = id
        DispatchQueue.main.async { focus = id }
    }

    /// All of the page's, whatever the search shows.
    private func copy(_ place: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PageHighlights.markdown(store.all.filter { $0.place == place }), forType: .string)
        copied = place
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if copied == place { copied = nil } }
    }
}
