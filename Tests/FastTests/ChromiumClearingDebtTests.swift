import Foundation
import Testing
@testable import Fast

struct ChromiumClearingDebtTests {
    /// Clear Data that reached WebKit but not Chromium is owed for the site
    /// and its subdomains, in that profile only, until it is paid.
    @Test func aSiteIsOwedUntilPaid() {
        var owed = ChromiumClearingDebt.adding("example.test", profile: "A", to: [:])
        owed = ChromiumClearingDebt.adding("example.test", profile: "A", to: owed)
        #expect(owed == ["A": ["example.test"]])
        #expect(ChromiumClearingDebt.owes(host: "example.test", profile: "A", in: owed))
        #expect(ChromiumClearingDebt.owes(host: "Mail.Example.test", profile: "A", in: owed))
        #expect(!ChromiumClearingDebt.owes(host: "notexample.test", profile: "A", in: owed))
        #expect(!ChromiumClearingDebt.owes(host: "example.test", profile: "B", in: owed))
        owed = ChromiumClearingDebt.paying("example.test", profile: "A", in: owed)
        #expect(owed.isEmpty)
        #expect(!ChromiumClearingDebt.owes(host: "example.test", profile: "A", in: owed))
    }

    /// Sign Out everywhere that Chromium didn't finish owes every site there.
    @Test func signingOutEverywhereOwesEverySite() {
        let owed = ChromiumClearingDebt.adding(ChromiumClearingDebt.everything, profile: "A", to: [:])
        #expect(ChromiumClearingDebt.owes(host: "chatgpt.com", profile: "A", in: owed))
        #expect(!ChromiumClearingDebt.owes(host: "chatgpt.com", profile: "B", in: owed))
    }

    /// #1131: a cache that couldn't be cleared is owed alone. The site was
    /// owed with it, and its new sign-in's cookies went at every start.
    @MainActor @Test func aFailedCacheClearOwesOnlyTheCache() async throws {
        struct Refused: Error {}
        let before = ChromiumClearingDebt.owed
        defer { ChromiumClearingDebt.owed = before }
        ChromiumClearingDebt.owed = [:]
        var cleared = 0
        try await ChromiumSiteData.dataThenCache(profile: "A") { cleared += 1 } cache: { throw Refused() }
        #expect(cleared == 1)
        #expect(ChromiumClearingDebt.owed == ["A": [ChromiumClearingDebt.cache]])
        #expect(!ChromiumClearingDebt.owes(host: "example.test", profile: "A"))
        // The data itself still there: the caller owes the whole of it.
        ChromiumClearingDebt.owed = [:]
        var cached = 0
        await #expect(throws: Refused.self) {
            try await ChromiumSiteData.dataThenCache(profile: "A") { throw Refused() } cache: { cached += 1 }
        }
        #expect(cached == 0)
        #expect(ChromiumClearingDebt.owed.isEmpty)
    }
}
