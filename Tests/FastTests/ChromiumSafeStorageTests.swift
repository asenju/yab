import Foundation
import Security
import Testing
@testable import Fast

struct ChromiumSafeStorageTests {
    @Test func existingSecretIsUsedByteForByte() throws {
        let old = Data("original-0.47.8-secret".utf8)
        let result = try ChromiumSafeStorage.obtain(read: { (errSecSuccess, old) },
            add: { _ in Issue.record("must not write an existing item"); return errSecIO },
            random: { Issue.record("must not rotate a key"); return Data() })
        #expect(result == old)
    }

    @Test func denialAndCorruptionNeverCreateOrRotateAKey() {
        for status in [errSecAuthFailed, errSecInteractionNotAllowed, errSecNotAvailable, errSecSuccess] {
            #expect(throws: (any Error).self) {
                try ChromiumSafeStorage.obtain(read: { (status, nil) },
                    add: { _ in Issue.record("must not replace an unreadable item"); return errSecIO },
                    random: { Issue.record("must not create a key after denial"); return Data() })
            }
        }
    }

    @Test func onlyAbsenceCreatesAKey() throws {
        let fresh = Data("fresh-synthetic-key".utf8)
        var written: Data?
        let result = try ChromiumSafeStorage.obtain(read: { (errSecItemNotFound, nil) },
            add: { written = $0; return errSecSuccess }, random: { fresh })
        #expect(result == fresh)
        #expect(written == fresh)
    }

    @Test func concurrentFirstCreationKeepsTheWinningSecret() throws {
        let winner = Data("other-Yab-process-key".utf8)
        var reads = 0
        let result = try ChromiumSafeStorage.obtain(read: {
            reads += 1
            return reads == 1 ? (errSecItemNotFound, nil) : (errSecSuccess, winner)
        }, add: { _ in errSecDuplicateItem }, random: { Data("losing-random-key".utf8) })
        #expect(result == winner)
        #expect(reads == 2)
    }

    @Test func failedPersistenceCannotBecomeASessionOnlyEncryptionKey() {
        #expect(throws: (any Error).self) {
            try ChromiumSafeStorage.obtain(read: { (errSecItemNotFound, nil) },
                add: { _ in errSecInteractionNotAllowed }, random: { Data("unsaved".utf8) })
        }
    }
}

/// Register 3241: Deny at the Keychain prompt came back with every helper
/// start, prompt after prompt. One answer per launch, refusal included.
struct ChromiumSafeStorageOnceTests {
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    @Test func aRefusalIsAskedOnceAndStandsForTheLaunch() {
        for status in [errSecAuthFailed, errSecUserCanceled] {
            let once = ChromiumSafeStorage.Once()
            let asks = Counter()
            #expect(once.refused == nil)
            for _ in 0..<5 {
                #expect(throws: ChromiumSafeStorage.Failure.self) {
                    try once.value { _ = asks.next(); throw ChromiumSafeStorage.Failure(status: status) }
                }
            }
            #expect(asks.count == 1)
            #expect(once.refused?.status == status)
        }
    }

    /// Feedback 3490: Deny left every Chromium page failed until Yab quit.
    @Test func thePersonsOwnRetryAsksOnceMoreAndOnlyOnce() throws {
        let once = ChromiumSafeStorage.Once()
        let asks = Counter()
        let deny: () throws -> Data = { _ = asks.next(); throw ChromiumSafeStorage.Failure(status: errSecAuthFailed) }
        for _ in 0..<3 { #expect(throws: ChromiumSafeStorage.Failure.self) { try once.value(deny) } }
        once.askAgain()
        #expect(once.refused == nil)
        for _ in 0..<3 { #expect(throws: ChromiumSafeStorage.Failure.self) { try once.value(deny) } }
        #expect(asks.count == 2)
        #expect(once.unavailable?.status == errSecAuthFailed)
        once.askAgain()
        let secret = Data("synthetic-key".utf8)
        #expect(try once.value { _ = asks.next(); return secret } == secret)
        #expect(once.unavailable == nil)
        once.askAgain()
        #expect(try once.value(deny) == secret)
        #expect(asks.count == 3)
    }

    /// The prompt left alone: starting a second helper looked at `refused`
    /// on the main thread, which waited there for the person's answer.
    @Test func aPromptLeftAloneIsSaidWithoutWaitingForItsAnswer() async throws {
        let once = ChromiumSafeStorage.Once()
        let shown = DispatchSemaphore(value: 0), answered = DispatchSemaphore(value: 0)
        let asker = Task.detached {
            try once.value {
                shown.signal(); answered.wait()
                return Data("synthetic-key".utf8)
            }
        }
        await Task.detached { shown.wait() }.value
        #expect(once.refused == nil)
        #expect(once.unavailable?.status == errSecInteractionRequired)
        once.askAgain()
        #expect(once.unavailable != nil)
        answered.signal()
        _ = try await asker.value
        #expect(once.unavailable == nil)
    }

    @Test func thePageSaysWhatItWaitsFor() {
        let error = ChromiumSafeStorage.Unavailable(status: errSecAuthFailed) as NSError
        #expect(PageLoadFailure.message(domain: error.domain, code: error.code) == PageLoadFailure.needsKeychain)
    }

    @Test func aTransientFailureIsReadAgainAndThenSucceeds() throws {
        for status in [errSecInteractionNotAllowed, errSecNotAvailable, errSecIO] {
            let once = ChromiumSafeStorage.Once()
            let asks = Counter()
            let secret = Data("synthetic-key".utf8)
            let read: () throws -> Data = {
                if asks.next() == 1 { throw ChromiumSafeStorage.Failure(status: status) }
                return secret
            }
            #expect(throws: ChromiumSafeStorage.Failure.self) { try once.value(read) }
            #expect(once.refused == nil)
            #expect(try once.value(read) == secret)
            #expect(try once.value(read) == secret)
            #expect(asks.count == 2)
        }
    }

    @Test func anAllowedReadIsNotRepeatedForARestartedHelper() throws {
        let once = ChromiumSafeStorage.Once()
        let asks = Counter()
        let secret = Data("synthetic-key".utf8)
        for _ in 0..<3 { #expect(try once.value { _ = asks.next(); return secret } == secret) }
        #expect(asks.count == 1)
        #expect(once.refused == nil)
    }

    @Test func concurrentAskersWaitForTheFirstAnswer() {
        let once = ChromiumSafeStorage.Once()
        let asks = Counter()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            _ = try? once.value {
                _ = asks.next()
                Thread.sleep(forTimeInterval: 0.05)
                throw ChromiumSafeStorage.Failure(status: errSecUserCanceled)
            }
        }
        #expect(asks.count == 1)
    }

    @Test func anOtherErrorIsNotARefusal() {
        let once = ChromiumSafeStorage.Once()
        struct Other: Error {}
        #expect(throws: ChromiumSafeStorage.Failure.self) { try once.value { throw Other() } }
        #expect(once.refused == nil)
    }
}

struct ChromiumSafeStorageBrokerTests {
    private func exchange(expectedChild: Bool, authorized: Bool = true, provide: @escaping @Sendable () throws -> Data) throws -> Data {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ys-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("key.sock").path
        let broker = try ChromiumSafeStorageBroker(path: path, authorize: { _ in authorized }, provide: provide)
        defer { broker.stop() }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", "import socket,sys; s=socket.socket(socket.AF_UNIX); s.settimeout(5); s.connect(sys.argv[1]); data=b''\nwhile True:\n p=s.recv(8192)\n if not p: break\n data+=p\nsys.stdout.buffer.write(data)", path]
        let output = Pipe()
        child.standardOutput = output
        try child.run()
        broker.launched(pid: expectedChild ? child.processIdentifier : getpid())
        let frame = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        #expect(child.terminationStatus == 0)
        return frame
    }

    @Test func exactChildGetsTheExistingSecretOnce() throws {
        let secret = Data("synthetic-existing-key".utf8)
        let frame = try exchange(expectedChild: true, provide: { secret })
        var length = UInt32(secret.count).bigEndian
        var expected = withUnsafeBytes(of: &length) { Data($0) }
        expected.append(secret)
        #expect(frame == expected)
    }

    @Test func anotherProcessCannotTriggerAKeychainRead() throws {
        let frame = try exchange(expectedChild: false, provide: {
            Issue.record("unauthenticated peer must never read Keychain")
            return Data("must-not-leave".utf8)
        })
        #expect(frame.isEmpty)
    }

    @Test func aLaunchedButUntrustedImageCannotReadTheKey() throws {
        let frame = try exchange(expectedChild: true, authorized: false, provide: {
            Issue.record("an untrusted image must never receive the owner's key")
            return Data("must-not-leave".utf8)
        })
        #expect(frame.isEmpty)
    }

    @Test func aDifferentSignedExecutableDoesNotAuthorizeTheTestProcess() {
        #expect(!ChromiumSafeStorage.authorizes(pid: getpid(), helper: URL(fileURLWithPath: "/usr/bin/true")))
    }

    @Test func deniedAccessClosesTheChannelWithoutAFallbackKey() throws {
        let frame = try exchange(expectedChild: true, provide: {
            throw ChromiumSafeStorage.Failure(status: errSecAuthFailed)
        })
        #expect(frame.isEmpty)
    }
}
