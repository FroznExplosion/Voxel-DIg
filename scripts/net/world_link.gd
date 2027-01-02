class_name WorldLink
extends RefCounted

## Two or more copies of one planet kept alike (Docs/MultiplayerPlan.md). GROUNDWORK: messages in and out as bytes, and what
## to do about them. Nothing here opens a connection: whoever has one sets `send` and hands what arrives to `receive`.
##
## The HOST's list of edits (VoxelPlanetEdits) is the truth: numbered, only ever added to. A GUEST asks for an edit; the host
## judges it, makes it, and tells everybody the new end of its list, with the pieces its own physics cut loose and laid down.
## A guest makes the edits in the list's order and no others, so the grounds are the same to the voxel.
## Messages may come twice, late or not at all: a guest that lacks some asks again. Alone, an edit is made at once.
##
## The `world` it works on has: `edits` (VoxelPlanetEdits), make_edit(e: what VoxelPlanetEdits.unpack gives).

enum { ALONE, HOST, GUEST }
enum { HELLO = 1, WELCOME, ASK, EDITS, MORE, POSE, CHECK, REFUSED }

const VERSION := 2  ## of the messages, the generator and the edits: only the same ones can play together
const HOST_ID := 1
const MOST_BYTES := 32 * 1024  ## of edits in a message (a big piece alone may be more)
const AHEAD := 4  ## messages of edits sent to a guest before it says it has them
const ASK_AGAIN_S := 0.5
const CHECK_EVERY_S := 5.0
const MOST_RADIUS := 20.0  ## metres: the biggest dig there is (PlanetTool.SIZES)
const MOST_REACH := 2100.0  ## metres from where a guest says it stands (PlanetTool.REACH)
const MOST_ASKS_S := 20.0  ## edits a guest may ask for a second

signal refused(why: String)
signal strayed(at: int)  ## a guest's edits are not the host's: it must be sent the planet anew
signal joined(id: int)

var role := ALONE
var id := HOST_ID  ## a guest's is the host's to give (WELCOME)
var world: Object
var world_seed := 0
var send: Callable  ## (to: int, bytes: PackedByteArray, sure: bool): `sure` ones should arrive, in any order; the rest may be lost
var poses := {}  ## id -> {position, heading, pitch, walking, n, place}: the others. Positions are metres on the planet `place` (PlanetBodies.code):
## it turns and goes round the sun, and where somebody is in space follows from the clock all share (Space.place_in_space)
var place := ""  ## the planet this player is at
var ready := false  ## a guest: welcomed
var _guests := {}  ## host: id -> {has: edits it has, sent: edits sent, wait: s since, room: asks it may make now}
var _pose_n := 0
var _asked := 0.0
var _check := 0.0
var _host_count := 0  ## guest: how long the host's list is, as far as heard
var _marks := {}  ## guest: number of edits -> the host's fingerprint, not compared yet


func host(w: Object, seed_: int) -> void:
	role = HOST
	id = HOST_ID
	world = w
	world_seed = seed_


## A guest starts on a planet without edits.
func join(w: Object, seed_: int) -> void:
	role = GUEST
	world = w
	world_seed = seed_
	ready = false
	_tell(HOST_ID, [HELLO, VERSION, seed_, w.edits.get_count()], true)


## An edit somebody makes here (mode 0 carve, 1 fill, 2 paint). True: made. A guest's comes back from the host.
func edit(centre: Vector3, radius: float, mode: int, value: int) -> bool:
	if role == GUEST:
		if ready:
			_tell(HOST_ID, [ASK, centre, radius, mode, value], true)
		return false
	world.make_edit([centre, radius, mode, value])
	return true


## Where this player is, some times a second.
func pose(position: Vector3, heading: float, pitch: float, walking: bool) -> void:
	_pose_n += 1
	var m := [POSE, id, _pose_n, position, heading, pitch, walking, place]
	if role == HOST:
		for g: int in _guests:
			_tell(g, m, false)
	elif role == GUEST and ready:
		_tell(HOST_ID, m, false)


func leave(peer: int) -> void:
	_guests.erase(peer)
	poses.erase(peer)


## Once a frame.
func frame(delta: float) -> void:
	if role == HOST:
		for g: int in _guests:
			var s: Dictionary = _guests[g]
			s.room = minf(s.room + delta * MOST_ASKS_S, MOST_ASKS_S)
			s.wait += delta
			if s.has < s.sent and s.wait > ASK_AGAIN_S * 2.0:
				s.sent = s.has  # lost on the way
			_feed(g)
		_check += delta
		if _check > CHECK_EVERY_S:
			_check = 0.0
			var n: int = world.edits.get_count()
			for g: int in _guests:
				_tell(g, [CHECK, n, world.edits.fingerprint(n)], false)
	elif role == GUEST:
		_asked += delta
		if _asked > ASK_AGAIN_S:
			_asked = 0.0
			if not ready:
				_tell(HOST_ID, [HELLO, VERSION, world_seed, world.edits.get_count()], true)
			elif world.edits.get_count() < _host_count:
				_tell(HOST_ID, [MORE, world.edits.get_count()], true)


## Bytes from another. Anything that is not a message as it should be is passed over: it came from somebody else's machine.
func receive(from: int, bytes: PackedByteArray) -> void:
	var v: Variant = bytes_to_var(bytes) if bytes.size() >= 8 else null  # (never objects)
	if not v is Array or v.is_empty() or not v[0] is int:
		return
	var m: Array = v
	if role == HOST:
		_host_hears(from, m)
	elif role == GUEST and from == HOST_ID:
		_guest_hears(m)


func _host_hears(from: int, m: Array) -> void:
	if m[0] == HELLO:
		if not _is(m, [TYPE_INT, TYPE_INT, TYPE_INT, TYPE_INT]):
			return
		if m[1] != VERSION or m[2] != world_seed or m[3] < 0 or m[3] > world.edits.get_count():
			_tell(from, [REFUSED, "another version or another planet"], true)
			return
		if not _guests.has(from):
			_guests[from] = {"has": m[3], "sent": m[3], "wait": 0.0, "room": MOST_ASKS_S}
			joined.emit(from)
		_tell(from, [WELCOME, from, world.edits.get_count()], true)
		return
	if not _guests.has(from):
		return
	var s: Dictionary = _guests[from]
	if m[0] == ASK and _is(m, [TYPE_INT, TYPE_VECTOR3, TYPE_FLOAT, TYPE_INT, TYPE_INT]):
		var why := _judge(from, m)
		if why != "":
			_tell(from, [REFUSED, why], true)
			return
		s.room -= 1.0
		world.make_edit([m[1], m[2], m[3], m[4]])
	elif m[0] == MORE and _is(m, [TYPE_INT, TYPE_INT]):
		if m[1] >= 0 and m[1] <= world.edits.get_count():
			s.has = maxi(s.has, m[1])
			if s.sent < s.has or s.wait > ASK_AGAIN_S * 0.8:
				s.sent = s.has
			_feed(from)
	elif m[0] == POSE and _is_pose(m):
		m[1] = from  # whatever it says
		_note_pose(m)
		for g: int in _guests:
			if g != from:
				_tell(g, m, false)


## Why an edit asked for is not made; "": it is.
func _judge(from: int, m: Array) -> String:
	var c: Vector3 = m[1]
	if not c.is_finite() or not is_finite(m[2]) or m[2] <= 0.0 or m[2] > MOST_RADIUS or m[3] < 0 or m[3] > 2 or m[4] < 0 or m[4] > 0xFFFFFF or (m[3] > 0 and (m[4] >> 16) == 0):
		return "no such edit"
	if not poses.has(from) or poses[from].place != place or c.distance_to(poses[from].position) > MOST_REACH:
		return "out of reach"
	if _guests[from].room < 1.0:
		return "too many at once"
	return ""


## The next of the list to a guest.
func _feed(g: int) -> void:
	var s: Dictionary = _guests[g]
	var n: int = world.edits.get_count()
	for k in AHEAD:
		if s.sent >= n or s.sent - s.has > AHEAD * 512:
			return
		var b: PackedByteArray = world.edits.pack(s.sent, MOST_BYTES)
		var count := VoxelPlanetEdits.unpack(b).size()
		_tell(g, [EDITS, s.sent, count, n, b], true)
		s.sent += count
		s.wait = 0.0


func _guest_hears(m: Array) -> void:
	match m[0]:
		WELCOME:
			if _is(m, [TYPE_INT, TYPE_INT, TYPE_INT]):
				id = m[1]
				ready = true
				_host_count = maxi(_host_count, m[2])
		REFUSED:
			if _is(m, [TYPE_INT, TYPE_STRING]):
				refused.emit(m[1])
		EDITS:
			if not ready or not _is(m, [TYPE_INT, TYPE_INT, TYPE_INT, TYPE_INT, TYPE_PACKED_BYTE_ARRAY]):
				return
			_host_count = maxi(_host_count, m[3])
			var have: int = world.edits.get_count()
			if m[1] > have or m[1] + m[2] <= have:
				if m[1] + m[2] <= have:
					_tell(HOST_ID, [MORE, have], false)  # had it: say so
				return  # one before it is missing: frame asks for it
			var list := VoxelPlanetEdits.unpack(m[4])
			if list.size() != m[2]:
				return
			for k in range(have - int(m[1]), list.size()):
				world.make_edit(list[k])
			_tell(HOST_ID, [MORE, world.edits.get_count()], false)
			_compare()
		CHECK:
			if _is(m, [TYPE_INT, TYPE_INT, TYPE_INT]):
				_host_count = maxi(_host_count, m[1])
				_marks[m[1]] = m[2]
				_compare()
		POSE:
			if _is_pose(m) and m[1] != id:
				_note_pose(m)


func _compare() -> void:
	var have: int = world.edits.get_count()
	for n: int in _marks.keys():
		if n <= have:
			if world.edits.fingerprint(n) != _marks[n]:
				strayed.emit(n)
			_marks.erase(n)


func _note_pose(m: Array) -> void:
	if not poses.has(m[1]) or poses[m[1]].n < m[2]:
		poses[m[1]] = {"n": m[2], "position": m[3], "heading": m[4], "pitch": m[5], "walking": m[6], "place": m[7]}


func _is_pose(m: Array) -> bool:
	return _is(m, [TYPE_INT, TYPE_INT, TYPE_INT, TYPE_VECTOR3, TYPE_FLOAT, TYPE_FLOAT, TYPE_BOOL, TYPE_STRING]) and (m[3] as Vector3).is_finite() and is_finite(m[4]) and is_finite(m[5])


func _is(m: Array, types: Array) -> bool:
	if m.size() != types.size():
		return false
	for k in m.size():
		if typeof(m[k]) != types[k]:
			return false
	return true


func _tell(to: int, m: Array, sure: bool) -> void:
	if send.is_valid():
		send.call(to, var_to_bytes(m), sure)
