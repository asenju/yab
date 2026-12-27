import Foundation
import Testing
import YabStore
@testable import Fast

@MainActor
@Suite(.serialized)
struct WarmClaudeWriteTests {
    private func makeScript(in dir: URL, body: String) throws -> URL {
        let script = dir.appendingPathComponent("slow-claude")
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }

    private func isolatedWarm(script: URL, fixture: IsolatedProviderConsent, room: String, background: Bool = true) -> WarmClaude {
        let launch = AgentLaunch(cli: "claude", binary: script.path, account: nil, env: ProcessInfo.processInfo.environment)
        return WarmClaude(room: room, idle: 30, background: background, consent: fixture.consent, resolveLaunch: { launch }) { [] }
    }

    @Test func sendingToSlowReaderDoesNotBlockMainThread() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("warm-claude-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = try makeScript(in: dir, body: """
            #!/bin/sh
            sleep 0.7
            IFS= read -r _line
            printf '{"type":"result","result":"ok"}\\n'
            # Stay alive for the next request, as the streaming helper does.
            IFS= read -r _next
            """)
        let room = "agent/test-warm-write-" + UUID().uuidString
        let roomURL = Store.file(room)
        let fixture = IsolatedProviderConsent("claude")
        AIUse.set(.on, in: fixture.settings)

        let warm = isolatedWarm(script: script, fixture: fixture, room: room)
        defer {
            warm.stop()
            fixture.close()
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: roomURL)
        }

        let probe = MainLagProbe()
        probe.start()
        let admission = try #require(AIUse.backgroundPermit(in: fixture.settings))
        // 128 KiB exceeds the macOS kernel pipe buffer, so a synchronous write
        // on the main thread blocks until slow-claude wakes and reads stdin.
        let payload = String(repeating: "x", count: 131_072)
        let answer = await warm.ask(payload, within: 5, admission: admission)
        let maxLag = probe.stop()

        #expect(answer == "ok")
        #expect(maxLag < 0.35, "Main thread stalled for \(maxLag)s while writing to WarmClaude stdin")
    }

    // A running child can still be waiting for the writer's first chunk.
    private func waitForFirstWrite(_ warm: WarmClaude, after count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ConsentAudit.snapshot()["provider.helper-message", default: 0] == count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(warm.running)
        try #require(ConsentAudit.snapshot()["provider.helper-message", default: 0] == count + 1)
    }

    @Test func turningAIOffCancelsBlockedWriteAndPreventsTailDisclosure() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("warm-claude-off-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let captured = dir.appendingPathComponent("stdin.txt")
        // Ignore SIGTERM briefly so even if the child kept draining stdin after
        // AIUse.set(.off), we verify no remaining prompt bytes are delivered.
        let script = try makeScript(in: dir, body: """
            #!/bin/sh
            trap '' TERM
            sleep 0.4
            cat > '\(captured.path)'
            """)
        let room = "agent/test-warm-off-" + UUID().uuidString
        let roomURL = Store.file(room)
        let fixture = IsolatedProviderConsent("claude")
        AIUse.set(.on, in: fixture.settings)

        let warm = isolatedWarm(script: script, fixture: fixture, room: room)
        defer {
            warm.stop()
            fixture.close()
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: roomURL)
        }

        let auditBefore = ConsentAudit.snapshot()["provider.helper-message", default: 0]
        let admission = try #require(AIUse.backgroundPermit(in: fixture.settings))
        let tailMarker = "TAIL_SECRET_NEVER_DISCLOSED"
        // Exceed the kernel pipe buffer so the tail stays buffered in the writer.
        let payload = String(repeating: "a", count: 262_144) + tailMarker
        let askTask = Task { @MainActor in
            await warm.ask(payload, within: 5, admission: admission)
        }

        try await waitForFirstWrite(warm, after: auditBefore)

        let before = ProcessInfo.processInfo.systemUptime
        AIUse.set(.off, in: fixture.settings)
        let elapsed = ProcessInfo.processInfo.systemUptime - before
        let answer = await askTask.value

        #expect(elapsed < 0.35, "AIUse.set(.off) stalled main thread for \(elapsed)s")
        #expect(!warm.running)
        #expect(answer == nil)
        #expect(ConsentAudit.snapshot()["provider.helper-message", default: 0] == auditBefore + 1, "Partial write must still be recorded in ConsentAudit")

        // Wait past the child's sleep so it finishes reading whatever reached the pipe.
        try await Task.sleep(nanoseconds: 550_000_000)
        let received = (try? String(contentsOf: captured, encoding: .utf8)) ?? ""
        #expect(!received.contains(tailMarker), "Remaining prompt bytes reached child after AIUse.set(.off)")
    }

    @Test func turningAIOffCancelsBlockedWriteOnNonBackgroundInstance() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("warm-claude-nonbg-off-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let captured = dir.appendingPathComponent("stdin.txt")
        let script = try makeScript(in: dir, body: """
            #!/bin/sh
            trap '' TERM
            sleep 0.4
            cat > '\(captured.path)'
            """)
        let room = "agent/test-warm-nonbg-off-" + UUID().uuidString
        let roomURL = Store.file(room)
        let fixture = IsolatedProviderConsent("claude")
        AIUse.set(.on, in: fixture.settings)

        let warm = isolatedWarm(script: script, fixture: fixture, room: room, background: false)
        defer {
            warm.stop()
            fixture.close()
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: roomURL)
        }

        let auditBefore = ConsentAudit.snapshot()["provider.helper-message", default: 0]
        let tailMarker = "NONBG_TAIL_SECRET_NEVER_DISCLOSED"
        let payload = String(repeating: "b", count: 262_144) + tailMarker
        let askTask = Task { @MainActor in
            await warm.ask(payload, within: 5)
        }

        try await waitForFirstWrite(warm, after: auditBefore)

        let before = ProcessInfo.processInfo.systemUptime
        AIUse.set(.off, in: fixture.settings)
        let elapsed = ProcessInfo.processInfo.systemUptime - before
        let answer = await askTask.value

        #expect(elapsed < 0.35, "AIUse.set(.off) stalled main thread for \(elapsed)s")
        #expect(!warm.running)
        #expect(answer == nil)
        #expect(ConsentAudit.snapshot()["provider.helper-message", default: 0] == auditBefore + 1)

        try await Task.sleep(nanoseconds: 550_000_000)
        let received = (try? String(contentsOf: captured, encoding: .utf8)) ?? ""
        #expect(!received.contains(tailMarker), "Remaining prompt bytes reached child after AIUse.set(.off)")
    }

    @Test func stoppingMidWriteDoesNotCrashWithSIGPIPEOrStallMainThread() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("warm-claude-stop-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = try makeScript(in: dir, body: """
            #!/bin/sh
            sleep 2
            """)
        let room = "agent/test-warm-stop-" + UUID().uuidString
        let roomURL = Store.file(room)
        let fixture = IsolatedProviderConsent("claude")
        AIUse.set(.on, in: fixture.settings)

        let warm = isolatedWarm(script: script, fixture: fixture, room: room)
        defer {
            warm.stop()
            fixture.close()
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: roomURL)
        }

        let admission = try #require(AIUse.backgroundPermit(in: fixture.settings))
        let payload = String(repeating: "y", count: 131_072)
        let askTask = Task { @MainActor in
            await warm.ask(payload, within: 5, admission: admission)
        }

        let deadline = Date().addingTimeInterval(3)
        while !warm.running, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(warm.running)
        try await Task.sleep(nanoseconds: 50_000_000)

        let before = ProcessInfo.processInfo.systemUptime
        warm.stop()
        let elapsed = ProcessInfo.processInfo.systemUptime - before
        let answer = await askTask.value

        #expect(elapsed < 0.35, "Stopping while pipe write was pending stalled main thread for \(elapsed)s")
        #expect(answer == nil)
    }
}

private final class MainLagProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var maxLag: TimeInterval = 0
    private let queue = DispatchQueue(label: "yab.test.main-lag-probe", qos: .userInteractive)

    func start() {
        lock.withLock { running = true; maxLag = 0 }
        queue.async { [weak self] in
            while let self, self.lock.withLock({ self.running }) {
                let sent = ProcessInfo.processInfo.systemUptime
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.main.async {
                    let lag = ProcessInfo.processInfo.systemUptime - sent
                    self.lock.withLock { if lag > self.maxLag { self.maxLag = lag } }
                    group.leave()
                }
                _ = group.wait(timeout: .now() + 2)
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
    }

    func stop() -> TimeInterval {
        lock.withLock {
            running = false
            return maxLag
        }
    }
}
