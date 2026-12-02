# Hydroneer Online Multiplayer

A Windows multiplayer mod for Hydroneer. One player hosts the world and friends join over Steam (Spacewar), Radmin VPN, or LAN.

## Install and play

1. Close Hydroneer on each PC and run the same [multiplayer installer](https://github.com/Butterisgood/Hydroneer-Online-Multiplayer/releases/latest). Python is included. If Setup asks for the game folder, open **Steam → Hydroneer → Manage → Browse local files**.
2. In Hydroneer, choose **Multiplayer → Host Game**, select a connection type, then pick a save and press **Play**. Open the pause menu and click **Copy Invite**.
3. Guests choose **Multiplayer → Join Game**, paste the invite, and click **Connect**. The mod downloads the starting world and reuses matching files on later joins.

Use the same Radmin VPN network or LAN for a direct connection. The host keeps the shared save. Restart the game on each PC and use a fresh invite for a new session.

## Source layout

| Folder | Contents |
| --- | --- |
| [HydroMultiplayer](HydroMultiplayer/) | In-game UI, player and item sync, and gameplay hooks |
| [network](network/) | Steam transport, direct connections, and world transfer |
| [installer](installer/) | Windows installer source and packaging |
| [native](native/) | C++ bridges used by the mod |
| [tests](tests/) | Local playtest launchers, probes, and automated checks |
| [docs](docs/) | Transport guide, feature audit, and roadmap |

See [AGENTS.md](AGENTS.md) for the local Steam test and debugging commands.

## Build from source

On 64-bit Windows, use Python 3.10 or newer, 64-bit MinGW-w64 g++, and the .NET Framework 4.x C# compiler. Run these from the repository root.

```powershell
g++ -std=c++17 -O2 -s -static -shared native/MenuSession.cpp -o HydroMultiplayer/Scripts/MenuSession.dll -lole32 -luser32
g++ -std=c++17 -O2 -s -static -shared native/VoxelSamples.cpp -o HydroMultiplayer/Scripts/VoxelPatchBatch.dll
python installer/BuildPackage.py
```

The first build downloads pinned dependencies. It writes the self-contained installer to dist/Hydroneer-Multiplayer-Setup.exe.
