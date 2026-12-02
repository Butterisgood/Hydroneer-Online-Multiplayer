"""Verify a guest hammers a hot iron bar and a ruby into one shared ring."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import runpy
import time


def verify(host_pid, guest_pid):
    root = Path(__file__).parent
    profiles = runpy.run_path(str(root / "Test-NpcPaths.py"))["managed_profiles"]
    request = runpy.run_path(str(root / "Test-Casting.py"))["request"]
    host, guest = profiles((host_pid, guest_pid))
    slots = [(p / "load-status.txt").read_text().strip() for p in (host, guest)]
    if slots[0] != slots[1] or not slots[0].startswith("Ready CastQA"):
        raise RuntimeError(f"Expected matching disposable CastQA saves, got {slots}")
    with ThreadPoolExecutor(2) as pool:
        def both(op):
            return list(pool.map(lambda p: request(p, op), (host, guest)))

        def expect(label, test):
            deadline = time.monotonic() + 22
            while True:
                a, b = both("anvilstatus")
                if test(a, b):
                    print(label, a, b, flush=True)
                    return
                if time.monotonic() >= deadline:
                    raise AssertionError(f"{label}: {a} {b}")
                time.sleep(0.2)

        request(host, "anvilsetup")
        both("anvilnear")
        expect("Station placed on both seats", lambda a, b: a["placed"] and b["placed"] and a["recipe"] == b["recipe"] == 3)
        request(guest, "anvilnext")
        expect("Guest selected ring on both seats", lambda a, b: a["recipe"] == b["recipe"] == 4)
        request(host, "anvilsupply")
        expect("Hot bar and ruby supplied", lambda a, b: a["slots"].startswith("BP_BarIron_C BP_GemRuby_C")
               and a["iron"] == b["iron"] == 8.5 and a["ruby"] == b["ruby"] == 2.25)
        request(guest, "anvilpick")
        expect("Guest picked up the hammer", lambda a, b: b["held"])
        first = request(guest, "anvilhammer")
        assert first["rings"] == 0, f"Guest created a local ring: {first}"

        def finished(a, b):
            return (a["rings"] == b["rings"] == 1 and a["id"] == b["id"] > 0
                    and a["iron"] == a["ruby"] == b["iron"] == b["ruby"] == -1
                    and a["composition"] == b["composition"] == "BP_BarIron_C:8.5,BP_GemRuby_C:2.25"
                    and a["materials"] == b["materials"] and "M_Crafted_Ring_Iron" in b["materials"]
                    and a["mesh"] == b["mesh"] and b["mesh"])

        expect("One shared ring with matching recipe and appearance", finished)
        request(guest, "anvilhammer")
        time.sleep(1.6)
        expect("Repeat cannot duplicate ring", finished)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    args = parser.parse_args()
    verify(args.host_pid, args.guest_pid)
