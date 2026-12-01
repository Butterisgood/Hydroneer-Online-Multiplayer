# Hydroneer Online Multiplayer

A multiplayer mod for Hydroneer on Windows. One player hosts a save and friends join over Radmin VPN or a local network.

## Setup

1. Install the same Steam version of Hydroneer on each PC and close the game.
2. On each PC, run the [v0.2.0 multiplayer installer](https://github.com/Butterisgood/Hydroneer-online-multiplayer-per-to-per-via-Radmin-/releases/download/v0.2.0/Hydroneer-Multiplayer-Setup.exe). If setup can't find Hydroneer, select its folder using **Steam → Hydroneer → Manage → Browse local files**. Python is included.
3. For online play, join the same private Radmin VPN network. On the same LAN, skip this step.

## Play

**Host.** Open Hydroneer from Steam. Choose **Multiplayer → Host Game**, select a save, and press **Play**. Choose the Radmin adapter if prompted. Click **Copy invite** and send the same code privately to each guest.

**Guest.** Choose **Multiplayer → Join Game**, paste the code, and click **Join game**. The mod downloads the world from the host and reuses matching files on later visits.

The host keeps the shared save. To play again, restart the game on each PC and use a fresh invite.

The video uses the [v0.1.0 two-player release](https://github.com/Butterisgood/Hydroneer-online-multiplayer-per-to-per-via-Radmin-/releases/tag/v0.1.0).

## Build from source

On 64-bit Windows, use Python 3.10 or newer, 64-bit MinGW-w64 `g++`, and the .NET Framework 4.x C# compiler. From the repository root, run the following commands.

```powershell
g++ -std=c++17 -O2 -s -static -shared native/MenuSession.cpp -o HydroMultiplayer/Scripts/MenuSession.dll -lole32
g++ -std=c++17 -O2 -s -static -shared native/VoxelSamples.cpp -o HydroMultiplayer/Scripts/VoxelPatchBatch.dll
python FriendPlaytest/BuildPackage.py
```

The first build downloads pinned dependencies and writes `dist/Hydroneer-Multiplayer-Setup.exe`.
