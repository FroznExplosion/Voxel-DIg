# Planets of other sizes and kinds, and asteroids

Asked for by the user on 2027-01-01: a way to go between planets of different sizes, and asteroids, to see how big a planet should be; one kind of country for a whole planet, with
several sorts of place on it.

- **P** (or Esc, Planets) lists them; a button goes there. The planet being left is saved, the scene starts again on the other. Each has a save of its own (`planet_7_ice_400.save`; Home keeps
  `planet_7.save`), and its own inventory. The game starts where the player was last (`user://planet_now.cfg`). Tests: `--body=ice:400`.
- **Kinds** (`PlanetBodies.KINDS`): Home (the 2 km planet of before, to the bit), Green, Ice, Desert, Ash, Moon, Asteroid. Radii 2000, 800, 400, 200 m; asteroids 150, 75, 40 (their lumps make them
  some 380, 190 and 100 m across).
- **The ground** (`core/planet_body.cpp`, mirrored in `shaders/planet_theme.glslinc`: change both): hills 2^shift times smaller and lower on a smaller planet, so slopes stay; three countries a planet,
  picked by two noises, that shape the ground too (stepped badlands, cracked glaciers, dunes, craters); high ground; flats in the hollows; one landmark on the day side. Colours are written once, in C++,
  and given to the shaders as defines with all the other numbers (`planet_body_defines`).
- **A dry planet** has all its ground over the sea's level, its hollows filled flat; the sea's sphere is inside it. The oasis and the ice planet's warm crater go down to it: open water.
- **Size**: the numbers that depend on it are variables in `core/planet.h` (`set_planet_body`), one planet at a time in a process. Cells are as wide as high on the mean ground. Rings reach about half the
  radius (`PlanetBodies.rings`), areas 1 to 5 a face side. The core (half the radius) cannot be dug on any but Home.
- **Asteroids are on the same curved grid**, not on a straight one as first thought: up is away from the middle everywhere, so walking, digging, caves, lights and saving work as they are. What it costs:
  on the highest lumps voxels are up to a quarter wider than high, in the deepest hollows as much narrower.
- **Weight**: less on a small one, by size and not by mass (2.0, 1.5, 1.3 m/s2 on the asteroids).
- **Air**: lower and as much denser on a small planet; dust-coloured on Desert and Ash; none on Moon and asteroids (black sky, no clouds, a stronger sun).
- **New material:** ice (14).
- **GPU pools** on planets are larger (rough ground over big caves filled them: bricks drawn magenta); at most 76% full at the places looked at.
- **Checks:** `planet_body_probe` 58 (GPU against CPU on 14 of them, sea or dry, Home unchanged), `--planet-shots --part=body --body=KIND:RADIUS` 7 or 8, `--part=travel --save=FILE` 3.
- **Not yet:** things carried from one to another; seeing one from another; flying between them; weather; plants.
