"""Release replicated dirt from the guest into a powered iron harvester on a test save."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import runpy
import time


def verify(host_pid, guest_pid):
    here = Path(__file__).parent
    host, guest = runpy.run_path(str(here / "Test-NpcPaths.py"))["managed_profiles"]((host_pid, guest_pid))
    request = runpy.run_path(str(here / "Test-Casting.py"))["request"]

    def registry(folder):
        try:
            rows = (folder / "entities.txt").read_text().splitlines()
        except (FileNotFoundError, PermissionError):
            return {}
        return {row[1]: row[0] for line in rows if len(row := line.split()) == 3}

    def identities(items, state):
        return {items[name] for name in state["products"].split(",") if name in items}

    with ThreadPoolExecutor(2) as pool:
        def expect(label, predicate):
            end = time.monotonic() + 20
            while True:
                a, b = tuple(pool.map(lambda f: request(f, "ironstatus"), (host, guest)))
                if predicate(a, b):
                    return a, b
                if time.monotonic() > end:
                    raise AssertionError(f"{label}: host={a}, guest={b}")
                time.sleep(0.1)

        for folder in (host, guest):
            request(folder, "ironclear")
        request(host, "ironsetup")
        try:
            first_a, first_b = expect("powered harvester and shared dirt", lambda a, b: b.get("found") and a["dirt"] and b["dirt"]
                                      and a["overlap"] and not b["overlap"] and a["spinning"] and b["spinning"])
            expect("host and guest drum meshes rotate", lambda a, b:
                   abs(a["drumRoll"] - first_a["drumRoll"]) > 0.1 and abs(b["drumRoll"] - first_b["drumRoll"]) > 0.1)
            request(guest, "ironpickup")

            def owned(a, b):
                try:
                    rows = (host / "entities.txt").read_text().splitlines()
                except (FileNotFoundError, PermissionError):
                    return False
                return b["holding"] and any(line.split()[1:] == [a["chunk"], "B"] for line in rows)

            a, b = expect("host accepted guest pickup", owned)
            input_id = registry(host).get(a["chunk"])
            assert input_id and input_id == registry(guest).get(b["chunk"]), "Input ID mismatch before release"
            request(guest, "ironrelease")

            def harvested(a, b):
                if a["dirt"] or b["dirt"] or not a["count"] or a["count"] != b["count"]:
                    return False
                host_items, guest_items = registry(host), registry(guest)
                outputs = identities(host_items, a)
                return (input_id not in host_items.values() and input_id not in guest_items.values()
                        and len(outputs) == a["count"] and outputs == identities(guest_items, b))

            a, b = expect("one consumed input and matching replicated outputs", harvested)
            request(host, "ironstop")
            expect("host stop reaches guest motor", lambda a, b: not a["spinning"] and not b["spinning"])
            print(f"PASS: input ID {input_id} consumed on both clients; shared output IDs {sorted(identities(registry(host), a))}")
        finally:
            for folder in (host, guest):
                request(folder, "ironclear")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    args = parser.parse_args()
    verify(args.host_pid, args.guest_pid)
