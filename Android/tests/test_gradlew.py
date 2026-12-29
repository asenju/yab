"""Exercise the Android launcher without a JDK, Gradle download or network."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


class GradleLauncherTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.project = self.root / "Android project"
        self.project.mkdir()
        self.launcher = self.project / "gradlew"
        shutil.copy2(Path(__file__).resolve().parents[1] / "gradlew", self.launcher)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        (self.bin / "python3").symlink_to(sys.executable)
        (self.bin / "dirname").symlink_to(shutil.which("dirname"))

    def install_gradle(self, code=0):
        gradle = self.bin / "gradle"
        gradle.write_text(f'#!/bin/sh\nprintf "%s\\n" "$PWD" "$@"\nexit {code}\n')
        gradle.chmod(0o755)

    def launch(self, *args):
        return subprocess.run([self.launcher, *args], cwd=self.root, env={"PATH": str(self.bin)},
                              capture_output=True, text=True, timeout=10)

    def test_installed_gradle_runs_in_project_and_preserves_arguments(self):
        self.install_gradle()
        args = ["--offline", ":app:testDebugUnitTest", "-Pname=a b", "", "*.kt"]
        result = self.launch(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [str(self.project), *args])

    def test_installed_gradle_failure_reaches_caller(self):
        self.install_gradle(41)
        result = self.launch("check")
        self.assertEqual(result.returncode, 41, result.stderr)

    def test_local_helper_takes_precedence_even_on_failure(self):
        self.install_gradle()
        helper = self.project / "scripts" / "gradle.py"
        helper.parent.mkdir()
        helper.write_text("import json, sys\nprint(json.dumps(sys.argv[1:]))\nsys.exit(42)\n")
        result = self.launch("check", "-Pname=a b")
        self.assertEqual(result.returncode, 42, result.stderr)
        self.assertEqual(json.loads(result.stdout), ["check", "-Pname=a b"])

    def test_missing_gradle_reports_both_options(self):
        result = self.launch("--version")
        self.assertEqual(result.returncode, 127, result.stderr)
        self.assertIn("scripts/gradle.py", result.stderr)
        self.assertIn("Gradle", result.stderr)
        self.assertIn("PATH", result.stderr)


if __name__ == "__main__":
    unittest.main()
