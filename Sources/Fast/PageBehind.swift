import AppKit

/// Yab gone behind another app. A page's hover ends there: its tooltip is a
/// panel over every window, and its engine is told nothing when the app under
/// the pointer changes, so it went on naming what it last had there, over the
/// other app's window (row 2960, #1047).
@MainActor
final class PageBehind {
    static let shared = PageBehind()

    private var away = false
    private var watches: [Any] = []

    /// No page may show a tip or a link: another app is in front, and no
    /// panel of Yab's that takes the keys without bringing it forward is up.
    var quiet: Bool { away && NSApp.keyWindow == nil }

    private init() {
        let center = NotificationCenter.default
        watches = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.left() }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.away = false }
            },
        ]
    }

    /// From launch on: made at the first hover, it would have missed the app going behind.
    static func start() { _ = shared }

    private func left() {
        away = true
        // WebKit's pages hear it through their own tracking (PageHoverTracking).
        ChromiumProcess.shared.livePages.forEach { $0.appLeft() }
        LinkStatus.shared.clear()
    }

    /// A pointer's leave, at a point outside `page`: an engine may take one
    /// inside it for a move there.
    static func exit(of page: NSView, flags: NSEvent.ModifierFlags = [], at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> NSEvent? {
        let outside = page.convert(NSPoint(x: page.bounds.minX - 1, y: page.bounds.minY - 1), to: nil)
        return NSEvent.enterExitEvent(with: .mouseExited, location: outside, modifierFlags: flags, timestamp: time,
                                      windowNumber: page.window?.windowNumber ?? 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
    }
}
