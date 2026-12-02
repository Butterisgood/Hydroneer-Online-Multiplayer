"""Walk each player in a connected test pair and observe the other game's animation blueprint."""
import argparse
import math
import re
import time
import uuid
from pathlib import Path


def request(folder, name, value="1"):
    draft = folder / (uuid.uuid4().hex + ".writing")
    try:
        draft.write_text(value + "\n", encoding="ascii")
        draft.rename(folder / name)  # Windows refuses to replace another pending request.
    finally:
        draft.unlink(missing_ok=True)


def appearance(folder):
    ticket = uuid.uuid4().hex
    report = folder / f"appearance-{ticket}.txt"
    request(folder, "appearance.request", ticket)
    deadline = time.monotonic() + 6
    while time.monotonic() < deadline:
        try:
            rows = report.read_text(encoding="utf-8")
        except (FileNotFoundError, PermissionError):
            time.sleep(0.03)
            continue
        report.unlink()
        if not re.search(r"^animation ABP_HydroGuy_C ", rows, re.M):
            raise AssertionError(f"Unexpected remote avatar animation blueprint in {folder.name}: {rows}")
        match = re.search(r"^speed (\S+) moving (true|false) mode (\d+)$", rows, re.M)
        if not match:
            raise AssertionError(f"Missing remote animation state in {folder.name}: {rows}")
        speed, moving, mode = match.groups()
        return float(speed), moving == "true", int(mode)
    raise TimeoutError(f"No remote avatar appearance report for {ticket} from {folder}")


def local_pose(folder):
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        try:
            fields = (folder / "pose.txt").read_text(encoding="ascii").split()
            if len(fields) == 10:
                return fields[5], fields[6], math.hypot(float(fields[7]), float(fields[8]))
        except (FileNotFoundError, PermissionError):
            pass
        time.sleep(0.03)
    raise TimeoutError(f"Missing local player pose in {folder}")


def wait_for_state(source, observer, moving):
    deadline = time.monotonic() + (6 if moving else 12)
    state = "moving" if moving else "idle"
    peak = 0.0
    consecutive = 0
    while time.monotonic() < deadline:
        speed, walking, mode = appearance(observer)
        seat, motion, source_speed = local_pose(source)
        peak = max(peak, source_speed)
        if moving:
            native = motion in {"walk", "run", "back"} and source_speed > 10
            observed = speed > 10
        else:
            native = motion == "idle" and source_speed <= 1
            observed = speed <= 1
        if native and walking == moving and observed and mode == 1:
            consecutive += 1
            if consecutive == 2:
                print(f"Seat {seat} {state}: local {source_speed:.1f} cm/s, remote ABP_HydroGuy {speed:.1f} cm/s.", flush=True)
                return
        else:
            consecutive = 0
        time.sleep(0.10)
    raise AssertionError(f"{source.name} did not reach {state} on {observer.name}. Local motion={motion}, "
                         f"speed={source_speed:.1f}, peak={peak:.1f} cm/s. Remote animation speed={speed:.1f}, "
                         f"moving={walking}, movement mode={mode}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host", type=Path, help="Managed host mailbox directory")
    parser.add_argument("guest", type=Path, help="Managed guest mailbox directory")
    args = parser.parse_args()
    if args.host.resolve() == args.guest.resolve() or not all(p.is_dir() for p in (args.host, args.guest)):
        parser.error("Supply distinct existing host and guest mailbox directories.")
    if [local_pose(p)[0] for p in (args.host, args.guest)] != ["A", "B"]:
        parser.error("Expected the host (A) and guest (B) in that order.")
    for source, observer in ((args.host, args.guest), (args.guest, args.host)):
        wait_for_state(source, observer, moving=False)
        request(source, "walk.request")  # The game automatically releases forward input after three seconds.
        wait_for_state(source, observer, moving=True)
        wait_for_state(source, observer, moving=False)
    print("PASS. Both observers saw the other player start walking and settle back to idle.")


if __name__ == "__main__":
    main()
