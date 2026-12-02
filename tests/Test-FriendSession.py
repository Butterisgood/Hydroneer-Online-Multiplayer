"""Check stock-save handoff and both real loopback endpoints using disposable game mailboxes."""
import argparse
import json
import os
import runpy
import socket
import subprocess
import sys
import tempfile
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def test_session(managed):
    tests = Path(__file__).resolve().parent
    helper = runpy.run_path(str(tests.parent / "network" / "FriendSession.py"))
    test = runpy.run_path(str(tests / "Test-DirectPeer.py"))
    with tempfile.TemporaryDirectory(prefix="Hydro-FriendSession-") as tmp:
        root = Path(tmp)
        os.environ["LOCALAPPDATA"] = str(root)
        os.environ["HYDRONEER_FRIEND_STOCK"] = "0" if managed else "1"
        os.environ["HYDRONEER_MENU_TEST"] = "1"
        host_profile = root/"HydroMultiplayer"/"Clients"/"A"/"Profile" if managed else root/"Mining"
        world = host_profile/"Saved"/"SaveGames"/"Érablière 田 01"
        world.mkdir(parents=True)
        for file in ("Level.sav","Player.sav","SaveData.sav","private-log.txt"):
            (world/file).write_text(file)
        processes = [subprocess.Popen([sys.executable, "-c", "import time;time.sleep(90)"],
                                      creationflags=subprocess.CREATE_NO_WINDOW) for _ in range(2)]
        try:
            folders = [test["game"](root, proc, seat) for proc, seat in zip(processes,"AB")]
            for folder in folders:
                for name in ("seat.txt","load-status.txt","world-mode.txt"):
                    (folder/name).unlink()
            # A cancelled stock menu can create a second mailbox for the same PID.
            stale=folders[0].parent/"cancelled-session"
            stale.mkdir()
            (stale/"process.txt").write_bytes((folders[0]/"process.txt").read_bytes())
            if managed:
                # Cancelling the network chooser leaves the previous seed in this mailbox.
                previous = folders[0]/"friend-seed"
                previous.mkdir()
                (previous/"Level.sav").write_bytes(b"previous selection")
            with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as sock:
                sock.bind(("127.0.0.1",0))
                port=sock.getsockname()[1]
            share = folders[0] / "friend-share.txt"
            os.environ["HYDRONEER_MENU_TEST_PORT"] = str(port)
            choices = [dict(bind="127.0.0.1", port=port), {}]
            with ThreadPoolExecutor(2) as workers:
                active = []
                try:
                    for idx, role in enumerate(("host","join")):
                        folder = folders[idx]
                        os.environ["HYDRONEER_DIAGNOSTICS_DIR"]=str(folder)
                        if idx == 1:
                            code = share.read_text(encoding="utf-8")
                            assert code.startswith("HYDRO1-")
                            choices[1] = dict(invite=code, name="Test Farm")
                            if managed:
                                (folder / "friend-ui-invite.txt").write_text(code)
                        choice = root/(role+".json")
                        choice.write_text(json.dumps(choices[idx]))
                        args = argparse.Namespace(choice=None if managed else choice,role=role)
                        class Alive:
                            @staticmethod
                            def alive(proc=processes[idx]):
                                return proc.poll() is None
                        task=workers.submit(helper["session"],args,folder,Alive(),processes[idx].pid)
                        active.append(task)
                        if idx==0:
                            helper["publish"](folder/"friend-options.txt","clear-resources" if managed else "keep-resources")
                            if managed:
                                helper["publish"](folder/"friend-ui-host.txt","lan")
                            helper["publish"](folder/"friend-world.txt",world.name)
                        def loaded():
                            if task.done():
                                task.result()
                                raise AssertionError("Endpoint exited before load")
                            return (folder/"friend-load.txt").read_text(encoding="utf-8")
                        test["wait"](loaded)
                        seat,slot=loaded().split(" ",1)
                        assert seat=="AB"[idx]
                        if idx==0:
                            assert slot==world.name and not list(world.parent.glob("FriendHost_*"))
                            # The host's autosave can change before the relay starts.
                            (world/"Level.sav").write_bytes(b"fresh local host progress")
                        else:
                            guest_root=folder/"Profile"/"Saved"/"SaveGames" if managed else world.parent
                            staged=guest_root/slot
                            assert slot.startswith("FriendGuest_" if managed else "FriendGuest_Test Farm_")
                            assert (staged / "Level.sav").read_bytes() == b"Level.sav"
                            assert (staged / "Player.sav").read_bytes() == b"Player.sav"
                            assert not (staged / "private-log.txt").exists()
                            stats = json.loads((folder / "friend-download.json").read_bytes())
                            assert stats["network_bytes"] > 0
                            assert (folder/"friend-mode.txt").read_text()=="creative"
                            assert (folder/"friend-options.txt").read_text()==("clear-resources" if managed else "keep-resources")
                        (folder/"world-mode.txt").write_text("creative")
                        (folder/"load-status.txt").write_text("Ready "+slot,encoding="utf-8")
                        if idx==0:
                            test["wait"](share.exists)
                    def arranged():
                        for task in active:
                            if task.done():
                                task.result()
                                raise AssertionError("Endpoint exited before arrangement")
                        return all((f/"arrange.request").is_file() for f in folders)
                    test["wait"](arranged)
                    for i,f in enumerate(folders):
                        (f/"pose.txt").write_text(f"1 0.00 0.00 0.00 0.00 {'AB'[i]} idle 0.00 0.00 0.00")
                    test["wait"](lambda: all((f/"friend-status.txt").read_text().startswith("CONNECTED") for f in folders))
                    (folders[1]/"disconnected.txt").write_text("leave")
                    for task in active:
                        task.result(timeout=20)
                finally:
                    for proc in processes:
                        if proc.poll() is None:
                            proc.terminate()
        finally:
            for proc in processes:
                if proc.poll() is None:
                    proc.terminate()
                proc.wait(timeout=5)
        assert (world/"Level.sav").read_bytes()==b"fresh local host progress"
        assert not (folders[0]/"friend-seed").exists()
        assert not (folders[0]/"friend-share.txt").exists()
        print(f"Passed {'managed' if managed else 'stock'} Continue slot, stable seed across host autosave, direct download, isolated guest, QUIC and clean leave.")


if __name__=="__main__":
    for managed_profile in (False, True):
        test_session(managed_profile)
