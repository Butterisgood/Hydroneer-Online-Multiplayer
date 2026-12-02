"""Build the offline x64 Windows installer from the mod and pinned upstream binaries."""
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
import urllib.request
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
SCRIPTS = ROOT / "HydroMultiplayer" / "Scripts"
SETUP = ("START-HERE.txt", "Setup.ps1")
NETWORK = ("StartFriend.cmd", "ChooseFriend.ps1", "FriendSession.py", "WorldTransfer.py",
           "SteamPackets.py", "SteamBridge.py", "DirectPeer.py", "LivePair.py", "ItemWire.py")
ADAPTERS = ("MenuSession.dll", "VoxelPatchBatch.dll")
OUTPUT = ROOT / "dist" / "Hydroneer-Multiplayer-Setup.exe"
PYTHON = "python-3.13.12-embed-amd64.zip"
UE4SS = "Hydroneer-UE4SS_v3.0.1.zip"
RELEASE = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v3.0.1/UE4SS_v3.0.1.zip"
LICENSE = "https://raw.githubusercontent.com/UE4SS-RE/RE-UE4SS/v3.0.1/LICENSE"
STATIC = {
    PYTHON: ("76f238f606250c87c6beac75dccd35ee99070a13490555936abb6cb64ecce3d0",
             "https://www.python.org/ftp/python/3.13.12/" + PYTHON),
    UE4SS: ("4b47d4bceddd2f561a4e395bfa00924ccfc945af576a2d0c613e6537846c57ec", RELEASE),
    "UE4SS-LICENSE.txt": ("ddc030e25d0ea87aca4ae84c0ed3f868d69273c00c0c12ea1e26f1c6130f5d2e", LICENSE),
}


def source_files():
    files = {name: HERE / name for name in SETUP}
    files["Install.ps1"] = ROOT / "Install.ps1"
    files.update({name: ROOT / "network" / name for name in NETWORK})
    scripts = sorted(SCRIPTS.glob("*.lua"))
    needed = {"main.lua", "FriendMenu.lua", "MultiplayerMenu.lua"}
    for script in scripts:
        needed.update(re.findall(r'"/([^"/]+\.(?:lua|dll))"', script.read_text(encoding="utf-8")))
    missing = needed - {p.name for p in scripts} - set(ADAPTERS) - {"VoxelSamples.dll"}
    if missing:
        raise ValueError("Missing mod files: " + str(sorted(missing)))
    for path in [*scripts, *(SCRIPTS / name for name in ADAPTERS)]:
        files[path.relative_to(ROOT).as_posix()] = path
    for path in files.values():
        if not path.is_file() or path.is_symlink() or not path.stat().st_size:
            raise ValueError("Missing or invalid release file: " + str(path))
    return files


def retrieve(path, checksum, url):
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists():
        address = url() if callable(url) else url
        request = urllib.request.Request(address, headers={"User-Agent": "Hydroneer-multiplayer-build/1"})
        with urllib.request.urlopen(request, timeout=90) as response:
            data = response.read()
        if hashlib.sha256(data).hexdigest() != checksum:
            raise ValueError("Download did not match the checked-in SHA-256: " + path.name)
        path.write_bytes(data)
    if hashlib.sha256(path.read_bytes()).hexdigest() != checksum:
        raise ValueError("Cached file did not match the checked-in SHA-256: " + str(path))
    return path


def wheel_url(name):
    project, version, _ = name.split("-", 2)
    with urllib.request.urlopen(f"https://pypi.org/pypi/{project}/{version}/json", timeout=30) as response:
        record = json.load(response)
    return next(item["url"] for item in record["urls"] if item["filename"] == name)


def assemble(stage, cache):
    for rel, source in source_files().items():
        dest = stage / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, dest)
    for name, (digest, url) in STATIC.items():
        old = Path(tempfile.gettempdir()) / name
        if old.is_file() and not (cache / name).exists() and hashlib.sha256(old.read_bytes()).hexdigest() == digest:
            cache.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(old, cache / name)
        retrieve(cache / name, digest, url)
    loader = stage / "Loader"
    loader.mkdir()
    with zipfile.ZipFile(cache / UE4SS) as archive:
        for name in ("dwmapi.dll", "UE4SS.dll", "UE4SS-settings.ini"):
            (loader / name).write_bytes(archive.read(name))
    runtime = stage / "FriendRuntime"
    with zipfile.ZipFile(cache / PYTHON) as archive:
        archive.extractall(runtime)
    # Windows embeddable Python ignores system packages, PATH and PYTHONPATH.
    # The session helper and the peer process must resolve the installed backend.
    (runtime / "python313._pth").write_text(
        "python313.zip\n.\nLib/site-packages\n../FriendBackend\n", encoding="ascii")
    packages = runtime / "Lib" / "site-packages"
    for line in (HERE / "windows-wheels.sha256").read_text(encoding="ascii").splitlines():
        checksum, filename = line.split()
        path = retrieve(cache / "wheels" / filename, checksum, lambda: wheel_url(filename))
        with zipfile.ZipFile(path) as wheel:
            if any(".data/" in entry for entry in wheel.namelist()):
                raise ValueError("Wheel requires installation layout handling: " + filename)
            wheel.extractall(packages)
    notices = stage / "Notices"
    notices.mkdir()
    shutil.copyfile(cache / "UE4SS-LICENSE.txt", notices / "UE4SS-LICENSE.txt")
    shutil.copyfile(HERE / "THIRD-PARTY.txt", notices / "THIRD-PARTY.txt")
    python = runtime / "python.exe"
    subprocess.run([str(python), "-B", "-c",
                    "import ssl, ctypes, aioquic.asyncio, cryptography.x509, OpenSSL, pylsqpack"], check=True)


def build_exe(stage, destination):
    compiler = Path(os.environ["WINDIR"]) / "Microsoft.NET" / "Framework64" / "v4.0.30319" / "csc.exe"
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        zip_path = Path(tmp) / "payload.zip"
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as bundle:
            for file in sorted(stage.rglob("*")):
                if file.is_file():
                    bundle.write(file, file.relative_to(stage).as_posix())
        with zipfile.ZipFile(zip_path) as bundle:
            actual = set(bundle.namelist())
            expected = {p.relative_to(stage).as_posix() for p in stage.rglob("*") if p.is_file()}
            if actual != expected or bundle.testzip() is not None:
                raise ValueError("Installer payload verification failed")
            for name, source in source_files().items():
                if bundle.read(name) != source.read_bytes():
                    raise ValueError("Installer source changed during packaging: " + name)
        exe = Path(tmp) / destination.name
        subprocess.run([str(compiler), "/nologo", "/optimize+", "/target:winexe", "/platform:x64",
                        "/reference:System.Windows.Forms.dll", "/reference:System.Drawing.dll",
                        "/reference:System.IO.Compression.dll", "/reference:System.IO.Compression.FileSystem.dll",
                        "/out:" + str(exe), "/resource:" + str(zip_path) + ",payload.zip",
                        str(HERE / "WindowsInstaller.cs")], check=True)
        os.replace(exe, destination)
    print(f"{destination}\nSHA-256 {hashlib.sha256(destination.read_bytes()).hexdigest()}")

def wrap(exe, destination):
    if destination == exe:
        raise ValueError("Use distinct output names for the installer and its ZIP")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
        draft = Path(temp) / destination.name
        files = {OUTPUT.name: exe, "START-HERE.txt": HERE / "START-HERE.txt"}
        with zipfile.ZipFile(draft, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name, source in files.items():
                archive.write(source, name)
        with zipfile.ZipFile(draft) as archive:
            if set(archive.namelist()) != set(files) or any(archive.read(k) != v.read_bytes() for k, v in files.items()):
                raise ValueError("Distribution ZIP differs from the verified installer and guide")
        os.replace(draft, destination)
    print(f"{destination}\nSHA-256 {hashlib.sha256(destination.read_bytes()).hexdigest()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=Path(tempfile.gettempdir()) / "HydroStandaloneVendor")
    parser.add_argument("--output", type=Path, default=OUTPUT)
    parser.add_argument("--zip", type=Path, help="Also wrap the same installer and quick-start guide in a ZIP.")
    parser.add_argument("--stage", type=Path, help="Keep an unpacked installer payload in an empty directory.")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    if args.check:
        print(f"Verified {len(source_files())} mod source files.")
        return
    if args.stage:
        stage = args.stage.resolve()
        stage.mkdir(parents=True, exist_ok=True)
        if any(stage.iterdir()):
            parser.error("--stage requires an empty directory")
        assemble(stage, args.cache)
        print(stage)
    else:
        with tempfile.TemporaryDirectory() as tmp:
            stage = Path(tmp)
            assemble(stage, args.cache)
            build_exe(stage, args.output.resolve())
            if args.zip:
                wrap(args.output.resolve(), args.zip.resolve())


if __name__ == "__main__":
    main()
