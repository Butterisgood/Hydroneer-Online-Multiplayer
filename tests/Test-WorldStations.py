"""Run the native Icehelm drill and store checkout checks in a fresh creative pair."""
import argparse
import runpy
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent


def wait(label, condition, seconds=12):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = condition()
        if result:
            return result
        time.sleep(0.12)
    raise AssertionError(label)


def verify(pids):
    host, guest = runpy.run_path(str(HERE / "Test-NpcPaths.py"))["managed_profiles"](pids)
    native_request = runpy.run_path(str(HERE / "Test-Casting.py"))["request"]

    def request(folder, name):
        return native_request(folder, name, "item")

    def state(folder, cls):
        try:
            rows = (folder / "item-state.txt").read_text().splitlines()
        except (FileNotFoundError, PermissionError):
            return {}
        return {parts[0]:parts for row in rows if len(parts := row.split()) > 9 and parts[1] == cls}

    def drills(folder):
        return state(folder, "BP_DrillT1_C").keys()

    price = int(request(guest, "shopstock"))
    wait("Host did not see the guest carry the unpaid pipe",
        lambda: any(row[2] in ("B", "P2") for row in state(host, "BP_PipeStraightT1_C").values()))
    request(guest, "shopcounter")
    wait("The unpaid pipe did not reach the native host basket", lambda: request(host, "shopstatus") == str(price))
    coins = set(state(host, "BP_Coin_C"))
    request(host, "shopfund")
    request(guest, "shopcheckout")

    def change(folder):
        return {id for id,row in state(folder, "BP_Coin_C").items() if id not in coins and row[9] == f"N{100-price}"}

    remainder = wait("Host did not issue the correct change", lambda: change(host))
    assert len(remainder) == 1, remainder
    wait("Guest did not see the shared change ID", lambda: change(guest) == remainder)
    assert request(host, "shopstatus") == request(guest, "shopstatus") == "-"
    print(f"Guest paid {price} from 100. Both games saw one stack of {100-price} in change.", flush=True)

    for role, caster in (("guest", guest), ("host", host)):
        request(caster, "forgeapproach")
        assert request(host, "forgeprepare").startswith("true "), "Native forge was unready"
        before = set(drills(host))
        request(caster, "forgeclick")
        product = wait("Host did not publish a new forge drill", lambda: drills(host) - before)
        assert len(product) == 1, product
        wait("Guest did not see the shared drill ID", lambda: product <= drills(guest))
        print(f"Native {role} forge click created shared drill {next(iter(product))}.", flush=True)

    print(f"Guest picked up {request(guest, 'forgepickup')}.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    args = parser.parse_args()
    verify((args.host_pid, args.guest_pid))
