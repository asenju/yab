import fcntl
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
GUARD = ROOT / "scripts/runs/guard_dev.py"


@unittest.skipUnless(sys.platform == "darwin", "Yab Dev uses macOS file locks")
class DevUpdateTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.checkout = self.home / "daily"
        self.lock = self.checkout / "build/.app.lock"
        self.lock.parent.mkdir(parents=True)
        self.lock.touch()
        self.profile = self.home / "Library/Application Support/Yab Dev/yab.lock"
        self.profile.parent.mkdir(parents=True)
        self.profile.write_text("12345\n")

    def guard(self, *args):
        return subprocess.run([sys.executable, GUARD, *args], cwd=self.checkout,
                              env={**os.environ, "HOME": str(self.home)},
                              capture_output=True, text=True)

    def test_running_browser_excludes_both_installers_and_build(self):
        with self.profile.open("rb") as browser:
            fcntl.flock(browser, fcntl.LOCK_EX | fcntl.LOCK_NB)
            result = self.guard("--enable")
            self.assertEqual(result.returncode, 0, result.stderr)
            for operation in (fcntl.lockf, fcntl.flock):
                with self.subTest(lock=operation.__name__), self.lock.open("r+b") as installer:
                    with self.assertRaises(BlockingIOError):
                        operation(installer, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.assertEqual(subprocess.run(["lockf", "-ks", "-t", "0", self.lock, "true"]).returncode, 75)
        with self.lock.open("r+b") as installer:
            fcntl.lockf(installer, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with self.profile.open("rb") as browser, self.assertRaises(BlockingIOError):
                fcntl.flock(browser, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.assertEqual(self.profile.read_text(), "12345\n")
        self.assertEqual(subprocess.run(["lockf", "-ks", "-t", "0", self.lock, "true"]).returncode, 0)

    def test_verify_does_not_silently_opt_in_and_setup_is_idempotent(self):
        self.assertNotEqual(self.guard().returncode, 0)
        self.assertFalse(self.lock.is_symlink())
        self.assertEqual(self.guard("--enable").returncode, 0)
        self.assertEqual(self.guard().returncode, 0)
        self.assertEqual(self.guard("--enable").returncode, 0)
        self.assertTrue(self.lock.samefile(self.profile))
        self.profile.unlink()
        self.assertNotEqual(self.guard().returncode, 0)
        self.assertFalse(self.profile.exists())

    def test_busy_or_unexpected_build_lock_is_preserved(self):
        with self.lock.open("r+b") as builder:
            fcntl.lockf(builder, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.assertNotEqual(self.guard("--enable").returncode, 0)
            self.assertFalse(self.lock.is_symlink())
        self.lock.write_text("unrelated")
        self.assertNotEqual(self.guard("--enable").returncode, 0)
        self.assertEqual(self.lock.read_text(), "unrelated")
        self.lock.unlink()
        self.lock.symlink_to(self.home / "other")
        self.assertNotEqual(self.guard("--enable").returncode, 0)
        self.assertEqual(self.lock.readlink(), self.home / "other")

    def test_build_refuses_live_target_promptly_and_keeps_other_builds_available(self):
        for name in ("build.sh", "scripts/runs/power.sh", "VERSION"):
            target = self.checkout / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, target)
        # Stop at the build-number validation, before compiling or touching an app.
        env = {"HOME": str(self.home), "PATH": os.environ["PATH"], "YAB_BUILD_NUMBER": "invalid",
               "YAB_APP_CACHE": "0", "YAB_BUILD_LOCK": str(self.home / "compile.lock")}

        def build():
            return subprocess.run(["bash", "build.sh"], cwd=self.checkout, env=env,
                                  capture_output=True, text=True, timeout=15)

        with self.profile.open("rb") as browser:
            fcntl.flock(browser, fcntl.LOCK_EX)
            self.assertIn("12-digit build number", build().stderr)
            self.assertEqual(self.guard("--enable").returncode, 0)
            blocked = build()
            self.assertEqual(blocked.returncode, 75, blocked.stderr)
            self.assertIn("Yab Dev", blocked.stderr)
            # Force a cache hit without touching a developer's real cache.
            cache = self.checkout / "scripts/runs/build_cache.py"
            cache.write_text("import sys\n"
                             "with open('calls', 'a') as f: print(sys.argv[1], file=f)\n"
                             "print('test-key')\n")
            env["YAB_APP_CACHE"] = "1"
            self.assertEqual(build().returncode, 75)
            self.assertEqual((self.checkout / "calls").read_text().splitlines(), ["app-key", "app-valid"])
        self.assertIn("12-digit build number", build().stderr)
        self.profile.unlink()
        self.assertIn("Unexpected Yab Dev build lock", build().stderr)
        self.assertFalse(self.profile.exists())
