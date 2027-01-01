class_name RecipeBook
extends RefCounted
## Crafting recipes (Docs/Inventory.md), from data/recipes.json; ported from brickcity's RecipeBook. A recipe has a
## SHAPE (Minecraft's grid) or is a plain list (shapeless):
##
##   {"name": "Chest", "station": "workbench", "output": "chest", "count": 1,
##    "pattern": ["RRR", "R R", "RRR"], "key": {"R": {"item": "rock", "count": 50}}}
##   {"name": "Red glass", "inputs": {"glass": 100, "iron_ore": 20}, "output": "red_glass", "count": 100}
##
## `pattern`: rows of key letters, a space an empty cell (trimmed on load);
## `key`: letter -> {"item": id | "tag": tag, "count": n} -- a cell may need
## several of its item (materials count litres).
## `inputs` (shapeless): an item id or `#tag` and how many, in any cells.
## `station`: the station item that must stand within reach ("": by hand).
## `keep_contents`: the output (a backpack) keeps the input backpack's contents.
## `category`: one of CATEGORIES, else (or an unknown one) the output's.
##
## A recipe is a Dictionary: {name, inputs: [{id, tag, count}] (totals, the
## shape's too), station, output, count, keep_contents, category, grid (the
## smallest grid it fits: 2 or 3), shape: {} or {w, h, cells: [cell or
## null], signature}} -- a cell is {id, tag, count}.

## The categories of items and recipes (Docs/Inventory.md), in the order of
## their tabs: everyday things over the left panel, devices down its side.
const CATEGORIES := ["blocks", "materials", "tools", "stations"]
const TABLE := "res://data/recipes.json"
## Crafting grids: by hand 2x2, a station's `grid` (a crafting table 3x3).
const MAX_GRID := 3

static var _recipes: Array = []
static var _loaded := false


static func load_all(force := false) -> void:
	if _loaded and not force:
		return
	_loaded = true
	_recipes.clear()
	ItemCatalog.load_all()
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(TABLE))
	if not (parsed is Dictionary) or not (parsed.get("recipes") is Array):
		push_error("RecipeBook: %s has no \"recipes\" list" % TABLE)
		return
	for raw: Variant in parsed.recipes:
		var r := parse(raw)
		if r.is_empty():
			push_error("RecipeBook: a recipe not understood: %s" % [raw])
		else:
			_recipes.append(r)


static func all() -> Array:
	load_all()
	return _recipes


static func by_name(name: String) -> Dictionary:
	for r in all():
		if r.name == name:
			return r
	return {}


## One table entry as a recipe, or {} if it is not one (an unknown item or
## station, no inputs, a pattern bigger than 4x4).
static func parse(raw) -> Dictionary:
	if not (raw is Dictionary):
		return {}
	var out := StringName(str(raw.get("output", "")))
	if not ItemCatalog.has(out):
		return {}
	var station := StringName(str(raw.get("station", "")))
	if station != &"" and not ItemCatalog.has(station):
		return {}
	var inputs := []
	var shape := {}
	if raw.get("pattern") is Array and raw.get("key") is Dictionary:
		shape = _parse_shape(raw.pattern, raw.key)
		if shape.is_empty():
			return {}
		for c in shape.cells:
			if c != null:
				_add_total(inputs, c)
	elif raw.get("inputs") is Dictionary:
		for k in raw.inputs:
			var c := cell_of(str(k), int(raw.inputs[k]))
			if c.is_empty():
				return {}
			_add_total(inputs, c)
	if inputs.is_empty():
		return {}
	var grid := 2
	if not shape.is_empty():
		grid = maxi(2, maxi(int(shape.w), int(shape.h)))
	else:
		grid = maxi(2, ceili(sqrt(float(inputs.size()))))
	return {"name": str(raw.get("name", ItemCatalog.get_def(out).get("name", out))), "inputs": inputs,
			"station": station, "output": out, "count": maxi(int(raw.get("count", 1)), 1),
			"keep_contents": bool(raw.get("keep_contents", false)),
			"category": str(raw.category) if CATEGORIES.has(str(raw.get("category", ""))) else category_of_item(out),
			"grid": grid, "shape": shape}


## "wood" / "#stone" and a count as a cell {id, tag, count}, or {} if unknown.
static func cell_of(name: String, n: int) -> Dictionary:
	n = maxi(n, 1)
	if name.begins_with("#"):
		return {"id": &"", "tag": name.substr(1), "count": n}
	if ItemCatalog.has(StringName(name)):
		return {"id": StringName(name), "tag": "", "count": n}
	return {}


static func _add_total(inputs: Array, c: Dictionary) -> void:
	for t in inputs:
		if t.id == c.id and t.tag == c.tag:
			t.count = int(t.count) + int(c.count)
			return
	inputs.append({"id": c.id, "tag": c.tag, "count": int(c.count)})


static func _parse_shape(rows: Array, key: Dictionary) -> Dictionary:
	var keyed := {}
	for k in key:
		var v = key[k]
		var c := {}
		if v is Dictionary:
			c = cell_of(("#" + str(v.tag)) if v.has("tag") else str(v.get("item", "")), int(v.get("count", 1)))
		else:
			c = cell_of(str(v), 1)
		if c.is_empty():
			return {}
		keyed[str(k)] = c
	var h := rows.size()
	var w := 0
	for r in rows:
		w = maxi(w, str(r).length())
	var cells := []
	for y in h:
		var row := str(rows[y])
		for x in w:
			var ch := row[x] if x < row.length() else " "
			if ch == " " or ch == ".":
				cells.append(null)
			elif keyed.has(ch):
				cells.append((keyed[ch] as Dictionary).duplicate())
			else:
				return {}
	return trim_shape(w, h, cells)


## A shape without its empty outer rows and columns (zylanntest's trim), with
## its signature; {} if it has no cells or is bigger than 4x4.
static func trim_shape(w: int, h: int, cells: Array) -> Dictionary:
	var x0 := w
	var x1 := -1
	var y0 := h
	var y1 := -1
	for y in h:
		for x in w:
			if cells[y * w + x] != null:
				x0 = mini(x0, x)
				x1 = maxi(x1, x)
				y0 = mini(y0, y)
				y1 = maxi(y1, y)
	if x1 < 0:
		return {}
	var tw := x1 - x0 + 1
	var th := y1 - y0 + 1
	if tw > MAX_GRID or th > MAX_GRID:
		return {}
	var out := []
	for y in range(y0, y1 + 1):
		for x in range(x0, x1 + 1):
			out.append(cells[y * w + x])
	var s := {"w": tw, "h": th, "cells": out}
	s["signature"] = signature(s)
	return s


## "2x3:wood*12,_,..." -- two recipes may not share one (the editor checks).
static func signature(s: Dictionary) -> String:
	var parts := PackedStringArray()
	for c in s.cells:
		if c == null:
			parts.append("_")
		else:
			parts.append("%s*%d" % [("#" + str(c.tag)) if str(c.tag) != "" else str(c.id), int(c.count)])
	return "%dx%d:%s" % [int(s.w), int(s.h), ",".join(parts)]


## Does stack `s` count for input or cell `inp`?
static func takes(inp: Dictionary, s: ItemStack) -> bool:
	if s == null or s.is_empty():
		return false
	if str(inp.get("tag", "")) != "":
		return PackedStringArray(ItemCatalog.get_def(s.id).get("tags", [])).has(inp.tag)
	return s.id == inp.id


## The grid a recipe in a crafting grid of `n` matches, Minecraft's way: the
## items' layout (trimmed, mirrored left-right too) is the recipe's shape, or
## the items are exactly a shapeless recipe's inputs. Counts are not part of
## the match (a cell short is made up from what the player carries, 16.1).
## `grid` is n*n stacks or nulls, row by row. Returns {} or {"recipe": r,
## "need": [{"idx": [grid cells], "cell": {id, tag, count}}]} -- for a shape
## one grid cell an entry, for a list every grid cell holding that input.
## `prefer`: a recipe tried first (the one picked in the book).
static func match_grid(grid: Array, n: int, prefer: Dictionary = {}) -> Dictionary:
	var x0 := n
	var x1 := -1
	var y0 := n
	var y1 := -1
	var filled := []
	for y in n:
		for x in n:
			var s: ItemStack = grid[y * n + x]
			if s != null and not s.is_empty():
				x0 = mini(x0, x)
				x1 = maxi(x1, x)
				y0 = mini(y0, y)
				y1 = maxi(y1, y)
				filled.append(y * n + x)
	if filled.is_empty():
		return {}
	var w := x1 - x0 + 1
	var h := y1 - y0 + 1
	# The recipe picked in the book first: two lists of the same items (iron
	# ingots for a can, a sprinkler) are told apart by what was picked.
	var order := all()
	if not prefer.is_empty():
		order = [prefer] + all().filter(func(o: Dictionary) -> bool: return o.name != prefer.name)
	for r in order:
		if int(r.grid) > n:
			continue
		var sh: Dictionary = r.shape
		if not sh.is_empty():
			if int(sh.w) != w or int(sh.h) != h:
				continue
			for mirror in [false, true]:
				var need := []
				var ok := true
				for y in h:
					for x in w:
						var c = sh.cells[y * w + (w - 1 - x if mirror else x)]
						var gi := (y0 + y) * n + x0 + x
						var s: ItemStack = grid[gi]
						var empty := s == null or s.is_empty()
						if (c == null) != empty:
							ok = false
						elif c != null and not takes(c, s):
							ok = false
						elif c != null:
							need.append({"idx": [gi], "cell": c})
						if not ok:
							break
					if not ok:
						break
				if ok:
					return {"recipe": r, "need": need}
			continue
		# Shapeless: every item in the grid is one of the inputs, every input there.
		var need2 := []
		var used := {}
		var ok2 := true
		for inp in r.inputs:
			var idx := []
			for gi in filled:
				if takes(inp, grid[gi]):
					idx.append(gi)
					used[gi] = true
			if idx.is_empty():
				ok2 = false
				break
			need2.append({"idx": idx, "cell": inp})
		if ok2 and used.size() == filled.size():
			return {"recipe": r, "need": need2}
	return {}


## An item's category, one of CATEGORIES: its own `category` (in its table), else by its kind.
static func category_of_item(id: StringName) -> String:
	var d := ItemCatalog.get_def(id)
	if CATEGORIES.has(str(d.get("category", ""))):
		return str(d.category)
	match str(d.get("kind", "")):
		"block", "fluid":
			return "blocks"
		"digger", "scanner", "bucket", "backpack", "light":
			return "tools"
		"chest", "station":
			return "stations"
	return "materials"


## Item ids in the order of the categories, each category in the catalog's order.
static func by_category(ids: Array) -> Array:
	var out: Array = []
	for c: String in CATEGORIES:
		out.append_array(ids.filter(func(id: StringName) -> bool: return category_of_item(id) == c))
	return out


## An input in words: "48 Stone", "12 any ore".
static func input_name(inp: Dictionary) -> String:
	var what: String = ("any " + inp.tag) if str(inp.tag) != "" else str(ItemCatalog.get_def(inp.id).get("name", inp.id))
	return "%d %s" % [int(inp.count), what]


static func station_name(r: Dictionary) -> String:
	if r.station == &"":
		return "by hand"
	return "at a " + str(ItemCatalog.get_def(r.station).get("name", r.station)).to_lower()
