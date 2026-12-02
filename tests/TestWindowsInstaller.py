"""Exercise the actual offline installer against an isolated profile and Steam library."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile


def check(exe, stage, tmp):
    profile = tmp / "New User"
    config = profile / "HydroMultiplayer" / "FriendGameRoot.txt"
    steam = tmp / "Steam Install"
    library = tmp / "Other Steam Library"
    game = library / "steamapps" / "common" / "Hydro Locale"
    win = game / "Mining" / "Binaries" / "Win64"
    steamapps = steam / "steamapps"
    steamapps.mkdir(parents=True)
    win.mkdir(parents=True)
    (win / "Mining-Win64-Shipping.exe").touch()
    escaped = str(library).replace("\\", "\\\\")
    missing = next(f"{letter}:\\\\SteamLibrary" for letter in "ZYXWVUTSRQPONMLKJIHGFED"
                   if not Path(f"{letter}:\\").exists())
    (steamapps / "libraryfolders.vdf").write_text(
        f'"libraryfolders"\n{{\n "1"\n {{\n  "path" "{missing}"\n }}\n'
        f' "2"\n {{\n  "path" "{escaped}"\n }}\n}}')
    (library / "steamapps" / "appmanifest_1106840.acf").write_text('"AppState"\n{\n "installdir" "Hydro Locale"\n}')
    ps = Path(os.environ["WINDIR"]) / "System32" / "WindowsPowerShell" / "v1.0" / "powershell.exe"
    env = dict(os.environ, LOCALAPPDATA=str(profile), PATH=str(tmp / "No tools on PATH"), PSMODULEPATH="")

    def run(*args, success=True):
        p = subprocess.run(list(map(str,args)), env=env, creationflags=subprocess.CREATE_NO_WINDOW,
                           capture_output=True, text=True, encoding="utf-8", errors="replace")
        if success and p.returncode:
            raise AssertionError(f"{p.args} failed ({p.returncode}): {p.stderr} {p.stdout}")
        return p

    found = run(ps, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", stage / "Setup.ps1",
                "-DetectOnly", "-SteamRoot", steam).stdout.strip()
    assert Path(found).resolve() == game.resolve()
    mods = win / "Mods"
    (mods / "OtherMod").mkdir(parents=True)
    other = mods / "OtherMod" / "enabled.txt"
    other.write_bytes(b"another mod")
    listing = mods / "mods.txt"
    listing.write_bytes(b"OtherMod : 1\r\n")
    run(exe, "--install", game)
    settings = win / "UE4SS-settings.ini"
    settings.write_bytes(settings.read_bytes() + b"\r\n; existing preferences\r\n")
    custom = settings.read_bytes()
    run(exe, "--install", game)
    assert Path(config.read_text()).resolve() == game.resolve()
    assert settings.read_bytes() == custom and listing.read_bytes() == b"OtherMod : 1\r\n" and other.read_bytes() == b"another mod"
    assert (win / "UE4SS.dll").read_bytes() == (stage / "Loader" / "UE4SS.dll").read_bytes()
    state = profile / "HydroMultiplayer"
    backend, runtime = state / "FriendBackend", state / "FriendRuntime"
    assert (mods / "HydroMultiplayer" / "enabled.txt").exists() and (state / "Notices" / "UE4SS-LICENSE.txt").is_file()
    assert (backend / "WorldTransfer.py").is_file() and (runtime / "LICENSE.txt").is_file()
    for binary in ("python.exe", "pythonw.exe"):
        run(runtime / binary, "-B", "-c", "import cryptography.x509, aioquic.asyncio, DirectPeer, FriendSession, WorldTransfer")
    run(runtime / "python.exe", "-B", "-u", backend / "DirectPeer.py", "--help")
    assert run(exe, "--install", tmp / "Invalid Folder", success=False).returncode != 0
    # These are the two halves of a protected Steam library install. The
    # original (non-elevated) finishing step must never touch the game files.
    protected = tmp / "Protected Library"
    protected_bin = protected / "Mining" / "Binaries" / "Win64"
    protected_bin.mkdir(parents=True)
    (protected_bin / "Mining-Win64-Shipping.exe").touch()
    run(ps, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", stage / "Setup.ps1",
        "-GameRoot", protected, "-UserOnly")
    assert not (protected_bin / "UE4SS.dll").exists()
    config.unlink()
    run(exe, "--game-only", protected)
    assert not config.exists() and (protected_bin / "UE4SS.dll").exists()
    print("Verified second Steam library, custom folder name, clean install, upgrade, unrelated mods, and offline runtime.")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("exe", type=Path)
    p.add_argument("stage", type=Path)
    args = p.parse_args()
    with tempfile.TemporaryDirectory(prefix="Hydro Installer QA ") as temp:
        check(args.exe.resolve(), args.stage.resolve(), Path(temp).resolve())
