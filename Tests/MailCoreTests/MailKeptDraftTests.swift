import Testing
@testable import MailCore

struct MailKeptDraftTests {
    let own = MailDraftFile(id: "mine", name: "Notes.txt", mime: "text/plain", size: 8)
    let original = MailDraftFile(id: "theirs", name: "Plan.txt", mime: "text/plain", size: 22, message: "m", part: "1")
    let to = [MailPerson(name: "", address: "reader@example.com")]

    @Test func keptShowsWordsAndFilesOfYourOwnNewestFirst() {
        let store = MailStore(file: MailStore.memory)
        #expect(store.keptDrafts(excluding: []).isEmpty)
        store.save(MailDraft(id: "empty"))
        store.save(MailDraft(id: "subject", subject: "No words yet"))
        store.save(MailDraft(id: "spaces", body: "\t\n"))
        store.save(MailDraft(id: "reply", thread: "t", body: "Yes", files: [original]))
        store.save(MailDraft(id: "file", files: [own]))
        store.save(MailDraft(id: "both", body: "\n", files: [original, own]))

        let kept = store.keptDrafts(excluding: [])
        #expect(kept.map(\.id) == ["both", "file", "reply"])
        #expect(kept.last?.thread == "t")
        #expect(store.drafts().first?.files == [original, own])
    }

    @Test func aForwardNeedsAnAddressAndSomethingToShow() {
        let store = MailStore(file: MailStore.memory)
        store.save(MailDraft(id: "unaddressed", subject: "Fwd: Plan", forwarded: "m"))
        store.save(MailDraft(id: "blank", to: to, forwarded: "m", files: [original]))
        store.save(MailDraft(id: "forward", thread: "t", to: to, subject: "Fwd: Plan", forwarded: "m", files: [original]))

        let kept = store.keptDrafts(excluding: [])
        #expect(kept.map(\.id) == ["forward"])
        #expect(kept.first?.subject == "Fwd: Plan")
        #expect(kept.first?.forwarded == "m")
        #expect(store.drafts().map(\.id) == ["forward", "blank"])
        #expect(store.drafts().first?.files == [original])
    }

    @Test func sendingHidesTheDraftUntilUndo() {
        let store = MailStore(file: MailStore.memory)
        store.save(MailDraft(id: "out", files: [own]))
        let seq = store.queueOp(.send, thread: "out", after: 600)
        let sending = Set(store.allOps().filter { $0.kind == .send }.map(\.thread))
        #expect(store.keptDrafts(excluding: sending).isEmpty)
        #expect(store.drafts().first?.files == [own])
        #expect(store.dropOp(seq))
        #expect(store.keptDrafts(excluding: []).map(\.id) == ["out"])
    }

    @Test func beforeForwardsAndAttachments() {
        let store = MailStore(file: MailStore.memory, migrations: [])
        store.save(MailDraft(id: "file", files: [own]))
        store.save(MailDraft(id: "words", body: "Hello", forwarded: "m"))
        let kept = store.keptDrafts(excluding: [])
        #expect(kept.map(\.id) == ["words"])
        #expect(kept.first?.forwarded == "")
    }
}
