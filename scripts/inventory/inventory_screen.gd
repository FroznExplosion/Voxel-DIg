class_name InventoryScreen
extends Control
## The inventory screen (Docs/Inventory.md), ported from brickcity's: two Minecraft panels side by side, opened with Tab or
## I (E too on foot), by a right click on a chest, a workbench or a furnace.
##
##   left    survival: the recipe book (grey can be made now, red cannot; click one and it is laid in the grid);
##           creative: every item there is. A held stack put down on that list is deleted. "?": the controls.
##   right   the crafting grid and its result (a workbench: 3 x 3), a chest's slots, a furnace, or in the creative view
##           the bin; under it the worn backpack's slots, the two hotbars, the off-hand slots left of them, the quick
##           slot right.
##
## The rules are Inventory's, the input is here (`_fill_help` lists it all). The world keeps running: the host frees the
## mouse and holds the player; every key goes here while it is open (the search box takes typing while it has the focus).
##
## `setup(inv, host)` before adding it; `open_station(id)` for a crafting station. The host has `inventory_closed()`,
## `stations_near()`, `drop_from_player(stack)`, `furnace_state(key)`, `take_backpack(key)`.

const MIN_SLOT := 22.0
const MAX_SLOT := 52.0
## The fewest columns the left panel's grid has (it has what fits the panel).
const BOOK_COLS := 7
## A press that picked a stack up, held this long and let go on another slot,
## drops it there. Shorter is a click: Minecraft's click-and-carry.
const GRAB_MS := 180
## The hint line under the panels, in slots.
const HINT_H := 0.6
## Pages of the left panel that list items to take (the catalog).
const CATALOG_PAGES := ["creative"]
## The off-hand / quick slot column beside the hotbars, with its gap, in slots.
const HAND_COL := 1.3
## A tab's width, in slots (the tab rows over the panels).
const TAB_W := 1.05
## A tab's height on the panel's side, in slots.
const SIDE_H := 0.9
const TAB_ICONS := { "blocks": [&"rock"], "materials": [&"iron_ore"], "tools": [&"iron_drill"], "stations": [&"chest"] }
const TAB_NAMES := { "blocks": "Ground and glass", "materials": "Ore and metal", "tools": "Tools and backpacks",
	"stations": "Chests and stations", "all": "Everything", "help": "Controls" }
## Down the left panel's side.
const SIDE_TABS := ["help"]

## The recipe book shown (Bedrock's book tab) and its switch, kept between openings.
static var book_open := true
static var craftable_only := false
## Creative mode: the creative view or the survival one, as last chosen.
static var creative_view := true
## The creative list's category, as last chosen ("all": every item).
static var catalog_tab := "blocks"

var inv: Inventory
var host: Node
## What the left panel shows: "recipes", "creative" or "help".
var page := "recipes"
## The crafting station the screen was opened at (&"workbench", &"furnace",
## ...), or &"" (the plain inventory: every recipe).
var station: StringName = &""
## The category shown, "all" or one of RecipeBook.CATEGORIES: the creative
## list's in its view, else the recipe book's.
var book_tab: String:
	get:
		return catalog_tab if _catalog_on else _recipe_tab
	set(v):
		if _catalog_on:
			catalog_tab = v
		else:
			_recipe_tab = v
var _recipe_tab := "all"
## The recipe picked in the book ({} for none).
var picked: Dictionary = {}

## The creative view is on (creative mode only: `catalog_view`). A station and
## a furnace open in the survival view, whatever was last chosen.
var _catalog_on := false
## Shift held down and moved: the side it started on ("" none), slots done.
var _sweep_side := ""
var _swept := {}
## The last quick move: {kind, side}, for Shift + double click.
var _last_quick := {}
## The press that picked the held stack up: {slot, button, ms}.
var _grab := {}
var _wheel := 0.0
var _slots: Array[InvSlot] = []
var _slot_px := 36.0
var _unit := 2.0
var _font := 14
## Where the last mouse motion sent to the screen was (not the OS pointer).
var _mouse_at := Vector2(-1, -1)
var _built := false

var _row: HBoxContainer
var _left_col: VBoxContainer
var _left: McStyle.Box
var _left_tabs: HBoxContainer
var _side_tabs: VBoxContainer
var _tabs := {}
var _book_title: Label
var _search_row: HBoxContainer
var _search: LineEdit
var _toggle: McStyle.Toggle
var _book_scroll: ScrollContainer
var _book_grid: GridContainer
var _book_names: Array = []
var _creative_scroll: ScrollContainer
var _creative_grid: GridContainer
var _help_scroll: ScrollContainer
var _help_grid: GridContainer
var _hint: HintLine

var _right_col: VBoxContainer
var _right: McStyle.Box
var _right_tabs: HBoxContainer
var _book_btn: McStyle.Tab
var _creative_btn: McStyle.Tab
var _here_tab: McStyle.Tab
var _close: McStyle.Tab
var _chest_box: VBoxContainer
var _chest_title: Label
var _chest_grid: GridContainer
var _wear_btn: McStyle.IconButton
var _sort_btn: McStyle.IconButton
var _icon_btns: Array[McStyle.IconButton] = []
## The creative view's top: the backpack slot, a line, the bin.
var _creative_box: VBoxContainer
var _creative_pack: InvSlot
var _creative_note: Label
var _trash: InvSlot
var _craft_box: VBoxContainer
var _furnace_box: VBoxContainer
var _fire: FireView
var _farrow: ArrowView
var _furnace_out: InvSlot
var _craft_title: Label
var _backpack_slot: InvSlot
var _ingredients: GridContainer
## Grid cell -> the recipe cell the book's fill wanted there (what is missing
## shows as a ghost, red).
var _ghosts := {}
var _mid: Mid
var _result: InvSlot
var _craft_note: Label
var _inv_title: Label
var _no_pack: Label
var _hotbar_gap: Control
## Round four's hands: the off-hand column, the quick slot, and the gaps and
## pads that keep the storage over the hotbars.
var _off_slots: Array[InvSlot] = []
var _quick_slot: InvSlot
var _hand_gaps: Array[Control] = []
var _hand_pads: Array[Control] = []
## The storage: the worn backpack's slots (Docs/Inventory.md), rebuilt when
## the backpack changes.
var _storage_grid: GridContainer
var _storage_n := -1
var _tip: McStyle.Tooltip
var _cursor: CursorView


func setup(p_inv: Inventory, p_host: Node) -> void:
	inv = p_inv
	host = p_host


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	var dim := ColorRect.new()
	dim.color = Color(0.02, 0.02, 0.03, 0.6)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(dim)
	_build_content()
	_built = true
	get_viewport().size_changed.connect(_relayout)
	_relayout()


func _relayout() -> void:
	if _built:
		_on_relayout(get_viewport_rect().size)


## Opened at a crafting station (RMB on it): its recipes, its name over the
## crafting area, the furnace's flame at a furnace.
func open_station(id: StringName) -> void:
	station = id
	page = "recipes"
	_catalog_on = false
	book_open = true
	if not picked.is_empty() and not _fits_station(picked):
		picked = {}
	_set_grid_size()
	_rebuild_left(true)
	_refresh()
	_relayout()


func _build_content() -> void:
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	_row = HBoxContainer.new()
	_row.alignment = BoxContainer.ALIGNMENT_CENTER
	var page_col := VBoxContainer.new()
	page_col.add_theme_constant_override("separation", 0)
	page_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.add_child(page_col)
	page_col.add_child(_row)
	_hint = HintLine.new()
	page_col.add_child(_hint)
	_build_left()
	_build_right()
	_set_grid_size()
	_tip = McStyle.Tooltip.new()
	_tip.name = "Tip"
	add_child(_tip)
	_cursor = CursorView.new()
	_cursor.name = "HeldStack"
	_cursor.inv = inv
	add_child(_cursor)
	inv.changed.connect(_refresh)
	_catalog_on = inv.creative and creative_view and not _furnace_mode()
	show_page(_home_page())


# ---------------------------------------------------------------------------
# Building

func _build_left() -> void:
	_left_col = VBoxContainer.new()
	_left_col.add_theme_constant_override("separation", 0)
	_row.add_child(_left_col)
	_left_tabs = HBoxContainer.new()
	_left_col.add_child(_left_tabs)
	# The side tabs stand left of the panel: the row over it starts where it does.
	var corner := Control.new()
	corner.name = "Corner"
	corner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_left_tabs.add_child(corner)
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 0)
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_left_col.add_child(columns)
	_side_tabs = VBoxContainer.new()
	columns.add_child(_side_tabs)
	for key: String in RecipeBook.CATEGORIES + ["all"] + SIDE_TABS:
		var t := McStyle.Tab.new()
		t.side = key in SIDE_TABS
		t.name = "Tab_" + key
		t.tip = TAB_NAMES[key]
		if key == "all":
			t.glyph = "search"
		elif key == "help":
			t.glyph = "help"
		else:
			t.icon_id = _first_item(TAB_ICONS.get(key, []))
		t.pressed.connect(_on_left_tab.bind(key))
		@warning_ignore("incompatible_ternary")
		(_side_tabs if t.side else _left_tabs).add_child(t)
		_tabs[key] = t
	_left = McStyle.Box.new()
	_left.name = "RecipeBook"
	_left.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_left.gui_input.connect(_on_left_input)
	columns.add_child(_left)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	_left.add_child(v)
	_book_title = Label.new()
	_book_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	v.add_child(_book_title)
	_search_row = HBoxContainer.new()
	v.add_child(_search_row)
	_search = LineEdit.new()
	_search.name = "Search"
	_search.placeholder_text = "Search"
	_search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search.text_changed.connect(func(_t: String) -> void: _rebuild_left(true))
	_search_row.add_child(_search)
	_toggle = McStyle.Toggle.new()
	_toggle.name = "CraftableOnly"
	_toggle.tip = "Show craftable recipes only"
	_toggle.icon_id = _first_item([&"workbench"])
	_toggle.on = craftable_only
	_toggle.toggled.connect(func(on: bool) -> void:
		craftable_only = on
		_rebuild_left(true))
	_search_row.add_child(_toggle)
	_book_grid = _cell_grid(BOOK_COLS)
	_book_scroll = _scroll(_book_grid)
	v.add_child(_book_scroll)
	_creative_grid = _cell_grid(BOOK_COLS)
	for id in RecipeBook.by_category(ItemCatalog.ids()):
		_add_slot(_creative_grid, InvSlot.make(inv, {}, id))
	_creative_scroll = _scroll(_creative_grid)
	v.add_child(_creative_scroll)
	_help_grid = GridContainer.new()
	_help_grid.columns = 2
	_help_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_help_scroll = _scroll(_help_grid)
	v.add_child(_help_scroll)


func _build_right() -> void:
	_right_col = VBoxContainer.new()
	_right_col.add_theme_constant_override("separation", 0)
	_row.add_child(_right_col)
	_right_tabs = HBoxContainer.new()
	_right_tabs.alignment = BoxContainer.ALIGNMENT_END
	_right_col.add_child(_right_tabs)
	_creative_btn = McStyle.Tab.new()
	_creative_btn.name = "CreativeView"
	_creative_btn.glyph = "grid"
	_creative_btn.tip = "Creative inventory"
	_creative_btn.pressed.connect(set_view.bind(true))
	_right_tabs.add_child(_creative_btn)
	_here_tab = McStyle.Tab.new()
	_here_tab.name = "SurvivalView"
	_here_tab.pressed.connect(set_view.bind(false))
	_right_tabs.add_child(_here_tab)
	_book_btn = McStyle.Tab.new()
	_book_btn.name = "BookTab"
	_book_btn.glyph = "book"
	_book_btn.tip = "Recipe book: show / hide"
	_book_btn.pressed.connect(func() -> void:
		book_open = not book_open
		_refresh()
		_relayout())
	_right_tabs.add_child(_book_btn)
	var gap := Control.new()
	gap.custom_minimum_size.x = 6
	gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_right_tabs.add_child(gap)
	_close = McStyle.Tab.new()
	_close.name = "Close"
	_close.glyph = "close"
	_close.tip = "Close (E)"
	_close.pressed.connect(close_screen)
	_right_tabs.add_child(_close)

	_right = McStyle.Box.new()
	_right.name = "InventoryPanel"
	_right_col.add_child(_right)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	_right.add_child(v)

	_chest_box = VBoxContainer.new()
	_chest_box.add_theme_constant_override("separation", 2)
	var chead := HBoxContainer.new()
	_chest_title = Label.new()
	_chest_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_chest_title.clip_text = true
	chead.add_child(_chest_title)
	_wear_btn = _icon_button(chead, "WearBackpack", "", "Wear this backpack (yours is put down in its place)", _wear)
	_wear_btn.icon_id = _first_item([&"small_backpack"])
	_icon_button(chead, "SortChest", "sort", "Sort [R]", func() -> void: inv.sort_area(&"chest"))
	_icon_button(chead, "StackSame", "stack", "Put in what it already has some of [T] (not from the hotbars)",
			func() -> void: inv.stack_to_chest())
	_icon_button(chead, "PutAll", "put", "Put everything in (not from the hotbars)", func() -> void: inv.put_all())
	_icon_button(chead, "TakeAll", "take", "Take everything", func() -> void: inv.take_all())
	_chest_box.add_child(chead)
	_chest_grid = _cell_grid(Inventory.HOTBAR_SIZE)
	for i in Inventory.CHEST_SIZE:
		_add_slot(_chest_grid, InvSlot.make(inv, Inventory.addr(&"chest", i)))
	# Over the storage and the hotbars: padded as they are.
	var crow := HBoxContainer.new()
	crow.alignment = BoxContainer.ALIGNMENT_CENTER
	crow.add_theme_constant_override("separation", 0)
	crow.add_child(_pad())
	crow.add_child(_chest_grid)
	crow.add_child(_pad())
	_chest_box.add_child(crow)
	v.add_child(_chest_box)

	_creative_box = VBoxContainer.new()
	_creative_box.name = "Creative"
	_creative_box.add_theme_constant_override("separation", 4)
	var ctitle := Label.new()
	ctitle.text = "Creative Inventory"
	ctitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_creative_box.add_child(ctitle)
	var trow := HBoxContainer.new()
	_creative_pack = InvSlot.make(inv, Inventory.addr(&"backpack"))
	_creative_pack.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_add_slot(trow, _creative_pack)
	_creative_note = Label.new()
	_creative_note.text = "Put a held stack on the item list or in the bin to delete it."
	_creative_note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_creative_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_creative_note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_creative_note.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	trow.add_child(_creative_note)
	_trash = InvSlot.make(inv, Inventory.addr(&"trash"))
	_trash.name = "Trash"
	_trash.glyph = "trash"
	_trash.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_add_slot(trow, _trash)
	_creative_box.add_child(trow)
	v.add_child(_creative_box)

	# A furnace, Minecraft's: input over the flame over the fuel; the arrow; the output.
	_furnace_box = VBoxContainer.new()
	_furnace_box.name = "Furnace"
	_furnace_box.add_theme_constant_override("separation", 2)
	var ft := Label.new()
	ft.text = "Furnace"
	ft.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_furnace_box.add_child(ft)
	var frow := HBoxContainer.new()
	frow.alignment = BoxContainer.ALIGNMENT_CENTER
	frow.add_theme_constant_override("separation", 0)
	_furnace_box.add_child(frow)
	var fcol := VBoxContainer.new()
	fcol.add_theme_constant_override("separation", 0)
	frow.add_child(fcol)
	_add_slot(fcol, InvSlot.make(inv, Inventory.addr(&"chest", Smelting.INPUT)))
	_fire = FireView.new()
	fcol.add_child(_fire)
	_add_slot(fcol, InvSlot.make(inv, Inventory.addr(&"chest", Smelting.FUEL)))
	_farrow = ArrowView.new()
	_farrow.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	frow.add_child(_farrow)
	var fout := CenterContainer.new()
	_furnace_out = InvSlot.make(inv, Inventory.addr(&"chest", Smelting.OUTPUT))
	_furnace_out.name = "FurnaceOutput"
	_add_slot(fout, _furnace_out)
	frow.add_child(fout)
	v.add_child(_furnace_box)

	_craft_box = VBoxContainer.new()
	_craft_box.add_theme_constant_override("separation", 2)
	_craft_title = Label.new()
	_craft_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_craft_box.add_child(_craft_title)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 0)
	_craft_box.add_child(row)
	# The backpack worn, where Minecraft has the armour (Docs/Inventory.md).
	var bp := CenterContainer.new()
	_backpack_slot = InvSlot.make(inv, Inventory.addr(&"backpack"))
	_add_slot(bp, _backpack_slot)
	row.add_child(bp)
	var mid_box := HBoxContainer.new()
	mid_box.alignment = BoxContainer.ALIGNMENT_CENTER
	mid_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mid_box.add_theme_constant_override("separation", 0)
	row.add_child(mid_box)
	var ing_box := CenterContainer.new()
	mid_box.add_child(ing_box)
	_ingredients = _cell_grid(2)
	ing_box.add_child(_ingredients)
	_mid = Mid.new()
	_mid.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	mid_box.add_child(_mid)
	var res_box := CenterContainer.new()
	mid_box.add_child(res_box)
	_result = InvSlot.make(null, {}, &"")
	_result.name = "Result"
	_result.mc = true
	_result.show_count = 1
	_result.pressed.connect(_on_result_pressed)
	res_box.add_child(_result)
	# Balances the backpack slot, so the recipe sits in the middle.
	var sp2 := Control.new()
	sp2.name = "Balance"
	sp2.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(sp2)
	_craft_note = Label.new()
	_craft_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_craft_note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_craft_box.add_child(_craft_note)
	v.add_child(_craft_box)

	_inv_title = Label.new()
	_inv_title.text = "Inventory"
	_inv_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var ihead := HBoxContainer.new()
	ihead.add_child(_inv_title)
	_sort_btn = _icon_button(ihead, "SortStorage", "sort", "Sort the backpack [R]",
			func() -> void: inv.sort_area(&"main"))
	v.add_child(ihead)
	_no_pack = Label.new()
	_no_pack.text = "No backpack worn: put one in the backpack slot to carry more."
	_no_pack.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(_no_pack)
	_storage_grid = _cell_grid(Inventory.HOTBAR_SIZE)
	# The storage stands over the hotbars: padded as wide as the hand columns.
	var srow := HBoxContainer.new()
	srow.alignment = BoxContainer.ALIGNMENT_CENTER
	srow.add_theme_constant_override("separation", 0)
	srow.add_child(_pad())
	srow.add_child(_storage_grid)
	srow.add_child(_pad())
	v.add_child(srow)
	_rebuild_storage()
	_hotbar_gap = Control.new()
	_hotbar_gap.name = "HotbarGap"
	_hotbar_gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.add_child(_hotbar_gap)
	var hands := HBoxContainer.new()
	hands.name = "Hands"
	hands.alignment = BoxContainer.ALIGNMENT_CENTER
	hands.add_theme_constant_override("separation", 0)
	var offcol := VBoxContainer.new()
	offcol.name = "OffHand"
	offcol.add_theme_constant_override("separation", 3)
	for i in Inventory.OFFHAND_SIZE:
		var o := InvSlot.make(inv, Inventory.addr(&"offhand", i))
		_add_slot(offcol, o)
		_off_slots.append(o)
	hands.add_child(offcol)
	hands.add_child(_gap())
	var bars := VBoxContainer.new()
	bars.name = "Hotbars"
	bars.add_theme_constant_override("separation", 3)
	for area in [&"hotbar_1", &"hotbar_0"]:
		var g := _cell_grid(Inventory.HOTBAR_SIZE)
		for i in Inventory.HOTBAR_SIZE:
			_add_slot(g, InvSlot.make(inv, Inventory.addr(area, i)))
		bars.add_child(g)
	hands.add_child(bars)
	hands.add_child(_gap())
	var qcol := VBoxContainer.new()
	qcol.name = "Quick"
	qcol.add_theme_constant_override("separation", 3)
	qcol.alignment = BoxContainer.ALIGNMENT_END
	_quick_slot = InvSlot.make(inv, Inventory.addr(&"quick", 0))
	_add_slot(qcol, _quick_slot)
	hands.add_child(qcol)
	v.add_child(hands)


func _icon_button(row: Control, p_name: String, glyph: String, tip: String, act: Callable) -> McStyle.IconButton:
	var b := McStyle.IconButton.new()
	b.name = p_name
	b.glyph = glyph
	b.tip = tip
	b.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	b.pressed.connect(act)
	row.add_child(b)
	_icon_btns.append(b)
	return b


func _gap() -> Control:
	var g := Control.new()
	g.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hand_gaps.append(g)
	return g


func _pad() -> Control:
	var g := Control.new()
	g.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hand_pads.append(g)
	return g


func _cell_grid(cols: int) -> GridContainer:
	var g := GridContainer.new()
	g.columns = cols
	# Minecraft's slots touch: the bevel is the gap.
	g.add_theme_constant_override("h_separation", 0)
	g.add_theme_constant_override("v_separation", 0)
	return g


func _scroll(inner: Control) -> ScrollContainer:
	var sc := ScrollContainer.new()
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sc.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	sc.follow_focus = false
	# As tall as the inventory panel beside it (the row gives both its height).
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.add_child(inner)
	return sc


func _first_item(ids: Array) -> StringName:
	for id in ids:
		if id != &"" and ItemCatalog.has(id):
			return id
	return &""


## A clickable inventory (or creative catalog) slot.
func _add_slot(parent: Node, s: InvSlot) -> void:
	s.mc = true
	s.custom_minimum_size = Vector2(_slot_px, _slot_px)
	s.pressed.connect(_on_slot_pressed)
	s.hovered.connect(_on_slot_hovered)
	parent.add_child(s)
	_slots.append(s)


func _exit_tree() -> void:
	if inv != null and inv.changed.is_connected(_refresh):
		inv.changed.disconnect(_refresh)


# ---------------------------------------------------------------------------
# Pages

## The creative view: the item list beside the inventory (creative mode only).
func catalog_view() -> bool:
	return _catalog_on and inv.creative


## The left panel's page when nothing else is asked for.
func _home_page() -> String:
	return "creative" if catalog_view() else "recipes"


## The two view tabs. At a station the choice is for now only.
func set_view(creative: bool) -> void:
	_catalog_on = creative and inv.creative
	if station == &"" and not _furnace_mode():
		creative_view = _catalog_on
	if _catalog_on:
		# The grid goes out of sight: what is in it goes back.
		_drop(inv.clear_craft())
		_ghosts = {}
	show_page(_home_page())


func show_page(p: String) -> void:
	match p:
		"creative":
			_catalog_on = inv.creative
			page = "creative" if inv.creative else "recipes"
		"help":
			page = p
		_:
			# "storage", "craft", "recipes": the recipe book.
			page = "recipes"
			_catalog_on = false
	if p == "craft":
		book_open = true
	_rebuild_left(true)
	_refresh()
	_relayout()


func _on_left_tab(key: String) -> void:
	if key == "help":
		show_page(key)
		return
	# A search looks through everything: picking a category ends it.
	_search.text = ""
	_catalog_on = catalog_view()
	book_tab = key
	show_page(_home_page())


## The left panel's contents for the page: the recipe cells (rebuilt when
## other recipes show, or `force`), the creative catalog filtered by the search.
func _rebuild_left(force := false) -> void:
	if _book_grid == null:
		return
	var q := _search.text.strip_edges().to_lower()
	if page == "recipes":
		# Only the categories this book has recipes in.
		var has := {"all": true}
		for r in _smelt_recipes() if _furnace_mode() else RecipeBook.all():
			if _fits_station(r):
				has[r.category] = true
		if not has.has(book_tab):
			book_tab = "all"
		for c in RecipeBook.CATEGORIES:
			(_tabs[c] as Control).visible = has.has(c)
	elif page == "creative":
		for c in RecipeBook.CATEGORIES:
			(_tabs[c] as Control).visible = true
	# A search looks through every category.
	var tab := book_tab if q.is_empty() else "all"
	for key in _tabs:
		var t: McStyle.Tab = _tabs[key]
		t.on = (page == key) or ((page == "recipes" or page == "creative") and key == tab)
	_book_scroll.visible = page == "recipes"
	_creative_scroll.visible = page == "creative"
	_help_scroll.visible = page == "help"
	_search_row.visible = page != "help"
	_toggle.visible = page == "recipes"
	match page:
		"creative":
			_book_title.text = TAB_NAMES[tab] if tab != "all" else "All items"
			for s in _creative_grid.get_children():
				var slot := s as InvSlot
				slot.visible = (q.is_empty() or str(ItemCatalog.get_def(slot.item_id).get("name", "")).to_lower().contains(q)) \
						and (tab == "all" or RecipeBook.category_of_item(slot.item_id) == tab)
			return
		"help":
			_book_title.text = "Controls"
			_fill_help()
			return
	if _furnace_mode():
		_book_title.text = "Smeltable" if craftable_only else "Smelting recipes"
	else:
		_book_title.text = TAB_NAMES[tab] if tab != "all" else ("Craftable recipes" if craftable_only else "All recipes")
	var near := _near()
	var list := _book_recipes(near)
	var names: Array = []
	for r in list:
		names.append(r.name)
	if not force and names == _book_names:
		for c in _book_grid.get_children():
			var cell := c as InvSlot
			var r: Dictionary = cell.get_meta("r")
			cell.bad = not _can(r, near)
			cell.picked = not picked.is_empty() and picked.name == r.name
			cell.queue_redraw()
		return
	_book_names = names
	for c in _book_grid.get_children():
		_book_grid.remove_child(c)
		c.queue_free()
	for r in list:
		var cell := InvSlot.make(null, {}, r.output)
		cell.name = "Recipe_" + str(r.name).validate_node_name()
		cell.mc = true
		cell.unit = _unit
		cell.show_count = int(r.count)
		cell.custom_minimum_size = Vector2(_slot_px, _slot_px)
		cell.bad = not _can(r, near)
		cell.picked = not picked.is_empty() and picked.name == r.name
		cell.set_meta("recipe", r.name)
		cell.set_meta("r", r)
		cell.pressed.connect(func(_s: InvSlot, _b: int, _sh: bool, _d: bool) -> void: _pick(r))
		_book_grid.add_child(cell)


## The recipes the book shows: those of this station (a crafting table: by
## hand and its own; another station: its own; the plain inventory: all),
## in the tab, matching the search, craftable only if the switch says so;
## what can be made first (Bedrock's).
func _book_recipes(near: Array) -> Array:
	var q := _search.text.strip_edges().to_lower()
	var can: Array = []
	var cannot: Array = []
	for r in (_smelt_recipes() if _furnace_mode() else RecipeBook.all()):
		if not _fits_station(r):
			continue
		if q.is_empty() and book_tab != "all" and r.category != book_tab:
			continue
		if not q.is_empty() and not str(r.name).to_lower().contains(q):
			continue
		var ok := _can(r, near)
		if craftable_only and not ok:
			continue
		(can if ok else cannot).append(r)
	return _grouped(can) + _grouped(cannot)


## Recipes with those of one category together, else in their order.
func _grouped(list: Array) -> Array:
	var out: Array = []
	for c in RecipeBook.CATEGORIES:
		out.append_array(list.filter(func(r): return r.category == c))
	return out


## The furnace's recipes in the book's shape: one input, its `take`.
func _smelt_recipes() -> Array:
	var out: Array = []
	for sr in Smelting.recipes():
		out.append({"name": sr.name, "inputs": [{"id": sr.input, "tag": "", "count": int(sr.take)}],
				"station": &"furnace", "output": sr.output, "count": int(sr.count),
				"category": RecipeBook.category_of_item(sr.output), "smelt": true, "time": float(sr.time)})
	return out


## Can `r` be made now: a smelting recipe if enough of its input is carried.
func _can(r: Dictionary, near: Array) -> bool:
	if r.get("smelt", false):
		return inv.count_of(r.inputs[0]) >= int(r.inputs[0].count)
	return inv.can_craft(r, near)


## The screen is a furnace's (its three slots are the borrowed chest's).
func _furnace_mode() -> bool:
	return not inv.chest_key.is_empty() and inv.chest_rules == "furnace"


func _fits_station(r: Dictionary) -> bool:
	if r.get("smelt", false):
		return true
	if station == &"":
		return true
	# A crafting table (or what counts as one, a workshop table): by hand,
	# the workbench's and its own.
	if station == &"workbench":
		return r.station in [&"", &"workbench"]
	return r.station == station


func _near() -> Array:
	return host.stations_near() if host != null and host.has_method("stations_near") else []


## The recipe book cell of recipe `name` (the gate clicks it), or null.
func recipe_cell(recipe_name: String) -> InvSlot:
	for c in _book_grid.get_children():
		if c.has_meta("recipe") and str(c.get_meta("recipe")) == recipe_name and not c.is_queued_for_deletion():
			return c as InvSlot
	return null


func result_slot() -> InvSlot:
	return _result


func _pick(r: Dictionary) -> void:
	if r.get("smelt", false):
		# Bedrock's furnace book: what you carry of the input goes on top.
		inv.fill_slot(Inventory.addr(&"chest", Smelting.INPUT), r.inputs[0].id)
		return
	picked = r
	inv.grid_prefer = r
	# Bedrock's fill: the recipe laid in the grid from what is carried.
	var res := inv.fill_grid(r)
	_drop(res.left)
	_ghosts = res.ghosts
	_rebuild_left()
	_show_picked()


## The grid as big as here allows: by hand 2x2, a station its `grid`.
func _grid_n() -> int:
	if station == &"" or _furnace_mode():
		return 2
	return clampi(int(ItemCatalog.get_def(station).get("grid", 2)), 2, RecipeBook.MAX_GRID)


func _set_grid_size() -> void:
	var n := _grid_n()
	if n != inv.craft_n:
		_drop(inv.set_craft_size(n))
		_ghosts = {}
	_rebuild_grid()


## The grid's slots, craft_n x craft_n, real slots (area "craft").
func _rebuild_grid() -> void:
	if _ingredients == null:
		return
	var n := inv.craft_n
	if _ingredients.columns == n and _ingredients.get_child_count() == n * n:
		return
	for c in _ingredients.get_children():
		_slots.erase(c)
		_ingredients.remove_child(c)
		c.queue_free()
	_ingredients.columns = n
	for i in n * n:
		var g := InvSlot.make(inv, Inventory.addr(&"craft", i))
		g.name = "Grid%d" % i
		_add_slot(_ingredients, g)
	_set_slot_size()


func _drop(stacks: Array) -> void:
	for s in stacks:
		if s != null and host != null and host.has_method("drop_from_player"):
			host.drop_from_player(s)


# ---------------------------------------------------------------------------
# The crafting area

func _station_title() -> String:
	match station:
		&"":
			return "Crafting"
		&"workbench":
			return "Crafting Table"
	return str(ItemCatalog.get_def(station).get("name", station))


## The crafting area from the grid (Docs/Inventory.md): the recipe the
## grid's layout makes is the result; a cell short of its count (with what is
## carried) is red; the picked recipe's empty cells show what goes there.
func _show_picked() -> void:
	_rebuild_grid()
	var near := _near()
	var m := inv.grid_match()
	var lack: PackedStringArray = inv.grid_lack(m, near)
	var ok := not m.is_empty() and lack.is_empty()
	for i in _ingredients.get_child_count():
		var g := _ingredients.get_child(i) as InvSlot
		var st: ItemStack = inv.craft_grid[i]
		g.ghost = &""
		g.bad = false
		if _ghosts.has(i):
			var c: Dictionary = _ghosts[i]
			var have := st.count if st != null else 0
			if st == null:
				g.ghost = c.id if str(c.tag) == "" else _tag_example(c.tag)
			g.bad = have < int(c.count) and inv.count_carried(c) < int(c.count) - have
		g.queue_redraw()
	if m.is_empty():
		_result.item_id = &""
	else:
		_result.item_id = m.recipe.output
		_result.show_count = int(m.recipe.count)
	_result.bad = not m.is_empty() and not ok
	_result.queue_redraw()
	_mid.furnace = false
	_mid.lit = ok
	_mid.queue_redraw()
	_craft_note.remove_theme_color_override("font_color")
	if not picked.is_empty() and int(picked.grid) > inv.craft_n:
		_craft_note.text = "%s needs a workbench: put one down and right-click it" % picked.name
		_craft_note.add_theme_color_override("font_color", Color("a02020"))
	elif ok:
		_craft_note.text = "Click the result: onto the cursor  ·  Shift-click: as many as you can"
	elif not m.is_empty():
		_craft_note.text = "Needs " + ", ".join(lack)
		_craft_note.add_theme_color_override("font_color", Color("a02020"))
	else:
		_craft_note.text = "Put items in the grid, or pick a recipe in the book." if book_open \
				else "Put items in the grid (the book tab shows the recipes)."


func _on_result_pressed(_s: InvSlot, button: int, shift: bool, _double: bool) -> void:
	if button == MOUSE_BUTTON_MIDDLE:
		return
	craft_grid(shift)


## Make what the grid shows: onto the cursor (Minecraft's click), or `all`
## (Shift-click) as many as can be, into the inventory; what does not fit is
## thrown in front of the player. How many were made.
func craft_grid(all := false) -> int:
	var res := inv.craft_grid_now(_near(), not all, all)
	_drop(res.left)
	return int(res.made)


## Make recipe `r` straight from what is carried (no grid; kept for scripts).
func craft(r: Dictionary, all := false) -> int:
	var res := inv.craft(r, _near(), all)
	_drop(res.left)
	return int(res.made)


## An item with tag `tag`, to draw for a "#tag" ingredient.
func _tag_example(tag: String) -> StringName:
	for id in ItemCatalog.ids():
		if PackedStringArray(ItemCatalog.get_def(id).get("tags", [])).has(tag):
			return id
	return &""


# ---------------------------------------------------------------------------
# Refresh

## The storage grid as big as the worn backpack (none: no slots).
func _rebuild_storage() -> void:
	var n := inv.area_size(&"main")
	if n == _storage_n:
		return
	_storage_n = n
	for c in _storage_grid.get_children():
		_slots.erase(c)
		_storage_grid.remove_child(c)
		c.queue_free()
	for i in n:
		_add_slot(_storage_grid, InvSlot.make(inv, Inventory.addr(&"main", i)))
	_set_slot_size()


func _refresh() -> void:
	if _cursor == null:
		return
	if _catalog_on and not inv.creative or page in CATALOG_PAGES and not inv.creative:
		# The world went to survival with the screen open.
		show_page("recipes")
		return
	var n0 := _storage_n
	_rebuild_storage()
	var furnace := _furnace_mode()
	var chest := not inv.chest_key.is_empty() and not furnace
	_chest_box.visible = chest
	_furnace_box.visible = furnace
	var catalog := catalog_view()
	_craft_box.visible = not chest and not furnace and not catalog
	_creative_box.visible = not chest and not furnace and catalog
	_left_col.visible = catalog or (book_open and not chest)
	_book_btn.visible = not chest and not catalog
	_creative_btn.visible = inv.creative
	_creative_btn.on = catalog
	_here_tab.on = not catalog
	_wear_btn.visible = chest and ItemCatalog.kind(inv.chest_item) == "backpack" and host != null \
			and host.has_method("take_backpack")
	_sort_btn.visible = _storage_n > 0
	_storage_grid.visible = _storage_n > 0
	_no_pack.visible = _storage_n <= 0
	_chest_title.text = inv.chest_title
	_craft_title.text = _station_title()
	if furnace:
		_here_tab.icon_id = _first_item([&"furnace"])
		_here_tab.tip = inv.chest_title
	elif chest:
		_here_tab.icon_id = _first_item([&"chest"])
		_here_tab.tip = inv.chest_title
	else:
		_here_tab.icon_id = _first_item([station, &"workbench"])
		_here_tab.tip = _craft_title.text if station != &"" else ("Survival inventory: crafting" if inv.creative else "Inventory")
	_here_tab.queue_redraw()
	for s in _slots:
		if not s.addr.is_empty():
			var a: Dictionary = s.addr
			if a.area == &"chest":
				# A backpack put down has fewer slots than a chest.
				s.visible = int(a.index) < inv.area_size(&"chest")
			# The main hand's slot (the quick slot while it is out), the
			# active off-hand slot.
			match a.area:
				&"offhand":
					s.selected = int(a.index) == inv.active_offhand
					s.modulate = Color.WHITE if inv.offhand_up else Color(1, 1, 1, 0.7)
				&"quick":
					s.selected = inv.quick_out
				_:
					s.selected = a.area == inv.hotbar_area() and a.index == inv.active_slot and not inv.quick_out
		s.queue_redraw()
	if not chest or catalog:
		_rebuild_left()
	if not chest and not furnace and not catalog:
		_show_picked()
	if inv.cursor == null:
		_grab = {}
	_cursor.visible = inv.cursor != null
	_cursor.queue_redraw()
	_update_tip()
	if n0 != _storage_n:
		_relayout()        # a backpack on or off: other rows, other slot size


# ---------------------------------------------------------------------------
# The name beside the mouse

func _process(_delta: float) -> void:
	_update_tip()
	_hint.say(_hints())
	if _furnace_mode() and host != null and host.has_method("furnace_state"):
		var pr := Smelting.progress(host.furnace_state(inv.chest_key), inv.chest_slots)
		if not is_equal_approx(pr.x, _farrow.frac) or not is_equal_approx(pr.y, _fire.frac):
			_farrow.frac = pr.x
			_fire.frac = pr.y
			_farrow.queue_redraw()
			_fire.queue_redraw()


func _update_tip() -> void:
	if _tip == null or get_viewport() == null:
		return
	var c: Control = get_viewport().gui_get_hovered_control()
	var lines: Array = [] if inv.cursor != null else tip_lines(c)
	var at := _mouse_at if _mouse_at.x >= 0.0 else get_viewport().get_mouse_position()
	_tip.font_size = _font
	_tip.show_lines(lines, at, get_viewport().get_visible_rect())


## What the tooltip says over control `c`: [[text, colour], ...]; [] for none.
func tip_lines(c: Control) -> Array:
	if c == null or not c.is_visible_in_tree() or not is_ancestor_of(c):
		return []
	if c is McStyle.Tab:
		var tb := c as McStyle.Tab
		return [] if tb.tip.is_empty() else [[tb.tip, McStyle.TIP_NAME]]
	if c is McStyle.IconButton:
		return [[(c as McStyle.IconButton).tip, McStyle.TIP_NAME]]
	if c is McStyle.Toggle:
		var tg := c as McStyle.Toggle
		return [[tg.tip, McStyle.TIP_NAME], ["On" if tg.on else "Off", McStyle.TIP_GREY]]
	if not (c is InvSlot):
		return []
	var s := c as InvSlot
	var near := _near()
	if s.has_meta("r") and (s.get_meta("r") as Dictionary).get("smelt", false):
		var sr: Dictionary = s.get_meta("r")
		var inp: Dictionary = sr.inputs[0]
		var nm := str(ItemCatalog.get_def(inp.id).get("name", inp.id))
		var have := inv.count_of(inp)
		var lines: Array = [[str(sr.name) + ("  x%d" % int(sr.count) if int(sr.count) > 1 else ""), McStyle.TIP_NAME],
				["Smelts %d %s in %s s" % [int(inp.count), nm, str(sr.time)], McStyle.TIP_GREY]]
		if have < int(inp.count):
			lines.append(["Needs %d more %s" % [int(inp.count) - have, nm], McStyle.TIP_RED])
		else:
			lines.append(["Click: put your %s in the furnace" % nm, Color("8080ff")])
		return lines
	if s.has_meta("r"):
		var r: Dictionary = s.get_meta("r")
		var out: Array = [[str(r.name) + ("  x%d" % int(r.count) if int(r.count) > 1 else ""), McStyle.TIP_NAME]]
		if r.station != &"":
			out.append(["Made " + RecipeBook.station_name(r), McStyle.TIP_GREY])
		for m in inv.missing(r, near):
			out.append(["Needs " + m, McStyle.TIP_RED])
		return out
	if s == _result:
		var m := inv.grid_match()
		if m.is_empty():
			return []
		var lack := inv.grid_lack(m, near)
		var mr: Dictionary = m.recipe
		var out3: Array = [[str(mr.name) + ("  x%d" % int(mr.count) if int(mr.count) > 1 else ""), McStyle.TIP_NAME]]
		if lack.is_empty():
			out3.append(["Click: onto the cursor  ·  Shift-click: craft all", McStyle.TIP_GREY])
		for l in lack:
			out3.append(["Needs " + l, McStyle.TIP_RED])
		return out3
	if not s.addr.is_empty() and s.addr.area == &"craft" and s.stack() == null and _ghosts.has(int(s.addr.index)):
		var gc: Dictionary = _ghosts[int(s.addr.index)]
		var gname: String = ("Any " + gc.tag) if str(gc.tag) != "" else str(ItemCatalog.get_def(gc.id).get("name", gc.id))
		return [[gname, McStyle.TIP_NAME], ["Needs %d here (or carried)" % int(gc.count), McStyle.TIP_RED]]
	if s.has_meta("input"):
		var inp: Dictionary = s.get_meta("input")
		var have := inv.count_of(inp)
		var nm: String = ("Any " + inp.tag) if inp.tag != "" else str(ItemCatalog.get_def(inp.id).get("name", inp.id))
		return [[nm, McStyle.TIP_NAME], ["Needs %d  ·  you have %d" % [int(inp.count), have],
				McStyle.TIP_GREY if have >= int(inp.count) else McStyle.TIP_RED]]
	var st := s.stack()
	if s == _trash:
		if inv.trash.is_empty():
			return [["Bin", McStyle.TIP_NAME], ["A held stack put here is deleted", McStyle.TIP_GREY],
					["Shift-click: delete everything you carry", McStyle.TIP_RED]]
		return [["Bin: " + (ItemCatalog.label(st) if inv.trash.size() == 1 else "%d stacks" % inv.trash.size()),
				McStyle.TIP_NAME], ["Click: take back what was deleted last", McStyle.TIP_GREY],
				["Shift-click: delete everything you carry", McStyle.TIP_RED]]
	if st == null:
		if s == _backpack_slot or s == _creative_pack:
			return [["Backpack slot", McStyle.TIP_NAME], ["Wear a backpack here to carry more", McStyle.TIP_GREY]]
		if s in _off_slots:
			return [["Off-hand %d" % (int(s.addr.index) + 1), McStyle.TIP_NAME],
					["C over an item puts it here; C in play raises it", McStyle.TIP_GREY]]
		if s == _quick_slot:
			return [["Quick slot", McStyle.TIP_NAME],
					["B over an item puts it here; B in play takes it out", McStyle.TIP_GREY]]
		if _furnace_mode() and not s.addr.is_empty() and s.addr.area == &"chest":
			match int(s.addr.index):
				Smelting.INPUT:
					return [["Smelt", McStyle.TIP_NAME], ["Ore or sand", McStyle.TIP_GREY]]
				Smelting.FUEL:
					return [["Fuel", McStyle.TIP_NAME], ["Coal", McStyle.TIP_GREY]]
				Smelting.OUTPUT:
					return [["Result", McStyle.TIP_NAME], ["What is smelted comes out here", McStyle.TIP_GREY]]
		return []
	var out2: Array = [[ItemCatalog.label(st), McStyle.TIP_NAME]]
	var d := ItemCatalog.get_def(st.id)
	if str(d.get("kind", "")) == "block":
		out2.append([ItemCatalog.litres(st.count), McStyle.TIP_GREY])
	for line in _wrap(str(d.get("description", "")), 40):
		out2.append([line, McStyle.TIP_GREY])
	# What is in a backpack, without opening it.
	var inside: Array = st.contents.filter(func(e): return e != null)
	for i in mini(inside.size(), 5):
		out2.append(["%s  x%d" % [ItemCatalog.label(inside[i]), int(inside[i].count)], Color("8080ff")])
	if inside.size() > 5:
		out2.append(["and %d more" % (inside.size() - 5), Color("8080ff")])
	return out2


# ---------------------------------------------------------------------------
# What the buttons do: the line under the panels, the "?" page

## What can be done where the pointer is, most useful first (HintLine leaves
## out what does not fit), for the device in use.
func _hints() -> PackedStringArray:
	var at := _pointer()
	var s := _slot_at(at)
	var held := inv.cursor != null
	var out := PackedStringArray()
	var add := func(keys: String, what: String) -> void: out.append("%s: %s" % [keys, what])
	if held and (_over_catalog(at) or s == _trash):
		add.call("Click", "delete")
		add.call("Right-click", "delete one")
	elif held and not _panels().has_point(at):
		add.call("Click", "throw out")
		add.call("Right-click", "throw one")
	elif held:
		add.call("Click", "put down")
		if s != null and Inventory.is_backpack(s.stack()) and not Inventory.is_backpack(inv.cursor):
			add.call("Right-click", "into the backpack")
		else:
			add.call("Right-click", "one")
		add.call("Drag", "spread")
	elif s == _trash and s != null:
		add.call("Click", "take back")
		add.call("Shift-click", "delete everything")
	elif s != null and s.addr.is_empty():
		add.call("Click", "take a stack")
		add.call("Right-click", "one")
		add.call("Shift-click", "into the chest" if inv.is_open_box() else "into the inventory")
		add.call("1-9", "hotbar slot")
	elif s != null and s.stack() != null:
		add.call("Click", "take")
		add.call("Right-click", "half")
		add.call("Shift-click", "move")
		add.call("Double-click", "gather")
		add.call("1-9", "hotbar slot")
		add.call("Q", "throw one")
	if held:
		add.call("Esc", "put back")
	else:
		if inv.is_open_box():
			add.call("T", "stack the same")
		add.call("R", "sort")
		add.call("E", "close")
	return out


func _fill_help() -> void:
	for c in _help_grid.get_children():
		_help_grid.remove_child(c)
		c.queue_free()
	var rows: Array = [
		["Click", "take or put a stack; double: gather the same"],
		["Right-click", "take half, or put one"],
		["Shift-click", "move to the other side; double: all of that item"],
		["Drag a held stack", "spread it evenly (right button: one in each)"],
		["Shift + drag", "move every slot passed"],
		["Wheel", "one to the other side, or back"],
		["1-9", "swap with that hotbar slot (Shift: the other bar)"],
		["C / B", "swap with the off-hand / the quick slot"],
		["Q", "throw one out (Ctrl: the stack)"],
		["Click outside", "throw the held stack out"],
		["R", "sort"],
		["T", "stack the same into the chest"],
		["Esc", "put a held stack back, else close"],
		["Ctrl + F", "search"],
		["Right-click a backpack", "put the held stack in it"],
	]
	if inv.creative:
		rows.append(["Creative", "put a held stack on the item list to delete it; the bin gives the last one back"])
		rows.append(["Middle-click", "a full copy; dragged: a full stack in each slot"])
		rows.append(["Delete", "delete the slot under the mouse"])
	for r in rows:
		for i in 2:
			var l := Label.new()
			l.text = r[i]
			l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			l.vertical_alignment = VERTICAL_ALIGNMENT_TOP
			l.size_flags_vertical = Control.SIZE_FILL
			_help_grid.add_child(l)
	_size_help()


func _size_help() -> void:
	var cells := _help_grid.get_children()
	for i in cells.size():
		(cells[i] as Control).custom_minimum_size.x = roundf(_slot_px * (3.0 if i % 2 == 0 else 5.4))


static func _wrap(text: String, width: int) -> PackedStringArray:
	var out := PackedStringArray()
	var line := ""
	for w in text.split(" ", false):
		if not line.is_empty() and line.length() + 1 + w.length() > width:
			out.append(line)
			line = w
		else:
			line = w if line.is_empty() else line + " " + w
	if not line.is_empty():
		out.append(line)
	return out


# ---------------------------------------------------------------------------
# Mouse

func _on_slot_hovered(s: InvSlot) -> void:
	if inv.is_dragging() and not s.addr.is_empty():
		inv.drag_touch(s.addr)


func _on_slot_pressed(s: InvSlot, button: int, shift: bool, double: bool) -> void:
	if s.addr.is_empty():
		_creative_press(s, button, shift, double)
		return
	var a: Dictionary = s.addr
	if a.area == &"trash":
		_trash_press(button, shift)
		return
	if button == MOUSE_BUTTON_MIDDLE:
		if not inv.creative:
			return
		if inv.cursor != null:
			inv.begin_drag(button)
			inv.drag_touch(a)
		elif s.stack() != null:
			var t := s.stack()
			inv.cursor = ItemStack.make(t.id, ItemCatalog.max_stack(t.id), t.data)
			inv.changed.emit()
		return
	if button == MOUSE_BUTTON_LEFT and shift:
		if double and not _last_quick.is_empty() and _last_quick.side == inv.side(a):
			inv.move_all_like(_last_quick.kind, _last_quick.side)
			return
		var st := s.stack()
		_last_quick = {} if st == null else {"kind": ItemStack.make(st.id, 1, st.data), "side": inv.side(a)}
		_sweep_side = inv.side(a)
		_swept = {}
		_sweep(a)
	elif button == MOUSE_BUTTON_LEFT and double and (inv.cursor == null or s.stack() == null):
		inv.double_click(a)
	elif inv.cursor == null or (s.stack() != null and not s.stack().same_kind(inv.cursor)) \
			or not inv.slot_accepts(a, inv.cursor):
		# Nothing held, or a different item there: a plain click (pick up,
		# swap). Only a slot the held stack could go into starts a drag.
		var empty := inv.cursor == null
		if button == MOUSE_BUTTON_LEFT:
			inv.left_click(a)
		else:
			inv.right_click(a)
		if empty and inv.cursor != null:
			_grab = {"slot": s, "button": button, "ms": Time.get_ticks_msec()}
	else:
		inv.begin_drag(button)
		inv.drag_touch(a)


## Shift held and moved: slot `a` quick-moved, once a sweep, only on the side
## the sweep began on (or it would send back what it just brought).
func _sweep(a: Dictionary) -> void:
	var k := "%s:%d" % [a.area, a.index]
	if a.area == &"trash" or _swept.has(k) or inv.side(a) != _sweep_side:
		return
	_swept[k] = true
	inv.shift_click(a)


## A press on an item of the catalog. With a stack held it is deleted, as
## anywhere on the panel; right on the same item: one more.
func _creative_press(s: InvSlot, button: int, shift: bool, double: bool) -> void:
	var id := s.item_id
	var cap := ItemCatalog.max_stack(id)
	if inv.cursor != null:
		var same := inv.cursor.id == id
		if double and same or button == MOUSE_BUTTON_MIDDLE:
			return          # the second press of a double click: the stack stays
		if button == MOUSE_BUTTON_RIGHT and same and inv.cursor.count < cap:
			inv.cursor.count += 1
			inv.changed.emit()
		else:
			inv.destroy_cursor(button == MOUSE_BUTTON_RIGHT)
		return
	if shift:
		inv.give(ItemStack.make(id, cap))
		return
	inv.cursor = ItemStack.make(id, 1 if button == MOUSE_BUTTON_RIGHT else cap)
	inv.changed.emit()
	_grab = {"slot": s, "button": button, "ms": Time.get_ticks_msec()}


func _trash_press(button: int, shift: bool) -> void:
	if inv.cursor != null:
		inv.destroy_cursor(button == MOUSE_BUTTON_RIGHT)
	elif shift:
		inv.destroy_all()
	elif button == MOUSE_BUTTON_LEFT:
		inv.untrash()


## The catalog is what the left panel shows, and `at` is on it.
func _over_catalog(at: Vector2) -> bool:
	return page in CATALOG_PAGES and _left.is_visible_in_tree() and _left.get_global_rect().has_point(at)


## A press on the left panel beside its slots.
func _on_left_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and mb.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT] \
			and page in CATALOG_PAGES and inv.cursor != null:
		inv.destroy_cursor(mb.button_index == MOUSE_BUTTON_RIGHT)


## Both panels and what is between them: a held stack put down past this is
## thrown into the world.
func _panels() -> Rect2:
	var r := _right_col.get_global_rect()
	return r.merge(_left_col.get_global_rect()) if _left_col.is_visible_in_tree() else r


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and mb.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT] \
			and inv.cursor != null and not _panels().has_point(_mouse_at):
		_drop([inv.take_from_cursor(mb.button_index == MOUSE_BUTTON_LEFT)])


## Drag and drop: the press that picked the stack up let go at `at`. On its own
## slot, on nothing, on a slot that does not take it: it stays held.
func _let_go(at: Vector2, from: InvSlot) -> void:
	var s := _slot_at(at)
	if s == from and s != null:
		return
	if s == _trash and s != null or _over_catalog(at):
		inv.destroy_cursor()
	elif s != null and not s.addr.is_empty() and inv.slot_accepts(s.addr, inv.cursor):
		var held := inv.cursor
		inv.left_click(s.addr)
		# What stood there goes to the slot the dragged one left.
		var home := inv.cursor_from
		if inv.cursor != null and inv.cursor != held and not home.is_empty() and inv.get_slot(home) == null \
				and inv.slot_accepts(home, inv.cursor):
			inv.left_click(home)


## The backpack put down that is open: worn (yours stands in its place).
func _wear() -> void:
	if host != null and host.has_method("take_backpack"):
		host.take_backpack(inv.chest_key)


## Where the pointer is: the last motion sent here, else the OS's.
func _pointer() -> Vector2:
	return _mouse_at if _mouse_at.x >= 0.0 else get_viewport().get_mouse_position()


## The slot showing address `a`, or null.
func _slot_for(a: Dictionary) -> InvSlot:
	for s in _slots:
		if not s.addr.is_empty() and s.addr.area == a.area and int(s.addr.index) == int(a.index):
			return s
	return null


## The list slot `c` scrolls in, or null.
static func _scroller(c: Control) -> ScrollContainer:
	var n: Node = c.get_parent()
	while n is Control:
		if n is ScrollContainer:
			return n
		n = n.get_parent()
	return null


## The slot under `pos` (one scrolled out of its list is not there), or null.
func _slot_at(pos: Vector2) -> InvSlot:
	var in_list := _left.is_visible_in_tree() and _left.get_global_rect().has_point(pos)
	for s in _slots:
		if not s.is_visible_in_tree() or not s.get_global_rect().has_point(pos):
			continue
		if in_list:
			var sc := _scroller(s)
			if sc != null and not sc.get_global_rect().has_point(pos):
				continue
		return s
	return null


## The slot under the pointer that holds something of the player's or the
## chest's: not the catalog, not the bin. {} for none.
func _addr_here() -> Dictionary:
	var s := _slot_at(_mouse_at)
	return s.addr if s != null and not s.addr.is_empty() and s.addr.area != &"trash" else {}


## The catalog item under the pointer, or &"".
func _catalog_here() -> StringName:
	var s := _slot_at(_mouse_at)
	return s.item_id if s != null and s.addr.is_empty() and inv.creative else &""


## Q, LT: one (or the whole stack) of what is held, else of the slot under the
## pointer, thrown in front of the player.
func _throw(whole: bool) -> void:
	if inv.cursor != null:
		_drop([inv.take_from_cursor(whole)])
		return
	var a := _addr_here()
	if not a.is_empty() and host != null and host.has_method("drop_from_player"):
		_drop([inv.take_from(a, whole)])


## R: what the pointer is over -- the chest, else the storage.
func _sort_here() -> void:
	var a := _addr_here()
	inv.sort_area(&"chest" if not a.is_empty() and a.area == &"chest" else &"main")


## 1-9: slot `i` of the hotbar in use (Shift: the other one).
func _to_hotbar(i: int, other: bool) -> void:
	var a := _addr_here()
	var id := _catalog_here()
	if not a.is_empty():
		inv.swap_with_hotbar(a, i, other)
	elif id != &"":
		inv.give_to(Inventory.addr(inv.hotbar_area(1 - inv.active_hotbar if other else inv.active_hotbar), i),
				ItemStack.make(id, ItemCatalog.max_stack(id)))
	elif not other:
		inv.select_slot(i)


## C and B (Docs/Inventory.md round four, Minecraft's F): the slot under the
## pointer and a hand's change places -- over an empty slot, what the hand held
## lands there; over the catalog, a full stack into the hand.
func _to_hand(hand_at: Dictionary) -> void:
	var a := _addr_here()
	var id := _catalog_here()
	if not a.is_empty():
		inv.swap_slots(a, hand_at)
	elif id != &"":
		inv.give_to(hand_at, ItemStack.make(id, ItemCatalog.max_stack(id)))


## The held stack under the pointer.
func _place_cursor() -> void:
	_cursor.position = _mouse_at - _cursor.size * 0.5
	_cursor.queue_redraw()


## Every slot on the way from `from` to `to`, for a drag or a sweep: a fast
## mouse skips slots between two motions.
func _touch_path(from: Vector2, to: Vector2) -> void:
	var steps := clampi(ceili(from.distance_to(to) / maxf(_slot_px * 0.4, 1.0)), 1, 60)
	for i in range(1, steps + 1):
		var s := _slot_at(from.lerp(to, float(i) / steps))
		if s == null or s.addr.is_empty():
			continue
		if inv.is_dragging():
			inv.drag_touch(s.addr)
		else:
			_sweep(s.addr)


func _on_mouse_button(mb: InputEventMouseButton) -> void:
	_mouse_at = mb.position
	_place_cursor()
	if mb.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		_on_wheel(mb)
		return
	if mb.pressed:
		var fo := get_viewport().gui_get_focus_owner()
		if fo is LineEdit and not (fo as Control).get_global_rect().has_point(mb.position):
			fo.release_focus()
		if inv.is_dragging() and mb.button_index != inv.drag_button():
			# Another button during a drag calls it off (Minecraft's).
			inv.cancel_drag()
			inv.changed.emit()
			get_viewport().set_input_as_handled()
		return
	if mb.button_index == MOUSE_BUTTON_LEFT:
		_sweep_side = ""
	if inv.is_dragging():
		if mb.button_index == inv.drag_button():
			inv.finish_drag()
		return
	if not _grab.is_empty() and mb.button_index == int(_grab.button):
		var g := _grab
		_grab = {}
		if inv.cursor != null and Time.get_ticks_msec() - int(g.ms) >= GRAB_MS:
			_let_go(mb.position, g.slot)


## The wheel over a slot moves one item: down to the other side, up back.
func _on_wheel(mb: InputEventMouseButton) -> void:
	if not mb.pressed:
		return
	var down := mb.button_index == MOUSE_BUTTON_WHEEL_DOWN
	var a := _addr_here()
	if a.is_empty():
		return
	get_viewport().set_input_as_handled()
	if inv.cursor != null:
		return
	# A touch pad sends parts of a notch.
	_wheel += (mb.factor if mb.factor > 0.0 else 1.0) * (1.0 if down else -1.0)
	while absf(_wheel) >= 1.0:
		if _wheel > 0.0:
			inv.quick_one(a)
		else:
			inv.pull_one(a)
		_wheel -= signf(_wheel)


func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		# The held stack follows the motion the screen is sent (not the OS
		# pointer: a test window's events need not match it).
		var was := _mouse_at
		_mouse_at = (event as InputEventMouseMotion).position
		_place_cursor()
		if inv.is_dragging() or _sweep_side != "":
			_touch_path(was if was.x >= 0.0 else _mouse_at, _mouse_at)
		return
	if event is InputEventMouseButton:
		_on_mouse_button(event as InputEventMouseButton)
		return
	if not (event is InputEventKey):
		return
	var k := event as InputEventKey
	var focus := get_viewport().gui_get_focus_owner()
	if focus is LineEdit:
		# Typing in the search box: the keys are its,
		# but for leaving it.
		if k.pressed and (k.keycode == KEY_ESCAPE or k.keycode == KEY_ENTER or k.keycode == KEY_KP_ENTER):
			focus.release_focus()
			get_viewport().set_input_as_handled()
		return
	# Every key is the screen's while it is open: none walks, flies or fires.
	get_viewport().set_input_as_handled()
	if not k.pressed or k.echo and k.keycode != KEY_Q:
		return
	match k.keycode:
		KEY_E, KEY_TAB, KEY_I:
			close_screen()
		KEY_ESCAPE:
			if inv.cursor != null:
				inv.return_cursor(true)
			else:
				close_screen()
		KEY_Q:
			_throw(k.ctrl_pressed or k.shift_pressed)
		KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9:
			_to_hotbar(k.keycode - KEY_1, k.shift_pressed)
		KEY_F when k.ctrl_pressed:
			if _search.is_visible_in_tree():
				_search.grab_focus()
				_search.select_all()
		KEY_C, KEY_F, KEY_Z:
			_to_hand(Inventory.addr(&"offhand", inv.active_offhand))
		KEY_B:
			_to_hand(Inventory.addr(&"quick", 0))
		KEY_R:
			_sort_here()
		KEY_T:
			inv.stack_to_chest()
		KEY_DELETE:
			if inv.creative:
				if inv.cursor != null:
					inv.destroy_cursor()
				elif not _addr_here().is_empty():
					inv.destroy_slot(_addr_here())


func close_screen() -> void:
	inv.cancel_drag()
	inv.grid_prefer = {}
	var thrown := []
	if not inv.return_cursor():
		# No room: it is thrown in front of the player, not lost.
		thrown.append(inv.cursor)
		inv.cursor = null
	# What is left in the old craft grid goes back too (Minecraft's).
	thrown.append_array(inv.clear_craft())
	if host != null and host.has_method("drop_from_player"):
		for s in thrown:
			host.drop_from_player(s)
	if host != null and host.has_method("inventory_closed"):
		host.inventory_closed()


# ---------------------------------------------------------------------------
# Layout: the slots as big as the room allows

func _on_relayout(vp_size: Vector2) -> void:
	if _right == null or inv == null:
		return
	# ONE size for the screen, Minecraft's way: the slots and both panels come from the window alone, measured against the
	# biggest layout there is (every tab, a 3 x 3 grid, a full 27-slot backpack). What a page shows never changes it.
	var pad_f := 0.36
	var tabs := 0
	for t in _left_tabs.get_children():
		if t is McStyle.Tab:
			tabs += 1
	var right_w := 9.0 + pad_f * 2.0 + 0.2 + 2.0 * HAND_COL
	var panel_w := maxf(BOOK_COLS + 0.5 + pad_f * 2.0 + 0.3, tabs * (TAB_W + 0.08))
	var left_w := panel_w + TAB_W
	var w_slots := right_w + left_w
	# Heights in slots: tabs, padding, the top section (the biggest grid),
	# titles and notes, the storage rows (a full backpack), the gap, two
	# hotbars, and a little room.
	var top := float(RecipeBook.MAX_GRID)
	var text_rows := 4.0
	var store_rows := ceilf(float(Inventory.MAIN_SIZE) / 9.0)
	var h_slots := 0.95 + pad_f * 2.0 + top + text_rows * 0.62 + store_rows + 0.3 + 2.1 + 0.25 + HINT_H
	var avail_h := vp_size.y - 2.0 * page_padding(vp_size) - 8.0
	var by_w := (vp_size.x - 2.0 * page_padding(vp_size) - 4.0) / w_slots
	var by_h := avail_h / h_slots
	_slot_px = floorf(clampf(minf(by_w, by_h), MIN_SLOT, MAX_SLOT))
	_unit = maxf(1.0, roundf(_slot_px / 18.0))
	_font = clampi(int(roundf(_slot_px * 0.42)), 10, 20)
	var pad := int(roundf(_slot_px * pad_f))
	var th := McStyle.theme(_font)
	_right.theme = th
	_left.theme = th
	for b in [_left, _right]:
		(b as McStyle.Box).unit = _unit
		(b as McStyle.Box).set_pad(pad)
		(b as Control).queue_redraw()
	_row.add_theme_constant_override("separation", int(roundf(_slot_px * 0.3)))
	var tab := Vector2(roundf(_slot_px * TAB_W), roundf(_slot_px * 0.95))
	for t in _tabs.values() + [_book_btn, _creative_btn, _here_tab, _close]:
		(t as McStyle.Tab).custom_minimum_size = Vector2(tab.x, roundf(_slot_px * SIDE_H)) if (t as McStyle.Tab).side else tab
		(t as McStyle.Tab).unit = _unit
	(_left_tabs.get_child(0) as Control).custom_minimum_size.x = maxf(tab.x - int(_unit), 0.0)
	_side_tabs.add_theme_constant_override("separation", int(_unit))
	_left_tabs.add_theme_constant_override("separation", int(_unit))
	_right_tabs.add_theme_constant_override("separation", int(_unit))
	_toggle.custom_minimum_size = Vector2(roundf(_slot_px * 1.5), roundf(_slot_px * 0.75))
	_toggle.unit = _unit
	_search.custom_minimum_size.y = roundf(_slot_px * 0.75)
	var bar_w := 10.0
	var vb := _book_scroll.get_v_scroll_bar()
	if vb != null:
		bar_w = maxf(vb.get_combined_minimum_size().x, 10.0)
	var book_w := BOOK_COLS * _slot_px + bar_w + 2.0
	# At least three rows; it stretches to the inventory panel's height.
	var cols := maxi(BOOK_COLS, floori((roundf(panel_w * _slot_px) - 2.0 * pad - bar_w - 2.0) / _slot_px))
	for g in [_book_grid, _creative_grid]:
		(g as GridContainer).columns = cols
	for b in _icon_btns:
		b.custom_minimum_size = Vector2(roundf(_slot_px * 0.7), roundf(_slot_px * 0.6))
		b.unit = _unit
	_hint.custom_minimum_size.y = roundf(_slot_px * HINT_H)
	_hint.font_size = _font
	_size_help()
	for sc in [_book_scroll, _creative_scroll, _help_scroll]:
		(sc as ScrollContainer).custom_minimum_size = Vector2(book_w, _slot_px * 3.0)
	_mid.custom_minimum_size = Vector2(roundf(_slot_px * (1.9 if station == &"furnace" else 1.4)), _slot_px)
	_result.custom_minimum_size = Vector2(roundf(_slot_px * 1.35), roundf(_slot_px * 1.35))
	_result.unit = _unit
	_fire.custom_minimum_size = Vector2(_slot_px, _slot_px)
	_farrow.custom_minimum_size = Vector2(roundf(_slot_px * 1.6), _slot_px)
	(_right.find_child("Balance", true, false) as Control).custom_minimum_size.x = _slot_px
	_hotbar_gap.custom_minimum_size.y = roundf(_slot_px * 0.2)
	for g in _hand_gaps:
		g.custom_minimum_size.x = roundf(_slot_px * (HAND_COL - 1.0))
	for g in _hand_pads:
		g.custom_minimum_size.x = roundf(_slot_px * (HAND_COL - 1.0)) + _slot_px
	_craft_note.custom_minimum_size.x = 9.0 * _slot_px
	_creative_note.custom_minimum_size.x = 7.0 * _slot_px
	_no_pack.custom_minimum_size.x = 9.0 * _slot_px
	_set_slot_size()
	if _cursor != null:
		_cursor.size = Vector2(_slot_px, _slot_px)
	# The panels' columns at their fixed size (the tabs over them included);
	# the contents never push them bigger on a normal page.
	var col_h := roundf((h_slots - 0.25 - HINT_H) * _slot_px)
	_right_col.custom_minimum_size = Vector2(roundf(right_w * _slot_px), col_h)
	_left_col.custom_minimum_size = Vector2(roundf(left_w * _slot_px), col_h)
	_right.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_left.size_flags_vertical = Control.SIZE_EXPAND_FILL


func _set_slot_size() -> void:
	var sz := Vector2(_slot_px, _slot_px)
	for s in _slots:
		s.custom_minimum_size = sz
		s.unit = _unit
	if _furnace_out != null:
		_furnace_out.custom_minimum_size = (sz * 1.35).round()
	if _book_grid != null:
		for c in _book_grid.get_children() + _ingredients.get_children():
			(c as InvSlot).custom_minimum_size = sz
			(c as InvSlot).unit = _unit


static func page_padding(vp_size: Vector2) -> float:
	return clampf(minf(vp_size.x, vp_size.y) * 0.035, 10.0, 48.0)


## The line under the panels: what the buttons do here. As many of the parts
## as fit the width, the first ones first.
class HintLine extends Control:
	var font_size := 14
	var _parts := PackedStringArray()

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func say(parts: PackedStringArray) -> void:
		if parts != _parts:
			_parts = parts
			queue_redraw()

	func _draw() -> void:
		var font: Font = ThemeDB.fallback_font
		var text := ""
		for p in _parts:
			var t := p if text.is_empty() else text + "   " + p
			if font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x > size.x - 8.0:
				break
			text = t
		var at := Vector2(0, size.y * 0.5 + font_size * 0.42)
		draw_string_outline(font, at, text, HORIZONTAL_ALIGNMENT_CENTER, size.x, font_size, 4, Color.BLACK)
		draw_string(font, at, text, HORIZONTAL_ALIGNMENT_CENTER, size.x, font_size, Color("e8e8e8"))


## The held stack, drawn under the mouse over everything: a little bigger than
## in a slot, on a soft shadow, so it is plainly in the hand and not in the slot
## under it. During a drag, what would be left of it.
class CursorView extends Control:
	var inv: Inventory

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		top_level = true
		z_index = 10
		size = Vector2(44, 44)

	func _draw() -> void:
		if inv != null and inv.cursor != null:
			var s := inv.cursor
			if inv.is_dragging():
				s = ItemStack.make(s.id, inv.drag_left(), s.data)
			var r := Rect2(Vector2.ZERO, size).grow(size.x * 0.1)
			draw_set_transform(Vector2(size.x * 0.5, size.y * 0.88), 0.0, Vector2(1.0, 0.35))
			draw_circle(Vector2.ZERO, size.x * 0.42, Color(0, 0, 0, 0.35))
			draw_set_transform(Vector2.ZERO)
			InvSlot.draw_stack(self, r, s, 0, false)


## Between the ingredients and the result: the arrow, and at a furnace its
## flame, lit when the picked recipe can be made.
class Mid extends Control:
	var furnace := false
	var lit := false

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var h := size.y
		if furnace:
			McStyle.draw_flame(self, Rect2(Vector2(h * 0.05, h * 0.15), Vector2(h * 0.7, h * 0.7)), lit)
			McStyle.draw_arrow(self, Rect2(Vector2(h * 0.85, h * 0.3), Vector2(size.x - h * 1.0, h * 0.4)))
		else:
			McStyle.draw_arrow(self, Rect2(Vector2(size.x * 0.18, h * 0.3), Vector2(size.x * 0.64, h * 0.4)))


## The furnace's flame: grey when out, burning down from the top as the fuel
## is used (`frac`: what is left).
class FireView extends Control:
	var frac := 0.0

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var r := Rect2(Vector2(-size.x * 0.15, -size.y * 0.25), size * 1.3)
		McStyle.draw_flame(self, r, false)
		if frac > 0.0:
			# The lit part: the flame again, cut flat at what is left.
			McStyle.draw_flame(self, r, true, r.position.y + r.size.y * (1.0 - frac))


## The furnace's arrow, filling white left to right as the smelt goes (`frac`).
class ArrowView extends Control:
	var frac := 0.0

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var r := Rect2(Vector2(size.x * 0.12, size.y * 0.3), Vector2(size.x * 0.76, size.y * 0.4))
		McStyle.draw_arrow(self, r)
		if frac > 0.0:
			McStyle.draw_arrow(self, r, McStyle.LIGHT, frac)
