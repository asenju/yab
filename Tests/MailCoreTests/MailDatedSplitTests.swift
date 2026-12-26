import Foundation
import Testing
@testable import MailCore

struct MailDatedSplitTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var horizon: Date { now.addingTimeInterval(7 * 86_400) }

    func inbox(_ count: Int) -> MailStore {
        let store = MailStore(file: MailStore.memory)
        store.set("me", "me@example.org")
        let sender = MailPerson(name: "Pat", address: "pat@example.org")
        store.put((0..<count).map { n in
            MailMessage(id: "m\(n)", thread: "t\(n)", from: sender, date: now.addingTimeInterval(Double(-n)), labels: ["INBOX"])
        })
        return store
    }

    func sensed(_ n: Int, due: Date?) -> MailSensed {
        MailSensed(thread: "t\(n)", message: "m\(n)", needs: true, gist: "", due: due, kind: .person)
    }

    @Test func onlyDatesBeforeTheHorizonOnTheSelectedPageCount() {
        let store = inbox(301)
        store.keep([sensed(0, due: horizon), sensed(1, due: horizon.addingTimeInterval(1)), sensed(2, due: nil),
                    sensed(300, due: now)])
        let policy = MailSplit.Policy()
        let ordinary = MailSplit.threads(.needs, in: store, now: now, limit: 300, policy: policy)
        #expect(ordinary.count == 300 && ordinary.last?.0.id == "t299")
        #expect(MailSplit.threads(.needs, in: store, now: now, limit: 300, policy: policy, ifAnyDueBefore: horizon).isEmpty)

        // A past due on the last thread keeps the whole page in its usual order.
        store.keep(sensed(299, due: now.addingTimeInterval(-1)))
        let kept = MailSplit.threads(.needs, in: store, now: now, limit: 300, policy: policy, ifAnyDueBefore: horizon)
        #expect(kept.map(\.0.id) == ordinary.map(\.0.id))
        #expect(kept.compactMap(\.1?.due) == [horizon, horizon.addingTimeInterval(1), now.addingTimeInterval(-1)])
    }

    @Test func aPromiseDoesNotRequireADateInTheInbox() {
        let store = inbox(1)
        let me = MailPerson(name: "", address: "me@example.org")
        store.put([MailMessage(id: "sent", thread: "reply", from: me, date: now, labels: ["SENT"])])
        let promise = MailPromised(message: "sent", thread: "reply", quote: "I'll reply today.", person: "Pat",
                                   address: "pat@example.org", kind: .word, due: now, at: now)
        store.keepPromises([promise])
        #expect(MailSplit.threads(.needs, in: store, now: now, policy: MailSplit.Policy(), ifAnyDueBefore: horizon).isEmpty)
        #expect(MailPromise.open(in: store, now: now) == [promise])
    }
}
