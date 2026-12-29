"""Exercise the farm harness offline with synthetic probes, no browser or SDK."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class CrashProofTests(unittest.TestCase):
    def proof(self, before, code=1, after=None, probe='snapshot'):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / 'YabCore/tests'
            tests.mkdir(parents=True)
            script = tests / 'sdk_crash_proofs.sh'
            shutil.copyfile(Path(__file__).with_name(script.name), script)
            pin = root / 'scripts/cef/release-sdk.json'
            pin.parent.mkdir(parents=True)
            pin.write_text(json.dumps(dict(sdkKey='new', distribution='fixture', source=dict(host='local', path='new'))))
            for key in ('old', 'new'):
                sdk = root / '.local/state/yab-spike-cef/owncef-sdk' / key / 'fixture'
                sdk.mkdir(parents=True)
                (sdk / 'yab-owncef.json').touch()
            (tests.parent / 'build.sh').write_text('echo fixture.app > "$YAB_FARM_OUT/app-path.txt"\n')
            tool = root / 'dwarfdump'
            tool.write_text('#!/bin/sh\nexit 0\n')
            tool.chmod(0o755)
            script_name, result = {
                'moved': ('bundle_moved.py', 'moved-fixed.json'),
                'snapshot': ('snapshot_renderer_gone.py', 'snapshot-renderer-gone/result.json'),
                'drive': ('pdf_save_to_drive.py', 'pdf-save-to-drive/result.json'),
            }[probe]
            (tests / script_name).write_text(f"""
from pathlib import Path
import json, os
out = Path(os.environ['YAB_FARM_OUT'])
old = out.name.endswith('-before')
data = {before!r} if old else {after!r}
if data is not None:
    path = out / {result!r}
    path.parent.mkdir(exist_ok=True)
    path.write_text(json.dumps(data))
raise SystemExit({code} if old else 0)
""")
            env = dict(os.environ, HOME=directory, PATH=directory + ':' + os.environ['PATH'],
                       YAB_FARM_OUT=str(root / 'out'), YAB_FARM_HOST='fixture', OLD_SDK='old')
            return subprocess.run(['bash', str(script), probe],
                                  env=env, capture_output=True, text=True).returncode

    def setUp(self):
        self.crash = dict(exitCode=1, survived=False, helperExit=-11, crashReports=[])
        self.snapshot = dict(exitCode=0, survived=True, helperExit=None, crashReports=[], firstPicture=1024,
                             rounds=[dict(round=i, renderer=50+i, kill='ok', picture=0) for i in range(60)])

    def test_only_a_recorded_crash_can_pass(self):
        clean, crash = self.snapshot, self.crash
        self.assertEqual(self.proof(crash, after=clean), 0)
        for code, report in [(2, crash), (1, None), (1, dict(crash, helperExit=None, disconnect='EOF')),
                             (1, dict(crash, helperExit=-15)), (1, dict(crash, error='setup failed'))]:
            with self.subTest(code=code, report=report):
                self.assertNotEqual(self.proof(report, code, clean), 0)
        self.assertNotEqual(self.proof(crash, after=dict(clean, crashReports=['helper.ips'])), 0)

    def test_snapshot_needs_a_renderer_kill(self):
        failed = [dict(row, kill={'message': 'renderer changed'}) for row in self.snapshot['rounds']]
        for changes in (dict(rounds=[]), dict(rounds=failed), dict(rounds=[{}]), dict(rounds='ok'),
                        dict(rounds=[dict(kill='ok', disconnect='EOF')]), dict(firstPicture=0)):
            with self.subTest(changes=str(changes)[:80]):
                self.assertNotEqual(self.proof(self.crash, after=dict(self.snapshot, **changes)), 0)

    def test_drive_needs_a_viewer_callback_and_responsive_tab(self):
        clean = dict(exitCode=0, helperExit=None, crashReports=[], strings=dict(drive={}, incognito=False),
                     saveToDrive='ok', after=dict(url='http://localhost/file.pdf', loading=False))
        for callback in ('ok', 'Upload canceled'):
            self.assertEqual(self.proof(self.crash, after=dict(clean, saveToDrive=callback), probe='drive'), 0)
        error = {'error': {'message': 'scripts.evaluate failed'}}
        for key, values in [('saveToDrive', [error, {}, None, '', '   ', False]),
                            ('after', [error, {}, None, 'ok']), ('strings', [error, {}])]:
            for value in values:
                with self.subTest(key=key, value=value):
                    self.assertNotEqual(self.proof(self.crash, after=dict(clean, **{key: value}), probe='drive'), 0)

    def test_bundle_move_expects_only_the_later_tabs_to_fail(self):
        moved = dict(case='moved', firstLoads=True, laterLoad=[True, False, False],
                     firstStillAnswers=True, alive=True, ok=False)
        aside = dict(moved, case='aside', laterLoad=[True] * 3, ok=True)
        after = [dict(aside, case='moved'), aside]
        self.assertEqual(self.proof([moved, aside], after=after, probe='moved'), 0)
        self.assertNotEqual(self.proof([dict(moved, error='setup'), aside], after=after, probe='moved'), 0)
        self.assertNotEqual(self.proof([moved, dict(aside, ok=False)], after=after, probe='moved'), 0)


if __name__ == '__main__':
    unittest.main()
