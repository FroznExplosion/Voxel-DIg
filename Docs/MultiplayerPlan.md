# Playing together: the plan, and what is ready (2026-12-31)

**State: groundwork only.** Copies of a planet can be kept alike by messages, checked headless with a bad line (`world_link_probe` 7). Nothing opens a connection, there is no
menu for it and other players are not drawn.

## The idea

One player's game is the **host**. Its list of edits (`VoxelPlanetEdits`) is the truth: numbered, only added to. Everybody makes the same ground from the seed and the same list, so voxels are
never sent, only edits: 88 bytes for a dig, with its message.

- A **guest** asks for an edit; the host judges it (reach, size, how many a second, sane numbers), makes it and tells everybody the new end of the list.
- **What falls** is worked out by the host alone. Physics is not the same on two machines, so a piece cut loose and one laid down travel as edits, voxel for voxel, as they already do from
  one area's grid to the next.
- A guest makes the list's edits in order and no others. What is missing it asks for again. Every 5 s the host sends a fingerprint of the list, so a copy that strayed is found.
- One who comes later gets the list from its start.

## Ready

| Part | Where |
|---|---|
| Edits as bytes and back, a fingerprint of the list | `VoxelPlanetEdits.pack`, `unpack`, `fingerprint` (the save's own format) |
| The messages, the host's judgement, asking again, poses | `scripts/net/world_link.gd` |
| One door for every dig and fill | `PlanetTool` -> `WorldLink.edit` -> `PlanetScene.make_edit` |
| The check: a host, two guests and a latecomer, with messages lost, late, out of order and twice | `tools/probes/world_link_probe.gd` |

## To do, in this order

1. **A connection**: Godot's ENet peer first (address and port), Steam later. It sets `WorldLink.send` and calls `receive`. Messages over ~1,200 bytes need its fragmenting; big pieces are up to megabytes.
2. **The guest's scene**: `world.islands_enabled` off, no save of its own, its water still.
3. **Seeing each other**: a body at `WorldLink.poses`, moved smoothly between them.
4. **Falling pieces in flight**: the host sends their poses 10 to 20 times a second. Until then a guest sees a piece go and the rubble come.
5. **Water**: the host's alone, its columns near each guest sent as tiles that changed. The largest piece of work here. Springs, the bucket and water balls do not go through the link yet.
6. **What each has dug** (`mined`): per player, counted by the host. With it the inventory (Inventory.md): a guest's digs put in and builds taken out only once the host made the edit; chests, furnaces and dropped
   things are the host's, opened by one at a time.
7. Long lists: a latecomer to a planet of 100,000 edits should get the save file first, then the rest.

8. **Players on different planets** (Space.md): a pose says which planet it is on; the clock must be shared (the host's, in WELCOME and CHECK), and the host needs a world for each planet somebody is on (the core can hold several).

## Decided (the user, 2026-12-31)

- **Up to 4 players, one of them the host.** A server that runs without a player comes later: nothing the host does may need its picture.
- **Everybody may dig anywhere, but for protected areas.** They are the host's to know and to judge: `WorldLink._judge` refuses an edit that touches one, and the save keeps them.

## To decide

- Protected areas: the user is unsure yet; likely a setting, so that each player can have areas of their own protected (2026-12-31). Then each area needs an owner, who may dig in it.

- A digger waits for the host's answer (a tenth of a second across a country). Digging at once and taking it back when refused feels better and is more work.
