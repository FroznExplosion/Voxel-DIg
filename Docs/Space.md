# The solar system, and flying through it

Asked for by the user on 2027-01-01: planets that go round and turn while one stands on them, eclipses that darken the ground, from a planet to space and to another without a stop, floating rocks. 20 to 50 km between
planets. Taken over from zylanntest: the system by a number, orbits that do not cross, moons as planets, the clock. Not its flat ground wrapped on a ball with the sky turned to match: our planets are balls.

## How it holds together

- **The planet the player is at keeps still, all else turns about it** (`scripts/space/space.gd`). Its voxels, edits, water, falling pieces and the players on it are metres from its middle along its own axes, whatever the
  clock says. Where somebody is in space is the planet's place and turn (from the clock all share) and their place on it: `Space.place_in_space`. Changing the area's grid ("recentering") changes none of that.
- **Out in space** the view stops turning with the ground (from 0.6 to 2 radii up) and has no level (`PlanetCamera.space`); coming down it rights itself in a second or two. The flying speed goes by the nearest ground of any body.
- **The others are balls** drawn by the sky (`space_bodies.gdshaderinc`), and by the planet pass so that they have motion: two cube maps each (colour; slope and height), baked by their own generators
  (`VoxelPlanet.bake_ball`), some 1.5 s for all at the start, on threads. Their day, night, air and each other's shadows are worked out there.
- **Eclipses:** `Space.sun_seen` at the camera's place scales the sun's light, the sky's with it (never under 6%); the same sum as the shader's for the balls. The whole view takes one value: the shadow's edge running
  over far ground is not drawn.
- **From one to the next:** within 30 radii the next planet is made ready on threads (map, shaders, renderers), within 12 radii and nearer than the one left it takes over in one frame (`PlanetScene.arrive`): 6 to 20 ms of script, then
  one or two frames of up to 0.1 s. Clouds grow in over 3 s. Not ready: the camera is held off. A first visit to a kind and size of planet makes its shaders (some 3 s, in flight), later ones come from the driver's cache.
- **Several planets at once** (`core/planet_body.h` PlanetState): the numbers of a planet belong to a thread; worker pools and renderers keep their planet's. `two_planets_probe` builds three side by side. A host with players on two planets
  needs this, and a scene for each, which is not built.
- **Saves:** each planet its own, as before; `player.dat` what the player carries, `universe.cfg` the system's number, the clock and its speed; `<planet>_rocks.dat` the rocks that were dug. A planet's own inventory from before is kept in its save
  (`items_before_space`).

## The systems

Number 1 is put together by hand of the planets there were (`SolarSystem._by_hand`): Cinder (ash), Dune (desert), Home with the moon Pale, two rocks, Meadow (green) with Little Moon and Pebble, Frost (ice) with Shard and Shade. Any other
number makes one: 3 to 5 planets, 60% of them of a mix of their own, moons, rocks. A planet come to by the Planets or Make a planet tab that is not in the system gets an orbit at its edge.

## Floating rocks

- A belt at 3 radii + 700 m round every planet and every rock that goes round the sun, not round moons (`scripts/space/rock_belt.gd`), made cell by cell near the player; `VoxelRocks` (`core/rock.h`): loose pieces without weight, 2.4 to 16 m across, ore inside.
- They turn, drift and knock against each other; digging works from any reach, what hangs loose goes its own way, what was dug is carried. One that was changed is kept.
- **Not yet:** building on them, standing on them or being stopped by them (flying has no collision), rocks over 16 m.

## Tests

`--space` switches the system on in a test. `--planet-shots --part=space` 4, `space_flight [--to=N]` 6 to 8, `space_rocks` 8, `space_menu` 2, `space_fly` 3; `solar_system_probe` 7, `two_planets_probe` 8. Without `--space` the sun stands still as it did.
