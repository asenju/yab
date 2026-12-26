import Foundation
import Testing
@testable import MailCore

struct MailSenseReadTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let peer = MailPerson(name: "Sam", address: "sam@example.org")
    let file = MailFile(part: "1", name: "plan.pdf", mime: "application/pdf", size: 42)
    let invite = """
    BEGIN:VCALENDAR
    BEGIN:VEVENT
    UID:rooms@example.org
    DTSTART:20280207T120000Z
    END:VEVENT
    END:VCALENDAR
    """

    @Test func rulesAndBackfillReadWordsWithoutFilesOrInvitations() async throws {
        let store = MailStore(file: MailStore.memory)
        store.set("me", "me@example.org")
        let earlier = MailMessage(id: "first", thread: "rooms", from: peer, snippet: "Hello", date: now.addingTimeInterval(-60))
        let latest = MailMessage(id: "last", thread: "rooms", from: peer, snippet: "Receipt",
                                 date: now, labels: ["INBOX"], text: "Can you open the west door?",
                                 html: "<p>Can you open the west door?</p>", files: [file], attached: true, calendar: invite)
        try #require(store.put([latest, earlier]))
        let full = store.messages(thread: "rooms")
        try #require(full.map(\.id) == ["first", "last"])
        #expect(full.last?.files == [file] && full.last?.calendar == invite)
        var words = full
        words[1].files = nil
        words[1].calendar = nil
        #expect(store.messagesForRules("rooms") == words)
        let thread = try #require(store.thread("rooms"))
        let expected = try #require(MailSense.rules(thread, messages: full, me: store.me, now: now))
        #expect(expected.kind == .person && expected.needs)
        #expect(MailSense.backfill(store, now: now) == 1)
        #expect(store.sensed("rooms") == expected)
        #expect(MailSense.backfill(store, now: now) == 0)

        let code = MailMessage(id: "code", thread: "login", from: peer, subject: "Login code",
                               date: now, labels: ["INBOX"], text: "", html: "<p>Your code is 483921</p>", files: [])
        try #require(store.put([code]))
        await MailSense.run(store, now: now, model: false, changed: {})
        #expect(store.sensed("rooms") == expected)
        #expect(store.sensed("login")?.kind == .code)
        #expect(store.code(message: "code")?.code == "483921")
        #expect(store.messages(thread: "rooms") == full)
    }

    @Test func modelReaderStillReceivesFilesAndInvitations() async throws {
        let store = MailStore(file: MailStore.memory)
        store.set("me", "me@example.org")
        let mail = MailMessage(id: "ask", thread: "rooms", from: peer, date: now, labels: ["INBOX"],
                               text: "Can you open the west door?", files: [file], calendar: invite)
        try #require(store.put([mail]))
        await MailSense.run(store, now: now, model: true, reader: { [file, invite] message, _ in
            #expect(message.files == [file] && message.calendar == invite)
            return ("Asks to open the west door", true, false)
        }, changed: {})
        #expect(store.sensed("rooms")?.byModel == true)
    }
}
