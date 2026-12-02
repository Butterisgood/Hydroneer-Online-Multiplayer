"""Exchange one actual pawn sample in each direction between two managed clients."""
import argparse
import os
import re
import socket
import subprocess
import sys
import time
import uuid
from pathlib import Path

POSITION = re.compile(r"X (-?\d+\.\d)   Y (-?\d+\.\d)   Z (-?\d+\.\d)")
PACKET = re.compile(rb"[a-f0-9]{32}(?: -?\d{1,12}\.\d){3}")


def publish(path, data):
    temp = path.with_name(uuid.uuid4().hex + ".writing")
    temp.write_bytes(data)
    try:
        temp.rename(path)  # Windows refuses to replace another pending request.
    finally:
        temp.unlink(missing_ok=True)


def reply(path):
    deadline = time.monotonic() + 25
    while time.monotonic() < deadline:
        if path.exists():
            data = path.read_bytes().strip()
            path.unlink()
            return data
        time.sleep(0.05)
    raise TimeoutError(f"No game-thread reply for {path.name}")


def sample(folder, step=False):
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        ticket = uuid.uuid4().hex
        publish(folder / "positions.request", ticket.encode() + (b"\nstep" if step else b""))
        lines = reply(folder / (ticket + ".reply")).decode().splitlines()
        if lines and (match := POSITION.fullmatch(lines[0])):
            return " ".join([ticket, *match.groups()]).encode()
        if lines != ["No local pawn."]:
            raise ValueError(lines)
        time.sleep(0.5)
    raise TimeoutError("No local pawn became available")


def exchange(folder, sock, step=False):
    outgoing = sample(folder, step)
    sock.sendall(outgoing + b"\n")
    with sock.makefile("rb") as stream:
        incoming = stream.readline(161).rstrip(b"\n")
        if not PACKET.fullmatch(incoming):
            raise ValueError("Invalid position packet")
        publish(folder / "peer.sample", incoming)
        ticket = incoming.split()[0].decode()
        if reply(folder / (ticket + ".accepted")) != incoming:
            raise ValueError("Game acknowledged a different sample")
        sock.sendall(b"OK\n")
        if stream.readline(4) != b"OK\n":
            raise ValueError("Missing peer confirmation")
    print(f"{folder.name} marker {incoming.decode()}", flush=True)
    return float(outgoing.split()[1])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path, help="First managed client directory")
    parser.add_argument("peer", type=Path, nargs="?", help="Second managed client directory")
    parser.add_argument("--connect", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--movement", action="store_true", help="Step the first test pawn twice")
    args = parser.parse_args()
    if args.connect:
        with socket.create_connection(("127.0.0.1", args.connect), timeout=90) as sock:
            for _ in range(3 if args.movement else 1):
                exchange(args.session, sock)
        return
    if not args.peer or args.peer.resolve() == args.session.resolve():
        parser.error("Provide two distinct managed client directories")
    with socket.socket() as server:
        server.bind(("127.0.0.1", 0))
        server.listen(1)
        server.settimeout(10)
        child = subprocess.Popen([sys.executable, __file__, os.fspath(args.peer),
                                  "--connect", str(server.getsockname()[1]), *(["--movement"] if args.movement else [])])
        try:
            conn, _ = server.accept()
            with conn:
                conn.settimeout(90)
                baseline = exchange(args.session, conn)
                if args.movement:
                    for _ in range(2):
                        moved = exchange(args.session, conn, step=True)
                        if abs(moved - baseline - 100) > 0.5:
                            raise ValueError(f"Unexpected pawn movement from {baseline} to {moved}")
                        baseline = moved
            if child.wait(timeout=10):
                raise RuntimeError("Guest exchange failed")
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()


if __name__ == "__main__":
    main()

