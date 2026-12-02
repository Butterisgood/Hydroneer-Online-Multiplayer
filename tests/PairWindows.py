"""Arrange Hydroneer test windows in the desktop work area."""
import argparse
import ctypes
from ctypes import wintypes as wt
from time import monotonic, sleep


user = ctypes.WinDLL("user32", use_last_error=True)
user.GetWindowRect.argtypes = [wt.HWND, ctypes.POINTER(wt.RECT)]
user.GetWindowThreadProcessId.argtypes = [wt.HWND, ctypes.POINTER(wt.DWORD)]
user.GetClassNameW.argtypes = [wt.HWND, wt.LPWSTR, ctypes.c_int]
user.IsWindowVisible.argtypes = [wt.HWND]
user.SetWindowPos.argtypes = [wt.HWND, wt.HWND, ctypes.c_int, ctypes.c_int,
                              ctypes.c_int, ctypes.c_int, wt.UINT]


def game_windows(pids):
    found = {}

    @ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    def collect(hwnd, _):
        pid = wt.DWORD()
        user.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if pid.value in pids and user.IsWindowVisible(hwnd):
            name = ctypes.create_unicode_buffer(128)
            user.GetClassNameW(hwnd, name, len(name))
            if name.value == "UnrealWindow":
                found[pid.value] = hwnd
        return True

    if not user.EnumWindows(collect, 0):
        raise ctypes.WinError(ctypes.get_last_error())
    if len(found) != len(pids):
        raise ValueError("Could not find all visible Hydroneer game windows")
    return [found[pid] for pid in pids]


def positions(area, sizes):
    width, height = area.right - area.left, area.bottom - area.top
    sum_w, sum_h = (sum(pair) for pair in zip(*sizes))
    max_w, max_h = (max(pair) for pair in zip(*sizes))
    if width <= 0 or height <= 0 or any(w <= 0 or h <= 0 for w, h in sizes):
        raise ValueError("Invalid work area or game window size")
    # A portrait display may fit both windows at their original size vertically.
    stacked = sum_w > width and max_w <= width and sum_h <= height
    if stacked:
        y = area.top + (height - sum_h) // 2
        result = []
        for w, h in sizes:
            result.append((area.left + (width - w) // 2, y, w, h))
            y += h
        return result
    scale = min(1, width / sum_w, height / max_h)
    fitted = [(max(1, int(w * scale)), max(1, int(h * scale))) for w, h in sizes]
    x = area.left + (width - sum(w for w, _ in fitted)) // 2
    result = []
    for w, h in fitted:
        result.append((x, area.top + (height - h) // 2, w, h))
        x += w
    return result


def grid_positions(area, sizes):
    gap = 8
    rows = (len(sizes) + 1) // 2
    width = (area.right - area.left - 3 * gap) // 2
    height = (area.bottom - area.top - (rows + 1) * gap) // rows
    return [
        (area.left + gap + (i % 2) * (width + gap),
         area.top + gap + (i // 2) * (height + gap),
         min(w, width), min(h, height))
        for i, (w, h) in enumerate(sizes)
    ]


def arrange(windows, layout=positions):
    # Work-area and window rectangles must use the same physical coordinates.
    dpi_context = getattr(user, "SetThreadDpiAwarenessContext", None)
    previous = None
    if dpi_context:
        dpi_context.argtypes = [wt.HANDLE]
        dpi_context.restype = wt.HANDLE
        previous = dpi_context(-4)  # PER_MONITOR_AWARE_V2
    if not previous:
        user.SetProcessDPIAware()
    try:
        area = wt.RECT()
        if not user.SystemParametersInfoW(0x0030, 0, ctypes.byref(area), 0):
            raise ctypes.WinError(ctypes.get_last_error())
        sizes = []
        for hwnd in windows:
            rect = wt.RECT()
            if not user.GetWindowRect(hwnd, ctypes.byref(rect)):
                raise ctypes.WinError(ctypes.get_last_error())
            sizes.append((rect.right - rect.left, rect.bottom - rect.top))
        for hwnd, size, target in zip(windows, sizes, layout(area, sizes)):
            x, y, w, h = target
            flags = 0x0014  # NOZORDER | NOACTIVATE
            if size == (w, h):
                flags |= 0x0001  # NOSIZE avoids a redundant renderer resize.
            if not user.SetWindowPos(hwnd, None, x, y, w, h, flags):
                raise ctypes.WinError(ctypes.get_last_error())
    finally:
        if previous:
            dpi_context(previous)


def side_by_side(windows):
    arrange(windows)


def wait_for_windows(pids, seconds):
    end = monotonic() + seconds
    while True:
        try:
            return game_windows(pids)
        except ValueError:
            if monotonic() >= end:
                raise
            sleep(0.25)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--grid", action="store_true")
    parser.add_argument("pids", type=int, nargs="+")
    args = parser.parse_args()
    if len(set(args.pids)) != len(args.pids) or len(args.pids) not in ((2, 3, 4) if args.grid else (2,)):
        parser.error("Supply two distinct PIDs, or two to four distinct PIDs with --grid.")
    try:
        if args.grid:
            arrange(wait_for_windows(args.pids, 15), grid_positions)
        else:
            side_by_side(game_windows(args.pids))
    except (OSError, ValueError) as exc:
        parser.exit(1, f"Window placement failed: {exc}\n")
