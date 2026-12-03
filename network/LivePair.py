"""Relay two local gameplay clients over connected loopback UDP sockets."""
import argparse
import ctypes
import os
import re
import socket
import sys
import time
import threading
from collections import deque
from ctypes import wintypes
from pathlib import Path

from ItemWire import ItemDecoder, ItemEncoder, MAX_SNAPSHOT

POSE = re.compile(rb"\d+(?: -?\d+\.\d{2}){4} [AB] (?:idle|walk|back|run|air)(?: -?\d+\.\d{2}){3}")
CHANNELS = ("items", "look", "world", "action", "truck", "market", "dialogue", "npc", "cleanup", "logic", "machine", "party", "vehicles")


class NetworkLog:
    """Record payloads accepted by the sending sockets, including idle channels."""

    def __init__(self, host):
        self.path = host / "network.tsv"
        self.start = time.monotonic()
        self.queues = {(i, channel): deque() for i in range(2) for channel in (*CHANNELS, "pose")}
        self.warned = False

    def flush(self, final=False):
        now = time.monotonic()
        duration = now - self.start
        if not final and duration < 2.0:
            return
        self.start = now
        end_utc = time.time()
        lines = []
        for (seat, channel), queue in self.queues.items():
            # One producer per deque. Its append and this consumer's popleft are
            # atomic. New arrivals during the snapshot are kept for the next row.
            count = len(queue)
            total = largest = send_ns = longest_ns = logical_bytes = keyframes = deltas = 0
            for _ in range(count):
                event = queue.popleft()
                size, elapsed = event[:2]
                if len(event) == 4:
                    logical, kind = event[2:]
                    keyframes += kind == "keyframe"
                    deltas += kind == "delta"
                else:
                    logical = size
                logical_bytes += logical
                total += size
                largest = max(largest, size)
                send_ns += elapsed
                longest_ns = max(longest_ns, elapsed)
            lines.append(f"{end_utc:.6f}\t{'AB'[seat]}\t{'BA'[seat]}\t{channel}\t{duration:.6f}\t"
                         f"{count}\t{total}\t{largest}\t{send_ns / 1e6:.4f}\t{longest_ns / 1e6:.4f}\t"
                         f"{logical_bytes}\t{keyframes}\t{deltas}\n")
        try:
            with self.path.open("a", encoding="ascii", newline="") as output:
                if output.tell() == 0:
                    output.write("utc_epoch\tsource_seat\tdestination_seat\tchannel\tsample_seconds\t"
                                 "messages\tpayload_bytes\tlargest_frame_bytes\tsend_ms\tmax_send_ms\t"
                                 "logical_bytes\tkeyframes\tdeltas\n")
                output.writelines(lines)
            self.warned = False
        except OSError as error:
            if not self.warned:
                print(f"Network log interval lost: {error}", file=sys.stderr, flush=True)
            self.warned = True


def poll_menu_escape(folder, held, armed):
    """Arm one widget on key-up, then close it on the next focused press."""
    if folder is None:
        return None
    if not held:
        try:
            generation = (folder / "menu-state.txt").read_bytes()
        except (FileNotFoundError, PermissionError):
            return None
        return (folder, generation) if generation.isdigit() else None
    if armed and armed[0] == folder:
        temp = folder / "menu-close.writing"
        try:
            temp.write_bytes(armed[1])
            os.replace(temp, folder / "menu-close.request")
        except PermissionError:
            # The game thread can briefly have the previous request open.
            return armed
    return None


def start_channel(source, destination, channel, stop, sent=None, item_snapshots=False):
    """Send complete frames. Each channel has its own mailbox and backpressure."""
    sender, receiver = socket.socketpair()

    def send():
        encoder = ItemEncoder() if item_snapshots else None
        mailbox = source / (channel + ".out")
        previous = None
        last_stamp = None
        recheck_at = 0
        with sender:
            while not stop.wait(0.04):
                stamp = None
                try:
                    if previous is not None and len(previous) >= 65536:
                        stat = mailbox.stat()
                        stamp = (stat.st_ino, stat.st_size, stat.st_mtime_ns)
                        now = time.monotonic()
                        if stamp == last_stamp and now < recheck_at and not (encoder and encoder.keyframe_due(now)):
                            continue
                    current = mailbox.read_bytes()
                except (FileNotFoundError, PermissionError):
                    continue
                if stamp is not None:
                    # A replacement can have the same size and timestamp on a
                    # coarse filesystem. Re-read periodically even in that case.
                    last_stamp = stamp
                    recheck_at = time.monotonic() + 1.0
                else:
                    last_stamp = None
                now = time.monotonic()
                if current and (current != previous or (encoder and encoder.keyframe_due(now))) and len(current) <= MAX_SNAPSHOT:
                    wire, kind = encoder.encode(current, now) if encoder else (current, "plain")
                    start_ns = time.perf_counter_ns()
                    sender.sendall(wire + b"\n")
                    if sent is not None:
                        sent.append((len(wire), time.perf_counter_ns() - start_ns, len(current), kind))
                    previous = current

    def receive():
        decoder = ItemDecoder() if item_snapshots else None
        target = destination / (channel + ".in")
        temp = destination / (channel + ".writing")
        with receiver, receiver.makefile("rb") as stream:
            for frame in stream:
                if not frame.endswith(b"\n"):
                    return
                raw = decoder.decode(frame[:-1]) if decoder else frame[:-1]
                if raw is None:
                    continue
                temp.write_bytes(raw)
                while not stop.is_set():
                    try:
                        os.replace(temp, target)
                        break
                    except PermissionError:
                        time.sleep(0.005)

    threads = [threading.Thread(target=fn, daemon=True) for fn in (send, receive)]
    for thread in threads:
        thread.start()
    return threads


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("clients", nargs=2, type=Path)
    dirs = parser.parse_args().clients
    kernel = ctypes.windll.kernel32
    user = ctypes.windll.user32
    user.GetForegroundWindow.restype = wintypes.HWND
    user.GetWindowThreadProcessId.argtypes = (wintypes.HWND, ctypes.POINTER(wintypes.DWORD))
    owner = wintypes.DWORD()
    folders_by_pid = {}
    armed_menu = None
    handles = []
    sockets = []
    stop = threading.Event()
    threads = []
    network = NetworkLog(dirs[0])
    try:
        for folder in dirs:
            pid = int((folder / "process.txt").read_text().split()[0])
            folders_by_pid[pid] = folder
            handle = kernel.OpenProcess(0x100000, False, pid)
            if not handle:
                raise RuntimeError("Client has exited")
            handles.append(handle)
            sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            sock.bind(("127.0.0.1", 0))
            sockets.append(sock)
        for i, sock in enumerate(sockets):
            sock.connect(sockets[1-i].getsockname())
            sock.setblocking(False)
        for i in range(2):
            for channel in CHANNELS:
                threads.extend(start_channel(dirs[i], dirs[1-i], channel, stop, network.queues[i, channel],
                                             item_snapshots=(i == 0 and channel == "items")))
        last = [None, None]
        while all(kernel.WaitForSingleObject(h, 0) == 258 for h in handles):
            if any((folder / "disconnected.txt").exists() for folder in dirs):
                break
            window = user.GetForegroundWindow()
            folder = None
            if window and user.GetWindowThreadProcessId(window, ctypes.byref(owner)):
                folder = folders_by_pid.get(owner.value)
            escape_held = folder is not None and bool(user.GetAsyncKeyState(0x1B) & 0x8000)
            armed_menu = poll_menu_escape(folder, escape_held, armed_menu)
            for i, sock in enumerate(sockets):
                try:
                    pose = (dirs[i] / "pose.txt").read_bytes()
                    if POSE.fullmatch(pose) and pose != last[i]:
                        start_ns = time.perf_counter_ns()
                        sock.send(pose)
                        network.queues[i, "pose"].append((len(pose), time.perf_counter_ns() - start_ns))
                        last[i] = pose
                except (FileNotFoundError, PermissionError):
                    pass
                try:
                    packet = sock.recv(256)
                except BlockingIOError:
                    continue
                if POSE.fullmatch(packet):
                    temp = dirs[i] / "peer.writing"
                    temp.write_bytes(packet)
                    try:
                        os.replace(temp, dirs[i] / "peer.pose")
                    except PermissionError:
                        pass
            network.flush()
            time.sleep(0.025)
    finally:
        stop.set()
        for folder in dirs:
            marker = folder / "peer-left.tmp"
            marker.write_text("disconnected\n", encoding="ascii")
            os.replace(marker, folder / "peer-left")
        for thread in threads:
            thread.join(timeout=1)
        network.flush(final=True)
        for sock in sockets:
            sock.close()
        for handle in handles:
            kernel.CloseHandle(handle)


if __name__ == "__main__":
    main()


