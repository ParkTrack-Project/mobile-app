# Maneuver indicators

The Web OSRM route fallback can signal maneuvers supported by its explicit route instructions and aligned intersection data. Every traversed step must supply valid topology. The parser reads legally accessible exits from all step intersections, including intersections omitted from the maneuver instructions. A same-side opportunity keeps the indicator off until route progress confirms the driver has passed it.

The activation threshold uses filtered speed and remaining route distance. Typical lead times are 3–5 seconds, with a strict 10-second ceiling and a passing margin of five meters plus the reported position uncertainty for prior turns. Stops, stale or unreliable fixes, route replacement, completion and source ambiguity clear the command. MapKit Full, Yandex Web routes and ParkTrack backend geometry do not prove that there are no intervening turns, so their maneuver lights remain off. OSRM coverage still depends on up-to-date OpenStreetMap road access data.

The renderer reuses the startup amber lamps at 90 flashes per minute, with one third of a second for each amber and dark phase. Startup owns the lights until it completes. The red tail and brake light on the active side stay off throughout signaling and return when the signal ends. The opposite lamp retains its existing state. The animation expires without new accepted fixes.

Tests use simulated fixes and service fixtures for intervening opposite- and same-side choices, closely spaced turns, speed and activation thresholds, stops, rerouting and stale or missing data. Renderer tests use a controlled clock.
