import AppKit
import SwiftUI

/// Persist action IDs only. Tab titles, addresses and dynamic destinations
/// never enter settings. The actual menu item owns availability and dispatch.
enum TabMenuAction: String, CaseIterable, Identifiable {
    case ask, guide, copy, split, duplicate, close
    case icon, refreshIcon, pin, move, share, rename, mute, closeOthers, closeAfter
    case siteControls, bookmark, markdown, keep, sleep, closeBefore, home, discard
    case muteTab, developer, awake, follow, letter, backHome, copyWindow, moveWindow, newWindow

    var id: String { rawValue }
    static let key = "field.tabMenu"
    static let customize = "Customize Menu…"
    static let short: [Self] = [.ask, .guide, .copy, .split, .duplicate, .close]
    static let original: [Self] = [.pin, .ask, .split, .duplicate, .move, .copy, .share,
        .rename, .home, .icon, .refreshIcon, .mute, .close, .closeOthers, .closeAfter, .discard]

    var label: (title: String, symbol: String) {
        switch self {
        case .ask: ("Ask Agent…", "sparkles")
        case .guide: ("Reading Guide", "highlighter")
        case .copy: ("Copy Link", "link")
        case .split: ("Open as Split", "yab.split.plus")
        case .duplicate: ("Duplicate", "yab.tabs.plus")
        case .close: ("Close", "yab.tab.x")
        case .icon: ("Change Icon…", "face.smiling")
        case .refreshIcon: ("Refresh Site Icon", "arrow.clockwise")
        case .pin: ("Pin", "pin")
        case .move: ("Move to", "arrow.right")
        case .share: ("Share", "yab.share")
        case .rename: ("Rename…", "pencil")
        case .mute: ("Mute Site", "speaker.slash")
        case .closeOthers: ("Close Other Tabs", "broom")
        case .closeAfter: ("Close Tabs Below", "yab.tabs.down")
        case .siteControls: ("Site Controls", "slider.horizontal.2.square")
        case .bookmark: ("Bookmark", "yab.bookmark.plus")
        case .markdown: ("Copy Markdown Link", "markdown")
        case .keep: ("Keep Tab", "anchor")
        case .sleep: ("Put Tab to Sleep", "yab.sleepa")
        case .closeBefore: ("Close Tabs Above", "yab.tabs.up")
        case .home: ("Edit Pinned Page", "yab.page.pen")
        case .discard: ("Close and Don't Keep", "trash")
        case .muteTab: ("Mute Tab", "yab.speakeroff")
        case .developer: ("Developer Mode", "yab.code")
        case .awake: ("Keep Site Awake", "yab.sun")
        case .follow: ("Follow Site in a Folder", "folder.bookmark")
        case .letter: ("Change Letter", "pencil")
        case .backHome: ("Back to Home", "yab.tab.undo")
        case .copyWindow: ("Open Copy in New Window", "yab.window.out")
        case .moveWindow: ("Move to Window", "yab.window.right")
        case .newWindow: ("Move to New Window", "yab.window.plus")
        }
    }

    // Only match the tab menu's own top level. A folder named "Close" in
    // a submenu must never stand in for a command.
    private static let titles = Dictionary(uniqueKeysWithValues: allCases.map { ($0.label.title, $0) })
    static func matching(_ title: String) -> Self? {
        switch title {
        case "Bookmark This Page": return .bookmark
        case "Unpin": return .pin
        case "Don't Keep Tab": return .keep
        case "Unmute Tab": return .muteTab
        case "Turn On Developer Mode", "Turn Off Developer Mode": return .developer
        case _ where title.hasPrefix("Back to "): return .backHome
        case _ where title.hasPrefix("Always Keep ") && title.hasSuffix(" Awake"),
             _ where title.hasPrefix("Let ") && title.hasSuffix(" Sleep"): return .awake
        case "Close and Keep": return .close
        case "Close Reading Guide": return .guide
        case "Unmute Site": return .mute
        case "Separate Tiled Tabs": return .split
        case "Close Tabs to the Left": return .closeBefore
        case "Close Tabs to the Right": return .closeAfter
        case "Edit Kept Page": return .home
        case "Remove from Folder": return .discard
        default: return titles[title]
        }
    }

    var keywords: String {
        switch self {
        case .ask: "ai ask an agent about this tab page chat assistant question"
        case .guide: "ai reading guide skim article highlight passages summary summarize evidence findings numbers sources caveats explain selection argument map 30 90 seconds 5 minutes"
        case .icon: "emoji smiley favicon"
        case .refreshIcon: "reload favicon"
        case .copy: "copy url address"
        case .move: "move to folder space window"
        case .mute, .muteTab: "sound audio"
        default: ""
        }
    }

    var group: Int {
        switch self {
        case .ask, .guide: 0
        case .close, .closeOthers, .closeBefore, .closeAfter, .discard: 2
        default: 1
        }
    }

    @MainActor static var shown: [Self] {
        get {
            guard let saved = Store.settings.stringArray(forKey: key) else { return short }
            var seen = Set<Self>()
            let rows = saved.compactMap(Self.init(rawValue:)).filter { seen.insert($0).inserted }
            return rows.isEmpty && !saved.isEmpty ? short : rows
        }
        set {
            var seen = Set<Self>()
            Store.settings.set(newValue.filter { seen.insert($0).inserted }.map(\.id), forKey: key)
        }
    }

    @MainActor static func move(_ action: Self, to index: Int) {
        var rows = shown
        guard rows.indices.contains(index), let from = rows.firstIndex(of: action), from != index else { return }
        rows.remove(at: from)
        rows.insert(action, at: index)
        shown = rows
    }

    static var schema: [String: Any] {
        ["type": "array", "items": ["type": "string", "enum": allCases.map(\.id)],
         "maxItems": allCases.count, "uniqueItems": true]
    }

    @MainActor static var nativeValue: NativeValue { .array(shown.map { .string($0.id) }) }

    @MainActor static func write(_ value: NativeValue) throws {
        guard case .array(let values) = value else { throw NativeFailure("invalid_arguments", "Expected tab menu actions") }
        let rows = values.compactMap { element -> Self? in
            guard case .string(let id) = element else { return nil }
            return Self(rawValue: id)
        }
        guard Set(rows).count == values.count else { throw NativeFailure("invalid_arguments", "Unknown or repeated tab menu action") }
        shown = rows
    }
}

/// The visible order is a projection, never a mutation of the source menu.
/// A fresh search still visits every handler, even with all rows hidden.
extension ActionMenuList {
    @MainActor static func personalized(_ root: [Line], extras: () -> [Line]) -> [Line] {
        guard let edit = root.first(where: { $0.title == TabMenuAction.customize }) else { return root }
        let order = TabMenuAction.shown
        var available: [TabMenuAction: Line] = [:]
        func collect(_ lines: [Line]) {
            for line in lines {
                if let action = TabMenuAction.matching(line.title), available[action] == nil { available[action] = line }
            }
        }
        collect(root)
        // Kept tabs used the Pin position for Don't Keep Tab. Preserve that
        // position unless the user gave the Keep action a spot of its own.
        if !order.contains(.keep), let keep = available[.keep], keep.title == "Don't Keep Tab" {
            available[.pin] = keep
        }
        if order.contains(where: { available[$0] == nil }) { collect(extras()) }
        var result: [Line] = []
        var last: Int?
        func append(_ line: Line, group: Int) {
            let boundary: Boundary? = last == nil || last == group ? nil : .line
            result.append(Line(id: result.count, title: line.title, image: line.image, keys: line.keys,
                               enabled: line.enabled, checked: line.checked, menu: line.menu, index: line.index,
                               submenu: line.submenu, from: nil, boundary: boundary))
            last = group
        }
        for action in order {
            if let line = available[action] { append(line, group: action.group) }
        }
        append(edit, group: 3)
        return result
    }
}

struct TabMenuSettings: View {
    @State private var filter = ""
    @State private var rows = TabMenuAction.shown
    @FocusState private var focused: TabMenuAction?

    private var hidden: [TabMenuAction] {
        TabMenuAction.allCases.filter {
            !rows.contains($0) && (filter.isEmpty || ActionMenuList.score($0.label.title + " " + $0.keywords, filter) != nil)
        }
    }

    var body: some View {
        Section {
            ForEach(rows) { action in
                row(action, visible: true)
                    .draggable("tab-action:" + action.id)
                    .dropDestination(for: String.self) { items, _ in
                        guard let item = items.first, let source = rows.first(where: { "tab-action:" + $0.id == item }),
                              let index = rows.firstIndex(of: action) else { return false }
                        TabMenuAction.move(source, to: index)
                        return true
                    }
            }
            HStack {
                Button("Short Menu") { TabMenuAction.shown = TabMenuAction.short }.settingsButton()
                Button("Restore Original") { TabMenuAction.shown = TabMenuAction.original }.settingsButton()
            }
            HStack {
                Text("Hidden")
                Spacer()
                TextField("Find action", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
            }
            ForEach(hidden) { action in row(action, visible: false) }
        } header: {
            Text("Customize Tab Menu").settingsAnchor("tab-menu")
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: Store.settings)) { _ in
            let saved = TabMenuAction.shown
            if saved != rows { rows = saved }
        }
    }

    private func row(_ action: TabMenuAction, visible: Bool) -> some View {
        FieldLine(action.label.title, mark: {
            FieldLineMark(symbol: action.label.symbol)
        }, status: {
            if visible {
                Symbol("line.3.horizontal", size: 12)
                    .foregroundStyle(.secondary)
                    .focusable()
                    .focused($focused, equals: action)
                    .accessibilityLabel("Move " + action.label.title)
                    .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                        guard let index = rows.firstIndex(of: action) else { return .ignored }
                        TabMenuAction.move(action, to: index + (key.key == .upArrow ? -1 : 1))
                        return .handled
                    }
            }
        }, end: {
            Button {
                TabMenuAction.shown = visible ? rows.filter { $0 != action } : rows + [action]
            } label: {
                Symbol(visible ? "minus" : "plus", size: 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel((visible ? "Hide " : "Show ") + action.label.title)
        })
        .contentShape(Rectangle())
    }
}
