"""Check the same native hand-cart cargo through host and guest pickup, travel and drop."""
import math
import runpy
import sys
import time
from pathlib import Path

request = runpy.run_path(str(Path(__file__).with_name("Test-Casting.py")))["request"]


def check(host, guest):
    def run(folder, operation):
        return request(folder, operation, "item")

    def frames():
        values = [run(folder, "cartframe").split() for folder in (host, guest)]
        if any(len(value) != 7 for value in values):
            return None
        return [(value[0], tuple(map(float, value[1:4])), tuple(map(float, value[4:]))) for value in values]

    def wait(description, matches):
        deadline = time.monotonic() + 16
        while True:
            current = frames()
            if current and matches(current):
                return current
            if time.monotonic() >= deadline:
                raise AssertionError(f"{description}: {current}")
            time.sleep(0.18)

    def aligned(current):
        return math.dist(current[0][1], current[1][1]) < 8

    if (host / "invite-panel-test.txt").exists():
        request(host, "close", "pause")
    assert run(host, "cartfixture") == "stored", "The cart fixture is unavailable."
    start = wait("Both clients have the same cart-local cargo offset", aligned)[0][1]
    for index, actor in enumerate((host, guest)):
        observer = 1 - index
        label = "host" if index == 0 else "guest"
        run(actor, "carttake")

        def held(current):
            return current[observer][0] == "proxy" and current[index][0] == "native" and aligned(current)

        before = wait(f"{label} pickup keeps the cargo aligned", held)
        run(actor, "carttravel")
        after = wait(f"{label} cart travels with its load", lambda f: held(f) and
                     all(math.dist(f[i][2], before[i][2]) > 100 for i in range(2)))
        if run(actor, "cartrelease") == "blocked":
            run(actor, "cartclear")
            time.sleep(0.28)
            assert run(actor, "cartrelease") == "dropped", f"{label} native drop blocked"
        final = wait(f"{label} release keeps the original cart-local offset", lambda f:
                     all(state == "native" and math.dist(offset, start) < 8 for state, offset, _ in f))
        print(f"{label}: cargo offsets during movement {after[0][1]}, {after[1][1]}; "
              f"after release {final[0][1]}, {final[1][1]}.", flush=True)


if __name__ == "__main__":
    check(*(Path(folder) for folder in sys.argv[1:]))
