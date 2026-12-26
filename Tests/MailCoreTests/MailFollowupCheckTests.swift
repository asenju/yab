import Foundation
import Testing
@testable import MailCore

struct MailFollowupCheckTests {
    @Test func theLatestAliasMessageMovesTheReminderWithoutReadingBodies() throws {
        let store = MailStore(file: MailStore.memory)
        store.set("me", "me@example.org")
        store.set("aliases", "alias@example.org")
        let sent = Date(timeIntervalSince1970: 1_800_000_000)
        func mail(_ id: String, _ seconds: TimeInterval, from address: String) -> MailMessage {
            MailMessage(id: id, thread: "t", from: MailPerson(name: "", address: address),
                        date: sent.addingTimeInterval(seconds), labels: ["SENT"], rfcID: "<\(id)@example.org>",
                        text: id, html: "<p>\(id)</p>", files: [])
        }
        let first = mail("first", 0, from: store.me)
        let latest = mail("latest", 120, from: "ALIAS@example.org")
        store.put([latest, first, mail("middle", 60, from: store.me)])
        store.follow(MailFollowup(thread: "t", message: first.rfcID, until: sent.addingTimeInterval(3600), sent: sent))

        let headers = store.followupMessages("t")
        #expect(headers.map(\.id) == ["first", "middle", "latest"])
        #expect(headers.allSatisfy { $0.text == nil && $0.html == nil && $0.files == nil })
        #expect(MailFollowups.check(store, now: sent.addingTimeInterval(180)).moved == ["t"])
        #expect(store.followup("t")?.message == latest.rfcID)
        let full = try #require(MailFollowups.last(mineIn: "t", in: store))
        #expect(full.text == latest.text && full.html == latest.html && full.files == [])
    }

    @Test func spamOnAnEarlierMessageStopsADueReminder() {
        let store = MailStore(file: MailStore.memory)
        store.set("me", "me@example.org")
        let sent = Date(timeIntervalSince1970: 1_800_000_000)
        let earlier = MailMessage(id: "a", thread: "t", from: MailPerson(name: "", address: "other@example.org"),
                                  date: sent.addingTimeInterval(-60), labels: ["SPAM"], text: "Question", files: [])
        let mine = MailMessage(id: "b", thread: "t", from: MailPerson(name: "", address: store.me),
                               date: sent, labels: ["SENT"], rfcID: "<b@example.org>", text: "Answer", files: [])
        store.put([earlier, mine])
        let due = sent.addingTimeInterval(3600)
        store.follow(MailFollowup(thread: "t", message: mine.rfcID, until: due, sent: sent))
        #expect(MailFollowups.check(store, now: due).ended == ["t"])
        #expect(store.followup("t") == nil && store.pendingOps == 0)
    }
}
