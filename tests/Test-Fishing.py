"""Cast and reel from both seats. Read the visible rod mesh and the actual fish on both games."""
import argparse
import math
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import runpy
import time


def verify(pids):
    here = Path(__file__).parent
    folders = runpy.run_path(str(here / "Test-NpcPaths.py"))["managed_profiles"](pids)
    request = runpy.run_path(str(here / "Test-Casting.py"))["request"]
    with ThreadPoolExecutor(2) as pool:
        def both(command):
            return list(pool.map(lambda f: request(f, command), folders))

        def wait(label, condition):
            deadline = time.monotonic() + 12
            while True:
                states = both("fishstatus")
                if condition(states):
                    return states
                if time.monotonic() >= deadline:
                    raise AssertionError(f"{label}: {states}")
                time.sleep(0.12)

        both("fishnear")
        request(folders[0], "fishsetup")
        wait("shared test rod", lambda rows: rows[0]["rod"] == rows[1]["rod"] != "0")
        for caster, seat in enumerate("AB"):
            observer = 1 - caster
            other_seat = "AB"[observer]
            both("fishbaseline")
            request(folders[caster], "fishpickrod")
            wait(f"{seat} has the test rod", lambda rows: rows[caster]["localRod"] and rows[observer]["remoteProp"]
                 and all(row["owner"] == seat for row in rows))

            request(folders[caster], "fishcast")
            wait("rod cast launched", lambda rows: rows[caster].get("cast") and rows[caster].get("line"))
            request(folders[caster], "fishsettle")

            def shared_cast(rows):
                a, b = rows[caster], rows[observer]
                return (a["cast"] and a["ready"] and all(row.get("range", 0) > 240 and row.get("visible") and row.get("line") for row in rows)
                        and math.dist([a[k] for k in "xyz"], [b[k] for k in "xyz"]) < 35)

            visible = wait(f"remote bobber follows seat {seat}'s cast", shared_cast)
            print(f"{seat} cast: bobber distance from rod {visible[caster]['range']:.0f} cm locally, "
                  f"{visible[observer]['range']:.0f} cm remotely.", flush=True)
            request(folders[caster], "fishbite")
            request(folders[caster], "fishreel")

            def shared_fish(rows):
                fish = rows[0]["fish"].split()
                return (len(fish) == 1 and fish[0].split(",")[0] != "0" and rows[0]["fish"] == rows[1]["fish"]
                        and not rows[caster]["cast"] and all(not row.get("visible") and not row.get("line") for row in rows))

            rows = wait("retract and produce exactly one shared catch", shared_fish)
            identity, species, weight, _ = rows[0]["fish"].split(",")
            request(folders[observer], "fishpickcatch")
            wait("observer can collect the other player's fish", lambda rows: rows[observer]["holdingFish"]
                 and all(row["fish"] == f"{identity},{species},{weight},{other_seat}" for row in rows))
            print(f"{seat} catch: fish {identity}, type {species}, weight {weight}; picked up by {other_seat}.", flush=True)
            request(folders[observer], "fishdrop")
            request(folders[caster], "fishdrop")
            wait("rod released", lambda rows: all(row["owner"] == "-" and not row["localRod"]
                                                   and not row["remoteProp"] for row in rows))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    args = parser.parse_args()
    verify((args.host_pid, args.guest_pid))
