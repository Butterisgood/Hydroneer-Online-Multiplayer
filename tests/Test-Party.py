"""Compare real on-foot avatars and an additional guest's item ownership across a local party."""
import argparse
import math
import runpy
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def verify(folders):
    request = runpy.run_path(str(Path(__file__).with_name("Test-Casting.py")))["request"]
    host, last = folders[0], folders[-1]
    with ThreadPoolExecutor(len(folders)) as pool:
        def observe():
            return list(pool.map(lambda f: request(f, "partystatus"), folders))

        def wait_for(label, check):
            deadline = time.monotonic() + 20
            while True:
                try:
                    states = observe()
                    if check(states):
                        return states
                except (FileNotFoundError, PermissionError):
                    pass
                if time.monotonic() > deadline:
                    raise AssertionError(f"{label}: {states}")
                time.sleep(0.12)

        def positions_match(rows):
            point = lambda s: tuple(map(float,s.split(",")))
            positions = [point(row["position"]) for row in rows]
            if any(math.dist(a,b)<60 for i,a in enumerate(positions) for b in positions[i+1:]):
                return False
            for i,row in enumerate(rows):
                others = [point(x) for x in row["avatars"].split()]
                if len(others) != len(rows)-1:
                    return False
                for j,p in enumerate(positions):
                    if i != j and not any(math.dist(p,other) < 35 for other in others):
                        return False
            return True

        expected = "2 3" if len(folders)==3 else "3"
        wait_for("Expected active peer IDs " + expected, lambda _: (host/"peers.txt").read_text()==expected)
        if len(folders)==3:
            list(pool.map(request, folders, ("partyone","partytwo","partythree")))
        wait_for("Native remote avatars match live local players",positions_match)
        request(last,"partystep" if len(folders)==3 else "partyreturn")
        states=wait_for("Remaining avatars follow the third player",positions_match)
        print(f"All {len(folders)} games saw the other players at {[r['position'] for r in states]}.", flush=True)
        if len(folders)==2:
            return
        def item_input(action):
            draft = last / "party-qa.writing"
            draft.write_text(action)
            draft.rename(last/"item-test.request")
        item_input("pickup")
        def entity(folder, field, value):
            for line in (folder/"entities.txt").read_text().splitlines():
                bits=line.split()
                if len(bits)==3 and bits[field]==value:
                    return bits
        def held(rows):
            item=entity(last,1,rows[-1]["held"]) if rows[-1]["held"]!="-" else None
            return item and all((ent:=entity(f,0,item[0])) and ent[2]!="-" for f in folders)
        states=wait_for("Third guest picked up a shared shovel",held)
        identity=entity(last,1,states[-1]["held"])[0]
        item_input("drop")
        wait_for("Third guest dropped the same shovel",lambda rows: rows[-1]["held"]=="-"
                 and all((ent:=entity(f,0,identity)) and ent[2]=="-" for f in folders))
        print(f"All three games agreed on pickup and drop of shovel {identity}.",flush=True)


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folders", type=Path, nargs="+")
    args=parser.parse_args()
    if len(args.folders) not in (2,3):
        parser.error("Supply host, first guest, third guest or the two surviving games")
    verify(args.folders)
