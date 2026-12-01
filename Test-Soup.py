"""Cook vegetables on the host, then serve the shared pot on the guest."""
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
    if slots[0] != slots[1] or not slots[0].startswith("Ready CastQASoup"):
        raise RuntimeError(f"Expected matching disposable soup saves, got {slots}")
    with ThreadPoolExecutor(2) as pool:
        def both(op):
            return list(pool.map(lambda p: request(p, op), (host, guest)))

        def expect(label, test):
            deadline = time.monotonic() + 22
            while True:
                a, b = both("soupstatus")
                if test(a, b):
                    print(label, a, b, flush=True)
                    return a, b
                if time.monotonic() >= deadline:
                    raise AssertionError(f"{label}: {a} {b}")
                time.sleep(0.2)

        request(host, "soupsetup")
        both("soupnear")
        a, _ = expect("Cooked soup reached both seats", lambda a, b: a["water"] and b["water"]
                      and a["potRecipe"] == b["potRecipe"] and a["qty"] == b["qty"] == 2
                      and set(a["potRecipe"].split(",")) == {"BP_CutCarrot_C:4.5", "BP_CutCorn_C:2.25"}
                      and a["empties"] == b["empties"] == 1)
        recipe = a["potRecipe"]
        request(guest, "souppick")
        expect("Guest carries charged pot", lambda a, b: b["held"] and b["potRecipe"] == recipe and a["owner"] == b["owner"] == "B")
        immediate = request(guest, "soupserve")
        assert immediate["bowls"] == 0 and immediate["empties"] == 1, immediate

        def served(a, b):
            return (a["bowls"] == b["bowls"] == 1 and a["id"] == b["id"] > 0
                    and a["empties"] == b["empties"] == a["qty"] == b["qty"] == 0
                    and not a["water"] and not b["water"] and a["serving"] == b["serving"] == recipe
                    and a["weight"] == b["weight"] == 6.75 and a["broth"] and b["broth"]
                    and a["decor"] == b["decor"] and a["decor"].count(",") == 1)

        expect("Shared bowl, ingredients, and topping visuals", served)
        request(guest, "souprepeat")
        time.sleep(1.2)
        expect("Second click cannot duplicate serving", served)
        request(guest, "soupdrop")
        expect("Guest dropped the empty pot", lambda a, b: served(a, b) and not b["held"] and a["owner"] == b["owner"] == "-")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    args = parser.parse_args()
    verify(args.host_pid, args.guest_pid)
