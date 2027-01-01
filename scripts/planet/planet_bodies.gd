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
	{"id": &"asteroid", "name": "Asteroid", "sizes": [150, 75, 40], "about": "A lump of rock, no air, hardly any weight. More ore than anywhere.",
		"sky": Color(0.1, 0.1, 0.11), "ground": Color(0.09, 0.085, 0.08)},
]
const NOW_FILE := "user://planet_now.cfg"  ## where the player was last

static var theme := HOME
static var radius := 2000.0
static var chosen := false  ## in this process


static func index_of(id: String) -> int:
	for k in KINDS.size():
		if String(KINDS[k].id) == id:
			return k
	return -1


## Which one this run starts on: `--body=ICE:400` (a kind of KINDS, its radius); the player's own game, the one it was on last; else
## Home. Before anything of a planet is made.
static func begin(players_own: bool) -> void:
	if not chosen:
		chosen = true
		var c := ConfigFile.new()
		if players_own and c.load(NOW_FILE) == OK:
			_pick(index_of(str(c.get_value("planet", "kind", "home"))), float(c.get_value("planet", "radius", 2000.0)))
		for a in OS.get_cmdline_user_args():
			if a.begins_with("--body="):
				var parts := a.trim_prefix("--body=").to_lower().split(":")
				_pick(index_of(parts[0]), float(parts[1]) if parts.size() > 1 else 0.0)
	VoxelPlanet.set_body(theme, radius)


static func _pick(kind: int, r: float) -> void:
	theme = kind if kind >= 0 else HOME
	var sizes: Array = KINDS[theme].sizes
	radius = float(sizes[0])
	for s: int in sizes:
		if absf(s - r) < absf(radius - r):
			radius = float(s)


## The next scene is on this one (PlanetScene.travel).
static func choose(kind: int, r: float, players_own: bool) -> void:
	chosen = true
	_pick(kind, r)
	if players_own:
		var c := ConfigFile.new()
		c.set_value("planet", "kind", String(KINDS[theme].id))
		c.set_value("planet", "radius", radius)
		c.save(NOW_FILE)


static func title(kind := theme, r := radius) -> String:
	return "%s, %s" % [KINDS[kind].name, size_name(r, kind)]


static func size_name(r: float, kind := HOME) -> String:
	if kind == ASTEROID:
		return "some %d m" % (roundi(r * 2.5 / 10.0) * 10)  # its lumps stand over the radius it is given
	return "%.0f km across" % (r / 500.0) if r >= 1000.0 else "%.0f m across" % (r * 2.0)


## Its save, beside Home's.
static func save_name(seed_: int) -> String:
	return "planet_%d" % seed_ if theme == HOME else "planet_%d_%s_%d" % [seed_, KINDS[theme].id, int(radius)]


## Weight at the ground (m/s2): less on a small one. Not by its mass (an asteroid would hold nothing), so that one can walk.
static func gravity() -> float:
	if theme == HOME:
		return 9.8
	if theme == ASTEROID:
		return 1.0 + radius / 150.0
	var g := 9.8 * pow(radius / 2000.0, 0.3)
	return g * 0.35 if KINDS[theme].id == &"moon" else g


## LOD rings: out to some half of the radius (the ground falls away behind the horizon long before), six at most.
static func rings() -> int:
	return clampi(ceili(log(radius * 0.45 / 25.6) / log(2.0)) + 1, 2, 6)


## The areas on a cube face's side: some 300 to 600 m each (150 on Home), none so wide that its cells are much askew.
static func areas_per_side() -> int:
	if radius >= 2000.0:
		return 5
	return 3 if radius >= 800.0 else (2 if radius >= 100.0 else 1)
