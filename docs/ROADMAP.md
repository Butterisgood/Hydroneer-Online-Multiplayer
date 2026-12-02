# Hydroneer multiplayer roadmap

The goal is two players on independent PCs sharing one host-owned mine and save. The current test pair runs on one PC. Both clients have their own character, camera and game world.

## What works in the local pair

- The guest can confirm either Escape-menu cleanup. Clearing dirt removed the test chunk on both seats while leaving ore in place. Clearing raw resources then removed the unprotected ore and kept the protected ore.
- Either player can flip a placed logic lever or edit a keypad. Both displays retained the leading zero in `042`, and pressing Enter on the guest emitted one host circuit signal with that value.
- Dropping guest-held dirt into a powered iron harvester consumed the shared input and produced matching ore IDs on both seats.
- Machine animation tests read the iron drill’s ram position and the iron harvester’s drum rotation on both clients. Run `tests/Test-FriendMenu.ps1 -Level <path-to-Level.sav> -CheckAnimations` with the imported farm save to exercise the player, NPC, drill, harvester and conveyor checks on disposable copies.
- Rods loaded on the imported farm's rack have shared item IDs. The guest took one, the host picked it up after the guest dropped it, and the guest returned it to its original shelf slot. Tool and weapon racks use the same shelf code and still need individual playtests.

- Players can walk independently. The observer renders the existing co-op character, clothing, hand socket, and hold pose. The walking animation was confirmed in play. An observer screenshot showed one shovel, and a successful drop cleared the hold pose.
- Loose pickups and drops use shared item IDs. The host settles the final physics transform. Shovel digs and fills have been observed on both clients.
- A guest shovel added dirt to a grounded bucket. Host-added dirt and guest-added water could then be processed in a wash pan. One guest brush action produced one iron ore piece in each world's actor list, with the same weight (2.4580443) and the same parent pan. The host rolled the reward.
- Live frame profiling isolated the shovel hitch on the host. With the shovel held, the original reader produced eight frames above 50 ms in an eight-second window and spent 317 ms sampling terrain. After both live clients switched readers, three consecutive eight-second windows had zero frames above 50 ms. Host 99th-percentile frame time fell from 55.1 ms to 25.5–25.9 ms. The replacement reads 2,197 samples in a batch and reuses the plot lookup. An uncached first lookup can still take about 38 ms.

## Starter truck and crouching

Either player can drive the default HydroTruck in the local pair. The host arbitrates its single driver seat. The driver runs native truck physics. The observer uses timestamped chassis positions and velocities, a 105 ms interpolation buffer, and up to 85 ms of prediction during a gap. When the game reports that a player is standing on the truck, the mod sends their position and orientation relative to its body. Stepping off returns the avatar to ordinary world movement.

- Both games reported the driver on the native `AttachPoint` socket with steering-wheel hand placement and vehicle pose 5. The occupied truck rejected a second entry and hid the Q prompt and outline. After exit, the observer looking at the truck saw the prompt and outline return.
- A four-second controlled coast moved the passenger's copy approximately 8.7 metres. Across 89 moving-frame samples in the measured interval, the passenger view had zero stationary frames. The 95th-percentile difference between the passenger's and truck's per-frame displacements was 0.24 cm. Both directions were exercised. Tight turns, ramps and packet loss need separate runs.
- A moving guest-driven truck struck the walking host. The host's character received an impulse and moved, and the driver could observe its position. The vehicle collision path uses the local chassis geometry and the character movement component. Exact throw distance across speeds and slopes still needs comparison with split-screen.
- The co-op animation blueprint reads the character's `bIsCrouched`. The local and observing characters both changed capsule half-height from 78 to 44 cm and mesh height from −78.5 to −44.5 cm. Standing restored the original values.

## Casting and manual crafting

The guest sends the IDs of the station, tool and material through the same ordered action stream as panning. The host checks reach, ownership and the native recipe, consumes the inputs and assigns an ID to the product. Both seats use the host's molten stock, bar weight and temperature. Acknowledged requests can be retransmitted safely.

The two-client casting fixture exercises a controller click on the stationary smelter, a carried crucible pouring into a mould, pickup and drop of the resulting bar, stale molten stock, and repeated clicks on an empty vessel. The saw fixture checks both halves and total metal weight. The anvil fixture checks recipe selection, both consumed ingredients and the finished ring's mesh and material slots. Run `tests/Test-Casting.py` and `tests/Test-Anvil.py` against a disposable CastQA pair.

## Regional demand

The game stores six stock categories in `BP_GameState.Stocks`. Each regional stock board selects a category with `StockSaleType`. Its native `FindStockMultiplyer` reads the price used by `UpdateSalePrice` for the sign and basket quote. The host supplies that table to the guest. A guest sale sends the category, board and item count to the host, which computes the new demand once.

All six loaded boards began with different prices between the two test saves. All six matched after connection, after a host market reroll and after restoring the starting prices. At the jewelry board, a controlled host price of 120% appeared as 120 on both signs and in both native quote lookups. A one-item guest sale reduced another category from 109.68% to 101.23% on both clients. The host acknowledged the sale once.

The inspected assets implement these changing rates through stock-market boards. The ordinary jeweller uses a separate valuation path. No separate bidding or timed-auction asset was identified in the installed build. In the guest-only sale fixture, the guest spawned a 26-coin payout. A host-owned sale that consumes shared items once and creates one shared payout is the next economy milestone.

## NPC proximity dialogue in the local pair

Either player's approach can trigger Hydroneer's native NPC greeting. The other client plays the same voice asset at its listener and passes that asset and speaker name to the game's subtitle HUD. Subtitle visibility and localization use each player's settings. During a simultaneous approach to the same NPC, the host's line takes priority if both copies start different lines.

The host triggered the Bastion broker and the guest triggered the Traveling Merchant. Both games reported the same NPC ID and sound wave for each greeting. With both subtitle panels enabled, the broker showed the same caption on both screens. With host subtitles disabled, the merchant's line still played on the host. A simultaneous approach to the Bastion grocer also converged on one voice asset. NPC patrols now share position and the patrol node’s native waiting pose, including sitting and standing back up. Quest progression and rewards still need separate tests.

Run `./tests/Test-Mine.ps1 -Scenario Dialogue -Assert` after a greeting to compare the last voice asset, NPC, speaker, caption and each client's playback status.

## Co-op systems still to cover

| System | Native game behavior found | Two-client acceptance check |
| --- | --- | --- |
| Shops, sale baskets and currency | Stock boards use `ItemsToSell` and `SpawnCash`. `BP_WorldStore` has counter, purchase and theft handling. | Both players see the same quote for the same basket. Press sell on both clients at once and verify one removal per item and one shared coin stack with the exact amount. Repeat at the ordinary jeweller and a shop counter. |
| Truck and cart cargo | The HydroTruck and parent cart listen for storage attachments. The truck changes stored-item mass. The HydroGuy also has cart hand targets. | Load two identified items, turn and unload. Compare vehicle parent, cargo membership, weight and drop location after a driver change and a reload. |
| Vehicle variants and recovery | Game state saves generic vehicles, Mk2 trucks, croppers and thaw vehicles separately. The controller can recall and unstick a vehicle. | Distinguish two trucks of the same class, transfer occupancy, then recall one. Verify only the selected vehicle and its cargo move. Exercise refueling and a disconnect while coasting. |
| Map and player recovery | `BP_GameState.TrackPlayerMap` and saved player locations use the game's local players. The controller has a remote player start and an unstuck action. | Verify both map markers while one player drives, then unstick and reconnect only the guest. |
| Time and crop growth | `BP_GameController.ChangeTime` accepts a crop-growth flag. The game also has pause and stock-price change functions. | Advance time once, compare crop stages and market prices, then join after the change. |
| Quests and NPC requests | The quest manager exposes quest start, part completion and unique request creation. Game state tracks actions and dialogue. | Complete a shared delivery concurrently, then reload. Both clients should see one accepted delivery, one reward and the same quest stage. |

## Latest conveyor run

The harness built two adjacent straight pipes and belts at Ember Cradle using the native build-completion function. It fed a separate iron ore piece and sampled both games' actual belt membership arrays. A controlled pressure supply isolated belt operation from the intake. The regular pipe pulse by itself did not sustain pressure.

| Check | Host | Guest |
| --- | --- | --- |
| Two belt actors at the intended grid cells | Yes | Yes |
| Native placed flag and pipe parent | Both placed and attached | Both unplaced, no parent |
| Belt response to controlled supply | Pressure 100, speed 42.93 | Pressure 0, speed 0 |
| Same test ore entered first belt, reached second and left | Observed in sequence | Neither belt registered it as cargo |

The guest can see the ore's replicated transform even when its conveyor has no cargo. The next milestone is the build transaction that gives the guest a functioning belt.

## Work in order

| Milestone | Test to run | What counts as passing |
| --- | --- | --- |
| 1. Shared construction | Place a straight pipe and belt through each player's ordinary preview and confirm controls. Rotate, cancel, try an occupied cell, unbuild and retry. Have both players request the same cell. | The host commits one result. Both clients agree on item identity, grid cell, rotation, placed flag and parent. A rejected build stays available to its owner. |
| 2. Pipe connections and power | Connect an actual intake and two straight pipes. Connect the belts, remove a pipe, then reconnect it. Repeat with the guest building the line. | Both machines have the correct upstream item and agree on pressure, water and running state after each change. |
| 3. Belt handoffs | Feed a known ore, sample belt one, the seam, belt two and the exit. Pick up the ore mid-belt. Repeat with corners, a splitter and an obstruction. | Both views track one ore ID and weight. The belt membership changes in order and the host owns the exit trajectory. A placed frame stays fixed. |
| 4. Production and concurrent actions | Feed dirt through a drill and harvester into belts and a pan. Test simultaneous grabs, competing brush strokes, a full container and a disconnect during a carry. | Inputs are consumed once and rewards appear once. Every produced resource has a shared identity, weight, container or world position. |
| 5. Saves, join and recovery | Save an edited plot with a running line and ore in transit. Join from a different starting save, reload the host, then disconnect and rejoin the guest. | A host snapshot plus subsequent edits reconstructs terrain, machines, links, containers and loose items. Rejoining creates no extra players or resources. |
| 6. Separate PCs and scale | Run the same tests on LAN, then two home networks. Add latency, jitter, loss and increasing ore counts. Exercise host shutdown. | Both players can join and finish the production loop. Record bandwidth, frame time, correction size and recovery at each load before expanding to larger mines. |

Current vehicle coverage assumes exactly one default HydroTruck in each loaded test world. Multiple identical vehicles need persistent network identities. Shared construction remains the dependency for the conveyor milestones.

## Repeatable harness

Run these from the project folder. The harness finds the active host and guest. If multiple pairs are running, specify their process IDs with `-HostId` and `-GuestId`.

```powershell
.\tests\Test-Mine.ps1 -Scenario Inspect -Samples 1 -Json
.\tests\Test-Mine.ps1 -Scenario Frames
.\tests\Test-Mine.ps1 -Scenario Vehicle -Assert
.\tests\Test-Mine.ps1 -Scenario Markets -Assert
.\tests\Test-Mine.ps1 -Scenario Placement
.\tests\Test-Mine.ps1 -Scenario Conveyor -Samples 16
.\tests\Test-Mine.ps1 -Scenario Motor -Samples 16 -Json
.\tests\Test-Mine.ps1 -Scenario Clear -Samples 1
```

**Inspect** reads gameplay state on each client's game thread. The JSON gives each observed item's class, local actor name, position, rotation, holder, storage parent and applicable resource or container fields. Straight conveyors report their native cargo array, hook parent, pressure and speed. A network ID is labeled with its source. Sessions that publish the actor-ID table have an exact match. Older active sessions can use a unique nearby actor of the same class. Ambiguous or fast-moving items can have an unknown ID.

**Placement** builds the reusable two-pipe, two-belt fixture on the host. It checks the resulting placement and pipe attachments on both clients. This exercises build completion. Preview, cancellation and rejection remain in milestone 1.

**Vehicle** reads possession, native seat availability, highlight state, prompt visibility, movement base, truck transform and character attachments from each game. **Markets** compares the stock tables, native quotes and sign text for the loaded boards. Both checks support `-Json` and `-Assert` and leave the players where they are.

**Frames** measures both game processes over the same eight seconds. It reports the held item, mean engine FPS, frame-time percentiles, worst frame, hitch counts and time spent in the voxel reader. Keep the same tool, camera activity and window focus when comparing runs. These are engine frame intervals, sampled on the game thread.

**Conveyor** sends a native pipe pulse and feeds a piece of iron. **Motor** supplies controlled pressure to the fixture so the belt handoff can run independently. The fixture holds its frames clear of the cargo sensors during setup. Repeating either scenario reuses the same rig and test ore. Compare several samples since both belts may report the ore briefly at the seam. The two clients are sampled sequentially.

Add `-Assert` to make a regression run fail when one of its checks is false. **Clear** removes only the host actors created by the harness. The fixture is marked to stay out of the save. Ordinary player builds and ore are outside its cleanup list.
