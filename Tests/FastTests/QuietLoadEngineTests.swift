import AppKit
import Testing
@testable import Fast

/// Both engines ask the browser how to handle a main-frame request.
@MainActor @Suite(.serialized)
struct QuietLoadEngineTests {
    private final class Page: NSView, PageHandle {
        let engine: PageEngineKind
        weak var events: (any PageEvents)?
        weak var stateEvents: (any PageStateEvents)?
        var url: URL?
        var committedURL: URL? { historyEntry?.url }
        var historyEntry: PageHistoryEntry?
        var title: String?
        var isLoading = false
        var estimatedProgress = 0.0
        var canGoBack = false
        var canGoForward = false
        var pageZoom: CGFloat = 1
        var magnification: CGFloat = 1
        var themeColor: NSColor?
        var lastInput: TimeInterval?
        var contentProcess: pid_t? { nil }
        var gpuProcess: pid_t? { nil }
        var captureStatus = PageCaptureStatus(camera: .none, microphone: .none, screen: .none)
        var requests: [URLRequest] = []
        var stops = 0
        var reloads = 0

        init(_ kind: PageEngineKind) { engine = kind; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        func emit(_ state: PageStateChange) { stateEvents?.page(self, changed: state) }
        func navigate(to request: URLRequest) { requests.append(request) }
        func navigate(html: String, base: URL?) { }
        func reload(fromOrigin: Bool) { reloads += 1 }
        func stopLoading() { stops += 1 }
        func navigateBack() { }
        func navigateForward() { }
        func retire(call: Bool, pictureInPicture: Bool) {
            stateEvents = nil
            events = nil
            removeFromSuperview()
        }
        func childFrames(_ done: @escaping @MainActor ([PageFrame]) -> Void) { done([]) }
        func snapshot(_ shot: PageShot, done: @escaping @MainActor (NSImage?, Error?) -> Void) { done(nil, PageShotFailed()) }
        func pdf(rect: CGRect?, done: @escaping @MainActor (Result<Data, Error>) -> Void) { done(.failure(PageShotFailed())) }
        func evaluate(_ script: PageCode, in world: PageWorld, frame: PageFrame?, gesture: Bool,
                      done: (@MainActor (Result<Any?, Error>) -> Void)?) { done?(.success(nil)) }
        func evaluate(_ script: PageCode, in world: PageWorld, frame: PageFrame?, gesture: Bool) async throws -> Any? { nil }
        func agentClick(x: Double, y: Double, flags: NSEvent.ModifierFlags) -> Bool { false }
        func agentHover(x: Double, y: Double) -> Bool { false }
        func agentDrag(from: CGPoint, to: CGPoint, done: @escaping @MainActor (Bool) -> Void) { done(false) }
        func insertAgentText(_ text: String) { }
        func sendAgentKeys(_ strokes: [PageKey]) { }
        func setCameraCapture(_ state: PageMediaState) { }
        func setMicrophoneCapture(_ state: PageMediaState) { }
        func stopDisplayCapture() { }
        func killContent() { }
    }

    @Test func bothEnginesHonorDownloadIntentWithoutReplayingTheRequest() {
        _ = NSApplication.shared
        let browser = Browser(windowID: UUID())
        // A public literal avoids DNS and local-network policy probes.
        let url = URL(string: "https://1.1.1.1/quiet-load-fixture")!
        for engine in [PageEngineKind.chromium, .webKit] {
            for download in [false, true] {
                let page = Page(engine)
                page.url = url
                let action = PageAction(request: URLRequest(url: url), kind: .linkActivated, targetIsMainFrame: true,
                                        source: nil, modifierFlags: [], buttonNumber: 0,
                                        shouldPerformDownload: download, userInitiated: true)
                var replies: [PagePolicy] = []
                browser.page(page, decide: action) { replies.append($0) }
                let expected: PagePolicy = download ? .download : .allow
                #expect(replies == [expected])

                if !download {
                    page.isLoading = true
                    browser.page(page, navigation: .started(PageNavigation()))
                }
                #expect(page.requests.isEmpty)
                #expect(page.stops == 0)
                #expect(page.reloads == 0)
                if !download {
                    browser.page(page, navigation: .failed(nil, NSError(domain: "fixture", code: 1), provisional: true))
                }
            }
        }
    }
}
