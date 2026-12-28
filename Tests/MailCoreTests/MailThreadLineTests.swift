import Foundation
import Testing
@testable import MailCore

struct MailThreadLineTests {
    let me = MailPerson(name: "Me", address: "me@example.org")
    let other = MailPerson(name: "Sender", address: "sender@example.org")
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func theLineMatchesTheThreadAndItsListStateStaysIntact() throws {
        let store = MailStore(file: MailStore.memory)
        store.set("me", me.address)
        let first = MailMessage(id: "a", thread: "t", from: other, subject: "Plans", date: now.addingTimeInterval(-60), labels: ["Label_1"])
        let last = MailMessage(id: "b", thread: "t", from: me, subject: "Re: Plans", snippet: "Yes. On Oct 1, 2026, Sam wrote: Hi",
                               date: now, labels: ["SENT"])
        #expect(store.put([last, first], backfilled: true))
        let reminder = MailFollowup(thread: "t", message: "b", until: now.addingTimeInterval(3600), sent: now)
        store.follow(reminder)
        store.mute("t")
        store.stopWaiting("t")

        let line = try #require(store.threadLine("t"))
        #expect(line.subject == "Plans" && line.snippet == "Yes.")
        #expect(line.lastIsMine && line.people == [other])
        #expect(line.labels == ["Label_1", "SENT"])
        let full = try #require(store.thread("t"))
        #expect(line == full.line)
        #expect(full.muted && full.doneWaiting && full.backfilled)
        #expect(full.followup == reminder)
    }

    @Test func theReaderSeesAccountChangesAndRemovedMail() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mail-line-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MailStore(file: root.appendingPathComponent("mail.sqlite"))
        let reader = store.off
        #expect(reader.threadLine("t") == nil)
        #expect(store.put([MailMessage(id: "a", thread: "t", from: me, to: [other], date: now)]))
        #expect(reader.threadLine("t")?.people == [me])
        store.set("me", me.address)
        let line = try #require(reader.threadLine("t"))
        #expect(line.lastIsMine && line.people == [other])
        store.remove(messages: ["a"])
        #expect(reader.threadLine("t") == nil)
    }
}
