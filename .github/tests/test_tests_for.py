#!/usr/bin/env python3
"""Regression inputs from real PR file lists; no Swift build or network."""
import contextlib
import importlib.util
import io
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
PUBLIC = ROOT / 'scripts/runs/tests_for.py'
OVERLAY = ROOT / 'scripts/open-source/overlay/scripts/runs/tests_for.py'
SCRIPT = OVERLAY if OVERLAY.exists() else PUBLIC
spec = importlib.util.spec_from_file_location('public_tests_for', SCRIPT)
selector = importlib.util.module_from_spec(spec)
spec.loader.exec_module(selector)

# Real declaration excerpts from these exact PR heads. Only the two Calc
# method bodies are omitted; suite/type names and method signatures are real.
CALC_SPELL = """@MainActor
struct CalcTests {
    @Test func theLineUnderAnAnswerSpellsTheNumberShown() {
    }
}
"""
CALC_UNITS = """@MainActor
struct CalcTests {
    @Test func unitsBelowZero() {
    }
}
"""
SCOPE_WORDS = r"""import Foundation
import Testing
@testable import Fast

/// The words a site's results page was asked, read back from its address
/// for the field's recent searches of that site (Scopes.landed).
struct ScopeWordsTests {
    private let youtube = Scope(id: "youtube.com", name: "YouTube", template: "https://www.youtube.com/results?search_query=%s")
    private let wikipedia = Scope(id: "en.wikipedia.org", name: "Wikipedia", template: "https://en.wikipedia.org/wiki/%s")

    /// What the field sent comes back as it was typed, a plus included.
    @Test(arguments: ["c++ tutorial", "c++", "a+b=c", "rock & roll", "50% off", "swift ui"])
    func wordsTheFieldSentComeBackAsTyped(words: String) throws {
        let asked = try #require(youtube.url(for: words))
        #expect(youtube.words(in: asked) == words)
    }

    /// A plus written in the address is a space, as a site's own form sends one.
    @Test func aPlusInTheAddressIsASpace() throws {
        let page = try #require(URL(string: "https://www.youtube.com/results?search_query=swift+ui&sp=1"))
        #expect(youtube.words(in: page) == "swift ui")
    }

    @Test func wordsInAPathKeepTheirPlusToo() throws {
        let page = try #require(URL(string: "https://en.wikipedia.org/wiki/C%2B%2B"))
        #expect(wikipedia.words(in: page) == "C++")
        let spaced = try #require(URL(string: "https://en.wikipedia.org/wiki/Swift%20UI"))
        #expect(wikipedia.words(in: spaced) == "Swift UI")
    }

    @Test func anotherSitesPageHasNoWords() throws {
        let page = try #require(URL(string: "https://example.com/results?search_query=c%2B%2B"))
        #expect(youtube.words(in: page) == nil)
    }
}

"""

CLI_MISTYPED = r"""import Testing
@testable import Fast

/// `yab WORD` with a word that is no command used to start an agent task.
struct CliMistypedTests {
    @Test(arguments: [["tabs"], ["feedback", "--help"], ["feedback", "-h"], ["open", "tabs", "--help"], ["list-tabs"],
                      ["tabs", "--socket", "/tmp/yab.sock"]])
    func mistypedCommandIsNotATask(args: [String]) {
        #expect(Cli.mistyped(args) == args[0])
    }

    @Test(arguments: [["find the unread message from Alex in Slack"], ["summarize", "my", "tabs"],
                      ["Summarize"], ["what's new?"], ["https://example.com"], [],
                      // What the agent answers itself.
                      ["list"], ["stop", "a1b2"], ["steer", "a1b2", "slower"], ["memory"],
                      // A flag first is the task's own, or a mistake the agent names.
                      ["--model", "opus", "tabs"]])
    func sentencesStayTasks(args: [String]) {
        #expect(Cli.mistyped(args) == nil)
    }

    /// A one-word follow-up to a session was refused as a mistyped command:
    /// resume reaches its own command, and the words it hands the agent are
    /// never asked.
    @Test(arguments: [["session", "resume", "a1b2", "yes"], ["sessions", "resume", "a1b2", "yes", "--socket", "/tmp/yab.sock"]])
    func resumeFollowUpIsNotRefused(args: [String]) {
        #expect(Cli.command(args) == args[0])
        #expect(Cli.mistyped(["--resume", "a1b2", "yes"]) == nil)
    }

    /// `yab agent WORD` is a task as typed: only a bare `yab WORD` is asked.
    @Test func agentWordsAreATask() {
        #expect(Cli.command(["agent", "tabs"]) == "agent")
    }
}

"""

LINK_EXTENSION = r"""import AppKit
import Testing
import WebKit
@testable import Fast

/// A small window's page is the one tab of an extension window of its own,
/// active there, so an extension pressed in it acts on that page. In the
/// handoff suite, serialized with it: each opens a real small window.
extension LinkWindowHandoffTests {
    private static func extensionPage(_ name: String) -> URL {
        URL(string: "data:text/html,%3Ctitle%3E\(name)%3C/title%3E")!
    }

    private static func blankExtension() async throws -> WKWebExtensionContext {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yab-link-ext-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"{"manifest_version": 3, "name": "Blank", "version": "1.0"}"#
            .write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        return WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: folder))
    }

    @Test func aSmallWindowIsAnExtensionWindowOfItsOwn() async throws {
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let owner = Extensions.shared
        let browser = Browser(windowID: UUID())
        owner.follow(browser)
        var mini: LinkWindow?
        defer {
            mini?.window.close()
            mini?.window.contentView = nil
            owner.unfollow(browser)
            browser.letGo()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(browser.windowID!.uuidString).json"))
        }
        let front = browser.open(Self.extensionPage("Front"), foreground: true)
        let tab = browser.blankTab()
        browser.prepare(tab)
        browser.outside.append(tab)
        tab.go(to: Self.extensionPage("Small"))
        let page = tab.page
        LinkWindow.present(tab, for: browser)
        let link = try #require(LinkWindow.owning(page: page))
        mini = link
        link.window.setFrameOrigin(NSPoint(x: -30000, y: 0))
        try await Task.sleep(for: .milliseconds(250))

        #expect(owner.told(tab) == link.extensionKey)
        #expect(owner.told(front) == browser.windowID)
        let context = try await Self.blankExtension()
        let own = try #require(owner.window(of: tab))
        #expect(own.link === link)
        #expect(own.windowType(for: context) == .popup)
        #expect(own.tabs(for: context).count == 1)
        #expect((own.activeTab(for: context) as? ExtensionTab)?.tab === tab)
        #expect(owner.adapter(for: tab).isSelected(for: context))
        #expect(owner.adapter(for: tab).indexInWindow(for: context) == 0)
        // The browser's window keeps its own tab in front, and doesn't list the small window's page.
        let row = try #require(owner.window(of: front))
        #expect((row.activeTab(for: context) as? ExtensionTab)?.tab === front)
        #expect(!row.tabs(for: context).contains { ($0 as? ExtensionTab)?.tab === tab })

        // Closed: its page and its window are gone to WebKit.
        link.window.close()
        link.window.contentView = nil
        mini = nil
        try await Task.sleep(for: .milliseconds(250))
        #expect(owner.told(tab) == nil)
        #expect(!owner.webExtensionController(owner.controller, openWindowsFor: context)
            .contains { ($0 as? ExtensionWindow)?.isLink == true })
    }
}

"""

HOSTED_ENVIRONMENT = r"""import AppKit
import SwiftUI
import Testing
@testable import Fast

private final class Seen {
    var assisted: Bool?
    var scheme: ColorScheme?
}

private struct Reader: View {
    let seen: Seen
    @Environment(\.accessibilityEnabled) private var assisted
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        seen.assisted = assisted
        seen.scheme = scheme
        return Color.clear.frame(width: 10, height: 10)
    }
}

@MainActor
struct HostedEnvironmentTests {
    private func read(_ root: some View) {
        let host = NSHostingView(rootView: AnyView(root))
        host.frame = NSRect(x: 0, y: 0, width: 10, height: 10)
        host.layoutSubtreeIfNeeded()
    }

    @Test func aHostKeepsItsOwnAccessibilityAndTakesTheRest() throws {
        _ = NSApplication.shared
        let own = Seen()
        read(Reader(seen: own))
        let assisted = try #require(own.assisted)

        var copied = EnvironmentValues()
        copied.accessibilityEnabled = !assisted
        copied.colorScheme = .dark
        let hosted = Seen()
        read(Reader(seen: hosted).hosted(in: copied))

        #expect(hosted.assisted == assisted)
        #expect(hosted.scheme == .dark)
    }
}
"""

CASES = (
    (945, '78db2d1aaed9f1c07b1b9ec41f99b224d7c9cfe3',
     ['Sources/Fast/Calculator.swift', 'Tests/FastTests/CalcTests.swift'],
     'CalcTests', CALC_SPELL),
    (956, '643b2b0ffac25b42fb66e1de7847b9b0d2909b61',
     ['Sources/Fast/Calculator.swift', 'Tests/FastTests/CalcTests.swift'],
     'CalcTests', CALC_UNITS),
    (958, '0659baa11be45f1e19522a16adf98f8269fee233',
     ['Sources/Fast/Scopes.swift', 'Tests/FastTests/ScopeWordsTests.swift'],
     'ScopeWordsTests', SCOPE_WORDS),
    (879, '3725421282a0fb8e52a001c3f2b32e195abc0733',
     ['Sources/Fast/Cli.swift', 'Tests/FastTests/CliMistypedTests.swift'],
     'CliMistypedTests', CLI_MISTYPED),
    (966, '196440708d16fe9987ee13234ee97e9098a495d1',
     ['Tests/FastTests/LinkWindowExtensionsTests.swift'],
     'LinkWindowHandoffTests', LINK_EXTENSION),
)
LINK_BASE = """@Suite(.serialized)
@MainActor
struct LinkWindowHandoffTests {
    @Test func transferringTheLoadedMiniPageImmediatelyRemovesItsBodyBackdrop() async throws {
    }
}
"""


class PublicSuiteSelectionTests(unittest.TestCase):
    def write(self, root, path, text):
        target = root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def test_actual_pr_declarations_select_real_types_not_file_stems(self):
        for number, head, files, expected, declaration in CASES:
            with self.subTest(pr=number, head=head), tempfile.TemporaryDirectory() as directory:
                tree = Path(directory)
                self.write(tree, files[-1], declaration)
                if number == 966:
                    self.write(tree, 'Tests/FastTests/LinkWindowHandoffTests.swift', LINK_BASE)
                else:
                    # Real source declarations resolve Calculator.swift to Calc,
                    # rather than inventing an alias or forcing a PR-specific filter.
                    self.write(tree, files[0], (ROOT / files[0]).read_text())
                inventory = selector.suites_at(tree)
                picked = selector.select(files, inventory)
                self.assertIsNotNone(picked)
                self.assertIn(expected, picked)
                self.assertEqual(inventory['files'][files[-1]], {expected})
                if number == 966:
                    self.assertNotIn('LinkWindowExtensionsTests', inventory['suites'])

    def test_actual_908_hosted_type_is_selected_without_helper_types(self):
        # PR908 exact 38c465bfb9d3f1dbe88b86c3b6383b2f8fed55f0.
        # Its broader source diff still needs a separately reviewed mapping;
        # selection of this test file alone does not prove the whole PR covered.
        with tempfile.TemporaryDirectory() as directory:
            tree = Path(directory)
            path = 'Tests/FastTests/HostedEnvironmentTests.swift'
            self.write(tree, path, HOSTED_ENVIRONMENT)
            inventory = selector.suites_at(tree)
            self.assertEqual(selector.select([path], inventory), {'HostedEnvironmentTests'})
            self.assertNotIn('Seen', inventory['suites'])
            self.assertNotIn('Reader', inventory['suites'])

    def test_renamed_multisuite_file_and_helper_are_not_filename_suites(self):
        with tempfile.TemporaryDirectory() as directory:
            tree = Path(directory)
            path = 'Tests/FastTests/MisleadingFile.swift'
            self.write(tree, path, """struct ArithmeticChecks {
                @Test func sum() {}
            }
            class ExistingLegacy: XCTestCase { func testRoundTrip() {} }
            struct HelperOnly { func helper() {} }
            """)
            inventory = selector.suites_at(tree)
            self.assertEqual(selector.select([path], inventory), {'ArithmeticChecks', 'ExistingLegacy'})
            self.assertNotIn('MisleadingFile', inventory['suites'])
            self.assertNotIn('HelperOnly', inventory['suites'])

    def test_comments_strings_and_unresolved_extensions_do_not_invent_suites(self):
        with tempfile.TemporaryDirectory() as directory:
            tree = Path(directory)
            self.write(tree, 'Tests/FastTests/Noise.swift', '\n'.join([
                '// struct CommentTests { @Test func fake() {} }',
                '/* nested /* struct MoreFake {} */ comments */',
                'let source = #"struct StringTests { @Test func fake() {} }"#',
                'let pattern = /struct RegexTests { @Test func fake() {} }/',
                'extension MissingType { @Test func unknown() {} }',
            ]))
            inventory = selector.suites_at(tree)
            self.assertEqual(inventory['suites'], set())
            self.assertIsNone(selector.select(['Tests/FastTests/Noise.swift'], inventory))

    def test_nested_declared_suite_has_its_real_qualified_type(self):
        with tempfile.TemporaryDirectory() as directory:
            tree = Path(directory)
            self.write(tree, 'Tests/FastTests/OtherName.swift',
                       'enum Namespace { struct NestedChecks { @Test func check() {} } }')
            inventory = selector.suites_at(tree)
            self.assertEqual(selector.select(['Tests/FastTests/OtherName.swift'], inventory), {'Namespace.NestedChecks'})

    def test_mixed_mapped_and_unmapped_source_is_explicitly_incomplete(self):
        with tempfile.TemporaryDirectory() as directory:
            tree = Path(directory)
            self.write(tree, 'Tests/FastTests/Renamed.swift', CALC_SPELL)
            self.write(tree, 'Sources/Fast/Calculator.swift', 'enum Calc {}')
            self.write(tree, 'Sources/Fast/Other.swift', 'struct NoCoveredArea {}')
            inventory = selector.suites_at(tree)
            self.assertEqual(selector.select(['Sources/Fast/Calculator.swift'], inventory), {'CalcTests'})
            self.assertIsNone(selector.select(['Sources/Fast/Calculator.swift', 'Sources/Fast/Other.swift'], inventory))

    def test_source_names_use_actual_current_declarations(self):
        inventory = selector.suites_at(ROOT)
        self.assertIn('MailSlotsTests', inventory['suites'])
        self.assertEqual(selector.select(['Sources/MailCore/MailSlots.swift'], inventory), {'MailSlotsTests'})

    def test_exact_matches_keep_package_and_permission_coverage(self):
        inventory = selector.suites_at(ROOT)
        packages = selector.select(['Sources/Fast/ChromiumExtensionPackages.swift'], inventory)
        self.assertTrue({'ChromiumExtensionPackagesTests', 'ChromiumStoreInstallsTests',
                         'ExtensionOneListTests', 'UnpackedIdentityTests'} <= packages)
        self.assertNotIn('ExtensionPrivateTabsTests', packages)

        page = selector.select(['Sources/Fast/ChromiumPage.swift'], inventory)
        self.assertTrue({'ChromiumPageTests', 'ChromiumQuestionRequestTests'} <= page)
        self.assertNotIn('ChromiumExtensionPackagesTests', page)

    def test_acronyms_split_as_single_words(self):
        self.assertEqual(selector.words('BoostAI'), ['Boost', 'AI'])
        self.assertEqual(selector.words('ChromiumDRMExtensionTests'), ['Chromium', 'DRM', 'Extension', 'Tests'])
        self.assertEqual(selector.words('PDFDesk'), ['PDF', 'Desk'])
        self.assertEqual(selector.words('MailIMAPSyncTests'), ['Mail', 'IMAP', 'Sync', 'Tests'])
        self.assertEqual(selector.words('CRX3Parser'), ['CRX3', 'Parser'])

    def test_multiword_sources_stay_focused_and_handle_extensions_and_fallbacks(self):
        inventory = selector.suites_at(ROOT)
        self.assertEqual(
            selector.select(['Sources/Fast/SitePermissions.swift'], inventory),
            {'SitePermissionsTests', 'SitePermissionsChromiumTests', 'ChromiumQuestionsTests'},
        )
        self.assertEqual(
            selector.select(['Sources/Fast/ChromiumPrivateProfiles.swift'], inventory),
            {'ChromiumPrivateProfilesTests'},
        )
        self.assertEqual(
            selector.select(['Sources/Fast/MailAgent.swift'], inventory),
            {'MailAgentToolsTests'},
        )
        self.assertEqual(
            selector.select(['Sources/Fast/MailLabels.swift'], inventory),
            {'MailLabelTests'},
        )
        popup = selector.select(['Sources/Fast/ChromiumPage+Popup.swift'], inventory)
        self.assertIn('ChromiumPopupPacketTests', popup)
        self.assertIn('PagePopupEventsTests', popup)
        self.assertNotIn('ChromiumExtensionPackagesTests', popup)
        self.assertNotIn('PageHandoffTests', popup)

        # Tier 2 (>=2 shared words) narrows 3-word names without sweeping every Chromium* suite.
        ext_sync = selector.select(['Sources/Fast/ChromiumExtensionSync.swift'], inventory)
        self.assertIn('ChromiumExtensionsTests', ext_sync)
        self.assertNotIn('ChromiumPageTests', ext_sync)

        # Tier 3 fallback still applies when no multi-word match exists, and repeated stems
        # remain anchored to the first word of the suite name.
        with tempfile.TemporaryDirectory() as directory:
            tree = Path(directory)
            self.write(tree, 'Sources/Fast/ChromiumQuirk.swift', 'struct ChromiumQuirk {}')
            self.write(tree, 'Sources/Fast/FooFoo.swift', 'struct FooFoo {}')
            self.write(tree, 'Tests/FastTests/ChromiumOtherTests.swift', 'struct ChromiumOtherTests { @Test func ok() {} }')
            self.write(tree, 'Tests/FastTests/FooStartTests.swift', 'struct FooStartTests { @Test func ok() {} }')
            self.write(tree, 'Tests/FastTests/BarFooTests.swift', 'struct BarFooTests { @Test func ok() {} }')
            mini = selector.suites_at(tree)
            self.assertEqual(selector.select(['Sources/Fast/ChromiumQuirk.swift'], mini), {'ChromiumOtherTests'})
            self.assertEqual(selector.select(['Sources/Fast/FooFoo.swift'], mini), {'FooStartTests'})

    def test_trailing_escaped_backslash_keeps_gemini_accounts_in_the_inventory(self):
        inventory = selector.suites_at(ROOT)
        selected = selector.select(['Sources/Fast/GeminiAccount.swift'], inventory)
        self.assertIn('GeminiAccountsTests', selected)

    def test_offline_fixture_changes_run_their_consumers(self):
        cases = {
            'Tests/Fixtures/Calls/slack/huddle-window.html': 'CallStageSlackTests',
            'Tests/Fixtures/Calls/zoom/chat-open.html': 'CallStageZoomTests',
            'Tests/Fixtures/GeminiACP/fake_agy.py': 'GeminiACPTests',
        }
        inventory = {'suites': set(cases.values())}
        for path, suite in cases.items():
            with self.subTest(path=path):
                self.assertEqual(selector.select([path], inventory), {suite})
        self.assertEqual(selector.select(list(cases), inventory), inventory['suites'])
        self.assertIsNone(selector.select(list(cases), {'suites': set()}))

    def test_docs_helpers_and_unmapped_swift_are_distinct(self):
        with tempfile.TemporaryDirectory() as directory:
            tree = Path(directory)
            self.write(tree, 'Tests/FastTests/Helper.swift', 'struct Helper {}')
            inventory = selector.suites_at(tree)
            self.assertEqual(selector.select(['CONTRIBUTING.md'], inventory), set())
            self.assertIsNone(selector.select(['Tests/FastTests/Helper.swift'], inventory))
            self.assertIsNone(selector.select(['Sources/Fast/Missing.swift'], inventory))
            self.assertIsNone(selector.select(['Package.swift'], inventory))

    def test_invalid_base_reports_failure_and_prints_no_filter(self):
        error = subprocess.CalledProcessError(128, ['git', 'diff'], stderr='bad revision missing-base')
        stdout, stderr = io.StringIO(), io.StringIO()
        with patch.object(selector, 'changed', side_effect=error), contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            self.assertEqual(selector.main(['--since', 'missing-base']), 2)
        self.assertEqual(stdout.getvalue(), '')
        self.assertIn('bad revision missing-base', stderr.getvalue())

    def test_committed_diff_is_bounded_to_the_exact_head(self):
        result = subprocess.CompletedProcess([], 0, stdout='Sources/Fast/Scopes.swift\nTests/FastTests/ScopeWordsTests.swift\n')
        with patch.object(selector.subprocess, 'run', return_value=result) as run:
            self.assertEqual(selector.changed(ROOT, 'base-sha'), CASES[2][2])
        self.assertEqual(run.call_args.args[0][-3:], ['base-sha', 'HEAD', '--'])
        self.assertTrue(run.call_args.kwargs['check'])

    def test_zero_selected_and_unfinished_runtime_logs_do_not_pass(self):
        self.assertFalse(selector.completed_nonempty('Executed 0 tests, with 0 failures\nTest run with 0 tests passed'))
        self.assertFalse(selector.completed_nonempty('Suite ScopeWordsTests started.'))
        self.assertFalse(selector.completed_nonempty('Test run with 72 tests in 3 suites failed'))
        self.assertTrue(selector.completed_nonempty('Test run with 9 tests in 1 suite passed'))
        self.assertTrue(selector.completed_nonempty('Executed 4 tests, with 0 failures (0 unexpected)'))

    def test_mixed_log_requires_both_runners_to_finish_and_do_work(self):
        legacy = ("Test Suite 'All tests' passed at 2026-12-28 00:02:15.098.\n"
                  "\t Executed 347 tests, with 3 tests skipped and 0 failures (0 unexpected)\n")
        passed = '✔ Test example() passed after 0.001 seconds.\n'
        summary = '✔ Test run with 1 test in 1 suite passed after 0.001 seconds.\n'
        self.assertTrue(selector.completed_mixed(legacy + passed + summary))
        selected = legacy.replace('All tests', 'Selected tests').replace('3 tests skipped and ', '')
        self.assertTrue(selector.completed_mixed(selected + passed + summary))
        for log in (legacy + passed, legacy + summary, passed + summary,
                    legacy.replace('347', '3') + passed + summary,
                    legacy.replace('All tests', 'ExampleTests') + passed + summary,
                    legacy + passed + summary.replace('1 test', '0 tests'),
                    legacy + passed + '✘ Test another() recorded an issue\n' + summary):
            with self.subTest(log=log):
                self.assertFalse(selector.completed_mixed(log))

    def test_missing_exported_helper_fails_the_actual_workflow_step(self):
        workflow = (ROOT / '.github/workflows/ci.yml').read_text()
        block = workflow.split('      - name: Suites for the changed files\n', 1)[1]
        body = block.split('        run: |\n', 1)[1].split('      - name:', 1)[0]
        body = '\n'.join(line[10:] for line in body.splitlines() if line.startswith('          '))
        body = re.sub(r'\$\{\{ github\.event_name \}\}', 'pull_request', body)
        body = re.sub(r'\$\{\{ github\.event\.(?:pull_request\.base\.sha|before) \}\}', 'base-sha', body)
        # There is deliberately no helper or Swift toolchain in this tree.
        # The actual workflow must stop at the missing selector, not claim
        # empty coverage or reach a native command.
        with tempfile.TemporaryDirectory() as directory:
            run = subprocess.run(['bash', '-e', '-o', 'pipefail', '-c', body], cwd=directory,
                                 capture_output=True, text=True)
        self.assertNotEqual(run.returncode, 0)
        self.assertNotIn('No Swift inputs changed', run.stdout)
        self.assertNotIn('supplies no targeted proof', run.stdout)


if __name__ == '__main__':
    unittest.main()
