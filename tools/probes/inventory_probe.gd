extends "res://tools/probes/probe.gd"
## The inventory's rules (Docs/Inventory.md), headless: tables, clicks, drags, crafting, smelting, kits, saving, and that the
## screen fits its window on every page.
##     godot --headless --path . --script res://tools/probes/inventory_probe.gd


func _a(area: StringName, i := 0) -> Dictionary:
	return Inventory.addr(area, i)


func _inv(creative := false) -> Inventory:
	var v := Inventory.new()
	v.creative = creative
	return v


func _n(v: Inventory, id: StringName) -> int:
	return v.count_of({"id": id, "tag": ""})


func _run() -> void:
	var gives := true
	for m in [1, 2, 3, 7, 8, 9, 10, 11, 12, 13]:
		gives = gives and ItemCatalog.block_item(m) != &""
	var reachable := {}
	for r: Dictionary in RecipeBook.all():
		reachable[r.output] = true
	for r: Dictionary in Smelting.recipes():
		reachable[r.output] = true
	var lost := ItemCatalog.ids().filter(func(id: StringName) -> bool:
		return not reachable.has(id) and not ItemCatalog.get_def(id).creative and ItemCatalog.get_def(id).gives.is_empty())
	check("every material dug is an item, every item can be had in survival", gives and lost.is_empty() and RecipeBook.all().size() == 17 and Smelting.recipes().size() == 4, "%s" % [lost])

	var v := _inv()
	v.add_item(ItemStack.make(&"rock", 9000))
	v.add_item(ItemStack.make(&"rock", 2000))
	var two: bool = v.hotbars[0][0].count == 9999 and v.hotbars[0][1].count == 1001
	v.right_click(_a(&"hotbar_0", 1))
	var half: bool = v.cursor.count == 501 and v.hotbars[0][1].count == 500
	v.begin_drag(MOUSE_BUTTON_LEFT)
	for i in 3:
		v.drag_touch(_a(&"main", i))
	v.finish_drag()
	var spread: bool = v.cursor == null and range(3).all(func(i: int) -> bool: return v.main[i].count == 167)
	v.left_click(_a(&"main", 0))
	v.double_click(_a(&"main", 0))
	check("stacks fill, halve, spread and gather", two and half and spread and v.cursor.count == 9999, "gathered %d" % v.cursor.count)
	v.return_cursor()
	check("nothing is lost by it", _n(v, &"rock") == 11000, "%d L" % _n(v, &"rock"))
	check("a drill does not go in the off-hand, rock does", not v.slot_accepts(_a(&"offhand"), ItemStack.make(&"hand_drill")) and v.slot_accepts(_a(&"offhand"), ItemStack.make(&"rock")), "")

	# Crafting: shape, station, shapeless, a backpack's contents kept.
	var c := _inv()
	c.add_item(ItemStack.make(&"rock", 1000))
	c.fill_grid(RecipeBook.by_name("Workbench"))
	var made: int = c.craft_grid_now([], true).made
	var bench := made == 1 and c.cursor.id == &"workbench" and _n(c, &"rock") == 600
	c.return_cursor()
	c.add_item(ItemStack.make(&"rock", 400))
	var no: bool = not c.fill_grid(RecipeBook.by_name("Furnace")).ok
	c.set_craft_size(3)
	c.fill_grid(RecipeBook.by_name("Furnace"))
	var far: int = c.craft_grid_now([], true).made
	var near: int = c.craft_grid_now([&"workbench"], true).made
	check("recipes: by hand, and only at the workbench", bench and no and far == 0 and near == 1 and c.cursor.id == &"furnace" and _n(c, &"rock") == 200, "%d L of rock left" % _n(c, &"rock"))
	c.return_cursor()
	for id: StringName in [&"glass", &"copper_ore", &"coal", &"iron_ore"]:
		c.add_item(ItemStack.make(id, 500))
	var tints := {}
	for n: String in ["Red glass", "Green glass", "Blue glass", "Violet glass"]:
		c.fill_grid(RecipeBook.by_name(n))
		tints[n] = c.grid_match().get("recipe", {}).get("output", &"")
	check("each tint of glass is its own mix", tints.values() == [&"red_glass", &"green_glass", &"blue_glass", &"violet_glass"], "%s" % [tints])
	c.clear_craft()
	c.backpack = null
	var bag := Inventory.make_backpack(&"small_backpack", [ItemStack.make(&"gold_ingot", 7)])
	c.set_slot(_a(&"hotbar_1", 0), bag)
	c.set_slot(_a(&"hotbar_1", 1), ItemStack.make(&"iron_ingot", 9))
	c.fill_grid(RecipeBook.by_name("Medium backpack"))
	c.craft_grid_now([&"workbench"], true)
	check("a bigger backpack keeps what was in the old one", c.cursor != null and c.cursor.id == &"medium_backpack" and c.cursor.contents.size() == 18 and c.cursor.contents[0].count == 7, "")

	# Smelting: fuel, time, a long gap at once, a full output.
	var f := Smelting.new_state(0.0)
	var slots := [ItemStack.make(&"iron_ore", 1000), ItemStack.make(&"coal", 60), null]
	Smelting.settle(f, slots, 12.0)
	var early: int = slots[2].count
	Smelting.settle(f, slots, 10000.0)
	check("a furnace smelts by the clock until its fire is out", early == 2 and slots[2].count == 8 and slots[0].count == 200 and slots[1].count == 10, "after 12 s %d, at last %d ingots, %d L of ore, %d of coal" % [early, slots[2].count, slots[0].count, slots[1].count])

	# Saved as the planet's save does.
	v.set_slot(_a(&"offhand"), ItemStack.make(&"bucket", 1, {"units": 123}))
	var w := _inv()
	w.from_dict(bytes_to_var(var_to_bytes(v.to_dict())))
	check("saved and back the same", w.to_dict() == v.to_dict() and w.offhands[0].data.units == 123, "")
	var kit := _inv(true)
	kit.seed_kit()
	check("nothing in a kit is unknown or in a slot it may not be in", kit.all_addrs().all(func(a: Dictionary) -> bool: return kit.slot_accepts(a, kit.get_slot(a))), "")

	# The screen: everything inside the window on every page.
	var out := PackedStringArray()
	for size: Vector2i in [Vector2i(1280, 800), Vector2i(1920, 1080), Vector2i(800, 500)]:
		var vp := SubViewport.new()
		vp.size = size
		root.add_child(vp)
		for creative: bool in [true, false]:
			var i := _inv(creative)
			i.seed_kit()
			for at: StringName in [&"", &"workbench", &"chest", &"furnace"]:
				if at == &"chest" or at == &"furnace":
					i.open_chest("1", Inventory._empty(27 if at == &"chest" else 3), "Chest", "furnace" if at == &"furnace" else "", at)
				var s := InventoryScreen.new()
				s.setup(i, null)
				vp.add_child(s)
				if at == &"workbench":
					s.open_station(at)
				for page: String in ["recipes", "creative", "help"]:
					s.show_page(page)
					await process_frame
					await process_frame
					for p: Control in [s._left, s._right, s._left_tabs, s._right_tabs, s._hint]:
						if p.is_visible_in_tree() and not Rect2(Vector2.ZERO, size).grow(1.0).encloses(p.get_global_rect()):
							out.append("%s %s %s %s: %s" % [size, at, page, p.name, p.get_global_rect()])
				s.free()
				i.close_chest()
		vp.free()
	check("the screen fits its window", out.is_empty(), "; ".join(out.slice(0, 4)))
