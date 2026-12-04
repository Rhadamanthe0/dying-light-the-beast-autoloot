"""Start menu status report, without starting AutoLoot."""
from datetime import datetime, timedelta, timezone
from pathlib import Path
import sys
import unittest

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
