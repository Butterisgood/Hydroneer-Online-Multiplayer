"""Stage a private, matching world for the two ends of a friend playtest."""
import argparse
import ctypes
import ipaddress
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import uuid
from contextlib import ExitStack
from pathlib import Path
from ctypes import wintypes


# All production assets are installed together. Source checkout tests can also
# load this file through runpy, outside the script directory.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from WorldTransfer import MAX_SAVE_BYTES, SAVE_FILES, WorldServer, receive_world, parse_code, _code
from SteamBridge import SteamBridge, invite_secret, pack_invite, unpack_invite


def safe_slot(name):
    if (not isinstance(name, str) or not 1 <= len(name) <= 128
            or re.search(r'[<>:"/\\|?*\x00-\x1f]', name)
            or name.endswith((".", " ")) or name in (".", "..")
            or name.split(".", 1)[0].upper() in {
                "CON", "PRN", "AUX", "NUL", *(f"COM{i}" for i in range(1, 10)), *(f"LPT{i}" for i in range(1, 10))}):
        raise ValueError("Unsupported world slot name.")
    return name


def copy_world(slot, destination):
    """Snapshot only this world's files, retrying if a host autosave overlaps the copy."""
    safe_slot(slot.name)
    destination.mkdir(parents=True, exist_ok=True)
    def signature():
        rows = {}
        for name in SAVE_FILES:
            source = slot / name
            if source.is_symlink():
                raise ValueError("The selected save contains a linked file.")
            try:
                info = source.stat()
            except FileNotFoundError:
                continue
            rows[name] = (info.st_ino, info.st_size, info.st_mtime_ns)
        return rows

    for _ in range(3):
        before = signature()
        if "Level.sav" not in before:
            raise ValueError("The selected world has no Level.sav.")
        if sum(info[1] for info in before.values()) > MAX_SAVE_BYTES:
            raise ValueError(f"The selected save exceeds {MAX_SAVE_BYTES // (1 << 30)} GiB.")
        try:
            for name in SAVE_FILES:
                target = destination / name
                if name in before:
                    shutil.copyfile(slot / name, target)
                else:
                    target.unlink(missing_ok=True)
            if before == signature():
                return
        except (FileNotFoundError, PermissionError):
            pass  # A save can be replaced in the middle of an autosave.
        time.sleep(0.25)
    raise RuntimeError("The world changed during the snapshot. Finish saving and try again.")


def publish(path, message):
    temp = path.with_name(path.name + "." + uuid.uuid4().hex + ".tmp")
    try:
        temp.write_text(message, encoding="utf-8")
        for attempt in range(10):
            try:
                os.replace(temp, path)
                return
            except PermissionError:
                if attempt == 9:
                    raise
                time.sleep(0.025)
    finally:
        temp.unlink(missing_ok=True)


class ProcEntry(ctypes.Structure):
    _fields_ = [
        ("dwSize", wintypes.DWORD), ("cntUsage", wintypes.DWORD),
        ("th32ProcessID", wintypes.DWORD), ("th32DefaultHeapID", ctypes.c_size_t),
        ("th32ModuleID", wintypes.DWORD), ("cntThreads", wintypes.DWORD),
        ("th32ParentProcessID", wintypes.DWORD), ("pcPriClassBase", wintypes.LONG),
        ("dwFlags", wintypes.DWORD), ("szExeFile", wintypes.WCHAR * 260),
    ]


def game_ancestor():
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.CreateToolhelp32Snapshot.restype = wintypes.HANDLE
    snapshot = kernel.CreateToolhelp32Snapshot(2, 0)
    if snapshot == ctypes.c_void_p(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    try:
        rows = {}
        entry = ProcEntry()
        entry.dwSize = ctypes.sizeof(entry)
        first, following = kernel.Process32FirstW, kernel.Process32NextW
        first.argtypes = following.argtypes = [wintypes.HANDLE, ctypes.POINTER(ProcEntry)]
        ok = first(snapshot, ctypes.byref(entry))
        while ok:
            rows[entry.th32ProcessID] = entry.th32ParentProcessID, entry.szExeFile
            ok = following(snapshot, ctypes.byref(entry))
        pid = os.getpid()
        seen = set()
        while pid in rows and pid not in seen:
            seen.add(pid)
            parent, image = rows[pid]
            if image.casefold() == "mining-win64-shipping.exe":
                return pid
            pid = parent
    finally:
        kernel.CloseHandle(snapshot)
    raise RuntimeError("Open Multiplayer inside the running Hydroneer main menu.")


class RunningGame:
    def __init__(self, pid):
        self.kernel = k = ctypes.WinDLL("kernel32", use_last_error=True)
        k.OpenProcess.restype = wintypes.HANDLE
        k.CloseHandle.argtypes = [wintypes.HANDLE]
        k.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
        k.GetProcessTimes.argtypes = [wintypes.HANDLE] + [ctypes.POINTER(wintypes.FILETIME)] * 4
        self.handle = k.OpenProcess(0x101000, False, pid)
        if not self.handle:
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            exe = ctypes.create_unicode_buffer(32768)
            size = wintypes.DWORD(len(exe))
            k.QueryFullProcessImageNameW.argtypes = [wintypes.HANDLE, wintypes.DWORD, wintypes.LPWSTR, ctypes.POINTER(wintypes.DWORD)]
            if not k.QueryFullProcessImageNameW(self.handle, 0, exe, ctypes.byref(size)):
                raise ctypes.WinError(ctypes.get_last_error())
            if Path(exe.value).name.casefold() != "mining-win64-shipping.exe":
                raise RuntimeError("Expected the running Hydroneer game.")
            times = [wintypes.FILETIME() for _ in range(4)]
            if not k.GetProcessTimes(self.handle, *(ctypes.byref(t) for t in times)):
                raise ctypes.WinError(ctypes.get_last_error())
            self.identity = f"{pid} {times[0].dwHighDateTime << 32 | times[0].dwLowDateTime}"
        except BaseException:
            k.CloseHandle(self.handle)
            raise

    def alive(self):
        return self.kernel.WaitForSingleObject(self.handle, 0) == 258

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.kernel.CloseHandle(self.handle)


def wait_for(game, probe, seconds, message):
    until = time.monotonic() + seconds
    while game.alive():
        try:
            ready = probe()
        except (FileNotFoundError, PermissionError, json.JSONDecodeError):
            ready = False
        if ready:
            return ready
        if time.monotonic() > until:
            raise TimeoutError(message)
        time.sleep(0.15)
    raise RuntimeError("Hydroneer closed.")


def discard_seed(path):
    # This mailbox is owned by the worker. Only remove files we copied into it.
    if path.is_symlink():
        return
    for name in SAVE_FILES:
        (path / name).unlink(missing_ok=True)
    if path.is_dir() and not any(path.iterdir()):
        path.rmdir()


def session(args, folder, game, pid):
    with ExitStack() as cleanup:
        run_session(args, folder, game, pid, cleanup)


def run_session(args, folder, game, pid, cleanup):
    role = args.role
    direct = Path(__file__).with_name("DirectPeer.py")
    status_file = folder / "friend-status.txt"
    inherited = os.getenv("HYDRONEER_DIAGNOSTICS_DIR")
    managed = (os.getenv("HYDRONEER_FRIEND_STOCK") != "1" and inherited
               and Path(inherited).resolve() == folder.resolve() and (folder/"Profile").is_dir())
    profile = folder/"Profile" if managed else Path(os.environ["LOCALAPPDATA"])/"Mining"
    root = profile/"Saved"/"SaveGames"
    if any((folder / file).exists() for file in ("direct.lock", "pose.txt", "disconnected.txt", "arrange.request", "seat.txt")):
        raise RuntimeError("This copy of Hydroneer already has a session. Launch a fresh copy to play again.")
    stage = folder / "friend-seed"
    if role == "host":
        publish(status_file, "CHOOSING Choose your world in Hydroneer.")
        selection = wait_for(game, lambda: (folder / "friend-world.txt").read_text(encoding="utf-8-sig"),
                             15, "No selected world was received from Hydroneer's Continue menu.")
        slot_name = safe_slot(selection.removesuffix("\n"))
        slot = (root / slot_name).resolve()
        if slot.parent != root.resolve() or not slot.is_dir() or slot.name != slot_name:
            raise ValueError(f"The selected world '{slot_name}' is missing from this Hydroneer profile. Confirm the save is available locally.")
        options_file = folder / "friend-options.txt"
        option = options_file.read_text(encoding="utf-8").rstrip("\n") if options_file.is_file() else "keep-resources"
        if option not in ("keep-resources", "clear-resources"):
            raise ValueError("The host's Clear Resources selection was invalid.")
        clear_resources = option == "clear-resources"
        cleanup.callback(discard_seed, stage)
        copy_world(slot, stage)
    test_mode = managed and os.getenv("HYDRONEER_MENU_TEST") == "1"
    steam_loopback = managed and os.getenv("HYDRONEER_STEAM_LOOPBACK_TEST") == "1"
    if args.choice:
        chosen = json.loads(args.choice.read_text(encoding="utf-8-sig"))
    elif role == "host":
        choice = folder / "friend-ui-host.txt"
        try:
            mode = wait_for(game, lambda: choice.read_text(encoding="utf-8-sig").strip(), 15,
                            "Choose Steam, Radmin or LAN in Hydroneer's Multiplayer menu.")
        finally:
            choice.unlink(missing_ok=True)
        if mode not in ("steam", "radmin", "lan"):
            raise ValueError("The selected multiplayer connection type was invalid.")
        chosen = {"transport": mode}
        if test_mode:
            chosen["port"] = int(os.getenv("HYDRONEER_MENU_TEST_PORT", "39765"))
            if not os.getenv("HYDRONEER_MENU_TEST_DIRECT"):
                chosen["bind"] = "127.0.0.1"
        if mode != "steam" and "bind" not in chosen:
            chosen["bind"] = resolve_host_network(mode)
    else:
        choice = folder / "friend-ui-invite.txt"
        try:
            invite_code = wait_for(game, lambda: choice.read_text(encoding="utf-8-sig").strip(), 15,
                                   "No invite was received from the Multiplayer menu.")
            chosen = {"invite": invite_code}
        finally:
            choice.unlink(missing_ok=True)

    bridge = None
    steam_host = role == "host" and chosen.get("transport") == "steam"
    if role == "host":
        if steam_loopback and not steam_host:
            raise ValueError("Choose the Steam option to host this local Steam test.")
        bind = "127.0.0.1" if steam_host else str(ipaddress.IPv4Address(chosen["bind"]))
        advertised = str(ipaddress.IPv4Address(chosen.get("address", bind)))
        port = int(chosen.get("port", 37951))
        if not 1 <= port <= 65535:
            raise ValueError("The host port must be between 1 and 65535.")
        # Fail before handing off to the gameplay session if another host has the port.
        for kind in (socket.SOCK_DGRAM, socket.SOCK_STREAM):
            with socket.socket(socket.AF_INET, kind) as probe:
                probe.bind((bind, port))
        invite = folder / ("invite-" + uuid.uuid4().hex + ".json")
    else:
        publish(status_file, "CHECKING Connecting to your host and checking the saved world.")
        last_update = 0.0

        def progress(done, total):
            nonlocal last_update
            now = time.monotonic()
            if now - last_update >= 0.25 or done == total:
                last_update = now
                percent = 100 * done / total if total else 100
                publish(status_file, f"DOWNLOADING Preparing world {percent:.0f}% ({done / 1048576:.1f} / {total / 1048576:.1f} MiB).")

        cache = Path(os.environ["LOCALAPPDATA"]) / "HydroMultiplayer" / "WorldCache"
        if steam_loopback:
            cache = Path(cleanup.enter_context(tempfile.TemporaryDirectory(prefix="HydroSteamLocalCache-")))
        stats = {}
        code = chosen["invite"].strip()
        if steam_loopback and not code.startswith(("HYST1-", "HYST2-", "HYST3-")):
            raise ValueError("Paste a Steam invite from the local test host.")
        if code.startswith(("HYST1-", "HYST2-", "HYST3-")):
            host_id, code = unpack_invite(code)
            address, port, pin, secret = parse_code(code)
            local_seat = int(os.getenv("HYDRONEER_STEAM_LOCAL_GUEST", "1")) if steam_loopback else 1
            bridge = SteamBridge.open(folder, port, secret, host_id,
                                      local_test=steam_loopback, local_seat=local_seat)
            cleanup.callback(bridge.close)
            publish(status_file, "CHECKING Waiting for the host to accept the Steam connection.")
            try:
                wait_for(game, bridge.ready, 35, "Steam handshake timed out before world download.")
            except TimeoutError as error:
                raise TimeoutError(f"{error} {bridge.last_handshake or 'No Steam handshake recorded.'}") from error
            publish(status_file, "CHECKING Steam connected. Checking the host world.")
            code = _code(address, bridge.port, pin, secret)
        slot, mode, invite, clear_resources = receive_world(
            code, root, folder, cache, progress,
            slot_label=chosen.get("name") or None, cancelled=lambda: not game.alive(), stats=stats)
        if bridge:
            settings = json.loads(invite.read_bytes())
            settings.update(host="127.0.0.1", port=bridge.port)
            publish(invite, json.dumps(settings))
        publish(folder / "friend-download.json", json.dumps(stats))
        publish(folder / "friend-options.txt", "clear-resources" if clear_resources else "keep-resources")
        publish(folder / "friend-mode.txt", mode)
    cleanup.callback(invite.unlink, missing_ok=True)
    seat = "A" if role == "host" else "B"
    if not managed:
        publish(folder/"friend-stock.txt","1")
    publish(folder/"seat.txt",seat)
    publish(status_file, "LOADING Waiting for the selected world.")
    publish(folder/"friend-load.txt",f"{seat} {slot.name}")
    # Disk hashing and native map loading can greatly outlast a small test map
    # on a mechanical drive. The waits still terminate when the game closes.
    world_bytes = (stage / "Level.sav" if role == "host" else slot / "Level.sav").stat().st_size
    disk_allowance = world_bytes / (8 * 1024 * 1024)
    wait_for(game,lambda: (folder/"load-status.txt").read_text(encoding="utf-8") == "Ready "+slot.name,
             180 + disk_allowance,"The world did not finish loading. Check that both PCs can load this save.")
    command = [sys.executable,"-B","-u",str(direct),role,"--pid",str(pid),"--mailbox",str(folder),"--invite",str(invite)]
    if role=="host":
        command += ["--bind",bind,"--address",advertised,"--port",str(port)]
    logpath=folder/"friend-network.log"
    with logpath.open("w", encoding="utf-8") as log, ExitStack() as transfer:
        peer = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT,
                                env=dict(os.environ, PYTHONIOENCODING="utf-8"), creationflags=subprocess.CREATE_NO_WINDOW)
        try:
            if role == "host":
                def listening():
                    if peer.poll() is not None:
                        raise RuntimeError("Could not open the gameplay connection. Check friend-network.log.")
                    return json.loads(invite.read_bytes()) if invite.exists() else False

                game_invite = wait_for(game, listening, 30 + disk_allowance, "Timed out starting the host.")
                ticket = secrets.token_bytes(16) if steam_host else None
                server = transfer.enter_context(WorldServer(
                    stage, game_invite, bind, port, clear_resources=clear_resources,
                    secret=invite_secret(ticket) if ticket is not None else None))
                code = server.code
                if steam_host:
                    bridge = SteamBridge.open(folder, port, server.secret, local_test=steam_loopback)
                    cleanup.callback(bridge.close)
                    code = pack_invite(bridge.api.identity, code, ticket)
                publish(folder / "friend-share.txt", code)
                publish(status_file, "WAITING Copy your invite and send it privately to your friend.")
                # The game shows this file in its pause menu.
            else:
                publish(status_file, "WAITING Connecting to the host.")
            connected = False
            while game.alive() and peer.poll() is None:
                if bridge and bridge.error:
                    raise RuntimeError("Steam connection failed: " + bridge.error)
                if not connected and (folder / "pose.txt").is_file():
                    connected = True
                    publish(status_file, "CONNECTED Multiplayer is running.")
                time.sleep(0.25)
            if peer.poll() not in (0, None):
                raise RuntimeError("Gameplay connection failed. Check friend-network.log.")
            publish(status_file, "ENDED Multiplayer session ended.")
        finally:
            (folder / "friend-share.txt").unlink(missing_ok=True)
            if peer.poll() is None:
                peer.terminate()
                peer.wait(timeout=10)


def resolve_host_network(mode):
    name = "Radmin VPN" if mode == "radmin" else "LAN"
    try:
        result = subprocess.run(
            ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
             str(Path(__file__).with_name("ChooseFriend.ps1")), mode],
            creationflags=subprocess.CREATE_NO_WINDOW, capture_output=True, text=True, timeout=10)
        if result.returncode == 0:
            return str(ipaddress.IPv4Address(result.stdout.strip()))
    except (OSError, subprocess.TimeoutExpired, ValueError):
        pass
    raise RuntimeError(f"No active {name} adapter was found. Connect to that network and try hosting again.") from None



def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("role",choices=("host","join"))
    parser.add_argument("nonce")
    parser.add_argument("--worker",action="store_true")
    parser.add_argument("--pid",type=int)
    parser.add_argument("--choice",type=Path,help="Use a local test selection file in place of interactive pickers.")
    args=parser.parse_args()
    if not re.fullmatch("[0-9a-fA-F]{32}",args.nonce):
        parser.error("Expected the game's session identifier.")
    folder=(Path(os.environ["LOCALAPPDATA"])/"HydroMultiplayer"/"Clients"/args.nonce).resolve()
    folder.mkdir(parents=True,exist_ok=True)
    try:
        # The separate worker owns the file lock for both the picker and the
        # network session. A second click cannot start a second game session.
        import msvcrt
        with (folder/"friend-helper.lock").open("a+b") as lock:
            lock.seek(0)
            try:
                msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
            except OSError:
                return 0
            record=folder/"process.txt"
            if args.pid:
                pid=args.pid
            elif record.is_file():
                pid=int(record.read_text().split()[0])
            else:
                pid=game_ancestor()
            with RunningGame(pid) as game:
                if record.is_file() and record.read_text().strip()!=game.identity:
                    raise RuntimeError("This session belongs to a different instance of Hydroneer.")
                if not args.worker:
                    publish(record,game.identity)
                    publish(folder/"friend-status.txt","CHOOSING Opening multiplayer.")
                    exe=Path(sys.executable).with_name("pythonw.exe")
                    cmd=[str(exe if exe.exists() else sys.executable),"-B",str(Path(__file__).resolve()),args.role,args.nonce,
                         "--worker","--pid",str(pid)]
                    if args.choice:
                        cmd.extend(["--choice",str(args.choice.resolve())])
                    # Release before spawning so the worker can claim the lock immediately.
                    lock.seek(0)
                    msvcrt.locking(lock.fileno(),msvcrt.LK_UNLCK,1)
                    subprocess.Popen(cmd,creationflags=subprocess.CREATE_NO_WINDOW,close_fds=True)
                else:
                    session(args,folder,game,pid)
        return 0
    except Exception as error:
        publish(folder/"friend-status.txt","ERROR "+" ".join(str(error).splitlines()))
        return 1


if __name__=="__main__":
    sys.exit(main())
