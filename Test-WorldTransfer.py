"""Exercise TLS delivery, interrupted saves and untouched game slots on loopback."""
import hashlib
import argparse
import ctypes
import json
import socket
import os
import sys
import tempfile
import tracemalloc
from ctypes import wintypes
from pathlib import Path
from unittest.mock import patch

from cryptography.hazmat.primitives import serialization
from DirectPeer import ALPN, credentials

sys.path.insert(0, str(Path(__file__).resolve().parent / "FriendPlaytest"))
import WorldTransfer as transfer


def reject(error_type, function, *args, **kwargs):
    try:
        function(*args, **kwargs)
    except error_type:
        return
    raise AssertionError(f"Expected {error_type.__name__}")


def main():
    with tempfile.TemporaryDirectory(prefix="HydroWorldTransfer-") as temporary:
        root = Path(temporary)
        seed = root / "seed"
        seed.mkdir()
        level = hashlib.shake_256(b"frozen level").digest(3 * 1024**2 + 17)
        (seed / "Level.sav").write_bytes(level)
        (seed / "Player.sav").write_bytes(b"starting player")
        (seed / "SaveData.sav").write_bytes(b"starting slot metadata")
        (seed / "local-only.log").write_text("private")
        level_digest = hashlib.sha256(level).hexdigest()
        total = sum((seed/name).stat().st_size for name in transfer.SAVE_FILES)
        game = dict(host="127.0.0.1", port=37951, slot="Au bord du lac", protocol=ALPN,
                    secret="ca"*32, world=level_digest+b"creative".hex(),
                    certificate=credentials()[1].public_bytes(serialization.Encoding.PEM).decode())
        save_root, session, cache = root/"slots", root/"mailbox", root/"cache"
        def join(code, **kwargs):
            return transfer.receive_world(code,save_root,session,cache,slot_label="Canada Farm",**kwargs)
        def serve():
            return transfer.WorldServer(seed,game,game["host"],0,clear_resources=True)
        with serve() as host:
            ip,port,pin,secret = transfer.parse_code(host.code)
            assert "Level" not in host.code and len(host.code)==101 and ip=="127.0.0.1"
            reject(ValueError, join, transfer._code(ip,port,b"x"*32,secret))
            reject(ValueError, join, transfer._code(ip,port,pin,b"z"*32))
            reject(ValueError, join, "https://other.invalid")
            reject(ValueError, transfer.receive_world, host.code,save_root,session,cache,slot_label="../elsewhere")
            # Cancel an actual TLS download after the first 128 KiB have arrived.
            original = transfer._read_part
            received = 0
            def observed(conn, size, cancelled=None):
                nonlocal received
                data = original(conn,size,cancelled)
                if cancelled is not None and size > transfer.MAX_MANIFEST:
                    received += len(data)
                return data
            with patch.object(transfer,"_read_part",observed):
                reject(transfer.TransferCancelled,join,host.code,cancelled=lambda: received >= 128*1024)
            part = cache/"v1"/(level_digest+".part")
            offset = part.stat().st_size
            assert 0 < offset < len(level) and not list(save_root.iterdir())
            progress, stats = [], {}
            slot, mode, peer, clear = join(host.code,progress=lambda a,b:progress.append((a,b)),stats=stats)
            assert stats==dict(network_bytes=total-offset,resumed_bytes=offset,reused_bytes=0), stats
            assert progress[0][0]==offset and progress[-1]==(total,total)
            assert mode=="creative" and clear and json.loads(peer.read_bytes())==game
            assert slot.name.startswith("FriendGuest_Canada Farm_")
            assert set(p.name for p in slot.iterdir())==set(transfer.SAVE_FILES)
            for name in transfer.SAVE_FILES:
                assert (seed/name).read_bytes()==(slot/name).read_bytes()
        # Fresh TLS secret, port and fingerprint; same stable host world and label.
        with serve() as host:
            stats={}
            unchanged,*_=join(host.code,stats=stats)
            assert unchanged==slot and stats==dict(network_bytes=0,resumed_bytes=0,reused_bytes=total),stats
            (slot/"Level.sav").write_bytes(b"local edit")
            fresh,*_=join(host.code)
            assert fresh!=slot and (slot/"Level.sav").read_bytes()==b"local edit"
            assert (fresh/"Level.sav").read_bytes()==level
            # Corruption of a cached final blob is detected before reuse. A broken
            # partial is retried from offset zero and repaired from the host.
            (cache/"v1"/level_digest).write_bytes(b"z"*len(level))
            (cache/"v1"/(level_digest+".part")).write_bytes(b"bad prefix")
            repaired={}
            same,*_=join(host.code,stats=repaired)
            assert same==fresh and (cache/"v1"/level_digest).read_bytes()==level
            assert repaired["network_bytes"]>=len(level) and repaired["resumed_bytes"]==0
            # A dropped connection resumes in the same call, without publishing a partial slot.
            (cache/"v1"/level_digest).unlink()
            dropped = False
            def drop_once(conn,size,cancelled=None):
                nonlocal dropped
                if cancelled is not None and not dropped and size > transfer.MAX_MANIFEST and part.exists() and part.stat().st_size>=65536:
                    dropped=True
                    conn.shutdown(socket.SHUT_RDWR)
                return original(conn,size,cancelled)
            with patch.object(transfer,"_read_part",drop_once):
                resumed={}
                retried,*_=join(host.code,cancelled=lambda:False,stats=resumed)
                assert dropped and retried==fresh and resumed["network_bytes"]==len(level),resumed
        # A normal one-game household PC can adopt an updated host world under
        # the same native slot. Exercise this independently of open developer games.
        with patch.object(transfer,"_other_game_running",return_value=False):
            (seed/"Player.sav").unlink()
            (seed/"SaveData.sav").write_bytes(b"changed slot metadata")
            game["world"]=level_digest+b"normal".hex()
            with transfer.WorldServer(seed,game,"127.0.0.1",0) as host:
                updated={}
                current,mode,_,clear=join(host.code,stats=updated)
                assert current==fresh and mode=="normal" and not clear and not (current/"Player.sav").exists()
                assert updated["network_bytes"]==len(b"changed slot metadata") and updated["reused_bytes"]==len(level)
                assert (slot/"Level.sav").read_bytes()==b"local edit"
            (seed/"SaveData.sav").write_bytes(b"another update")
            with serve() as host:
                # A crash just after Windows moves the completed staging directory
                # into place must finish committing on the next launch.
                recover = transfer._recover_slot
                def crash_before_commit(work,save_root,prefix):
                    if (work/"previous").is_dir():
                        raise RuntimeError("simulated interrupted commit")
                    return recover(work,save_root,prefix)
                with patch.object(transfer,"_recover_slot",crash_before_commit):
                    reject(RuntimeError,join,host.code)
                assert join(host.code)[0]==fresh and (fresh/"SaveData.sav").read_bytes()==b"another update"
            (seed/"SaveData.sav").write_bytes(b"update after player edits")
            (fresh/"SaveData.sav").write_bytes(b"personal progress")
            with serve() as host:
                after_edit=join(host.code)[0]
                assert after_edit!=fresh and (fresh/"SaveData.sav").read_bytes()==b"personal progress"
                # An attached game process retains its lease even when the
                # Python helper exits. Use this test interpreter as a live owner.
                times=[wintypes.FILETIME() for _ in range(4)]
                get_times=ctypes.windll.kernel32.GetProcessTimes
                get_times.argtypes=[wintypes.HANDLE]+[ctypes.POINTER(wintypes.FILETIME)]*4
                assert get_times(wintypes.HANDLE(-1),*(ctypes.byref(t) for t in times))
                birth=times[0].dwHighDateTime<<32 | times[0].dwLowDateTime
                (session/"process.txt").write_text(f"{os.getpid()} {birth}")
                assert join(host.code)[0]==after_edit
            (seed/"SaveData.sav").write_bytes(b"update during another guest game")
            with serve() as host:
                assert join(host.code)[0]!=after_edit
                assert (after_edit/"SaveData.sav").read_bytes()==b"update after player edits"
        print("Passed TLS download, resume, cache repair, changed-world slot reuse, interrupted commit recovery, live game leases and preservation of edited guest saves.")


def large_world():
    """Opt-in because a cold transfer needs space for the seed, cache and game slot."""
    with tempfile.TemporaryDirectory(prefix="HydroLargeWorld-") as temp:
        root = Path(temp)
        seed = root/"seed"
        seed.mkdir()
        count = 513
        block = bytes(range(256)) * 4096
        digest = hashlib.sha256()
        with (seed/"Level.sav").open("xb") as target:
            for _ in range(count):
                target.write(block)
                digest.update(block)
        game = dict(host="127.0.0.1", port=37951, slot="LargeWorld", protocol=ALPN, secret="42"*32,
                    world=digest.hexdigest()+b"normal".hex(),
                    certificate=credentials()[1].public_bytes(serialization.Encoding.PEM).decode())
        tracemalloc.start()
        try:
            with transfer.WorldServer(seed,game,"127.0.0.1",0) as server:
                stats = {}
                args = (server.code,root/"saves",root/"session",root/"cache")
                slot,_,_,_ = transfer.receive_world(*args,stats=stats)
                assert stats["network_bytes"]==count*len(block)
                assert transfer._hash_file(slot/"Level.sav").digest()==digest.digest()
                warm = {}
                assert transfer.receive_world(*args,stats=warm)[0]==slot
                assert warm["network_bytes"]==0 and warm["reused_bytes"]==count*len(block)
            _, peak = tracemalloc.get_traced_memory()
        finally:
            tracemalloc.stop()
        assert peak < 32 * 1024**2, peak
        print(f"Passed {count} MiB cold and warm transfers. Peak traced Python allocations {peak / 1024**2:.1f} MiB.")


if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("--large",action="store_true")
    args=parser.parse_args()
    main()
    if args.large:
        large_world()
