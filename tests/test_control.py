"""Start menu status report, without starting AutoLoot."""
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
import control


class StatusReportTests(unittest.TestCase):
    now = datetime(2026, 12, 4, 17, 0, tzinfo=timezone.utc)

    def status(self, age=5, **values):
        base = {'running': True, 'paused': False, 'phase': 'waiting_game', 'message': '', 'last_error': '',
                'updated_at_utc': (self.now - timedelta(seconds=age)).isoformat()}
        base.update(values)
        return base

    def test_missing_status_says_not_running(self):
        self.assertIn('not running', control.describe(None, self.now))

    def test_fresh_phases_are_readable(self):
        self.assertIn('Waiting for Dying Light', control.describe(self.status(), self.now))
        self.assertIn('Active', control.describe(self.status(phase='worker_running'), self.now))
        self.assertIn('Paused', control.describe(self.status(paused=True, phase='paused'), self.now))

    def test_stale_or_stopped_watcher_is_not_running(self):
        self.assertIn('not running', control.describe(self.status(age=600), self.now))
        self.assertIn('not running', control.describe(self.status(running=False, phase='stopped'), self.now))

    def test_unsupported_game_reason_is_shown(self):
        reason = 'Unsupported game version 1.9.0.0na. Installed DLL hash differs from reviewed builds.'
        report = control.describe(self.status(phase='waiting_session', message=reason), self.now)
        self.assertIn('Detail: ' + reason, report)

    def test_reports_never_mention_the_removed_shortcut(self):
        for status in (None, self.status(age=600), self.status(age=600, paused=True), self.status(paused=True)):
            with self.subTest(status=status):
                report = control.describe(status, self.now)
                self.assertNotIn('Resume AutoLoot', report)
                self.assertIn('Start menu > Better AutoLoot', report)


class TrayResumeTests(unittest.TestCase):
    def setUp(self):
        import tray
        self.tray = tray
        temp = tempfile.TemporaryDirectory(prefix='autoloot-tray-')
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.data = self.root / 'evidence/autoloot5m'
        self.data.mkdir(parents=True)
        for name, value in (('ROOT', self.root), ('DATA', self.data), ('STARTUP_DISABLED', self.data / 'startup.disabled')):
            patcher = patch.object(tray, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def open_menu(self, status, choose=None):
        """Real refresh and menu code; only the Windows user interface is simulated."""
        icon = self.tray.Tray(lambda: status, Mock())
        icon.user, icon.shell = Mock(), Mock()
        icon.icon = lambda name: 0
        labels = {}
        icon.user.AppendMenuW.side_effect = lambda handle, flags, command, text: labels.update({text: command})
        icon.user.TrackPopupMenu.side_effect = lambda *ignored: labels.get(choose, 0)
        icon.refresh()
        icon.menu()
        return labels

    def test_resume_is_offered_only_while_paused(self):
        self.assertIn('Resume', self.open_menu({'phase': 'paused', 'paused': True}))
        self.assertNotIn('Resume', self.open_menu({'phase': 'worker_running', 'paused': False}))

    def test_resume_is_not_offered_while_the_watcher_shuts_down_for_an_update(self):
        (self.data / 'watch.stop').write_text('installation stopped')
        self.assertNotIn('Resume', self.open_menu({'phase': 'stopping', 'paused': True}))

    def test_choosing_resume_clears_the_pause_through_manage_script(self):
        (self.root / 'tools').mkdir()
        shutil.copy2(Path(self.tray.__file__).with_name('manage.ps1'), self.root / 'tools/manage.ps1')
        (self.root / 'runtime').mkdir()
        (self.root / 'runtime/pythonw.exe').touch()
        (self.data / 'watch.pause').write_text('Watcher error; manual resume required')
        status = {'host_pid': os.getpid(), 'phase': 'paused', 'paused': True, 'running': True,
                  'updated_at_utc': datetime.now(timezone.utc).isoformat()}
        (self.data / 'watch-status.json').write_text(json.dumps(status))
        self.open_menu(status, choose='Resume')
        log = self.root / 'evidence/Resume-AutoLoot.log'
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            # The transcript footer is written last, when the script has finished.
            if log.exists() and log.read_text(encoding='utf-8-sig', errors='replace').count('**********************') >= 4:
                break
            time.sleep(0.2)
        self.assertFalse((self.data / 'watch.pause').exists())
        self.assertTrue((self.data / 'watch.resume').exists())
        time.sleep(1)  # Let PowerShell release the temporary folder.


class TraySummaryTests(unittest.TestCase):
    def test_summary_lines(self):
        import tray
        self.assertEqual(tray.summary(None)[0], 'Starting...')
        self.assertEqual(tray.summary({'phase': 'worker_running', 'looting': True})[0], 'Active: looting within 2 m')
        self.assertEqual(tray.summary({'phase': 'worker_running', 'looting': False})[0], 'Starting looting...')
        self.assertEqual(tray.summary({'phase': 'unsupported_version'})[0], 'Game version not supported')
        self.assertEqual(tray.summary({'phase': 'waiting_game', 'paused': True})[0], 'Paused')
        line, detail = tray.summary({'phase': 'waiting_session', 'message': 'Unsupported game version 1.9.0.0na. x'})
        self.assertEqual(line, 'Game version not supported')
        self.assertTrue(detail.startswith('Unsupported game version'))
        self.assertEqual(tray.summary({'phase': 'waiting_session', 'message': 'Preparing AutoLoot activation'})[1], '')

if __name__ == '__main__':
    unittest.main()
