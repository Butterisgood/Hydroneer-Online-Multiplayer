"""Carry the existing TLS world stream and QUIC datagrams between Steam friends."""
import base64
import hashlib
import hmac
import os
import re
import secrets
import socket
import struct
import threading
import time
from itertools import cycle
from pathlib import Path

from SteamPackets import SteamPackets
from WorldTransfer import _code, parse_code

LOCAL = "127.0.0.1"
CHUNK = 32 * 1024
WINDOW = 512 * 1024
LOCAL_STEAM_SEATS = range(1, 4)


def loopback_channels(port, seat):
    if not 1 <= port <= 65535 or seat not in LOCAL_STEAM_SEATS:
        raise ValueError("Invalid port or guest seat for the local Steam test.")
    channel = 10000 + 2 * len(LOCAL_STEAM_SEATS) * port + 2 * (seat - 1)
    return channel, channel + 1


class LocalSteamHostPackets(SteamPackets):
    """Give each local guest its own peer key while Steam sees one account."""

    def __init__(self, game, folder, port):
        self.routes = {seat: loopback_channels(port, seat) for seat in LOCAL_STEAM_SEATS}
        self.next_seat = cycle(self.routes)
        super().__init__(game, folder, channels=self.routes[1])

    def send(self, seat, payload, reliable=True):
        send_channel, _ = self.routes[seat]
        return super().send(self.identity, payload, reliable, channel=send_channel)

    def receive(self):
        for _ in self.routes:
            seat = next(self.next_seat)
            _, receive_channel = self.routes[seat]
            packet = super().receive(channel=receive_channel)
            if packet and packet[0] == self.identity:
                return seat, packet[1]


def invite_secret(ticket):
    return hashlib.sha256(b"Hydroneer Steam invite v3\0" + ticket).digest()


def pack_invite(host_id, world_code, ticket=None):
    address, port, fingerprint, secret = parse_code(world_code)
    if address != LOCAL or not 0 < host_id < 2**64:
        raise ValueError("Invalid Steam invitation.")
    if ticket is not None and (len(ticket) != 16 or not hmac.compare_digest(secret, invite_secret(ticket))):
        raise ValueError("Invalid Steam invitation ticket.")
    data = struct.pack("!QH", host_id, port) + fingerprint + (ticket if ticket is not None else secret)
    prefix = "HYST3-" if ticket is not None else "HYST2-"
    return prefix + base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def unpack_invite(code):
    if re.fullmatch(r"HYST3-[A-Za-z0-9_-]{78}", code):
        data = base64.urlsafe_b64decode(code[6:] + "==")
        host_id, port = struct.unpack("!QH", data[:10])
        ticket = data[42:]
        world_code = _code(LOCAL, port, data[10:42], invite_secret(ticket))
        if pack_invite(host_id, world_code, ticket) != code:
            raise ValueError("Invalid Steam invitation.")
        return host_id, world_code
    if re.fullmatch(r"HYST2-[A-Za-z0-9_-]{99}", code):
        data = base64.urlsafe_b64decode(code[6:] + "=")
        host_id, port = struct.unpack("!QH", data[:10])
        world_code = _code(LOCAL, port, data[10:42], data[42:])
        if pack_invite(host_id, world_code) != code:
            raise ValueError("Invalid Steam invitation.")
        return host_id, world_code
    match = re.fullmatch(r"HYST1-([1-9][0-9]{15,19})-(HYDRO1-[A-Za-z0-9_-]{94})", code)
    if not match or int(match[1]) >= 2**64 or parse_code(match[2])[0] != LOCAL:
        raise ValueError("Invalid Steam invitation.")
    return int(match[1]), match[2]


class Stream:
    def __init__(self, sock, ticket):
        self.sock, self.ticket = sock, ticket
        self.pending = bytearray()
        self.outstanding = 0
        self.remote_end = False
        self.sent_end = False
        sock.setblocking(False)


class SteamBridge:
    def __init__(self, packets, port, secret, host_id=None):
        self.api, self.port, self.host_id = packets, port, host_id
        self.key = hmac.digest(secret,b"Hydroneer Steam bridge v1",hashlib.sha256)
        self.streams, self.datagrams, self.peers = {}, {}, {}
        self.listener = self.game_socket = self.game_address = None
        self.stop = threading.Event()
        self.error = None
        self.last_handshake = None
        try:
            if host_id:
                self.listener = socket.socket()
                self.listener.bind((LOCAL,0))
                self.listener.listen(1)
                self.listener.setblocking(False)
                self.port = self.listener.getsockname()[1]
                self.game_socket = socket.socket(type=socket.SOCK_DGRAM)
                self.game_socket.bind((LOCAL,self.port))
                self.game_socket.setblocking(False)
            self.thread = threading.Thread(target=self.run,daemon=True)
            self.thread.start()
        except BaseException:
            self.dispose()
            raise

    @classmethod
    def open(cls, folder, port, secret, host_id=None, *, local_test=False, local_seat=1):
        state = Path(os.environ["LOCALAPPDATA"]) / "HydroMultiplayer"
        game = (state / "FriendGameRoot.txt").read_text(encoding="utf-8-sig").strip()
        app_folder = folder / "steam-helper"
        if local_test and host_id is None:
            api = LocalSteamHostPackets(game, app_folder, port)
        else:
            channels = loopback_channels(port, local_seat)[::-1] if local_test else None
            api = SteamPackets(game, app_folder, host_id, channels=channels)
        return cls(api, port, secret, host_id)

    def drop_stream(self, peer):
        stream = self.streams.pop(peer,None)
        if stream:
            stream.sock.close()

    def forget(self, peer):
        self.drop_stream(peer)
        udp = self.datagrams.pop(peer,None)
        if udp:
            udp.close()
        self.peers.pop(peer,None)

    def handle(self, peer, msg):
        if not msg or (self.host_id and peer != self.host_id):
            return
        kind, body = msg[:1], msg[1:]
        if kind == b"H" and not self.host_id and not hmac.compare_digest(self.key,body):
            self.handshake_note('Received handshake for a different invite')
            return
        if kind == b"H" and not self.host_id and hmac.compare_digest(self.key,body):
            self.handshake_note('Guest hello authenticated')
            self.peers[peer] = time.monotonic()
            self.api.send(peer,b"Y"+self.key)
            return
        if kind == b"Y" and self.host_id and hmac.compare_digest(self.key,body):
            self.handshake_note('Host replied; Steam handshake complete')
            self.peers[peer] = time.monotonic()
            return
        if peer not in self.peers:
            return
        self.peers[peer] = time.monotonic()
        if kind == b"U" and 0 < len(body) <= 65507:
            if self.host_id:
                if self.game_address:
                    self.game_socket.sendto(body,self.game_address)
            else:
                if peer not in self.datagrams:
                    udp = socket.socket(type=socket.SOCK_DGRAM)
                    udp.connect((LOCAL,self.port))
                    udp.setblocking(False)
                    self.datagrams[peer] = udp
                self.datagrams[peer].send(body)
            return
        ticket, data = body[:8], body[8:]
        if len(ticket) != 8:
            return
        if kind == b"O" and not self.host_id and not data:
            self.drop_stream(peer)
            try:
                self.streams[peer] = Stream(socket.create_connection((LOCAL,self.port),timeout=1),ticket)
            except OSError:
                self.api.send(peer,b"X"+ticket)
            return
        stream = self.streams.get(peer)
        if not stream or stream.ticket != ticket:
            return
        if kind == b"D" and 0 < len(data) <= CHUNK and len(stream.pending)+len(data) <= WINDOW:
            stream.pending.extend(data)
        elif kind == b"A" and len(data)==4 and 0 < int.from_bytes(data,"big") <= stream.outstanding:
            stream.outstanding -= int.from_bytes(data,"big")
        elif kind == b"E" and not data:
            stream.remote_end = True
        else:
            self.drop_stream(peer)

    def pump_stream(self, peer, s):
        if s.pending:
            try:
                n = s.sock.send(s.pending)
            except BlockingIOError:
                n = 0
            if n:
                del s.pending[:n]
                if not self.api.send(peer,b"A"+s.ticket+struct.pack("!I",n)):
                    raise ConnectionError("Steam could not acknowledge world data")
        if not s.pending and s.remote_end:
            self.drop_stream(peer)
            return
        if s.sent_end or s.outstanding + CHUNK > WINDOW:
            return
        try:
            data = s.sock.recv(CHUNK)
        except BlockingIOError:
            return
        if not self.api.send(peer,(b"D" if data else b"E")+s.ticket+data):
            raise ConnectionError("Steam could not queue world data")
        s.sent_end = not data
        s.outstanding += len(data)

    def pump_udp(self, peer, sock):
        for _ in range(32):
            try:
                data, address = sock.recvfrom(65507)
            except BlockingIOError:
                break
            if self.host_id:
                self.game_address = address
            # Valve's legacy unreliable packet limit is 1200 bytes including our type byte.
            self.api.send(peer,b"U"+data,reliable=len(data)+1>1200)

    def handshake_note(self, message):
        if self.last_handshake != message:
            self.last_handshake = message
            if hasattr(self.api,'note'):
                self.api.note(message)

    def run(self):
        next_hello = 0
        try:
            while not self.stop.is_set():
                now = time.monotonic()
                if self.host_id and now >= next_hello:
                    queued = self.api.send(self.host_id,b"H"+self.key)
                    if self.host_id not in self.peers and hasattr(self.api,'connection_state'):
                        self.handshake_note(f'Hello queued={queued}. '+self.api.connection_state(self.host_id))
                    next_hello = now + (10 if self.host_id in self.peers else 1)
                self.api.pump()
                for _ in range(128):
                    packet = self.api.receive()
                    if not packet:
                        break
                    self.handle(*packet)
                if self.host_id in self.peers:
                    try:
                        sock,_ = self.listener.accept()
                    except BlockingIOError:
                        pass
                    else:
                        self.drop_stream(self.host_id)
                        stream = Stream(sock,secrets.token_bytes(8))
                        self.streams[self.host_id] = stream
                        self.api.send(self.host_id,b"O"+stream.ticket)
                    self.pump_udp(self.host_id,self.game_socket)
                for peer, stream in list(self.streams.items()):
                    try:
                        self.pump_stream(peer,stream)
                    except OSError:
                        self.api.send(peer,b"X"+stream.ticket)
                        self.drop_stream(peer)
                for peer, udp in list(self.datagrams.items()):
                    self.pump_udp(peer,udp)
                for peer,last in list(self.peers.items()):
                    if now-last>90:
                        self.forget(peer)
                self.stop.wait(0.002 if self.streams else 0.008)
        except Exception as error:
            self.error = str(error)

    def ready(self):
        if self.error:
            raise RuntimeError(self.error)
        return self.host_id in self.peers

    def dispose(self):
        for peer in set(self.peers)|set(self.streams)|set(self.datagrams):
            self.forget(peer)
        for sock in (self.listener,self.game_socket):
            if sock:
                sock.close()
        self.api.close()

    def close(self):
        self.stop.set()
        self.thread.join()
        self.dispose()
