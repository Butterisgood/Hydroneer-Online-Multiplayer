"""Connect independent Hydroneer clients to the host over QUIC."""
import argparse
import asyncio
import ctypes
import hashlib
import json
import msvcrt
import os
import re
import secrets
import socket
import ssl
import struct
import sys
import time
from ctypes import wintypes
from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
from functools import partial
from pathlib import Path

from aioquic.asyncio import QuicConnectionProtocol, serve
from aioquic.quic import events
from aioquic.quic.configuration import QuicConfiguration
from aioquic.quic.connection import QuicConnection
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

from ItemWire import ItemDecoder, ItemEncoder, MAX_SNAPSHOT, MAX_WIRE
from LivePair import CHANNELS, POSE, NetworkLog, poll_menu_escape


ALPN = "hydromultiplayer/4"
SERVER_NAME = "hydroneer-peer.invalid"
PORT = 37951


def atomic_write(path, data):
    temp = path.with_suffix(path.suffix + ".direct-tmp")
    temp.write_bytes(data)
    os.replace(temp, path)


class Game:
    """Match a live process to its isolated profile, including its creation time."""

    def __init__(self, pid, role, mailbox=None):
        kernel = self.kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.OpenProcess.restype = wintypes.HANDLE
        kernel.GetProcessTimes.argtypes = [wintypes.HANDLE] + [ctypes.POINTER(wintypes.FILETIME)] * 4
        kernel.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        self.handle = kernel.OpenProcess(0x101000, False, pid)
        if not self.handle:
            raise ctypes.WinError(ctypes.get_last_error())
        self.lease = None
        try:
            times = [wintypes.FILETIME() for _ in range(4)]
            if not kernel.GetProcessTimes(self.handle, *(ctypes.byref(t) for t in times)):
                raise ctypes.WinError(ctypes.get_last_error())
            started = (times[0].dwHighDateTime << 32) | times[0].dwLowDateTime
            root = Path(os.environ["LOCALAPPDATA"]) / "HydroMultiplayer" / "Clients"
            if mailbox is not None and mailbox.resolve(strict=True).parent != root.resolve():
                raise ValueError("Select this game's local multiplayer session.")
            records = [mailbox / "process.txt"] if mailbox is not None else root.glob("*/process.txt")
            matches = [p.parent for p in records if p.read_text().split() == [str(pid), str(started)]]
            if len(matches) != 1:
                raise ValueError("Select the PID printed by Client.ps1 for this running game.")
            self.folder = folder = matches[0]
            self.lease = (folder / "direct.lock").open("a+b")
            self.lease.seek(0)
            try:
                msvcrt.locking(self.lease.fileno(), msvcrt.LK_NBLCK, 1)
            except OSError:
                raise ValueError("A direct endpoint is already using this game.") from None
            if (folder / "seat.txt").read_text().strip() != role:
                raise ValueError(f"Launch this game with -PlaySeat {role}.")
            if any((folder / f).exists() for f in ("peer-left", "pose.txt", "disconnected.txt", "arrange.request")):
                raise ValueError("Select a freshly loaded game without an existing multiplayer session.")
            ready = (folder / "load-status.txt").read_text(encoding="utf-8")
            self.slot = ready.removeprefix("Ready ")
            if self.slot == ready or not self.slot or Path(self.slot).name != self.slot or self.slot in (".", ".."):
                raise ValueError("Wait for the game to finish loading its save.")
            self.mode = (folder / "world-mode.txt").read_text().strip()
            if self.mode not in ("normal", "creative"):
                raise ValueError("Game mode is not ready.")
            digest = hashlib.sha256()
            stock = (folder / "friend-stock.txt").is_file()
            profile = Path(os.environ["LOCALAPPDATA"]) / "Mining" if stock else folder / "Profile"
            level_file = profile / "Saved" / "SaveGames" / self.slot / "Level.sav"
            selected = folder / "friend-world.txt"
            if role == "A" and selected.is_file():
                if selected.read_text(encoding="utf-8-sig").removesuffix("\n") != self.slot:
                    raise ValueError("The loaded world differs from your Continue selection.")
                # The live host may have autosaved after Continue. Authenticate
                # the immutable starting snapshot actually sent to the guest.
                level_file = folder / "friend-seed" / "Level.sav"
            elif stock and (role != "B" or not re.fullmatch(r"FriendGuest_(?:[A-Za-z0-9 _-]{1,36}_)?[a-f0-9]{12}", self.slot)):
                raise ValueError("Expected this game's friend session slot.")
            with level_file.open("rb") as level:
                for block in iter(lambda: level.read(1 << 20), b""):
                    digest.update(block)
            self.world = digest.digest() + self.mode.encode("ascii")
            self.pid = pid
            self.armed = None
            self.user = ctypes.windll.user32
            self.user.GetForegroundWindow.restype = wintypes.HWND
            self.user.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
        except BaseException:
            self.close()
            raise

    def poll(self):
        if self.kernel.WaitForSingleObject(self.handle, 0) != 258 or (self.folder / "disconnected.txt").exists():
            return False
        owner = wintypes.DWORD()
        window = self.user.GetForegroundWindow()
        if window:
            self.user.GetWindowThreadProcessId(window, ctypes.byref(owner))
        focused = self.folder if owner.value == self.pid else None
        held = focused is not None and bool(self.user.GetAsyncKeyState(0x1B) & 0x8000)
        self.armed = poll_menu_escape(focused, held, self.armed)
        return True

    def close(self):
        if self.lease is not None:
            self.lease.close()
        self.kernel.CloseHandle(self.handle)


def configuration(client):
    return QuicConfiguration(is_client=client, alpn_protocols=[ALPN], idle_timeout=20,
                             max_datagram_frame_size=1200, max_stream_data=MAX_WIRE+4)


def credentials():
    key = ec.generate_private_key(ec.SECP256R1())
    now = datetime.now(timezone.utc)
    subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, SERVER_NAME)])
    certificate = (x509.CertificateBuilder().subject_name(subject).issuer_name(subject).public_key(key.public_key())
                   .serial_number(x509.random_serial_number()).not_valid_before(now-timedelta(minutes=10))
                   .not_valid_after(now+timedelta(days=1))
                   .add_extension(x509.SubjectAlternativeName([x509.DNSName(SERVER_NAME)]), critical=False)
                   .add_extension(x509.BasicConstraints(ca=True, path_length=0), critical=True)
                   .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
                   .sign(key, hashes.SHA256()))
    return key, certificate


class Session:
    def __init__(self, game, host, secret):
        self.game, self.host, self.secret = game, host, secret
        self.peer = None
        self.multi = None
        self.arranged = False
        self.guests = {}
        self.next_guest = 2
        self.last_roster = None
        self.host_party = None
        self.next_party = 0
        self.network = NetworkLog(game.folder)

    def admit(self, peer):
        if self.multi is None:
            self.multi = (self.game.folder / "multi.ready").is_file()
        if not self.multi:
            if self.peer:
                raise ValueError("Host is already occupied.")
            return
        peer.number = self.next_guest
        self.next_guest += 1
        peer.folder = self.game.folder / "peers" / str(peer.number)
        peer.folder.mkdir(parents=True)
        self.guests[peer.number] = peer

    def update_party(self):
        now = time.monotonic()
        roster = tuple(self.guests)
        if roster != self.last_roster:
            atomic_write(self.game.folder / "peers.txt", b" ".join(str(n).encode() for n in roster))
            self.last_roster = roster
        elif now < self.next_party:
            return
        self.next_party = now + 0.08
        rows = {n: str(n).encode()+b"~"+p.pose+b"~"+p.look.hex().encode()
                for n,p in self.guests.items() if p.pose}
        def snapshot(exclude):
            return b"P1|" + b";".join(row for n,row in rows.items() if n != exclude)
        body = snapshot(2)
        if body != self.host_party:
            atomic_write(self.game.folder / "party.in", body)
            self.host_party = body
        for n,p in self.guests.items():
            p.party = snapshot(n)


class Peer(QuicConnectionProtocol):
    """One ordered unidirectional stream per channel, plus control and pose datagrams."""

    def __init__(self, *args, session, **kwargs):
        super().__init__(*args, **kwargs)
        self.session = session
        self.number = None
        self.folder = session.game.folder
        self.pose = self.look = b""
        self.party = b"P1|"
        self.seat = 0 if session.host else 1
        self.authorized = False
        self.can_send = False
        self.ended = False
        self.reason = ""
        self.buffers = {}
        self.pending = {}
        self.outstanding = set()
        self.last = {}
        self.stamps = {}
        self.last_pose = -1
        self.encoder, self.decoder = ItemEncoder(), ItemDecoder()
        self.first_item_frame = True
        self.wait_for_first_items = False

    def send_frame(self, stream, data):
        self._quic.send_stream_data(stream, struct.pack("!I", len(data)) + data)

    def activate(self):
        # A quiet channel may appear much later than a busy one. Reserve every
        # local unidirectional stream in order before the first payload.
        for index in range(len(CHANNELS)):
            self._quic.send_stream_data(4*index + (3 if self.session.host else 2), b"")
        if not self.session.arranged:
            atomic_write(self.session.game.folder / "arrange.request", b"start")
            self.session.arranged = True
        self.authorized = True
        if not self.session.multi:
            self.session.peer = self
        role = "Host" if self.session.host else "Guest"
        print(f"{role} connected in {self.session.game.slot} ({self.session.game.mode}).", flush=True)

    def handle_frame(self, channel, data):
        s = self.session
        if channel is None:
            if not self.authorized:
                if s.host and secrets.compare_digest(data, b"H" + s.secret + s.game.world):
                    s.admit(self)
                    self.activate()
                    self.send_frame(0, b"Y" if self.number is None else b"Y"+str(self.number).encode())
                elif not s.host and (data == b"Y" or re.fullmatch(rb"Y[1-9][0-9]*", data)):
                    if len(data)>1:
                        self.number = int(data[1:])
                        atomic_write(self.folder / "peer-id.txt", data[1:])
                    self.activate()
                    self.send_frame(0, b"R")
                    self.can_send = True
                else:
                    raise ValueError("Invite, save or game mode mismatch, or host already occupied.")
            elif s.host and not self.can_send and data == b"R":
                # Independent streams can arrive before the control message.
                # Only send game state once the guest has accepted our reply.
                self.can_send = True
            elif len(data) == 2 and data[:1] == b"A" and data[1] in self.outstanding:
                self.outstanding.remove(data[1])
            else:
                raise ValueError("Invalid channel acknowledgement.")
            return
        if not self.authorized or channel in self.pending:
            raise ValueError("Unexpected channel data.")
        if CHANNELS[channel] == "party" and s.host:
            raise ValueError("Only the host publishes the party roster.")
        if CHANNELS[channel] == "items" and not s.host:
            data = self.decoder.decode(data)
        if data is None:
            self.send_frame(0, bytes((65, channel)))
        elif not data or len(data) > MAX_SNAPSHOT or b"\n" in data or b"\r" in data:
            raise ValueError("Invalid mailbox payload.")
        else:
            self.pending[channel] = data
            if s.multi and CHANNELS[channel] == "look" and len(data) <= 4096:
                self.look = data

    def quic_event_received(self, event):
        try:
            if isinstance(event, events.ConnectionTerminated):
                self.ended = True
                self.reason = self.reason or event.reason_phrase
                if not self.reason and event.error_code:
                    self.reason = f"QUIC connection closed with error {event.error_code} (frame {event.frame_type})."
            elif isinstance(event, (events.StreamReset, events.StopSendingReceived)):
                raise ValueError(f"Peer reset required stream {event.stream_id} (error {event.error_code}).")
            elif isinstance(event, events.HandshakeCompleted):
                if event.alpn_protocol != ALPN:
                    raise ValueError("Incompatible peer protocol.")
                if not self.session.host:
                    self.send_frame(0, b"H" + self.session.secret + self.session.game.world)
            elif isinstance(event, events.DatagramFrameReceived):
                pose = event.data
                if self.authorized and len(pose) <= 256 and POSE.fullmatch(pose):
                    fields = pose.split()
                    serial = int(fields[0])
                    if fields[5] == (b"B" if self.session.host else b"A") and serial > self.last_pose:
                        self.pending["pose"] = pose
                        self.last_pose = serial
                        self.pose = pose
            elif isinstance(event, events.StreamDataReceived):
                stream = event.stream_id
                channel = None if stream == 0 else stream // 4
                if stream and (not self.authorized or stream % 4 != (2 if self.session.host else 3)
                               or channel >= len(CHANNELS)):
                    raise ValueError("Unexpected stream.")
                limit = 128 if stream == 0 else MAX_WIRE if CHANNELS[channel] == "items" and not self.session.host else MAX_SNAPSHOT
                buffer = self.buffers.setdefault(stream, bytearray())
                buffer.extend(event.data)
                while len(buffer) >= 4:
                    length = struct.unpack_from("!I", buffer)[0]
                    if not 0 < length <= limit:
                        raise ValueError("Invalid frame size.")
                    if len(buffer) < length + 4:
                        break
                    self.handle_frame(channel, bytes(buffer[4:4+length]))
                    del buffer[:4+length]
                if event.end_stream:
                    raise ValueError("Peer closed the channel.")
        except (ValueError, OSError) as error:
            self.reason = str(error)
            self.ended = True
            self.close(error_code=1, reason_phrase=self.reason)

    def pump(self):
        folder = self.folder
        root = self.session.game.folder
        for key, data in list(self.pending.items()):
            path = folder / ("peer.pose" if key == "pose" else CHANNELS[key] + ".in")
            items = key != "pose" and CHANNELS[key] == "items" and not self.session.host
            # The first table maps saved actors to their network IDs. Preserve
            # it until Lua consumes it, including when a faster second frame
            # removes an actor or moves it a long way from the saved position.
            if items and self.wait_for_first_items and path.exists():
                continue
            try:
                atomic_write(path, data)
            except PermissionError:
                continue
            del self.pending[key]
            if items:
                self.wait_for_first_items = self.first_item_frame and (folder / "friend-options.txt").is_file()
                self.first_item_frame = False
            if key != "pose":
                self.send_frame(0, bytes((65, key)))
        now = time.monotonic()
        if not self.can_send:
            self.transmit()
            return
        for key, name in enumerate((*CHANNELS, "pose")):
            if key in self.outstanding:
                continue
            if name == "party":
                if self.session.multi and self.party != self.last.get(key) and len(self.party) <= MAX_SNAPSHOT:
                    self.send_frame(4*key+3, self.party)
                    self.outstanding.add(key)
                    self.last[key] = self.party
                    self.session.network.queues[self.seat,name].append((len(self.party),0))
                continue
            filename = "pose.txt" if name == "pose" else name + ".out"
            mailbox = folder / filename
            if folder != root and not mailbox.is_file():
                mailbox = root / filename
            coded = self.session.host and name == "items"
            if coded and self.first_item_frame and (root / "friend-initial-items.out").is_file():
                mailbox = root / "friend-initial-items.out"
            refresh = coded and self.encoder.keyframe_due(now)
            try:
                stat = mailbox.stat()
                stamp = (stat.st_ino, stat.st_size, stat.st_mtime_ns)
                if not 0 < stat.st_size <= MAX_SNAPSHOT:
                    continue
                if key in self.stamps and self.stamps[key][0] == stamp and now < self.stamps[key][1] and not refresh:
                    continue
                data = mailbox.read_bytes()
            except (FileNotFoundError, PermissionError):
                continue
            self.stamps[key] = (stamp, now + 1)
            if not data or len(data) > MAX_SNAPSHOT or (data == self.last.get(key) and not refresh):
                continue
            start = time.perf_counter_ns()
            kind = "plain"
            wire = data
            if name == "pose":
                if len(data) > 256 or not POSE.fullmatch(data):
                    continue
                self._quic.send_datagram_frame(data)
            else:
                if coded:
                    wire, kind = self.encoder.encode(data, now)
                    self.first_item_frame = False
                self.send_frame(4*key + (3 if self.session.host else 2), wire)
                self.outstanding.add(key)
            self.last[key] = data
            self.session.network.queues[self.seat, name].append(
                (len(wire), time.perf_counter_ns()-start, len(data), kind))
        self.transmit()


async def run_session(session, peer=None):
    while session.game.poll():
        if session.multi:
            for number, guest in list(session.guests.items()):
                if guest.ended:
                    del session.guests[number]
                else:
                    guest.pump()
            try:
                session.update_party()
            except PermissionError:
                pass  # A game-side reader may briefly hold the file on Windows.
            session.network.flush()
            await asyncio.sleep(0.025)
            continue
        current = session.peer or peer
        if current and current.ended:
            if current.reason:
                raise ConnectionError(current.reason)
            break
        if current and current.authorized:
            current.pump()
            session.network.flush()
        await asyncio.sleep(0.025)


@asynccontextmanager
async def connect_peer(host, port, config, session):
    loop = asyncio.get_running_loop()
    addresses = await loop.getaddrinfo(host, port, type=socket.SOCK_DGRAM)
    family, _, _, _, remote = addresses[0]
    # Bind only the interface that routes to this peer. In particular a local
    # playtest uses 127.0.0.1 or ::1 on both endpoints, including the guest.
    with socket.socket(family, socket.SOCK_DGRAM) as route:
        route.connect(remote)
        source = route.getsockname()
    local = (source[0], 0, *source[2:])
    udp = socket.socket(family, socket.SOCK_DGRAM)
    try:
        udp.bind(local)
        udp.setblocking(False)
        transport, peer = await loop.create_datagram_endpoint(
            lambda: Peer(QuicConnection(configuration=config), session=session), sock=udp)
    except BaseException:
        udp.close()
        raise
    try:
        peer.connect(remote)
        try:
            await peer.wait_connected()
        except ConnectionError as error:
            raise ConnectionError(peer.reason or "QUIC handshake failed. Check the invite, address and UDP route.") from error
        yield peer
    finally:
        peer.close()
        await peer.wait_closed()
        transport.close()


async def launch(args, game):
    host = args.command == "host"
    config = configuration(not host)
    session = None
    try:
        if host:
            key, cert = credentials()
            config.private_key, config.certificate = key, cert
            secret = secrets.token_bytes(32)
            session = Session(game, True, secret)
            server = await serve(args.bind, args.port, configuration=config, retry=True,
                                 create_protocol=partial(Peer, session=session))
            try:
                invite = {"protocol": ALPN, "host": args.address, "port": args.port, "secret": secret.hex(),
                          "certificate": cert.public_bytes(serialization.Encoding.PEM).decode("ascii"),
                          "world": game.world.hex(), "slot": game.slot}
                with args.invite.open("x", encoding="utf-8") as file:
                    json.dump(invite, file)
                print(f"Invite ready: {args.invite}. Waiting for the guest.", flush=True)
                await run_session(session)
            finally:
                if session.multi:
                    closing = list(session.guests.values())
                    for guest in closing:
                        guest.close()
                    if closing:
                        await asyncio.wait([asyncio.create_task(p.wait_closed()) for p in closing], timeout=2)
                server.close()
        else:
            if args.invite.stat().st_size > 16384:
                raise ValueError("Invalid invite size.")
            invite = json.loads(args.invite.read_text(encoding="utf-8"))
            if invite["protocol"] != ALPN or bytes.fromhex(invite["world"]) != game.world:
                raise ValueError("Use the same starting Level.sav, game mode and protocol as the host.")
            secret = bytes.fromhex(invite["secret"])
            if len(secret) != 32 or not 0 < invite["port"] < 65536:
                raise ValueError("Invalid invite.")
            config.server_name = SERVER_NAME
            config.verify_mode = ssl.CERT_REQUIRED
            config.load_verify_locations(cadata=invite["certificate"].encode("ascii"))
            session = Session(game, False, secret)
            async with connect_peer(invite["host"], invite["port"], config, session) as peer:
                await run_session(session, peer)
    finally:
        if session and (session.peer or session.multi):
            session.network.flush(final=True)
            atomic_write(game.folder / "peer-left", b"disconnected\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    host, guest = sub.add_parser("host"), sub.add_parser("join")
    for entry in (host, guest):
        entry.add_argument("--pid", required=True, type=int, help="PID printed by Client.ps1")
        entry.add_argument("--mailbox", type=Path, help="specific local session folder for this PID")
        entry.add_argument("--invite", required=True, type=Path, help="private invitation file")
    host.add_argument("--bind", required=True, help="local interface IP to listen on")
    host.add_argument("--address", required=True, help="address that the guest can reach")
    host.add_argument("--port", type=int, default=PORT)
    args = parser.parse_args()
    if args.command == "host" and not 0 < args.port < 65536:
        parser.error("Choose a UDP port from 1 to 65535.")
    game = Game(args.pid, "A" if args.command == "host" else "B", args.mailbox)
    try:
        print(f"Direct peer endpoint PID {os.getpid()}", flush=True)
        asyncio.run(launch(args, game))
    finally:
        game.close()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
    except (OSError, ValueError, KeyError, TypeError) as error:
        sys.exit(f"Direct peer session ended: {error}")
