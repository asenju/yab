import Testing
@testable import MailCore

struct MailScheduledDraftTests {
    @Test func laterAndKeptMatchTheSavedDraft() throws {
        let store = MailStore(file: MailStore.memory)
        let to = [MailPerson(name: "Lee, Zoë", address: "zoe@example.com"), MailPerson(name: "", address: "max@example.com")]
        let draft = MailDraft(id: "send", to: to, cc: [MailPerson(name: "", address: "cc@example.com")],
                              subject: "Friday", body: "First line\nSecond line", quote: "Earlier mail",
                              files: [MailDraftFile(id: "f", name: "a.txt", mime: "text/plain", size: 4)], html: "<b>First line</b>")
        store.save(draft)
        let preview = try #require(store.off.draftPreview(draft.id))
        #expect(preview.to == to)
        #expect(preview.subject == draft.subject)
        #expect(preview.body == draft.body)
        #expect(store.draftSubject(draft.id) == draft.subject)
        #expect(store.draft(draft.id) == draft)
    }

    @Test func anEmptyDraftStillHasARowOnTheBaseSchema() throws {
        let store = MailStore(file: MailStore.memory, migrations: [])
        store.save(MailDraft(id: "blank"))
        #expect(store.draftSubject("blank") == "")
        let preview = try #require(store.off.draftPreview("blank"))
        #expect(preview.subject.isEmpty && preview.body.isEmpty && preview.to.isEmpty)
        #expect(store.draftSubject("missing") == nil)
        #expect(store.off.draftPreview("missing") == nil)
    }
}
