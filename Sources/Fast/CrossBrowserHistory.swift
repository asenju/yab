import Foundation
import SQLite3

/// Only the History field asks for these rows. They never enter the diary,
/// address completions, sync, the extension API or the agent's history tool.
enum CrossBrowserHistory {
    // Codex's web browser has a dedicated partition. Never walk its parent,
    // which also contains unrelated app and connector data.
    static let codex = Chromium.Source(name: "Codex", folder: "Codex/Default/Partitions/codex-browser-app",
                                       service: "", account: "", bundle: "com.openai.codex")

    static var sources: [Chromium.Source] {
        OtherHistory.sources(choices: OtherHistory.choices, ownOnly: OtherHistory.ownOnly) {
            if Store.testing { return Chromium.standIns.withLock { $0 } }
            return Chromium.known + [codex]
        }
    }

    struct Match {
        let url: URL
        let title: String
        let browser: String
        let at: Date
        let key: String
    }

    struct Request {
        let terms: [String]
        let host: String?
        let from: Date?
        let to: Date?

        init(_ filter: Diary.Filter, since: Double?) {
            terms = Diary.terms(filter.words).map { word in
                // A remembered action ("contributions") can be titled with
                // its actor ("contributors"). Keep the common stem.
                for suffix in ["tions", "tion"] where word.count >= suffix.count + 5 && word.hasSuffix(suffix) {
                    return String(word.dropLast(suffix.count - 1))
                }
                return word
            }
            host = filter.host
            from = [filter.from, since.map(Date.init(timeIntervalSince1970:))].compactMap { $0 }.max()
            to = filter.to
        }

        func matches(_ title: String, address: String) -> Bool {
            let text = (title + " " + address).lowercased()
            return terms.allSatisfy { text.contains($0) }
        }
    }

    /// At most one scanner per process. A canceled query yields between
    /// profiles and rows, without delaying the diary's own queue.
    static let queue = DispatchQueue(label: "yab.history.other", qos: .userInitiated)

    static func find(_ request: Request, in sources: [Chromium.Source], canceled: () -> Bool = { false }) -> [Match] {
        var pages = [String: Match]()
        for source in sources {
            if canceled() { return [] }
            let profiles = source.name == codex.name ? [source.root] : source.profiles
            for profile in profiles where !["Guest Profile", "System Profile"].contains(profile.lastPathComponent) {
                if canceled() { return [] }
                let file = profile.appendingPathComponent("History")
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                for hit in read(file, browser: source.name, request: request, canceled: canceled) {
                    if let old = pages[hit.key], old.at >= hit.at { continue }
                    pages[hit.key] = hit
                }
            }
        }
        return Array(pages.values.sorted { $0.at != $1.at ? $0.at > $1.at : $0.key < $1.key }.prefix(60))
    }

    /// Chromium can hold an exclusive lock for the lifetime of the browser.
    /// Use a private copy-on-write snapshot, including an uncheckpointed WAL.
    /// Discard a racing copy or an in-progress rollback journal.
    private static func snapshot(_ file: URL, into copy: URL) throws -> Bool {
        let fm = FileManager.default
        let wal = URL(fileURLWithPath: file.path + "-wal")
        let journal = URL(fileURLWithPath: file.path + "-journal")
        struct Stamp: Equatable {
            let number: UInt64
            let bytes: UInt64
            let modified: Date
        }
        func stamp(_ part: URL) throws -> Stamp {
            let info = try fm.attributesOfItem(atPath: part.path)
            guard info[.type] as? FileAttributeType == .typeRegular,
                  let number = info[.systemFileNumber] as? UInt64, let size = info[.size] as? UInt64,
                  let date = info[.modificationDate] as? Date else { throw CocoaError(.fileReadUnknown) }
            return Stamp(number: number, bytes: size, modified: date)
        }
        func stable() throws -> [Stamp] {
            if fm.fileExists(atPath: journal.path) {
                _ = try stamp(journal)
                let handle = try FileHandle(forReadingFrom: journal)
                defer { try? handle.close() }
                if let prefix = try handle.read(upToCount: 8), prefix.contains(where: { $0 != 0 }) { return [] }
            }
            return try [stamp(file)] + (fm.fileExists(atPath: wal.path) ? [stamp(wal)] : [])
        }
        let before = try stable()
        guard !before.isEmpty else { return false }
        try fm.copyItem(at: file, to: copy)
        if before.count > 1 { try fm.copyItem(at: wal, to: URL(fileURLWithPath: copy.path + "-wal")) }
        return try before == stable()
    }

    private static func read(_ file: URL, browser: String, request: Request, canceled: () -> Bool) -> [Match] {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("yab-history-" + UUID().uuidString)
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: false,
                                       attributes: [.posixPermissions: 0o700])) != nil else { return [] }
        defer { try? fm.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("History")
        guard (try? snapshot(file, into: copy)) == true, !canceled() else { return [] }
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(copy.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else { return [] }
        // Narrow by a literal term in SQLite before decoding URLs in Swift.
        let term = request.terms.filter { $0.utf8.allSatisfy { $0 < 128 } }.max { $0.count < $1.count }
        let sql = """
        SELECT url, title, last_visit_time FROM urls
        WHERE hidden = 0 AND visit_count > 0 AND last_visit_time > 0
        \(term == nil ? "" : "AND (title LIKE ?1 OR url LIKE ?1)")
        ORDER BY last_visit_time DESC
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        if let term { sqlite3_bind_text(statement, 1, "%" + term + "%", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        var hits = [Match]()
        while !canceled(), sqlite3_step(statement) == SQLITE_ROW {
            let at = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 2)) / 1_000_000 - 11_644_473_600)
            if let from = request.from, at < from { break }
            if let to = request.to, at >= to { continue }
            guard let raw = sqlite3_column_text(statement, 0) else { continue }
            let address = String(cString: raw)
            let title = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            guard request.matches(title, address: address),
                  let url = URL(string: address), url.scheme == "https" || url.scheme == "http",
                  url.user == nil, url.password == nil, !Diary.host(url).isEmpty, !Diary.isSignIn(url) else { continue }
            if let host = request.host, Diary.host(url) != host, !Diary.host(url).hasSuffix("." + host) { continue }
            hits.append(Match(url: url, title: title, browser: browser, at: at, key: Diary.key(url)))
            if hits.count == 60 { break }
        }
        return hits
    }
}
