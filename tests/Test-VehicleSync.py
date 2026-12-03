"""Verify parked and shop-spawned vehicles in a disposable host/guest pair."""
import argparse
import math
import time
import uuid
from pathlib import Path


def request(folder, action):
    ticket = uuid.uuid4().hex
    reply = folder / f"vehicle-{ticket}.txt"
    draft = folder / f"{ticket}.writing"
    try:
        draft.write_text(f"vehicle {ticket} {action}", encoding="ascii")
        draft.rename(folder / "check.request")
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            try:
                text = reply.read_text()
                if text.startswith("error "):
                    raise RuntimeError(f"{action}: {text}")
                return text
            except (FileNotFoundError, PermissionError):
                time.sleep(0.06)
        raise TimeoutError(f"{action}: no reply from {folder.name}")
    finally:
        reply.unlink(missing_ok=True)
        draft.unlink(missing_ok=True)


def state(folder, cls):
    *coords, local, remote = request(folder, f"status {cls}").split()
    return tuple(map(float, coords)), local == "true", remote == "true"


def wait_for(check, label):
    deadline = time.monotonic() + 9
    last = None
    while time.monotonic() < deadline:
        try:
            last = check()
            if last:
                return last
        except RuntimeError as error:
            last = error
        time.sleep(0.14)
    raise AssertionError(f"{label}: {last}")


def verify(host, guest, kinds):
    for cls in kinds:
        try:
            state(host, cls)
        except RuntimeError:
            request(host, f"spawn {cls}")
        wait_for(lambda: state(guest, cls), f"guest chassis for {cls}")
        for role, driver, observer in (("host", host, guest), ("guest", guest, host)):
            request(driver, f"enter {cls}")
            try:
                wait_for(lambda: state(driver, cls)[1] and state(observer, cls)[2], f"{role} seat in {cls}")
                before = state(observer, cls)[0]
                request(driver, f"move {cls}")
                def observed_move():
                    local = state(driver, cls)
                    remote = state(observer, cls)
                    return (local[1] and remote[2] and math.dist(remote[0][:2], before[:2]) > 150
                            and math.dist(local[0][:2], remote[0][:2]) < 85)
                wait_for(observed_move, f"{role} movement in {cls}")
            finally:
                request(driver, "exit")
            wait_for(lambda: not state(driver, cls)[1] and not state(observer, cls)[2], f"{role} exits {cls}")
        print(f"{cls}: host and guest enter, move and release the same chassis", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host", type=Path)
    parser.add_argument("guest", type=Path)
    parser.add_argument("classes", nargs="*")
    args = parser.parse_args()
    verify(args.host, args.guest, args.classes or [
        "BP_HydroTruck_MK2_C", "BP_HydroQuad_C", "BP_HydroRoller_C",
        "BP_HydroMole_C", "BP_HydroProspector_C", "BP_HydroCropper_C",
        "BP_HydroHauler_C", "BP_HydroBike_C", "BP_HydroTruck_Lava_C", "BP_HydroThaw_C",
    ])
