import Foundation
import Darwin
import Testing
@testable import Fast

@Suite(.serialized)
@MainActor
struct GeminiACPTests {
    // Prefer the maintainer's command when present. Missing bundled data
    // should fail the copy in Fixture.init so a clean checkout cannot skip ACP.
    private nonisolated static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private nonisolated static let bundled = root.appendingPathComponent("Tests/Fixtures/GeminiACP/fake_agy.py")
    private nonisolated static let fakeAgy: URL = {
        let original = root.appendingPathComponent("evals/gemini-acp/fake_agy.py")
        if FileManager.default.fileExists(atPath: original.path) { return original }
        print("GeminiACPTests using the bundled offline ACP command")
        return bundled
    }()

    @MainActor
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gemini acp " + UUID().uuidString)
        let consent = IsolatedProviderConsent("gemini")
        let client = GeminiACP()
        var binary: URL { root.appendingPathComponent("agy") }
        var page: URL { root.appendingPathComponent("page") }
        init(_ mode: String) throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: GeminiACPTests.fakeAgy, to: binary)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
            try mode.write(to: root.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
            let browser = root.appendingPathComponent("browser")
            try GeminiLogin.browserScript.write(to: browser, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: browser.path)
        }
        // Use the same opening deadline as the app. Only the no-URL case
        // drives the clock itself, after observing the authentication request.
        func start(switching: Bool = false) throws {
            try client.start(binary: binary.path, environment: ["PATH": "/usr/bin:/bin", "HOME": root.path,
                "BROWSER": root.appendingPathComponent("browser").path, "YAB_GEMINI_PAGE": page.path],
                cwd: root, page: page, switching: switching, permit: try #require(consent.consent.permit("gemini")))
        }
        func close() {
            client.stop(); consent.close()
            if let text = try? String(contentsOf: root.appendingPathComponent("child-pid"), encoding: .utf8),
               let pid = Int32(text), pid > 1 { kill(pid, SIGTERM) }
            try? FileManager.default.removeItem(at: root)
        }
        var calls: [[String: Any]] {
            let text = (try? String(contentsOf: root.appendingPathComponent("calls.jsonl"), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        var methods: [String] { calls.compactMap { $0["method"] as? String } }
        func diagnostic(_ account: GeminiAccount? = nil) -> Comment {
            var state: [String: Any] = [
                "acpState": String(describing: client.state),
                "stderr": GeminiACP.redacted(client.stderr),
                "argv": calls.compactMap { $0["argv"] as? [String] },
                "methods": methods,
                "completed": FileManager.default.fileExists(atPath: root.appendingPathComponent("completed").path),
                "checking": FileManager.default.fileExists(atPath: root.appendingPathComponent("checking").path),
                "checked": FileManager.default.fileExists(atPath: root.appendingPathComponent("checked").path),
                "identityPrompt": FileManager.default.fileExists(atPath: root.appendingPathComponent("identity-prompt").path),
                "phases": (try? String(contentsOf: root.appendingPathComponent("phases.jsonl"), encoding: .utf8)) ?? ""
            ]
            if let account {
                state["ready"] = account.ready
                state["waiting"] = String(describing: account.waiting)
                state["trouble"] = account.trouble.map(GeminiACP.redacted) ?? ""
            }
            let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
            return Comment(rawValue: data.map { String(decoding: $0, as: UTF8.self) } ?? "Fixture diagnostics unavailable")
        }
    }

    private func until(_ condition: () -> Bool) async -> Bool {
        // Allow the client to report its own opening failure before giving up.
        let end = Date().addingTimeInterval(16)
        while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    @Test
    func launcherURLAndPendingConsentNeverCountAsSuccess() async throws {
        let fixture = try Fixture("pending"); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.url != nil })
        #expect(fixture.client.state == .authenticating)
        #expect(fixture.methods == ["initialize", "authenticate"])
        let request = try #require(fixture.calls.first { $0["method"] as? String == "initialize" })
        let params = try #require(request["params"] as? [String: Any])
        #expect(params["protocolVersion"] as? Int == 1)
        let capabilities = try #require(params["clientCapabilities"] as? [String: Any])
        #expect((capabilities["fs"] as? [String: Bool]) == ["readTextFile": false, "writeTextFile": false])
        #expect(fixture.client.url?.query?.contains("state=fixture%2Bstate") == true)
    }

    @Test(arguments: ["success", "success-exit", "fragmented", "server-request"])
    func successRequiresTheMatchingAuthenticateReply(mode: String) async throws {
        let fixture = try Fixture(mode); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.state == .authenticated })
        #expect(fixture.client.url != nil)
        // Exit may arrive after the complete response; it cannot reverse it.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(fixture.client.state == .authenticated)
    }

    @Test
    func anUnrelatedRPCReplyCannotCompleteAuthentication() async throws {
        let fixture = try Fixture("misleading-success"); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.url != nil })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(fixture.client.state == .authenticating)
    }

    @Test
    func aSuccessfulExistingLoginNeedsNoBrowserChallenge() async throws {
        let fixture = try Fixture("already-signed-in"); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.state == .authenticated })
        #expect(fixture.client.url == nil)
    }

    @Test
    func switchLogsOutBeforeAuthenticatingAndDoesNotUseTheTUI() async throws {
        let fixture = try Fixture("success"); defer { fixture.close() }
        try Data().write(to: fixture.root.appendingPathComponent("completed"))
        try fixture.start(switching: true)
        #expect(await until { fixture.client.state == .authenticated })
        #expect(fixture.methods == ["initialize", "logout", "authenticate"])
        #expect(fixture.calls.compactMap { $0["argv"] as? [String] } == [["acp"]])
    }

    @Test(arguments: ["error", "logout-error", "early-exit", "exit-with-child", "no-url", "long-diagnostic", "no-logout"])
    func failureEndsTheWaitWithoutFallingBack(mode: String) async throws {
        let fixture = try Fixture(mode); defer { fixture.close() }
        if mode == "no-url" {
            // A slow process launch used to spend the entire 0.8 s timer.
            // Fire the deadline only after the command has read authenticate.
            let (deadline, trigger) = AsyncStream<Void>.makeStream()
            fixture.client.waitForOpening = { _ in
                for await _ in deadline {}
                try Task.checkCancellation()
            }
            try fixture.start()
            try #require(await until { fixture.methods.last == "authenticate" }, fixture.diagnostic())
            #expect(fixture.client.state == .authenticating)
            #expect(fixture.client.url == nil)
            trigger.finish()
        } else {
            try fixture.start(switching: ["logout-error", "no-logout"].contains(mode))
        }
        #expect(await until { if case .failed = fixture.client.state { return true }; return false }, fixture.diagnostic())
        if case .failed(let message) = fixture.client.state { #expect(message.lowercased().contains("try again.")) }
        if ["logout-error", "no-logout"].contains(mode) { #expect(!fixture.methods.contains("authenticate")) }
        #expect(fixture.client.state != .unsupported)
        #expect(fixture.calls.compactMap { $0["argv"] as? [String] } == [["acp"]], fixture.diagnostic())
        #expect(FeedbackDiagnostics.shared.events().contains { $0.kind == .geminiRequestFailed && $0.reason?.hasPrefix("signin.") == true })
        if mode == "exit-with-child" {
            let text = try String(contentsOf: fixture.root.appendingPathComponent("child-pid"), encoding: .utf8)
            #expect((Int32(text) ?? 0) > 1)
        }
        if mode == "no-url" {
            #expect(fixture.methods == ["initialize", "authenticate"])
            #expect(fixture.client.state == .failed("Google's sign-in page didn't open. Try again."))
        }
        if mode == "error" {
            #expect(fixture.methods == ["initialize", "authenticate"], fixture.diagnostic())
            #expect(fixture.client.stderr.contains("Authentication refused"), fixture.diagnostic())
        }
        if mode == "logout-error" {
            #expect(fixture.methods == ["initialize", "logout"], fixture.diagnostic())
            #expect(fixture.client.stderr.contains("Logout refused"), fixture.diagnostic())
        }
        if mode == "long-diagnostic" { #expect(!fixture.client.stderr.contains("SENSITIVE_LONG_TOKEN")) }
    }

    @Test(arguments: ["unsupported", "initialize-error", "initialize-null", "initialize-no-newline"])
    func onlyInitializeFailureAllowsOldCLIFallback(mode: String) async throws {
        let fixture = try Fixture(mode); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.state == .unsupported })
        #expect(!fixture.methods.contains("authenticate"))
    }

    @Test
    func cancelIgnoresTheLateCallback() async throws {
        let fixture = try Fixture("controlled"); defer { fixture.close() }
        try fixture.start()
        #expect(await until { fixture.client.url != nil })
        fixture.client.stop()
        try Data().write(to: fixture.root.appendingPathComponent("complete"))
        if Self.fakeAgy == Self.bundled {
            #expect(await until { FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("replied").path) })
        } else {
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(fixture.client.state == .stopped)
    }

    @Test
    func confirmationReportsThisProbeRatherThanCachedReadiness() async throws {
        let fixture = try Fixture("success"); defer { fixture.close() }
        try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("Library/Keychains"), withIntermediateDirectories: true)
        let account = GeminiAccount(binary: fixture.binary.path)
        account.pretend(binary: fixture.binary.path, signedIn: true, models: "gemini-fixture Gemini Fixture")
        var proof: Bool?
        let found = Shell.Found(gemini: fixture.binary.path, env: ["HOME": fixture.root.path, "PATH": "/usr/bin:/bin"])
        account.discovery = { _ in found }
        let permit = try #require(fixture.consent.consent.permit("gemini"))
        await account.look(fresh: true, permit: permit, profile: fixture.root.appendingPathComponent("Yab Gemini"),
                           confirmed: { proof = $0 })
        #expect(proof == false && !account.ready)
        try Data().write(to: fixture.root.appendingPathComponent("completed"))
        await account.look(fresh: true, permit: permit, profile: fixture.root.appendingPathComponent("Yab Gemini"),
                           confirmed: { proof = $0 })
        #expect(proof == true && account.ready)
    }

    // Exercise account sign-in with a local command, a fresh home and no UI.
    // No Google page, credentials or keychain response participates in this test.
    private func signingIn(_ mode: String, check: (Fixture, GeminiAccount) async throws -> Void) async throws {
        let fixture = try Fixture(mode)
        let account = GeminiAccount(binary: fixture.binary.path)
        defer { account.cancel(); fixture.close() }
        let home = fixture.root
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Keychains"), withIntermediateDirectories: true)
        let env = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let found = Shell.Found(gemini: fixture.binary.path, env: env)
        account.discovery = { _ in found }
        account.loginEnvironment = { env }
        var revealed = 0
        account.revealSettings = { revealed += 1 }
        account.choice = GeminiChoice(source: .space(UUID()), email: "chosen@example.com")
        let permit = try #require(fixture.consent.consent.permit("gemini"))
        let profile = home.appendingPathComponent("Yab Gemini")
        account.signIn(permit: permit, profile: profile)
        try await check(fixture, account)
        #expect(revealed == (account.ready ? 1 : 0))
        let keychains = profile.appendingPathComponent("home/Library/Keychains")
        #expect(keychains.resolvingSymlinksInPath().path == home.appendingPathComponent("Library/Keychains").resolvingSymlinksInPath().path)
    }

    @Test
    func authenticatedBackendDoesNotWaitForTheOptionalIdentityTUI() async throws {
        try await signingIn("identity-prompt") { fixture, account in
            #expect(await until { account.ready && account.waiting == nil }, fixture.diagnostic(account))
            #expect(account.trouble == nil)
            #expect(await until { FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("identity-prompt").path) })
            #expect(account.identity == nil)
            #expect(account.notice == nil)
            // Sign-in is these three; since #1160 a second session may follow
            // to read the model list, and it never authenticates again.
            #expect(Array(fixture.methods.prefix(3)) == ["initialize", "logout", "authenticate"])
            #expect(fixture.methods.dropFirst(3).allSatisfy { ["initialize", "session/new"].contains($0) })
            #expect(fixture.calls.filter { ($0["argv"] as? [String])?.contains("/usage") == true }.count == 1)
        }
    }

    @Test
    func successfulACPStillRequiresTheCurrentBackendCheck() async throws {
        try await signingIn("identity-prompt-refused") { fixture, account in
            #expect(await until { account.waiting == nil }, fixture.diagnostic(account))
            #expect(!account.ready)
            #expect(account.trouble == "Antigravity couldn't verify Google's sign-in. Try again.", fixture.diagnostic(account))
            #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("identity-prompt").path))
        }
    }

    @Test
    func canceledBackendCheckCannotFinishSignInLater() async throws {
        try await signingIn("identity-prompt-cancel") { fixture, account in
            try #require(await until { FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("checking").path) }, fixture.diagnostic(account))
            account.cancel()
            try Data().write(to: fixture.root.appendingPathComponent("check-release"))
            #expect(await until { FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("checked").path) })
            try? await Task.sleep(for: .milliseconds(250))
            #expect(!account.ready && account.waiting == nil && account.identity == nil)
            #expect(account.trouble?.contains("canceled") == true)
        }
    }

    @Test func feedbackIncludesOnlyRecentRedactedSignInLogsAndHonorsItsToggle() throws {
        let log = GeminiSignInLog.shared
        log.begin()
        defer { log.begin() }
        log.append("keychain locked name@example.com https://accounts.google.com/auth?code=private access_token=secret")
        let site = try #require(URL(string: "https://example.test"))
        var draft = FeedbackSheet.Draft()
        draft.message = "Cannot connect Gemini"
        let request = FeedbackSheet.request(draft, site: site, diagnostics: "{}")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body.contains("gemini-signin-diagnostics.txt") && body.contains("keychain locked"))
        #expect(!body.contains("secret") && !body.contains("example.com") && !body.contains("code=private"))
        draft.includeDiagnostics = false
        let without = String(decoding: try #require(FeedbackSheet.request(draft, site: site, diagnostics: "{}").httpBody), as: UTF8.self)
        #expect(!without.contains("keychain locked") && !without.contains("gemini-signin-diagnostics.txt"))
        var now = Date()
        let expiring = GeminiSignInLog(clock: { now })
        expiring.append("failure")
        #expect(expiring.recent != nil)
        now = now.addingTimeInterval(301)
        #expect(expiring.recent == nil)
    }

    @Test func diagnosticsOmitOAuthSecretsAndEmailAddresses() {
        let text = GeminiACP.redacted("keychain error for name@example.com https://accounts.google.com/auth?state=secret access_token=secret bearer hidden")
        #expect(text.contains("keychain error"))
        #expect(!text.contains("secret") && !text.contains("example.com") && !text.contains("hidden"))
    }
}
