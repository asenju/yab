"""Exercise the same timestamp cache commands as CI, with a fresh checkout."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/runs/build_cache.py"


class BuildCacheTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.manifest = self.root / ".build/inputs.json"
        self.files = {}
        for folder in ("Sources/Fast", "YabCore/Client/Sources/YabCoreClient",
                       "Tests/FastTests", "Tests/MailCoreTests", "Tests/MailCoreFakes",
                       "Tests/Fixtures"):
            path = self.root / folder / "Example.swift"
            path.parent.mkdir(parents=True)
            path.write_text("let n = 1")
            self.files[folder] = path

    def cache(self, command, *flags):
        subprocess.run([sys.executable, SCRIPT, command, self.manifest, *flags],
                       cwd=self.root, check=True, stdout=subprocess.PIPE)

    def test_checkout_restores_all_swift_targets_but_skips_fixtures(self):
        self.cache("record-sources", "--include-tests")
        stamps = {folder: p.stat().st_mtime_ns for folder, p in self.files.items()}
        for folder, path in self.files.items():
            new = stamps[folder] + 10_000_000_000
            os.utime(path, ns=(new, new))
        self.cache("prepare-sources", "--include-tests")
        for folder, path in self.files.items():
            with self.subTest(folder=folder):
                if folder == "Tests/Fixtures":
                    self.assertNotEqual(path.stat().st_mtime_ns, stamps[folder])
                else:
                    self.assertEqual(path.stat().st_mtime_ns, stamps[folder])

    def test_changed_test_cannot_keep_a_cached_timestamp(self):
        self.cache("record-sources", "--include-tests")
        path = self.files["Tests/FastTests"]
        stamp = path.stat().st_mtime_ns
        path.write_text("let n = 2")
        os.utime(path, ns=(stamp, stamp))
        self.cache("prepare-sources", "--include-tests")
        self.assertNotEqual(path.stat().st_mtime_ns, stamp)
        self.assertEqual(path.read_text(), "let n = 2")

    def test_default_app_build_leaves_tests_out(self):
        self.cache("record-sources")
        files = json.loads(self.manifest.read_text())["files"]
        self.assertEqual(set(files), {"Sources/Fast/Example.swift",
                                      "YabCore/Client/Sources/YabCoreClient/Example.swift"})


if __name__ == "__main__":
    unittest.main()
