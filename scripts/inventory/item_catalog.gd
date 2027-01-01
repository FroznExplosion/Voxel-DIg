class_name ItemCatalog
extends RefCounted
## Every item there is (Docs/Inventory.md), from data/items.json; the shape of brickcity's ItemCatalog, for voxels.
##
## An item is a Dictionary with every field filled in (`_complete`): id, name, kind, max_stack, hand, offhand, colour,
## glyph, tags, description, category, creative (only creative has it), model, slots (a backpack's) and, by kind:
##   block     material (terrain_gen.h ids): built with; `gives`: the materials that come back as it; `bulk`: dug up
##             by the cubic metre, so a dig adds no more than BULK_STACKS of it. Its count is LITRES (8 voxels each).
##   digger    size (its biggest ball's radius, m), reach (m), repeat (s)
##   scanner   range (m), amounts (says how much is left)
##   station   grid (its crafting grid), smelter
##   light     light (CarriedLights), height (m, put down)

const TABLE := "res://data/items.json"
const KINDS := ["block", "fluid", "bucket", "digger", "scanner", "backpack", "chest", "station", "light", "misc"]
## What the right mouse button uses: may go in the off-hand.
const OFFHAND_KINDS := ["block", "chest", "station", "backpack", "fluid", "bucket", "light"]
## Litres a slot holds: 10 m³.
const BLOCK_STACK := 9999
const BULK_STACKS := 2
const VOXELS_PER_LITRE := 8

static var _items := {}
static var _order: Array[StringName] = []
static var _by_material := {}


static func load_all() -> void:
	if not _items.is_empty():
		return
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(TABLE))
	if not (parsed is Dictionary) or not (parsed.get("items") is Dictionary):
		push_error("ItemCatalog: %s has no \"items\" table" % TABLE)
		return
	for k: String in parsed.items:
		var e := _complete(StringName(k), parsed.items[k])
		_items[e.id] = e
		_order.append(e.id)
		for m: int in e.gives:
			_by_material[m] = e.id


static func _complete(id: StringName, e: Dictionary) -> Dictionary:
	var kind := str(e.get("kind", "misc"))
	if not KINDS.has(kind):
		push_error("ItemCatalog: %s is of no known kind (%s)" % [id, kind])
		kind = "misc"
	var single := kind in ["digger", "scanner", "bucket", "backpack"]
	var material := int(e.get("material", 0))
	var gives: Array = e.get("gives", [] if kind != "block" or e.get("tint", false) else [material])
	return {
		"id": id,
		"name": str(e.get("name", String(id).capitalize())),
		"kind": kind,
		"max_stack": BLOCK_STACK if kind == "block" else maxi(int(e.get("max_stack", 1 if single else 64)), 1),
		"hand": "any",
		"offhand": OFFHAND_KINDS.has(kind),
		"glyph": str(e.get("glyph", "")),
		"tags": PackedStringArray(e.get("tags", [])),
		"description": str(e.get("description", "")),
		"category": str(e.get("category", "")),
		"creative": bool(e.get("creative", false)),
		"model": str(e.get("model", "")),
		"colour": Color.html(str(e.get("colour", "#cccccc"))),
		"material": material,
		"gives": gives.map(func(m: Variant) -> int: return int(m)),
		"bulk": bool(e.get("bulk", false)),
		"slots": int(e.get("slots", 0)),
		"grid": int(e.get("grid", 2)),
		"smelter": bool(e.get("smelter", false)),
		"size": float(e.get("size", 0.0)),
		"reach": float(e.get("reach", 0.0)),
		"repeat": float(e.get("repeat", 0.2)),
		"range": float(e.get("range", 0.0)),
		"amounts": bool(e.get("amounts", false)),
		"light": e.get("light", {}),
		"height": float(e.get("height", 0.0)),
	}


static func has(id: StringName) -> bool:
	load_all()
	return _items.has(id)


## The item, or {} if there is none by that id.
static func get_def(id: StringName) -> Dictionary:
	load_all()
	return _items.get(id, {})


static func ids() -> Array[StringName]:
	load_all()
	return _order


static func max_stack(id: StringName) -> int:
	return int(get_def(id).get("max_stack", 64))


static func kind(id: StringName) -> String:
	return str(get_def(id).get("kind", ""))


## The item voxels of terrain material `m` come out as, or &"".
static func block_item(m: int) -> StringName:
	load_all()
	return _by_material.get(m, &"")


## The voxel value item `id` builds with.
static func value_of(id: StringName) -> int:
	var d := get_def(id)
	return VoxelRings.make_value(d.colour, int(d.material))


## What a stack is called on the HUD: its name, and a bucket what it holds.
static func label(s: ItemStack) -> String:
	if s == null:
		return "empty hand"
	var n: String = get_def(s.id).get("name", String(s.id))
	if kind(s.id) == "bucket":
		var units := int(s.data.get("units", 0))
		return "%s (%s)" % [n, "empty" if units <= 0 else "water"]
	return n


## "350 L", "2.4 m³": a count of litres.
static func litres(n: float) -> String:
	return "%d L" % roundi(n) if n < 1000.0 else "%.1f m³" % (n / 1000.0)
