# Inventory, ore and scanner (2026-12-31)

The player's things on the planet. Ported from brickcity's terrain test (`C:\dev\brickcity`, `Docs/Inventory.md` there, itself from zylanntest), at the user's wish; made to fit voxels.
The flat test world keeps its old tool.

## What is where

| Part | File | From brickcity |
|---|---|---|
| Stacks, slots, clicks, drags, crafting | `scripts/inventory/inventory.gd`, `item_stack.gd` | nearly as it was |
| The screen, its look, slots, hotbars | `inventory_screen.gd`, `mc_style.gd`, `inv_slot.gd`, `hotbar_hud.gd` | as it was, without the guides, the recipe editor and the pad |
| Recipes, smelting | `recipe_book.gd`, `smelting.gd` | as it was, without mod packs |
| Icons (each item a small model, drawn once at load) | `item_icons.gd` | new models |
| Items | `item_catalog.gd` | new: voxel materials, by the litre |
| Hands, modes, digs in, builds out, keys | `player_items.gd`, `held_view.gd` | new |
| Chests, workbenches, furnaces, backpacks put down | `placed_things.gd` | the same rules, new: at a point of the world, upright on the globe |
| Things lying about | `dropped_items.gd` | the same |
| Light on them | `node_shade.gd` | new: two rays each, for no voxel shades Godot's meshes |
| The scanner | `scripts/planet/ore_scanner.gd`, `VoxelRings.scan_ore` | new |

The tables are `data/items.json`, `data/recipes.json`, `data/smelting.json`: an item, a cost or a range is changed there.

## Rules

- **Two modes, of a planet** (a button in the options, Esc). **Creative**, as planets start: everything to hand, nothing used up. **Survival**: a hand drill, a scanner, a small backpack.
  Each mode has its own belongings; what is put down is the same in both.
- **Litres.** A material counts in litres (8 voxels). A slot holds 9,999: 10 m³. A dig gives exactly what it took. A build costs exactly the ball it makes, and the ground that was inside the ball is given
  back (a fill takes its place). Both are counted on the workers, so they arrive a moment later.
- Of dirt, rock, sand and snow a dig adds no more than two slots' worth; the rest is left behind, so they do not fill the backpack.
- **Tools** have a biggest ball and a reach: bare hands 0.3 m / 5 m, hand drill 0.5 / 8, iron drill 1.2 / 20, gold drill 3 / 60, creative 20 / 2,000.
- The left mouse button digs or scans, and breaks a chest looked at. The right one opens what is looked at, else uses the main hand's item, else the off-hand's: with a drill in the right hand and rock in the
  left, one digs and builds without changing hands.
- **From ore to tools**: coal burns (50 L: 8 smelts); 100 L of ore is an ingot; iron and copper make the iron drill, gold the gold drill, copper and gold the deep scanner; sand makes glass, ore tints it.
- **Torches and flashlights** shine in either hand and where they are put ([Lamp.md](Lamp.md)); 10 L of coal and 10 L of rock make 4 torches.
- **The scanner** shows ore within 30 m, the deep one within 60 m with what is left of each lump. It counts the voxels as they are now: what is dug out is not shown, and the amount is what digging gives.
- Things put down fall when their ground is dug away. The walker is stopped by them and stands on them. Loose pieces of ground go through them.
- Saved with the planet (`PlanetSaver`, "items"). A planet from before gets the creative kit.

## Keys

1-9, wheel: the slot. X: the other hotbar. Z: the off-hand up or down. B: the quick slot. Tab or I (E on foot): the inventory. G: scan with the best scanner carried. Q on foot: throw. Ctrl + wheel: dig size.
Shift + wheel: flying speed (it was the wheel alone).

## Checked

`inventory_probe` 11 (rules, tables, the screen in three window sizes), `--planet-shots --part=items` 18 (real clicks and keys; dig and build to the litre; furnace, walker, falling, scanner against a dig, save),
`--part=save` / `load`. 30 chests and 60 things lying about: 0.2 ms a frame. A scan: 0.24 ms of the main thread, 83 lumps counted in 149 ms on the workers.

## Not there

Glass dug out is clear again, whatever its tint. No pad. No recipe editor. Nothing of it goes through `WorldLink` yet (MultiplayerPlan.md).
