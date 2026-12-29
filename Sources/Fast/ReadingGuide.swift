import Foundation
import Observation

extension Browser {
    var canGuideReading: Bool {
        active.map { canGuideReading(on: $0) } ?? false
    }

    func canGuideReading(on tab: Tab) -> Bool {
        guard !blank, !inMail, fieldGuest == nil, !tab.gone, !tab.isBlank,
              !tab.paper.pdf, !tab.showsMail, tab.json == nil,
              let scheme = tab.address?.scheme else { return false }
        return ["http", "https", "file"].contains(scheme)
    }

    /// A right-click can be on a background tab. Selection can finish on the
    /// next frame. Never let an interrupted switch toggle a different guide.
    func toggleReadingGuide(on tab: Tab) {
        guard canGuideReading(on: tab), tabs.contains(where: { $0 === tab }) else { return }
        if tab === active { return toggleReadingGuide() }
        let address = tab.address, waking = tab.asleep
        select(tab)
        Task { @MainActor [weak self, weak tab] in
            guard let self, let tab else { return }
            let deadline = ContinuousClock.now + .seconds(1)
            while switchPending == tab.id {
                guard !Task.isCancelled, ContinuousClock.now < deadline else { return }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard active === tab, tab.address == address, readingGuide == nil, canGuideReading else { return }
            openReadingGuide(tab, waitForLoad: waking || tab.loading)
        }
    }

    func toggleReadingGuide() {
        if readingGuide != nil { return closeReadingGuide() }
        guard canGuideReading, let tab = active else { return }
        openReadingGuide(tab, waitForLoad: tab.loading)
    }

    private func openReadingGuide(_ tab: Tab, waitForLoad: Bool) {
        let guide = ReadingGuide(tab: tab)
        readingGuide = guide
        guide.start(waitForLoad: waitForLoad) { [weak self, weak guide] in
            guard let self, self.readingGuide === guide else { return }
            self.closeReadingGuide()
        }
    }

    func closeReadingGuide() {
        guard let guide = readingGuide else { return }
        readingGuide = nil
        guide.stop()
    }
}

/// One instance per open document. No article text or selection is saved.
/// A request token protects a new session from a late stop on the same page.
@Observable @MainActor
final class ReadingGuide {
    struct Map: Decodable {
        let thesis: ReadingPassage?
        let evidence: [ReadingPassage]
        let assumption: ReadingPassage?
        let counter: ReadingPassage?
    }

    struct Snapshot: Decodable {
        let count: Int
        let index: Int
        let words: Int
        let map: Map
        let samples: [ReadingPassage]
    }

    struct Selection: Decodable {
        let term: String
        let context: String
        let definition: String?
    }

    enum Detail: Equatable { case none, map, explanation }
    typealias Request = @MainActor ([String: Any], @escaping @MainActor (Any?) -> Void) -> Void
    typealias Analyze = ([ReadingPassage]) async -> ReadingInference?
    typealias Explain = (String, String) async -> String?

    private(set) weak var tab: Tab?
    private let request: Request
    private let analyze: Analyze
    private let explain: Explain
    private let token = UUID().uuidString
    @ObservationIgnored private var watch: ObservationLoop?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var initialCommit: URL?

    /// Waking a sleeping tab commits the requested document once. Any
    /// other commit, including a reload of the same URL, ends this guide.
    func acceptsInitialCommit(_ address: URL?) -> Bool {
        guard let initialCommit, initialCommit == address else { return false }
        self.initialCommit = nil
        return true
    }

    private(set) var snapshot: Snapshot?
    private(set) var seconds = 30
    private(set) var evidence = false
    private(set) var detail: Detail = .none
    private(set) var inference: ReadingInference?
    private(set) var selection: Selection?
    private(set) var explanation: String?
    private(set) var busy = false
    private(set) var thinking = false
    private(set) var failure: String?

    init(tab: Tab, request: Request? = nil, analyze: @escaping Analyze = ReadingGuideModel.analyze,
         explain: @escaping Explain = ReadingGuideModel.explain) {
        self.tab = tab
        self.analyze = analyze
        self.explain = explain
        self.request = request ?? { [weak tab] message, reply in
            guard let page = tab?.builtPage else { return reply(nil) }
            page.call(Reader.guide, arguments: ["request": message], in: .yab, gesture: false) { result in
                reply(try? result.get())
            }
        }
    }

    func start(waitForLoad: Bool = false, onLeave: @escaping @MainActor () -> Void) {
        guard let tab, !stopped else { return }
        let address = tab.address, revision = tab.pageRevision, reader = tab.reader
        initialCommit = waitForLoad ? address : nil
        if waitForLoad {
            task = Task { @MainActor [weak self, weak tab] in
                let deadline = ContinuousClock.now + .seconds(15)
                // A cached or local page can finish before its first-paint
                // message. Wait for the matching document, not a paint event.
                while let tab, !Task.isCancelled, tab.address == address, !tab.gone,
                      (tab.builtPage?.url != address || tab.loading || tab.builtPage?.isLoading == true),
                      ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled, let self, !stopped else { return }
                guard let tab, tab.address == address, tab.builtPage?.url == address, !tab.gone else { return onLeave() }
                start(onLeave: onLeave)
            }
            return
        }
        watch = ObservationLoop { [weak tab] in
            guard let tab, tab.address == address, tab.pageRevision == revision, tab.reader == reader
            else { return onLeave() }
        }
        update("start")
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        watch?.cancel()
        watch = nil
        dismissDetail()
        request(["action": "stop", "token": token]) { _ in }
    }

    func choose(_ seconds: Int) {
        guard [30, 90, 300].contains(seconds), !busy, !stopped else { return }
        self.seconds = seconds
        update("time")
    }

    func setEvidence(_ enabled: Bool) {
        guard !busy, !stopped else { return }
        evidence = enabled
        update("evidence")
    }

    func step(_ delta: Int) { update("step", ["delta": delta]) }
    func jump(_ passage: ReadingPassage) { update("jump", ["id": passage.id]) }

    private func update(_ action: String, _ extra: [String: Any] = [:]) {
        send(action, extra) { (guide: ReadingGuide, value: Snapshot?) in
            guide.snapshot = value
            guard value != nil else {
                guide.dismissDetail()
                guide.failure = action == "start" ? "No readable article found." : "The article changed. Reopen the guide."
                return
            }
            guide.failure = nil
        }
    }

    private func send<Value: Decodable>(_ action: String, _ extra: [String: Any] = [:],
                                        receive: @escaping @MainActor (ReadingGuide, Value?) -> Void) {
        guard !busy, !stopped else { return }
        busy = true
        var message: [String: Any] = ["action": action, "token": token, "seconds": seconds, "evidence": evidence]
        message.merge(extra) { current, _ in current }
        request(message) { [weak self] result in
            guard let self, !self.stopped else { return }
            self.busy = false
            guard let object = result as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: object) else { return receive(self, nil) }
            receive(self, try? JSONDecoder().decode(Value.self, from: data))
        }
    }

    func dismissDetail() {
        task?.cancel()
        task = nil
        thinking = false
        detail = .none
        selection = nil
        explanation = nil
    }

    // A single-page site may replace the article at the same URL while the
    // model is answering. The page checks the original nodes and their text.
    private func stillCurrent() async -> Bool {
        guard !stopped, !Task.isCancelled else { return false }
        let valid = await withCheckedContinuation { continuation in
            request(["action": "status", "token": token]) { value in
                continuation.resume(returning: value is [String: Any])
            }
        }
        guard !stopped, !Task.isCancelled else { return false }
        if !valid {
            dismissDetail()
            failure = "The article changed. Reopen the guide."
        }
        return valid
    }

    func showMap() {
        guard !busy, !stopped, snapshot != nil else { return }
        dismissDetail()
        detail = .map
        send("status") { (guide: ReadingGuide, current: Snapshot?) in
            guard guide.detail == .map else { return }
            guard let current else {
                guide.dismissDetail()
                guide.failure = "The article changed. Reopen the guide."
                return
            }
            guide.analyzeMap(current)
        }
    }

    private func analyzeMap(_ snapshot: Snapshot) {
        guard inference == nil, !snapshot.samples.isEmpty else { return }
        thinking = true
        task = Task { [weak self, analyze] in
            let answer = await analyze(snapshot.samples)
            guard let self, await self.stillCurrent() else { return }
            self.thinking = false
            self.inference = answer
        }
    }

    func explainSelection() {
        guard !busy, !stopped else { return }
        dismissDetail()
        detail = .explanation
        send("selection") { (guide: ReadingGuide, selected: Selection?) in
            guard guide.detail == .explanation else { return }
            guard let selected else {
                guide.explanation = "Select a word or phrase in the article, then choose Explain selection."
                return
            }
            guide.selection = selected
            if let definition = selected.definition, !definition.isEmpty {
                guide.explanation = definition
                return
            }
            guide.thinking = true
            guide.task = Task { [weak guide, explain = guide.explain] in
                let answer = await explain(selected.term, selected.context)
                guard let guide, await guide.stillCurrent() else { return }
                guide.thinking = false
                guide.explanation = answer ?? FormModel.why ?? "Couldn’t explain this selection. Try a shorter phrase."
            }
        }
    }
}
