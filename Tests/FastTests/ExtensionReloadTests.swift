import AppKit
import Testing
import YabCoreClient
@testable import Fast

@MainActor
@Suite(.serialized)
struct ExtensionReloadTests {
    private func row(_ letter: Character, state: String = "ENABLED", views: [String] = []) throws -> ChromiumExtensions.Item {
        try ChromiumExtensions.Item(.object([
            "id": .string(String(repeating: letter, count: 32)), "name": .string(String(letter)),
            "state": .string(state), "views": .array(views.map(JSONValue.string))
        ]))
    }

    @Test func onlyEnabledExtensionsInTheDisplayedList() throws {
        let list = Extensions(signIn: UUID())
        let native = ChromiumExtensions(profile: "reload", privateMode: false)
        let active = try row("a"), off = try row("b", state: "DISABLED"), other = try row("c")
        let pending = try row("d", state: "ARRIVING")
        native.listedForTest([active, off, pending])
        defer { try? FileManager.default.removeItem(at: Extensions.list(of: list.signIn)) }
        list.takeNative(id: active.id, name: active.name, version: "1", enabled: true)
        list.takeNative(id: off.id, name: off.name, version: "1", enabled: false)
        list.takeNative(id: other.id, name: other.name, version: "1", enabled: true)
        #expect(ExtensionReload(list: list, native: native).ids == [active.id])
        #expect(ExtensionReload(list: list, native: nil).ids == [active.id, other.id])
        native.listedForTest([off])
        #expect(ExtensionReload(list: list, native: native).ids.isEmpty)
    }

    @Test func rejectsInvalidIDsAndPrivateProfilesBeforeOpeningChrome() async {
        let regular = ChromiumExtensions(profile: "reload-invalid", privateMode: false)
        let restricted = ChromiumExtensions(profile: "reload-private", privateMode: true)
        for (manager, id) in [(regular, "invalid"), (restricted, String(repeating: "a", count: 32))] {
            await #expect(throws: YabCoreError.self) { try await manager.reloadPackage(id) }
        }
    }

    @Test func rechecksEachEntryAndContinuesAfterAnError() async throws {
        let list = Extensions(signIn: UUID())
        let native = ChromiumExtensions(profile: "reload-mixed", privateMode: false)
        let first = try row("a"), next = try row("b"), last = try row("c")
        let open = try row("d", views: ["TAB_CONTENTS"])
        let disabled = try row("b", state: "DISABLED")
        native.listedForTest([first, next, open, last])
        var calls: [String] = []
        let result = await ExtensionReload(list: list, native: native).run { id in
            calls.append(id)
            if id == first.id {
                native.listedForTest([first, disabled, open, last])
                throw CocoaError(.fileReadUnknown)
            }
        }
        #expect(calls == [first.id, last.id])
        #expect(result.reloaded == 1)
        #expect(result.skipped == 3)
    }

    @Test func aMissingFolderDoesNotStopTheNextReloadOrEnableAnOffEntry() async throws {
        let list = Extensions(signIn: UUID())
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let id = "local-" + UUID().uuidString.lowercased()
        let off = id + "-off"
        try FileManager.default.createDirectory(at: Extensions.folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: Extensions.folder(for: id))
            try? FileManager.default.removeItem(at: Extensions.list(of: list.signIn))
        }
        try Data(#"{"manifest_version":3,"name":"New name","version":"2.0"}"#.utf8)
            .write(to: source.appendingPathComponent("manifest.json"))
        list.takeNative(id: id + "-gone", name: "Gone", version: "1", enabled: true, fromStore: false,
                        source: source.appendingPathComponent("missing"))
        list.takeNative(id: id, name: "Old name", version: "1", enabled: true, fromStore: false, source: source)
        list.takeNative(id: off, name: "Off", version: "1", enabled: false, fromStore: false, source: source)
        list.answerForTests = false
        // This local ID is WebKit-only. With WebKit asleep there is no
        // Chromium instance to restart, even though the copy is updated.
        let resting = Extensions.restsForChromium
        let result = await ExtensionReload(list: list, native: nil).run()
        #expect(result.reloaded == (resting ? 0 : 1))
        #expect(result.skipped == (resting ? 2 : 1))
        #expect(list.installed.first { $0.id == id }?.version == "2.0")
        #expect(list.installed.first { $0.id == off }?.enabled == false)
        #expect(list.installed.first { $0.id == off }?.version == "1")
        // A folder edit requesting more access still gets the ordinary
        // reload question. Declining it keeps the last accepted version.
        try Data(#"{"manifest_version":3,"name":"New name","version":"3.0","permissions":["history"]}"#.utf8)
            .write(to: source.appendingPathComponent("manifest.json"))
        let declined = await ExtensionReload(list: list, native: nil).run()
        #expect(declined.reloaded == 0)
        #expect(list.asked.count == 1)
        #expect(list.installed.first { $0.id == id }?.version == "2.0")
        list.setEnabled(id, false)
    }
}
