import Foundation
import SQLite3
import Testing
@testable import MailCore

/// A page of mail lands whole or not at all, and says so: a failed insert
/// used to be dropped silently and the rest of the page committed anyway.
struct MailStoreWriteTests {
    private func mail(_ id: String, text: String? = "Words.") -> MailMessage {
        MailMessage(id: id, thread: "t-" + id, from: MailPerson(name: "Anna", address: "anna@fold.studio"),
                    to: [MailPerson(name: "", address: "me@acme.io")], subject: "Hi", snippet: "Words.",
                    date: Date(timeIntervalSince1970: 1_800_000_000), labels: ["INBOX"], text: text)
    }

    @Test func aPageThatFailsLeavesNothingBehindAndTheNextOneLands() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mail-write-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("me@acme.io.sqlite")
        let store = MailStore(file: file)
        #expect(store.put([mail("one")]))
        #expect(store.put([mail("one"), mail("one")]), "the same message again, body and words replaced")

        // Another connection makes one message refuse to go in.
        var other: OpaquePointer?
        #expect(sqlite3_open(file.path, &other) == SQLITE_OK)
        defer { sqlite3_close(other) }
        #expect(sqlite3_exec(other, """
            CREATE TRIGGER refuse BEFORE INSERT ON messages WHEN NEW.id = 'bad'
            BEGIN SELECT RAISE(ABORT, 'refused'); END;
            """, nil, nil, nil) == SQLITE_OK)

        #expect(!store.put([mail("two"), mail("bad"), mail("three")]))
        #expect(store.message("two") == nil, "rolled back with the rest of its page")
        #expect(store.message("three") == nil)
        #expect(store.message("one") != nil)
        #expect(store.put([mail("four")]), "the store goes on after a failed page")
        #expect(store.message("four") != nil)
    }

    @Test func onlyUnknownHeadersAreMarkedMissingAcrossBatches() throws {
        let store = MailStore(file: MailStore.memory)
        var reply = mail("reply")
        reply.listUnsubscribe = true
        reply.replyTo = [reply.from]
        var list = mail("list")
        list.listUnsubscribe = true
        list.unsubscribe = "<https://example.org/leave>"
        list.unsubscribePost = "List-Unsubscribe=One-Click"
        try #require(store.put([reply, list, mail("other")]))

        store.noHeaders(["reply"] + (0..<399).map { "gone\($0)" } + ["list", "reply"])

        let first = try #require(store.message("reply"))
        #expect(first.replyTo == reply.replyTo)
        #expect(first.unsubscribe == "")
        #expect(first.unsubscribePost == "")
        #expect(first.attached == nil)
        let last = try #require(store.message("list"))
        #expect(last.replyTo == [])
        #expect(last.unsubscribe == list.unsubscribe)
        #expect(last.unsubscribePost == list.unsubscribePost)
        #expect(store.unknownHeaders(limit: 10) == ["other"])
    }

    @Test func oneRefusedHeaderDoesNotStopTheOthers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mail-headers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("me@example.org.sqlite")
        let store = MailStore(file: file)
        var bad = mail("bad")
        bad.listUnsubscribe = true
        try #require(store.put([mail("one"), bad, mail("three")]))
        var other: OpaquePointer?
        try #require(sqlite3_open(file.path, &other) == SQLITE_OK)
        defer { sqlite3_close(other) }
        try #require(sqlite3_exec(other, """
            CREATE TRIGGER refuse BEFORE UPDATE OF unsubscribe ON messages WHEN NEW.id = 'bad'
            BEGIN SELECT RAISE(ABORT, 'refused'); END;
            """, nil, nil, nil) == SQLITE_OK)

        store.noHeaders(["one", "bad", "three"])

        #expect(store.unknownHeaders(limit: 10) == ["bad"])
        let partial = try #require(store.message("bad"))
        #expect(partial.replyTo == [])
        #expect(partial.unsubscribe == nil)
        #expect(partial.unsubscribePost == "")
    }

    @Test func itsOwnAddressReadsWhileTheQueueWrites() async {
        let store = MailStore(file: MailStore.memory)
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for n in 0..<200 { store.set("me", "me\(n % 3)@acme.io") } }
            group.addTask { for _ in 0..<2000 { _ = store.me.count } }
        }
        #expect(store.me.hasPrefix("me") && store.me.hasSuffix("@acme.io"))
    }
}
