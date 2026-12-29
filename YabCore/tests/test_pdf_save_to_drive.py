"""Check crash report attribution without running YabCore or touching real diagnostics."""
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import pdf_save_to_drive as probe


class DriveReportTests(unittest.TestCase):
    def test_only_new_reports_for_this_process_count(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            reports = root / 'Library/Logs/DiagnosticReports'
            reports.mkdir(parents=True)
            for name, pid, modified in [('old', 41, 90), ('other', 42, 101), ('new', 41, 101)]:
                path = reports / f'YabCore-{name}.ips'
                path.write_text('{}\n' + json.dumps({'pid': pid, 'threads': [{'frames': []}]}))
                os.utime(path, (modified, modified))

            with (patch.dict(os.environ, HOME=tmp, YAB_FARM_OUT=tmp),
                  patch.object(probe.sys, 'argv', ['probe', 'test-helper']),
                  patch.object(probe.http.server, 'ThreadingHTTPServer'),
                  patch.object(probe.threading, 'Thread'),
                  patch.object(probe.subprocess, 'Popen') as launch,
                  patch.object(probe, 'wait_socket', side_effect=TimeoutError('fixture')),
                  patch.object(probe, 'time') as clock,
                  patch('sys.stdout', new_callable=io.StringIO),
                  self.assertRaises(SystemExit) as stopped):
                launch.return_value.pid = 41
                launch.return_value.poll.return_value = 1
                clock.time.return_value = 100
                probe.main()
            self.assertEqual(stopped.exception.code, 2)
            out = root / 'pdf-save-to-drive'
            data = json.loads((out / 'result.json').read_text())
            self.assertEqual(data['crashReports'], [str(reports / 'YabCore-new.ips')])
            self.assertEqual([p.name for p in out.glob('*.ips')], ['YabCore-new.ips'])


if __name__ == '__main__':
    unittest.main()
