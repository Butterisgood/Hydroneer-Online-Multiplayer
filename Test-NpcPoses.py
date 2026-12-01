"""Check a host patrol's native wait pose and release in a connected, disposable game pair."""
import argparse
import re
import runpy
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def verify(host_pid, guest_pid):
    here = Path(__file__).parent
    folders = runpy.run_path(str(here / "Test-NpcPaths.py"))["managed_profiles"]((host_pid, guest_pid))
    request = runpy.run_path(str(here / "Test-Casting.py"))["request"]

    def probe(folder, command):
        return request(folder, command, channel="npcpose")

    def poses(folder):
        result = {}
        for line in probe(folder, "poses").splitlines():
            fields = dict(re.findall(r"(\w+)=([^\s]+)", line))
            if "id" in fields and "mode" in fields:
                result[fields["id"]] = fields
        return result

    def seated(row):
        return row.get("mode") == "3" and "NPC_Sitting01" in row.get("pose", "")

    with ThreadPoolExecutor(2) as pool:
        def both(command):
            return list(pool.map(lambda folder: probe(folder, command), folders))

        def await_pose(description, predicate):
            deadline = time.monotonic() + 18
            while True:
                states = [rows.get(identity, {}) for rows in pool.map(poses, folders)]
                if all(predicate(row) for row in states):
                    print(f"{identity} {description}: {states}", flush=True)
                    return
                if time.monotonic() >= deadline:
                    raise AssertionError(f"{identity} failed to {description}: {states}")
                time.sleep(0.15)

        initial, other = pool.map(poses, folders)
        for key, host_row in initial.items():
            observed = other.get(key, {})
            if ("NPC_Sitting" in host_row.get("pose", "") and observed.get("mode") == "3"
                    and observed.get("pose") == host_row["pose"]):
                print(f"Natural patrol: {host_row['name']} was already playing {host_row['pose']} on both games.", flush=True)
                break
        # Edgar, Kenneth and Dolores have seated wait nodes on their authored patrols.
        candidates = sorted(initial.items(), key=lambda entry: entry[1].get("name") not in ("Edgar", "Kenneth", "Dolores"))
        available = [key for key, row in candidates if key in other
                     and row.get("pose") == "-" and other[key].get("pose") == "-"]
        if not available:
            raise AssertionError(f"No shared NPC available for the seated patrol test. Host={initial}, guest={other}")
        both("mark")
        changed = False
        try:
            for identity in available:
                try:
                    both("near " + identity)
                    break
                except RuntimeError as exc:
                    if "Could not find a standing spot" not in str(exc):
                        raise
            else:
                raise AssertionError("Could not stand near a shared NPC on both clients")
            await_pose("enter animation range", lambda row: row.get("mode") not in (None, "-1")
                       and row.get("pose") == "-")
            probe(folders[0], "sit " + identity)
            changed = True
            await_pose("sit", seated)
            # A duplicate network snapshot must not prematurely end the waiting pose.
            time.sleep(1)
            await_pose("stay seated", seated)
            probe(folders[0], "unsit " + identity)
            changed = False
            await_pose("leave seated pose", lambda row: row.get("pose") == "-" and row.get("mode") != "-1")
        finally:
            try:
                if changed:
                    probe(folders[0], "unsit " + identity)
            finally:
                both("restore")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    args = parser.parse_args()
    verify(args.host_pid, args.guest_pid)
