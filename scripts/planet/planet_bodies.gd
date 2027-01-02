class_name PlanetBodies
extends RefCounted
## The planets and asteroids there are to go to (Docs/PlanetBodies.md): a kind of ground (core/planet_body.h) and a size. The
## one being visited is for the whole process (VoxelPlanet.set_body): going to another starts the scene again.

const HOME := 0
const ASTEROID := 6
## By theme: name, what is there, the sizes it comes in (radius, metres), the light of its sky.
const KINDS := [
	{"id": &"home", "name": "Home", "sizes": [2000], "about": "The planet of before: grass, beaches, snow on the mountains, sea."},
	{"id": &"green", "name": "Green", "sizes": [2000, 800, 400, 200], "about": "Meadows, red badlands in steps, dark moors; snow up high, sea. Landmark: a lone mountain with a crater in its top."},
	{"id": &"ice", "name": "Ice", "sizes": [2000, 800, 400, 200], "about": "Snow fields, cracked glaciers, crags of dark rock, frozen lakes. Landmark: a warm, mossy crater with open water.",
		"sky": Color(0.44, 0.52, 0.64), "ground": Color(0.28, 0.3, 0.34)},
	{"id": &"desert", "name": "Desert", "sizes": [2000, 800, 400, 200], "about": "Dunes, red table mountains, dark gravel, salt flats. Landmark: an oasis.",
		"sky": Color(0.5, 0.46, 0.4), "ground": Color(0.28, 0.22, 0.16)},
	{"id": &"ash", "name": "Ash", "sizes": [2000, 800, 400, 200], "about": "Black lava, grey ash, steps of yellow sulphur. Landmark: a great volcano, red at the top.",
		"sky": Color(0.4, 0.35, 0.33), "ground": Color(0.22, 0.17, 0.15)},
	{"id": &"moon", "name": "Moon", "sizes": [800, 400, 200], "about": "No air, black sky. Pale highlands, dark seas of old lava, craters. Landmark: a great crater with a peak in it.",
		"sky": Color(0.12, 0.12, 0.13), "ground": Color(0.1, 0.1, 0.1)},
	{"id": &"asteroid", "name": "Asteroid", "sizes": [150, 75, 40, 18, 8, 3], "about": "A lump of rock, no air, hardly any weight. More ore than anywhere.",
		"sky": Color(0.1, 0.1, 0.11), "ground": Color(0.09, 0.085, 0.08)},
]
## A planet of the player's making: its parts by themselves (core/planet_body.h PlanetRecipe), each a choice of these. Shape and
## look count from 1 (KINDS), the rest from 0.
const PARTS := [
	{"id": "shape", "name": "Ground", "from": 1, "options": ["Green: hills and steps", "Ice: cracks and crags", "Desert: dunes and tables", "Ash: rough lava", "Moon: craters", "Asteroid: lumps and craters"]},
	{"id": "look", "name": "Colours", "from": 1, "options": ["Green", "Ice", "Desert", "Ash", "Moon", "Asteroid"]},
	{"id": "mark", "name": "Landmark", "from": 0, "options": ["None", "Mountain with a crater", "Great crater", "Hollow with water"]},
	{"id": "caves", "name": "Caves", "from": 0, "options": ["None", "Tunnels only", "Tunnels and caverns", "Caverns everywhere"]},
	{"id": "air", "name": "Air", "from": 0, "options": ["None: black sky", "Blue", "Pale blue", "Dusty", "Smoky"]},
	{"id": "sea", "name": "Sea", "from": 0, "options": ["Dry", "Sea"]},
	{"id": "ore", "name": "Ore", "from": 0, "options": ["Little", "Some", "Much"]},
]
const MADE_SIZES := [2000, 800, 400, 200, 75, 40, 18, 8, 3]
const MADE_FILE := "user://planets_made.cfg"  ## the ones made so far: a section each, the newest last
const MADE_MOST := 24
const HOME_SEED := 7
const NOW_FILE := "user://planet_now.cfg"  ## where the player was last

static var theme := HOME
static var radius := 2000.0
static var recipe := {}  ## of the player's making: PARTS' ids and "seed"; empty: one of KINDS
static var seed_ := HOME_SEED
static var made: Array = []  ## [recipe, radius], of this run (the player's own: MADE_FILE)
static var chosen := false  ## in this process


static func index_of(id: String) -> int:
	for k in KINDS.size():
		if String(KINDS[k].id) == id:
			return k
	return -1


## Which one this run starts on: `--body=ICE:400` (a kind of KINDS, its radius) or `--body=made:6,2,1,3,0,0,2:75:1234` (PARTS in
## order, radius, seed); the player's own game, the one it was on last; else Home. Before anything of a planet is made.
static func begin(players_own: bool) -> void:
	if not chosen:
		chosen = true
		var c := ConfigFile.new()
		if players_own:
			_read_made()
			if c.load(NOW_FILE) == OK:
				_pick(index_of(str(c.get_value("planet", "kind", "home"))), float(c.get_value("planet", "radius", 2000.0)), c.get_value("planet", "recipe", {}))
		for a in OS.get_cmdline_user_args():
			if a.begins_with("--body="):
				var parts := a.trim_prefix("--body=").to_lower().split(":")
				var own := {}
				if parts[0] == "made":
					var nums := parts[1].split(",")
					for k in PARTS.size():
						own[PARTS[k].id] = int(nums[k])
					own["seed"] = int(parts[3]) if parts.size() > 3 else 1
				_pick(index_of(parts[0]), float(parts[2 if own else 1]) if parts.size() > 1 else 0.0, own)
	if recipe.is_empty():
		VoxelPlanet.set_body(theme, radius)
	else:
		VoxelPlanet.set_recipe(recipe, radius)


## A recipe with every part there and in its bounds, whatever was read.
static func whole(own: Dictionary) -> Dictionary:
	var out := {}
	for p: Dictionary in PARTS:
		out[p.id] = clampi(int(own.get(p.id, p.from)), p.from, p.from + p.options.size() - 1)
	out["seed"] = clampi(int(own.get("seed", 1)), 1, 999999)
	return out


static func _pick(kind: int, r: float, own := {}) -> void:
	recipe = {} if own.is_empty() else whole(own)
	theme = int(recipe.shape) if recipe else (kind if kind >= 0 else HOME)
	seed_ = int(recipe.seed) if recipe else HOME_SEED
	var sizes: Array = MADE_SIZES if recipe else KINDS[theme].sizes
	radius = float(sizes[0])
	for s: int in sizes:
		if absf(s - r) < absf(radius - r):
			radius = float(s)


## The next scene is on this one (PlanetScene.travel). `own`: of the player's making, `kind` is not looked at.
static func choose(kind: int, r: float, players_own: bool, own := {}, flown := false) -> void:
	chosen = true
	_pick(kind, r, own)
	if recipe and not flown:
		made = made.filter(func(m: Array) -> bool: return m[0] != recipe or m[1] != radius)
		made.append([recipe, radius])
		if made.size() > MADE_MOST:
			made = made.slice(-MADE_MOST)
	if players_own:
		var c := ConfigFile.new()
		c.set_value("planet", "kind", String(KINDS[theme].id))
		c.set_value("planet", "radius", radius)
		if recipe:
			c.set_value("planet", "recipe", recipe)
		if recipe and not flown:
			var all := ConfigFile.new()
			for k in made.size():
				all.set_value("planet %d" % k, "recipe", made[k][0])
				all.set_value("planet %d" % k, "radius", made[k][1])
			all.save(MADE_FILE)
		c.save(NOW_FILE)


static func _read_made() -> void:
	var c := ConfigFile.new()
	if c.load(MADE_FILE) != OK:
		return
	for s in c.get_sections():
		var own: Variant = c.get_value(s, "recipe", {})
		if own is Dictionary and not own.is_empty():
			made.append([whole(own), float(c.get_value(s, "radius", 200.0))])


## Parts at random, that go together more often than not.
static func any_recipe() -> Dictionary:
	var own := {}
	for p: Dictionary in PARTS:
		own[p.id] = p.from + randi() % p.options.size()
	if randf() < 0.5:
		own.look = own.shape
	if own.air == 0:
		own.sea = 0
	own["seed"] = randi_range(1, 999999)
	return own


## A name of its own, the same every time.
static func name_of(own: Dictionary) -> String:
	const A := ["Ka", "Ve", "Or", "Tha", "Mi", "Lu", "Zer", "Bel", "Dra", "Ny", "Sol", "Quo", "Ire", "Fen", "Ga", "Ul"]
	const B := ["lo", "ri", "na", "dus", "mar", "ve", "tor", "li", "sha", "ben", "ka", "rox"]
	const C := ["n", "ra", "s", "th", "x", "lia", "dor", "mir", "", "on"]
	var h := absi(hash(str(own.values())))
	return A[h % A.size()] + B[(h / 16) % B.size()] + C[(h / 256) % C.size()]


static func title(kind := theme, r := radius) -> String:
	if recipe and kind == theme:
		return "%s, %s" % [name_of(recipe), size_name(r, kind)]
	return "%s, %s" % [KINDS[kind].name, size_name(r, kind)]


static func size_name(r: float, kind := HOME) -> String:
	if kind == ASTEROID:
		return "some %d m" % (roundi(r * 2.5 / 10.0) * 10)  # its lumps stand over the radius it is given
	if r < 30.0:
		return "some %d m" % (roundi(r * 2.5 / 10.0) * 10)
	return "%.0f km across" % (r / 500.0) if r >= 1000.0 else "%.0f m across" % (r * 2.0)


## What its files are called by.
static func code() -> String:
	if recipe.is_empty():
		return "%s_%d" % [KINDS[theme].id, int(radius)]
	var parts := ""
	for p: Dictionary in PARTS:
		parts += str(recipe[p.id])
	return "made_%s_%d_%d" % [parts, seed_, int(radius)]


## Its save, beside Home's.
static func save_name() -> String:
	return "planet_%d" % HOME_SEED if theme == HOME else "planet_%d_%s" % [HOME_SEED, code()]


## Whose light its sky has: the kind whose air it is; without air the Moon's, or its own.
static func sky_kind() -> Dictionary:
	if recipe.is_empty():
		return KINDS[theme]
	return KINDS[int(recipe.air)] if int(recipe.air) > 0 else KINDS[5]


## Weight at the ground (m/s2): less on a small one. Not by its mass (an asteroid would hold nothing), so that one can walk.
static func gravity() -> float:
	if theme == HOME:
		return 9.8
	if theme == ASTEROID or radius <= 150.0:
		return 1.0 + minf(radius, 150.0) / 150.0
	var g := 9.8 * pow(radius / 2000.0, 0.3)
	return g * 0.35 if KINDS[theme].id == &"moon" else g


## LOD rings: as far as the area's grid reaches, seen from well over the ground too; six at most.
static func rings() -> int:
	return clampi(ceili(log(radius * 2.2 / 25.6) / log(2.0)) + 1, 2, 6)


## The areas on a cube face's side: some 300 to 600 m each (150 on Home), none so wide that its cells are much askew.
static func areas_per_side() -> int:
	if radius >= 2000.0:
		return 5
	return 3 if radius >= 800.0 else (2 if radius >= 100.0 else 1)
