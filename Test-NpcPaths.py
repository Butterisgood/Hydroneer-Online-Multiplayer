"""Compare the guest's NPC transforms with the host's path at presentation time."""
import argparse
import bisect
import json
import math
import os
import statistics
import subprocess
import sys
import time
import uuid
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def managed_profiles(pids):
    script = (
        "Get-Process -ErrorAction Stop -Id " + ",".join(map(str, pids))
        + " | ForEach-Object {if($_.ProcessName -ne 'Mining-Win64-Shipping'){throw 'Wrong game process'};"
          "Write-Output ('{0} {1}' -f $_.Id,$_.StartTime.ToFileTimeUtc())}"
    )
    records = subprocess.check_output(
        ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script],
        creationflags=subprocess.CREATE_NO_WINDOW, text=True).splitlines()
    root = Path(os.environ["LOCALAPPDATA"]) / "HydroMultiplayer" / "Clients"
    folders = {}
    for path in root.glob("*/process.txt"):
        record = path.read_text().strip()
        if record in records:
            folders[int(record.split()[0])] = path.parent
    for seat, pid in zip("AB", pids):
        folder = folders.get(pid)
        # Lua renames the new pose after unlinking the previous one on Windows.
        # The file can be missing for an instant even in a healthy session.
        deadline = time.monotonic() + 2
        current_seat = None
        while folder and time.monotonic() < deadline:
            try:
                fields = (folder / "pose.txt").read_text().split()
                if len(fields) >= 6:
                    current_seat = fields[5]
                    break
            except (FileNotFoundError, PermissionError):
                pass
            time.sleep(0.01)
        if (current_seat != seat or (folder / "disconnected.txt").exists()
                or (folder / "peer-left").exists()):
            raise RuntimeError(f"PID {pid} is not connected in seat {seat}")
    return [folders[pid] for pid in pids]


def sample(folder):
    ticket = uuid.uuid4().hex
    draft = folder / (ticket + ".writing")
    reply = folder / ("npcpositions-" + ticket + ".txt")
    deadline = time.monotonic() + 6
    try:
        draft.write_text("npcpositions " + ticket, encoding="ascii")
        while time.monotonic() < deadline:
            try:
                draft.rename(folder / "check.request")  # Never replace another test's command on Windows.
                break
            except (FileExistsError, PermissionError):
                time.sleep(0.03)
        while time.monotonic() < deadline:
            try:
                return parse(reply.read_text())
            except (FileNotFoundError, PermissionError):
                time.sleep(0.025)
        raise TimeoutError(f"No NPC response from {folder.name}")
    finally:
        draft.unlink(missing_ok=True)
        reply.unlink(missing_ok=True)


def parse(text):
    head, *rows = text.splitlines()
    frame = {k: float(v) for k, v in (part.split("=") for part in head.split())}
    npcs = {}
    for row in rows:
        key, fields = row.split(" at ", 1)
        actual, fields = fields.split(" sample ")
        wire, fields = fields.split(" expected ")
        expected, mode = fields.split(" mode ")
        npcs[key] = (tuple(map(float, actual.split())), tuple(map(float, wire.split(","))) if wire != "-" else (),
                     tuple(map(float, expected.split())) if expected != "-" else (), mode)
    return frame, npcs


def at_time(track, t):
    i = bisect.bisect_left(track, (t,))
    if i < len(track) and track[i][0] == t:
        return track[i][1]
    if i == 0 or i == len(track):
        return None
    (before, a), (after, b) = track[i-1:i+1]
    if math.dist(a, b) > 600 or (after - before > 0.6 and math.dist(a, b) > 1):
        return None
    fraction = (t - before) / (after - before)
    return tuple(x + (y-x)*fraction for x, y in zip(a, b))


def compare(samples):
    sources, guests = defaultdict(dict), []
    movers, starts, host_ids, guest_ids = set(), {}, set(), set()
    for (host_time, host), (guest_time, guest) in samples:
        host_ids.update(host)
        guest_ids.update(guest)
        for key, (at, wire, _, _) in host.items():
            if math.dist(starts.setdefault(key, at), at) > 5:
                movers.add(key)
            if wire:
                sources[key][wire[0]] = wire[1:4]
            # Independently sample the native host actor as well as its published path.
            sources[key][host_time["now"]] = at
        for key, (at, wire, expected, mode) in guest.items():
            if wire and expected:
                when = wire[0] if mode == "snapshot" else guest_time["presentation"]
                guests.append((key, when, at, expected))
    tracks = {key: sorted(track.items()) for key, track in sources.items()}
    errors = {"moving": [], "stationary": []}
    deviations, compared = [], set()
    for key, when, actual, expected in guests:
        ref = at_time(tracks.get(key, []), when)
        if ref is not None:
            group = "moving" if key in movers else "stationary"
            errors[group].append((math.dist(actual, ref), key))
            deviations.append(math.dist(actual, expected))
            compared.add(key)
    print(f"{len(samples)} paired samples. Host {len(host_ids)} NPCs, guest {len(guest_ids)}, "
          f"matched paths {len(compared)}, moving {len(compared & movers)}, stationary {len(compared - movers)}.")
    failed = False
    for group, tolerance in (("moving", 35), ("stationary", 3)):
        rows = errors[group]
        if rows:
            values = [d for d, _ in rows]
            worst, key = max(rows)
            count = sum(d > tolerance for d in values)
            print(f"{group}: median {statistics.median(values):.2f} cm, max {worst:.2f} cm ({key}), "
                  f"{count}/{len(values)} over {tolerance} cm.")
            failed |= count != 0
    if deviations:
        print(f"Guest native actor vs its computed target: median {statistics.median(deviations):.2f} cm, "
              f"max {max(deviations):.2f} cm.")
    if failed:
        return 1
    if not compared & movers:
        print("No moving host NPC had a time-matched guest observation.")
        return 2
    return 0


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("host_pid", type=int)
    p.add_argument("guest_pid", type=int)
    p.add_argument("--seconds", type=float, default=8)
    p.add_argument("--capture", action="store_true", help="Keep raw paired observations in the host test profile")
    args = p.parse_args()
    if min(args.host_pid, args.guest_pid) <= 0 or args.host_pid == args.guest_pid or not 1 <= args.seconds <= 60:
        p.error("Give distinct positive host and guest PIDs and a duration of 1 to 60 seconds.")
    folders = managed_profiles([args.host_pid, args.guest_pid])
    result = []
    with ThreadPoolExecutor(max_workers=2) as pool:
        until = time.monotonic() + args.seconds
        while time.monotonic() < until:
            start = time.monotonic()
            result.append(list(pool.map(sample, folders)))
            time.sleep(max(0, start + 0.20 - time.monotonic()))
    if args.capture:
        path=folders[0] / ("npc-paths-" + uuid.uuid4().hex + ".json")
        path.write_text(json.dumps(result,separators=(",",":")),encoding="ascii")
        print(f"Captured {path}")
    return compare(result)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        sys.exit(f"NPC path sample failed: {exc}")
