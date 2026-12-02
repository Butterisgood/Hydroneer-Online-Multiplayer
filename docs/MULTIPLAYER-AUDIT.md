# Multiplayer feature audit

A guest can see an actor or animation before the shared world has changed. For each action that creates, consumes, or permanently changes something, trace the native input to the host commit, then check the result from a second client. Compare shared IDs, consumed inputs and persistent state.

## What the audit found

| Feature | Native path | Multiplayer coverage and next check |
| --- | --- | --- |
| Icehelm and Volcalidus forge | `BP_ParentMasterwork.OverrideMouseClicked` reads the installed design and inputs, then schedules a native spawn. `DT_MasterworkMoulds` defines drill, harvester, booster and tool recipes. | `WorldStations.lua` forwards the guest lever to the host. The host runs the recipe and `LooseItems.lua` publishes its output. Design selection retains `DesignName`. A live Icehelm pair produced one shared Tier 1 drill from each role, and the guest picked up the result. Expansion recipes, forge animations, returned metal and forged buffs need their own checks. |
| Drills, harvesters, compressors, logic saw and seed mill | Native overlaps or timers produce resources. | `MachineAuthority.lua` gates these producers on guests. `MachinePresentation.lua` handles the observed state. A useful next regression starts the same loaded line from each role and checks host-only output counts, weight and unload behavior. |
| Shop purchase | `BP_GameController.Spawn Store Item` creates an unpaid copy. `BP_WorldStore` prices the counter and consumes currency on the buy button. | The guest can take stock and put it on the host's counter. The guest buy button uses `WorldStations.lua` for the actual checkout. A live guest paid 22 from 100, and both games saw one shared stack of 78 coins. Limited stock, construction-store purchases and vehicle delivery need separate coverage. |
| Selling and market orders | `BP_Stocks` and `BP_Jeweller` consume their basket and call `SpawnCash`. | Quotes already sync. Guest sell and simultaneous sale are open. Verify one removal per shared ID and one coin result at the host's price. |
| Planting, growth and harvest | `BP_ParentSeedBag` places a `BP_ParentCrop`. That crop inherits directly from Actor, outside the loose-item registry. `BP_ParentCrop.SpawnVeg` and `BP_HydroCropper` overlaps create harvests. | Open. Give crops stable plot/coordinate identities, keep seed counts and harvest on the host, and send growth/water state to observers. Test manual and vehicle farming, then join during growth. |
| Crafting tools and cooking | Manual interactions convert, split or consume resources. | `CraftActions.lua` and `CraftRecipes.lua` cover crucible and smelter casting, anvil recipes, gem grinding, saw/chisel/knife splitting and soup. Audit additional tool variants by the native action they call. |
| Repairs and tool supplies | `BP_ToolBag.TryRepair` and `DoneRepair` change the repair supply and machine. | Open. Compare machine health and remaining supplies after a guest repairs a running drill. |
| Quests and deliveries | `BP_QuestManager` starts quests, completes steps and issues NPC requests. | NPC paths and greetings already sync. Shared objective state, accepted delivery and reward are open. Test simultaneous turn-in and a guest joining after the turn-in. |
| Fishing, panning and terrain | Rod cast and reel, wash-pan brushing, shovel and pickaxe voxel edits create or change shared state. | Fishing and panning already have separate ownership and output paths. Terrain edits are sent through `WorldEdits.lua`. Check a third observer, shared pickups and overlapping digs when changing these paths. |
| Time, world tools and vehicle recovery | `BP_GameController.ChangeTime` can grow crops and `RecallVehicle` changes a vehicle transform. The creative wand alters shared world data. | Open. Test guest time changes and tools on disposable saves. Vehicle replication currently expects a single starter truck. Test recall, purchasing and identity across multiple vehicles separately. |

## Reuse the check on new features

1. Find native methods that spawn actors, destroy inputs, spend currency, or change persistent fields. Check component overlaps, timers and UI callbacks as well as player clicks.
2. Find the corresponding guest intent and host handler. Expand an existing action queue when the interaction shares its validation and acknowledgement rules.
3. Test both roles on a disposable save. Check that retrying produces one result and that another player can pick up or use it. Persistent features also need a save/rejoin test.
4. When the output is a non-item actor, verify that the receiver can reconstruct it using its own stable identity and state. For large production loops, compare game-thread cost and channel traffic before changing scan or snapshot frequency.
