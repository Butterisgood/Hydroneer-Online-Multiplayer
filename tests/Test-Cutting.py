"""Verify guest knife and chisel production on a connected disposable CastQA pair."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import runpy
import time


def verify(host_pid, guest_pid):
    here = Path(__file__).parent
    host, guest = runpy.run_path(str(here / "Test-NpcPaths.py"))["managed_profiles"]((host_pid, guest_pid))
    slots = [(p / "load-status.txt").read_text().strip() for p in (host, guest)]
    if slots[0] != slots[1] or not slots[0].startswith("Ready CastQA"):
        raise ValueError(f"Expected a disposable CastQA pair. Found {slots}")
    request = runpy.run_path(str(here / "Test-Casting.py"))["request"]
    with ThreadPoolExecutor(2) as pool:
        def pair(command):
            return list(pool.map(lambda p: request(p, command), (host, guest)))

        def expect(label, predicate):
            deadline = time.monotonic() + 20
            while True:
                a, b = pair("cutqastatus")
                if predicate(a, b):
                    print(f"{label}: {a}", flush=True)
                    return
                if time.monotonic() > deadline:
                    raise AssertionError(f"{label}: {a} | {b}")
                time.sleep(.2)

        def matches(a, b, kind, weights, owner="-"):
            if a[kind] != b[kind]:
                return False
            rows = [r.split("/") for r in a[kind].split()]
            return (sorted(float(r[2]) for r in rows) == weights and all(int(r[0]) and r[1] == owner for r in rows)
                    and len({r[0] for r in rows}) == len(rows))

        request(guest, "cutqadrop")
        request(host, "cutqasetup")
        pair("cutqanear")
        expect("Fixture items identified", lambda a, b: matches(a, b, "corn", [8.5])
               and matches(a, b, "gem", [12.75]) and matches(a, b, "knife", [0]) and matches(a, b, "tool", [0]))
        request(guest, "cutqaknife")
        expect("Knife held", lambda a, b: matches(a, b, "knife", [0], "B"))
        now = request(guest, "cutqacorn")
        assert not now["cut"] and now["corn"], now
        expect("Whole corn replaced by cut corn", lambda a, b: matches(a, b, "cut", [8.5]) and matches(a, b, "corn", []))
        time.sleep(.8)  # Native knife cooldown.
        request(guest, "cutqaveg")
        expect("Cut corn split into two matching stacks", lambda a, b: matches(a, b, "cut", [4.25, 4.25]))
        request(host, "cutqaseedsetup")
        expect("Nine carrot seeds", lambda a, b: matches(a, b, "seed", [9]))
        request(guest, "cutqaseed")
        expect("Odd seed stack split", lambda a, b: matches(a, b, "seed", [4, 5]))
        time.sleep(.8)  # Wait until native use animation permits a drop.
        request(guest, "cutqadrop")
        expect("Knife dropped", lambda a, b: matches(a, b, "knife", [0]) and b["hand"] == "-")
        request(guest, "cutqachisel")
        expect("Chisel held", lambda a, b: matches(a, b, "tool", [0], "B"))
        request(guest, "cutqagem")
        expect("Sapphire split into two matching gems", lambda a, b: matches(a, b, "gem", [6.375, 6.375]))
        request(guest, "cutqadrop")
        expect("Chisel dropped", lambda a, b: matches(a, b, "tool", [0]) and b["hand"] == "-")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    args = parser.parse_args()
    verify(args.host_pid, args.guest_pid)
