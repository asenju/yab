import Foundation
import Testing
@testable import Fast
@testable import MailCore

struct MailStandingTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    let me = MailPerson(name: "Me", address: "me@example.org")
    let other = MailPerson(name: "Pat", address: "pat@example.org")

    @Test func snoozedMailStaysStarredAndLabeledButLeavesDone() {
        let store = MailStore(file: MailStore.memory)
        store.set("me", me.address)
        store.keep(label: MailLabel(id: "Label_1", name: "Plans"))
        store.put([
            MailMessage(id: "m1", thread: "new", from: other, date: now, labels: ["STARRED", "Label_1"]),
            MailMessage(id: "m2", thread: "old", from: other, date: now.addingTimeInterval(-60), labels: ["STARRED", "Label_1"]),
        ])
        store.snooze(MailSnooze(thread: "new", until: now.addingTimeInterval(3600), why: "Later", message: "m1"))

        let done = MailDesk.view("done", in: store, now: now, limit: 2)
        #expect(done.threads.map(\.id) == ["old"])
        #expect(done.total == 1)
        for view in ["starred", MailViews.prefix + "Plans"] {
            let page = MailDesk.view(view, in: store, now: now, limit: 1)
            #expect(page.threads.map(\.id) == ["new"])
            #expect(page.total == 2)
        }
    }

    @Test func aSnoozedSentThreadMovesFromWaitingToLater() throws {
        let store = MailStore(file: MailStore.memory)
        store.set("me", me.address)
        store.put([MailMessage(id: "m", thread: "t", from: me, to: [other], date: now.addingTimeInterval(-3 * 86_400), labels: ["SENT"])])
        let thread = try #require(store.thread("t"))
        #expect(MailDesk.belongs(thread, to: "waiting", snoozed: false, sensed: nil, now: now))
        #expect(!MailDesk.belongs(thread, to: "later", snoozed: false, sensed: nil, now: now))
        #expect(!MailDesk.belongs(thread, to: "waiting", snoozed: true, sensed: nil, now: now))
        #expect(MailDesk.belongs(thread, to: "later", snoozed: true, sensed: nil, now: now))
    }
}
