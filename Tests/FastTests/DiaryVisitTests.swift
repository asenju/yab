import Foundation
import Testing
@testable import Fast

struct DiaryVisitTests {
    @Test func visitsHaveTheirSpaceAndQuietFlagAtInsert() {
        let (diary, folder) = DayThreadsTests.diary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tab = UUID(), space = UUID()
        let url = URL(string: "https://example.com/work")!
        let imported = URL(string: "https://example.com/import")!
        diary.queue.sync {
            diary.exec("""
            CREATE TEMP TABLE inserted(key, space, quiet);
            CREATE TEMP TRIGGER capture AFTER INSERT ON visits BEGIN
              INSERT INTO inserted VALUES(NEW.key, NEW.space, NEW.quiet);
            END;
            """)
        }
        diary.visit(url, title: "Work", tab: tab, space: space, quiet: true)
        diary.visit(url, title: "Reload", tab: tab)
        diary.visit(URL(string: "https://example.com/home")!, title: "Home", tab: UUID())
        diary.absorb([History.Trace(key: Diary.key(imported), title: "Import", url: imported, last: Date(), count: 4)])
        diary.queue.sync {
            #expect(diary.int("SELECT count(*) FROM inserted", []) == 3)
            #expect(diary.int("SELECT quiet FROM inserted WHERE space = ?", [space.uuidString]) == 1)
            #expect(diary.int("SELECT quiet FROM inserted WHERE key = 'example.com/home' AND space = ''", []) == 0)
            #expect(diary.int("SELECT quiet FROM inserted WHERE key = 'example.com/import' AND space IS NULL", []) == 0)
            #expect(diary.int("SELECT count FROM pages WHERE key = 'example.com/import'", []) == 4)
            #expect(diary.int("SELECT count FROM pages WHERE key = 'example.com/work'", []) == 1)
        }
    }

    @Test(arguments: ["IGNORE", "ABORT, 'rejected'"])
    func failedRedirectDoesNotLeaveAPageOrReuseTheDeletedVisit(_ failure: String) {
        let (diary, folder) = DayThreadsTests.diary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tab = UUID(), start = URL(string: "https://example.com/start")!
        diary.queue.sync {
            diary.exec("""
            CREATE TEMP TRIGGER reject BEFORE INSERT ON visits WHEN NEW.quiet = 1
            BEGIN SELECT RAISE(\(failure)); END;
            """)
        }
        diary.visit(start, title: "Start", tab: tab)
        diary.visit(URL(string: "https://example.com/end")!, title: "End", tab: tab, quiet: true)
        diary.queue.sync {
            #expect(diary.int("SELECT count(*) FROM visits", []) == 0)
            #expect(diary.int("SELECT count(*) FROM pages", []) == 0)
            #expect(diary.int("SELECT count(*) FROM words", []) == 0)
        }
        diary.visit(start, title: "Back", tab: tab)
        diary.queue.sync {
            #expect(diary.string("SELECT key FROM visits", []) == Diary.key(start))
            #expect(diary.string("SELECT title FROM pages", []) == "Back")
        }
    }

    @Test func aDiaryWithoutThreadColumnsStillRecordsVisits() {
        let (diary, folder) = DayThreadsTests.diary()
        defer { try? FileManager.default.removeItem(at: folder) }
        diary.queue.sync {
            diary.exec("DROP TABLE visits; CREATE TABLE visits(id INTEGER PRIMARY KEY, key TEXT NOT NULL, at REAL NOT NULL)")
        }
        let url = URL(string: "https://example.com/work")!
        diary.visit(url, title: "Work", tab: UUID())
        diary.queue.sync {
            #expect(diary.string("SELECT key FROM visits", []) == Diary.key(url))
            #expect(diary.int("SELECT count FROM pages", []) == 1)
        }
    }
}
