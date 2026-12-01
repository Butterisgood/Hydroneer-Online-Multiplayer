"""Show live traffic and game-thread costs for a managed Hydroneer pair."""
import argparse
import csv
import os
import time
from collections import defaultdict
from pathlib import Path


def client_folder(root, pid):
    matches = []
    for record in root.glob("*/process.txt"):
        try:
            process, born = record.read_text().split()
        except (OSError, ValueError):
            continue
        if process == str(pid):
            matches.append((int(born), record.parent))
    if not matches:
        raise ValueError(f"No playtest profile found for PID {pid}")
    return max(matches)[1]


def recent(path, cutoff):
    try:
        with path.open("rb") as source:
            header = source.readline().decode("ascii").strip().split("\t")
            start = source.tell()
            end = source.seek(0, 2)
            offset = max(start, end - 1024 * 1024)
            source.seek(offset)
            if offset > start:
                source.readline()
            # An active writer can be partway through the final row.
            lines = [line.decode("ascii") for line in source if line.endswith(b"\n")]
    except FileNotFoundError:
        return []
    return [row for row in csv.DictReader(lines, fieldnames=header, delimiter="\t")
            if float(row["utc_epoch"]) >= cutoff]


def report(host, guest, seconds):
    cutoff = time.time() - seconds
    traffic = defaultdict(lambda: [0, 0, 0, 0.0])
    rows = recent(host / "network.tsv", cutoff)
    # Direct endpoints record their own sends. The local relay records both
    # directions together in the host profile.
    if (guest / "network.tsv").is_file():
        rows = [r for r in rows if r["source_seat"] == "A"]
        rows.extend(r for r in recent(guest / "network.tsv", cutoff) if r["source_seat"] == "B")
    for row in rows:
        key = (row["source_seat"], row["destination_seat"], row["channel"])
        counts = traffic[key]
        counts[0] += int(row["payload_bytes"])
        counts[1] += int(row.get("logical_bytes", row["payload_bytes"]))
        counts[2] += int(row["messages"])
        counts[3] += float(row["sample_seconds"])
    print(f"Last {seconds}s    {time.strftime('%H:%M:%S')}")
    if traffic:
        print("Traffic       channel        wire KiB/s    original KiB/s    messages/s")
        for (src, dst, channel), (wire, original, messages, span) in sorted(
                traffic.items(), key=lambda pair: pair[1][0] / max(0.001, pair[1][3]), reverse=True):
            if messages and span > 0:
                print(f"  {src} -> {dst}      {channel:10} {wire/span/1024:11.2f}"
                      f" {original/span/1024:17.2f} {messages/span:13.1f}")
    else:
        print("No recent relay samples.")
    for label, folder in (("Host", host), ("Guest", guest)):
        rows = recent(folder / "network-work.tsv", cutoff)
        if not rows:
            print(f"{label}: no recent game-thread samples.")
            continue
        span = sum(float(r["seconds"]) for r in rows)
        fps = sum(float(r["fps"])*float(r["seconds"]) for r in rows) / span
        rates = {k[:-3]: sum(float(r[k]) for r in rows)/span for k in rows[0]
                 if k.endswith("_ms") and not k.startswith(("item_", "max_"))}
        top = sorted(rates, key=rates.get, reverse=True)[:4]
        peak = max(float(r["max_update_ms"]) for r in rows)
        print(f"{label}: {fps:.1f} FPS, longest mod update {peak:.0f} ms")
        print("  Game thread (ms/s): " + ", ".join(f"{k} {rates[k]:.0f}" for k in top))
        hitches = recent(folder / "hitches.tsv", cutoff)
        if hitches:
            durations = [float(r["engine_frame_ms"]) for r in hitches]
            print(f"  Slow frames: {sum(v > 50 for v in durations)} above 50 ms, "
                  f"{sum(v > 100 for v in durations)} above 100 ms")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    parser.add_argument("--seconds", type=int, choices=range(2, 61), metavar="2..60", default=10)
    parser.add_argument("--watch", action="store_true", help="Print an updated report every two seconds")
    args = parser.parse_args()
    root = Path(os.environ["LOCALAPPDATA"]) / "HydroMultiplayer" / "Clients"
    try:
        host, guest = (client_folder(root, pid) for pid in (args.host_pid, args.guest_pid))
        while True:
            report(host, guest, args.seconds)
            if not args.watch:
                break
            print(flush=True)
            time.sleep(2)
    except KeyboardInterrupt:
        pass
    except (OSError, ValueError) as error:
        parser.exit(1, f"Could not read pair telemetry: {error}\n")
