# Testing the gameplay transport from the command line

For a friend playtest, use the Windows installer, in-game invite and automatic world download described in the [friend guide](../installer/START-HERE.txt).

The optional direct connection uses one game process per PC. The host owns the world. Both PCs need the same game and mod versions, the same starting `Level.sav`, and matching normal or creative mode. The guest loads its own copy before joining. Both continue to use their own displays and controls.

## Set up each PC

Run PowerShell in the mod project folder. Install the optional Python packages once per PC. Python 3.10 or newer is required.

```powershell
$peerEnv = Join-Path $env:LOCALAPPDATA 'HydroMultiplayer\PeerEnv'
python -m venv $peerEnv
$peerPython = Join-Path $peerEnv 'Scripts\python.exe'
& $peerPython -m pip install -r .\network\requirements-peer.txt
```

Install the mod with `Install.ps1` if needed. Put a copy of the starting world under `%LOCALAPPDATA%\Mining\Saved\SaveGames\ImportedWorld` on each PC. If the save has another name, use that name in the launch command.

## Host

Launch the host game and wait for the world to load. The launcher prints the game PID.

```powershell
.\tests\Client.ps1 -StartClient -PlaySeat A -SeedProfile "$env:LOCALAPPDATA\Mining" -LoadSave ImportedWorld
```

Replace `12345` with that PID and `192.168.1.40` with the host's LAN or VPN address. Use a fresh invitation filename for each session. Send the resulting JSON file privately to your friend.

```powershell
$peerPython = Join-Path $env:LOCALAPPDATA 'HydroMultiplayer\PeerEnv\Scripts\python.exe'
& $peerPython .\network\DirectPeer.py host --pid 12345 --bind 192.168.1.40 --address 192.168.1.40 --invite "$env:USERPROFILE\Downloads\hydro-invite-01.json"
```

## Guest

Launch the guest game, wait for the same world to load, and substitute the printed PID for `67890`. Point `--invite` at the file from the host.

```powershell
.\tests\Client.ps1 -StartClient -PlaySeat B -SeedProfile "$env:LOCALAPPDATA\Mining" -LoadSave ImportedWorld
$peerPython = Join-Path $env:LOCALAPPDATA 'HydroMultiplayer\PeerEnv\Scripts\python.exe'
& $peerPython .\network\DirectPeer.py join --pid 67890 --invite "$env:USERPROFILE\Downloads\hydro-invite-01.json"
```

Both terminals print **connected** once the host certificate, private invitation and starting world have been checked. Keep the endpoint terminals open while playing. Leaving the world or stopping an endpoint ends the session. Launch fresh game clients and create a fresh invitation to play again.

## Connection details

The guest must be able to reach the host's UDP port, 37951 by default. A shared LAN or a routable VPN address works for direct connections. Hosts with existing port forwarding can use their local interface as `--bind` and their reachable address as `--address`. A different port can be set with `--port` on the host. The endpoint offers direct connections only and relies on existing routing and firewall settings.

The invitation contains a session certificate and a random 256-bit secret. The host's private key stays in memory. QUIC provides encrypted reliable streams for game-state channels and datagrams for player poses. Each client directory's `network.tsv` records its outbound application traffic. The existing two-window local playtest remains available through `tests/Start-Playtest.ps1`.

To exercise the two endpoints on loopback using disposable mailboxes, run `& $peerPython .\tests\Test-DirectPeer.py` from the mod project folder.
