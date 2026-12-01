"""Measure the actual machine components and character anim instances in the connected test pair."""
import argparse
import math
import runpy
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


HERE = Path(__file__).resolve().parent


def drill(folders):
    request = runpy.run_path(str(HERE / "Test-Casting.py"))["request"]
    host, guest = folders
    with ThreadPoolExecutor(2) as pool:
        def both(command, channel="machine"):
            return list(pool.map(lambda folder: request(folder, command, channel), folders))

        both("mark", "npcpose")
        try:
            both("ramnear")
            request(host, "ramsetup")
            deadline = time.monotonic() + 12
            while not request(guest, "ramstatus").get("found"):
                if time.monotonic() >= deadline:
                    raise AssertionError("The guest did not receive the newly placed iron drill")
                time.sleep(0.1)
            reference = both("ramstatus")
            maximum = [0.0, 0.0]
            for _ in range(3):
                request(host, "ramstroke")
                until = time.monotonic() + 1.25
                while time.monotonic() < until:
                    for i, row in enumerate(both("ramstatus")):
                        if i == 1 and row["drilling"]:
                            raise AssertionError("Guest started a productive drill cycle")
                        distance = math.dist([row[k] for k in "xyz"], [reference[i][k] for k in "xyz"])
                        maximum[i] = max(maximum[i], distance)
                if min(maximum) > 2:
                    break
            print(f"Peak measured ram travel: host {maximum[0]:.1f} cm, guest {maximum[1]:.1f} cm.", flush=True)
            if min(maximum) <= 2:
                raise AssertionError("Host-only drill stroke did not move both meshes")
        finally:
            try:
                request(host, "ramclear")
            finally:
                both("restore", "npcpose")


def belt(folders):
    request = runpy.run_path(str(HERE / "Test-Casting.py"))["request"]
    host, guest = folders
    try:
        request(host, "animplace", "mine")
        for command, expected in (("motor", 0.4), ("motoroff", 0.0)):
            request(host, command, "mine")
            deadline = time.monotonic() + 14
            while True:
                actual = next(row for row in request(host, "inspect", "mine")["belts"] if row.get("fixture") == "belt1")
                identity = actual.get("networkId")
                observed = next((row for row in request(guest, "inspect", "mine")["belts"]
                                 if identity and row.get("networkId") == identity), {})
                if all(abs(row.get("surfaceSpeed", -1) - expected) < 0.001 for row in (actual, observed)):
                    print(f"Belt {identity}: host/guest material speed {expected:.1f}.", flush=True)
                    break
                if time.monotonic() >= deadline:
                    raise AssertionError(f"Guest belt speed did not follow host. Host={actual}, guest={observed}")
                time.sleep(0.20)
    finally:
        request(host, "clear", "mine")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    parser.add_argument("checks", nargs="*", help="players, npc, drill, harvester, belt (default: all)")
    args = parser.parse_args()
    pair = (args.host_pid, args.guest_pid)
    folders = runpy.run_path(str(HERE / "Test-NpcPaths.py"))["managed_profiles"](pair)
    checks = {
        "players": lambda: subprocess.run([sys.executable, "-B", HERE / "Test-PlayerAnimations.py", *folders], check=True),
        "npc": lambda: runpy.run_path(str(HERE / "Test-NpcPoses.py"))["verify"](*pair),
        "drill": lambda: drill(folders),
        "harvester": lambda: runpy.run_path(str(HERE / "Test-IronHarvester.py"))["verify"](*pair),
        "belt": lambda: belt(folders),
    }
    failures = []
    for name in args.checks or checks:
        if name not in checks:
            parser.error("Unknown animation check: " + name)
        try:
            checks[name]()
            print(f"PASS {name}", flush=True)
        except (AssertionError, OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
            print(f"FAIL {name}: {exc}", file=sys.stderr, flush=True)
            failures.append(name)
    return bool(failures)


if __name__ == "__main__":
    sys.exit(main())
