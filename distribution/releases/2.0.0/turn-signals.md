# Maneuver indicators

A turn signal activates when continuity-aware route matching confirms there is
no earlier accessible turn on the same side and the next eligible maneuver is
less than 50 m away along the route or less than 8 s away at the current reliable
speed. Zero or unavailable speed uses the distance threshold. The signal stays
active until the maneuver is passed, the route changes, or guidance determines
that the maneuver is no longer applicable. During temporary location loss an
active signal keeps blinking and new signals wait for a reliable route match.

The renderer blinks 90 times per minute, with one third of a second per phase.
Startup retains control of the lamps during its
animation. After startup, amber alternates with darkness on the signaling side
while the opposite lamp retains normal braking. Clearing the signal restores
the current red intensity on both sides.

## Web

The existing OSRM fallback supplies legal exits at intersections along each step,
including intersections between instructions and mapped entrances. Coverage and
restrictions depend on the OSRM driving profile and its OpenStreetMap data.
Incomplete or misaligned topology, and U-turns with an ambiguous side, suppress
activation. Yandex Web routes and ParkTrack backend geometry lack equivalent
topology. [OSRM intersection data](https://project-osrm.org/docs/v26.4.0/http#intersection-object)

The navigation recording includes `turnSignal` decisions and
`turnSignalLighting` render transitions. Chromium WebGL fixtures captured both
sides through amber ON, OFF and red restoration while braking.

## Android

MapKit driving routes lack legal-exit topology. The Android marker uses the
next matched turn instruction within 100 m in that case, and keeps an active
signal through temporary location loss until guidance confirms deviation or
changes the maneuver. The `ParkTrackTurnSignal` logcat tag records rendered
lighting transitions.
