import AppKit
import SwiftUI

// Live clips: one part of a page, out of the browser in a small window that
// stays over every other app. A score, a build's status, a chart.
//
// It isn't a picture. The page is open again, with the same sign-ins and at
// the width it was picked at, and the window shows only the part that was
// picked, at its own size. So it goes on updating and its buttons work. A link
// in it opens as a tab.
//
// The part is found again by its selector twice a second, so it stays in the
// window when what is above it on the page grows or goes.

@MainActor
final class LiveClip: NSObject, NSWindowDelegate, ObservableObject {
    private(set) static var all: [LiveClip] = []
    private static var keys: Any?

    /// How often the page is loaded again, for one that doesn't update by
    /// itself. In minutes, zero for never.
    static let intervals = [0, 1, 5, 30]

    let tab: Tab
    let selector: String
    let label: String
    private let address: URL
    /// Where the sign-ins the page is open with are.
    private let space: UUID
    let panel: NSPanel
    @Published var minutes = 0 {
        didSet { if minutes != oldValue { loadedAt = Date() } }
    }

    private weak var browser: Browser?
    /// The page's own size, as it was in the browser.
    private let viewport: CGSize
    /// Where the part was when it was picked, for when it can't be found.
    private let first: CGRect
    private let sight = ClipSight()
    private let wait = NSProgressIndicator()
    private var clock: Timer?
    private var loadedAt = Date()
    private let madeAt = Date()
    private var asking: Date?
    private(set) var found = false

    static func of(_ tab: Tab?) -> LiveClip? { tab.flatMap { tab in all.first { $0.tab === tab } } }

    /// The part `box` of `source`'s page, in points of its view.
    static func make(from source: Tab, selector: String, label: String, box: CGRect, in browser: Browser) {
        guard let page = source.builtPage, let url = source.address, page.bounds.width > 0 else { return }
        let tab = Tab(shy: source.shy, configuration: Web.configuration(shy: source.shy, store: source.store), engine: source.engineKind)
        browser.prepare(tab)
        browser.outside.append(tab)
        let clip = LiveClip(tab: tab, address: url, selector: selector, label: label, first: box, viewport: page.bounds.size, browser: browser)
        all.append(clip)
        listen()
        // Links are heard before the page has them, as a linked tile's are.
        tab.tileRole = .links
        tab.go(to: url)
        tab.mute(true)
        clip.show()
    }

    /// The size a clip's part is shown at: its own, but never a sliver, nor
    /// more than the page has in view.
    nonisolated static func size(of box: CGSize, in viewport: CGSize) -> CGSize {
        CGSize(width: min(viewport.width, max(180, box.width)).rounded(.up),
               height: min(viewport.height, max(60, box.height)).rounded(.up))
    }

    /// Where the page lies behind the opening for `box` to be at its corner.
    /// Never past the page's own edge, which would show nothing.
    nonisolated static func origin(for box: CGRect, showing size: CGSize, of viewport: CGSize) -> CGPoint {
        CGPoint(x: -max(0, min(box.minX, viewport.width - size.width)).rounded(.down),
                y: -max(0, min(box.minY, viewport.height - size.height)).rounded(.down))
    }

    private init(tab: Tab, address: URL, selector: String, label: String, first: CGRect, viewport: CGSize, browser: Browser) {
        self.tab = tab
        self.address = address
        space = browser.spaceID
        self.selector = selector
        self.label = label
        self.first = first
        self.viewport = viewport
        self.browser = browser
        let size = Self.size(of: first.size, in: viewport)
        panel = DocumentPiPPanel(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height + ClipBar.height),
                                 styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        super.init()
        panel.delegate = self
        panel.title = label
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.backgroundColor = Palette.NS.ground
        panel.contentMinSize = NSSize(width: 180, height: 60 + ClipBar.height)
        panel.contentMaxSize = NSSize(width: viewport.width, height: viewport.height + ClipBar.height)
    }

    private func show() {
        let content = NSView(frame: NSRect(origin: .zero, size: panel.contentLayoutRect.size))
        content.frame.size = panel.contentView?.frame.size ?? content.frame.size
        let bar = ClipBarHost(rootView: ClipBar(clip: self, tab: tab))
        bar.sizingOptions = []
        bar.safeAreaRegions = []
        bar.frame = NSRect(x: 0, y: content.bounds.height - ClipBar.height, width: content.bounds.width, height: ClipBar.height)
        bar.autoresizingMask = [.width, .minYMargin]
        sight.frame = NSRect(x: 0, y: 0, width: content.bounds.width, height: content.bounds.height - ClipBar.height)
        sight.autoresizingMask = [.width, .height]
        let page = tab.page
        page.autoresizingMask = []
        page.frame = CGRect(origin: Self.origin(for: first, showing: sight.bounds.size, of: viewport), size: viewport)
        // Not shown until the part is in place: the top of the page is not
        // what was picked.
        page.alphaValue = 0
        sight.addSubview(page)
        wait.style = .spinning
        wait.controlSize = .small
        wait.frame = NSRect(x: sight.bounds.midX - 8, y: sight.bounds.midY - 8, width: 16, height: 16)
        wait.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        sight.addSubview(wait)
        wait.startAnimation(nil)
        content.addSubview(sight)
        content.addSubview(bar)
        panel.contentView = content

        let room = (browser.flatMap { BrowserWindows.shared.window(for: $0) }?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let step = CGFloat((Self.all.count - 1) % 8) * 32
        panel.setFrameOrigin(NSPoint(x: max(room.minX, room.maxX - panel.frame.width - 24 - step), y: min(room.minY + 24 + step, max(room.minY, room.maxY - panel.frame.height))))
        panel.orderFrontRegardless()
        clock = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        if minutes > 0, Date().timeIntervalSince(loadedAt) >= Double(minutes) * 60 { reload() }
        if let asking, Date().timeIntervalSince(asking) < 3 { return }
        guard let page = tab.builtPage else { return }
        asking = Date()
        page.run(Self.locate(selector), in: .yab, gesture: false) { [weak self] answer in
            let value = try? answer.get()
            guard let self else { return }
            asking = nil
            place(Self.box(value, across: viewport.width))
        }
    }

    private func place(_ box: CGRect?) {
        guard let page = tab.builtPage, page.superview === sight else { return }
        if let box {
            if !found {
                found = true
                // A tile can have a zoom of its own; here the page has its
                // site's, and the part that size.
                let size = Self.size(of: box.size, in: viewport)
                if size != sight.bounds.size { panel.setContentSize(CGSize(width: size.width, height: size.height + ClipBar.height)) }
            }
            let origin = Self.origin(for: box, showing: sight.bounds.size, of: viewport)
            if page.frame.origin != origin || page.frame.size != viewport { page.frame = CGRect(origin: origin, size: viewport) }
        } else if !found, Date().timeIntervalSince(madeAt) < 15 {
            return
        }
        if page.alphaValue == 0 {
            page.alphaValue = 1
            wait.stopAnimation(nil)
            wait.removeFromSuperview()
        }
    }

    /// The part's box in the page's view, brought into view if it isn't. The
    /// page itself doesn't scroll, only what scrolls in it: the part would
    /// leave the window.
    static func locate(_ selector: String) -> String {
        """
        (function (s) {
          var el = null;
          try { el = document.querySelector(s); } catch (e) {}
          if (!el) return null;
          document.documentElement.style.setProperty('overflow', 'hidden', 'important');
          var r = el.getBoundingClientRect();
          if (!r.width || !r.height) return null;
          if (r.top < -1 || r.left < -1 || r.top + Math.min(r.height, innerHeight) > innerHeight + 1) {
            el.scrollIntoView({ block: r.height < innerHeight * 0.8 ? 'center' : 'start', inline: 'nearest', behavior: 'instant' });
            r = el.getBoundingClientRect();
          }
          return [r.left, r.top, r.width, r.height, innerWidth];
        })(\(BoostScript.json(selector)))
        """
    }

    /// What the page answered, in points of a view `width` wide. By the page's
    /// own width and not its zoom, which a tile can be drawn at in two ways.
    nonisolated static func box(_ value: Any?, across width: CGFloat) -> CGRect? {
        let numbers = (value as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
        guard numbers.count == 5, numbers.allSatisfy(\.isFinite), numbers[2] > 0, numbers[3] > 0, numbers[4] > 0 else { return nil }
        let scale = Double(width) / numbers[4]
        return CGRect(x: numbers[0] * scale, y: numbers[1] * scale, width: numbers[2] * scale, height: numbers[3] * scale)
    }

    func reload() {
        loadedAt = Date()
        // A button in the part can have led the page elsewhere.
        if tab.address?.absoluteString.split(separator: "#").first == address.absoluteString.split(separator: "#").first {
            tab.reload()
        } else {
            tab.go(to: address)
        }
    }

    /// A link in the clip, or the clip's own page: a tab in the browser.
    func open(_ url: URL?) {
        guard let browser, let url = url ?? tab.address else { return }
        if !tab.shy, browser.spaceID != space, browser.spaces.contains(where: { $0.id == space }) { browser.switchSpace(to: space) }
        browser.open(url, foreground: true, from: tab.shy ? tab : nil)
        BrowserWindows.shared.window(for: browser)?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() { panel.close() }

    static func closeAll(of browser: Browser) {
        for clip in all where clip.browser === browser { clip.close() }
    }

    func windowWillClose(_ notification: Notification) {
        clock?.invalidate()
        clock = nil
        Self.all.removeAll { $0 === self }
        browser?.letGo(outside: tab)
    }

    /// ⌘W in a clip closes the clip, not the browser's tab.
    private static func listen() {
        guard keys == nil else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = event.window, let clip = all.first(where: { $0.panel === window }),
                  Keymap.shared.matches(event, .closeTab) || Keymap.shared.matches(event, .closeWindow) else { return event }
            clip.close()
            return nil
        }
    }
}

/// The opening the page is seen through, measured from the top as the page is.
private final class ClipSight: NSView {
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }
}

/// The clip is seldom the key window, and its buttons still work at the first
/// press.
private final class ClipBarHost: NSHostingView<ClipBar> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct ClipBar: View {
    static let height: CGFloat = 28

    @ObservedObject var clip: LiveClip
    @ObservedObject var tab: Tab
    @State private var over = false

    var body: some View {
        HStack(spacing: 0) {
            Text(clip.label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .allowsHitTesting(false)
            if over {
                Menu {
                    Button("Refresh Now") { clip.reload() }
                    Divider()
                    Picker("Refresh", selection: $clip.minutes) {
                        ForEach(LiveClip.intervals, id: \.self) { Text(Self.words($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Refresh")
                .keyTip("Refresh")
                button("arrow.up.right", "Open Page") { clip.open(nil) }
                button("xmark", "Close Clip") { clip.close() }
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.muted)
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .background(Palette.ground)
        .contentShape(Rectangle())
        .onHover { over = $0 }
    }

    static func words(_ minutes: Int) -> String {
        switch minutes {
        case 0: "Never"
        case 1: "Every Minute"
        default: "Every \(minutes) Minutes"
        }
    }

    private func button(_ symbol: String, _ title: String, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(title)
        .keyTip(title)
    }
}

extension Browser {
    /// A web page a clip can be taken of.
    var canClip: Bool {
        guard let tab = active, !tab.isBlank, !tab.bench, tab.builtPage != nil else { return false }
        return ["http", "https", "file"].contains(tab.address?.scheme?.lowercased() ?? "")
    }

    /// What was pointed at, or the box round it when it is only a word or an
    /// icon, out as a clip.
    func clip(_ selector: String, label: String, in tab: Tab) {
        tab.page.runInYab("window.__yabVeil && window.__yabVeil.block(\(BoostScript.json(selector)))") { [weak self, weak tab] value in
            guard let self, let tab, let page = tab.builtPage, let found = value as? [String: Any],
                  let selector = found["selector"] as? String, let box = LiveClip.box(found["at"], across: page.bounds.width) else { return }
            LiveClip.make(from: tab, selector: selector, label: label, box: box, in: self)
        }
    }
}
