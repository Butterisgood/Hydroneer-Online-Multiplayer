"""Exercise the native smelter and crucible inputs in a disposable CastQA creative pair."""
import argparse
import json
import runpy
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def request(folder, command, channel="machine"):
    ticket = uuid.uuid4().hex
    draft = folder / f"{ticket}.writing"
    text_reply = channel in ("npcpose", "item")
    suffix = "txt" if text_reply else "json"
    reply = folder / f"{channel}-{ticket}.{suffix}"
    deadline = time.monotonic() + 12
    try:
        draft.write_text(f"{channel} {ticket} {command}", encoding="ascii")
        while True:
            try:
                draft.rename(folder / "check.request")
                break
            except (FileExistsError, PermissionError):
                if time.monotonic() >= deadline:
                    raise TimeoutError(f"Busy inbox for {folder.name}")
                time.sleep(0.05)
        while time.monotonic() < deadline:
            try:
                data = reply.read_text()
                if text_reply:
                    if data.lower().startswith("error "):
                        raise RuntimeError(f"{folder.name} {command}: {data}")
                    return data
                result = json.loads(data)
                if "error" in result:
                    raise RuntimeError(f"{folder.name} {command}: {result['error']}")
                return result
            except (FileNotFoundError, PermissionError):
                time.sleep(0.05)
        raise TimeoutError(f"No {command} response from {folder.name}")
    finally:
        draft.unlink(missing_ok=True)
        reply.unlink(missing_ok=True)


def verify(host_pid, guest_pid):
    helpers = runpy.run_path(str(Path(__file__).with_name("Test-NpcPaths.py")))
    folders = helpers["managed_profiles"]((host_pid, guest_pid))
    slots = [(folder / "load-status.txt").read_text().strip() for folder in folders]
    if slots[0] != slots[1] or not slots[0].startswith("Ready CastQA") or any(
            (folder / "world-mode.txt").read_text().strip() != "creative" for folder in folders):
        raise RuntimeError(f"Expected matching disposable CastQA creative saves. Got {slots}.")
    host, guest = folders
    with ThreadPoolExecutor(2) as pool:
        def pair(command):
            return list(pool.map(lambda folder: request(folder, command), folders))

        def expect(label, predicate):
            deadline = time.monotonic() + 30
            while True:
                observed = pair("caststatus")
                if predicate(*observed):
                    print(f"{label}: {observed[0]['outputs'] or 'no bars'}", flush=True)
                    return observed
                if time.monotonic() >= deadline:
                    raise AssertionError(f"{label}. Host and guest last reported {observed}")
                time.sleep(0.2)

        def matches(a, b, weights):
            if a["outputs"] != b["outputs"] or a["bars"] != b["bars"] or a["bars"] != len(weights):
                return False
            bars = [entry.split("/") for entry in a["outputs"].split()]
            ids = {int(net_id) for net_id, _, _ in bars}
            return (0 not in ids and len(ids) == len(weights)
                    and all(cls == "BP_BarGold_C" for _, cls, _ in bars)
                    and sorted(float(w) for _, _, w in bars) == sorted(weights))

        def release_guest_tool():
            request(guest, "castfaceaway")
            time.sleep(0.6)
            request(guest, "castempty")

        request(host, "castsetup")
        pair("castnear")
        expect("Three matching fixtures", lambda a, b: all(
            a[k] > 0 and a[k] == b[k] for k in ("fixed", "pot", "mould"))
            and a["placed"] and b["placed"] and matches(a, b, []))

        def check_pour(label, actor, field, value, weights, must_hold=False, use_controller=False):
            target = "pot" if must_hold else "fixed"
            expect(f"{label} charge", lambda a, b: a[field] == b[field] == value
                   and a[target + "Type"] == b[target + "Type"] == 1
                   and (not must_hold or b["holding"] and a["potOwner"] == b["potOwner"] == "B"))
            if use_controller:
                request(actor, "castaim")
                expect(label + " crosshair acquired", lambda a, b: (a if actor == host else b)["aimAtSmelter"])
            click = "castpress" if use_controller else "cast" + target
            immediate = request(actor, click)
            if actor == guest and immediate["bars"] != len(weights) - 1:
                raise AssertionError(f"Guest click created a local output before host delivery: {immediate}")
            def finished(a, b):
                return (a[field] == b[field] == 0 and a[target + "Type"] == b[target + "Type"] == 0
                        and matches(a, b, weights))
            expect(label, finished)
            # A further native click after the charge is empty must not mint a second bar.
            request(actor, click)
            time.sleep(1.8)
            expect(label + " repeat", finished)

        request(host, "castchargefixed")
        check_pour("Guest smelter", guest, "fixedWeight", 7.25, [7.25], use_controller=True)
        stale = request(guest, "caststale")
        if stale["bars"] != 1:
            raise AssertionError(f"Stale guest charge created an unauthorized bar: {stale}")
        expect("Stale guest charge reconciled", lambda a, b: a["fixedWeight"] == b["fixedWeight"] == 0
               and a["fixedType"] == b["fixedType"] == 0 and matches(a, b, [7.25]))
        request(guest, "castpickbar")
        expect("Guest picked up the shared bar", lambda a, b: a["firstBarOwner"] == b["firstBarOwner"] == "B"
               and b["holdingBar"] and matches(a, b, [7.25]))
        request(guest, "castdropbar")
        expect("Guest dropped the shared bar", lambda a, b: a["firstBarOwner"] == b["firstBarOwner"] == "-"
               and not b["holdingBar"] and matches(a, b, [7.25]))
        request(host, "castrefillfixed")
        check_pour("Host smelter", host, "fixedWeight", 11.5, [7.25, 11.5])
        request(host, "castchargepot")
        expect("Crucible charge", lambda a, b: a["potWeight"] == b["potWeight"] == 13.75)
        request(guest, "castpickup")
        check_pour("Guest crucible into mould", guest, "potWeight", 13.75, [7.25, 11.5, 13.75], must_hold=True)
        release_guest_tool()
        request(host, "casttools")
        expect("Saw available", lambda a, b: a["saw"] > 0 and a["saw"] == b["saw"] and not b["holding"])
        request(guest, "castpicksaw")
        expect("Saw held by guest", lambda a, b: a["sawOwner"] == b["sawOwner"] == "B")
        first = request(guest, "castsplit")
        if first["bars"] != 3:
            raise AssertionError(f"Guest saw produced a local split: {first}")
        expect("Guest split one shared bar", lambda a, b: matches(a, b, [7.25, 11.5, 6.875, 6.875]))
        release_guest_tool()
        request(host, "castwheelrig")
        expect("Grinding wheel and raw emerald available", lambda a, b: a["wheel"] == b["wheel"] > 0
               and a["raw"] == b["raw"] > 0 and a["rawWeight"] == b["rawWeight"] == 19.25)
        request(guest, "castpickgem")
        expect("Uncut emerald held by guest", lambda a, b: a["rawOwner"] == b["rawOwner"] == "B")
        first = request(guest, "castgrind")
        if first["emeraldWeight"] >= 0:
            raise AssertionError(f"Guest grinding wheel created a local gem: {first}")
        final = expect("Shared polished emerald delivered", lambda a, b: a["rawWeight"] == b["rawWeight"] == -1
                       and a["emerald"] == b["emerald"] > 0 and a["emeraldWeight"] == b["emeraldWeight"] == 19.25
                       and a["emeraldOwner"] == b["emeraldOwner"] == "B" and b["holdingEmerald"])
        print(f"Emerald ID {final[0]['emerald']}, weight 19.25, held by guest on both seats.", flush=True)
        release_guest_tool()
        request(host, "castruby")
        expect("Second raw gem available", lambda a, b: a["rawruby"] == b["rawruby"] > 0 and b["emptyHand"])
        request(guest, "castpickruby")
        expect("Uncut ruby held by guest", lambda a, b: a["rawrubyOwner"] == b["rawrubyOwner"] == "B")
        # Let the native pickup lerp finish and point the release into open space.
        request(guest, "castfaceaway")
        time.sleep(1)
        request(guest, "castgrinddrop")
        # Dropping before the host processes the request can win the race.
        # Either outcome must conserve the one resource and leave it in-world.
        def released(a, b):
            if not b["emptyHand"]:
                return False
            for present, absent in (("ruby", "rawruby"), ("rawruby", "ruby")):
                if (a[present] == b[present] > 0 and a[present + "Weight"] == b[present + "Weight"] == 4.25
                        and a[absent + "Weight"] == b[absent + "Weight"] == -1
                        and a[present + "Owner"] == b[present + "Owner"] == "-"):
                    return True
            return False
        time.sleep(2)
        state = expect("Released gem stayed out of the guest's hand", released)[0]
        print(f"Released ruby raw ID {state['rawruby']}, polished ID {state['ruby']}.", flush=True)
        request(host, "castrefillpot")
        request(host, "castmovemould")
        expect("Downward pour charge", lambda a, b: a["potWeight"] == b["potWeight"] == 3.25)
        request(guest, "castpickup")
        expect("Charged crucible held again", lambda a, b: a["potOwner"] == b["potOwner"] == "B")
        request(guest, "castfaceaway")
        time.sleep(1)
        request(guest, "castalign")
        expect("Crucible above mould with crosshair elsewhere", lambda a, b: b["potOffset"] < 8
               and 15 < b["potAbove"] < 190 and not b["aimAtMould"])
        trace = request(guest, "casttrace")
        if not trace["traceHit"] or not trace.get("traceActor", "").startswith("BP_Mould_C_"):
            raise AssertionError(f"Actual downward trace missed the empty mould: {trace}")
        first = request(guest, "castfallback")
        if first["bars"] != 4:
            raise AssertionError(f"Guest created a local bar during a downward pour: {first}")
        expect("Native downward pour", lambda a, b: a["potWeight"] == b["potWeight"] == 0
               and matches(a, b, [7.25, 11.5, 6.875, 6.875, 3.25]))
        release_guest_tool()
        request(host, "castsapphire")
        expect("Raw sapphire available", lambda a, b: a["rawsapphire"] == b["rawsapphire"] > 0)
        request(guest, "castpicksapphire")
        expect("Guest holding raw sapphire", lambda a, b: a["rawsapphireOwner"] == b["rawsapphireOwner"] == "B")
        request(guest, "castgrindblocked")
        final = expect("Obstructed release replaced the still-held raw gem", lambda a, b:
                       a["rawsapphireWeight"] == b["rawsapphireWeight"] == -1 and a["sapphire"] == b["sapphire"] > 0
                       and a["sapphireWeight"] == b["sapphireWeight"] == 8.5
                       and a["sapphireOwner"] == b["sapphireOwner"] == "B" and b["sapphireInHand"])[0]
        print(f"Refused drop preserved handoff of sapphire ID {final['sapphire']}.", flush=True)
        request(guest, "castnear")
        release_guest_tool()
        request(host, "feedsetup")
        deadline=time.monotonic()+15
        while not all(s["ore"] for s in pair("feedstatus")):
            if time.monotonic()>=deadline:
                raise AssertionError("Guest did not receive the 4.625-unit gold ore")
            time.sleep(0.2)
        request(guest, "feedpickup")
        time.sleep(0.75)
        request(guest, "feedrelease")
        expect("Guest's physical ore passed through the smelter intake",
               lambda a,b: a["fixedWeight"]==b["fixedWeight"]==4.625)
        assert all(not s["ore"] for s in pair("feedstatus"))
        request(guest, "castfixed")
        def has_ingot(a,b):
            entries=[row.split("/") for row in a["outputs"].split()]
            matching=[row for row in entries if row[1]=="BP_BarGold_C" and float(row[2])==4.625]
            return (a["fixedWeight"]==b["fixedWeight"]==0 and a["outputs"]==b["outputs"]
                    and len(matching)==1 and int(matching[0][0])>0)
        expect("One shared bar from the guest's ore",has_ingot)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host_pid", type=int)
    parser.add_argument("guest_pid", type=int)
    args = parser.parse_args()
    verify(args.host_pid, args.guest_pid)
