# PisteMaps

A turn-by-turn map for skiing Paradiski (La Plagne, Les Arcs) and Les 3 Vallées. Native iPhone app, SwiftUI and MapKit, built on Windows with [xtool](https://github.com/xtool-org/xtool).

## What it does
- Routes over lifts and pistes from your position or any place, limited to your ski level and pass.
- Offers several routes, each with time, distance, number of lifts and the split by piste colour.
- Live open/closed lifts and pistes, opening hours, grooming and queue times where the resort publishes them.
- Follow-along navigation that re-routes when you leave the route, and warns when a lift will be shut before you get there.
- Nearest food and toilets, a "take me home" button, emergency screen with 112 and ski patrol.
- Test mode: a pretend location and time, to try it away from the mountain.

The two areas are not linked by lift, so it will not route between them.

## Build
```
node data/fetch.mjs     # OpenStreetMap download
node data/build.mjs     # routing graph
node data/status.mjs    # link the live feeds to the map
xtool dev               # on Linux/WSL with xtool set up: build and install
```
Set your own bundle id in `xtool.yml`.

## Test
```
node --test data/test.mjs
node tests/cases.mjs && sh tests/swift.sh    # second part needs Swift (Linux/WSL)
```

## Data and safety
- Map data © OpenStreetMap contributors, [ODbL](https://www.openstreetmap.org/copyright). `resort.json` is derived from it and is under the same licence.
- Live status is read at runtime from the public feeds behind the resorts' own maps. They are undocumented and can change without notice. This project is not affiliated with any resort.
- This is a hobby project. Data can be wrong or stale. Follow piste signs and patrollers, not the app.
