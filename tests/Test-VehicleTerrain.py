"""Run the native vehicle tools in a disposable pair and compare exact voxel densities."""
import argparse
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def request(folder, operation):
    ticket = uuid.uuid4().hex
    draft = folder / (ticket + ".writing")
    reply = folder / ("vehicleterrain-" + ticket + ".txt")
    sample = reply.with_suffix(".bin")
    try:
        draft.write_text(f"vehicleterrain {ticket} {operation}", encoding="ascii")
        draft.rename(folder / "check.request")
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            try:
                result = reply.read_text()
                if result.startswith("error "):
                    raise RuntimeError(f"{operation}: {result}")
                return (result, sample.read_bytes()) if operation == "sample" else result
            except (FileNotFoundError, PermissionError):
                time.sleep(0.05)
        raise TimeoutError(f"No {operation} response from {folder.name}")
    finally:
        for path in (draft, reply, sample):
            path.unlink(missing_ok=True)


def verify(host, guest, vehicles, driver):
    folders = (host, guest)
    roles = (("guest", guest), ("host", host)) if driver == "both" else ((driver, {"host": host, "guest": guest}[driver]),)
    with ThreadPoolExecutor(2) as pool:
        def pair(operation):
            return tuple(pool.map(lambda folder: request(folder, operation), folders))

        for role, actor in roles:
            for vehicle in vehicles:
                pair("prepare")
                time.sleep(0.7)
                before, other_before = pair("sample")
                if before != other_before:
                    raise AssertionError("The starting voxel samples differ")
                try:
                    request(actor, vehicle)
                    time.sleep(0.65)
                    native = request(actor, "cut")
                    deadline = time.monotonic() + 30
                    while time.monotonic() < deadline:
                        time.sleep(0.45)
                        host_after, guest_after = pair("sample")
                        if host_after == guest_after and host_after != before:
                            raw, original = host_after[1], before[1]
                            changed = sum(raw[i:i+4] != original[i:i+4] for i in range(0, len(raw), 4))
                            print(f"{role} {vehicle}: {changed} changed cells match exactly", flush=True)
                            break
                    else:
                        raise AssertionError(
                            f"{role} {vehicle} did not converge. "
                            f"Host changed: {host_after != before}, guest changed: {guest_after != before}. {native}"
                        )
                finally:
                    request(actor, "dismount")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host", type=Path)
    parser.add_argument("guest", type=Path)
    parser.add_argument("--vehicle", action="append", choices=("roller", "mole", "thaw"))
    parser.add_argument("--driver", choices=("host", "guest", "both"), default="both")
    args = parser.parse_args()
    verify(args.host, args.guest, args.vehicle or ("roller", "mole", "thaw"), args.driver)
