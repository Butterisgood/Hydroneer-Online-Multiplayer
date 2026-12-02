# Working on Hydroneer multiplayer

This folder is the mod's development workspace. Hydroneer runs the installed copy under Steam. After editing gameplay or networking code, close the test games, deploy the change, and launch fresh clients. The source installer is `installer/Setup.ps1`. The Documents copy can find the Steam game even though the two directories are separate. See [README.md](README.md) for building the installer and [roadmap](docs/ROADMAP.md) for earlier experiments and remaining coverage.

## How the mod was built

We started with two real game processes playing disposable copies of the same save. We first synchronized a pawn and compared it with Hydroneer's native couch co-op player. That gave us a reference for the character mesh, clothing, hand socket, and animation. We then added shared item identities, pickup and drop, terrain edits, and machine interactions. When something looked correct in both windows, the next test was whether the other player could actually use the result.

| Question | Where to look |
| --- | --- |
| How does a friend join? | `FriendMenu.lua` drives the in-game flow. `network/FriendSession.py` coordinates the session and `WorldTransfer.py` transfers or reuses the starting save. `DirectPeer.py` carries live updates over QUIC, with datagrams for player poses and ordered streams for gameplay state. |
| Who owns an interaction? | `LooseItems.lua` tracks shared item IDs. Follow the guest request through the relevant action module to host validation, the native game action, and the resulting state on each peer. `HostPeers.lua` keeps commands and acknowledgements separate for every guest. An Unreal actor address is local to one process. |
| What should the observer see? | `CoopAvatar.lua` and `PartyAvatars.lua` render remote players. `MachineAuthority.lua` suppresses guest production inputs while `MachinePresentation.lua` animates the visible machine. `CargoMotion.lua` smooths cargo using observed host transforms. A belt can move an item while its reported rigid-body velocity is zero. |

Lua filenames in this guide are under `HydroMultiplayer/Scripts/`. The host owns the shared save, production, and resulting items. Check feature-specific exceptions before changing physics. For example, the host arbitrates the starter truck's seat, while its driver runs native vehicle physics.

The [multiplayer feature audit](docs/MULTIPLAYER-AUDIT.md) records native actions that need host authority and how to verify them in a disposable session.

## When someone reports a bug

1. Write down who acted, what they used, what the observer saw, and what they should be able to do next. If the player is unsure which window is the host, identify it from the session. Reproduce the action once as host and once as guest in the same scene.
2. Inspect the native behavior and the actual actors on both sides. For a held tool, check the local held item, the observer's hand prop, and the world actor's visibility. For a machine, check its input, consumed quantity, output IDs, and animation separately. A screenshot can confirm appearance. A second player picking up the output verifies gameplay.
3. Find the first disagreement. Did the guest detect the action? Did the host receive and accept it for that peer and item? Did the host produce the result once? Did the observer apply it? Check the rejection conditions too, especially reach, ownership, and occupied slots. Fix the first failing step, then try the neighboring action that uses the same handler.
4. Use a repeatable probe. `tests/Test-Casting.py` and `MachineChecks.lua` show how to send a ticketed request, execute it on the game thread, and return a fresh reply. Use bounded waits for a named condition. For fishing, [Test-Fishing.py](tests/Test-Fishing.py) checks both bobbers and lines on cast and reel, exactly one live fish with matching ID, species, and weight, and pickup by the other player. When counting actors, follow `FishingChecks.lua` and filter destroyed actors that Unreal still lists before garbage collection.

## Run the right test

Run PowerShell from this workspace. Use a disposable save. For manual testing, the creative pair stays open side by side. For a change to invites, world download, or multiple guests, use the real Host/Join test. It closes its test games when finished.

```powershell
# Manual local pair. Prints the host and guest process IDs.
.\tests\Start-Playtest.ps1 -NewCreative ModQA

# Inspect a connected managed pair, then sample frame times on both.
.\tests\Test-Mine.ps1 -Scenario Inspect -Json
.\tests\Test-Mine.ps1 -Scenario Frames -Json

# Real friend flow on loopback. Supply an existing Level.sav.
.\tests\Test-FriendMenu.ps1 -Level "$env:USERPROFILE\Downloads\Level.sav" -CheckFishing
```

### Test real Steamworks on one PC

Sign in to the desktop Steam client with one account, deploy the current mod,
and run from the Documents workspace. Use a disposable base-world save with
an empty shop cash bowl for the checkout fixture.

```powershell
.\tests\Test-FriendMenu.ps1 -Level "$env:USERPROFILE\Downloads\Level.sav" -SteamLoopback -CheckWorldStations
```

The harness uses real Steamworks P2P under Spacewar App ID 480 on one signed-in
account. Each local guest gets its own pair of packet channels. The command
above runs two clients and checks the cold world download, movement, item sync,
both forge roles, and guest checkout. For four clients, replace
`-CheckWorldStations` with `-ExtraSteamGuests 2`. The harness verifies that
each guest downloads a fresh save through Steam and that all four keep applying
player updates. The harness closes its windows after the run.

For a manual local test, deploy the current mod and run:

```powershell
.\tests\Start-LocalSteamParty.ps1 -Level "$env:USERPROFILE\Downloads\Level.sav"
```

The launcher leaves four tiled windows at the title screen. Host from the
top-left window using the **Standalone Four Client Test** save and the Steam
option, then paste the same fresh invite in each of the other windows.
Check `steam-handshake.log` and `friend-download.json` in their diagnostics
folders. Steam friendship and the internet route require separate accounts.

Use `-CheckAnimations` with the imported farm fixture, or `-CheckParty` to add a third player. In v0.2.0 all three players saw each other move. The third player's shovel test selected a shelved shovel about 25 metres away and the host rejected the pickup. Use a nearby, unoccupied shovel to verify third-player pickup and drop before reporting a pass.

## Hitches, hangs, and crashes

- **Hitch.** Compare the same save, camera, and farm state in single-player, on the host, and on the guest. With the two actual PIDs, run `python .\tests\NetworkReport.py HOST_PID GUEST_PID --seconds 10 --watch`. Compare `network.tsv` for traffic by channel, `network-work.tsv` for game-thread costs, and `hitches.tsv` for individual spikes. In the shovel case, frame profiling isolated the terrain sampler. Batching the voxel reads removed the repeated stalls. After any performance fix, verify that dirt still travels along the belt and leaves it on the guest.
- **Hang.** Managed sessions live under `%LOCALAPPDATA%\HydroMultiplayer\Clients\`. Match `process.txt` against both PID and process start time. Check whether `applied.txt` advances and whether `.\tests\Client.ps1 -ClientId <pid>` returns a fresh pawn position. Windows can still label a frozen game responsive.
- **Crash.** Before relaunching, match the time and process to `Profile\Saved\Crashes\` in the affected client folder and `Mining\Binaries\Win64\UE4SS.log` under the game install. Compare the last successful action on both peers. For travel or Escape-menu crashes, inspect `main.lua` disconnect handling, `GameEvents.lua` callback lifetimes, and `ActorChanges.lua` weak handles. A map can reload under the same name while every cached actor belongs to the old world.

When handing the test back, say which role performed the action, what the other game confirmed, and what remains untested. If the user wants to try it themselves, leave the identified pair open and tell them which window to use. For cleanup, `.\tests\Client.ps1 -ClientId <pid> -CloseClient` requests a graceful exit from that instance.
