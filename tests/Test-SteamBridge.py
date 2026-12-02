"""Offline Steam bridge regression: real TLS and UDP with in-memory Steam packets."""
import hashlib
import os
import queue
import socket
import sys
import tempfile
import time
from contextlib import ExitStack
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "network"))
from cryptography.hazmat.primitives import serialization
from DirectPeer import ALPN, credentials
from SteamBridge import LOCAL, SteamBridge
from WorldTransfer import PIECE, WorldServer, _code, parse_code, receive_world


class MemoryPackets:
    def __init__(self, identity, queues):
        self.identity, self.queues = identity, queues

    def send(self, peer, payload, reliable=True):
        self.queues[peer].put((self.identity, payload))
        return True

    def receive(self):
        try:
            return self.queues[self.identity].get_nowait()
        except queue.Empty:
            return None

    def pump(self):
        pass

    def close(self):
        pass


def verify(root, level, expected):
    seed = root / "seed"
    seed.mkdir(exist_ok=True)
    (seed / "Level.sav").write_bytes(level)
    game = dict(host=LOCAL, port=37951, slot="Steam QA", protocol=ALPN,
                secret="ca"*32, world=hashlib.sha256(level).hexdigest()+b"normal".hex(),
                certificate=credentials()[1].public_bytes(serialization.Encoding.PEM).decode())
    queues = {1:queue.Queue(), 2:queue.Queue()}
    with ExitStack() as stack:
        world = stack.enter_context(WorldServer(seed,game,LOCAL,0))
        _,port,pin,secret = parse_code(world.code)
        server = stack.enter_context(socket.socket(type=socket.SOCK_DGRAM))
        server.bind((LOCAL,port))
        server.settimeout(4)
        for peer,host_id in ((1,None),(2,1)):
            bridge = SteamBridge(MemoryPackets(peer,queues),port,secret,host_id)
            stack.callback(bridge.close)
        deadline = time.monotonic()+4
        while not bridge.ready():
            assert time.monotonic()<deadline
            time.sleep(0.01)
        stats = {}
        slot,*_ = receive_world(_code(LOCAL,bridge.port,pin,secret),root/"slots",
                                root/"session",root/"cache",stats=stats)
        assert (slot/"Level.sav").read_bytes()==level
        assert stats["network_bytes"]==expected, stats
        guest = stack.enter_context(socket.socket(type=socket.SOCK_DGRAM))
        guest.settimeout(4)
        packet = os.urandom(1250)
        guest.sendto(packet,(LOCAL,bridge.port))
        data,address = server.recvfrom(4096)
        assert data==packet
        server.sendto(b"host reply",address)
        assert guest.recv(4096)==b"host reply"
        print(stats)


if __name__=="__main__":
    with tempfile.TemporaryDirectory() as tmp:
        original = os.urandom(3*PIECE)
        verify(Path(tmp),original,len(original))
        verify(Path(tmp),original[:PIECE]+os.urandom(PIECE)+original[2*PIECE:],PIECE)
    print("Passed offline bridge, verified save reconstruction, and bidirectional gameplay packets.")
