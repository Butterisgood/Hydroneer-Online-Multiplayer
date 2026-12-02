"""Authenticated, resumable transfer of one frozen Hydroneer save over TLS."""
import base64
import csv
import ctypes
import hashlib
import hmac
import ipaddress
import json
import msvcrt
import os
import re
import secrets
import shutil
import socket
import ssl
import struct
import subprocess
import tempfile
import threading
import time
import uuid
from contextlib import contextmanager, suppress
from ctypes import wintypes
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from DirectPeer import ALPN, credentials


SAVE_FILES = ("Level.sav", "SaveData.sav", "Player.sav")
MAX_SAVE_BYTES = 32 * 1024**3
BLOCK = 256 * 1024
PIECE = 1024 * 1024
MAX_MANIFEST = 16384
CODE_PREFIX = "HYDRO1-"
REQUEST = struct.Struct("!BQ")  # manifest index and byte offset


class TransferCancelled(Exception):
    pass


def _check(cancelled):
    if cancelled and cancelled():
        raise TransferCancelled("World transfer cancelled.")


def _hash_file(path, cancelled=None):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        while block := stream.read(BLOCK):
            _check(cancelled)
            result.update(block)
    return result


def _code(address, port, fingerprint, secret):
    ip = ipaddress.IPv4Address(address).packed
    return CODE_PREFIX + base64.urlsafe_b64encode(ip + struct.pack("!H", port) + fingerprint + secret).decode().rstrip("=")


def parse_code(value):
    value = value.strip() if isinstance(value, str) else ""
    if not re.fullmatch(r"HYDRO1-[A-Za-z0-9_-]{94}", value):
        raise ValueError("Paste the entire HYDRO1- invitation code from your host.")
    raw = base64.urlsafe_b64decode(value[len(CODE_PREFIX):] + "==")
    address, port = str(ipaddress.IPv4Address(raw[:4])), struct.unpack("!H",raw[4:6])[0]
    if not port or _code(address, port, raw[6:38], raw[38:]) != value:
        raise ValueError("The invitation code is incomplete or damaged.")
    return address, port, raw[6:38], raw[38:]


def _manifest(blob, address):
    if not isinstance(blob, dict) or type(blob.get("version")) is not int or blob["version"] != 1:
        raise ValueError("This world needs a different version of the multiplayer mod.")
    rows = blob.get("files")
    if not isinstance(rows, list) or not 1 <= len(rows) <= len(SAVE_FILES):
        raise ValueError("Invalid world file list.")
    by_name = {}
    for row in rows:
        if (not isinstance(row, dict) or row.get("name") not in SAVE_FILES or row["name"] in by_name
                or type(row.get("size")) is not int or not 0 <= row["size"] <= MAX_SAVE_BYTES
                or not isinstance(row.get("sha256"), str) or not re.fullmatch("[0-9a-f]{64}", row["sha256"])):
            raise ValueError("Invalid world file metadata.")
        by_name[row["name"]] = row
    if "Level.sav" not in by_name or not by_name["Level.sav"]["size"] or sum(r["size"] for r in rows) > MAX_SAVE_BYTES:
        raise ValueError("The selected world is empty or exceeds 32 GiB.")
    game = blob.get("game")
    mode = blob.get("mode")
    if isinstance(game, dict) and game.get("protocol") != ALPN:
        raise ValueError("The host and guest need the same multiplayer mod version. Update both installations and host again.")
    if (not isinstance(game, dict) or game.get("host") != address
            or type(game.get("port")) is not int or not 1 <= game["port"] <= 65535
            or not isinstance(game.get("slot"), str) or not 1 <= len(game["slot"]) <= 255
            or not isinstance(game.get("secret"), str) or not re.fullmatch("[0-9a-fA-F]{64}", game["secret"])
            or not isinstance(game.get("certificate"), str) or type(blob.get("clear_resources")) is not bool
            or mode not in ("normal", "creative") or game.get("world") != by_name["Level.sav"]["sha256"] + mode.encode().hex()):
        raise ValueError("The game invitation does not match the selected world.")
    x509.load_pem_x509_certificate(game["certificate"].encode("ascii"))
    return blob


def _read_part(connection, size, cancelled=None):
    deadline = time.monotonic() + 20
    while True:
        _check(cancelled)
        try:
            block = connection.recv(size)
        except socket.timeout:
            if time.monotonic() < deadline:
                continue
            raise TimeoutError("The host stopped sending world data.")
        if not block:
            raise EOFError("The host closed the world transfer connection.")
        return block


def _read_exact(connection, size, cancelled=None):
    data = bytearray()
    while len(data) < size:
        data.extend(_read_part(connection, size-len(data), cancelled))
    return bytes(data)


class WorldServer:
    """Serve a private snapshot. Enter the context before publishing server.code."""
    def __init__(self, seed_dir, game_invite, bind, port, *, clear_resources=False, secret=None):
        self.seed = Path(seed_dir)
        rows = [{"name": name, "size": path.stat().st_size, "sha256": _hash_file(path).hexdigest()}
                for name in SAVE_FILES if (path := self.seed / name).is_file()]
        mode = bytes.fromhex(game_invite["world"])[32:].decode("ascii")
        manifest = _manifest(dict(version=1, files=rows, game=game_invite, mode=mode,
                                  clear_resources=clear_resources), game_invite["host"])
        # Optional range requests keep older guests on the whole-file protocol.
        manifest["ranges"] = 1
        self.files = rows
        self.payload = json.dumps(manifest, separators=(",", ":")).encode()
        if len(self.payload) > MAX_MANIFEST:
            raise ValueError("The world manifest is too large.")
        self.address = game_invite["host"]
        self.bind, self.port = bind, port
        self.secret = secrets.token_bytes(32) if secret is None else secret
        if len(self.secret) != 32:
            raise ValueError("Invalid world transfer secret.")
        self.stopping = threading.Event()
        self.lock = threading.Lock()
        self.active = {}
        self.handshakes = threading.BoundedSemaphore(4)
        self.code = None

    def __enter__(self):
        key, certificate = credentials()
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.minimum_version = ssl.TLSVersion.TLSv1_2
        # ssl requires a filesystem path. The private temporary file is removed
        # as soon as the OS TLS context has loaded the ephemeral credential.
        with tempfile.TemporaryDirectory() as private:
            pem = Path(private) / "session.pem"
            pem.write_bytes(certificate.public_bytes(serialization.Encoding.PEM) + key.private_bytes(
                serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
            self.context.load_cert_chain(pem)
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            self.listener.setsockopt(socket.SOL_SOCKET,socket.SO_EXCLUSIVEADDRUSE,1)
            self.listener.bind((self.bind, self.port))
            self.listener.listen()
            self.listener.settimeout(0.25)
            self.code = _code(self.address,self.listener.getsockname()[1],certificate.fingerprint(hashes.SHA256()),self.secret)
            self.thread = threading.Thread(target=self._listen,daemon=True)
            self.thread.start()
        except BaseException:
            self.listener.close()
            raise
        return self

    def _listen(self):
        while not self.stopping.is_set():
            if not self.handshakes.acquire(timeout=0.25):
                continue
            try:
                raw, _ = self.listener.accept()
            except socket.timeout:
                self.handshakes.release()
                continue
            except OSError:
                self.handshakes.release()
                return
            with self.lock:
                if self.stopping.is_set():
                    raw.close()
                    self.handshakes.release()
                    continue
                connection = self.context.wrap_socket(raw,server_side=True,do_handshake_on_connect=False)
                thread = threading.Thread(target=self._serve,args=(connection,),daemon=True)
                self.active[connection] = thread
                thread.start()

    def _serve(self, connection):
        authenticated = False
        try:
            with connection:
                connection.settimeout(8)
                connection.do_handshake()
                if not hmac.compare_digest(_read_exact(connection,32),self.secret):
                    return
                authenticated = True
                self.handshakes.release()
                connection.sendall(struct.pack("!I",len(self.payload)) + self.payload)
                # An authenticated guest can be hashing an existing cache entry.
                connection.settimeout(300)
                for _ in range(MAX_SAVE_BYTES // PIECE + 4 * len(SAVE_FILES) + 1):
                    wire_index, offset = REQUEST.unpack(_read_exact(connection,REQUEST.size))
                    operation, index = divmod(wire_index, 64)
                    if index >= len(self.files) or offset > self.files[index]["size"]:
                        return
                    row = self.files[index]
                    if operation not in (0, 1, 2) or (operation and offset % PIECE):
                        return
                    remaining = row["size"] - offset
                    with (self.seed / row["name"]).open("rb") as stream:
                        stream.seek(offset)
                        if operation == 1:
                            while data := stream.read(PIECE):
                                if self.stopping.is_set():
                                    return
                                connection.sendall(hashlib.sha256(data).digest())
                            continue
                        if operation == 2:
                            remaining = min(remaining, PIECE)
                        while remaining and not self.stopping.is_set():
                            block = stream.read(min(BLOCK, remaining))
                            if not block:
                                return
                            connection.sendall(block)
                            remaining -= len(block)
        except (OSError, EOFError, ValueError):
            pass # A cancelled download can resume from its last persisted byte.
        finally:
            if not authenticated:
                self.handshakes.release()
            with self.lock:
                self.active.pop(connection, None)

    def __exit__(self, *_):
        self.stopping.set()
        self.listener.close()
        self.thread.join()
        with self.lock:
            active = list(self.active.items())
        for connection, _ in active:
            with suppress(OSError):
                connection.shutdown(socket.SHUT_RDWR)
        for _, thread in active:
            thread.join()


def _free_space(folder, needed):
    if shutil.disk_usage(folder).free < needed:
        raise ValueError(f"Not enough free space in {folder}. The next step needs {needed / 1024**2:.0f} MiB.")


@contextmanager
def _cache_lock(path, cancelled):
    with path.open("a+b") as lock:
        while True:
            _check(cancelled)
            try:
                lock.seek(0)
                msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
                break
            except OSError as error:
                if error.errno not in (13, 36):
                    raise
                time.sleep(0.2)
        try:
            yield
        finally:
            lock.seek(0)
            msvcrt.locking(lock.fileno(),msvcrt.LK_UNLCK,1)


def _receive_ranges(conn, index, row, previous, partial, report, counters, cancelled):
    size = row["size"]
    count = (size + PIECE - 1) // PIECE
    conn.sendall(REQUEST.pack(64 + index, 0))
    hashes = _read_exact(conn, 32 * count, cancelled)
    _free_space(partial.parent, size)
    result = hashlib.sha256()
    with previous.open("rb") as old, partial.open("wb") as output:
        for piece in range(count):
            _check(cancelled)
            offset = piece * PIECE
            length = min(PIECE, size - offset)
            digest = hashes[32*piece:32*(piece+1)]
            data = old.read(length)
            if len(data) == length and hashlib.sha256(data).digest() == digest:
                counters["reused_bytes"] += length
            else:
                conn.sendall(REQUEST.pack(128 + index, offset))
                data = _read_exact(conn, length, cancelled)
                if hashlib.sha256(data).digest() != digest:
                    raise ValueError("Downloaded world piece failed verification.")
                counters["network_bytes"] += length
            output.write(data)
            result.update(data)
            report(offset+length)
    if result.hexdigest() != row["sha256"]:
        partial.unlink()
        raise ValueError("Reconstructed save failed verification.")


def _receive_file(conn, index, row, cache, report, counters, cancelled, initial, previous=None):
    size, identity = row["size"], row["sha256"]
    target = cache / identity
    partial = cache / (identity + ".part")
    with _cache_lock(cache / (identity + ".lock"), cancelled):
        if target.is_file() and target.stat().st_size == size and _hash_file(target,cancelled).hexdigest() == identity:
            if index not in initial:
                counters["reused_bytes"] += size
                initial[index] = 0
            report(size)
            return target
        if previous and previous.is_file() and not partial.exists() and size >= PIECE:
            _receive_ranges(conn, index, row, previous, partial, report, counters, cancelled)
            os.replace(partial,target)
            return target
        for attempt in range(2):
            offset = partial.stat().st_size if partial.is_file() else 0
            if offset > size:
                partial.unlink()
                offset = 0
            if index not in initial:
                initial[index] = offset
                counters["resumed_bytes"] += offset
            result = _hash_file(partial,cancelled) if offset else hashlib.sha256()
            _free_space(cache,size-offset)
            report(offset)
            conn.sendall(REQUEST.pack(index,offset))
            with partial.open("ab") as stream:
                while offset < size:
                    block = _read_part(conn,min(BLOCK,size-offset),cancelled)
                    stream.write(block)
                    result.update(block)
                    offset += len(block)
                    counters["network_bytes"] += len(block)
                    report(offset)
            if result.hexdigest() == identity:
                os.replace(partial,target)
                return target
            # A previously interrupted partial may have been edited on disk.
            partial.unlink()
            counters["resumed_bytes"] -= initial[index]
            initial[index] = 0
            if not attempt:
                continue
        raise ValueError(f"Integrity check failed for {row['name']}. Ask the host to start a new session.")


def _atomic_json(path, value):
    pending = path.with_suffix("." + uuid.uuid4().hex + ".tmp")
    try:
        with pending.open("x",encoding="utf-8") as stream:
            json.dump(value,stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(pending,path)
    finally:
        pending.unlink(missing_ok=True)


def _pristine(directory, rows, cancelled=None):
    """Only a complete, regular, unmodified snapshot can be replaced or retired."""
    try:
        if (not directory.is_dir() or directory.resolve() != directory or
                not isinstance(rows,list) or not rows or
                any(r["name"] not in SAVE_FILES for r in rows) or
                {p.name for p in directory.iterdir()} != {r["name"] for r in rows}):
            return False
        for row in rows:
            p = directory / row["name"]
            if p.resolve() != p or not p.is_file() or p.stat().st_size != row["size"] or _hash_file(p,cancelled).hexdigest() != row["sha256"]:
                return False
        return True
    except (OSError,KeyError,TypeError):
        return False


def _owner_alive(owner):
    if not owner:
        return False
    pid, ticks = map(int,owner.split())
    kernel = ctypes.WinDLL("kernel32",use_last_error=True)
    kernel.OpenProcess.restype = wintypes.HANDLE
    kernel.GetProcessTimes.argtypes = [wintypes.HANDLE]+[ctypes.POINTER(wintypes.FILETIME)]*4
    kernel.WaitForSingleObject.argtypes = [wintypes.HANDLE,wintypes.DWORD]
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    handle = kernel.OpenProcess(0x101000,False,pid)
    if not handle:
        return ctypes.get_last_error()!=87  # invalid PID is gone; inaccessible is unknown
    try:
        times = [wintypes.FILETIME() for _ in range(4)]
        if not kernel.GetProcessTimes(handle,*(ctypes.byref(t) for t in times)):
            return True
        birth = times[0].dwHighDateTime << 32 | times[0].dwLowDateTime
        return birth==ticks and kernel.WaitForSingleObject(handle,0)!=0
    finally:
        kernel.CloseHandle(handle)


def _other_game_running(current_owner):
    # An ordinary offline Continue can also open a mod-created slot. Without a
    # mailbox for that game its selection is unknown, so leave its files alone.
    current = current_owner.split()[0] if current_owner else ""
    image = "Mining-Win64-Shipping.exe"
    try:
        command = [str(Path(os.environ["SystemRoot"])/"System32"/"tasklist.exe"),
                   "/FI","IMAGENAME eq "+image,"/FO","CSV","/NH"]
        result = subprocess.run(command,capture_output=True,timeout=8,check=True,creationflags=subprocess.CREATE_NO_WINDOW)
        rows = csv.reader(result.stdout.decode("mbcs",errors="replace").splitlines())
        return any(len(row)>1 and row[0].lower()==image.lower() and row[1]!=current for row in rows)
    except (OSError,subprocess.SubprocessError):
        return True


def _recover_slot(work, save_root, prefix):
    """Recover a crash between two Windows directory renames or the registry commit."""
    retired = work/"retired"
    if retired.exists():
        _clear_private(retired)
        retired.rmdir()
    journal = work/"pending.json"
    if not journal.is_file():
        return
    transaction = json.loads(journal.read_bytes())
    before, after = transaction["before"], transaction["after"]
    name = before["slot"]
    if (name != after["slot"] or not re.fullmatch(re.escape(prefix)+r"[0-9a-f]{12}",name)):
        raise ValueError("Invalid guest save recovery record.")
    slot, backup = save_root/name, work/"previous"
    if backup.is_dir():
        if not slot.exists():
            backup.rename(slot)
        elif _pristine(slot,after["files"]):
            _atomic_json(work/"installed.json",after)
            if _pristine(backup,before["files"]):
                backup.rename(retired)
                _clear_private(retired)
                retired.rmdir()
            else:
                backup.rename(save_root/(name+"_Recovered_"+uuid.uuid4().hex[:8]))
        else:
            # A user edited the target after an interrupted installation. Keep
            # both copies available in Continue and do not claim the edited one.
            backup.rename(save_root/(name+"_Recovered_"+uuid.uuid4().hex[:8]))
    journal.unlink()


def _clear_private(directory):
    if directory.resolve()!=directory or any(p.name not in SAVE_FILES or not p.is_file() or p.resolve()!=p for p in directory.iterdir()):
        raise ValueError("Unexpected files in the private guest staging folder.")
    for p in directory.iterdir():
        p.unlink()


def _slot_for(manifest, blobs, save_root, cache, label, cancelled, owner):
    files = manifest["files"]
    identity = dict(root=str(save_root).casefold(),label=label,host=manifest["game"]["host"],slot=manifest["game"]["slot"])
    key = hashlib.sha256(json.dumps(identity,sort_keys=True).encode()).hexdigest()
    work = save_root.parent/".HydroMultiplayerSlots"/key
    work.mkdir(parents=True,exist_ok=True)
    prefix = "FriendGuest_" + (label+"_" if label else "")
    registry = work/"installed.json"
    with _cache_lock(work/"slot.lock",cancelled):
        _recover_slot(work,save_root,prefix)
        previous = json.loads(registry.read_bytes()) if registry.is_file() else {}
        if not previous:
            # Adopt a previous-version registration only when its exact
            # original manifest is still known and its complete slot verifies.
            old = dict(identity,mode=manifest["mode"],clear=manifest["clear_resources"],files=files)
            legacy = cache/("slot-"+hashlib.sha256(json.dumps(old,sort_keys=True).encode()).hexdigest())
            if legacy.is_file():
                previous = dict(slot=legacy.read_text(encoding="utf-8"),files=files,owner=None)
        old_name = previous.get("slot","")
        reusable = (re.fullmatch(re.escape(prefix)+r"[0-9a-f]{12}",old_name)
                    and not _owner_alive(previous.get("owner"))
                    and _pristine(save_root/old_name,previous.get("files"),cancelled))
        # Reading identical bytes does not modify an unknown offline game's
        # slot. Replacement (including a different file list) needs exclusive use.
        if reusable and previous["files"]!=files and _other_game_running(owner):
            reusable = False
        slot = save_root/(old_name if reusable else prefix+uuid.uuid4().hex[:12])
        installed = dict(slot=slot.name,files=files,owner=owner)
        if reusable and previous["files"]==files:
            _atomic_json(registry,installed)
            return slot
        _free_space(save_root,sum(r["size"] for r in files))
        # Staging is outside SaveGames, on the same volume as the final slot.
        # A hard shutdown can leave partial files here; they are strictly the
        # mod's own staging files and never become visible as game slots.
        stage = work/"next"
        stage.mkdir(exist_ok=True)
        _clear_private(stage)
        for row, blob in zip(files,blobs):
            with blob.open("rb") as source, (stage/row["name"]).open("xb") as dest:
                while block := source.read(BLOCK):
                    _check(cancelled)
                    dest.write(block)
        if reusable:
            _atomic_json(work/"pending.json",dict(before=previous,after=installed))
            try:
                slot.rename(work/"previous")
            except PermissionError:
                (work/"pending.json").unlink()
                slot = save_root/(prefix+uuid.uuid4().hex[:12])
                installed["slot"] = slot.name
                reusable = False
        try:
            stage.rename(slot)
        finally:
            if reusable:
                _recover_slot(work,save_root,prefix)
        if not reusable:
            _atomic_json(registry,installed)
        return slot


def receive_world(code, save_root, session_folder, cache_root, progress=None, *, slot_label=None, cancelled=None, stats=None):
    """Return (guest slot path, game mode, private game invitation path, clear resources)."""
    address,port,pin,secret = parse_code(code)
    label = (slot_label or "").strip()
    if not re.fullmatch(r"[A-Za-z0-9 _-]{0,36}", label):
        raise ValueError("Use up to 36 letters, numbers, spaces, hyphens or underscores for the local save name.")
    save_root, session_folder, cache = Path(save_root), Path(session_folder), Path(cache_root)/"v1"
    for folder in (save_root,session_folder,cache):
        folder.mkdir(parents=True,exist_ok=True)
    counters = stats if stats is not None else {}
    counters.update(network_bytes=0,reused_bytes=0,resumed_bytes=0)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE # Verify the invitation's exact DER SHA-256 before sending any credential.
    initial = {}
    for attempt in range(3):
        _check(cancelled)
        try:
            with socket.create_connection((address,port),timeout=5) as raw, context.wrap_socket(raw) as conn:
                if not hmac.compare_digest(hashlib.sha256(conn.getpeercert(binary_form=True)).digest(),pin):
                    raise ValueError("The host certificate differs from the invitation. Request a fresh code.")
                conn.settimeout(0.5)
                conn.sendall(secret)
                try:
                    length, = struct.unpack("!I",_read_exact(conn,4,cancelled))
                except EOFError as error:
                    raise ValueError("This invitation was rejected. Request a fresh code from your host.") from error
                if not 0 < length <= MAX_MANIFEST:
                    raise ValueError("Invalid world manifest size.")
                manifest = _manifest(json.loads(_read_exact(conn,length,cancelled)),address)
                total = sum(row["size"] for row in manifest["files"])
                blobs = []
                complete = 0
                last_update = 0.
                for index,row in enumerate(manifest["files"]):
                    def report(current):
                        nonlocal last_update
                        now = time.monotonic()
                        if progress and (now-last_update >= 0.15 or current == row["size"]):
                            progress(complete+current,total)
                            last_update = now
                    # A pointer to a previously verified cache blob is only a hint.
                    # Every reused piece and the reconstructed file are verified.
                    slot_key = hashlib.sha256(manifest["game"]["slot"].encode()).hexdigest()
                    pointer = cache / (slot_key + "-" + row["name"] + ".json")
                    previous = None
                    if manifest.get("ranges") == 1 and pointer.is_file():
                        try:
                            old_hash = json.loads(pointer.read_bytes())
                            if isinstance(old_hash,str) and re.fullmatch("[0-9a-f]{64}",old_hash):
                                previous = cache / old_hash
                        except (ValueError,OSError):
                            pass
                    blobs.append(_receive_file(conn,index,row,cache,report,counters,cancelled,initial,previous))
                    _atomic_json(pointer,row["sha256"])
                    complete += row["size"]
                break
        except (ConnectionError, TimeoutError, EOFError) as error:
            if attempt == 2:
                raise ConnectionError("Could not finish the world transfer. Check the host's LAN or VPN and TCP port, then paste the code again to resume.") from error
            for _ in range(5):
                _check(cancelled)
                time.sleep(0.1)
    _check(cancelled)
    record = session_folder/"process.txt"
    owner = record.read_text(encoding="ascii").strip() if record.is_file() else None
    if owner is not None and not re.fullmatch(r"[1-9][0-9]{0,9} [1-9][0-9]{0,19}",owner):
        raise ValueError("Invalid Hydroneer process identity.")
    slot = _slot_for(manifest,blobs,save_root.resolve(),cache,label,cancelled,owner)
    invite_path = session_folder / ("invite-" + uuid.uuid4().hex + ".json")
    with invite_path.open("x",encoding="utf-8") as private:
        json.dump(manifest["game"],private)
    return slot, manifest["mode"], invite_path, manifest["clear_resources"]
