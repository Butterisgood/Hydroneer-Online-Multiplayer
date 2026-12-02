"""Exercise both DirectPeer CLI endpoints on loopback with disposable game profiles."""
import ctypes
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
from ctypes import wintypes
from pathlib import Path

NETWORK = Path(__file__).resolve().parents[1] / "network"
sys.path.insert(0, str(NETWORK))
from DirectPeer import CHANNELS, credentials
from cryptography.hazmat.primitives import serialization


def wait(check, processes=(), timeout=12):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        for process in processes:
            if process.poll() is not None:
                raise AssertionError(process.communicate()[0])
        try:
            if check():
                return
        except (FileNotFoundError, PermissionError, json.JSONDecodeError):
            pass
        time.sleep(0.025)
    raise AssertionError("Timed out waiting for a direct-peer test condition")


def game(root, process, seat, label=None):
    profile = root / "HydroMultiplayer" / "Clients" / (label or seat)
    slot = profile / "Profile" / "Saved" / "SaveGames" / "World"
    slot.mkdir(parents=True)
    times = [wintypes.FILETIME() for _ in range(4)]
    get_times = ctypes.windll.kernel32.GetProcessTimes
    get_times.argtypes = [wintypes.HANDLE] + [ctypes.POINTER(wintypes.FILETIME)] * 4
    assert get_times(process._handle, *(ctypes.byref(t) for t in times))
    started = times[0].dwHighDateTime << 32 | times[0].dwLowDateTime
    (profile / "process.txt").write_text(f"{process.pid} {started}")
    (profile / "load-status.txt").write_text("Ready World")
    (profile / "world-mode.txt").write_text("normal")
    (profile / "seat.txt").write_text(seat)
    (slot / "Level.sav").write_bytes(b"loopback test world")
    return profile


def main():
    with tempfile.TemporaryDirectory(prefix="Hydro-DirectPeer-") as temporary:
        root = Path(temporary)
        env = dict(os.environ, LOCALAPPDATA=str(root), PYTHONDONTWRITEBYTECODE="1")
        env["PYTHONUNBUFFERED"] = "1"
        processes = []
        def start(*args):
            p = subprocess.Popen([sys.executable, *map(str, args)], env=env, stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, text=True, creationflags=subprocess.CREATE_NO_WINDOW)
            processes.append(p)
            return p
        try:
            apps = [start("-c", "import time; time.sleep(120)") for _ in "AB"]
            host, guest = [game(root, p, seat) for p, seat in zip(apps, "AB")]
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as reserve:
                reserve.bind(("127.0.0.1", 0))
                port = str(reserve.getsockname()[1])
            script = NETWORK / "DirectPeer.py"
            invite = root / "invite.json"
            server = start(script, "host", "--pid", apps[0].pid, "--bind", "127.0.0.1", "--address", "127.0.0.1",
                           "--port", port, "--invite", invite)
            wait(lambda: json.loads(invite.read_text())["port"] == int(port), (server,))
            invitation = json.loads(invite.read_text())
            wrong = root / "wrong.json"
            for change in ({"secret": "11"*32}, {"world": "22"*32},
                           {"certificate": credentials()[1].public_bytes(serialization.Encoding.PEM).decode("ascii")}):
                wrong.write_text(json.dumps({**invitation, **change}))
                rejected = start(script, "join", "--pid", apps[1].pid, "--invite", wrong)
                rejected.communicate(timeout=12)
                assert rejected.returncode and not (host/"arrange.request").exists() and not (guest/"arrange.request").exists()
            client = start(script, "join", "--pid", apps[1].pid, "--invite", invite)
            peers = (server, client)
            wait(lambda: all((p/"arrange.request").exists() for p in (host, guest)), peers)
            udp = subprocess.check_output(["netstat", "-ano", "-p", "udp"], text=True).splitlines()
            for peer in peers:
                # A Windows virtualenv can launch an interpreter child. netstat
                # attributes the socket to that interpreter, not its launcher.
                prefix = "Direct peer endpoint PID "
                line = peer.stdout.readline().strip()
                assert line.startswith(prefix) and line[len(prefix):].isdecimal(), line
                endpoint_pid = line[len(prefix):]
                addresses = [fields[1] for row in udp if (fields := row.split()) and fields[-1] == endpoint_pid]
                assert addresses and all(addr.startswith("127.0.0.1:") for addr in addresses), (endpoint_pid, addresses)
            first = b"101;0;0;" + b";".join(f"{i} BP_Fixture_C 0 0 0 -".encode() for i in range(1700))
            # Empty channels frequently wake after busy ones during real play.
            for channel in reversed(CHANNELS):
                if channel == "party":
                    continue
                a = first if channel == "items" else b"host " + channel.encode()
                b = b"guest " + channel.encode()
                (host / (channel+".out")).write_bytes(a)
                (guest / (channel+".out")).write_bytes(b)
                wait(lambda: (guest/(channel+".in")).read_bytes() == a and (host/(channel+".in")).read_bytes() == b, peers)
            newer = first.replace(b"101;", b"102;", 1)
            (host/"items.out").write_bytes(newer)
            wait(lambda: (guest/"items.in").read_bytes() == newer, peers)
            for side, destination, seat in ((host,guest,"A"), (guest,host,"B")):
                data = f"6 0.00 0.00 0.00 0.00 {seat} idle 0.00 0.00 0.00".encode()
                (side/"pose.txt").write_bytes(data)
                wait(lambda: (destination/"peer.pose").read_bytes() == data, peers)
                (side/"pose.txt").write_bytes(b"3" + data[1:])
                time.sleep(0.12)
                assert (destination/"peer.pose").read_bytes() == data
            (guest/"disconnected.txt").write_text("leave game")
            wait(lambda: (host/"peer-left").exists() and (guest/"peer-left").exists())
            for peer in peers:
                output = peer.communicate(timeout=8)[0]
                assert peer.returncode == 0, output
            rows = [r.split("\t") for r in (host/"network.tsv").read_text().splitlines()[1:]]
            assert sum(int(r[-1]) for r in rows if r[3]=="items") and sum(int(r[-2]) for r in rows if r[3]=="items")
            print("Passed direct QUIC authentication, save checks, channel delivery, item keyframe/delta, pose ordering and clean leave.")
        finally:
            for process in processes:
                if process.poll() is None:
                    process.terminate()
                process.wait(timeout=5)


def test_party():
    with tempfile.TemporaryDirectory(prefix="Hydro-Party-") as tmp:
        root = Path(tmp)
        env = dict(os.environ, LOCALAPPDATA=tmp, PYTHONDONTWRITEBYTECODE="1")
        processes = []
        def launch(*args):
            p = subprocess.Popen([sys.executable, *map(str,args)], env=env, stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, text=True, creationflags=subprocess.CREATE_NO_WINDOW)
            processes.append(p)
            return p
        try:
            apps = [launch("-c", "import time; time.sleep(65)") for _ in range(5)]
            host, *guests = [game(root,p,"B" if i else "A",str(i)) for i,p in enumerate(apps)]
            (host / "multi.ready").touch()
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
                sock.bind(("127.0.0.1",0))
                port = sock.getsockname()[1]
            script, invite = NETWORK / "DirectPeer.py", root / "invite.json"
            server = launch(script,"host","--pid",apps[0].pid,"--invite",invite,"--bind","127.0.0.1",
                            "--address","127.0.0.1","--port", port)
            wait(lambda: json.loads(invite.read_text())["port"] == port, (server,))
            def join(i):
                p = launch(script,"join","--pid",apps[i+1].pid,"--invite",invite)
                wait(lambda: (guests[i]/"peer-id.txt").read_text()==str(i+2),(server,p))
                return p
            clients = [join(i) for i in range(3)]
            wait(lambda: (host/"peers.txt").read_text()=="2 3 4")
            pose = lambda i: f"1 {i}.00 0.00 0.00 0.00 B idle 0.00 0.00 0.00".encode()
            for i,folder in enumerate(guests[:3]):
                (folder/"pose.txt").write_bytes(pose(i))
                (folder/"look.out").write_bytes(f"look|{i}".encode())
                (folder/"action.out").write_text(f"reel {i}")
                (host/"peers"/str(i+2)/"market.out").write_text(f"local {i}")
            (host/"logic.out").write_text("broadcast")
            for i,folder in enumerate(guests[:3]):
                inbox = host/"peers"/str(i+2)
                wait(lambda: (inbox/"action.in").read_text()==f"reel {i}" and (inbox/"peer.pose").read_bytes()==pose(i))
                wait(lambda: (folder/"market.in").read_text()==f"local {i}" and (folder/"logic.in").read_text()=="broadcast")
                expected = [str(j+2).encode()+b"~"+pose(j)+b"~"+f"look|{j}".encode().hex().encode() for j in range(3) if j!=i]
                wait(lambda: (folder/"party.in").read_bytes()==b"P1|"+b";".join(expected))
            (guests[0]/"disconnected.txt").touch()
            clients[0].communicate(timeout=8)
            wait(lambda: (host/"peers.txt").read_text()=="3 4",(server,*clients[1:]))
            clients.append(join(3))
            wait(lambda: (host/"peers.txt").read_text()=="3 4 5")
            assert not (host/"peer-left").exists()
            (host/"logic.out").write_text("still hosted")
            wait(lambda: all((g/"logic.in").read_text()=="still hosted" for g in guests[1:]))
            (host/"disconnected.txt").touch()
            for p in (server,*clients[1:]):
                output = p.communicate(timeout=10)[0]
                assert p.returncode==0,output
            print("Passed three simultaneous guests, isolated input, personalized output, party poses, leave, replacement and host shutdown.")
        finally:
            for p in processes:
                if p.poll() is None:
                    p.terminate()
                p.wait(timeout=5)


if __name__ == "__main__":
    main()
    test_party()
