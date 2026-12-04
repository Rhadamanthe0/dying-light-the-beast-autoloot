"""Console-free Start Menu controls, launched by the bundled pythonw.exe."""
import ctypes
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / 'evidence' / 'autoloot5m'
TITLE = 'Better AutoLoot'
# The watcher rewrites its status on every 10 s poll; older means it stopped.
FRESH_SECONDS = 45

PHASES = {
    'waiting_game': 'Running. Waiting for Dying Light: The Beast to start.',
    'waiting_session': 'Game detected. Waiting for a loaded game session (load a save and walk around).',
    'starting_worker': 'Game detected. Starting automatic looting...',
    'worker_running': 'Active: looting within 2 m every 100 ms.',
    'external_worker': 'Active: another AutoLoot instance is looting.',
    'paused': 'Paused. Use Start menu > Better AutoLoot > Resume AutoLoot.',
    'stopping': 'Stopping.',
    'stopped': 'Stopped.',
    'experimental_disabled': 'This game version is not supported yet; looting is disabled.',
    'unsupported_version': 'This game version is not supported; looting is disabled.',
    'retry_wait': 'AutoLoot stopped with an error and will retry shortly.',
}


def version():
    try:
        sys.path.insert(0, str(ROOT / 'tools'))
        from mod_version import VERSION
        return VERSION
    except Exception:
        return 'unknown'


def parse_time(value):
    try:
        stamp = datetime.fromisoformat(str(value))
        return stamp if stamp.tzinfo else stamp.replace(tzinfo=timezone.utc)
    except ValueError:
        return None


def describe(status, now=None):
    """Turn watch-status.json into one short, readable report."""
    now = now or datetime.now(timezone.utc)
    if not isinstance(status, dict):
        return ('AutoLoot is not running.\n\nUse Start menu > Better AutoLoot > Resume AutoLoot to start it. '
                'It also starts automatically at Windows sign-in.')
    stamp = parse_time(status.get('updated_at_utc'))
    stale = stamp is None or (now - stamp).total_seconds() > FRESH_SECONDS
    if stale or status.get('running') is False:
        lines = ['AutoLoot is not running.',
                 'Use Start menu > Better AutoLoot > Resume AutoLoot to start it.']
        if status.get('paused'):
            lines[0] = 'AutoLoot is paused and not running.'
    else:
        phase = 'paused' if status.get('paused') else str(status.get('phase', ''))
        lines = [PHASES.get(phase, 'Running (' + phase + ').')]
        if phase == 'worker_running' and status.get('looting') is False:
            lines = [PHASES['starting_worker']]
    detail = str(status.get('message') or '').strip()
    if detail and detail != 'Preparing AutoLoot activation':
        lines.append('Detail: ' + detail)
    error = str(status.get('last_error') or '').strip()
    if error:
        lines.append('Last error: ' + error)
    if stamp is not None:
        lines.append('Last update: ' + stamp.astimezone().strftime('%Y-%m-%d %H:%M:%S'))
    return '\n\n'.join(lines)


def status_report():
    try:
        status = json.loads((DATA / 'watch-status.json').read_text(encoding='utf-8-sig'))
    except (OSError, ValueError):
        status = None
    return 'Version ' + version() + '\n\n' + describe(status) + '\n\nLogs: ' + str(DATA)


def main():
    action = sys.argv[1] if len(sys.argv) == 2 else ''
    if action not in ('Start', 'Pause', 'Resume', 'Status'):
        return 2
    if action == 'Status':
        ctypes.windll.user32.MessageBoxW(None, status_report(), TITLE, 0x40)
        return 0
    powershell = Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe'
    try:
        result = subprocess.run(
            [str(powershell), '-NoLogo', '-NoProfile', '-NonInteractive',
             '-ExecutionPolicy', 'Bypass', '-File', str(ROOT / 'tools/manage.ps1'),
             '-Action', 'Resume' if action == 'Start' else action, '-Root', str(ROOT)],
            cwd=ROOT, creationflags=subprocess.CREATE_NO_WINDOW, check=False)
        if result.returncode:
            raise RuntimeError('See the log in ' + str(ROOT / 'evidence' / (action + '-AutoLoot.log')))
        message = {'Pause': 'AutoLoot paused.', 'Resume': 'Automatic looting resumed.',
                   'Start': 'Better AutoLoot is running.\n\nIts icon is in the notification area, at the bottom right of '
                            'the taskbar (click ^ if it is hidden). Use it to see the status, choose whether '
                            'AutoLoot starts with Windows, or quit.'}[action]
        ctypes.windll.user32.MessageBoxW(None, message, TITLE, 0x40)
        return 0
    except Exception as error:
        ctypes.windll.user32.MessageBoxW(None, str(error), TITLE, 0x10)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
