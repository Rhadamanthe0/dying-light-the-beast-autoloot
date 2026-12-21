"""Notification-area icon for the watcher: status, resume, start with Windows, quit.

Runs as a thread of the watcher process (pythonw, no console). It only reads
watch-status.json and writes control files; looting stays in the watcher.
"""
import ctypes
from ctypes import wintypes as W
import os
from pathlib import Path
import subprocess
import threading

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / 'evidence' / 'autoloot5m'
STARTUP_DISABLED = DATA / 'startup.disabled'
TITLE = 'Better AutoLoot'

WM_DESTROY, WM_CLOSE, WM_COMMAND, WM_TIMER, WM_USER = 0x0002, 0x0010, 0x0111, 0x0113, 0x0400
WM_APP_NOTIFY = WM_USER + 20
WM_LBUTTONUP, WM_RBUTTONUP, WM_CONTEXTMENU = 0x0202, 0x0205, 0x007B
NIM_ADD, NIM_MODIFY, NIM_DELETE = 0, 1, 2
NIF_MESSAGE, NIF_ICON, NIF_TIP, NIF_INFO = 1, 2, 4, 0x10
NIIF_WARNING = 2
MF_STRING, MF_GRAYED, MF_CHECKED, MF_SEPARATOR = 0, 1, 8, 0x800
TPM_RIGHTBUTTON, TPM_RETURNCMD = 0x0002, 0x0100
IDI_APPLICATION, IDI_WARNING = 32512, 32515
IMAGE_ICON, LR_LOADFROMFILE, SM_CXSMICON, SM_CYSMICON = 1, 0x10, 49, 50
ICONS = {name: ROOT / 'tools' / ('tray-' + name + '.ico') for name in ('idle', 'active', 'warning')}
CMD_STARTUP, CMD_LOGS, CMD_QUIT, CMD_RESUME = 1, 2, 3, 4

LRESULT = ctypes.c_ssize_t
WNDPROC = ctypes.WINFUNCTYPE(LRESULT, W.HWND, W.UINT, W.WPARAM, W.LPARAM)


class WNDCLASSW(ctypes.Structure):
    _fields_ = [('style', W.UINT), ('lpfnWndProc', WNDPROC), ('cbClsExtra', ctypes.c_int),
                ('cbWndExtra', ctypes.c_int), ('hInstance', W.HINSTANCE), ('hIcon', W.HICON),
                ('hCursor', W.HANDLE), ('hbrBackground', W.HBRUSH), ('lpszMenuName', W.LPCWSTR),
                ('lpszClassName', W.LPCWSTR)]


class GUID(ctypes.Structure):
    _fields_ = [('Data1', W.DWORD), ('Data2', W.WORD), ('Data3', W.WORD), ('Data4', W.BYTE * 8)]


class NOTIFYICONDATAW(ctypes.Structure):
    _fields_ = [('cbSize', W.DWORD), ('hWnd', W.HWND), ('uID', W.UINT), ('uFlags', W.UINT),
                ('uCallbackMessage', W.UINT), ('hIcon', W.HICON), ('szTip', W.WCHAR * 128),
                ('dwState', W.DWORD), ('dwStateMask', W.DWORD), ('szInfo', W.WCHAR * 256),
                ('uVersion', W.UINT), ('szInfoTitle', W.WCHAR * 64), ('dwInfoFlags', W.DWORD),
                ('guidItem', GUID), ('hBalloonIcon', W.HICON)]


def summary(status):
    """One short line for the tooltip and the menu, plus an optional detail."""
    if not isinstance(status, dict):
        return 'Starting...', ''
    phase = 'paused' if status.get('paused') else str(status.get('phase', ''))
    line = {
        'starting': 'Starting...',
        'waiting_game': 'Waiting for the game',
        'waiting_session': 'Game detected, waiting for a loaded save',
        'starting_worker': 'Starting looting...',
        'worker_running': 'Active: looting within 2 m',
        'external_worker': 'Active (another instance)',
        'paused': 'Paused',
        'stopping': 'Stopping...',
        'stopped': 'Stopped',
        'experimental_disabled': 'Game version not supported',
        'unsupported_version': 'Game version not supported',
        'retry_wait': 'Error, retrying soon',
        'error': 'Error',
    }.get(phase, phase or 'Starting...')
    if phase == 'worker_running' and status.get('looting') is False:
        line = 'Starting looting...'
    detail = str(status.get('message') or status.get('last_error') or '').strip()
    if detail == 'Preparing AutoLoot activation':
        detail = ''
    if detail.startswith('Unsupported game version'):
        line = 'Game version not supported'
    return line, detail


def startup_enabled():
    return not STARTUP_DISABLED.exists()


def resume_allowed(status):
    """During an update, watch.stop asks this watcher to exit: resuming would restart it too early."""
    return isinstance(status, dict) and bool(status.get('paused')) and not (DATA / 'watch.stop').exists()


def manage(action):
    """Delegate to manage.ps1, which owns the Startup shortcut and the pause files."""
    powershell = Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe'
    result = subprocess.run(
        [str(powershell), '-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
         '-File', str(ROOT / 'tools/manage.ps1'), '-Action', action,
         '-Root', str(ROOT)],
        cwd=ROOT, creationflags=subprocess.CREATE_NO_WINDOW, check=False, timeout=60)
    return result.returncode == 0


class Tray:
    def __init__(self, read_status, on_quit):
        self.read_status, self.on_quit = read_status, on_quit
        self.thread = threading.Thread(target=self.run, name='tray', daemon=True)
        self.hwnd = None
        self.warned = ''
        self.error = ''
        self.icons = {}
        self.ready = threading.Event()

    def start(self):
        self.thread.start()
        self.ready.wait(5)
        return self

    def close(self):
        if self.hwnd:
            self.user.PostMessageW(self.hwnd, WM_CLOSE, 0, 0)
            self.thread.join(5)

    def setup_api(self):
        user, shell = ctypes.WinDLL('user32', use_last_error=True), ctypes.WinDLL('shell32', use_last_error=True)
        user.DefWindowProcW.argtypes = [W.HWND, W.UINT, W.WPARAM, W.LPARAM]
        user.DefWindowProcW.restype = LRESULT
        user.RegisterClassW.argtypes = [ctypes.POINTER(WNDCLASSW)]
        user.CreateWindowExW.argtypes = [W.DWORD, W.LPCWSTR, W.LPCWSTR, W.DWORD, ctypes.c_int, ctypes.c_int,
                                         ctypes.c_int, ctypes.c_int, W.HWND, W.HMENU, W.HINSTANCE, W.LPVOID]
        user.CreateWindowExW.restype = W.HWND
        user.LoadIconW.argtypes = [W.HINSTANCE, W.LPVOID]
        user.LoadIconW.restype = W.HICON
        user.LoadImageW.argtypes = [W.HINSTANCE, W.LPCWSTR, W.UINT, ctypes.c_int, ctypes.c_int, W.UINT]
        user.LoadImageW.restype = W.HANDLE
        user.CreatePopupMenu.restype = W.HMENU
        user.AppendMenuW.argtypes = [W.HMENU, W.UINT, ctypes.c_size_t, W.LPCWSTR]
        user.TrackPopupMenu.argtypes = [W.HMENU, W.UINT, ctypes.c_int, ctypes.c_int, ctypes.c_int, W.HWND, W.LPVOID]
        user.DestroyMenu.argtypes = [W.HMENU]
        user.SetForegroundWindow.argtypes = [W.HWND]
        user.GetCursorPos.argtypes = [ctypes.POINTER(W.POINT)]
        user.PostMessageW.argtypes = [W.HWND, W.UINT, W.WPARAM, W.LPARAM]
        user.SetTimer.argtypes = [W.HWND, ctypes.c_size_t, W.UINT, W.LPVOID]
        user.RegisterWindowMessageW.argtypes = [W.LPCWSTR]
        user.RegisterWindowMessageW.restype = W.UINT
        user.GetMessageW.argtypes = [ctypes.POINTER(W.MSG), W.HWND, W.UINT, W.UINT]
        user.TranslateMessage.argtypes = [ctypes.POINTER(W.MSG)]
        user.DispatchMessageW.argtypes = [ctypes.POINTER(W.MSG)]
        user.DispatchMessageW.restype = LRESULT
        shell.Shell_NotifyIconW.argtypes = [W.DWORD, ctypes.POINTER(NOTIFYICONDATAW)]
        shell.Shell_NotifyIconW.restype = W.BOOL
        shell.ShellExecuteW.argtypes = [W.HWND, W.LPCWSTR, W.LPCWSTR, W.LPCWSTR, W.LPCWSTR, ctypes.c_int]
        shell.ShellExecuteW.restype = W.HINSTANCE
        self.user, self.shell = user, shell

    def icon(self, name):
        if name not in self.icons:
            size = (self.user.GetSystemMetrics(SM_CXSMICON), self.user.GetSystemMetrics(SM_CYSMICON))
            handle = self.user.LoadImageW(None, str(ICONS[name]), IMAGE_ICON, size[0], size[1], LR_LOADFROMFILE)
            if not handle:  # Missing file: fall back to a standard Windows icon.
                handle = self.user.LoadIconW(None, ctypes.c_void_p(IDI_WARNING if name == 'warning' else IDI_APPLICATION))
            self.icons[name] = handle
        return self.icons[name]

    def icon_data(self, flags):
        data = NOTIFYICONDATAW()
        data.cbSize = ctypes.sizeof(NOTIFYICONDATAW)
        data.hWnd, data.uID, data.uFlags = self.hwnd, 1, flags
        data.uCallbackMessage = WM_APP_NOTIFY
        return data

    def refresh(self, action=NIM_MODIFY):
        try:
            status = self.read_status()
        except Exception:
            status = None
        line, detail = summary(status)
        self.can_resume = resume_allowed(status)
        problem = line in ('Game version not supported', 'Error', 'Error, retrying soon')
        data = self.icon_data(NIF_MESSAGE | NIF_ICON | NIF_TIP)
        data.hIcon = self.icon('warning' if problem else 'active' if line.startswith('Active') else 'idle')
        data.szTip = (TITLE + ': ' + line)[:127]
        self.shell.Shell_NotifyIconW(action, ctypes.byref(data))
        if problem and detail and detail != self.warned:
            # One notification per distinct problem, so players see why nothing is looted.
            self.warned = detail
            note = self.icon_data(NIF_INFO)
            note.szInfoTitle = (TITLE + ': ' + line)[:63]
            note.szInfo = detail[:255]
            note.dwInfoFlags = NIIF_WARNING
            self.shell.Shell_NotifyIconW(NIM_MODIFY, ctypes.byref(note))
        self.line, self.detail = line, detail

    def menu(self):
        handle = self.user.CreatePopupMenu()
        try:
            self.user.AppendMenuW(handle, MF_STRING | MF_GRAYED, 0, TITLE + ': ' + self.line)
            if self.detail:
                text = self.detail if len(self.detail) <= 90 else self.detail[:87] + '...'
                self.user.AppendMenuW(handle, MF_STRING | MF_GRAYED, 0, text)
            self.user.AppendMenuW(handle, MF_SEPARATOR, 0, None)
            if self.can_resume:
                self.user.AppendMenuW(handle, MF_STRING, CMD_RESUME, 'Resume')
            self.user.AppendMenuW(handle, MF_STRING | (MF_CHECKED if startup_enabled() else 0), CMD_STARTUP,
                                  'Start with Windows')
            self.user.AppendMenuW(handle, MF_STRING, CMD_LOGS, 'Open log folder')
            self.user.AppendMenuW(handle, MF_SEPARATOR, 0, None)
            self.user.AppendMenuW(handle, MF_STRING, CMD_QUIT, 'Quit')
            point = W.POINT()
            self.user.GetCursorPos(ctypes.byref(point))
            self.user.SetForegroundWindow(self.hwnd)
            command = self.user.TrackPopupMenu(handle, TPM_RIGHTBUTTON | TPM_RETURNCMD, point.x, point.y, 0, self.hwnd, None)
        finally:
            self.user.DestroyMenu(handle)
        if command == CMD_STARTUP:
            action = 'DisableStartup' if startup_enabled() else 'EnableStartup'
            threading.Thread(target=manage, args=(action,), daemon=True).start()
        elif command == CMD_RESUME:
            if not (DATA / 'watch.stop').exists():  # An update may have started while the menu was open.
                threading.Thread(target=manage, args=('Resume',), daemon=True).start()
        elif command == CMD_LOGS:
            self.shell.ShellExecuteW(None, 'open', str(DATA), None, None, 1)
        elif command == CMD_QUIT:
            self.on_quit()

    def proc(self, hwnd, message, wparam, lparam):
        if message == WM_APP_NOTIFY and lparam in (WM_LBUTTONUP, WM_RBUTTONUP, WM_CONTEXTMENU):
            self.refresh()
            self.menu()
            return 0
        if message == WM_TIMER:
            self.refresh()
            return 0
        if message == self.taskbar_created:
            self.refresh(NIM_ADD)  # Explorer restarted: the icon must be added again.
            return 0
        if message == WM_CLOSE:
            self.shell.Shell_NotifyIconW(NIM_DELETE, ctypes.byref(self.icon_data(0)))
            self.user.DestroyWindow(hwnd)
            return 0
        if message == WM_DESTROY:
            self.user.PostQuitMessage(0)
            return 0
        return self.user.DefWindowProcW(hwnd, message, wparam, lparam)

    def run(self):
        try:
            self.setup_api()
            self.callback = WNDPROC(self.proc)
            self.taskbar_created = self.user.RegisterWindowMessageW('TaskbarCreated')
            window_class = WNDCLASSW()
            window_class.lpfnWndProc = self.callback
            window_class.lpszClassName = 'BetterAutoLootTray'
            self.user.RegisterClassW(ctypes.byref(window_class))
            # A hidden top-level window (not message-only) receives TaskbarCreated broadcasts.
            self.hwnd = self.user.CreateWindowExW(0, 'BetterAutoLootTray', TITLE, 0, 0, 0, 0, 0, None, None, None, None)
            self.refresh(NIM_ADD)
            self.user.SetTimer(self.hwnd, 1, 2000, None)
        except Exception as error:
            self.error = type(error).__name__ + ': ' + str(error)
            self.hwnd = None
        finally:
            self.ready.set()
        if not self.hwnd:
            return
        message = W.MSG()
        while self.user.GetMessageW(ctypes.byref(message), None, 0, 0) > 0:
            self.user.TranslateMessage(ctypes.byref(message))
            self.user.DispatchMessageW(ctypes.byref(message))
