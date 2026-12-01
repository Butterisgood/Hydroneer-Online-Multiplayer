"""Exercise the real Escape key in each of two connected, visible Hydroneer clients."""
import argparse
import ctypes
import json
import os
import subprocess
import sys
import time
import uuid
from ctypes import wintypes as wt
from pathlib import Path

from PairWindows import side_by_side

user = ctypes.WinDLL("user32", use_last_error=True)
user.GetForegroundWindow.restype = wt.HWND
user.GetWindowThreadProcessId.argtypes = [wt.HWND, ctypes.POINTER(wt.DWORD)]
user.SetForegroundWindow.argtypes = [wt.HWND]
user.GetClassNameW.argtypes = [wt.HWND, wt.LPWSTR, ctypes.c_int]
user.GetWindowRect.argtypes = [wt.HWND, ctypes.POINTER(wt.RECT)]
user.AttachThreadInput.argtypes = [wt.DWORD, wt.DWORD, wt.BOOL]
user.SwitchToThisWindow.argtypes = [wt.HWND, wt.BOOL]
user.SwitchToThisWindow.restype = None
user.WindowFromPoint.argtypes = [wt.POINT]
user.WindowFromPoint.restype = wt.HWND
user.GetAncestor.argtypes = [wt.HWND, wt.UINT]
user.GetAncestor.restype = wt.HWND
user.SendMessageTimeoutW.argtypes = [wt.HWND, wt.UINT, wt.WPARAM, wt.LPARAM, wt.UINT,
                                     wt.UINT, ctypes.POINTER(ctypes.c_size_t)]
user.GetCursorPos.argtypes = [ctypes.POINTER(wt.POINT)]
user.GetClipCursor.argtypes = [ctypes.POINTER(wt.RECT)]
user.ClipCursor.argtypes = [ctypes.POINTER(wt.RECT)]
user.mouse_event.argtypes = [wt.DWORD, wt.DWORD, wt.DWORD, wt.DWORD, ctypes.c_size_t]
user.mouse_event.restype = None
user.keybd_event.argtypes = [wt.BYTE, wt.BYTE, wt.DWORD, ctypes.c_size_t]
user.keybd_event.restype = None
ESCAPE = 0x1B


def window_pid(hwnd):
    owner = wt.DWORD()
    user.GetWindowThreadProcessId(hwnd, ctypes.byref(owner))
    return owner.value


def client(seat, pid):
    # .NET reports the same 100-ns FILETIME written by Client.ps1. A PID
    # alone could match an old session folder after Windows recycles it.
    script = (
        f"$p=Get-Process -Id {pid} -ErrorAction Stop; "
        "if($p.ProcessName -ne 'Mining-Win64-Shipping'){throw 'Wrong process'}; "
        "Write-Output ($p.StartTime.ToFileTimeUtc()); Write-Output ($p.MainWindowHandle.ToInt64())"
    )
    born, hwnd = map(int, subprocess.check_output(
        ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script],
        text=True, creationflags=subprocess.CREATE_NO_WINDOW).split())
    name = ctypes.create_unicode_buffer(128)
    user.GetClassNameW(hwnd, name, len(name))
    if not hwnd or window_pid(hwnd) != pid or name.value != "UnrealWindow":
        raise ValueError(f"No visible Unreal game window for {seat} PID {pid}")
    root = Path(os.environ["LOCALAPPDATA"]) / "HydroMultiplayer" / "Clients"
    matches = [record.parent for record in root.glob("*/process.txt")
               if record.read_text().split() == [str(pid), str(born)]]
    if len(matches) != 1:
        raise ValueError(f"Expected one managed profile for {seat} PID {pid}, found {len(matches)}")
    folder = matches[0]
    if ((folder / "disconnected.txt").exists() or (folder / "peer-left").exists()
            or (folder / "pose.txt").read_text().split()[5] != seat
            or (folder / "applied.txt").read_text().split()[-2] == seat):
        raise ValueError(f"{seat} PID {pid} is not playing in the intended seat")
    return folder, hwnd


def status(folder):
    ticket = uuid.uuid4().hex
    temp = folder / (ticket + ".writing")
    reply = folder / ("pause-" + ticket + ".json")
    try:
        temp.write_text("pause " + ticket + " status", encoding="ascii")
        temp.rename(folder / "check.request")  # Windows refuses to overwrite an active request.
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            try:
                return json.loads(reply.read_bytes())
            except (FileNotFoundError, PermissionError):
                time.sleep(0.035)
        raise TimeoutError(f"No game-thread status reply from {folder.name}")
    finally:
        temp.unlink(missing_ok=True)
        reply.unlink(missing_ok=True)


def focused(hwnd, pid):
    return user.GetForegroundWindow() == hwnd and window_pid(hwnd) == pid


def is_target_caption(hwnd, pid, point):
    under = user.WindowFromPoint(point)
    if not under or user.GetAncestor(under, 2) != hwnd or window_pid(under) != pid:
        return False
    result = ctypes.c_size_t()
    position = ((point.y & 0xffff) << 16) | (point.x & 0xffff)
    # WM_NCHITTEST must identify the draggable title bar, excluding game content
    # and caption buttons. Bound the query in case the target game has hung.
    return bool(user.SendMessageTimeoutW(hwnd, 0x0084, 0, position, 2, 120,
                                         ctypes.byref(result)) and result.value == 2)


def activate_title_bar(hwnd, pid):
    rect, original = wt.RECT(), wt.POINT()
    if not user.GetWindowRect(hwnd, ctypes.byref(rect)) or not user.GetCursorPos(ctypes.byref(original)):
        return
    if user.GetAsyncKeyState(1) & 0x8000:
        return
    width = rect.right - rect.left
    for y in (18, 12, 26, 32):
        for x in (width // 2, width // 4, 3 * width // 4):
            point = wt.POINT(rect.left + x, rect.top + y)
            if not is_target_caption(hwnd, pid, point):
                continue
            if not user.SetCursorPos(point.x, point.y):
                return
            try:
                actual = wt.POINT()
                if (not user.GetCursorPos(ctypes.byref(actual)) or
                        (actual.x, actual.y) != (point.x, point.y) or
                        not is_target_caption(hwnd, pid, actual) or user.GetAsyncKeyState(1) & 0x8000):
                    return
                user.mouse_event(0x0002, 0, 0, 0, 0)
                user.mouse_event(0x0004, 0, 0, 0, 0)
            finally:
                # Leave the cursor alone if the user has moved it themselves.
                if user.GetCursorPos(ctypes.byref(actual)) and (actual.x, actual.y) == (point.x, point.y):
                    user.SetCursorPos(original.x, original.y)
            return


def focus(hwnd, pid, peer):
    if window_pid(hwnd) != pid:
        raise RuntimeError(f"Game window for PID {pid} has gone away")
    if not focused(hwnd, pid):
        user.SetForegroundWindow(hwnd)
    if not focused(hwnd, pid):
        # Focus changes may be restricted for background processes. Share the
        # foreground thread's input queue briefly without sending a helper key.
        source = ctypes.windll.kernel32.GetCurrentThreadId()
        foreground = user.GetWindowThreadProcessId(user.GetForegroundWindow(), None)
        if foreground and user.AttachThreadInput(source, foreground, True):
            try:
                user.SetForegroundWindow(hwnd)
            finally:
                user.AttachThreadInput(source, foreground, False)
    if not focused(hwnd, pid):
        user.SwitchToThisWindow(hwnd, True)
        time.sleep(0.15)
    if not focused(hwnd, pid):
        peer_hwnd, peer_pid = peer
        clip, peer_rect = wt.RECT(), wt.RECT()
        unclipped = False
        if (focused(peer_hwnd, peer_pid) and user.GetClipCursor(ctypes.byref(clip))
                and user.GetWindowRect(peer_hwnd, ctypes.byref(peer_rect))
                and peer_rect.left <= clip.left < clip.right <= peer_rect.right
                and peer_rect.top <= clip.top < clip.bottom <= peer_rect.bottom):
            # Hydroneer may confine the cursor to the focused client's viewport.
            # Release only that game's confinement for the verified caption click.
            unclipped = user.ClipCursor(None)
        try:
            activate_title_bar(hwnd, pid)
            time.sleep(0.15)
        finally:
            if unclipped and focused(peer_hwnd, peer_pid):
                user.ClipCursor(ctypes.byref(clip))
    if not focused(hwnd, pid):
        raise RuntimeError(f"Windows did not grant focus to game PID {pid}")


def press_escape(hwnd, pid, peer):
    focus(hwnd, pid, peer)
    if user.GetAsyncKeyState(ESCAPE) & 0x8000:
        raise RuntimeError("Escape is already held")
    if not focused(hwnd, pid):
        raise RuntimeError("Focus changed before Escape")
    user.keybd_event(ESCAPE, 0x01, 0, 0)
    try:
        time.sleep(0.14)  # The relay samples real keyboard state between frames.
        if not focused(hwnd, pid):
            raise RuntimeError("Focus changed while Escape was held")
    finally:
        try:
            if not focused(hwnd, pid):
                focus(hwnd, pid, peer)
        finally:
            # If the game exited, only release our own key to avoid a stuck Escape.
            user.keybd_event(ESCAPE, 0x01, 0x02, 0)


def read_pair(folders, active=None, opened=False):
    deadline = time.monotonic() + 8
    while True:
        states = [status(folder) for folder in folders]
        if any(s["paused"] for s in states):
            raise RuntimeError("A multiplayer world was paused")
        if any(s["open"] for i, s in enumerate(states) if i != active):
            raise RuntimeError("A menu was open in the other game window")
        if active is None or states[active]["open"] == opened:
            return states
        if time.monotonic() >= deadline:
            raise RuntimeError(f"Expected focused menu open={opened}, received {states[active]}")
        time.sleep(0.04)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    parser.add_argument("--side-by-side", action="store_true", help="Arrange the windows in their normal playtest layout")
    parser.add_argument("--cycles", type=int, default=1, help="Open and close Escape this many times per seat")
    args = parser.parse_args()
    pids = (args.host_pid, args.guest_pid)
    if min(pids) <= 0 or pids[0] == pids[1]:
        parser.error("Specify distinct positive host and guest PIDs")
    if args.cycles < 1:
        parser.error("--cycles must be positive")
    folders, windows = zip(*(client(seat, pid) for seat, pid in zip("AB", pids)))
    closed = read_pair(folders)
    if args.side_by_side:
        side_by_side(windows)
    order = (1, 0) if focused(windows[1], pids[1]) else (0, 1)
    for i in order:
        pid = pids[i]
        peer = windows[1-i], pids[1-i]
        for cycle in range(1, args.cycles + 1):
            press_escape(windows[i], pid, peer)
            baseline = read_pair(folders, i, True)
            time.sleep(0.6)
            later = read_pair(folders, i, True)
            if any(s["worldTime"] <= b["worldTime"] for b, s in zip(baseline, later)):
                raise RuntimeError("A world's clock stopped while the menu was open")
            press_escape(windows[i], pid, peer)
            after = read_pair(folders, i, False)
            for seat, (before, final) in enumerate(zip(closed, after)):
                if final["opens"] - before["opens"] != int(seat == i):
                    raise RuntimeError(f"Unexpected menu activation count in seat {'AB'[seat]}")
            closed = after
            print(f"Seat {'AB'[i]} PID {pid}, cycle {cycle}/{args.cycles}: "
                  "Escape opened and closed its menu. Both worlds advanced.", flush=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
        sys.exit(f"Escape test failed: {exc}")
