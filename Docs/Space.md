# The solar system, and flying through it

Asked for by the user on 2027-01-01: planets that go round and turn while one stands on them, eclipses that darken the ground, from a planet to space and to another without a stop, floating rocks. 20 to 50 km between
planets; on 2027-01-02 changed to 5 to 30. Taken over from zylanntest: the system by a number, orbits that do not cross, moons as planets, the clock. Not its flat ground wrapped on a ball with the sky turned to match: our planets are balls.

## How it holds together

- **The planet the player is at keeps still, all else turns about it** (`scripts/space/space.gd`). Its voxels, edits, water, falling pieces and the players on it are metres from its middle along its own axes, whatever the
  clock says. Where somebody is in space is the planet's place and turn (from the clock all share) and their place on it: `Space.place_in_space`. Changing the area's grid ("recentering") changes none of that.
- **Out in space** the view stops turning with the ground (from 0.3 to 0.55 radii up) and has no level (`PlanetCamera.space`); coming down it rights itself in a second or two. The flying speed goes by the nearest ground of any body.
- **The others are balls** drawn by the sky (`space_bodies.gdshaderinc`), and by the planet pass so that they have motion: two cube maps each (colour; slope and height), baked by their own generators
  (`VoxelPlanet.bake_ball`), some 1.5 s for all at the start, on threads. Their day, night, air and each other's shadows are worked out there.
- **Eclipses:** the body in the sun's way is handed to the shaders (`Space.shader_of`, `space_shade.gdshaderinc`), and every place has its own share of the sun: a round shadow with a soft edge runs over voxels (sun and ambient
  passes), far ground, sea, clouds and the air itself, so that in the middle of it the horizon still glows. `Space.sun_seen` is the same sum on the CPU, for the camera's place (what is in the hands, water near by).
- **Flying up:** looking at the ground the view goes round the planet with it; from the horizon that is seen up it does so less and less, and 8 degrees over level not at all (`PlanetCamera.holds_to_ground`): out in a straight line.
- **Out of fly mode (V):** up to 400 m over the ground one falls from where one is and walks; further out `SpaceWalker`: afloat with small jets, pulled by the planet when near it and by the bigger floating rocks.
- **From one to the next:** within 30 radii the next planet is made ready on threads (map, shaders, renderers), within 5 radii and nearer than the one left it takes over in one frame (`PlanetScene.arrive`): 6 to 20 ms of script, then
  one or two frames of up to 0.1 s. Clouds grow in over 3 s. Not ready: the camera is held off. A first visit to a kind and size of planet makes its shaders (some 3 s, in flight), later ones come from the driver's cache.
- **Several planets at once** (`core/planet_body.h` PlanetState): the numbers of a planet belong to a thread; worker pools and renderers keep their planet's. `two_planets_probe` builds three side by side. A host with players on two planets
  needs this, and a scene for each, which is not built.
- **Saves:** each planet its own, as before; `player.dat` what the player carries, `universe.cfg` the system's number, the clock and its speed; `<planet>_rocks.dat` the rocks that were dug. A planet's own inventory from before is kept in its save
  (`items_before_space`).

## The systems

Real systems' rules, pressed together (`SolarSystem`; asked for on 2027-01-02, looked up that day):

- **Years** by Kepler's third law: the square of the year goes as the cube of the distance. Home's year is 12 of its days. Moons the same round their planet (10 minutes at its own radius: so short that a shadow crosses a place in two to seven minutes). Planets further out lie further apart.
- **Days:** in the solar system the great planets turn fastest (Jupiter 9.9 h, Saturn 10.7), Earth 24 and Mars 24.7, and the two nearest to the sun are held back by its tides (Venus 117 Earth days from noon to noon, Mercury 176;
  the time tides need goes with the sixth power of the distance). Here, noon to noon: 38 min x (radius / 800 m)^-0.19 x (1 + (5.6 km / distance)^3): Home 33 min, Meadow and Frost 38, Dune 47, Cinder 89. Small rocks 11 to 17.
- **Moons** turn one side to their planet, as nearly all big ones do. **Rocks of their own** share a planet's way 60 degrees before or behind it, as Jupiter's Trojans.
- **Number 1** is put together by hand of the planets there were: Cinder (ash, 5.5 km from the sun), Dune (desert, 9), Home (15.6) with the moon Pale, Meadow (green, 24) with Little Moon and Pebble, Frost (ice, 30.8) with Shard and Shade; Long Rock, Far Rock.
  At the start 5.4 to 29.7 km from one another; they go round at their own pace, so across the sun it can be more. The sun is 500 m in radius: from Home as wide as before. Any other number makes one: 3 to 5 planets, each given room for its moons and belt.
- **Eclipses** are looked for among a body's moons, its planet and that one's other moons (a planet before the sun is a dot): on Home and Meadow about every half hour to hour. Cinder and Dune have no moon: the menu offers to go where one comes soonest.
- A planet come to by the Planets or Make a planet tab that is not in the system gets an orbit at its edge.

Sources: NASA NSSDC planetary fact sheets (days, years, distances); Wikipedia "Tidal locking", "Hill sphere".

## Floating rocks

- A belt at 1.6 radii + 300 m round every planet and every rock that goes round the sun, not round moons (`scripts/space/rock_belt.gd`). Near the player `VoxelRocks` (`core/rock.h`): loose pieces without weight, 2.4 to 16 m across, ore inside.
- **From afar** the whole belt (some 600 rocks) is one mesh of the same shapes (`VoxelRocks.far_shape`, 300 triangles each, 50 ms on a worker; `rock_far.gdshader`), lit as voxels are. A rock fades in as it gets big enough to see, and by scattered
  points into its voxels (430 m) and back (480 m).
- They turn, drift and knock against each other; digging works from any reach, what hangs loose goes its own way, what was dug is carried. One that was changed is kept.
- **Gravity** (`pull_of`): 0.25 m/s2 a metre of radius, the radius of a ball of as many voxels: 1.8 at the most, none under 1.5 m. What is dug off one, it pulls less. On one the player walks all round it, turned with it.
- **Built on** (`fill_grid`, to 22 m across) and things put down on them: chests, torches (`hold`): they go with their rock through digs, breaks and saves; when their ground is dug away they come back to who digs.
- While a dug rock's collision shape is made anew it goes on turning (`BodySet::drift`): held still it lost a third of its turning while dug into, and went on with a jerk.
- **Not yet:** the walker saved on a rock (one comes back over the planet), water on them, rocks over 22 m.

## Light from moons and planets (2027-01-02)

- **At night** the other bodies throw the sun's light on the ground (`Space._shine`, `space_moonlight`): by size, distance and phase, pressed up so that a full moon makes the ground four times as light as none. No shadows of its own; not seen in caves. The same on the
  night side of moons, from their planet.
- **Full moons** stood in their planet's shadow every month (Home is half as wide as Pale's way). From afar that shadow is a third as wide now, and copper red in it: a lunar eclipse. Near the moon it is whole. Moons are brighter from afar.
- **An eclipse's shadow** has an edge 1.9 of the moon's radii wide (SHADE_EDGE): on planets this small one sees past it from its middle, and there it was full day.
- **Rocks** are not seen from the ground (RockBelt.HIGH), and from further off in space. Their far shape goes once the voxels are drawn (they were never told so), and is dark in an eclipse too. Standing on one the player no longer slides and hops (up to 20 cm a frame, now under 1 mm).
- Tests: `--part=space_night` 3, `space_stand` 2.

## The sky's show (2027-01-02)

`shaders/space_sky.gdshaderinc`, for the sky, the pass for clouds and the planet pass; `Space._show` hands over what it needs.

- **The Milky Way:** a band of glow, dust lanes, a warm middle and some gas among the stars, which are denser in it; only in a dark sky.
- **Rings:** Frost's, and about a third of the bigger planets in systems by number (`SolarSystem.ring_span`: from 1.32 radii to just past the belt; moons go round outside). Bands and a gap, the planet's shadow across them, lit through from behind; seen from the ground as an arch. Near by only the belt's rocks are left. No shadow of theirs on the ground.
- **Auroras:** curtains in an oval round each pole (53 degrees and about 10 to each side) of planets with air, by night: faint always, a storm every seven minutes. From space too. Half the sky's points.
- **Meteors:** one in 14 to 50 s over planets with air, a shower for two minutes every twenty.
- **Ice:** water let go in space (F, a bucket, N) freezes, on the rock looked at or as a ball afloat (`RockBelt.put_free`, `VoxelRocks.add_ball`), kept in the belt's file. Not round moons: they have no belt.
- **Arriving:** a planet's moons light it as one body, so it does not grow lighter as one comes (1.2 times at the most, 4.5 before; `space_dusk` 1). Dug rocks are read on a thread on the way (57 ms -> 2), a belt let go is not waited for (up to 0.9 s).
- Tests: `--part=space_show` 3 (`--body=ice:800`), `space_ice` 3, `space_dusk` 1 (`--day`).

## Ideas kept for later

Comets with tails; suns of other colours and sizes; weather (rain, snow, storms); seasons by the planets' lean; heat, cold and air to breathe; tides by the moons (the user: later, they could break much); a ring's shadow on its planet; moons of odder shapes in new systems; a quality setting (Low, Medium, High) for weak cards.

## Tests

`--space` switches the system on in a test. `--planet-shots --part=space` 5, `space_flight [--to=N]` 6 to 8, `space_rocks` 8, `space_menu` 2, `space_fly` 3; `space_walk` 8, `space_belt` 2, `space_up` 1, `rock_cut` 1; `rocks_probe` 10, `solar_system_probe` 11, `two_planets_probe` 8. Without `--space` the sun stands still as it did.
